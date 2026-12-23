-- KWMT · 035 — Editar e apagar aulas depois de salvas.
-- 1) get_lesson_for_edit(): dados da aula + listas para o formulário (professores, tipos, locais, alunos)
--    + avisos (professor já pago, pagamentos, veio do site).
-- 2) update_lesson(): muda dia/horário, professor, tipo, local e aluno.
--    Aula agendada: o professor recebe o aviso de remarcação/troca (gatilho que já existe).
--    Aula realizada: o valor do professor é recalculado quando muda o professor ou o tipo;
--    o valor da aula só muda se mudar o tipo (correções feitas em "Corrigir valor" ficam).
--    Trocar o aluno de uma aula paga: o pagamento é estornado e lançado de novo no aluno certo
--    (pagamentos nunca são alterados nem apagados, só estornados).
-- 3) delete_lesson(): apaga uma aula lançada por engano.
--    Sem nenhum pagamento: a aula sai do sistema (cópia guardada em deleted_lessons; crédito de pacote volta).
--    Com pagamento: o pagamento é estornado e a aula fica cancelada (o rastro do dinheiro continua).
-- 4) validate_lesson_location(): o local de aula dada continua travado, menos dentro do update_lesson().
-- Bloqueios: professor já recebeu pela aula; aula que veio do agendamento pelo site (apagar).
-- Só o dono da escola. Sem CASCADE em comandos. Não apaga dados que não sejam da aula escolhida.

create table if not exists public.deleted_lessons (
  id uuid primary key default gen_random_uuid(),
  school_id uuid not null references public.schools(id) on delete cascade,
  lesson_id uuid not null,
  snapshot jsonb not null,
  reason text check (reason is null or char_length(reason) <= 300),
  deleted_by uuid default auth.uid(),
  deleted_at timestamptz not null default now()
);
create index if not exists idx_deleted_lessons_school on public.deleted_lessons (school_id, deleted_at desc);
alter table public.deleted_lessons enable row level security;
drop policy if exists "owner reads deleted lessons" on public.deleted_lessons;
create policy "owner reads deleted lessons" on public.deleted_lessons
  for select to authenticated using (public.is_school_owner(school_id));
revoke all on public.deleted_lessons from anon, authenticated;
grant select on public.deleted_lessons to authenticated;

-- ================================================================ local de aula dada: só muda pelo update_lesson()
create or replace function public.validate_lesson_location()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  -- Depois da conclusão, o local integra o histórico operacional da aula
  -- (o dono pode corrigir pelo update_lesson(), que libera só aquela aula).
  if tg_op = 'UPDATE'
     and old.status = 'completed'
     and (new.location_id is distinct from old.location_id
          or new.school_id is distinct from old.school_id) then
    if new.school_id is distinct from old.school_id
       or pg_catalog.current_setting('kwmt.edit_lesson', true) is distinct from old.id::text then
      raise exception 'Completed lesson location cannot be changed';
    end if;
  end if;

  if tg_op = 'INSERT' and new.location_id is null then
    raise exception 'An active service location is required for new lessons';
  end if;

  if new.location_id is not null and not exists (
    select 1
    from public.school_locations l
    where l.id = new.location_id
      and l.school_id = new.school_id
      and l.active = true
  ) then
    raise exception 'Service location is inactive or does not belong to this school';
  end if;

  return new;
end;
$$;

-- ================================================================ valor do professor (mesma regra de record_lesson_financials)
create or replace function public.lesson_payout_amount(p_school uuid, p_teacher uuid, p_type uuid, p_kind text, p_gross numeric)
returns numeric
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_type text;
  v_value numeric;
  v_factor numeric := public.lesson_duration_factor(p_type);
begin
  select r.payout_type, r.payout_value into v_type, v_value
  from public.teacher_kind_rates r where r.teacher_id = p_teacher and r.kind = p_kind;
  if not found then
    select pr.payout_type, pr.payout_value into v_type, v_value
    from public.teacher_payout_rules pr
    where pr.school_id = p_school and pr.teacher_id = p_teacher
      and (pr.lesson_type_id = p_type or pr.lesson_type_id is null)
    order by (pr.lesson_type_id is not null) desc
    limit 1;
    if not found then
      raise exception 'Defina quanto este professor recebe por aula (Ajustes > Equipe) antes de passar a aula para ele.';
    end if;
  end if;
  if v_type = 'percentage' then return round(p_gross * v_value / 100, 2); end if;
  return round(v_value * v_factor, 2);
end;
$$;
revoke all on function public.lesson_payout_amount(uuid, uuid, uuid, text, numeric) from public, anon, authenticated;

-- ================================================================ dados para o formulário
create or replace function public.get_lesson_for_edit(p_lesson_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  l public.lessons%rowtype;
  v_group boolean;
begin
  select * into l from public.lessons x where x.id = p_lesson_id and x.school_id = v_school;
  if not found then raise exception 'Aula não encontrada nesta escola.'; end if;
  v_group := exists (select 1 from public.lesson_group_students g where g.school_id = v_school and g.lesson_id = l.id);

  return jsonb_build_object(
    'lesson', jsonb_build_object(
      'id', l.id, 'status', l.status, 'starts_at', l.starts_at, 'ends_at', l.ends_at,
      'minutes', round(extract(epoch from l.ends_at - l.starts_at) / 60)::integer,
      'teacher_id', l.teacher_id, 'lesson_type_id', l.lesson_type_id, 'location_id', l.location_id,
      'student_id', l.student_id,
      'student', (select s.name from public.students s where s.id = l.student_id),
      'group', v_group,
      'students', case when v_group then (
          select jsonb_agg(s.name order by g.position) from public.lesson_group_students g
          join public.students s on s.id = g.student_id
          where g.school_id = v_school and g.lesson_id = l.id) end,
      'package', l.student_package_id is not null,
      'kind', (select coalesce(lt.kind, case lt.category when 'group' then 'grupo' else 'avulsa' end)
               from public.lesson_types lt where lt.id = l.lesson_type_id),
      'total', (select f.gross_amount from public.lesson_financial_records f where f.school_id = v_school and f.lesson_id = l.id),
      'teacher_amount', (select f.teacher_payout_amount from public.lesson_financial_records f where f.school_id = v_school and f.lesson_id = l.id)),
    'flags', jsonb_build_object(
      'teacher_paid', exists (select 1 from public.lesson_payouts p where p.school_id = v_school and p.lesson_id = l.id),
      'payments', (select count(*) from public.lesson_receipts r
                   where r.school_id = v_school and r.lesson_id = l.id
                     and not exists (select 1 from public.lesson_receipt_voids v where v.school_id = r.school_id and v.lesson_receipt_id = r.id)),
      'paid_amount', (select coalesce(sum(r.amount), 0) from public.lesson_receipts r
                      where r.school_id = v_school and r.lesson_id = l.id
                        and not exists (select 1 from public.lesson_receipt_voids v where v.school_id = r.school_id and v.lesson_receipt_id = r.id)),
      'any_receipt', exists (select 1 from public.lesson_receipts r where r.school_id = v_school and r.lesson_id = l.id),
      'from_site', exists (select 1 from public.public_bookings b where b.school_id = v_school and b.lesson_id = l.id)),
    'options', jsonb_build_object(
      'teachers', coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name) order by t.name)
                            from public.teachers t where t.school_id = v_school and (t.active or t.id = l.teacher_id)), '[]'::jsonb),
      'types', coalesce((select jsonb_agg(jsonb_build_object('id', lt.id, 'name', lt.name, 'price', lt.price,
                                  'minutes', lt.duration_minutes,
                                  'kind', coalesce(lt.kind, case lt.category when 'group' then 'grupo' else 'avulsa' end),
                                  'audience', lt.audience) order by lt.name)
                         from public.lesson_types lt where lt.school_id = v_school and (lt.active or lt.id = l.lesson_type_id)), '[]'::jsonb),
      'locations', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'name', x.location_name) order by x.is_primary desc, x.location_name)
                             from public.school_locations x where x.school_id = v_school and (x.active or x.id = l.location_id)), '[]'::jsonb),
      'students', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name) order by lower(s.name))
                            from public.students s where s.school_id = v_school and (s.removed_at is null or s.id = l.student_id)), '[]'::jsonb)));
end;
$$;
revoke all on function public.get_lesson_for_edit(uuid) from public, anon;
grant execute on function public.get_lesson_for_edit(uuid) to authenticated;

-- ================================================================ editar
create or replace function public.update_lesson(
  p_lesson_id uuid,
  p_starts_at timestamptz default null,
  p_teacher_id uuid default null,
  p_lesson_type_id uuid default null,
  p_location_id uuid default null,
  p_student_id uuid default null,
  p_student_name text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  l public.lessons%rowtype;
  v_group boolean;
  v_paid boolean;
  v_type public.lesson_types%rowtype;
  v_start timestamptz;
  v_end timestamptz;
  v_teacher uuid;
  v_type_id uuid;
  v_loc uuid;
  v_student uuid;
  v_changed text[] := '{}';
  v_moved integer := 0;
  v_gross numeric(10,2);
  v_payout numeric(10,2);
  v_kind text;
  r record;
begin
  select * into l from public.lessons x where x.id = p_lesson_id and x.school_id = v_school for update;
  if not found then raise exception 'Aula não encontrada nesta escola.'; end if;
  if l.status = 'cancelled' then raise exception 'Aula cancelada não pode ser editada. Lance uma aula nova.'; end if;
  v_group := exists (select 1 from public.lesson_group_students g where g.school_id = v_school and g.lesson_id = l.id);
  v_paid := exists (select 1 from public.lesson_payouts p where p.school_id = v_school and p.lesson_id = l.id);

  v_start := coalesce(p_starts_at, l.starts_at);
  v_teacher := coalesce(p_teacher_id, l.teacher_id);
  v_type_id := coalesce(p_lesson_type_id, l.lesson_type_id);
  v_loc := coalesce(p_location_id, l.location_id);
  v_student := l.student_id;

  -- aluno
  if p_student_id is not null or nullif(trim(coalesce(p_student_name, '')), '') is not null then
    if v_group then raise exception 'Para mudar os alunos de uma turma, apague a aula e lance de novo.'; end if;
    if l.student_package_id is not null then raise exception 'Aula de pacote: o aluno é o dono do pacote.'; end if;
    v_student := public.resolve_owner_student(v_school, p_student_id, p_student_name, null);
  end if;

  -- professor
  if v_teacher is distinct from l.teacher_id then
    if not exists (select 1 from public.teachers t where t.id = v_teacher and t.school_id = v_school and t.active) then
      raise exception 'Escolha um professor ativo da escola.';
    end if;
  end if;

  -- tipo de aula
  if v_type_id is distinct from l.lesson_type_id then
    select * into v_type from public.lesson_types lt where lt.id = v_type_id and lt.school_id = v_school and lt.active;
    if not found then raise exception 'Escolha um tipo de aula ativo.'; end if;
    if (coalesce(v_type.kind, case v_type.category when 'group' then 'grupo' else 'avulsa' end) = 'grupo') <> v_group then
      raise exception 'Não dá para trocar aula individual por aula em grupo (ou o contrário). Apague e lance de novo.';
    end if;
    if l.student_package_id is null and v_type.price <= 0 then raise exception 'Este tipo de aula não tem preço definido.'; end if;
    v_end := v_start + make_interval(mins => coalesce(v_type.duration_minutes, round(extract(epoch from l.ends_at - l.starts_at) / 60)::integer));
  else
    v_end := v_start + (l.ends_at - l.starts_at);
  end if;

  -- local
  if v_loc is distinct from l.location_id
     and not exists (select 1 from public.school_locations x where x.id = v_loc and x.school_id = v_school and x.active) then
    raise exception 'Escolha um local ativo da escola.';
  end if;

  if v_paid and (v_teacher is distinct from l.teacher_id or v_type_id is distinct from l.lesson_type_id
                 or v_start is distinct from l.starts_at) then
    raise exception 'O professor já recebeu por esta aula. No Financeiro, desmarque o pagamento ao professor e tente de novo.';
  end if;
  if l.status = 'completed' and v_end > now() then
    raise exception 'Esta aula já foi dada: o horário novo não pode ficar no futuro. Para remarcar, desfaça a presença primeiro.';
  end if;

  if v_start is distinct from l.starts_at or v_end is distinct from l.ends_at then v_changed := array_append(v_changed, 'horario'); end if;
  if v_teacher is distinct from l.teacher_id then v_changed := array_append(v_changed, 'professor'); end if;
  if v_type_id is distinct from l.lesson_type_id then v_changed := array_append(v_changed, 'tipo'); end if;
  if v_loc is distinct from l.location_id then v_changed := array_append(v_changed, 'local'); end if;
  if v_student is distinct from l.student_id then v_changed := array_append(v_changed, 'aluno'); end if;
  if cardinality(v_changed) = 0 then
    return jsonb_build_object('lesson_id', l.id, 'changed', '[]'::jsonb);
  end if;

  perform pg_catalog.set_config('kwmt.edit_lesson', l.id::text, true);
  update public.lessons
     set starts_at = v_start, ends_at = v_end, teacher_id = v_teacher, lesson_type_id = v_type_id,
         location_id = v_loc, student_id = v_student
   where id = l.id and school_id = v_school;
  perform pg_catalog.set_config('kwmt.edit_lesson', '', true);

  -- pagamento do aluno antigo vai para o aluno certo (estorno + novo registro, mesma data e forma)
  if v_student is distinct from l.student_id then
    for r in
      select x.* from public.lesson_receipts x
      where x.school_id = v_school and x.lesson_id = l.id
        and coalesce(x.student_id, l.student_id) = l.student_id
        and not exists (select 1 from public.lesson_receipt_voids v where v.school_id = x.school_id and v.lesson_receipt_id = x.id)
      order by x.received_at
    loop
      insert into public.lesson_receipt_voids (school_id, lesson_receipt_id, reason)
      values (v_school, r.id, 'Aluno da aula corrigido');
      insert into public.lesson_receipts (school_id, lesson_id, student_id, amount, payment_method, received_at,
                                          payment_channel, installments, fee_rate, charged_amount, fee_amount)
      values (v_school, l.id, v_student, r.amount, r.payment_method, r.received_at,
              r.payment_channel, r.installments, r.fee_rate, r.charged_amount, r.fee_amount);
      v_moved := v_moved + 1;
    end loop;
  end if;

  -- aula já dada: recalcula os valores quando muda o professor ou o tipo
  if l.status = 'completed' and (v_teacher is distinct from l.teacher_id or v_type_id is distinct from l.lesson_type_id) then
    select f.gross_amount into v_gross from public.lesson_financial_records f
    where f.school_id = v_school and f.lesson_id = l.id for update;
    if found then
      if l.student_package_id is not null then
        v_kind := 'pacote';
      else
        select coalesce(lt.kind, case lt.category when 'group' then 'grupo' else 'avulsa' end) into v_kind
        from public.lesson_types lt where lt.id = v_type_id;
        if v_type_id is distinct from l.lesson_type_id then
          select lt.price * case when v_kind = 'grupo' then greatest(public.lesson_student_count(l.id), 1) else 1 end
            into v_gross from public.lesson_types lt where lt.id = v_type_id;
        end if;
      end if;
      v_payout := public.lesson_payout_amount(v_school, v_teacher, v_type_id, v_kind, v_gross);
      update public.lesson_financial_records
         set lesson_type_id = v_type_id, gross_amount = v_gross, teacher_payout_amount = v_payout
       where school_id = v_school and lesson_id = l.id;
    end if;
  end if;

  -- aula que veio do site acompanha o horário novo
  update public.public_bookings b set starts_at = v_start, ends_at = v_end, teacher_id = v_teacher
  where b.school_id = v_school and b.lesson_id = l.id
    and (b.starts_at, b.ends_at, b.teacher_id) is distinct from (v_start, v_end, v_teacher);

  return jsonb_build_object('lesson_id', l.id, 'changed', to_jsonb(v_changed), 'status', l.status,
                            'starts_at', v_start, 'ends_at', v_end, 'payments_moved', v_moved,
                            'total', v_gross, 'teacher_amount', v_payout,
                            'teacher_notified', l.status = 'scheduled' and ('professor' = any(v_changed) or 'horario' = any(v_changed)));
end;
$$;
revoke all on function public.update_lesson(uuid, timestamptz, uuid, uuid, uuid, uuid, text) from public, anon;
grant execute on function public.update_lesson(uuid, timestamptz, uuid, uuid, uuid, uuid, text) to authenticated;

-- ================================================================ apagar
create or replace function public.delete_lesson(p_lesson_id uuid, p_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  l public.lessons%rowtype;
  v_pkg public.student_packages%rowtype;
  v_reason text := nullif(left(trim(coalesce(p_reason, '')), 300), '');
  v_voided integer := 0;
  v_voided_amount numeric(10,2) := 0;
  v_credit boolean := false;
  v_notified boolean := false;
  v_snapshot jsonb;
  r record;
begin
  select * into l from public.lessons x where x.id = p_lesson_id and x.school_id = v_school for update;
  if not found then raise exception 'Aula não encontrada nesta escola.'; end if;

  if exists (select 1 from public.lesson_payouts p where p.school_id = v_school and p.lesson_id = l.id) then
    raise exception 'O professor já recebeu por esta aula. No Financeiro, desmarque o pagamento ao professor e tente de novo.';
  end if;
  if exists (select 1 from public.public_bookings b where b.school_id = v_school and b.lesson_id = l.id) then
    raise exception 'Esta aula veio do agendamento pelo site. Para tirar da agenda, use "Cancelar aula" (o histórico do agendamento fica guardado).';
  end if;

  -- ------------------------------------------------ teve pagamento: estorna e cancela (pagamentos não se apagam)
  if exists (select 1 from public.lesson_receipts x where x.school_id = v_school and x.lesson_id = l.id) then
    for r in
      select x.* from public.lesson_receipts x
      where x.school_id = v_school and x.lesson_id = l.id
        and not exists (select 1 from public.lesson_receipt_voids v where v.school_id = x.school_id and v.lesson_receipt_id = x.id)
    loop
      insert into public.lesson_receipt_voids (school_id, lesson_receipt_id, reason)
      values (v_school, r.id, left('Aula apagada (lançada por engano)' || coalesce(': ' || v_reason, ''), 300));
      v_voided := v_voided + 1;
      v_voided_amount := v_voided_amount + r.amount;
    end loop;

    if l.status = 'completed' then
      v_credit := coalesce((public.undo_lesson_completion(l.id, 'cancelled') ->> 'package_credit_returned')::boolean, false);
    elsif l.status = 'scheduled' then
      update public.lessons set status = 'cancelled' where id = l.id and school_id = v_school;
      v_notified := l.starts_at > now();
    end if;

    return jsonb_build_object('lesson_id', l.id, 'mode', 'cancelled', 'payments_voided', v_voided,
                              'voided_amount', v_voided_amount, 'package_credit_returned', v_credit,
                              'teacher_notified', v_notified);
  end if;

  -- ------------------------------------------------ sem pagamento: sai do sistema (com cópia guardada)
  v_snapshot := jsonb_build_object(
    'lesson', to_jsonb(l),
    'financial', (select to_jsonb(f) from public.lesson_financial_records f where f.school_id = v_school and f.lesson_id = l.id),
    'group_students', (select jsonb_agg(to_jsonb(g)) from public.lesson_group_students g where g.school_id = v_school and g.lesson_id = l.id),
    'student', (select s.name from public.students s where s.id = l.student_id),
    'teacher', (select t.name from public.teachers t where t.id = l.teacher_id));

  if l.status = 'completed' and l.student_package_id is not null then
    select * into v_pkg from public.student_packages sp
    where sp.school_id = v_school and sp.id = l.student_package_id for update;
    if found then
      if v_pkg.status = 'cancelled' then
        raise exception 'O pacote desta aula foi cancelado; a aula não pode ser apagada.';
      end if;
      if v_pkg.lessons_used >= 1 then
        perform pg_catalog.set_config('kwmt.undo_package_credit', v_pkg.id::text, true);
        update public.student_packages
           set lessons_used = lessons_used - 1,
               status = case when status = 'completed' then 'active' else status end
         where school_id = v_school and id = v_pkg.id;
        perform pg_catalog.set_config('kwmt.undo_package_credit', '', true);
        v_credit := true;
      end if;
    end if;
  end if;

  if l.status = 'scheduled' and l.starts_at > now() then
    perform public.notify_teacher(v_school, l.teacher_id, 'lesson_removed', 'Aula saiu da sua agenda',
                                  public.lesson_brief(l.id), jsonb_build_object('lesson_id', l.id, 'starts_at', l.starts_at));
    v_notified := true;
  end if;

  update public.booking_requests set lesson_id = null where school_id = v_school and lesson_id = l.id;
  delete from public.lesson_financial_records where school_id = v_school and lesson_id = l.id;
  delete from public.lesson_group_students where school_id = v_school and lesson_id = l.id;
  delete from public.lessons where school_id = v_school and id = l.id;

  insert into public.deleted_lessons (school_id, lesson_id, snapshot, reason)
  values (v_school, l.id, v_snapshot, v_reason);

  return jsonb_build_object('lesson_id', l.id, 'mode', 'deleted', 'payments_voided', 0, 'voided_amount', 0,
                            'package_credit_returned', v_credit, 'teacher_notified', v_notified);
end;
$$;
revoke all on function public.delete_lesson(uuid, text) from public, anon;
grant execute on function public.delete_lesson(uuid, text) to authenticated;
