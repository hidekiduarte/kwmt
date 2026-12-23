-- KWMT · 039 — Aulas agendadas que já passaram viram "realizadas".
-- 1) Botão "Marcar como realizadas": o dono vê a lista das aulas agendadas que já terminaram e confirma
--    todas (ou algumas) de uma vez — list_past_scheduled_lessons() + complete_past_lessons().
-- 2) Automático: a aula vira realizada sozinha N horas depois do fim (padrão: ligado, 2 horas), em nome do dono
--    da escola (o registro de auditoria marca 'attendance_auto_confirmed'),
--    pelo pg_cron a cada 15 minutos — auto_complete_past_lessons(). O dono liga/desliga e escolhe as horas.
-- As regras são as mesmas da confirmação manual (confirm_lesson_attendance): o valor do professor entra
-- no financeiro e a aula de pacote desconta 1 aula. Se uma aula não puder ser concluída (ex.: professor sem
-- valor definido, pacote vencido), ela fica como está e o motivo aparece na lista; as outras seguem.
-- Dá para desfazer com "Desfazer realizada" (undo_lesson_completion), como sempre.
-- Sem CASCADE. Não apaga dados.

create table if not exists public.school_lesson_settings (
  school_id uuid primary key references public.schools(id) on delete cascade,
  auto_complete boolean not null default true,
  auto_complete_hours integer not null default 2 check (auto_complete_hours between 1 and 48),
  updated_at timestamptz not null default now()
);
alter table public.school_lesson_settings enable row level security;
revoke all on public.school_lesson_settings from anon, authenticated;

-- Conclui uma aula pelas mesmas regras da confirmação manual (uso interno).
create or replace function public.complete_lesson_internal(p_lesson uuid, p_actor uuid, p_action text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  l public.lessons%rowtype;
begin
  select * into l from public.lessons x where x.id = p_lesson for update;
  if not found then raise exception 'Aula não encontrada.'; end if;
  if l.status <> 'scheduled' then raise exception 'Somente aulas agendadas podem ter presença confirmada.'; end if;
  if l.ends_at > now() then raise exception 'A presença só pode ser confirmada depois do horário de término da aula.'; end if;

  perform pg_catalog.set_config('kwmt.confirm_lesson_attendance', p_lesson::text, true);
  update public.lessons
     set status = 'completed', attendance_confirmed_at = now(), attendance_confirmed_by = p_actor
   where id = p_lesson;
  perform pg_catalog.set_config('kwmt.confirm_lesson_attendance', '', true);

  insert into public.audit_logs(school_id, actor_id, action, entity_table, entity_id)
  values (l.school_id, p_actor, p_action, 'lessons', p_lesson::text);
end;
$$;
revoke all on function public.complete_lesson_internal(uuid, uuid, text) from public, anon, authenticated;

-- Mensagem curta e em português para o motivo de uma aula não ter sido concluída.
create or replace function public.complete_lesson_reason(p_msg text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when p_msg ilike '%recebe por aula%' then 'O professor não tem valor por aula definido (Ajustes → Equipe).'
    when p_msg ilike '%not active or has expired%' then 'O pacote do aluno está vencido ou parado.'
    when p_msg ilike '%no remaining lessons%' then 'O pacote do aluno não tem mais aulas.'
    when p_msg ilike '%expiration date%' then 'A aula é depois da validade do pacote.'
    when p_msg ilike '%saldo devedor%' then 'O pacote está com pagamento atrasado: registre o pagamento antes.'
    when p_msg ilike '%package%' then 'Problema no pacote do aluno.'
    when p_msg ilike '%lesson type%' then 'A aula está sem tipo de aula.'
    else left(p_msg, 200)
  end
$$;
revoke all on function public.complete_lesson_reason(text) from public, anon, authenticated;

-- ================================================================ lista para o botão
create or replace function public.list_past_scheduled_lessons()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
begin
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'lesson_id', l.id, 'starts_at', l.starts_at, 'ends_at', l.ends_at,
      'teacher', t.name, 'location', loc.location_name,
      'kind', case when l.student_package_id is not null then 'pacote'
                   else coalesce(lt.kind, case lt.category when 'group' then 'grupo' else 'avulsa' end) end,
      'students', coalesce((select jsonb_agg(s2.name order by g.position) from public.lesson_group_students g
                            join public.students s2 on s2.id = g.student_id where g.lesson_id = l.id),
                           jsonb_build_array(s.name))) order by l.starts_at)
    from public.lessons l
    left join public.students s on s.id = l.student_id
    left join public.teachers t on t.id = l.teacher_id
    left join public.lesson_types lt on lt.id = l.lesson_type_id
    left join public.school_locations loc on loc.id = l.location_id
    where l.school_id = v_school and l.status = 'scheduled' and l.ends_at <= now()), '[]'::jsonb);
end;
$$;
revoke all on function public.list_past_scheduled_lessons() from public, anon;
grant execute on function public.list_past_scheduled_lessons() to authenticated;

-- ================================================================ botão: concluir várias de uma vez
create or replace function public.complete_past_lessons(p_lesson_ids uuid[] default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  r record;
  v_done integer := 0;
  v_failed jsonb := '[]'::jsonb;
begin
  for r in
    select l.id, l.starts_at, coalesce(s.name, 'Turma') as student
    from public.lessons l left join public.students s on s.id = l.student_id
    where l.school_id = v_school and l.status = 'scheduled' and l.ends_at <= now()
      and (p_lesson_ids is null or l.id = any(p_lesson_ids))
    order by l.starts_at
  loop
    begin
      perform public.complete_lesson_internal(r.id, auth.uid(), 'attendance_confirmed_bulk');
      v_done := v_done + 1;
    exception when others then
      v_failed := v_failed || jsonb_build_object('lesson_id', r.id, 'starts_at', r.starts_at, 'student', r.student,
                                                 'reason', public.complete_lesson_reason(sqlerrm));
    end;
  end loop;
  return jsonb_build_object('done', v_done, 'failed', v_failed);
end;
$$;
revoke all on function public.complete_past_lessons(uuid[]) from public, anon;
grant execute on function public.complete_past_lessons(uuid[]) to authenticated;

-- ================================================================ automático (pg_cron)
create or replace function public.auto_complete_past_lessons()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  r record;
  v_done integer := 0;
begin
  for r in
    select l.id,
           (select m.user_id from public.school_members m
             where m.school_id = l.school_id and m.role = 'owner' and m.active
             order by m.created_at limit 1) as owner_id
    from public.lessons l
    left join public.school_lesson_settings c on c.school_id = l.school_id
    where l.status = 'scheduled'
      and coalesce(c.auto_complete, true)
      and l.ends_at <= now() - make_interval(hours => coalesce(c.auto_complete_hours, 2))
      and l.ends_at > now() - interval '60 days'         -- não mexe em aulas antigas esquecidas
    order by l.ends_at
    limit 500
  loop
    continue when r.owner_id is null;
    begin
      -- quem "confirma" é o dono da escola; o registro marca que foi automático
      perform public.complete_lesson_internal(r.id, r.owner_id, 'attendance_auto_confirmed');
      v_done := v_done + 1;
    exception when others then
      null;   -- fica agendada; aparece na lista do botão com o motivo
    end;
  end loop;
  return v_done;
end;
$$;
revoke all on function public.auto_complete_past_lessons() from public, anon, authenticated;

-- ================================================================ ajuste do dono
create or replace function public.get_lesson_auto_complete()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'auto_complete', coalesce((select c.auto_complete from public.school_lesson_settings c where c.school_id = public.current_owner_school()), true),
    'hours', coalesce((select c.auto_complete_hours from public.school_lesson_settings c where c.school_id = public.current_owner_school()), 2))
$$;
revoke all on function public.get_lesson_auto_complete() from public, anon;
grant execute on function public.get_lesson_auto_complete() to authenticated;

create or replace function public.set_lesson_auto_complete(p_enabled boolean, p_hours integer default 2)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
begin
  if p_hours is null or p_hours < 1 or p_hours > 48 then raise exception 'Escolha de 1 a 48 horas.'; end if;
  insert into public.school_lesson_settings (school_id, auto_complete, auto_complete_hours, updated_at)
  values (v_school, coalesce(p_enabled, true), p_hours, now())
  on conflict (school_id) do update set auto_complete = excluded.auto_complete, auto_complete_hours = excluded.auto_complete_hours, updated_at = now();
  return public.get_lesson_auto_complete();
end;
$$;
revoke all on function public.set_lesson_auto_complete(boolean, integer) from public, anon;
grant execute on function public.set_lesson_auto_complete(boolean, integer) to authenticated;

-- ================================================================ agenda do pg_cron: a cada 15 minutos
do $kwmt$
begin
  if exists (select 1 from pg_catalog.pg_extension where extname = 'pg_cron') then
    execute $c$select cron.schedule('kwmt-auto-complete-lessons', '*/15 * * * *', 'select public.auto_complete_past_lessons()')$c$;
  else
    raise notice 'pg_cron indisponível: o automático não foi agendado (o botão funciona normalmente).';
  end if;
end;
$kwmt$;
