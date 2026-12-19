-- =====================================================================
-- KWMT · 018 · Agendamento online (sem criar conta)
-- ---------------------------------------------------------------------
-- * school_booking_settings: endereço público (slug), liga/desliga,
--   WhatsApp, região, horário, dias, intervalo, antecedência mínima,
--   quantos dias à frente e prazo para pagar o Pix.
-- * public_bookings: reservas feitas pela página pública. Ficam
--   "aguardando pagamento" e seguram o horário até o prazo. O dono
--   confere o Pix e confirma: aí o aluno é cadastrado (ou reaproveitado
--   pelo celular), a aula entra na agenda com o professor escolhido e o
--   pagamento é registrado.
-- * Horários livres: dentro do horário da escola, respeitando a agenda
--   de todos os professores ativos e as reservas que estão segurando
--   horário.
-- * Funções públicas (sem login): página, horários, reservar e
--   acompanhar a reserva pelo código. Funções do dono: configurar,
--   listar, confirmar e cancelar.
-- Sem CASCADE. Não remove nada. Tabelas novas sem acesso direto.
-- =====================================================================

create table if not exists public.school_booking_settings (
  school_id uuid primary key references public.schools (id) on delete restrict,
  slug text not null unique
    check (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$' and length(slug) between 3 and 40),
  enabled boolean not null default false,
  whatsapp text check (whatsapp is null or whatsapp ~ '^55[0-9]{10,11}$'),
  region_label text check (region_label is null or length(region_label) <= 60),
  open_time time not null default '08:00',
  close_time time not null default '17:00',
  weekdays smallint[] not null default '{0,1,2,3,4,5,6}',
  slot_minutes integer not null default 60 check (slot_minutes in (30, 60, 90, 120)),
  min_notice_hours integer not null default 12 check (min_notice_hours between 0 and 72),
  max_days_ahead integer not null default 30 check (max_days_ahead between 1 and 90),
  hold_hours integer not null default 12 check (hold_hours between 1 and 48),
  location_id uuid,
  policy_text text check (policy_text is null or length(policy_text) <= 600),
  updated_at timestamptz not null default now(),
  constraint school_booking_settings_hours check (close_time > open_time),
  constraint school_booking_settings_days check (weekdays <@ '{0,1,2,3,4,5,6}'::smallint[] and cardinality(weekdays) between 1 and 7),
  constraint school_booking_settings_location_fkey foreign key (school_id, location_id)
    references public.school_locations (school_id, id) on delete restrict
);
alter table public.school_booking_settings enable row level security;
revoke all on public.school_booking_settings from public, anon, authenticated;

create table if not exists public.public_bookings (
  id uuid primary key default gen_random_uuid(),
  school_id uuid not null references public.schools (id) on delete restrict,
  token_hash text not null unique,
  lesson_type_id uuid not null,
  starts_at timestamptz not null,
  ends_at timestamptz not null,
  status text not null default 'awaiting_payment'
    check (status in ('awaiting_payment', 'confirmed', 'cancelled')),
  expires_at timestamptz not null,
  for_whom text not null check (for_whom in ('self', 'other')),
  student_name text not null check (length(student_name) between 2 and 80),
  contact_name text check (contact_name is null or length(contact_name) between 2 and 80),
  phone text not null check (phone ~ '^55[0-9]{10,11}$'),
  email text check (email is null or (length(email) <= 120 and position('@' in email) > 1)),
  profile jsonb not null default '{}'::jsonb,
  price numeric(10,2) not null check (price > 0),
  lesson_id uuid,
  student_id uuid,
  teacher_id uuid,
  created_at timestamptz not null default now(),
  confirmed_at timestamptz,
  confirmed_by uuid,
  cancelled_at timestamptz,
  cancel_reason text,
  constraint public_bookings_time check (ends_at > starts_at),
  constraint public_bookings_type_fkey foreign key (school_id, lesson_type_id)
    references public.lesson_types (school_id, id) on delete restrict,
  constraint public_bookings_lesson_fkey foreign key (school_id, lesson_id)
    references public.lessons (school_id, id) on delete restrict
);
create index if not exists public_bookings_school_idx on public.public_bookings (school_id, status, starts_at);
create index if not exists public_bookings_phone_idx on public.public_bookings (school_id, phone);
alter table public.public_bookings enable row level security;
revoke all on public.public_bookings from public, anon, authenticated;

-- ------------------------------------------------------------ apoio
-- Reserva que ainda segura o horário (aguardando pagamento e dentro do prazo).
create or replace function public.public_booking_state(p_status text, p_expires_at timestamptz)
returns text
language sql stable set search_path = ''
as $$ select case when p_status = 'awaiting_payment' and p_expires_at <= now() then 'expired' else p_status end $$;

-- Quantos professores sobram livres num intervalo (agenda + reservas segurando horário).
create or replace function public.booking_free_capacity(p_school uuid, p_start timestamptz, p_end timestamptz, p_ignore_booking uuid default null)
returns integer
language sql stable security definer set search_path = ''
as $$
  select (select count(*)::integer from public.teachers t
          where t.school_id = p_school and t.active = true
            and not exists (select 1 from public.lessons l
                            where l.teacher_id = t.id and l.status = 'scheduled'
                              and tstzrange(l.starts_at, l.ends_at, '[)') && tstzrange(p_start, p_end, '[)')))
       - (select count(*)::integer from public.public_bookings b
          where b.school_id = p_school and b.status = 'awaiting_payment' and b.expires_at > now()
            and b.id is distinct from p_ignore_booking
            and tstzrange(b.starts_at, b.ends_at, '[)') && tstzrange(p_start, p_end, '[)'))
$$;

-- Horários livres de um dia para um tipo de aula.
create or replace function public.booking_day_slots(p_school uuid, p_date date, p_duration integer)
returns table (starts_at timestamptz, ends_at timestamptz)
language sql stable security definer set search_path = ''
as $$
  select s.st, s.st + make_interval(mins => p_duration)
  from public.school_booking_settings c
  cross join lateral generate_series(
    (p_date + c.open_time) at time zone 'America/Sao_Paulo',
    (p_date + c.close_time) at time zone 'America/Sao_Paulo' - make_interval(mins => p_duration),
    make_interval(mins => c.slot_minutes)) as s(st)
  where c.school_id = p_school
    and extract(dow from p_date)::smallint = any(c.weekdays)
    and p_date <= (now() at time zone 'America/Sao_Paulo')::date + c.max_days_ahead
    and s.st >= now() + make_interval(hours => c.min_notice_hours)
    and public.booking_free_capacity(p_school, s.st, s.st + make_interval(mins => p_duration)) > 0
  order by s.st
$$;

create or replace function public.booking_school_by_slug(p_slug text)
returns public.school_booking_settings
language plpgsql stable security definer set search_path = ''
as $$
declare
  c public.school_booking_settings%rowtype;
begin
  select * into c from public.school_booking_settings s
  where s.slug = lower(trim(coalesce(p_slug, ''))) and s.enabled = true;
  if not found then raise exception 'Agendamento online indisponível para esta escola.'; end if;
  return c;
end;
$$;

create or replace function public.booking_school_pix(p_school uuid)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select case when s.school_id is null or not ('pix|direct' = any(s.enabled_methods))
                   or (s.pix_key is null and s.pix_link is null) then null
              else jsonb_build_object('pix_key_type', s.pix_key_type, 'pix_key', s.pix_key,
                                      'pix_holder', s.pix_holder, 'pix_link', s.pix_link) end
  from (select 1) x
  left join public.school_payment_settings s on s.school_id = p_school
$$;

create or replace function public.booking_default_policy()
returns text
language sql immutable set search_path = ''
as $$ select 'Remarcação sem custo com 24 horas ou mais de antecedência. Com menos de 24 horas, cobramos 50% da aula. Se não comparecer sem avisar, a aula é cobrada inteira. Se a escola cancelar por causa do mar ou da segurança, a remarcação é sem custo.'::text $$;

-- ------------------------------------------------------------ público (sem login)
create or replace function public.public_booking_page(p_slug text)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  c public.school_booking_settings%rowtype := public.booking_school_by_slug(p_slug);
  v_school public.schools%rowtype;
begin
  select * into v_school from public.schools s where s.id = c.school_id;
  return jsonb_build_object(
    'slug', c.slug,
    'school', coalesce(nullif(v_school.brand_name, ''), v_school.name),
    'logo_url', v_school.logo_url,
    'region', coalesce(c.region_label, nullif(concat_ws(' · ', v_school.city, v_school.state), '')),
    'open_time', to_char(c.open_time, 'HH24:MI'), 'close_time', to_char(c.close_time, 'HH24:MI'),
    'weekdays', to_jsonb(c.weekdays),
    'max_days_ahead', c.max_days_ahead, 'min_notice_hours', c.min_notice_hours, 'hold_hours', c.hold_hours,
    'has_whatsapp', c.whatsapp is not null,
    'policy', coalesce(c.policy_text, public.booking_default_policy()),
    'prices', coalesce((
      select jsonb_agg(jsonb_build_object('lesson_type_id', lt.id, 'audience', lt.audience,
                                          'price', lt.price, 'duration_minutes', lt.duration_minutes)
                       order by case lt.audience when 'adulto' then 1 else 2 end)
      from public.lesson_types lt
      where lt.school_id = c.school_id and lt.kind = 'avulsa' and lt.active = true and lt.price > 0), '[]'::jsonb));
end;
$$;

create or replace function public.public_booking_slots(p_slug text, p_date date, p_lesson_type_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  c public.school_booking_settings%rowtype := public.booking_school_by_slug(p_slug);
  v_duration integer;
begin
  select lt.duration_minutes into v_duration from public.lesson_types lt
  where lt.id = p_lesson_type_id and lt.school_id = c.school_id and lt.kind = 'avulsa' and lt.active = true;
  if v_duration is null then raise exception 'Escolha adulto ou criança.'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('starts_at', s.starts_at,
                                        'label', to_char(s.starts_at at time zone 'America/Sao_Paulo', 'HH24:MI'))
                     order by s.starts_at)
    from public.booking_day_slots(c.school_id, p_date, v_duration) s), '[]'::jsonb);
end;
$$;

create or replace function public.create_public_booking(p_slug text, p jsonb)
returns jsonb
language plpgsql volatile security definer set search_path = ''
as $$
declare
  c public.school_booking_settings%rowtype := public.booking_school_by_slug(p_slug);
  v_type public.lesson_types%rowtype;
  v_start timestamptz;
  v_end timestamptz;
  v_for text := coalesce(p ->> 'for_whom', 'self');
  v_name text := regexp_replace(trim(coalesce(p ->> 'student_name', '')), '\s+', ' ', 'g');
  v_contact text := nullif(regexp_replace(trim(coalesce(p ->> 'contact_name', '')), '\s+', ' ', 'g'), '');
  v_phone text;
  v_email text := nullif(lower(trim(coalesce(p ->> 'email', ''))), '');
  v_level text := p ->> 'level';
  v_weight numeric := nullif(p ->> 'weight_kg', '')::numeric;
  v_height numeric := nullif(p ->> 'height_cm', '')::numeric;
  v_board boolean := coalesce((p ->> 'has_board')::boolean, false);
  v_code text;
  v_id uuid;
  v_expires timestamptz;
begin
  if jsonb_typeof(p) <> 'object' then raise exception 'Dados do agendamento inválidos.'; end if;
  -- uma reserva por vez por escola: evita dois alunos no mesmo último horário
  perform pg_advisory_xact_lock(hashtextextended('kwmt_booking:' || c.school_id::text, 0));

  select * into v_type from public.lesson_types lt
  where lt.id = nullif(p ->> 'lesson_type_id', '')::uuid and lt.school_id = c.school_id
    and lt.kind = 'avulsa' and lt.active = true and lt.price > 0;
  if not found then raise exception 'Escolha adulto ou criança.'; end if;

  if v_for not in ('self', 'other') then raise exception 'Diga para quem é a aula.'; end if;
  if length(v_name) < 2 or length(v_name) > 80 then raise exception 'Informe o nome de quem vai para a água.'; end if;
  if v_for = 'other' and (v_contact is null or length(v_contact) > 80) then raise exception 'Informe o seu nome (responsável pelo agendamento).'; end if;
  if v_level is null or v_level not in ('nunca', 'poucas', 'em_pe', 'sozinho') then raise exception 'Conte a experiência no surf.'; end if;
  if v_weight is null or v_weight < 10 or v_weight > 200 then raise exception 'Informe o peso em kg (entre 10 e 200).'; end if;
  if v_height is null or v_height < 80 or v_height > 230 then raise exception 'Informe a altura em cm (entre 80 e 230).'; end if;
  if v_email is not null and (length(v_email) > 120 or v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$') then raise exception 'E-mail inválido.'; end if;
  v_phone := public.normalize_student_phone(p ->> 'phone');
  if v_phone is null then raise exception 'Informe um WhatsApp para a escola falar com você.'; end if;

  begin
    v_start := (p ->> 'starts_at')::timestamptz;
  exception when others then raise exception 'Escolha um horário.';
  end;
  if v_start is null then raise exception 'Escolha um horário.'; end if;
  v_end := v_start + make_interval(mins => v_type.duration_minutes);
  if not exists (select 1 from public.booking_day_slots(c.school_id, (v_start at time zone 'America/Sao_Paulo')::date, v_type.duration_minutes) s
                 where s.starts_at = v_start) then
    raise exception 'Esse horário não está mais disponível. Escolha outro.';
  end if;

  if (select count(*) from public.public_bookings b
      where b.school_id = c.school_id and b.phone = v_phone
        and b.status = 'awaiting_payment' and b.expires_at > now()) >= 2 then
    raise exception 'Este WhatsApp já tem 2 agendamentos aguardando pagamento. Pague ou fale com a escola antes de marcar outro.';
  end if;
  if (select count(*) from public.public_bookings b
      where b.school_id = c.school_id and b.status = 'awaiting_payment' and b.expires_at > now()) >= 40 then
    raise exception 'A escola está com muitos agendamentos aguardando. Fale com a escola pelo WhatsApp.';
  end if;

  v_code := upper(encode(extensions.gen_random_bytes(6), 'hex'));
  v_expires := least(now() + make_interval(hours => c.hold_hours), v_start);

  insert into public.public_bookings (school_id, token_hash, lesson_type_id, starts_at, ends_at, expires_at,
                                      for_whom, student_name, contact_name, phone, email, profile, price)
  values (c.school_id, encode(extensions.digest(v_code, 'sha256'), 'hex'), v_type.id, v_start, v_end, v_expires,
          v_for, v_name, case when v_for = 'other' then v_contact end, v_phone, v_email,
          jsonb_build_object('level', v_level, 'weight_kg', v_weight, 'height_cm', v_height,
                             'has_board', v_board, 'audience', v_type.audience),
          v_type.price)
  returning id into v_id;

  return jsonb_build_object('code', v_code) || public.public_booking_status(v_code);
end;
$$;

create or replace function public.public_booking_status(p_code text)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  b public.public_bookings%rowtype;
  c public.school_booking_settings%rowtype;
  v_school text;
  v_teacher text;
  v_state text;
begin
  select * into b from public.public_bookings x
  where x.token_hash = encode(extensions.digest(upper(regexp_replace(coalesce(p_code, ''), '[^0-9A-Fa-f]', '', 'g')), 'sha256'), 'hex');
  if not found then raise exception 'Agendamento não encontrado. Confira o link.'; end if;
  select * into c from public.school_booking_settings s where s.school_id = b.school_id;
  select coalesce(nullif(s.brand_name, ''), s.name) into v_school from public.schools s where s.id = b.school_id;
  select t.name into v_teacher from public.teachers t where t.id = b.teacher_id;
  v_state := public.public_booking_state(b.status, b.expires_at);
  return jsonb_build_object(
    'status', v_state, 'school', v_school, 'slug', c.slug,
    'starts_at', b.starts_at, 'ends_at', b.ends_at,
    'date_label', to_char(b.starts_at at time zone 'America/Sao_Paulo', 'DD/MM'),
    'time_label', to_char(b.starts_at at time zone 'America/Sao_Paulo', 'HH24:MI'),
    'student_name', b.student_name, 'audience', b.profile ->> 'audience', 'price', b.price,
    'expires_at', b.expires_at, 'teacher', case when v_state = 'confirmed' then v_teacher end,
    'pix', case when v_state = 'awaiting_payment' then public.booking_school_pix(b.school_id) end,
    'whatsapp', case when v_state in ('awaiting_payment', 'confirmed') then c.whatsapp end,
    'policy', coalesce(c.policy_text, public.booking_default_policy()));
end;
$$;

-- ------------------------------------------------------------ dono
create or replace function public.booking_slug_suggestion(p_name text)
returns text
language sql immutable set search_path = ''
as $$
  select left(trim(both '-' from regexp_replace(
           translate(lower(coalesce(p_name, 'escola')), 'áàâãäéèêëíìîïóòôõöúùûüçñ', 'aaaaaeeeeiiiiooooouuuucn'),
           '[^a-z0-9]+', '-', 'g')), 40)
$$;

create or replace function public.get_booking_settings()
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  c public.school_booking_settings%rowtype;
  v_name text;
begin
  select coalesce(nullif(s.brand_name, ''), s.name) into v_name from public.schools s where s.id = v_school;
  select * into c from public.school_booking_settings s where s.school_id = v_school;
  if not found then
    return jsonb_build_object('exists', false, 'enabled', false,
      'slug', public.booking_slug_suggestion(v_name), 'whatsapp', null, 'region_label', null,
      'open_time', '08:00', 'close_time', '17:00', 'weekdays', '[0,1,2,3,4,5,6]'::jsonb,
      'slot_minutes', 60, 'min_notice_hours', 12, 'max_days_ahead', 30, 'hold_hours', 12,
      'location_id', null, 'policy_text', public.booking_default_policy(), 'school', v_name);
  end if;
  return jsonb_build_object('exists', true, 'enabled', c.enabled, 'slug', c.slug, 'whatsapp', c.whatsapp,
    'region_label', c.region_label, 'open_time', to_char(c.open_time, 'HH24:MI'), 'close_time', to_char(c.close_time, 'HH24:MI'),
    'weekdays', to_jsonb(c.weekdays), 'slot_minutes', c.slot_minutes, 'min_notice_hours', c.min_notice_hours,
    'max_days_ahead', c.max_days_ahead, 'hold_hours', c.hold_hours, 'location_id', c.location_id,
    'policy_text', coalesce(c.policy_text, public.booking_default_policy()), 'school', v_name);
end;
$$;

create or replace function public.save_booking_settings(p jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_slug text := lower(trim(coalesce(p ->> 'slug', '')));
  v_open time;
  v_close time;
  v_days smallint[];
  v_whats text;
  v_location uuid := nullif(p ->> 'location_id', '')::uuid;
  v_enabled boolean := coalesce((p ->> 'enabled')::boolean, false);
begin
  if v_slug !~ '^[a-z0-9]+(-[a-z0-9]+)*$' or length(v_slug) < 3 or length(v_slug) > 40 then
    raise exception 'O endereço da página usa só letras minúsculas, números e hífen (3 a 40).';
  end if;
  if exists (select 1 from public.school_booking_settings s where s.slug = v_slug and s.school_id <> v_school) then
    raise exception 'Esse endereço já está em uso por outra escola. Escolha outro.';
  end if;
  begin
    v_open := (p ->> 'open_time')::time; v_close := (p ->> 'close_time')::time;
  exception when others then raise exception 'Horário de funcionamento inválido.';
  end;
  if v_open is null or v_close is null or v_close <= v_open then raise exception 'O horário de fechar precisa ser depois do de abrir.'; end if;
  select array_agg(distinct d::smallint order by d::smallint) into v_days
  from jsonb_array_elements_text(coalesce(p -> 'weekdays', '[]'::jsonb)) d where d ~ '^[0-6]$';
  if v_days is null then raise exception 'Escolha pelo menos um dia da semana.'; end if;
  v_whats := public.normalize_student_phone(p ->> 'whatsapp');
  if v_enabled and v_whats is null then raise exception 'Informe o WhatsApp da escola para receber os comprovantes.'; end if;
  if v_location is not null and not exists (select 1 from public.school_locations l
                                            where l.id = v_location and l.school_id = v_school and l.active) then
    raise exception 'Escolha um local ativo da escola.';
  end if;
  if v_enabled and v_location is null and not exists (select 1 from public.school_locations l where l.school_id = v_school and l.active) then
    raise exception 'Cadastre um local de atendimento antes de ligar o agendamento online.';
  end if;
  if v_enabled and not exists (select 1 from public.lesson_types lt where lt.school_id = v_school and lt.kind = 'avulsa' and lt.active and lt.price > 0) then
    raise exception 'Defina o preço da aula avulsa (adulto ou criança) antes de ligar o agendamento online.';
  end if;

  insert into public.school_booking_settings as s (school_id, slug, enabled, whatsapp, region_label, open_time, close_time,
                                                   weekdays, slot_minutes, min_notice_hours, max_days_ahead, hold_hours,
                                                   location_id, policy_text, updated_at)
  values (v_school, v_slug, v_enabled, v_whats, nullif(trim(coalesce(p ->> 'region_label', '')), ''), v_open, v_close, v_days,
          coalesce((p ->> 'slot_minutes')::integer, 60), coalesce((p ->> 'min_notice_hours')::integer, 12),
          coalesce((p ->> 'max_days_ahead')::integer, 30), coalesce((p ->> 'hold_hours')::integer, 12),
          v_location, nullif(trim(coalesce(p ->> 'policy_text', '')), ''), now())
  on conflict (school_id) do update set
    slug = excluded.slug, enabled = excluded.enabled, whatsapp = excluded.whatsapp, region_label = excluded.region_label,
    open_time = excluded.open_time, close_time = excluded.close_time, weekdays = excluded.weekdays,
    slot_minutes = excluded.slot_minutes, min_notice_hours = excluded.min_notice_hours,
    max_days_ahead = excluded.max_days_ahead, hold_hours = excluded.hold_hours,
    location_id = excluded.location_id, policy_text = excluded.policy_text, updated_at = now();
  return public.get_booking_settings();
end;
$$;

create or replace function public.list_public_bookings(p_limit integer default 60)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
begin
  return coalesce((
    select jsonb_agg(x order by (x ->> 'status') <> 'awaiting_payment', x ->> 'starts_at')
    from (
      select jsonb_build_object(
        'id', b.id, 'status', public.public_booking_state(b.status, b.expires_at),
        'starts_at', b.starts_at, 'ends_at', b.ends_at, 'expires_at', b.expires_at, 'created_at', b.created_at,
        'for_whom', b.for_whom, 'student_name', b.student_name, 'contact_name', b.contact_name,
        'phone', b.phone, 'email', b.email, 'profile', b.profile, 'price', b.price,
        'audience', lt.audience, 'teacher', t.name, 'lesson_id', b.lesson_id, 'cancel_reason', b.cancel_reason,
        'free_teachers', case when b.status = 'awaiting_payment' then coalesce((
          select jsonb_agg(jsonb_build_object('id', tt.id, 'name', tt.name) order by tt.name)
          from public.teachers tt
          where tt.school_id = b.school_id and tt.active
            and not exists (select 1 from public.lessons l where l.teacher_id = tt.id and l.status = 'scheduled'
                              and tstzrange(l.starts_at, l.ends_at, '[)') && tstzrange(b.starts_at, b.ends_at, '[)'))), '[]'::jsonb) end
      ) as x
      from public.public_bookings b
      join public.lesson_types lt on lt.school_id = b.school_id and lt.id = b.lesson_type_id
      left join public.teachers t on t.id = b.teacher_id
      where b.school_id = v_school
        and (b.status = 'awaiting_payment' or b.starts_at > now() - interval '30 days')
      order by b.created_at desc
      limit greatest(1, least(coalesce(p_limit, 60), 200))
    ) q
  ), '[]'::jsonb);
end;
$$;

create or replace function public.confirm_public_booking(p_booking_id uuid, p_teacher_id uuid, p_payment_method text default 'pix')
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  b public.public_bookings%rowtype;
  c public.school_booking_settings%rowtype;
  v_location uuid;
  v_student uuid;
  v_lesson uuid;
  v_quote jsonb;
  v_note text;
  v_level text;
begin
  select * into b from public.public_bookings x where x.id = p_booking_id and x.school_id = v_school for update;
  if not found then raise exception 'Agendamento não encontrado nesta escola.'; end if;
  if b.status <> 'awaiting_payment' then raise exception 'Este agendamento já foi confirmado ou cancelado.'; end if;
  if b.starts_at <= now() then raise exception 'O horário deste agendamento já passou. Cancele e combine outro horário.'; end if;
  if p_payment_method is null or p_payment_method not in ('cash','pix','credit_card','debit_card','bank_transfer','other') then
    raise exception 'Informe a forma de pagamento.';
  end if;
  if not exists (select 1 from public.teachers t where t.id = p_teacher_id and t.school_id = v_school and t.active) then
    raise exception 'Escolha um professor ativo da escola.';
  end if;

  select * into c from public.school_booking_settings s where s.school_id = v_school;
  v_location := coalesce(c.location_id, (select l.id from public.school_locations l
                                         where l.school_id = v_school and l.active
                                         order by l.is_primary desc, l.created_at limit 1));
  if v_location is null then raise exception 'Cadastre um local de atendimento ativo.'; end if;

  v_student := public.resolve_owner_student(v_school, null, b.student_name, b.phone);

  insert into public.lessons (school_id, student_id, teacher_id, starts_at, ends_at, status, lesson_type_id, location_id)
  values (v_school, v_student, p_teacher_id, b.starts_at, b.ends_at, 'scheduled', b.lesson_type_id, v_location)
  returning id into v_lesson;

  v_quote := public.compute_payment_quote(b.price, public.school_fee_rate(v_school, 'direct', p_payment_method, 1));
  insert into public.lesson_receipts (school_id, lesson_id, student_id, amount, payment_method,
                                      payment_channel, installments, fee_rate, charged_amount, fee_amount)
  values (v_school, v_lesson, v_student, b.price, p_payment_method, 'direct', 1,
          (v_quote ->> 'rate')::numeric, (v_quote ->> 'charged')::numeric, (v_quote ->> 'fee')::numeric);

  v_level := case b.profile ->> 'level' when 'nunca' then 'nunca surfou' when 'poucas' then 'surfou poucas vezes'
                                         when 'em_pe' then 'já fica em pé' when 'sozinho' then 'surfa sozinho' end;
  v_note := 'Agendamento online ' || to_char(now() at time zone 'America/Sao_Paulo', 'DD/MM/YYYY') || ': ' ||
            coalesce(v_level, '-') || ', ' || coalesce(b.profile ->> 'weight_kg', '?') || ' kg, ' ||
            coalesce(b.profile ->> 'height_cm', '?') || ' cm, ' ||
            case when (b.profile ->> 'has_board')::boolean then 'tem prancha' else 'sem prancha' end ||
            case when b.contact_name is not null then '. Responsável: ' || b.contact_name else '' end ||
            case when b.email is not null then '. E-mail: ' || b.email else '' end;
  insert into public.student_private_details (student_id, school_id, notes)
  values (v_student, v_school, v_note)
  on conflict (student_id) do update
    set notes = left(coalesce(public.student_private_details.notes || E'\n', '') || excluded.notes, 4000);

  update public.public_bookings
  set status = 'confirmed', lesson_id = v_lesson, student_id = v_student, teacher_id = p_teacher_id,
      confirmed_at = now(), confirmed_by = auth.uid()
  where id = b.id;

  return jsonb_build_object('lesson_id', v_lesson, 'student_id', v_student, 'student', public.student_summary(v_student));
end;
$$;

create or replace function public.cancel_public_booking(p_booking_id uuid, p_reason text default null)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
begin
  update public.public_bookings
  set status = 'cancelled', cancelled_at = now(),
      cancel_reason = coalesce(nullif(trim(p_reason), ''), 'Cancelado pela escola')
  where id = p_booking_id and school_id = v_school and status = 'awaiting_payment';
  if not found then raise exception 'Só dá para cancelar agendamento que ainda aguarda pagamento.'; end if;
end;
$$;

-- ------------------------------------------------------------ permissões
revoke all on function public.public_booking_state(text, timestamptz) from public, anon, authenticated;
revoke all on function public.booking_free_capacity(uuid, timestamptz, timestamptz, uuid) from public, anon, authenticated;
revoke all on function public.booking_day_slots(uuid, date, integer) from public, anon, authenticated;
revoke all on function public.booking_school_by_slug(text) from public, anon, authenticated;
revoke all on function public.booking_school_pix(uuid) from public, anon, authenticated;
revoke all on function public.booking_default_policy() from public, anon, authenticated;
revoke all on function public.booking_slug_suggestion(text) from public, anon, authenticated;

revoke all on function public.public_booking_page(text) from public;
revoke all on function public.public_booking_slots(text, date, uuid) from public;
revoke all on function public.create_public_booking(text, jsonb) from public;
revoke all on function public.public_booking_status(text) from public;
grant execute on function public.public_booking_page(text) to anon, authenticated;
grant execute on function public.public_booking_slots(text, date, uuid) to anon, authenticated;
grant execute on function public.create_public_booking(text, jsonb) to anon, authenticated;
grant execute on function public.public_booking_status(text) to anon, authenticated;

revoke all on function public.get_booking_settings() from public, anon;
revoke all on function public.save_booking_settings(jsonb) from public, anon;
revoke all on function public.list_public_bookings(integer) from public, anon;
revoke all on function public.confirm_public_booking(uuid, uuid, text) from public, anon;
revoke all on function public.cancel_public_booking(uuid, text) from public, anon;
grant execute on function public.get_booking_settings() to authenticated;
grant execute on function public.save_booking_settings(jsonb) to authenticated;
grant execute on function public.list_public_bookings(integer) to authenticated;
grant execute on function public.confirm_public_booking(uuid, uuid, text) to authenticated;
grant execute on function public.cancel_public_booking(uuid, text) to authenticated;
