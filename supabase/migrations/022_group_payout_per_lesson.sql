-- =====================================================================
-- KWMT · 022 · Repasse do professor na aula em grupo + tabela de pagamentos
-- ---------------------------------------------------------------------
-- 1) Aula em grupo: o valor FIXO do professor passa a ser por AULA (antes
--    era multiplicado pelo número de alunos: turma de 2 com R$100 virava
--    R$200). Em % continua sobre o total da turma.
-- 2) Corrige as aulas em grupo já concluídas e AINDA NÃO PAGAS ao professor
--    que foram calculadas do jeito antigo (só recalcula o valor derivado;
--    nenhum pagamento de aluno ou repasse já pago é alterado).
-- 3) Relatório de repasse e "pagar" aceitam "tudo" (todos os meses), além
--    de um mês; cada aula traz a data em que o repasse foi pago.
-- Sem CASCADE. Não apaga dados.
-- =====================================================================

-- ------------------------------------------------------------ 1) cálculo
CREATE OR REPLACE FUNCTION public.record_lesson_financials()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_gross numeric(10,2);
  v_payout numeric(10,2);
  v_rule_value numeric(10,2);
  v_rule_type text;
  v_package_price numeric(10,2);
  v_lessons_purchased integer;
  v_lessons_used integer;
  v_package_status text;
  v_package_expires_at timestamptz;
  v_package_student_id uuid;
  v_lesson_price numeric(10,2);
  v_kind text;
  v_count integer := 1;
begin
  if new.status <> 'completed' or old.status = 'completed' then return new; end if;
  if old.status = 'cancelled' then raise exception 'Cancelled lessons cannot be completed'; end if;
  if new.attendance_confirmed_at is null or new.attendance_confirmed_by is null then
    raise exception 'Lesson completion requires confirmed attendance';
  end if;
  if exists (select 1 from public.lesson_financial_records r where r.school_id = new.school_id and r.lesson_id = new.id) then
    return new;
  end if;

  if new.student_package_id is not null then
    v_kind := 'pacote';
    select sp.contracted_amount, sp.lessons_purchased, sp.lessons_used,
           sp.status, sp.expires_at, sp.student_id
      into v_package_price, v_lessons_purchased, v_lessons_used,
           v_package_status, v_package_expires_at, v_package_student_id
    from public.student_packages sp
    where sp.school_id = new.school_id and sp.id = new.student_package_id
    for update;
    if not found then raise exception 'Student package not found for this school'; end if;
    if v_package_student_id <> new.student_id then raise exception 'Student package does not belong to the lesson student'; end if;
    if v_package_status <> 'active' or (v_package_expires_at is not null and v_package_expires_at <= now()) then
      raise exception 'Student package is not active or has expired';
    end if;
    if v_package_expires_at is not null and new.ends_at > v_package_expires_at then
      raise exception 'Lesson must end on or before the student package expiration date';
    end if;
    if v_lessons_used >= v_lessons_purchased then raise exception 'Student package has no remaining lessons'; end if;
    v_gross := round(v_package_price / v_lessons_purchased, 2);
    if v_lessons_used + 1 = v_lessons_purchased then
      v_gross := v_package_price - (round(v_package_price / v_lessons_purchased, 2) * (v_lessons_purchased - 1));
    end if;
    update public.student_packages
      set lessons_used = lessons_used + 1,
          status = case when lessons_used + 1 >= lessons_purchased then 'completed' else status end
    where school_id = new.school_id and id = new.student_package_id;
  else
    if new.lesson_type_id is null then raise exception 'A lesson type is required for a non-package lesson'; end if;
    select lt.price, coalesce(lt.kind, case lt.category when 'group' then 'grupo' else 'avulsa' end)
      into v_lesson_price, v_kind
    from public.lesson_types lt
    where lt.school_id = new.school_id and lt.id = new.lesson_type_id and lt.active = true;
    if not found then raise exception 'Active lesson type not found for this school'; end if;
    v_count := case when v_kind = 'grupo' then greatest(public.lesson_student_count(new.id), 1) else 1 end;
    v_gross := v_lesson_price * v_count;
  end if;

  -- 1) regra do professor por tipo de aula (avulsa / pacote / grupo); valor fixo = por aula
  select r.payout_type, r.payout_value into v_rule_type, v_rule_value
  from public.teacher_kind_rates r
  where r.teacher_id = new.teacher_id and r.kind = v_kind;

  if found then
    if v_rule_type = 'percentage' then
      v_payout := round(v_gross * v_rule_value / 100, 2);
    else
      v_payout := v_rule_value;  -- valor fixo é por AULA (turma conta como uma aula)
    end if;
  else
    -- 2) regras antigas: por modalidade, depois a geral
    select pr.payout_type, pr.payout_value
      into v_rule_type, v_rule_value
    from public.teacher_payout_rules pr
    where pr.school_id = new.school_id
      and pr.teacher_id = new.teacher_id
      and (pr.lesson_type_id = new.lesson_type_id or pr.lesson_type_id is null)
    order by (pr.lesson_type_id is not null) desc
    limit 1;
    if not found then
      raise exception 'Defina quanto este professor recebe por aula (Ajustes > Equipe) antes de confirmar a presença.';
    end if;
    if v_rule_type = 'percentage' then
      v_payout := round(v_gross * v_rule_value / 100, 2);
    else
      v_payout := v_rule_value;
    end if;
  end if;

  insert into public.lesson_financial_records (
    school_id, lesson_id, lesson_type_id, student_package_id,
    gross_amount, teacher_payout_amount
  ) values (
    new.school_id, new.id, new.lesson_type_id, new.student_package_id,
    v_gross, v_payout
  ) on conflict (school_id, lesson_id) do nothing;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.teacher_lesson_payout_estimate(p_lesson_id uuid)
 RETURNS numeric
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
    return v_value;  -- valor fixo é por aula, também na turma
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
$function$;

-- ------------------------------------------------------------ 2) acerto das turmas já concluídas e não pagas
update public.lesson_financial_records f
set teacher_payout_amount = r.payout_value
from public.lessons l
join public.lesson_types lt on lt.id = l.lesson_type_id
join public.teacher_kind_rates r on r.teacher_id = l.teacher_id and r.kind = 'grupo' and r.payout_type = 'fixed_amount'
where f.school_id = l.school_id and f.lesson_id = l.id
  and l.status = 'completed' and l.student_package_id is null and lt.kind = 'grupo'
  and public.lesson_student_count(l.id) > 1
  and f.teacher_payout_amount = r.payout_value * public.lesson_student_count(l.id)
  and not exists (select 1 from public.lesson_payouts p where p.school_id = l.school_id and p.lesson_id = l.id);

-- ------------------------------------------------------------ 3) relatório e pagamento (mês ou tudo)
drop function if exists public.get_teacher_payout_report(date);
drop function if exists public.pay_teacher_month(uuid, date);

create or replace function public.get_teacher_payout_report(p_month date default null, p_all boolean default false)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_month date := date_trunc('month', coalesce(p_month, (now() at time zone 'America/Sao_Paulo')::date))::date;
  v_start timestamptz := v_month::timestamp at time zone 'America/Sao_Paulo';
  v_end timestamptz := (v_month + interval '1 month')::timestamp at time zone 'America/Sao_Paulo';
begin
  return (
    with done as (
      select l.id, l.teacher_id, l.starts_at, f.teacher_payout_amount as amount,
             p.amount as paid_amount, p.paid_at, public.lesson_payout_kind(l.id) as kind,
             public.lesson_student_count(l.id) as students,
             (coalesce(p_all, false) or (l.starts_at >= v_start and l.starts_at < v_end)) as in_month
      from public.lessons l
      join public.lesson_financial_records f on f.school_id = l.school_id and f.lesson_id = l.id
      left join public.lesson_payouts p on p.school_id = l.school_id and p.lesson_id = l.id
      where l.school_id = v_school and l.status = 'completed'
    ), per as (
      select t.id, t.name, t.active,
             (select count(*) from done d where d.teacher_id = t.id and d.in_month) as lessons,
             (select count(*) from done d where d.teacher_id = t.id and d.in_month and d.paid_amount is not null) as lessons_paid,
             -- total = o que já foi pago (valor registrado no pagamento) + o que falta pagar
             coalesce((select sum(coalesce(d.paid_amount, d.amount)) from done d where d.teacher_id = t.id and d.in_month), 0) as total,
             coalesce((select sum(d.paid_amount) from done d where d.teacher_id = t.id and d.in_month), 0) as paid,
             coalesce((select sum(d.amount) from done d where d.teacher_id = t.id and d.in_month and d.paid_amount is null), 0) as due,
             coalesce((select sum(d.amount) from done d where d.teacher_id = t.id and d.paid_amount is null), 0) as due_all,
             (select max(d.paid_at) from done d where d.teacher_id = t.id and d.in_month) as last_paid_at,
             (select count(*) from public.lessons l where l.school_id = v_school and l.teacher_id = t.id and l.status = 'scheduled'
                and (coalesce(p_all, false) or (l.starts_at >= v_start and l.starts_at < v_end))) as scheduled,
             coalesce((select jsonb_agg(jsonb_build_object('lesson_id', d.id, 'starts_at', d.starts_at, 'kind', d.kind,
                         'students', d.students,
                         'student', coalesce((select string_agg(s.name, ', ') from public.lesson_payers(d.id) lp
                                              join public.students s on s.id = lp.student_id), ''),
                         'amount', coalesce(d.paid_amount, d.amount), 'paid', d.paid_amount is not null, 'paid_at', d.paid_at) order by d.starts_at)
                       from done d where d.teacher_id = t.id and d.in_month), '[]'::jsonb) as items
      from public.teachers t
      where t.school_id = v_school
    )
    select jsonb_build_object(
      'month', case when coalesce(p_all, false) then null else to_char(v_month, 'YYYY-MM') end,
      'all', coalesce(p_all, false),
      'teachers', coalesce((select jsonb_agg(jsonb_build_object('teacher_id', id, 'name', name, 'lessons', lessons,
                    'lessons_paid', lessons_paid, 'total', total, 'paid', paid, 'due', due, 'due_all', due_all,
                    'last_paid_at', last_paid_at, 'scheduled', scheduled, 'items', items)
                    order by due desc, lower(name))
                  from per where active or lessons > 0 or due_all > 0), '[]'::jsonb),
      'lessons', coalesce((select sum(lessons) from per), 0),
      'total', coalesce((select sum(total) from per), 0),
      'due', coalesce((select sum(due) from per), 0),
      'paid', coalesce((select sum(paid) from per), 0)));
end;
$$;

create or replace function public.pay_teacher_month(p_teacher_id uuid, p_month date default null, p_all boolean default false)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_month date := date_trunc('month', coalesce(p_month, (now() at time zone 'America/Sao_Paulo')::date))::date;
  v_start timestamptz := v_month::timestamp at time zone 'America/Sao_Paulo';
  v_end timestamptz := (v_month + interval '1 month')::timestamp at time zone 'America/Sao_Paulo';
  v_count integer;
  v_amount numeric;
begin
  if not exists (select 1 from public.teachers t where t.id = p_teacher_id and t.school_id = v_school) then
    raise exception 'Professor não encontrado nesta escola.';
  end if;
  with ins as (
    insert into public.lesson_payouts (school_id, lesson_id, teacher_id, amount, paid_at)
    select v_school, l.id, l.teacher_id, f.teacher_payout_amount, now()
    from public.lessons l
    join public.lesson_financial_records f on f.school_id = l.school_id and f.lesson_id = l.id
    where l.school_id = v_school and l.teacher_id = p_teacher_id and l.status = 'completed'
      and (coalesce(p_all, false) or (l.starts_at >= v_start and l.starts_at < v_end))
      and not exists (select 1 from public.lesson_payouts p where p.school_id = l.school_id and p.lesson_id = l.id)
    on conflict (school_id, lesson_id) do nothing
    returning amount
  )
  select count(*), coalesce(sum(amount), 0) into v_count, v_amount from ins;
  if v_count = 0 then
    raise exception '%', case when coalesce(p_all, false) then 'Não há repasse em aberto deste professor.' else 'Não há repasse em aberto deste professor neste mês.' end;
  end if;
  return jsonb_build_object('lessons', v_count, 'amount', v_amount);
end;
$$;

revoke all on function public.get_teacher_payout_report(date, boolean) from public, anon;
revoke all on function public.pay_teacher_month(uuid, date, boolean) from public, anon;
grant execute on function public.get_teacher_payout_report(date, boolean) to authenticated;
grant execute on function public.pay_teacher_month(uuid, date, boolean) to authenticated;
