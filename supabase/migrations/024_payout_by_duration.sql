-- =====================================================================
-- KWMT · 024 · Valor do professor proporcional à duração da aula
-- ---------------------------------------------------------------------
-- O valor FIXO que o professor recebe (Ajustes > Equipe) passa a valer
-- para uma aula de 60 minutos; aulas de outra duração recebem proporcional:
--   30 min = metade (R$ 70 -> R$ 35), 90 min = 1,5x.
-- Valor em porcentagem não muda (já acompanha o preço da aula).
-- Aula sem tipo de aula definido (pacote antigo) conta como 60 min.
-- Não altera repasses já calculados nem pagos. Sem CASCADE. Não apaga dados.
-- =====================================================================

create or replace function public.lesson_duration_factor(p_lesson_type_id uuid)
returns numeric
language sql stable security definer set search_path = ''
as $$
  select coalesce((select greatest(lt.duration_minutes, 1)::numeric / 60
                   from public.lesson_types lt where lt.id = p_lesson_type_id), 1)
$$;
revoke all on function public.lesson_duration_factor(uuid) from public, anon;
revoke all on function public.lesson_duration_factor(uuid) from authenticated;  -- uso interno (funções do sistema)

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
  v_factor numeric := public.lesson_duration_factor(new.lesson_type_id);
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
      v_payout := round(v_rule_value * v_factor, 2);  -- valor fixo é por AULA de 60 min (turma conta como uma aula); 30 min = metade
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
      v_payout := round(v_rule_value * v_factor, 2);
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
    return round(v_value * public.lesson_duration_factor(v_lesson.lesson_type_id), 2);  -- por aula de 60 min; 30 min = metade
  end if;

  select pr.payout_type, pr.payout_value into v_type, v_value
  from public.teacher_payout_rules pr
  where pr.school_id = v_lesson.school_id and pr.teacher_id = v_lesson.teacher_id
    and (pr.lesson_type_id = v_lesson.lesson_type_id or pr.lesson_type_id is null)
  order by (pr.lesson_type_id is not null) desc
  limit 1;
  if not found then return null; end if;
  if v_type = 'percentage' then return round(coalesce(v_gross, 0) * v_value / 100, 2); end if;
  return round(v_value * public.lesson_duration_factor(v_lesson.lesson_type_id), 2);
end;
$function$;
