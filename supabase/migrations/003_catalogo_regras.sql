-- KWMT · base nova · 003_catalogo_regras
-- Locais de aula, modalidades (duração, preço, particular ou grupo, capacidade)
-- e regras de funcionamento de cada escola. Cada escola define os próprios preços.

-- ---------------------------------------------------------------- locais
create table if not exists public.locations (
  id uuid primary key default gen_random_uuid(),
  school_id uuid not null references public.schools (id) on delete cascade,
  name text not null check (public.kwmt_clean(name) = name and length(name) <= 120),
  address text check (address is null or length(address) <= 240),
  city text check (city is null or length(city) <= 80),
  state text check (state is null or state ~ '^[A-Z]{2}$'),
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (school_id, id)
);
create unique index if not exists uq_locations_school_name
  on public.locations (school_id, lower(name)) where active;
alter table public.locations enable row level security;

-- ---------------------------------------------------------------- modalidades
create table if not exists public.lesson_types (
  id uuid primary key default gen_random_uuid(),
  school_id uuid not null references public.schools (id) on delete cascade,
  name text not null check (public.kwmt_clean(name) = name and length(name) <= 120),
  kind text not null check (kind in ('private', 'group')),
  duration_minutes int not null check (duration_minutes between 15 and 480),
  price numeric(10, 2) not null check (price >= 0),
  default_capacity int not null check (default_capacity between 1 and 100),
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (school_id, id),
  check (kind = 'group' or default_capacity = 1)
);
create unique index if not exists uq_lesson_types_school_name
  on public.lesson_types (school_id, lower(name)) where active;
alter table public.lesson_types enable row level security;

-- ---------------------------------------------------------------- regras da escola
create table if not exists public.school_settings (
  school_id uuid primary key references public.schools (id) on delete cascade,
  -- Pedido do aluno já entra confirmado (true) ou espera aprovação (false).
  auto_confirm boolean not null default false,
  -- Aluno pode reservar sem pacote (aula avulsa).
  allow_single_lesson boolean not null default true,
  -- Antecedência mínima para o aluno reservar.
  min_advance_minutes int not null default 120 check (min_advance_minutes between 0 and 10080),
  -- Até quantas horas antes o aluno cancela e recebe o crédito de volta.
  cancel_deadline_hours int not null default 24 check (cancel_deadline_hours between 0 and 336),
  -- Falta: o crédito é consumido ('consume') ou devolvido ('refund').
  no_show_policy text not null default 'consume' check (no_show_policy in ('consume', 'refund')),
  -- Repasse do professor em aula em grupo: por aula ('per_session') ou por aluno presente ('per_student').
  group_payout_mode text not null default 'per_session' check (group_payout_mode in ('per_session', 'per_student')),
  -- Quem mexe na grade dos professores: só o professor ('none'), o proprietário
  -- propõe e o professor aceita ('propose'), ou o proprietário altera direto ('direct').
  owner_availability_control text not null default 'direct'
    check (owner_availability_control in ('none', 'propose', 'direct')),
  -- Intervalo entre horários oferecidos ao aluno (ex.: 30 em 30 minutos).
  slot_step_minutes int not null default 30 check (slot_step_minutes in (10, 15, 20, 30, 60)),
  updated_at timestamptz not null default now()
);
alter table public.school_settings enable row level security;

create or replace function public.kwmt_create_school_settings()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.school_settings (school_id) values (new.id) on conflict do nothing;
  return new;
end;
$$;
revoke all on function public.kwmt_create_school_settings() from public, anon, authenticated;

drop trigger if exists trg_schools_settings on public.schools;
create trigger trg_schools_settings
after insert on public.schools
for each row execute function public.kwmt_create_school_settings();

insert into public.school_settings (school_id) select id from public.schools on conflict do nothing;

-- ---------------------------------------------------------------- leitura (RLS)
drop policy if exists locations_select_member on public.locations;
create policy locations_select_member on public.locations
  for select to authenticated
  using (public.kwmt_has_role(school_id, array['owner', 'teacher', 'student']));

drop policy if exists lesson_types_select_member on public.lesson_types;
create policy lesson_types_select_member on public.lesson_types
  for select to authenticated
  using (public.kwmt_has_role(school_id, array['owner', 'teacher', 'student']));

drop policy if exists school_settings_select_member on public.school_settings;
create policy school_settings_select_member on public.school_settings
  for select to authenticated
  using (public.kwmt_has_role(school_id, array['owner', 'teacher', 'student']));

-- ---------------------------------------------------------------- funções
create or replace function public.save_location(
  p_school uuid, p_id uuid, p_name text, p_address text default null,
  p_city text default null, p_state text default null, p_active boolean default true
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_name text := public.kwmt_clean(p_name);
  v_state text := upper(public.kwmt_clean(p_state));
  v_id uuid;
begin
  perform public.kwmt_require_owner(p_school);
  if v_name is null then perform public.kwmt_fail('KWMT_NAME_REQUIRED'); end if;
  if p_id is null then
    insert into public.locations (school_id, name, address, city, state, active)
    values (p_school, v_name, public.kwmt_clean(p_address), public.kwmt_clean(p_city), v_state, coalesce(p_active, true))
    returning id into v_id;
  else
    update public.locations
       set name = v_name, address = public.kwmt_clean(p_address), city = public.kwmt_clean(p_city),
           state = v_state, active = coalesce(p_active, active)
     where id = p_id and school_id = p_school
    returning id into v_id;
    if v_id is null then perform public.kwmt_fail('KWMT_NOT_FOUND', 'local'); end if;
  end if;
  return v_id;
exception when unique_violation then
  perform public.kwmt_fail('KWMT_DUPLICATE_NAME', v_name);
  return null;
end;
$$;

-- Preço e duração mudam só daqui para frente: aulas já marcadas guardam o valor da época.
create or replace function public.save_lesson_type(
  p_school uuid, p_id uuid, p_name text, p_kind text, p_duration_minutes int,
  p_price numeric, p_default_capacity int default null, p_active boolean default true
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_name text := public.kwmt_clean(p_name);
  v_cap int := case when p_kind = 'private' then 1 else coalesce(p_default_capacity, 6) end;
  v_id uuid;
begin
  perform public.kwmt_require_owner(p_school);
  if v_name is null then perform public.kwmt_fail('KWMT_NAME_REQUIRED'); end if;
  if p_kind not in ('private', 'group') then perform public.kwmt_fail('KWMT_INVALID_KIND', p_kind); end if;
  if p_kind = 'group' and v_cap < 2 then perform public.kwmt_fail('KWMT_INVALID_CAPACITY', 'aula em grupo precisa de 2 vagas ou mais'); end if;
  if p_price is null or p_price < 0 then perform public.kwmt_fail('KWMT_INVALID_PRICE'); end if;
  if p_id is null then
    insert into public.lesson_types (school_id, name, kind, duration_minutes, price, default_capacity, active)
    values (p_school, v_name, p_kind, p_duration_minutes, round(p_price, 2), v_cap, coalesce(p_active, true))
    returning id into v_id;
  else
    update public.lesson_types
       set name = v_name, kind = p_kind, duration_minutes = p_duration_minutes, price = round(p_price, 2),
           default_capacity = v_cap, active = coalesce(p_active, active)
     where id = p_id and school_id = p_school
    returning id into v_id;
    if v_id is null then perform public.kwmt_fail('KWMT_NOT_FOUND', 'modalidade'); end if;
  end if;
  return v_id;
exception
  when unique_violation then
    perform public.kwmt_fail('KWMT_DUPLICATE_NAME', v_name);
    return null;
  when check_violation then
    perform public.kwmt_fail('KWMT_INVALID_LESSON_TYPE', sqlerrm);
    return null;
end;
$$;

create or replace function public.save_school_settings(
  p_school uuid,
  p_auto_confirm boolean,
  p_allow_single_lesson boolean,
  p_min_advance_minutes int,
  p_cancel_deadline_hours int,
  p_no_show_policy text,
  p_group_payout_mode text,
  p_owner_availability_control text,
  p_slot_step_minutes int
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.kwmt_require_owner(p_school);
  update public.school_settings
     set auto_confirm = coalesce(p_auto_confirm, auto_confirm),
         allow_single_lesson = coalesce(p_allow_single_lesson, allow_single_lesson),
         min_advance_minutes = coalesce(p_min_advance_minutes, min_advance_minutes),
         cancel_deadline_hours = coalesce(p_cancel_deadline_hours, cancel_deadline_hours),
         no_show_policy = coalesce(p_no_show_policy, no_show_policy),
         group_payout_mode = coalesce(p_group_payout_mode, group_payout_mode),
         owner_availability_control = coalesce(p_owner_availability_control, owner_availability_control),
         slot_step_minutes = coalesce(p_slot_step_minutes, slot_step_minutes)
   where school_id = p_school;
exception when check_violation then
  perform public.kwmt_fail('KWMT_INVALID_SETTINGS', sqlerrm);
end;
$$;

select public.kwmt_attach_standard_triggers('public.locations');
select public.kwmt_attach_standard_triggers('public.lesson_types');
select public.kwmt_attach_standard_triggers('public.school_settings');
