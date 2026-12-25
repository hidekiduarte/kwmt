-- 040_package_validity_and_stuck_lessons.sql
-- KWMT · Pacotes com validade de 6 meses + aulas de pacote cancelado que não podiam virar "realizada".
--
-- O que muda:
--  1) package_default_expires_at(data): validade padrão = 6 meses depois da compra (fim do dia, horário de SP).
--     Se a compra foi lançada com data tão antiga que os 6 meses já passaram, conta 6 meses a partir de hoje.
--  2) create_student_package: todo pacote novo nasce com essa validade (o dono pode mudar ou tirar em Ajustar).
--  3) Pacotes ATIVOS que estavam sem validade ganham a validade padrão (nunca antes da última aula agendada).
--  4) record_lesson_financials: a validade passa a ser comparada com o horário da aula, não com o momento em
--     que se marca "realizada" (antes, uma aula do último dia não podia ser confirmada no dia seguinte).
--     Pacote cancelado ganha mensagem própria.
--  5) validate_student_package_lifecycle: reabertura momentânea de pacote cancelado (kwmt.package_reopen),
--     só mudando o status.
--  6) complete_past_lessons (botão do dono): aula de pacote cancelado que JÁ aconteceu pode ser marcada como
--     realizada; o pacote é reaberto só durante o registro e volta a ficar cancelado. A rotina automática
--     NÃO faz isso: essas aulas ficam na lista para o dono decidir.
--  7) remove_student: não deixa remover aluno com aula passada ainda "agendada" (era o que prendia a aula).
--  8) complete_lesson_reason: mensagem clara para pacote cancelado.
-- Sem DROP, sem CASCADE, sem apagar dados.

begin;

create or replace function public.package_default_expires_at(p_purchase date)
returns timestamptz
language sql
stable
set search_path to ''
as $$
  select case
    when ((p_purchase + interval '6 months')::date + 1)::timestamp at time zone 'America/Sao_Paulo' - interval '1 second' > now()
      then ((p_purchase + interval '6 months')::date + 1)::timestamp at time zone 'America/Sao_Paulo' - interval '1 second'
    else (((now() at time zone 'America/Sao_Paulo')::date + interval '6 months')::date + 1)::timestamp at time zone 'America/Sao_Paulo' - interval '1 second'
  end
$$;
revoke all on function public.package_default_expires_at(date) from public, anon;
grant execute on function public.package_default_expires_at(date) to authenticated;

CREATE OR REPLACE FUNCTION public.create_student_package(student_name text, unit_price numeric, lesson_count integer, is_paid boolean DEFAULT false, payment_method text DEFAULT NULL::text, purchase_date date DEFAULT CURRENT_DATE, target_student uuid DEFAULT NULL::uuid, student_phone text DEFAULT NULL::text, pay_channel text DEFAULT 'direct'::text, pay_installments integer DEFAULT 1)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_school_id uuid := public.current_owner_school();
  v_student_id uuid;
  v_student_name text;
  v_offer_id uuid;
  v_package_id uuid;
  v_total numeric(10,2);
  v_purchased_at timestamptz;
  v_quote jsonb := null;
begin
  if unit_price is null or unit_price <= 0 then
    raise exception 'Unit price must be greater than zero';
  end if;
  if lesson_count is null or lesson_count <= 0 then
    raise exception 'Lesson count must be a positive integer';
  end if;
  if purchase_date is null then
    raise exception 'Purchase date is required';
  end if;
  if is_paid and payment_method not in ('cash','pix','credit_card','debit_card','bank_transfer','other') then
    raise exception 'A valid payment method is required for a paid package';
  end if;
  if not is_paid and payment_method is not null then
    raise exception 'Payment method must be empty for an unpaid package';
  end if;

  v_total := round(unit_price * lesson_count, 2);
  if is_paid then
    v_quote := public.compute_payment_quote(v_total,
      public.school_fee_rate(v_school_id, pay_channel, payment_method, pay_installments));
  end if;

  v_student_id := public.resolve_owner_student(v_school_id, target_student, student_name, student_phone);
  select s.name into v_student_name from public.students s where s.id = v_student_id;

  v_purchased_at := purchase_date::timestamp at time zone 'America/Sao_Paulo';

  insert into public.package_offers (school_id, name, lesson_count, price, validity_days, active)
  values (v_school_id, 'Pacote de ' || lesson_count::text || ' aulas', lesson_count, v_total, null, true)
  returning id into v_offer_id;

  insert into public.student_packages (
    school_id, student_id, package_offer_id, lessons_purchased,
    contracted_amount, purchased_at, expires_at, status
  ) values (
    v_school_id, v_student_id, v_offer_id, lesson_count,
    v_total, v_purchased_at, public.package_default_expires_at(purchase_date), 'active'
  ) returning id into v_package_id;

  if is_paid then
    insert into public.package_receipts (
      school_id, student_package_id, amount, payment_method, received_at,
      payment_channel, installments, fee_rate, charged_amount, fee_amount
    ) values (
      v_school_id, v_package_id, v_total, payment_method, v_purchased_at,
      coalesce(pay_channel, 'direct'), coalesce(pay_installments, 1),
      (v_quote->>'rate')::numeric, (v_quote->>'charged')::numeric, (v_quote->>'fee')::numeric
    );
  end if;

  return jsonb_build_object(
    'student_id', v_student_id,
    'student_name', v_student_name,
    'student_package_id', v_package_id,
    'package_offer_id', v_offer_id,
    'lessons_purchased', lesson_count,
    'contracted_amount', v_total,
    'is_paid', is_paid,
    'purchased_at', v_purchased_at,
    'expires_at', public.package_default_expires_at(purchase_date),
    'quote', v_quote
  );
end;
$function$;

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
    -- 040: a validade é comparada com o HORÁRIO DA AULA (linha abaixo), não com o momento em que se marca
    -- como realizada. Assim uma aula dada dentro da validade continua podendo ser confirmada depois.
    if v_package_status = 'cancelled' then
      raise exception 'Student package was cancelled';
    end if;
    if v_package_status <> 'active' then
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

CREATE OR REPLACE FUNCTION public.validate_student_package_lifecycle()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
begin
  if tg_op = 'INSERT' then
    if new.lessons_used <> 0 then
      raise exception 'A new package must start with zero lessons used';
    end if;
    if new.status <> 'active' then
      raise exception 'A new package must start active';
    end if;
    if new.expires_at is not null and new.expires_at <= now() then
      raise exception 'A new package cannot be created with an expired validity date';
    end if;
    return new;
  end if;

  if pg_catalog.current_setting('kwmt.undo_package_credit', true) = old.id::text then
    if new.lessons_used = old.lessons_used - 1
       and new.lessons_purchased = old.lessons_purchased
       and new.contracted_amount = old.contracted_amount
       and new.student_id = old.student_id
       and (new.status = old.status or (old.status = 'completed' and new.status = 'active')) then
      return new;
    end if;
    raise exception 'Devolução de crédito do pacote inválida.';
  end if;

  -- 040: reabertura momentânea de um pacote cancelado, só para registrar uma aula que já aconteceu
  -- (usada por complete_past_lessons). Nada além do status pode mudar.
  if pg_catalog.current_setting('kwmt.package_reopen', true) = old.id::text
     and old.status = 'cancelled' and new.status = 'active' then
    if new.lessons_used = old.lessons_used
       and new.lessons_purchased = old.lessons_purchased
       and new.contracted_amount = old.contracted_amount
       and new.student_id = old.student_id
       and new.expires_at is not distinct from old.expires_at
       and new.lessons_used < new.lessons_purchased then
      return new;
    end if;
    raise exception 'Reabertura de pacote inválida.';
  end if;

  if pg_catalog.current_setting('kwmt.package_edit', true) = old.id::text then
    if new.lessons_used = old.lessons_used
       and new.student_id = old.student_id
       and new.lessons_purchased >= new.lessons_used
       and old.status <> 'cancelled'
       and (new.status = old.status
            or (old.status in ('completed', 'expired') and new.status = 'active' and new.lessons_used < new.lessons_purchased)
            or (new.status = 'completed' and new.lessons_used = new.lessons_purchased)) then
      return new;
    end if;
    raise exception 'Ajuste de pacote inválido.';
  end if;

  if old.status in ('completed','expired','cancelled')
     and new.status is distinct from old.status then
    raise exception 'A terminal package status cannot be reactivated or changed';
  end if;

  if new.status = 'completed'
     and new.lessons_used <> new.lessons_purchased then
    raise exception 'A package can only be completed after all lessons are consumed';
  end if;

  if new.lessons_used < old.lessons_used then
    raise exception 'Consumed package credits cannot be restored by editing the counter';
  end if;

  if new.lessons_used > new.lessons_purchased then
    raise exception 'Consumed lessons cannot exceed purchased lessons';
  end if;

  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.remove_student(p_student_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_school uuid := public.current_owner_school();
  v_summary jsonb;
  v_future integer;
begin
  if not exists (select 1 from public.students s
                 where s.id = p_student_id and s.school_id = v_school and s.removed_at is null) then
    raise exception 'Aluno não encontrado nesta escola.';
  end if;

  select count(*) into v_future from public.lessons l
  where l.school_id = v_school and l.status = 'scheduled' and l.starts_at > now()
    and l.id in (select public.student_lesson_ids(p_student_id));
  if v_future > 0 then
    raise exception 'Este aluno tem % aula(s) marcada(s). Cancele essas aulas antes de remover.', v_future;
  end if;

  -- 040: aulas que já passaram mas continuam "agendadas" ficariam presas depois da remoção.
  select count(*) into v_future from public.lessons l
  where l.school_id = v_school and l.status = 'scheduled' and l.starts_at <= now()
    and l.id in (select public.student_lesson_ids(p_student_id));
  if v_future > 0 then
    raise exception 'Este aluno tem % aula(s) que já passaram e ainda estão como agendadas. Marque como realizadas ou cancele antes de remover.', v_future;
  end if;

  v_summary := public.student_summary(p_student_id);

  if (v_summary->>'can_delete')::boolean then
    delete from public.student_access_invites where student_id = p_student_id;
    delete from public.student_private_details where student_id = p_student_id;
    delete from public.students where id = p_student_id;
    return jsonb_build_object('action', 'deleted');
  end if;

  delete from public.student_access_invites where student_id = p_student_id and claimed_at is null;
  delete from public.student_private_details where student_id = p_student_id;
  update public.student_accounts set active = false where student_id = p_student_id and active;
  update public.booking_requests set status = 'rejected' where student_id = p_student_id and status = 'pending';
  update public.student_packages set status = 'cancelled' where student_id = p_student_id and status = 'active';
  update public.students set name = 'Aluno removido', phone = null, removed_at = now() where id = p_student_id;
  return jsonb_build_object('action', 'removed');
end;
$function$;

CREATE OR REPLACE FUNCTION public.complete_lesson_reason(p_msg text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
  select case
    when p_msg ilike '%recebe por aula%' then 'O professor não tem valor por aula definido (Ajustes → Equipe).'
    when p_msg ilike '%package was cancelled%' then 'O pacote desta aula foi cancelado. Se a aula aconteceu, use o botão Marcar como realizadas; se não, cancele a aula.'
    when p_msg ilike '%not active or has expired%' then 'O pacote do aluno está vencido ou encerrado.'
    when p_msg ilike '%no remaining lessons%' then 'O pacote do aluno não tem mais aulas.'
    when p_msg ilike '%expiration date%' then 'A aula é depois da validade do pacote.'
    when p_msg ilike '%saldo devedor%' then 'O pacote está com pagamento atrasado: registre o pagamento antes.'
    when p_msg ilike '%package%' then 'Problema no pacote do aluno.'
    when p_msg ilike '%lesson type%' then 'A aula está sem tipo de aula.'
    else left(p_msg, 200)
  end
$function$;


create or replace function public.complete_past_lessons(p_lesson_ids uuid[] default null)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_school uuid := public.current_owner_school();
  r record;
  v_done integer := 0;
  v_failed jsonb := '[]'::jsonb;
begin
  for r in
    select l.id, l.starts_at, coalesce(s.name, 'Turma') as student, sp.id as pkg_id, sp.status as pkg_status
    from public.lessons l
    left join public.students s on s.id = l.student_id
    left join public.student_packages sp on sp.id = l.student_package_id and sp.school_id = l.school_id
    where l.school_id = v_school and l.status = 'scheduled' and l.ends_at <= now()
      and (p_lesson_ids is null or l.id = any(p_lesson_ids))
    order by l.starts_at
  loop
    begin
      if r.pkg_status = 'cancelled' then
        -- a aula aconteceu antes do cancelamento: reabre o pacote só para registrar e cancela de novo
        perform pg_catalog.set_config('kwmt.package_reopen', r.pkg_id::text, true);
        update public.student_packages set status = 'active' where id = r.pkg_id and school_id = v_school;
        perform pg_catalog.set_config('kwmt.package_reopen', '', true);
        perform public.complete_lesson_internal(r.id, auth.uid(), 'attendance_confirmed_bulk');
        update public.student_packages set status = 'cancelled'
        where id = r.pkg_id and school_id = v_school and status = 'active';
      else
        perform public.complete_lesson_internal(r.id, auth.uid(), 'attendance_confirmed_bulk');
      end if;
      v_done := v_done + 1;
    exception when others then
      perform pg_catalog.set_config('kwmt.package_reopen', '', true);
      v_failed := v_failed || jsonb_build_object('lesson_id', r.id, 'starts_at', r.starts_at, 'student', r.student,
                                                 'reason', public.complete_lesson_reason(sqlerrm));
    end;
  end loop;
  return jsonb_build_object('done', v_done, 'failed', v_failed);
end;
$function$;

-- 3) pacotes ativos sem validade: 6 meses da compra, nunca antes da última aula agendada do pacote
update public.student_packages sp
   set expires_at = greatest(
         public.package_default_expires_at((sp.purchased_at at time zone 'America/Sao_Paulo')::date),
         coalesce((select max(l.ends_at) from public.lessons l
                   where l.school_id = sp.school_id and l.student_package_id = sp.id and l.status = 'scheduled'),
                  '-infinity'::timestamptz))
 where sp.status = 'active' and sp.expires_at is null;

commit;
