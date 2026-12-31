-- 045_teacher_absences.sql
-- KWMT · Professor ausente por um período (férias, viagem, campeonato, doença…).
--
-- O dono marca "de tal dia até tal dia" (dias inteiros, horário de São Paulo). Durante a ausência:
--  * não dá para marcar aula com ele (nem pelo app, nem pacote, nem trocar o professor de uma aula);
--  * o agendamento online não oferece horários com ele e não conta ele nas vagas;
--  * aulas que ele JÁ tinha nesse período: o dono escolhe, na hora de marcar a ausência, deixar essas aulas
--    com "professor a definir" (042) para passar a outro professor. Sem essa escolha a ausência não é criada.
-- Aulas realizadas, repasses e pagamentos não mudam. Sem DROP, sem CASCADE, sem apagar dados de aula.

begin;

create table if not exists public.teacher_absences (
  id uuid primary key default gen_random_uuid(),
  school_id uuid not null,
  teacher_id uuid not null,
  starts_on date not null,
  ends_on date not null,
  reason text,
  created_by uuid,
  created_at timestamptz not null default now(),
  constraint teacher_absences_teacher_fkey foreign key (school_id, teacher_id) references public.teachers(school_id, id),
  constraint teacher_absences_dates check (ends_on >= starts_on and ends_on - starts_on <= 366),
  constraint teacher_absences_reason_len check (reason is null or char_length(reason) <= 200)
);
create index if not exists teacher_absences_teacher_idx on public.teacher_absences (teacher_id, starts_on, ends_on);
create index if not exists teacher_absences_school_idx on public.teacher_absences (school_id, ends_on);
alter table public.teacher_absences enable row level security;
-- sem políticas: ninguém lê ou grava a tabela direto; só pelas funções abaixo
revoke all on public.teacher_absences from public, anon, authenticated;

-- a ausência cobre o período [início do 1º dia, início do dia seguinte ao último) no horário de SP
create or replace function public.teacher_absence_range(p_starts_on date, p_ends_on date)
returns tstzrange
language sql
immutable
set search_path to ''
as $$
  select tstzrange(p_starts_on::timestamp at time zone 'America/Sao_Paulo',
                   (p_ends_on + 1)::timestamp at time zone 'America/Sao_Paulo', '[)')
$$;

create or replace function public.teacher_absence_at(p_teacher uuid, p_start timestamptz, p_end timestamptz)
returns public.teacher_absences
language sql
stable security definer
set search_path to ''
as $$
  select a.* from public.teacher_absences a
  where a.teacher_id = p_teacher
    and public.teacher_absence_range(a.starts_on, a.ends_on) && tstzrange(p_start, p_end, '[)')
  order by a.starts_on
  limit 1
$$;
revoke all on function public.teacher_absence_range(date, date) from public, anon;
revoke all on function public.teacher_absence_at(uuid, timestamptz, timestamptz) from public, anon, authenticated;

-- gatilho das aulas: além do conflito de horário, recusa aula marcada com professor ausente
create or replace function public.validate_lesson_teacher_availability()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
declare
  a public.teacher_absences;
begin
  if new.status <> 'scheduled' then
    return new;
  end if;

  if exists (
    select 1 from public.lessons l
    where l.teacher_id = new.teacher_id
      and l.status = 'scheduled'
      and l.id <> new.id
      and tstzrange(l.starts_at, l.ends_at, '[)') && tstzrange(new.starts_at, new.ends_at, '[)')
  ) then
    raise exception 'Este professor já tem uma aula nesse horário. Escolha outro horário.'
      using errcode = '23P01';
  end if;

  -- 043: professor ausente (só quando a aula é nova ou muda professor/horário, para não travar outras edições)
  if new.teacher_id is not null and (tg_op = 'INSERT' or new.teacher_id is distinct from old.teacher_id
       or new.starts_at <> old.starts_at or new.ends_at <> old.ends_at or old.status <> 'scheduled') then
    a := public.teacher_absence_at(new.teacher_id, new.starts_at, new.ends_at);
    if a.id is not null then
      raise exception 'Este professor está ausente de % a %. Escolha outro professor ou deixe “a definir”.',
        to_char(a.starts_on, 'DD/MM'),
        to_char(a.ends_on, 'DD/MM') || case when coalesce(a.reason, '') <> '' then ' (' || a.reason || ')' else '' end
        using errcode = 'P0001';
    end if;
  end if;

  return new;
end;
$function$;

-- agendamento online: professor ausente não tem horário livre e não conta nas vagas
create or replace function public.booking_teacher_free(p_school uuid, p_teacher uuid, p_start timestamp with time zone, p_end timestamp with time zone, p_ignore_booking uuid default null::uuid)
returns boolean
language sql
stable security definer
set search_path to ''
as $function$
  select exists (select 1 from public.teachers t where t.school_id = p_school and t.id = p_teacher and t.active)
     and not exists (select 1 from public.lessons l
                     where l.teacher_id = p_teacher and l.status = 'scheduled'
                       and tstzrange(l.starts_at, l.ends_at, '[)') && tstzrange(p_start, p_end, '[)'))
     and not exists (select 1 from public.public_bookings b
                     where b.school_id = p_school and b.teacher_id = p_teacher
                       and b.status = 'awaiting_payment' and b.expires_at > now()
                       and b.id is distinct from p_ignore_booking
                       and tstzrange(b.starts_at, b.ends_at, '[)') && tstzrange(p_start, p_end, '[)'))
     and not exists (select 1 from public.teacher_absences a                                   -- 043
                     where a.teacher_id = p_teacher
                       and public.teacher_absence_range(a.starts_on, a.ends_on) && tstzrange(p_start, p_end, '[)'))
$function$;

create or replace function public.booking_free_capacity(p_school uuid, p_start timestamp with time zone, p_end timestamp with time zone, p_ignore_booking uuid default null::uuid)
returns integer
language sql
stable security definer
set search_path to ''
as $function$
  select (select count(*)::integer from public.teachers t
          where t.school_id = p_school and t.active = true
            and not exists (select 1 from public.lessons l
                            where l.teacher_id = t.id and l.status = 'scheduled'
                              and tstzrange(l.starts_at, l.ends_at, '[)') && tstzrange(p_start, p_end, '[)'))
            and not exists (select 1 from public.teacher_absences a                              -- 043
                            where a.teacher_id = t.id
                              and public.teacher_absence_range(a.starts_on, a.ends_on) && tstzrange(p_start, p_end, '[)')))
       - (select count(*)::integer from public.public_bookings b
          where b.school_id = p_school and b.status = 'awaiting_payment' and b.expires_at > now()
            and b.id is distinct from p_ignore_booking
            and tstzrange(b.starts_at, b.ends_at, '[)') && tstzrange(p_start, p_end, '[)'))
       - (select count(*)::integer from public.lessons l
          where l.school_id = p_school and l.teacher_id is null and l.status = 'scheduled'
            and tstzrange(l.starts_at, l.ends_at, '[)') && tstzrange(p_start, p_end, '[)'))
$function$;

-- lista das ausências (atuais e futuras; com p_include_past, as dos últimos 6 meses também)
create or replace function public.list_teacher_absences(p_teacher_id uuid default null, p_include_past boolean default false)
returns jsonb
language sql
stable security definer
set search_path to ''
as $function$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', a.id, 'teacher_id', a.teacher_id, 'teacher', t.name,
           'starts_on', a.starts_on, 'ends_on', a.ends_on, 'reason', a.reason,
           'days', a.ends_on - a.starts_on + 1,
           'active_now', (now() at time zone 'America/Sao_Paulo')::date between a.starts_on and a.ends_on,
           'past', a.ends_on < (now() at time zone 'America/Sao_Paulo')::date)
         order by a.starts_on, t.name), '[]'::jsonb)
  from public.teacher_absences a
  join public.teachers t on t.school_id = a.school_id and t.id = a.teacher_id
  where a.school_id = public.current_owner_school()
    and (p_teacher_id is null or a.teacher_id = p_teacher_id)
    and (a.ends_on >= (now() at time zone 'America/Sao_Paulo')::date
         or (p_include_past and a.ends_on >= (now() at time zone 'America/Sao_Paulo')::date - 183))
$function$;

-- marcar ausência. p_conflicts: 'ask' (padrão) devolve as aulas que ele já tem no período e não cria;
-- 'unassign' cria e deixa essas aulas com "professor a definir" (o professor recebe o aviso de aula removida).
create or replace function public.create_teacher_absence(p_teacher_id uuid, p_starts_on date, p_ends_on date,
                                                         p_reason text default null, p_conflicts text default 'ask')
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_school uuid := public.current_owner_school();
  v_today date := (now() at time zone 'America/Sao_Paulo')::date;
  v_name text;
  v_reason text := nullif(btrim(coalesce(p_reason, '')), '');
  v_range tstzrange;
  v_conflicts jsonb;
  v_n integer;
  v_id uuid;
begin
  select t.name into v_name from public.teachers t where t.id = p_teacher_id and t.school_id = v_school and t.active;
  if not found then raise exception 'Professor não encontrado nesta escola.'; end if;
  if p_starts_on is null or p_ends_on is null then raise exception 'Informe o primeiro e o último dia da ausência.'; end if;
  if p_ends_on < p_starts_on then raise exception 'O último dia precisa ser depois do primeiro.'; end if;
  if p_ends_on < v_today then raise exception 'Esse período já passou.'; end if;
  if p_ends_on - p_starts_on > 366 then raise exception 'A ausência pode ter no máximo 1 ano. Marque em partes.'; end if;
  if v_reason is not null and char_length(v_reason) > 200 then raise exception 'O motivo pode ter até 200 letras.'; end if;
  if coalesce(p_conflicts, 'ask') not in ('ask', 'unassign') then raise exception 'Opção inválida para as aulas do período.'; end if;

  if exists (select 1 from public.teacher_absences a where a.teacher_id = p_teacher_id
             and daterange(a.starts_on, a.ends_on, '[]') && daterange(p_starts_on, p_ends_on, '[]')) then
    raise exception 'Já existe uma ausência de % nesse período. Apague a outra ou escolha outras datas.', v_name;
  end if;

  v_range := public.teacher_absence_range(p_starts_on, p_ends_on);
  select count(*)::integer,
         coalesce(jsonb_agg(jsonb_build_object('lesson_id', x.id, 'starts_at', x.starts_at, 'student', x.student) order by x.starts_at), '[]'::jsonb)
    into v_n, v_conflicts
  from (select l.id, l.starts_at, coalesce(s.name, 'Turma') as student
        from public.lessons l left join public.students s on s.id = l.student_id
        where l.school_id = v_school and l.teacher_id = p_teacher_id and l.status = 'scheduled'
          and tstzrange(l.starts_at, l.ends_at, '[)') && v_range
        order by l.starts_at) x;

  if v_n > 0 and coalesce(p_conflicts, 'ask') = 'ask' then
    return jsonb_build_object('created', false, 'teacher', v_name, 'conflicts', v_conflicts, 'conflict_count', v_n);
  end if;

  insert into public.teacher_absences (school_id, teacher_id, starts_on, ends_on, reason, created_by)
  values (v_school, p_teacher_id, p_starts_on, p_ends_on, v_reason, auth.uid())
  returning id into v_id;

  if v_n > 0 then
    update public.lessons l set teacher_id = null
    where l.school_id = v_school and l.teacher_id = p_teacher_id and l.status = 'scheduled'
      and tstzrange(l.starts_at, l.ends_at, '[)') && v_range;
    update public.public_bookings b set teacher_id = null
    where b.school_id = v_school and b.teacher_id = p_teacher_id and b.status = 'confirmed'
      and b.lesson_id in (select (c->>'lesson_id')::uuid from jsonb_array_elements(v_conflicts) c);
  end if;

  insert into public.audit_logs(school_id, actor_id, action, entity_table, entity_id)
  values (v_school, auth.uid(), 'teacher_absence_created', 'teacher_absences', v_id::text);

  return jsonb_build_object('created', true, 'id', v_id, 'teacher', v_name, 'unassigned', v_n,
                            'starts_on', p_starts_on, 'ends_on', p_ends_on);
end;
$function$;

create or replace function public.delete_teacher_absence(p_absence_id uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_school uuid := public.current_owner_school();
  a public.teacher_absences;
begin
  select * into a from public.teacher_absences x where x.id = p_absence_id and x.school_id = v_school;
  if not found then raise exception 'Ausência não encontrada.'; end if;
  delete from public.teacher_absences where id = a.id;
  insert into public.audit_logs(school_id, actor_id, action, entity_table, entity_id)
  values (v_school, auth.uid(), 'teacher_absence_deleted', 'teacher_absences', a.id::text);
  return jsonb_build_object('deleted', true, 'id', a.id);
end;
$function$;

revoke all on function public.list_teacher_absences(uuid, boolean) from public, anon;
revoke all on function public.create_teacher_absence(uuid, date, date, text, text) from public, anon;
revoke all on function public.delete_teacher_absence(uuid) from public, anon;
grant execute on function public.list_teacher_absences(uuid, boolean) to authenticated;
grant execute on function public.create_teacher_absence(uuid, date, date, text, text) to authenticated;
grant execute on function public.delete_teacher_absence(uuid) to authenticated;

commit;
