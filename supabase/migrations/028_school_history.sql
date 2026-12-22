-- KWMT · 028 — Aba "Histórico": pagamentos e aulas feitas, mês a mês, numa consulta só (somente leitura).
-- Pagamentos: tudo que entrou (aulas avulsas/em grupo, pacotes, aluguéis), reembolsos, estornos,
-- pagamentos aos professores (agrupados por pagamento) e despesas lançadas.
-- Aulas feitas: aulas realizadas no mês, com alunos, professor, valor e situação do pagamento.
-- Só o dono da escola (current_owner_school). Não altera nenhuma tabela.

create or replace function public.get_school_history(p_month date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_month date := date_trunc('month', coalesce(p_month, (now() at time zone 'America/Sao_Paulo')::date))::date;
  v_start timestamptz := v_month::timestamp at time zone 'America/Sao_Paulo';
  v_end timestamptz := (v_month + interval '1 month')::timestamp at time zone 'America/Sao_Paulo';
  v_payments jsonb;
  v_lessons jsonb;
begin
  with
  lesson_names as (
    -- nomes de todos os alunos de cada aula (turma ou aluno único)
    select l.id as lesson_id,
           coalesce((select array_agg(s.name order by g.position, s.name)
                     from public.lesson_group_students g
                     join public.students s on s.school_id = g.school_id and s.id = g.student_id
                     where g.school_id = l.school_id and g.lesson_id = l.id),
                    array[(select s.name from public.students s where s.school_id = l.school_id and s.id = l.student_id)]) as names
    from public.lessons l
    where l.school_id = v_school
  ),
  ev as (
    -- pagamento de aula avulsa / em grupo (por aluno)
    select r.received_at as at, 'aula'::text as type,
           coalesce((select s.name from public.students s where s.school_id = r.school_id and s.id = coalesce(r.student_id, l.student_id)), 'Aluno') as person,
           coalesce(public.lesson_kind_label(lt.kind, lt.audience), 'Aula') || ' · ' ||
             to_char(l.starts_at at time zone 'America/Sao_Paulo', 'DD/MM HH24:MI') as detail,
           r.amount as amount, r.payment_method as method, coalesce(r.fee_amount, 0) as fee,
           exists (select 1 from public.lesson_receipt_voids v where v.school_id = r.school_id and v.lesson_receipt_id = r.id) as voided,
           (select v.reason from public.lesson_receipt_voids v where v.school_id = r.school_id and v.lesson_receipt_id = r.id) as void_reason
    from public.lesson_receipts r
    join public.lessons l on l.school_id = r.school_id and l.id = r.lesson_id
    left join public.lesson_types lt on lt.school_id = l.school_id and lt.id = l.lesson_type_id
    where r.school_id = v_school and r.received_at >= v_start and r.received_at < v_end

    union all
    -- pagamento de pacote
    select r.received_at, 'pacote', s.name,
           'Pacote de ' || sp.lessons_purchased || ' aula' || case when sp.lessons_purchased = 1 then '' else 's' end,
           r.amount, r.payment_method, coalesce(r.fee_amount, 0),
           exists (select 1 from public.package_receipt_voids v where v.school_id = r.school_id and v.package_receipt_id = r.id),
           (select v.reason from public.package_receipt_voids v where v.school_id = r.school_id and v.package_receipt_id = r.id)
    from public.package_receipts r
    join public.student_packages sp on sp.school_id = r.school_id and sp.id = r.student_package_id
    join public.students s on s.school_id = sp.school_id and s.id = sp.student_id
    where r.school_id = v_school and r.received_at >= v_start and r.received_at < v_end

    union all
    -- reembolso de pacote (sai dinheiro)
    select f.refunded_at, 'reembolso', s.name, 'Reembolso de pacote · ' || f.reason,
           -f.amount, f.payment_method, 0::numeric, false, null::text
    from public.package_receipt_refunds f
    join public.student_packages sp on sp.school_id = f.school_id and sp.id = f.student_package_id
    join public.students s on s.school_id = sp.school_id and s.id = sp.student_id
    where f.school_id = v_school and f.refunded_at >= v_start and f.refunded_at < v_end

    union all
    -- aluguel pago (cancelado não entra)
    select rt.paid_at, 'aluguel', rt.customer_name,
           'Aluguel · ' || coalesce(e.name, 'equipamento') || case when rt.quantity > 1 then ' ×' || rt.quantity else '' end,
           rt.total_amount, rt.payment_method, coalesce(rt.fee_amount, 0), false, null::text
    from public.rentals rt
    left join public.equipment e on e.school_id = rt.school_id and e.id = rt.equipment_id
    where rt.school_id = v_school and rt.paid and rt.status <> 'cancelled'
      and rt.paid_at >= v_start and rt.paid_at < v_end

    union all
    -- pagamento a professor: um item por professor e por pagamento (o "pagar o mês" grava várias aulas de uma vez)
    select p.paid_at, 'professor', t.name,
           'Pagamento ao professor · ' || count(*) || ' aula' || case when count(*) = 1 then '' else 's' end,
           -sum(p.amount), null::text, 0::numeric, false, null::text
    from public.lesson_payouts p
    join public.teachers t on t.school_id = p.school_id and t.id = p.teacher_id
    where p.school_id = v_school and p.paid_at is not null and p.paid_at >= v_start and p.paid_at < v_end
    group by p.paid_at, t.id, t.name

    union all
    -- despesa lançada
    select (x.expense_date::timestamp + interval '12 hours') at time zone 'America/Sao_Paulo', 'despesa', null::text,
           x.description, -x.amount, null::text, 0::numeric, false, null::text
    from public.school_expenses x
    where x.school_id = v_school and x.expense_date >= v_month and x.expense_date < (v_month + interval '1 month')::date
  ),
  done as (
    select l.id, l.starts_at, l.ends_at, l.student_package_id,
           coalesce(lt.kind, case when l.student_package_id is not null then 'pacote' else 'avulsa' end) as kind,
           lt.audience, lt.duration_minutes,
           t.name as teacher, loc.location_name as location, n.names,
           f.gross_amount, f.teacher_payout_amount,
           (select p.paid_at is not null from public.lesson_payouts p where p.school_id = l.school_id and p.lesson_id = l.id) as teacher_paid,
           (select count(*) from public.lesson_payers(l.id))::integer as payers,
           (select count(distinct coalesce(r.student_id, l.student_id)) from public.lesson_receipts r
             where r.school_id = l.school_id and r.lesson_id = l.id
               and not exists (select 1 from public.lesson_receipt_voids v where v.school_id = r.school_id and v.lesson_receipt_id = r.id))::integer as paid_count
    from public.lessons l
    join public.teachers t on t.school_id = l.school_id and t.id = l.teacher_id
    left join public.lesson_types lt on lt.school_id = l.school_id and lt.id = l.lesson_type_id
    left join public.school_locations loc on loc.school_id = l.school_id and loc.id = l.location_id
    left join public.lesson_financial_records f on f.school_id = l.school_id and f.lesson_id = l.id
    left join lesson_names n on n.lesson_id = l.id
    where l.school_id = v_school and l.status = 'completed' and l.starts_at >= v_start and l.starts_at < v_end
  )
  select
    coalesce((select jsonb_agg(jsonb_build_object(
                'at', at, 'type', type, 'person', person, 'detail', detail, 'amount', amount,
                'method', method, 'fee', fee, 'voided', voided, 'void_reason', void_reason)
              order by at desc) from ev), '[]'::jsonb),
    coalesce((select jsonb_agg(jsonb_build_object(
                'id', id, 'starts_at', starts_at, 'ends_at', ends_at, 'kind', kind, 'audience', audience,
                'minutes', coalesce(duration_minutes, round(extract(epoch from ends_at - starts_at) / 60)::integer),
                'students', to_jsonb(coalesce(names, array[]::text[])), 'teacher', teacher, 'location', location,
                'amount', gross_amount, 'teacher_amount', teacher_payout_amount, 'teacher_paid', coalesce(teacher_paid, false),
                'package', student_package_id is not null,
                'payers', payers, 'paid_count', paid_count)
              order by starts_at desc) from done), '[]'::jsonb)
  into v_payments, v_lessons;

  return jsonb_build_object(
    'month', to_char(v_month, 'YYYY-MM'),
    'payments', v_payments,
    'lessons', v_lessons,
    'totals', jsonb_build_object(
      'received', coalesce((select sum((e->>'amount')::numeric) from jsonb_array_elements(v_payments) e
                            where (e->>'type') in ('aula','pacote','aluguel') and not (e->>'voided')::boolean), 0),
      'refunded', coalesce((select -sum((e->>'amount')::numeric) from jsonb_array_elements(v_payments) e
                            where (e->>'type') = 'reembolso'), 0),
      'teachers_paid', coalesce((select -sum((e->>'amount')::numeric) from jsonb_array_elements(v_payments) e
                                 where (e->>'type') = 'professor'), 0),
      'expenses', coalesce((select -sum((e->>'amount')::numeric) from jsonb_array_elements(v_payments) e
                            where (e->>'type') = 'despesa'), 0),
      'fees', coalesce((select sum((e->>'fee')::numeric) from jsonb_array_elements(v_payments) e
                        where not (e->>'voided')::boolean), 0),
      'lessons_done', jsonb_array_length(v_lessons),
      'lessons_by_kind', coalesce((select jsonb_object_agg(k, c) from (
                           select l->>'kind' as k, count(*) as c from jsonb_array_elements(v_lessons) l group by 1) x), '{}'::jsonb)
    )
  );
end;
$$;

revoke all on function public.get_school_history(date) from public, anon;
grant execute on function public.get_school_history(date) to authenticated;
