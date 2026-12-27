-- KWMT · base nova · 004_disponibilidade
-- Grade semanal de cada professor, bloqueios e horários extras, e quais
-- modalidades cada professor dá. A regra "owner_availability_control" da escola
-- decide se o proprietário não mexe, propõe (o professor aceita) ou altera direto.

-- ---------------------------------------------------------------- grade semanal
create table if not exists public.teacher_weekly_slots (
  id uuid primary key default gen_random_uuid(),
  school_id uuid not null,
  teacher_id uuid not null,
  weekday smallint not null check (weekday between 0 and 6), -- 0 = domingo
  start_time time not null,
  end_time time not null,
  location_id uuid,
  -- 'active' vale para a agenda; 'proposed' espera o professor aceitar.
  status text not null default 'active' check (status in ('active', 'proposed')),
  replaces_id uuid references public.teacher_weekly_slots (id) on delete cascade,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (school_id, teacher_id) references public.teachers (school_id, id) on delete cascade,
  foreign key (school_id, location_id) references public.locations (school_id, id),
  check (end_time > start_time)
);
-- O mesmo professor não pode ter dois horários ativos sobrepostos no mesmo dia da semana.
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'teacher_weekly_slots_no_overlap') then
    alter table public.teacher_weekly_slots add constraint teacher_weekly_slots_no_overlap
      exclude using gist (
        teacher_id with =,
        weekday with =,
        tsrange(date '2000-01-01' + start_time, date '2000-01-01' + end_time) with &&
      ) where (status = 'active');
  end if;
end $$;
create index if not exists idx_weekly_slots_teacher on public.teacher_weekly_slots (teacher_id, weekday) where status = 'active';
alter table public.teacher_weekly_slots enable row level security;

-- ---------------------------------------------------------------- bloqueios e extras
create table if not exists public.availability_exceptions (
  id uuid primary key default gen_random_uuid(),
  school_id uuid not null,
  teacher_id uuid not null,
  starts_at timestamptz not null,
  ends_at timestamptz not null,
  -- 'block' = indisponível (folga, viagem); 'extra' = disponível fora da grade.
  kind text not null check (kind in ('block', 'extra')),
  location_id uuid,
  reason text check (reason is null or length(reason) <= 200),
  status text not null default 'active' check (status in ('active', 'proposed')),
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (school_id, teacher_id) references public.teachers (school_id, id) on delete cascade,
  foreign key (school_id, location_id) references public.locations (school_id, id),
  check (ends_at > starts_at and ends_at - starts_at <= interval '62 days')
);
create index if not exists idx_exceptions_teacher_time
  on public.availability_exceptions using gist (teacher_id, tstzrange(starts_at, ends_at)) where status = 'active';
alter table public.availability_exceptions enable row level security;

-- ---------------------------------------------------------------- modalidades por professor
-- Professor sem nenhuma modalidade marcada pode dar TODAS as modalidades ativas.
create table if not exists public.teacher_lesson_types (
  school_id uuid not null,
  teacher_id uuid not null,
  lesson_type_id uuid not null,
  created_at timestamptz not null default now(),
  primary key (teacher_id, lesson_type_id),
  foreign key (school_id, teacher_id) references public.teachers (school_id, id) on delete cascade,
  foreign key (school_id, lesson_type_id) references public.lesson_types (school_id, id) on delete cascade
);
alter table public.teacher_lesson_types enable row level security;

create or replace function public.kwmt_teacher_teaches(p_teacher uuid, p_lesson_type uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select not exists (select 1 from public.teacher_lesson_types where teacher_id = p_teacher)
      or exists (select 1 from public.teacher_lesson_types where teacher_id = p_teacher and lesson_type_id = p_lesson_type);
$$;

-- ---------------------------------------------------------------- leitura (RLS)
drop policy if exists weekly_slots_select on public.teacher_weekly_slots;
create policy weekly_slots_select on public.teacher_weekly_slots
  for select to authenticated
  using (
    public.kwmt_has_role(school_id, array['owner'])
    or exists (select 1 from public.teachers t where t.id = teacher_id and t.user_id = auth.uid())
  );

drop policy if exists exceptions_select on public.availability_exceptions;
create policy exceptions_select on public.availability_exceptions
  for select to authenticated
  using (
    public.kwmt_has_role(school_id, array['owner'])
    or exists (select 1 from public.teachers t where t.id = teacher_id and t.user_id = auth.uid())
  );

drop policy if exists teacher_lesson_types_select on public.teacher_lesson_types;
create policy teacher_lesson_types_select on public.teacher_lesson_types
  for select to authenticated
  using (public.kwmt_has_role(school_id, array['owner', 'teacher', 'student']));

-- ---------------------------------------------------------------- quem pode mexer
-- Devolve 'active' (vale na hora) ou 'proposed' (espera o professor aceitar).
create or replace function public.kwmt_availability_write_status(p_teacher uuid, out o_school uuid, out o_status text)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := public.kwmt_require_user();
  v_teacher_user uuid;
  v_control text;
begin
  select t.school_id, t.user_id into o_school, v_teacher_user
    from public.teachers t where t.id = p_teacher and t.active;
  if o_school is null then perform public.kwmt_fail('KWMT_NOT_FOUND', 'professor'); end if;

  if v_teacher_user = v_user and public.kwmt_has_role(o_school, array['teacher']) then
    o_status := 'active';
    return;
  end if;
  if public.kwmt_has_role(o_school, array['owner']) then
    select owner_availability_control into v_control from public.school_settings where school_id = o_school;
    if v_control = 'direct' or v_teacher_user is null then
      o_status := 'active';  -- sem conta ligada, o professor não teria como aceitar
      return;
    elsif v_control = 'propose' then
      o_status := 'proposed';
      return;
    end if;
    perform public.kwmt_fail('KWMT_AVAILABILITY_TEACHER_ONLY', 'Nesta escola só o professor altera a própria grade.');
  end if;
  perform public.kwmt_fail('KWMT_NOT_ALLOWED');
end;
$$;

-- ---------------------------------------------------------------- funções
-- Inclui ou altera um horário da grade. Alterar no modo "propor" cria uma
-- proposta que substitui o horário original só quando o professor aceitar.
create or replace function public.save_weekly_slot(
  p_teacher uuid, p_id uuid, p_weekday int, p_start time, p_end time, p_location uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid;
  v_status text;
  v_id uuid;
begin
  select o_school, o_status into v_school, v_status from public.kwmt_availability_write_status(p_teacher);
  if p_start is null or p_end is null or p_end <= p_start then perform public.kwmt_fail('KWMT_INVALID_TIME_RANGE'); end if;
  if p_id is not null and not exists (
    select 1 from public.teacher_weekly_slots where id = p_id and teacher_id = p_teacher and status = 'active'
  ) then
    perform public.kwmt_fail('KWMT_NOT_FOUND', 'horário');
  end if;

  if v_status = 'active' and p_id is not null then
    update public.teacher_weekly_slots
       set weekday = p_weekday, start_time = p_start, end_time = p_end, location_id = p_location
     where id = p_id
    returning id into v_id;
  else
    insert into public.teacher_weekly_slots (school_id, teacher_id, weekday, start_time, end_time, location_id, status, replaces_id)
    values (v_school, p_teacher, p_weekday, p_start, p_end, p_location, v_status, case when v_status = 'proposed' then p_id end)
    returning id into v_id;
  end if;
  return v_id;
exception when exclusion_violation then
  perform public.kwmt_fail('KWMT_SLOT_OVERLAP', 'Já existe um horário nesse intervalo.');
  return null;
end;
$$;

create or replace function public.delete_weekly_slot(p_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_teacher uuid;
  v_status text;
begin
  select teacher_id into v_teacher from public.teacher_weekly_slots where id = p_id;
  if v_teacher is null then perform public.kwmt_fail('KWMT_NOT_FOUND', 'horário'); end if;
  select o_status into v_status from public.kwmt_availability_write_status(v_teacher);
  if v_status = 'proposed' then
    perform public.kwmt_fail('KWMT_AVAILABILITY_PROPOSE_ONLY', 'Nesta escola o proprietário só propõe mudanças na grade.');
  end if;
  delete from public.teacher_weekly_slots where id = p_id or replaces_id = p_id;
end;
$$;

create or replace function public.save_availability_exception(
  p_teacher uuid, p_id uuid, p_starts_at timestamptz, p_ends_at timestamptz, p_kind text,
  p_location uuid default null, p_reason text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid;
  v_status text;
  v_id uuid;
begin
  select o_school, o_status into v_school, v_status from public.kwmt_availability_write_status(p_teacher);
  if p_kind not in ('block', 'extra') then perform public.kwmt_fail('KWMT_INVALID_KIND', p_kind); end if;
  if p_starts_at is null or p_ends_at is null or p_ends_at <= p_starts_at then perform public.kwmt_fail('KWMT_INVALID_TIME_RANGE'); end if;
  if p_id is null then
    insert into public.availability_exceptions (school_id, teacher_id, starts_at, ends_at, kind, location_id, reason, status)
    values (v_school, p_teacher, p_starts_at, p_ends_at, p_kind, p_location, public.kwmt_clean(p_reason), v_status)
    returning id into v_id;
  else
    if v_status = 'proposed' then
      perform public.kwmt_fail('KWMT_AVAILABILITY_PROPOSE_ONLY', 'Proponha um novo bloqueio em vez de alterar.');
    end if;
    update public.availability_exceptions
       set starts_at = p_starts_at, ends_at = p_ends_at, kind = p_kind, location_id = p_location,
           reason = public.kwmt_clean(p_reason)
     where id = p_id and teacher_id = p_teacher
    returning id into v_id;
    if v_id is null then perform public.kwmt_fail('KWMT_NOT_FOUND', 'exceção'); end if;
  end if;
  return v_id;
exception when check_violation then
  perform public.kwmt_fail('KWMT_INVALID_TIME_RANGE', 'Período máximo de 62 dias.');
  return null;
end;
$$;

create or replace function public.delete_availability_exception(p_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_teacher uuid;
  v_status text;
  v_row_status text;
begin
  select teacher_id, status into v_teacher, v_row_status from public.availability_exceptions where id = p_id;
  if v_teacher is null then perform public.kwmt_fail('KWMT_NOT_FOUND', 'exceção'); end if;
  select o_status into v_status from public.kwmt_availability_write_status(v_teacher);
  if v_status = 'proposed' and v_row_status = 'active' then
    perform public.kwmt_fail('KWMT_AVAILABILITY_PROPOSE_ONLY');
  end if;
  delete from public.availability_exceptions where id = p_id;
end;
$$;

-- O professor aceita ou recusa uma proposta do proprietário.
create or replace function public.respond_availability_proposal(p_kind text, p_id uuid, p_accept boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := public.kwmt_require_user();
  v_teacher uuid;
  v_replaces uuid;
begin
  if p_kind = 'slot' then
    select s.teacher_id, s.replaces_id into v_teacher, v_replaces
      from public.teacher_weekly_slots s where s.id = p_id and s.status = 'proposed' for update;
  elsif p_kind = 'exception' then
    select e.teacher_id into v_teacher
      from public.availability_exceptions e where e.id = p_id and e.status = 'proposed' for update;
  else
    perform public.kwmt_fail('KWMT_INVALID_KIND', p_kind);
  end if;
  if v_teacher is null then perform public.kwmt_fail('KWMT_NOT_FOUND', 'proposta'); end if;
  if not exists (select 1 from public.teachers t where t.id = v_teacher and t.user_id = v_user) then
    perform public.kwmt_fail('KWMT_NOT_ALLOWED', 'Só o próprio professor responde a proposta.');
  end if;

  if not coalesce(p_accept, false) then
    if p_kind = 'slot' then delete from public.teacher_weekly_slots where id = p_id;
    else delete from public.availability_exceptions where id = p_id; end if;
    return;
  end if;

  if p_kind = 'slot' then
    -- Solta a ligação antes de apagar o horário antigo (senão a proposta iria junto).
    update public.teacher_weekly_slots set replaces_id = null where id = p_id;
    if v_replaces is not null then
      delete from public.teacher_weekly_slots where id = v_replaces;
    end if;
    update public.teacher_weekly_slots set status = 'active' where id = p_id;
  else
    update public.availability_exceptions set status = 'active' where id = p_id;
  end if;
exception when exclusion_violation then
  perform public.kwmt_fail('KWMT_SLOT_OVERLAP', 'A proposta se sobrepõe a outro horário da grade.');
end;
$$;

-- Define as modalidades que o professor dá (lista vazia = todas).
create or replace function public.set_teacher_lesson_types(p_teacher uuid, p_lesson_types uuid[])
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid;
begin
  select school_id into v_school from public.teachers where id = p_teacher;
  if v_school is null then perform public.kwmt_fail('KWMT_NOT_FOUND', 'professor'); end if;
  perform public.kwmt_require_owner(v_school);
  if exists (
    select 1 from unnest(coalesce(p_lesson_types, '{}')) x(id)
    where not exists (select 1 from public.lesson_types lt where lt.id = x.id and lt.school_id = v_school)
  ) then
    perform public.kwmt_fail('KWMT_NOT_FOUND', 'modalidade');
  end if;
  delete from public.teacher_lesson_types where teacher_id = p_teacher;
  insert into public.teacher_lesson_types (school_id, teacher_id, lesson_type_id)
  select distinct v_school, p_teacher, x.id from unnest(coalesce(p_lesson_types, '{}')) x(id);
end;
$$;

select public.kwmt_attach_standard_triggers('public.teacher_weekly_slots');
select public.kwmt_attach_standard_triggers('public.availability_exceptions');
select public.kwmt_attach_standard_triggers('public.teacher_lesson_types', false);
revoke all on function public.kwmt_availability_write_status(uuid) from public, anon, authenticated;
