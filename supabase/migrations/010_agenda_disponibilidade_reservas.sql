-- KWMT migration 010: disponibilidade, regras de reserva, reserva atômica,
-- cancelamento/remarcação, contexto multi-escola, telefone e correções dos testes.
--
-- Banco oficial: kwmt-sistema-staging (lttjqhnwaerwaqxuhgyh).
-- Natureza: SOMENTE ADITIVA. Cria tabelas/colunas/funções novas e substitui o
-- corpo de funções e políticas existentes. Não apaga linhas, não altera valores
-- existentes, não remove colunas nem tabelas.
-- Pré-requisito: migrations 001–009 aplicadas e backup 01_backup_antes_010.sql feito.
-- Executa tudo numa transação: se qualquer parte falhar, nada é aplicado.

begin;

-- ---------------------------------------------------------------------------
-- 1. Regras de reserva por escola
-- ---------------------------------------------------------------------------
create table if not exists public.school_booking_settings (
  school_id uuid primary key references public.schools(id) on delete cascade,
  booking_mode text not null default 'request' check (booking_mode in ('request','auto')),
  require_package boolean not null default false,
  min_notice_minutes integer not null default 120 check (min_notice_minutes between 0 and 10080),
  max_advance_days integer not null default 60 check (max_advance_days between 1 and 365),
  cancel_deadline_hours integer not null default 24 check (cancel_deadline_hours between 0 and 720),
  slot_step_minutes integer not null default 60 check (slot_step_minutes in (15,20,30,60,90,120)),
  teacher_manages_availability boolean not null default false,
  timezone text not null default 'America/Sao_Paulo',
  updated_at timestamptz not null default now()
);

-- Valores efetivos (padrões quando a escola ainda não salvou regras).
create or replace function public.kwmt_school_settings(p_school_id uuid)
returns public.school_booking_settings
language sql stable security definer
set search_path = ''
as $$
  select coalesce(
    (select s from public.school_booking_settings s where s.school_id = p_school_id),
    row(p_school_id, 'request', false, 120, 60, 24, 60, false, 'America/Sao_Paulo', now())::public.school_booking_settings
  );
$$;
revoke all on function public.kwmt_school_settings(uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 2. Disponibilidade semanal, bloqueios/aberturas e modalidades por professor
-- ---------------------------------------------------------------------------
create table if not exists public.teacher_availability (
  id uuid primary key default gen_random_uuid(),
  school_id uuid not null references public.schools(id) on delete cascade,
  teacher_id uuid not null,
  location_id uuid,
  weekday smallint not null check (weekday between 0 and 6),   -- 0 = domingo
  start_time time not null,
  end_time time not null,
  valid_from date,
  valid_until date,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  check (end_time > start_time),
  check (valid_until is null or valid_from is null or valid_until >= valid_from),
  foreign key (school_id, teacher_id) references public.teachers(school_id, id) on delete cascade,
  foreign key (school_id, location_id) references public.school_locations(school_id, id) on delete cascade
);
create index if not exists idx_teacher_availability_lookup
  on public.teacher_availability(school_id, teacher_id, weekday) where active;

create table if not exists public.availability_exceptions (
  id uuid primary key default gen_random_uuid(),
  school_id uuid not null references public.schools(id) on delete cascade,
  teacher_id uuid,                       -- nulo = vale para a escola toda (só bloqueio)
  location_id uuid,                      -- nulo = qualquer local
  kind text not null check (kind in ('block','extra')),
  starts_at timestamptz not null,
  ends_at timestamptz not null,
  reason text,
  created_by uuid references auth.users(id),
  created_at timestamptz not null default now(),
  check (ends_at > starts_at),
  check (kind = 'block' or teacher_id is not null),
  foreign key (school_id, teacher_id) references public.teachers(school_id, id) on delete cascade,
  foreign key (school_id, location_id) references public.school_locations(school_id, id) on delete cascade
);
create index if not exists idx_availability_exceptions_range
  on public.availability_exceptions(school_id, starts_at, ends_at);

-- Sem linhas para um professor = ele atende todas as modalidades (compatível com o atual).
create table if not exists public.teacher_lesson_types (
  school_id uuid not null references public.schools(id) on delete cascade,
  teacher_id uuid not null,
  lesson_type_id uuid not null,
  primary key (school_id, teacher_id, lesson_type_id),
  foreign key (school_id, teacher_id) references public.teachers(school_id, id) on delete cascade,
  foreign key (school_id, lesson_type_id) references public.lesson_types(school_id, id) on delete cascade
);

-- ---------------------------------------------------------------------------
-- 3. Telefone/WhatsApp e dados de cancelamento (colunas novas, todas opcionais)
-- ---------------------------------------------------------------------------
alter table public.profiles add column if not exists phone text;
alter table public.profiles add column if not exists whatsapp boolean not null default true;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'profiles_phone_e164') then
    alter table public.profiles add constraint profiles_phone_e164
      check (phone is null or phone ~ '^\+[1-9][0-9]{9,14}$');
  end if;
end $$;

alter table public.lessons add column if not exists cancelled_at timestamptz;
alter table public.lessons add column if not exists cancelled_by uuid references auth.users(id);
alter table public.lessons add column if not exists cancel_reason text;

-- ---------------------------------------------------------------------------
-- 4. Permissões (RLS) das tabelas novas
-- ---------------------------------------------------------------------------
alter table public.school_booking_settings enable row level security;
alter table public.teacher_availability enable row level security;
alter table public.availability_exceptions enable row level security;
alter table public.teacher_lesson_types enable row level security;
revoke all on public.school_booking_settings, public.teacher_availability,
  public.availability_exceptions, public.teacher_lesson_types from anon;
grant select, insert, update on public.school_booking_settings to authenticated;
grant select, insert, update, delete on public.teacher_availability,
  public.availability_exceptions, public.teacher_lesson_types to authenticated;

-- Professor vinculado pode editar a própria disponibilidade só se a escola permitir.
create or replace function public.can_manage_teacher_availability(p_school_id uuid, p_teacher_id uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select public.is_school_owner(p_school_id)
      or (public.is_assigned_teacher(p_teacher_id)
          and (public.kwmt_school_settings(p_school_id)).teacher_manages_availability);
$$;
revoke all on function public.can_manage_teacher_availability(uuid, uuid) from public, anon;
grant execute on function public.can_manage_teacher_availability(uuid, uuid) to authenticated;

drop policy if exists "members read booking settings" on public.school_booking_settings;
create policy "members read booking settings" on public.school_booking_settings
  for select to authenticated using (
    public.is_school_member(school_id)
    or exists (select 1 from public.student_accounts a
               where a.school_id = school_booking_settings.school_id and a.user_id = auth.uid() and a.active));
drop policy if exists "owner writes booking settings" on public.school_booking_settings;
create policy "owner writes booking settings" on public.school_booking_settings
  for insert to authenticated with check (public.is_school_owner(school_id));
drop policy if exists "owner updates booking settings" on public.school_booking_settings;
create policy "owner updates booking settings" on public.school_booking_settings
  for update to authenticated using (public.is_school_owner(school_id)) with check (public.is_school_owner(school_id));

drop policy if exists "staff read availability" on public.teacher_availability;
create policy "staff read availability" on public.teacher_availability
  for select to authenticated using (public.is_school_owner(school_id) or public.is_assigned_teacher(teacher_id));
drop policy if exists "manage availability" on public.teacher_availability;
create policy "manage availability" on public.teacher_availability
  for all to authenticated
  using (public.can_manage_teacher_availability(school_id, teacher_id))
  with check (public.can_manage_teacher_availability(school_id, teacher_id));

drop policy if exists "staff read exceptions" on public.availability_exceptions;
create policy "staff read exceptions" on public.availability_exceptions
  for select to authenticated using (
    public.is_school_owner(school_id)
    or (teacher_id is null and public.is_school_member(school_id))
    or public.is_assigned_teacher(teacher_id));
drop policy if exists "manage exceptions" on public.availability_exceptions;
create policy "manage exceptions" on public.availability_exceptions
  for all to authenticated
  using (public.is_school_owner(school_id)
         or (teacher_id is not null and public.can_manage_teacher_availability(school_id, teacher_id)))
  with check (public.is_school_owner(school_id)
         or (teacher_id is not null and public.can_manage_teacher_availability(school_id, teacher_id)));

drop policy if exists "staff read teacher lesson types" on public.teacher_lesson_types;
create policy "staff read teacher lesson types" on public.teacher_lesson_types
  for select to authenticated using (public.is_school_owner(school_id) or public.is_assigned_teacher(teacher_id));
drop policy if exists "owner manages teacher lesson types" on public.teacher_lesson_types;
create policy "owner manages teacher lesson types" on public.teacher_lesson_types
  for all to authenticated using (public.is_school_owner(school_id)) with check (public.is_school_owner(school_id));

drop trigger if exists trg_audit_teacher_availability on public.teacher_availability;
create trigger trg_audit_teacher_availability after insert or update or delete on public.teacher_availability
for each row execute function public.write_kwmt_audit_log();
drop trigger if exists trg_audit_availability_exceptions on public.availability_exceptions;
create trigger trg_audit_availability_exceptions after insert or update or delete on public.availability_exceptions
for each row execute function public.write_kwmt_audit_log();

-- ---------------------------------------------------------------------------
-- 5. Correções encontradas nos testes
-- ---------------------------------------------------------------------------
-- 5a. Professor vê o nome do aluno que enviou solicitação para ele.
drop policy if exists "assigned teacher reads requesting students" on public.students;
create policy "assigned teacher reads requesting students" on public.students
  for select to authenticated using (
    exists (select 1 from public.booking_requests r
            where r.school_id = students.school_id and r.student_id = students.id
              and public.is_assigned_teacher(r.teacher_id)));

-- 5b. Aluno vê só as ofertas dos pacotes que ele possui (não a tabela de preços inteira).
drop policy if exists "student reads active package offers" on public.package_offers;
drop policy if exists "student reads own package offers" on public.package_offers;
create policy "student reads own package offers" on public.package_offers
  for select to authenticated using (
    exists (select 1 from public.student_packages sp
            where sp.school_id = package_offers.school_id and sp.package_offer_id = package_offers.id
              and public.is_linked_student(sp.student_id)));

-- 5c. Convite de professor não pode rebaixar o proprietário (falha C4).
create or replace function public.claim_teacher_access(invite_code text)
returns jsonb
language plpgsql security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_email text := lower(trim(coalesce(auth.jwt() ->> 'email', '')));
  v_invite public.teacher_access_invites%rowtype;
begin
  if v_user_id is null then raise exception 'Entre na sua conta para usar o convite'; end if;
  if nullif(trim(invite_code), '') is null then raise exception 'Informe o código do convite'; end if;
  select * into v_invite
  from public.teacher_access_invites i
  where i.token_hash = encode(extensions.digest(upper(trim(invite_code)), 'sha256'), 'hex')
    and i.claimed_at is null and i.expires_at > now()
  for update;
  if not found then raise exception 'Convite inválido, expirado ou já utilizado'; end if;
  if v_invite.email <> v_email then raise exception 'Entre com o mesmo e-mail que recebeu o convite'; end if;
  if exists (select 1 from public.school_members m
             where m.school_id = v_invite.school_id and m.user_id = v_user_id and m.role = 'owner') then
    raise exception 'O proprietário da escola não pode aceitar convite de professor da própria escola';
  end if;
  if exists (select 1 from public.teachers t where t.user_id = v_user_id and t.school_id = v_invite.school_id) then
    raise exception 'Esta conta já está vinculada a um professor desta escola';
  end if;

  update public.teachers set user_id = v_user_id
  where id = v_invite.teacher_id and school_id = v_invite.school_id and user_id is null;
  if not found then raise exception 'Este cadastro de professor não está mais disponível para o convite'; end if;

  insert into public.school_members(school_id, user_id, role, active)
  values (v_invite.school_id, v_user_id, 'teacher', true)
  on conflict (school_id, user_id) do update set active = true
    where public.school_members.role = 'teacher';
  if not exists (select 1 from public.school_members m
                 where m.school_id = v_invite.school_id and m.user_id = v_user_id and m.role = 'teacher') then
    raise exception 'Não foi possível vincular esta conta como professor';
  end if;

  update public.teacher_access_invites set claimed_at = now() where token_hash = v_invite.token_hash;
  return jsonb_build_object('school_id', v_invite.school_id, 'teacher_id', v_invite.teacher_id);
end;
$$;

-- 5d. Auditoria passa a registrar o que mudou (antes/depois), não só que mudou.
create or replace function public.write_kwmt_audit_log()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old jsonb;
  v_new jsonb;
  v_details jsonb := '{}'::jsonb;
  v_key text;
begin
  if tg_op in ('UPDATE','DELETE') then v_old := to_jsonb(old); end if;
  if tg_op in ('UPDATE','INSERT') then v_new := to_jsonb(new); end if;
  if tg_op = 'UPDATE' then
    for v_key in select jsonb_object_keys(v_new) loop
      if v_old -> v_key is distinct from v_new -> v_key then
        v_details := v_details || jsonb_build_object(v_key, jsonb_build_object('antes', v_old -> v_key, 'depois', v_new -> v_key));
      end if;
    end loop;
    v_details := jsonb_build_object('alteracoes', v_details);
  elsif tg_op = 'DELETE' then
    v_details := jsonb_build_object('registro_removido', v_old);
  else
    v_details := jsonb_build_object('registro_criado', v_new);
  end if;

  insert into public.audit_logs(school_id, actor_id, action, entity_table, entity_id, details)
  values (coalesce(v_new ->> 'school_id', v_old ->> 'school_id')::uuid, auth.uid(),
          case tg_op when 'DELETE' then 'deleted' when 'UPDATE' then 'updated' else 'created' end,
          tg_table_name, coalesce(v_new ->> 'id', v_old ->> 'id'), v_details);

  if tg_op = 'DELETE' then return old; end if;
  return new;
end;
$$;
revoke all on function public.write_kwmt_audit_log() from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 6. Funções de apoio
-- ---------------------------------------------------------------------------
-- Aulas livres de um pacote = compradas − usadas − agendadas − pedidas (pendentes).
create or replace function public.package_free_lessons(p_package_id uuid, p_ignore_request uuid default null)
returns integer
language sql stable security definer
set search_path = ''
as $$
  select sp.lessons_purchased - sp.lessons_used
         - (select count(*) from public.lessons l
            where l.student_package_id = sp.id and l.school_id = sp.school_id and l.status = 'scheduled')::int
         - (select count(*) from public.booking_requests r
            where r.student_package_id = sp.id and r.school_id = sp.school_id and r.status = 'pending'
              and r.id is distinct from p_ignore_request)::int
  from public.student_packages sp where sp.id = p_package_id;
$$;
revoke all on function public.package_free_lessons(uuid, uuid) from public, anon, authenticated;

-- Saldo dos pacotes para o aluno (os seus) ou o proprietário (os da escola).
create or replace function public.get_package_balances(p_school_id uuid, p_student_id uuid default null)
returns table(package_id uuid, student_id uuid, offer_name text, lessons_purchased integer, lessons_used integer,
              lessons_scheduled integer, lessons_requested integer, lessons_free integer,
              expires_at timestamptz, status text)
language plpgsql stable security definer
set search_path = ''
as $$
declare v_student uuid;
begin
  if public.is_school_owner(p_school_id) then
    v_student := p_student_id;
  else
    select a.student_id into v_student from public.student_accounts a
    where a.user_id = auth.uid() and a.school_id = p_school_id and a.active;
    if not found then raise exception 'Sem acesso aos pacotes desta escola'; end if;
  end if;
  return query
  select sp.id, sp.student_id, o.name, sp.lessons_purchased, sp.lessons_used,
         (select count(*)::int from public.lessons l where l.student_package_id = sp.id and l.status = 'scheduled'),
         (select count(*)::int from public.booking_requests r where r.student_package_id = sp.id and r.status = 'pending'),
         greatest(public.package_free_lessons(sp.id), 0),
         sp.expires_at, sp.status
  from public.student_packages sp
  left join public.package_offers o on o.id = sp.package_offer_id and o.school_id = sp.school_id
  where sp.school_id = p_school_id and (v_student is null or sp.student_id = v_student)
  order by sp.purchased_at desc;
end;
$$;
revoke all on function public.get_package_balances(uuid, uuid) from public, anon;
grant execute on function public.get_package_balances(uuid, uuid) to authenticated;

-- Escolas e perfis da pessoa logada (para escolher a escola após o login).
create or replace function public.get_my_contexts()
returns table(school_id uuid, school_name text, role text, teacher_id uuid, student_id uuid)
language sql stable security definer
set search_path = ''
as $$
  select m.school_id, coalesce(nullif(s.brand_name, ''), s.name), m.role,
         (select t.id from public.teachers t where t.school_id = m.school_id and t.user_id = m.user_id and t.active limit 1),
         null::uuid
  from public.school_members m join public.schools s on s.id = m.school_id
  where m.user_id = auth.uid() and m.active
    and (m.role = 'owner' or exists (select 1 from public.teachers t
                                     where t.school_id = m.school_id and t.user_id = m.user_id and t.active))
  union all
  select a.school_id, coalesce(nullif(s.brand_name, ''), s.name), 'student', null::uuid, a.student_id
  from public.student_accounts a join public.schools s on s.id = a.school_id
  where a.user_id = auth.uid() and a.active
  order by 2, 3;
$$;
revoke all on function public.get_my_contexts() from public, anon;
grant execute on function public.get_my_contexts() to authenticated;

-- Quem pode consultar a agenda de uma escola.
create or replace function public.kwmt_can_view_school(p_school_id uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select public.is_school_member(p_school_id)
      or exists (select 1 from public.student_accounts a
                 where a.school_id = p_school_id and a.user_id = auth.uid() and a.active);
$$;
revoke all on function public.kwmt_can_view_school(uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 7. Horários livres: disponibilidade − bloqueios − aulas − pedidos pendentes
--    Devolve apenas professor, local e horário. Nunca dados de alunos.
-- ---------------------------------------------------------------------------
create or replace function public.get_available_slots(
  p_school_id uuid,
  p_from timestamptz,
  p_to timestamptz,
  p_lesson_type_id uuid,
  p_location_id uuid default null,
  p_teacher_id uuid default null
)
returns table(teacher_id uuid, teacher_name text, location_id uuid, starts_at timestamptz, ends_at timestamptz)
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_set public.school_booking_settings;
  v_duration integer;
  v_from timestamptz;
  v_to timestamptz;
begin
  if not public.kwmt_can_view_school(p_school_id) then
    raise exception 'Sem acesso à agenda desta escola';
  end if;
  if p_from is null or p_to is null or p_to <= p_from then raise exception 'Período inválido'; end if;
  if p_to - p_from > interval '62 days' then raise exception 'Consulte no máximo 62 dias por vez'; end if;

  v_set := public.kwmt_school_settings(p_school_id);
  select lt.duration_minutes into v_duration from public.lesson_types lt
  where lt.id = p_lesson_type_id and lt.school_id = p_school_id and lt.active;
  if not found then raise exception 'Modalidade não encontrada ou inativa'; end if;

  v_from := greatest(p_from, now() + make_interval(mins => v_set.min_notice_minutes));
  v_to := least(p_to, now() + make_interval(days => v_set.max_advance_days));
  if v_to <= v_from then return; end if;

  return query
  with dias as (
    select d::date as dia
    from generate_series((v_from at time zone v_set.timezone)::date,
                         (v_to at time zone v_set.timezone)::date, interval '1 day') d
  ),
  janelas as (
    select a.teacher_id, coalesce(a.location_id, p_location_id) as location_id,
           ((dias.dia + a.start_time) at time zone v_set.timezone) as w_ini,
           ((dias.dia + a.end_time) at time zone v_set.timezone) as w_fim
    from public.teacher_availability a
    join dias on extract(dow from dias.dia) = a.weekday
    where a.school_id = p_school_id and a.active
      and (a.valid_from is null or dias.dia >= a.valid_from)
      and (a.valid_until is null or dias.dia <= a.valid_until)
      and (p_teacher_id is null or a.teacher_id = p_teacher_id)
      and (p_location_id is null or a.location_id is null or a.location_id = p_location_id)
    union all
    select e.teacher_id, coalesce(e.location_id, p_location_id), e.starts_at, e.ends_at
    from public.availability_exceptions e
    where e.school_id = p_school_id and e.kind = 'extra'
      and e.ends_at > v_from and e.starts_at < v_to
      and (p_teacher_id is null or e.teacher_id = p_teacher_id)
      and (p_location_id is null or e.location_id is null or e.location_id = p_location_id)
  ),
  candidatos as (
    select distinct j.teacher_id, j.location_id, s as ini, s + make_interval(mins => v_duration) as fim
    from janelas j
    cross join lateral generate_series(j.w_ini, j.w_fim - make_interval(mins => v_duration),
                                       make_interval(mins => v_set.slot_step_minutes)) s
  )
  select c.teacher_id, t.name, c.location_id, c.ini, c.fim
  from candidatos c
  join public.teachers t on t.id = c.teacher_id and t.school_id = p_school_id and t.active
  where c.ini >= v_from and c.ini <= v_to
    and (c.location_id is null or exists (select 1 from public.school_locations l
                                          where l.id = c.location_id and l.school_id = p_school_id and l.active))
    and (not exists (select 1 from public.teacher_lesson_types x where x.school_id = p_school_id and x.teacher_id = c.teacher_id)
         or exists (select 1 from public.teacher_lesson_types x
                    where x.school_id = p_school_id and x.teacher_id = c.teacher_id and x.lesson_type_id = p_lesson_type_id))
    and not exists (select 1 from public.availability_exceptions b
                    where b.school_id = p_school_id and b.kind = 'block'
                      and (b.teacher_id is null or b.teacher_id = c.teacher_id)
                      and (b.location_id is null or c.location_id is null or b.location_id = c.location_id)
                      and tstzrange(b.starts_at, b.ends_at, '[)') && tstzrange(c.ini, c.fim, '[)'))
    and not exists (select 1 from public.lessons l
                    where l.school_id = p_school_id and l.teacher_id = c.teacher_id and l.status = 'scheduled'
                      and tstzrange(l.starts_at, l.ends_at, '[)') && tstzrange(c.ini, c.fim, '[)'))
    and not exists (select 1 from public.booking_requests r
                    where r.school_id = p_school_id and r.teacher_id = c.teacher_id and r.status = 'pending'
                      and tstzrange(r.starts_at, r.ends_at, '[)') && tstzrange(c.ini, c.fim, '[)'))
  order by c.ini, t.name;
end;
$$;
revoke all on function public.get_available_slots(uuid, timestamptz, timestamptz, uuid, uuid, uuid) from public, anon;
grant execute on function public.get_available_slots(uuid, timestamptz, timestamptz, uuid, uuid, uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- 8. Reserva pelo aluno (núcleo interno + RPCs públicas)
-- ---------------------------------------------------------------------------
create or replace function public.kwmt_book_core(
  p_account public.student_accounts,
  p_lesson_type_id uuid,
  p_location_id uuid,
  p_starts_at timestamptz,
  p_teacher_id uuid,
  p_student_package_id uuid,
  p_note text
)
returns jsonb
language plpgsql security definer
set search_path = ''
as $$
declare
  v_set public.school_booking_settings := public.kwmt_school_settings(p_account.school_id);
  v_teacher uuid := p_teacher_id;
  v_ends timestamptz;
  v_pkg public.student_packages%rowtype;
  v_lesson uuid;
  v_request uuid;
begin
  if p_location_id is null then raise exception 'Escolha o local da aula'; end if;
  if p_starts_at is null then raise exception 'Escolha o horário da aula'; end if;

  -- "Qualquer professor": escolhe entre os livres nesse horário, o com menos aulas no dia.
  if v_teacher is null then
    select s.teacher_id into v_teacher
    from public.get_available_slots(p_account.school_id, p_starts_at, p_starts_at + interval '1 minute',
                                    p_lesson_type_id, p_location_id, null) s
    where s.starts_at = p_starts_at
    order by (select count(*) from public.lessons l where l.teacher_id = s.teacher_id and l.status = 'scheduled'
              and l.starts_at::date = p_starts_at::date), s.teacher_name
    limit 1;
    if v_teacher is null then raise exception 'Nenhum professor está livre neste horário'; end if;
  end if;

  -- Trava o professor até o fim da transação: duas reservas simultâneas viram uma fila.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('kwmt-teacher:' || v_teacher::text));
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('kwmt-student:' || p_account.student_id::text));

  select s.ends_at into v_ends
  from public.get_available_slots(p_account.school_id, p_starts_at, p_starts_at + interval '1 minute',
                                  p_lesson_type_id, p_location_id, v_teacher) s
  where s.starts_at = p_starts_at and s.teacher_id = v_teacher
  limit 1;
  if v_ends is null then
    raise exception 'Este horário não está mais disponível. Escolha outro horário';
  end if;

  if exists (select 1 from public.lessons l
             where l.school_id = p_account.school_id and l.student_id = p_account.student_id and l.status = 'scheduled'
               and tstzrange(l.starts_at, l.ends_at, '[)') && tstzrange(p_starts_at, v_ends, '[)'))
     or exists (select 1 from public.booking_requests r
             where r.school_id = p_account.school_id and r.student_id = p_account.student_id and r.status = 'pending'
               and tstzrange(r.starts_at, r.ends_at, '[)') && tstzrange(p_starts_at, v_ends, '[)')) then
    raise exception 'Você já tem uma aula ou solicitação neste horário';
  end if;

  if p_student_package_id is null then
    if v_set.require_package then raise exception 'Esta escola exige um pacote com aulas disponíveis para agendar'; end if;
  else
    select * into v_pkg from public.student_packages sp
    where sp.id = p_student_package_id and sp.school_id = p_account.school_id and sp.student_id = p_account.student_id
    for update;
    if not found then raise exception 'Pacote não encontrado'; end if;
    if v_pkg.status <> 'active' or (v_pkg.expires_at is not null and v_pkg.expires_at <= now()) then
      raise exception 'Este pacote não está ativo';
    end if;
    if v_pkg.expires_at is not null and v_ends > v_pkg.expires_at then
      raise exception 'A aula terminaria depois da validade do pacote';
    end if;
    if public.package_free_lessons(v_pkg.id) < 1 then
      raise exception 'Este pacote não tem aulas livres (as restantes já estão agendadas ou pedidas)';
    end if;
  end if;

  if v_set.booking_mode = 'auto' then
    begin
      insert into public.lessons(school_id, student_id, teacher_id, starts_at, ends_at, status,
                                 lesson_type_id, student_package_id, location_id)
      values (p_account.school_id, p_account.student_id, v_teacher, p_starts_at, v_ends, 'scheduled',
              p_lesson_type_id, p_student_package_id, p_location_id)
      returning id into v_lesson;
    exception when exclusion_violation then
      raise exception 'Este horário acabou de ser reservado. Escolha outro horário';
    end;
    insert into public.booking_requests(school_id, student_id, teacher_id, lesson_type_id, location_id,
      student_package_id, starts_at, ends_at, note, status, reviewed_at, review_note, lesson_id)
    values (p_account.school_id, p_account.student_id, v_teacher, p_lesson_type_id, p_location_id,
      p_student_package_id, p_starts_at, v_ends, nullif(trim(coalesce(p_note, '')), ''), 'approved', now(),
      'Confirmada automaticamente', v_lesson)
    returning id into v_request;
    return jsonb_build_object('status', 'confirmed', 'lesson_id', v_lesson, 'request_id', v_request,
                              'teacher_id', v_teacher, 'starts_at', p_starts_at, 'ends_at', v_ends);
  end if;

  insert into public.booking_requests(school_id, student_id, teacher_id, lesson_type_id, location_id,
    student_package_id, starts_at, ends_at, note)
  values (p_account.school_id, p_account.student_id, v_teacher, p_lesson_type_id, p_location_id,
    p_student_package_id, p_starts_at, v_ends, nullif(trim(coalesce(p_note, '')), ''))
  returning id into v_request;
  return jsonb_build_object('status', 'pending', 'request_id', v_request,
                            'teacher_id', v_teacher, 'starts_at', p_starts_at, 'ends_at', v_ends);
end;
$$;
revoke all on function public.kwmt_book_core(public.student_accounts, uuid, uuid, timestamptz, uuid, uuid, text)
  from public, anon, authenticated;

create or replace function public.kwmt_my_student_account(p_school_id uuid)
returns public.student_accounts
language plpgsql stable security definer
set search_path = ''
as $$
declare v public.student_accounts;
begin
  select * into v from public.student_accounts a
  where a.user_id = auth.uid() and a.active and (p_school_id is null or a.school_id = p_school_id);
  if not found then raise exception 'Esta conta não tem acesso de aluno ativo'; end if;
  return v;
end;
$$;
revoke all on function public.kwmt_my_student_account(uuid) from public, anon, authenticated;

create or replace function public.book_lesson(
  p_lesson_type_id uuid,
  p_location_id uuid,
  p_starts_at timestamptz,
  p_teacher_id uuid default null,
  p_student_package_id uuid default null,
  p_note text default null
)
returns jsonb
language plpgsql security definer
set search_path = ''
as $$
begin
  return public.kwmt_book_core(public.kwmt_my_student_account(null), p_lesson_type_id, p_location_id,
                               p_starts_at, p_teacher_id, p_student_package_id, p_note);
end;
$$;
revoke all on function public.book_lesson(uuid, uuid, timestamptz, uuid, uuid, text) from public, anon;
grant execute on function public.book_lesson(uuid, uuid, timestamptz, uuid, uuid, text) to authenticated;

-- Aluno cancela uma solicitação ainda pendente.
create or replace function public.cancel_my_booking_request(p_request_id uuid)
returns jsonb
language plpgsql security definer
set search_path = ''
as $$
declare v_acc public.student_accounts := public.kwmt_my_student_account(null);
begin
  update public.booking_requests r
  set status = 'cancelled', reviewed_at = now(), review_note = 'Cancelada pelo aluno'
  where r.id = p_request_id and r.school_id = v_acc.school_id and r.student_id = v_acc.student_id and r.status = 'pending';
  if not found then raise exception 'Solicitação não encontrada ou já analisada'; end if;
  return jsonb_build_object('request_id', p_request_id, 'status', 'cancelled');
end;
$$;
revoke all on function public.cancel_my_booking_request(uuid) from public, anon;
grant execute on function public.cancel_my_booking_request(uuid) to authenticated;

-- Aluno cancela uma aula confirmada dentro do prazo da escola.
create or replace function public.kwmt_student_cancel_core(p_acc public.student_accounts, p_lesson_id uuid, p_reason text)
returns void
language plpgsql security definer
set search_path = ''
as $$
declare
  v_set public.school_booking_settings := public.kwmt_school_settings(p_acc.school_id);
  v_lesson public.lessons%rowtype;
begin
  select * into v_lesson from public.lessons l
  where l.id = p_lesson_id and l.school_id = p_acc.school_id and l.student_id = p_acc.student_id
  for update;
  if not found then raise exception 'Aula não encontrada'; end if;
  if v_lesson.status <> 'scheduled' then raise exception 'Só aulas agendadas podem ser canceladas'; end if;
  if v_lesson.starts_at - now() < make_interval(hours => v_set.cancel_deadline_hours) then
    raise exception 'O prazo para cancelar pelo aplicativo terminou (% h antes da aula). Fale com a escola', v_set.cancel_deadline_hours;
  end if;
  update public.lessons
  set status = 'cancelled', cancelled_at = now(), cancelled_by = auth.uid(),
      cancel_reason = coalesce(nullif(trim(coalesce(p_reason, '')), ''), 'Cancelada pelo aluno')
  where id = v_lesson.id;
end;
$$;
revoke all on function public.kwmt_student_cancel_core(public.student_accounts, uuid, text) from public, anon, authenticated;

create or replace function public.cancel_my_lesson(p_lesson_id uuid, p_reason text default null)
returns jsonb
language plpgsql security definer
set search_path = ''
as $$
begin
  perform public.kwmt_student_cancel_core(public.kwmt_my_student_account(null), p_lesson_id, p_reason);
  return jsonb_build_object('lesson_id', p_lesson_id, 'status', 'cancelled');
end;
$$;
revoke all on function public.cancel_my_lesson(uuid, text) from public, anon;
grant execute on function public.cancel_my_lesson(uuid, text) to authenticated;

-- Remarcar = cancelar a aula antiga e reservar a nova na MESMA transação.
-- Se a nova reserva falhar, o cancelamento é desfeito automaticamente.
create or replace function public.reschedule_my_lesson(
  p_lesson_id uuid,
  p_new_starts_at timestamptz,
  p_teacher_id uuid default null
)
returns jsonb
language plpgsql security definer
set search_path = ''
as $$
declare
  v_acc public.student_accounts := public.kwmt_my_student_account(null);
  v_old public.lessons%rowtype;
  v_result jsonb;
begin
  select * into v_old from public.lessons l
  where l.id = p_lesson_id and l.school_id = v_acc.school_id and l.student_id = v_acc.student_id;
  if not found then raise exception 'Aula não encontrada'; end if;
  perform public.kwmt_student_cancel_core(v_acc, p_lesson_id, 'Remarcada pelo aluno');
  v_result := public.kwmt_book_core(v_acc, v_old.lesson_type_id, v_old.location_id, p_new_starts_at,
                                    coalesce(p_teacher_id, v_old.teacher_id), v_old.student_package_id,
                                    'Remarcação da aula de ' || to_char(v_old.starts_at at time zone
                                      (public.kwmt_school_settings(v_acc.school_id)).timezone, 'DD/MM HH24:MI'));
  return v_result || jsonb_build_object('replaced_lesson_id', p_lesson_id);
end;
$$;
revoke all on function public.reschedule_my_lesson(uuid, timestamptz, uuid) from public, anon;
grant execute on function public.reschedule_my_lesson(uuid, timestamptz, uuid) to authenticated;

-- O caminho antigo de pedido livre (sem disponibilidade) deixa de ser usado pelo app.
revoke execute on function public.request_student_booking(uuid, uuid, uuid, timestamptz, uuid, text) from authenticated;

-- ---------------------------------------------------------------------------
-- 9. Aprovação de solicitação: confere saldo real do pacote e horário passado
-- ---------------------------------------------------------------------------
create or replace function public.review_student_booking_request(
  p_request_id uuid,
  p_approve boolean,
  p_note text default null
)
returns jsonb
language plpgsql security definer
set search_path = ''
as $$
declare
  v_request public.booking_requests%rowtype;
  v_lesson_id uuid;
begin
  select * into v_request from public.booking_requests r where r.id = p_request_id for update;
  if not found then raise exception 'Solicitação não encontrada'; end if;
  if not public.is_school_owner(v_request.school_id)
     and not public.is_assigned_teacher(v_request.teacher_id) then
    raise exception 'Sem permissão para analisar esta solicitação';
  end if;
  if v_request.status <> 'pending' then raise exception 'Esta solicitação já foi analisada'; end if;

  if p_approve then
    if v_request.starts_at <= now() then
      raise exception 'O horário desta solicitação já passou. Recuse e peça uma nova data';
    end if;
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('kwmt-teacher:' || v_request.teacher_id::text));
    if v_request.student_package_id is not null
       and public.package_free_lessons(v_request.student_package_id, v_request.id) < 1 then
      raise exception 'O pacote do aluno não tem aulas livres para esta solicitação';
    end if;
    begin
      insert into public.lessons(school_id, student_id, teacher_id, starts_at, ends_at, status,
                                 lesson_type_id, student_package_id, location_id)
      values (v_request.school_id, v_request.student_id, v_request.teacher_id, v_request.starts_at,
              v_request.ends_at, 'scheduled', v_request.lesson_type_id, v_request.student_package_id,
              v_request.location_id)
      returning id into v_lesson_id;
    exception when exclusion_violation then
      raise exception 'O professor já tem outra aula neste horário';
    end;
    update public.booking_requests
    set status = 'approved', lesson_id = v_lesson_id, reviewed_by = auth.uid(), reviewed_at = now(),
        review_note = nullif(trim(coalesce(p_note, '')), '')
    where id = p_request_id;
  else
    update public.booking_requests
    set status = 'rejected', reviewed_by = auth.uid(), reviewed_at = now(),
        review_note = nullif(trim(coalesce(p_note, '')), '')
    where id = p_request_id;
  end if;
  return jsonb_build_object('request_id', p_request_id,
                            'status', case when p_approve then 'approved' else 'rejected' end,
                            'lesson_id', v_lesson_id);
end;
$$;

-- ---------------------------------------------------------------------------
-- 10. Contatos: professor vê os seus alunos; proprietário vê a equipe
-- ---------------------------------------------------------------------------
create or replace function public.get_my_students(p_school_id uuid)
returns table(student_id uuid, name text, phone text, whatsapp boolean, next_lesson timestamptz, lessons_done bigint)
language sql stable security definer
set search_path = ''
as $$
  with me as (
    select t.id from public.teachers t
    where t.school_id = p_school_id and t.user_id = auth.uid() and t.active and public.is_assigned_teacher(t.id)
  ),
  alunos as (
    select l.student_id from public.lessons l, me where l.school_id = p_school_id and l.teacher_id = me.id
    union
    select r.student_id from public.booking_requests r, me where r.school_id = p_school_id and r.teacher_id = me.id
  )
  select s.id, s.name,
         coalesce(p.phone, d.phone), coalesce(p.whatsapp, true),
         (select min(l.starts_at) from public.lessons l, me
          where l.student_id = s.id and l.teacher_id = me.id and l.status = 'scheduled' and l.starts_at > now()),
         (select count(*) from public.lessons l, me
          where l.student_id = s.id and l.teacher_id = me.id and l.status = 'completed')
  from alunos a
  join public.students s on s.id = a.student_id and s.school_id = p_school_id
  left join public.student_accounts sa on sa.student_id = s.id and sa.school_id = p_school_id and sa.active
  left join public.profiles p on p.id = sa.user_id
  left join public.student_private_details d on d.student_id = s.id and d.school_id = p_school_id
  order by s.name;
$$;
revoke all on function public.get_my_students(uuid) from public, anon;
grant execute on function public.get_my_students(uuid) to authenticated;

create or replace function public.get_school_people(p_school_id uuid)
returns table(kind text, record_id uuid, name text, phone text, whatsapp boolean, has_app_access boolean, active boolean)
language plpgsql stable security definer
set search_path = ''
as $$
begin
  if not public.is_school_owner(p_school_id) then raise exception 'Somente o proprietário pode ver os contatos'; end if;
  return query
  select 'teacher'::text, t.id, t.name, p.phone, coalesce(p.whatsapp, true), t.user_id is not null, t.active
  from public.teachers t left join public.profiles p on p.id = t.user_id
  where t.school_id = p_school_id
  union all
  select 'student'::text, s.id, s.name, coalesce(p.phone, d.phone), coalesce(p.whatsapp, true), sa.user_id is not null, true
  from public.students s
  left join public.student_accounts sa on sa.student_id = s.id and sa.school_id = p_school_id and sa.active
  left join public.profiles p on p.id = sa.user_id
  left join public.student_private_details d on d.student_id = s.id and d.school_id = p_school_id
  where s.school_id = p_school_id
  order by 1, 3;
end;
$$;
revoke all on function public.get_school_people(uuid) from public, anon;
grant execute on function public.get_school_people(uuid) to authenticated;

commit;
