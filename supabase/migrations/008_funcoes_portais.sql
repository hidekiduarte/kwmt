-- KWMT · base nova · 008_funcoes_portais
-- As ações dos três portais. Todas conferem quem está pedindo e respeitam as
-- regras da escola (003). As travas de conflito e lotação ficam no banco (005),
-- então valem mesmo se dois pedidos chegarem ao mesmo tempo.

-- ---------------------------------------------------------------- ajudantes
create or replace function public.kwmt_my_student_id(p_school uuid)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select st.id from public.students st
   where st.school_id = p_school and st.user_id = auth.uid() and st.active
     and public.kwmt_has_role(p_school, array['student']);
$$;

-- Quem pode agir sobre uma participação: 'owner', 'teacher' (da sessão) ou 'student' (a própria).
create or replace function public.kwmt_actor_for_participation(p_participation uuid)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_school uuid;
  v_session uuid;
  v_student uuid;
begin
  perform public.kwmt_require_user();
  select school_id, session_id, student_id into v_school, v_session, v_student
    from public.participations where id = p_participation;
  if v_school is null then perform public.kwmt_fail('KWMT_NOT_FOUND', 'aula'); end if;
  if public.kwmt_has_role(v_school, array['owner']) then return 'owner'; end if;
  if public.kwmt_is_session_teacher(v_session) and public.kwmt_has_role(v_school, array['teacher']) then return 'teacher'; end if;
  if public.kwmt_my_student_id(v_school) = v_student then return 'student'; end if;
  perform public.kwmt_fail('KWMT_NOT_ALLOWED');
  return null;
end;
$$;

-- Cancela a sessão que ficou sem nenhum aluno.
create or replace function public.kwmt_close_empty_session(p_session uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.sessions s
     set status = 'cancelled', cancel_reason = coalesce(s.cancel_reason, 'Sem alunos')
   where s.id = p_session and s.status = 'scheduled'
     and not exists (
       select 1 from public.participations p
        where p.session_id = p_session and public.kwmt_participation_holds(p.status)
     );
end;
$$;

-- ---------------------------------------------------------------- horários livres
-- Horários que o aluno pode pedir: a grade do professor (e os extras), sem os
-- bloqueios, sem as aulas já marcadas, respeitando antecedência e intervalo.
-- Aulas em grupo com vaga aparecem com session_id (o aluno entra na turma).
create or replace function public.free_slots(
  p_school uuid, p_lesson_type uuid, p_from date, p_to date, p_teacher uuid default null
)
returns table (
  teacher_id uuid, teacher_name text, starts_at timestamptz, ends_at timestamptz,
  location_id uuid, session_id uuid, seats_left int
)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tz text;
  v_set public.school_settings%rowtype;
  v_lt public.lesson_types%rowtype;
  v_dur interval;
  v_min timestamptz;
begin
  if not public.kwmt_has_role(p_school, array['owner', 'teacher', 'student']) then
    perform public.kwmt_fail('KWMT_NOT_MEMBER');
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 31 then
    perform public.kwmt_fail('KWMT_INVALID_PERIOD', 'Consulte no máximo 31 dias.');
  end if;
  select * into v_lt from public.lesson_types lt where lt.id = p_lesson_type and lt.school_id = p_school and lt.active;
  if not found then perform public.kwmt_fail('KWMT_NOT_FOUND', 'modalidade'); end if;
  select timezone into v_tz from public.schools where id = p_school;
  select * into v_set from public.school_settings ss where ss.school_id = p_school;
  v_dur := make_interval(mins => v_lt.duration_minutes);
  v_min := now() + make_interval(mins => v_set.min_advance_minutes);

  return query
  with teachers_ok as (
    select t.id, t.name from public.teachers t
     where t.school_id = p_school and t.active
       and (p_teacher is null or t.id = p_teacher)
       and public.kwmt_teacher_teaches(t.id, p_lesson_type)
  ),
  windows as (
    -- d.day precisa ser DATA (sem fuso): data + hora local, depois convertida pelo fuso da escola.
    select w.teacher_id, ((d.day + w.start_time) at time zone v_tz) as w_start,
           ((d.day + w.end_time) at time zone v_tz) as w_end, w.location_id
      from (select g::date as day from generate_series(p_from::timestamp, p_to::timestamp, interval '1 day') g) as d
      join public.teacher_weekly_slots w
        on w.weekday = extract(dow from d.day)::int and w.status = 'active'
      join teachers_ok t on t.id = w.teacher_id
    union all
    select e.teacher_id, e.starts_at, e.ends_at, e.location_id
      from public.availability_exceptions e
      join teachers_ok t on t.id = e.teacher_id
     where e.kind = 'extra' and e.status = 'active'
       and e.ends_at > (p_from::timestamp at time zone v_tz)
       and e.starts_at < ((p_to + 1)::timestamp at time zone v_tz)
  ),
  candidates as (
    select distinct w.teacher_id, g.st as c_start, g.st + v_dur as c_end, w.location_id
      from windows w
      cross join lateral generate_series(w.w_start, w.w_end - v_dur, make_interval(mins => v_set.slot_step_minutes)) as g(st)
  ),
  open_slots as (
    select c.teacher_id, c.c_start, c.c_end, c.location_id
      from candidates c
     where c.c_start >= v_min
       and (c.c_start at time zone v_tz)::date between p_from and p_to
       and not exists (
         select 1 from public.availability_exceptions b
          where b.teacher_id = c.teacher_id and b.kind = 'block' and b.status = 'active'
            and tstzrange(b.starts_at, b.ends_at) && tstzrange(c.c_start, c.c_end)
       )
       and not exists (
         select 1 from public.sessions s
          where s.teacher_id = c.teacher_id and s.status <> 'cancelled'
            and tstzrange(s.starts_at, s.ends_at) && tstzrange(c.c_start, c.c_end)
       )
  ),
  group_sessions as (
    select s.teacher_id, s.starts_at, s.ends_at, s.location_id, s.id as session_id,
           (s.capacity - (select count(*) from public.participations p
                           where p.session_id = s.id and public.kwmt_participation_holds(p.status)))::int as seats
      from public.sessions s
      join teachers_ok t on t.id = s.teacher_id
     where s.school_id = p_school and s.lesson_type_id = p_lesson_type and s.status = 'scheduled'
       and v_lt.kind = 'group'
       and s.starts_at >= v_min
       and (s.starts_at at time zone v_tz)::date between p_from and p_to
  )
  select o.teacher_id, t.name, o.c_start, o.c_end, o.location_id, null::uuid, v_lt.default_capacity
    from open_slots o join teachers_ok t on t.id = o.teacher_id
  union all
  select g.teacher_id, t.name, g.starts_at, g.ends_at, g.location_id, g.session_id, g.seats
    from group_sessions g join teachers_ok t on t.id = g.teacher_id
   where g.seats > 0
  order by 3, 2;
end;
$$;

-- ---------------------------------------------------------------- reservar
-- Núcleo da reserva (só chamado por book_lesson e reschedule_booking).
create or replace function public.kwmt_book_internal(
  p_school uuid, p_lesson_type uuid, p_teacher uuid, p_starts_at timestamptz,
  p_student uuid, p_package uuid, p_note text, p_location uuid, p_as_owner boolean
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_set public.school_settings%rowtype;
  v_lt public.lesson_types%rowtype;
  v_tz text;
  v_end timestamptz;
  v_pkg uuid;
  v_session uuid;
  v_location uuid := p_location;
  v_status text;
  v_part uuid;
  v_day date;
begin
  select * into v_lt from public.lesson_types where id = p_lesson_type and school_id = p_school and active;
  if not found then perform public.kwmt_fail('KWMT_NOT_FOUND', 'modalidade'); end if;
  if not exists (select 1 from public.teachers where id = p_teacher and school_id = p_school and active) then
    perform public.kwmt_fail('KWMT_NOT_FOUND', 'professor');
  end if;
  if not public.kwmt_teacher_teaches(p_teacher, p_lesson_type) then
    perform public.kwmt_fail('KWMT_TEACHER_DOES_NOT_TEACH', 'Este professor não dá esta modalidade.');
  end if;
  if not exists (select 1 from public.students where id = p_student and school_id = p_school and active) then
    perform public.kwmt_fail('KWMT_NOT_FOUND', 'aluno');
  end if;
  if p_starts_at is null then perform public.kwmt_fail('KWMT_INVALID_TIME_RANGE'); end if;
  select * into v_set from public.school_settings where school_id = p_school;
  select timezone into v_tz from public.schools where id = p_school;
  v_end := p_starts_at + make_interval(mins => v_lt.duration_minutes);

  if not p_as_owner then
    if p_starts_at < now() + make_interval(mins => v_set.min_advance_minutes) then
      perform public.kwmt_fail('KWMT_TOO_LATE_TO_BOOK', 'Esse horário não respeita a antecedência mínima da escola.');
    end if;
    v_day := (p_starts_at at time zone v_tz)::date;
    select f.location_id into v_location
      from public.free_slots(p_school, p_lesson_type, v_day, v_day, p_teacher) f
     where f.starts_at = p_starts_at
     limit 1;
    if not found then
      perform public.kwmt_fail('KWMT_SLOT_UNAVAILABLE', 'Esse horário não está mais disponível.');
    end if;
    v_location := coalesce(p_location, v_location);
  end if;

  v_pkg := public.kwmt_pick_package(p_student, p_lesson_type, p_package, p_starts_at);
  if p_package is not null and v_pkg is null then
    perform public.kwmt_fail('KWMT_PACKAGE_NOT_USABLE', 'O pacote escolhido está vencido, sem créditos ou não vale para esta modalidade.');
  end if;
  if v_pkg is null and not p_as_owner and not v_set.allow_single_lesson then
    perform public.kwmt_fail('KWMT_PACKAGE_REQUIRED', 'Esta escola só agenda com pacote.');
  end if;

  if v_lt.kind = 'group' then
    select s.id into v_session from public.sessions s
     where s.teacher_id = p_teacher and s.lesson_type_id = p_lesson_type
       and s.starts_at = p_starts_at and s.status = 'scheduled'
     for update;
  end if;
  if v_session is null then
    insert into public.sessions (school_id, teacher_id, lesson_type_id, location_id, starts_at, ends_at, capacity)
    values (p_school, p_teacher, p_lesson_type, v_location, p_starts_at, v_end, v_lt.default_capacity)
    returning id into v_session;
  end if;

  v_status := case when p_as_owner or v_set.auto_confirm then 'confirmed' else 'pending' end;
  insert into public.participations (school_id, session_id, student_id, status, package_id, price, note, decided_by, decided_at)
  values (
    p_school, v_session, p_student, v_status, v_pkg,
    case when v_pkg is null then v_lt.price else 0 end,
    public.kwmt_clean(p_note),
    case when v_status = 'confirmed' then auth.uid() end,
    case when v_status = 'confirmed' then now() end
  )
  returning id into v_part;
  perform public.kwmt_ledger_for_participation(v_part, 'reserve', 'Reserva de aula');
  return v_part;
exception
  when exclusion_violation then
    perform public.kwmt_fail('KWMT_TEACHER_BUSY', 'O professor já tem aula nesse horário.');
    return null;
  when unique_violation then
    perform public.kwmt_fail('KWMT_ALREADY_BOOKED', 'O aluno já está nesta aula.');
    return null;
end;
$$;

-- Reserva pelo portal. Aluno: reserva para si, dentro dos horários livres.
-- Proprietário: reserva para qualquer aluno, já confirmada (pode encaixar fora da grade).
create or replace function public.book_lesson(
  p_school uuid, p_lesson_type uuid, p_teacher uuid, p_starts_at timestamptz,
  p_student uuid default null, p_package uuid default null, p_note text default null,
  p_location uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_me uuid;
begin
  perform public.kwmt_require_user();
  if public.kwmt_has_role(p_school, array['owner']) and p_student is not null
     and p_student is distinct from public.kwmt_my_student_id(p_school) then
    return public.kwmt_book_internal(p_school, p_lesson_type, p_teacher, p_starts_at, p_student, p_package, p_note, p_location, true);
  end if;
  v_me := public.kwmt_my_student_id(p_school);
  if v_me is null then
    perform public.kwmt_fail(case when public.kwmt_has_role(p_school, array['owner']) then 'KWMT_STUDENT_REQUIRED' else 'KWMT_NOT_ALLOWED' end);
  end if;
  if p_student is not null and p_student <> v_me then perform public.kwmt_fail('KWMT_NOT_ALLOWED'); end if;
  return public.kwmt_book_internal(p_school, p_lesson_type, p_teacher, p_starts_at, v_me, p_package, p_note, p_location, false);
end;
$$;

-- ---------------------------------------------------------------- aprovar / recusar
create or replace function public.review_booking(p_participation uuid, p_approve boolean, p_note text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor text := public.kwmt_actor_for_participation(p_participation);
  v_part public.participations%rowtype;
begin
  if v_actor not in ('owner', 'teacher') then perform public.kwmt_fail('KWMT_NOT_ALLOWED'); end if;
  select * into v_part from public.participations where id = p_participation for update;
  if v_part.status <> 'pending' then perform public.kwmt_fail('KWMT_NOT_PENDING', 'Este pedido já foi respondido.'); end if;
  if coalesce(p_approve, false) then
    update public.participations
       set status = 'confirmed', decided_by = auth.uid(), decided_at = now(), review_note = public.kwmt_clean(p_note)
     where id = p_participation;
  else
    update public.participations
       set status = 'rejected', decided_by = auth.uid(), decided_at = now(), review_note = public.kwmt_clean(p_note)
     where id = p_participation;
    perform public.kwmt_ledger_for_participation(p_participation, 'release', 'Pedido recusado');
    perform public.kwmt_close_empty_session(v_part.session_id);
  end if;
end;
$$;

-- ---------------------------------------------------------------- cancelar
-- Devolve: 'refunded' (crédito devolvido), 'late_cancel' (fora do prazo, crédito
-- consumido) ou 'no_credit' (aula avulsa). Professor e proprietário sempre devolvem.
create or replace function public.cancel_booking(p_participation uuid, p_reason text default null)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor text := public.kwmt_actor_for_participation(p_participation);
  v_part public.participations%rowtype;
  v_s public.sessions%rowtype;
  v_deadline int;
  v_release boolean;
begin
  select * into v_part from public.participations where id = p_participation for update;
  if v_part.status not in ('pending', 'confirmed') then
    perform public.kwmt_fail('KWMT_CANNOT_CANCEL', 'Esta aula não está marcada.');
  end if;
  select * into v_s from public.sessions where id = v_part.session_id;
  select cancel_deadline_hours into v_deadline from public.school_settings where school_id = v_part.school_id;
  if v_actor = 'student' and v_s.starts_at <= now() then
    perform public.kwmt_fail('KWMT_LESSON_STARTED', 'A aula já começou.');
  end if;
  v_release := v_actor <> 'student'
            or v_part.status = 'pending'
            or now() <= v_s.starts_at - make_interval(hours => v_deadline);

  update public.participations
     set status = 'cancelled', cancelled_at = now(),
         review_note = coalesce(public.kwmt_clean(p_reason), review_note)
   where id = p_participation;
  if v_release then
    perform public.kwmt_ledger_for_participation(p_participation, 'release', 'Cancelamento');
  end if;
  perform public.kwmt_close_empty_session(v_part.session_id);
  return case when v_part.package_id is null then 'no_credit' when v_release then 'refunded' else 'late_cancel' end;
end;
$$;

-- Professor ou proprietário cancela a aula inteira (chuva, mar ruim): todos recebem o crédito.
create or replace function public.cancel_session(p_session uuid, p_reason text)
returns int
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_s public.sessions%rowtype;
  v_count int := 0;
  r record;
begin
  perform public.kwmt_require_user();
  select * into v_s from public.sessions where id = p_session for update;
  if not found then perform public.kwmt_fail('KWMT_NOT_FOUND', 'aula'); end if;
  if not (public.kwmt_has_role(v_s.school_id, array['owner']) or public.kwmt_is_session_teacher(p_session)) then
    perform public.kwmt_fail('KWMT_NOT_ALLOWED');
  end if;
  if v_s.status <> 'scheduled' then perform public.kwmt_fail('KWMT_SESSION_NOT_OPEN'); end if;
  if public.kwmt_clean(p_reason) is null then perform public.kwmt_fail('KWMT_REASON_REQUIRED'); end if;
  for r in select id from public.participations where session_id = p_session and status in ('pending', 'confirmed') for update loop
    update public.participations set status = 'cancelled', cancelled_at = now(), review_note = public.kwmt_clean(p_reason) where id = r.id;
    perform public.kwmt_ledger_for_participation(r.id, 'release', 'Aula cancelada pela escola');
    v_count := v_count + 1;
  end loop;
  update public.sessions set status = 'cancelled', cancel_reason = public.kwmt_clean(p_reason) where id = p_session;
  return v_count;
end;
$$;

-- ---------------------------------------------------------------- remarcar
-- Cancela a aula atual (devolvendo o crédito) e reserva o novo horário, tudo junto:
-- se o novo horário falhar, nada muda. Aluno só remarca dentro do prazo de cancelamento.
create or replace function public.reschedule_booking(p_participation uuid, p_teacher uuid, p_starts_at timestamptz)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor text := public.kwmt_actor_for_participation(p_participation);
  v_part public.participations%rowtype;
  v_s public.sessions%rowtype;
  v_deadline int;
begin
  select * into v_part from public.participations where id = p_participation for update;
  if v_part.status not in ('pending', 'confirmed') then
    perform public.kwmt_fail('KWMT_CANNOT_CANCEL', 'Esta aula não está marcada.');
  end if;
  select * into v_s from public.sessions where id = v_part.session_id;
  select cancel_deadline_hours into v_deadline from public.school_settings where school_id = v_part.school_id;
  if v_actor = 'student' and now() > v_s.starts_at - make_interval(hours => v_deadline) then
    perform public.kwmt_fail('KWMT_TOO_LATE_TO_RESCHEDULE', 'O prazo para remarcar já passou.');
  end if;
  if v_actor = 'teacher' then perform public.kwmt_fail('KWMT_NOT_ALLOWED', 'Peça à escola para remarcar.'); end if;

  update public.participations set status = 'cancelled', cancelled_at = now(), review_note = 'Remarcada'
   where id = p_participation;
  perform public.kwmt_ledger_for_participation(p_participation, 'release', 'Remarcação');
  perform public.kwmt_close_empty_session(v_part.session_id);
  return public.kwmt_book_internal(
    v_part.school_id, v_s.lesson_type_id, coalesce(p_teacher, v_s.teacher_id), p_starts_at,
    v_part.student_id, v_part.package_id, v_part.note, null, v_actor = 'owner'
  );
end;
$$;

-- ---------------------------------------------------------------- presença e falta
create or replace function public.mark_attendance(p_participation uuid, p_status text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor text := public.kwmt_actor_for_participation(p_participation);
  v_part public.participations%rowtype;
  v_s public.sessions%rowtype;
  v_policy text;
begin
  if v_actor not in ('owner', 'teacher') then perform public.kwmt_fail('KWMT_NOT_ALLOWED'); end if;
  if p_status not in ('attended', 'no_show') then perform public.kwmt_fail('KWMT_INVALID_STATUS', p_status); end if;
  select * into v_part from public.participations where id = p_participation for update;
  select * into v_s from public.sessions where id = v_part.session_id for update;
  if v_s.starts_at > now() then perform public.kwmt_fail('KWMT_LESSON_NOT_STARTED', 'A aula ainda não começou.'); end if;
  if v_part.status not in ('confirmed', 'attended', 'no_show') then
    perform public.kwmt_fail('KWMT_NOT_CONFIRMED', 'Só aulas confirmadas recebem presença.');
  end if;
  if v_s.status = 'cancelled' then perform public.kwmt_fail('KWMT_SESSION_NOT_OPEN'); end if;
  select no_show_policy into v_policy from public.school_settings where school_id = v_part.school_id;

  update public.participations set status = p_status where id = p_participation;
  if p_status = 'no_show' and v_policy = 'refund' then
    perform public.kwmt_ledger_for_participation(p_participation, 'release', 'Falta com devolução (regra da escola)');
  elsif p_status = 'attended' then
    perform public.kwmt_ledger_for_participation(p_participation, 'reserve', 'Presença confirmada');
  end if;

  -- Todos com presença ou falta marcada: a aula está realizada.
  if not exists (
    select 1 from public.participations p where p.session_id = v_s.id and p.status in ('pending', 'confirmed')
  ) then
    update public.sessions set status = 'completed' where id = v_s.id and status = 'scheduled';
  end if;
end;
$$;

-- ---------------------------------------------------------------- agendas
create or replace function public.teacher_agenda(p_from timestamptz, p_to timestamptz)
returns table (
  session_id uuid, school_id uuid, starts_at timestamptz, ends_at timestamptz, status text,
  lesson_type text, location text, capacity int, participants jsonb
)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  perform public.kwmt_require_user();
  if p_to - p_from > interval '93 days' then perform public.kwmt_fail('KWMT_INVALID_PERIOD', 'Consulte no máximo 93 dias.'); end if;
  return query
  select s.id, s.school_id, s.starts_at, s.ends_at, s.status, lt.name, l.name, s.capacity,
         coalesce((
           select jsonb_agg(jsonb_build_object(
                    'participation_id', p.id, 'student_id', st.id, 'name', st.name, 'phone', st.phone,
                    'status', p.status, 'note', p.note) order by st.name)
             from public.participations p join public.students st on st.id = p.student_id
            where p.session_id = s.id and p.status not in ('cancelled', 'rejected')
         ), '[]'::jsonb)
    from public.sessions s
    join public.teachers t on t.id = s.teacher_id and t.user_id = auth.uid() and t.active
    join public.lesson_types lt on lt.id = s.lesson_type_id
    left join public.locations l on l.id = s.location_id
   where s.starts_at < p_to and s.ends_at > p_from
     and public.kwmt_has_role(s.school_id, array['teacher'])
   order by s.starts_at;
end;
$$;

create or replace function public.student_agenda(p_school uuid, p_from timestamptz, p_to timestamptz)
returns table (
  participation_id uuid, session_id uuid, starts_at timestamptz, ends_at timestamptz, status text,
  lesson_type text, teacher text, location text, package_name text, price numeric, review_note text
)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_me uuid := public.kwmt_my_student_id(p_school);
begin
  if v_me is null then perform public.kwmt_fail('KWMT_NOT_ALLOWED'); end if;
  return query
  select p.id, s.id, s.starts_at, s.ends_at, p.status, lt.name, t.name, l.name, sp.name, p.price, p.review_note
    from public.participations p
    join public.sessions s on s.id = p.session_id
    join public.lesson_types lt on lt.id = s.lesson_type_id
    join public.teachers t on t.id = s.teacher_id
    left join public.locations l on l.id = s.location_id
    left join public.student_packages sp on sp.id = p.package_id
   where p.student_id = v_me and s.starts_at < p_to and s.ends_at > p_from
   order by s.starts_at;
end;
$$;

-- ---------------------------------------------------------------- financeiro dos professores
create or replace function public.teacher_earnings(p_school uuid, p_teacher uuid, p_from date, p_to date)
returns table (session_id uuid, starts_at timestamptz, lesson_type text, present int, payout numeric)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tz text;
begin
  if not (public.kwmt_has_role(p_school, array['owner']) or public.kwmt_is_my_teacher(p_teacher)) then
    perform public.kwmt_fail('KWMT_NOT_ALLOWED');
  end if;
  select timezone into v_tz from public.schools where id = p_school;
  return query
  select s.id, s.starts_at, lt.name,
         (select count(*)::int from public.participations p where p.session_id = s.id and p.status = 'attended'),
         public.kwmt_session_payout(s.id)
    from public.sessions s
    join public.lesson_types lt on lt.id = s.lesson_type_id
   where s.school_id = p_school and s.teacher_id = p_teacher and s.status = 'completed'
     and (s.starts_at at time zone v_tz)::date between p_from and p_to
   order by s.starts_at;
end;
$$;

-- ---------------------------------------------------------------- painel do proprietário
-- Números do mês, calculados no banco: todos os aparelhos mostram o mesmo valor.
create or replace function public.owner_dashboard(p_school uuid, p_month date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tz text;
  v_start date;
  v_end date;
  v_received numeric;
  v_refunded numeric;
  v_expenses numeric;
  v_earned numeric;
  v_paid numeric;
begin
  perform public.kwmt_require_owner(p_school);
  select timezone into v_tz from public.schools where id = p_school;
  v_start := date_trunc('month', coalesce(p_month, public.kwmt_school_today(p_school)))::date;
  v_end := (v_start + interval '1 month - 1 day')::date;

  select coalesce(sum(amount), 0) into v_received from public.payments where school_id = p_school and paid_on between v_start and v_end;
  select coalesce(sum(amount), 0) into v_refunded from public.payment_refunds where school_id = p_school and refunded_on between v_start and v_end;
  select coalesce(sum(amount), 0) into v_expenses from public.expenses where school_id = p_school and spent_on between v_start and v_end;
  select coalesce(sum(amount), 0) into v_paid from public.teacher_payouts where school_id = p_school and paid_on between v_start and v_end;
  select coalesce(sum(public.kwmt_session_payout(s.id)), 0) into v_earned
    from public.sessions s
   where s.school_id = p_school and s.status = 'completed'
     and (s.starts_at at time zone v_tz)::date between v_start and v_end;

  return jsonb_build_object(
    'month', to_char(v_start, 'YYYY-MM'),
    'received', v_received - v_refunded,
    'refunds', v_refunded,
    'expenses', v_expenses,
    'teacher_earned', v_earned,
    'teacher_paid', v_paid,
    'teacher_due', greatest(v_earned - v_paid, 0),
    'cash_balance', v_received - v_refunded - v_expenses - v_paid,
    'sessions_done', (select count(*) from public.sessions s where s.school_id = p_school and s.status = 'completed'
                        and (s.starts_at at time zone v_tz)::date between v_start and v_end),
    'sessions_next_7_days', (select count(*) from public.sessions s where s.school_id = p_school and s.status = 'scheduled'
                               and s.starts_at between now() and now() + interval '7 days'),
    'pending_requests', (select count(*) from public.participations p join public.sessions s on s.id = p.session_id
                          where p.school_id = p_school and p.status = 'pending' and s.starts_at > now()),
    'packages_low_credit', (select count(*) from public.package_balances b
                             where b.school_id = p_school and b.usable and b.credits_left <= 1),
    'packages_expiring_7_days', (select count(*) from public.package_balances b
                                  where b.school_id = p_school and b.usable and b.credits_left > 0
                                    and b.expires_at between now() and now() + interval '7 days')
  );
end;
$$;

revoke all on function public.kwmt_book_internal(uuid, uuid, uuid, timestamptz, uuid, uuid, text, uuid, boolean) from public, anon, authenticated;
revoke all on function public.kwmt_close_empty_session(uuid) from public, anon, authenticated;
