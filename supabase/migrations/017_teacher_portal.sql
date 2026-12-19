-- =====================================================================
-- KWMT · 017 · Área do professor
-- ---------------------------------------------------------------------
-- * teacher_lesson_payout_estimate: quanto o professor vai receber por
--   uma aula ainda não concluída (mesma regra do repasse na conclusão).
-- * get_teacher_portal(p_month): para o professor logado — as aulas dele
--   com data, local, alunos e celular dos alunos, quanto recebe por aula,
--   o que já foi pago e o resumo do mês. Só as aulas do próprio professor.
-- * get_teacher_rates: passa a dizer se há convite pendente.
-- Somente leitura de dados. Sem CASCADE. Não apaga nada.
-- =====================================================================

-- Tipo da aula para o repasse: pacote se tiver pacote; senão o tipo cadastrado.
create or replace function public.lesson_payout_kind(p_lesson_id uuid)
returns text
language sql stable security definer set search_path = ''
as $$
  select case when l.student_package_id is not null then 'pacote'
              else coalesce(lt.kind, case lt.category when 'group' then 'grupo' else 'avulsa' end) end
  from public.lessons l
  left join public.lesson_types lt on lt.school_id = l.school_id and lt.id = l.lesson_type_id
  where l.id = p_lesson_id
$$;

-- Estimativa do repasse de uma aula ainda não concluída. Nulo = regra não definida.
create or replace function public.teacher_lesson_payout_estimate(p_lesson_id uuid)
returns numeric
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_lesson public.lessons%rowtype;
  v_kind text;
  v_count integer := 1;
  v_gross numeric(10,2);
  v_type text;
  v_value numeric(10,2);
begin
  select * into v_lesson from public.lessons l where l.id = p_lesson_id;
  if not found then return null; end if;
  v_kind := public.lesson_payout_kind(p_lesson_id);

  if v_lesson.student_package_id is not null then
    select round(sp.contracted_amount / nullif(sp.lessons_purchased, 0), 2) into v_gross
    from public.student_packages sp
    where sp.school_id = v_lesson.school_id and sp.id = v_lesson.student_package_id;
  else
    if v_kind = 'grupo' then v_count := public.lesson_student_count(p_lesson_id); end if;
    select lt.price * v_count into v_gross
    from public.lesson_types lt
    where lt.school_id = v_lesson.school_id and lt.id = v_lesson.lesson_type_id;
  end if;

  select r.payout_type, r.payout_value into v_type, v_value
  from public.teacher_kind_rates r
  where r.teacher_id = v_lesson.teacher_id and r.kind = v_kind;

  if found then
    if v_type = 'percentage' then return round(coalesce(v_gross, 0) * v_value / 100, 2); end if;
    return v_value * case when v_kind = 'grupo' then v_count else 1 end;
  end if;

  select pr.payout_type, pr.payout_value into v_type, v_value
  from public.teacher_payout_rules pr
  where pr.school_id = v_lesson.school_id and pr.teacher_id = v_lesson.teacher_id
    and (pr.lesson_type_id = v_lesson.lesson_type_id or pr.lesson_type_id is null)
  order by (pr.lesson_type_id is not null) desc
  limit 1;
  if not found then return null; end if;
  if v_type = 'percentage' then return round(coalesce(v_gross, 0) * v_value / 100, 2); end if;
  return v_value;
end;
$$;

-- Área do professor: só as aulas do professor logado.
create or replace function public.get_teacher_portal(p_month date default null)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_teacher public.teachers%rowtype;
  v_school_name text;
  v_month date := date_trunc('month', coalesce(p_month, (now() at time zone 'America/Sao_Paulo')::date))::date;
  v_start timestamptz := v_month::timestamp at time zone 'America/Sao_Paulo';
  v_end timestamptz := (v_month + interval '1 month')::timestamp at time zone 'America/Sao_Paulo';
  v_lessons jsonb;
begin
  if auth.uid() is null then raise exception 'Entre na sua conta para ver sua agenda.'; end if;

  select t.* into v_teacher
  from public.teachers t
  where t.user_id = auth.uid() and t.active = true and public.is_assigned_teacher(t.id)
  order by t.created_at
  limit 1;
  if not found then
    raise exception 'Esta conta ainda não está ligada a um professor da escola. Fale com a escola.';
  end if;
  select s.name into v_school_name from public.schools s where s.id = v_teacher.school_id;

  with base as (
    select l.*,
           public.lesson_payout_kind(l.id) as kind,
           lt.audience,
           loc.location_name,
           f.teacher_payout_amount as payout_final,
           p.amount as paid_amount, p.paid_at
    from public.lessons l
    left join public.lesson_types lt on lt.school_id = l.school_id and lt.id = l.lesson_type_id
    left join public.school_locations loc on loc.school_id = l.school_id and loc.id = l.location_id
    left join public.lesson_financial_records f on f.school_id = l.school_id and f.lesson_id = l.id
    left join public.lesson_payouts p on p.school_id = l.school_id and p.lesson_id = l.id
    where l.school_id = v_teacher.school_id and l.teacher_id = v_teacher.id
      and (l.starts_at >= least(v_start, now() - interval '60 days') and l.starts_at < greatest(v_end, now() + interval '120 days')
           or (f.id is not null and p.id is null))
  ), lr as (
    select b.*,
           case when b.status = 'cancelled' then 0
                when b.payout_final is not null then b.payout_final
                else public.teacher_lesson_payout_estimate(b.id) end as payout
    from base b
  )
  select jsonb_build_object(
    'teacher', jsonb_build_object('id', v_teacher.id, 'name', v_teacher.name, 'school', v_school_name),
    'month', to_char(v_month, 'YYYY-MM'),
    'summary', jsonb_build_object(
      'lessons_month', (select count(*) from lr r where r.status <> 'cancelled' and r.starts_at >= v_start and r.starts_at < v_end),
      'done_month', (select count(*) from lr r where r.status = 'completed' and r.starts_at >= v_start and r.starts_at < v_end),
      'earned_month', coalesce((select sum(r.payout_final) from lr r where r.status = 'completed' and r.starts_at >= v_start and r.starts_at < v_end), 0),
      'expected_month', coalesce((select sum(r.payout) from lr r where r.status = 'scheduled' and r.starts_at >= v_start and r.starts_at < v_end), 0),
      'paid_month', coalesce((select sum(p.amount) from public.lesson_payouts p
                              where p.school_id = v_teacher.school_id and p.teacher_id = v_teacher.id
                                and p.paid_at >= v_start and p.paid_at < v_end), 0),
      'to_receive', coalesce((select sum(r.payout_final) from lr r where r.status = 'completed' and r.paid_amount is null), 0),
      'missing_rate', exists (select 1 from lr r where r.status = 'scheduled' and r.payout is null)),
    'lessons', coalesce((
      select jsonb_agg(jsonb_build_object(
        'lesson_id', r.id, 'starts_at', r.starts_at, 'ends_at', r.ends_at, 'status', r.status,
        'kind', r.kind, 'audience', r.audience, 'location', r.location_name,
        'payout', r.payout, 'payout_final', r.payout_final is not null,
        'paid', r.paid_amount is not null, 'paid_amount', r.paid_amount, 'paid_at', r.paid_at,
        'students', (select jsonb_agg(jsonb_build_object('name', s.name, 'phone', s.phone) order by m.o)
                     from (select g.student_id, g.position::integer as o from public.lesson_group_students g where g.lesson_id = r.id
                           union all
                           select r.student_id, 1
                           where not exists (select 1 from public.lesson_group_students g where g.lesson_id = r.id)) m
                     join public.students s on s.school_id = r.school_id and s.id = m.student_id))
        order by r.starts_at)
      from lr r), '[]'::jsonb)
  ) into v_lessons;

  return v_lessons;
end;
$$;

-- Equipe: mostra também se há convite pendente.
create or replace function public.get_teacher_rates()
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
begin
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'teacher_id', t.id, 'name', t.name, 'active', t.active, 'has_app', t.user_id is not null,
      'invite_pending', t.user_id is null and exists (
        select 1 from public.teacher_access_invites i
        where i.teacher_id = t.id and i.claimed_at is null and i.expires_at > now()),
      'rates', coalesce((select jsonb_object_agg(r.kind, jsonb_build_object('payout_type', r.payout_type, 'payout_value', r.payout_value))
                         from public.teacher_kind_rates r where r.teacher_id = t.id), '{}'::jsonb))
      order by lower(t.name))
    from public.teachers t where t.school_id = v_school
  ), '[]'::jsonb);
end;
$$;

-- ------------------------------------------------------------ permissões
revoke all on function public.lesson_payout_kind(uuid) from public, anon, authenticated;
revoke all on function public.teacher_lesson_payout_estimate(uuid) from public, anon, authenticated;
revoke all on function public.get_teacher_portal(date) from public, anon;
grant execute on function public.get_teacher_portal(date) to authenticated;
