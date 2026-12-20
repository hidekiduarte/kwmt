-- =====================================================================
-- KWMT · 023 · Aluguel de prancha, SUP e outros equipamentos
-- ---------------------------------------------------------------------
-- * Equipamentos de aluguel com preço por hora e por diária, que o dono
--   muda quando quiser (ex.: Prancha de surf R$70/h e R$180/dia;
--   SUP R$100/h e R$190/dia). Quantidade disponível é opcional.
-- * Registrar cada aluguel: cliente, equipamento, quantidade, hora ou
--   diária, valor (calculado, pode ser ajustado), pagamento (mesmas formas
--   e taxas do Mercado Pago das aulas), devolução e cancelamento.
-- * O aluguel pago entra no caixa: receita do painel, saldo e resumo de
--   taxas do Mercado Pago.
-- * As tabelas equipment/rentals já existiam (001) sem uso: ganham colunas
--   novas. A regra antiga "um aluguel por equipamento por vez" sai, porque
--   agora o equipamento é um tipo com quantidade (ex.: 4 SUPs).
-- Sem CASCADE. Não apaga dados (as tabelas estão vazias).
-- =====================================================================

-- ------------------------------------------------------------ estrutura
alter table public.equipment add column if not exists stock integer check (stock is null or (stock between 0 and 999));
alter table public.equipment add column if not exists sort_order integer not null default 0;

alter table public.rentals add column if not exists quantity integer not null default 1 check (quantity between 1 and 50);
alter table public.rentals add column if not exists pricing_mode text not null default 'hour' check (pricing_mode in ('hour', 'day'));
alter table public.rentals add column if not exists units numeric(6,2) not null default 1 check (units > 0 and units <= 60);
alter table public.rentals add column if not exists unit_price numeric(10,2) check (unit_price is null or unit_price >= 0);
alter table public.rentals add column if not exists payment_method text;
alter table public.rentals add column if not exists payment_channel text;
alter table public.rentals add column if not exists installments integer not null default 1;
alter table public.rentals add column if not exists fee_rate numeric(6,3) not null default 0;
alter table public.rentals add column if not exists charged_amount numeric(10,2);
alter table public.rentals add column if not exists fee_amount numeric(10,2) not null default 0;
alter table public.rentals add column if not exists paid_at timestamptz;
alter table public.rentals add column if not exists cancelled_at timestamptz;
alter table public.rentals add column if not exists notes text check (notes is null or length(notes) <= 300);
alter table public.rentals add column if not exists created_by uuid;
alter table public.rentals drop constraint if exists rentals_equipment_no_overlap;
create index if not exists idx_rentals_school_status on public.rentals (school_id, status);

-- ------------------------------------------------------------ equipamentos
create or replace function public.list_rental_items()
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
begin
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', e.id, 'name', e.name, 'category', e.category,
             'hourly_price', e.hourly_price, 'daily_price', e.daily_price, 'stock', e.stock, 'active', e.active,
             'in_use', coalesce((select sum(r.quantity) from public.rentals r
                                 where r.school_id = v_school and r.equipment_id = e.id and r.status = 'checked_out'), 0))
           order by e.active desc, e.sort_order, e.created_at)
    from public.equipment e where e.school_id = v_school), '[]'::jsonb);
end;
$$;

-- p = [{id|null, name, category, hourly_price, daily_price, stock|null, active}]
create or replace function public.save_rental_items(p jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  r jsonb;
  v_id uuid;
  v_name text;
  v_hour numeric;
  v_day numeric;
  v_stock integer;
  v_order integer := 0;
begin
  if jsonb_typeof(p) is distinct from 'array' then raise exception 'Lista de equipamentos inválida.'; end if;
  for r in select * from jsonb_array_elements(p) loop
    v_order := v_order + 1;
    v_id := nullif(r->>'id', '')::uuid;
    v_name := left(trim(coalesce(r->>'name', '')), 40);
    v_hour := coalesce(nullif(r->>'hourly_price', '')::numeric, 0);
    v_day := coalesce(nullif(r->>'daily_price', '')::numeric, 0);
    v_stock := nullif(r->>'stock', '')::integer;
    if v_name = '' then
      if v_id is null then continue; end if;
      raise exception 'Dê um nome ao equipamento.';
    end if;
    if v_hour < 0 or v_hour > 10000 or v_day < 0 or v_day > 10000 then raise exception 'Preço inválido em %.', v_name; end if;
    if v_hour = 0 and v_day = 0 and coalesce((r->>'active')::boolean, true) then
      raise exception 'Informe o preço por hora ou da diária de %.', v_name;
    end if;
    if v_stock is not null and (v_stock < 0 or v_stock > 999) then raise exception 'Quantidade inválida em %.', v_name; end if;
    if v_id is null then
      insert into public.equipment (school_id, name, category, hourly_price, daily_price, stock, active, sort_order)
      values (v_school, v_name, nullif(left(trim(coalesce(r->>'category', '')), 20), ''), v_hour, v_day, v_stock,
              coalesce((r->>'active')::boolean, true), v_order);
    else
      update public.equipment
      set name = v_name, category = coalesce(nullif(left(trim(coalesce(r->>'category', '')), 20), ''), category),
          hourly_price = v_hour, daily_price = v_day, stock = v_stock,
          active = coalesce((r->>'active')::boolean, active), sort_order = v_order
      where id = v_id and school_id = v_school;
      if not found then raise exception 'Equipamento não encontrado. Recarregue a página.'; end if;
    end if;
  end loop;
  return public.list_rental_items();
end;
$$;

-- Primeiro uso: prancha de surf e SUP com os preços sugeridos (dá para mudar depois).
create or replace function public.setup_default_rental_items()
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
begin
  if not exists (select 1 from public.equipment e where e.school_id = v_school) then
    insert into public.equipment (school_id, name, category, hourly_price, daily_price, stock, active, sort_order)
    values (v_school, 'Prancha de surf', 'surf', 70, 180, null, true, 1),
           (v_school, 'SUP', 'sup', 100, 190, null, true, 2);
  end if;
  return public.list_rental_items();
end;
$$;

-- ------------------------------------------------------------ aluguéis
-- Diária vale até 17h20 (horário de São Paulo); depois disso, conta para o dia seguinte.
create or replace function public.rental_due_at(p_start timestamptz, p_mode text, p_units numeric)
returns timestamptz
language sql immutable set search_path = ''
as $$
  select case when p_mode = 'hour' then p_start + make_interval(mins => round(p_units * 60)::int)
    else ((((p_start at time zone 'America/Sao_Paulo')::date
            + case when (p_start at time zone 'America/Sao_Paulo')::time >= time '17:20' then 1 else 0 end
            + (ceil(p_units)::int - 1))::timestamp + time '17:20') at time zone 'America/Sao_Paulo')
  end;
$$;

create or replace function public.rental_json(p_id uuid)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object('id', r.id, 'equipment_id', r.equipment_id, 'item', e.name, 'category', e.category,
    'customer_name', r.customer_name, 'customer_phone', r.customer_phone, 'quantity', r.quantity,
    'pricing_mode', r.pricing_mode, 'units', r.units, 'unit_price', r.unit_price,
    'starts_at', r.starts_at, 'due_at', r.due_at, 'returned_at', r.returned_at, 'status', r.status,
    'overdue', r.status = 'checked_out' and r.due_at < now(),
    'total', r.total_amount, 'paid', r.paid, 'paid_at', r.paid_at, 'payment_method', r.payment_method,
    'payment_channel', r.payment_channel, 'installments', r.installments, 'charged_amount', r.charged_amount,
    'fee_amount', r.fee_amount, 'notes', r.notes)
  from public.rentals r join public.equipment e on e.school_id = r.school_id and e.id = r.equipment_id
  where r.id = p_id;
$$;

create or replace function public.create_rental(p jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_item public.equipment%rowtype;
  v_qty integer := coalesce(nullif(p->>'quantity', '')::integer, 1);
  v_mode text := coalesce(nullif(p->>'pricing_mode', ''), 'hour');
  v_units numeric := coalesce(nullif(p->>'units', '')::numeric, 1);
  v_name text := left(trim(coalesce(p->>'customer_name', '')), 80);
  v_phone text := nullif(regexp_replace(coalesce(p->>'customer_phone', ''), '\D', '', 'g'), '');
  v_start timestamptz := coalesce(nullif(p->>'starts_at', '')::timestamptz, now());
  v_unit numeric(10,2);
  v_calc numeric(10,2);
  v_total numeric(10,2);
  v_due timestamptz;
  v_in_use integer;
  v_paid boolean := coalesce((p->>'paid')::boolean, false);
  v_quote jsonb;
  v_id uuid;
begin
  select * into v_item from public.equipment e
  where e.id = nullif(p->>'equipment_id', '')::uuid and e.school_id = v_school and e.active;
  if not found then raise exception 'Escolha o equipamento (prancha, SUP...).'; end if;
  if v_qty < 1 or v_qty > 50 then raise exception 'Quantidade: de 1 a 50.'; end if;
  if v_mode not in ('hour', 'day') then raise exception 'Escolha por hora ou diária.'; end if;
  if v_mode = 'hour' and (v_units < 0.5 or v_units > 24 or (v_units * 2) <> trunc(v_units * 2)) then
    raise exception 'Horas: de meia hora até 24 horas.';
  end if;
  if v_mode = 'day' and (v_units < 1 or v_units > 30 or v_units <> trunc(v_units)) then
    raise exception 'Diárias: de 1 a 30.';
  end if;
  if v_name = '' then raise exception 'Informe o nome de quem está alugando.'; end if;
  if v_phone is not null and length(v_phone) not between 10 and 13 then raise exception 'Celular inválido.'; end if;
  if v_start < now() - interval '3 days' or v_start > now() + interval '120 days' then
    raise exception 'Data do aluguel fora do período permitido.';
  end if;

  v_unit := case v_mode when 'hour' then v_item.hourly_price else v_item.daily_price end;
  v_calc := round(v_unit * v_units * v_qty, 2);
  v_total := round(coalesce(nullif(p->>'total', '')::numeric, v_calc), 2);
  if v_total <= 0 then
    raise exception '%', case when v_unit = 0 then 'Este equipamento não tem preço ' || case v_mode when 'hour' then 'por hora' else 'de diária' end || '. Ajuste em Preços do aluguel ou informe o valor.'
                              else 'Valor inválido.' end;
  end if;
  if v_total > 100000 then raise exception 'Valor inválido.'; end if;
  v_due := public.rental_due_at(v_start, v_mode, v_units);

  if v_item.stock is not null then
    select coalesce(sum(r.quantity), 0) into v_in_use from public.rentals r
    where r.school_id = v_school and r.equipment_id = v_item.id and r.status in ('checked_out', 'reserved')
      and tstzrange(r.starts_at, greatest(r.due_at, coalesce(r.returned_at, r.due_at)), '[)') && tstzrange(v_start, v_due, '[)');
    if v_in_use + v_qty > v_item.stock then
      raise exception 'Só há % % livre(s) nesse horário (a escola tem %).', greatest(v_item.stock - v_in_use, 0), v_item.name, v_item.stock;
    end if;
  end if;

  if v_paid then
    v_quote := public.compute_payment_quote(v_total,
      public.school_fee_rate(v_school, coalesce(nullif(p->>'payment_channel', ''), 'direct'), p->>'payment_method',
                             coalesce(nullif(p->>'installments', '')::int, 1)));
  end if;

  insert into public.rentals (school_id, equipment_id, customer_name, customer_phone, starts_at, due_at, status,
                              total_amount, paid, quantity, pricing_mode, units, unit_price,
                              payment_method, payment_channel, installments, fee_rate, charged_amount, fee_amount, paid_at,
                              notes, created_by)
  values (v_school, v_item.id, v_name, v_phone, v_start, v_due, 'checked_out',
          v_total, v_paid, v_qty, v_mode, v_units, v_unit,
          case when v_paid then p->>'payment_method' end, case when v_paid then coalesce(nullif(p->>'payment_channel', ''), 'direct') end,
          case when v_paid then coalesce(nullif(p->>'installments', '')::int, 1) else 1 end,
          coalesce((v_quote->>'rate')::numeric, 0), (v_quote->>'charged')::numeric, coalesce((v_quote->>'fee')::numeric, 0),
          case when v_paid then now() end,
          nullif(left(trim(coalesce(p->>'notes', '')), 300), ''), auth.uid())
  returning id into v_id;
  return public.rental_json(v_id);
end;
$$;

create or replace function public.pay_rental(p_rental_id uuid, p_payment_method text, p_payment_channel text default 'direct', p_installments integer default 1)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_r public.rentals%rowtype;
  v_quote jsonb;
begin
  select * into v_r from public.rentals r where r.id = p_rental_id and r.school_id = v_school for update;
  if not found then raise exception 'Aluguel não encontrado.'; end if;
  if v_r.status = 'cancelled' then raise exception 'Este aluguel foi cancelado.'; end if;
  if v_r.paid then raise exception 'Este aluguel já está pago.'; end if;
  v_quote := public.compute_payment_quote(v_r.total_amount,
    public.school_fee_rate(v_school, coalesce(p_payment_channel, 'direct'), p_payment_method, coalesce(p_installments, 1)));
  update public.rentals
  set paid = true, paid_at = now(), payment_method = p_payment_method, payment_channel = coalesce(p_payment_channel, 'direct'),
      installments = coalesce(p_installments, 1), fee_rate = (v_quote->>'rate')::numeric,
      charged_amount = (v_quote->>'charged')::numeric, fee_amount = (v_quote->>'fee')::numeric
  where id = v_r.id;
  return public.rental_json(v_r.id);
end;
$$;

create or replace function public.undo_rental_payment(p_rental_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_school uuid := public.current_owner_school();
begin
  update public.rentals
  set paid = false, paid_at = null, payment_method = null, payment_channel = null, installments = 1,
      fee_rate = 0, charged_amount = null, fee_amount = 0
  where id = p_rental_id and school_id = v_school and paid and status <> 'cancelled';
  if not found then raise exception 'Aluguel não encontrado ou não está pago.'; end if;
  return public.rental_json(p_rental_id);
end;
$$;

create or replace function public.return_rental(p_rental_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_school uuid := public.current_owner_school();
begin
  update public.rentals set status = 'returned', returned_at = now()
  where id = p_rental_id and school_id = v_school and status in ('checked_out', 'reserved');
  if not found then raise exception 'Aluguel não encontrado ou já devolvido.'; end if;
  return public.rental_json(p_rental_id);
end;
$$;

create or replace function public.cancel_rental(p_rental_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_r public.rentals%rowtype;
begin
  select * into v_r from public.rentals r where r.id = p_rental_id and r.school_id = v_school for update;
  if not found then raise exception 'Aluguel não encontrado.'; end if;
  if v_r.status = 'cancelled' then raise exception 'Este aluguel já foi cancelado.'; end if;
  if v_r.paid then raise exception 'Este aluguel está pago. Desfaça o pagamento antes de cancelar.'; end if;
  update public.rentals set status = 'cancelled', cancelled_at = now() where id = v_r.id;
  return public.rental_json(v_r.id);
end;
$$;

-- Aluguéis de um período (datas de São Paulo) + os que ainda estão na rua.
create or replace function public.list_rentals(p_from date default null, p_to date default null)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_today date := (now() at time zone 'America/Sao_Paulo')::date;
  v_from date := coalesce(p_from, v_today);
  v_to date := coalesce(p_to, v_from);
begin
  if v_to < v_from or v_to - v_from > 400 then raise exception 'Período inválido.'; end if;
  return (
    with per as (
      select r.* from public.rentals r
      where r.school_id = v_school
        and (r.starts_at at time zone 'America/Sao_Paulo')::date between v_from and v_to
    )
    select jsonb_build_object(
      'from', v_from, 'to', v_to,
      'open', coalesce((select jsonb_agg(public.rental_json(r.id) order by r.due_at)
                        from public.rentals r where r.school_id = v_school and r.status = 'checked_out'), '[]'::jsonb),
      'rentals', coalesce((select jsonb_agg(public.rental_json(r.id) order by r.starts_at desc) from per r), '[]'::jsonb),
      'count', (select count(*) from per where status <> 'cancelled'),
      'received', coalesce((select sum(total_amount) from per where paid and status <> 'cancelled'), 0),
      'unpaid', coalesce((select sum(total_amount) from per where not paid and status <> 'cancelled'), 0),
      'by_item', coalesce((select jsonb_agg(jsonb_build_object('item', x.name, 'quantity', x.qty, 'total', x.total) order by x.total desc)
                           from (select e.name, sum(p.quantity) qty, sum(p.total_amount) total
                                 from per p join public.equipment e on e.id = p.equipment_id
                                 where p.status <> 'cancelled' group by e.name) x), '[]'::jsonb)));
end;
$$;

-- ------------------------------------------------------------ caixa: aluguel entra na receita e no resumo de taxas
CREATE OR REPLACE FUNCTION public.get_owner_dashboard(p_reference date DEFAULT NULL::date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_school uuid := public.current_owner_school();
  v_ref date := coalesce(p_reference, (now() at time zone 'America/Sao_Paulo')::date);
  v_month date := date_trunc('month', v_ref)::date;
  v_month_start timestamptz := v_month::timestamp at time zone 'America/Sao_Paulo';
  v_month_end timestamptz := (v_month + interval '1 month')::timestamp at time zone 'America/Sao_Paulo';
  v_result jsonb;
begin
  with
  active_lesson_receipts as (
    select r.lesson_id, r.amount, r.received_at, coalesce(r.student_id, l.student_id) as student_id
    from public.lesson_receipts r
    join public.lessons l on l.school_id = r.school_id and l.id = r.lesson_id
    where r.school_id = v_school
      and not exists (select 1 from public.lesson_receipt_voids v
                      where v.school_id = r.school_id and v.lesson_receipt_id = r.id)
  ),
  money_in as (
    select r.amount, r.received_at as at from public.package_receipts r
    where r.school_id = v_school
      and not exists (select 1 from public.package_receipt_voids v
                      where v.school_id = r.school_id and v.package_receipt_id = r.id)
    union all
    select -f.amount, f.refunded_at from public.package_receipt_refunds f where f.school_id = v_school
    union all
    select amount, received_at from active_lesson_receipts
    union all
    -- aluguel de prancha / SUP pago (cancelado não conta)
    select rt.total_amount, rt.paid_at from public.rentals rt
    where rt.school_id = v_school and rt.paid and rt.status <> 'cancelled' and rt.paid_at is not null
  ),
  fin as (
    select f.lesson_id, f.teacher_payout_amount, l.teacher_id, l.student_id, l.starts_at,
           (p.id is not null) as paid, coalesce(p.amount, 0) as paid_amount
    from public.lesson_financial_records f
    join public.lessons l on l.school_id = f.school_id and l.id = f.lesson_id
    left join public.lesson_payouts p on p.school_id = f.school_id and p.lesson_id = f.lesson_id
    where f.school_id = v_school
  ),
  pkg as (
    select sp.id, s.name as student, sp.lessons_purchased, sp.lessons_used,
           (select count(*) from public.lessons l
             where l.school_id = sp.school_id and l.student_package_id = sp.id
               and l.status = 'scheduled')::integer as scheduled
    from public.student_packages sp
    join public.students s on s.school_id = sp.school_id and s.id = sp.student_id
    where sp.school_id = v_school and sp.status = 'active'
  )
  select jsonb_build_object(
    'reference_month', to_char(v_month, 'YYYY-MM'),
    'received_month', coalesce((select sum(amount) from money_in where at >= v_month_start and at < v_month_end), 0),
    'received_total', coalesce((select sum(amount) from money_in), 0),
    'rentals_month', coalesce((select sum(rt.total_amount) from public.rentals rt
                               where rt.school_id = v_school and rt.paid and rt.status <> 'cancelled'
                                 and rt.paid_at >= v_month_start and rt.paid_at < v_month_end), 0),
    'rentals_open', (select count(*) from public.rentals rt where rt.school_id = v_school and rt.status = 'checked_out'),
    'teacher_due', coalesce((select sum(teacher_payout_amount) from fin where not paid), 0),
    'teacher_paid', coalesce((select sum(paid_amount) from fin where paid), 0),
    'expenses_total', coalesce((select sum(e.amount) from public.school_expenses e where e.school_id = v_school), 0),
    'expenses_month', coalesce((select sum(e.amount) from public.school_expenses e
                                where e.school_id = v_school and e.expense_date >= v_month
                                  and e.expense_date < (v_month + interval '1 month')::date), 0),
    'lessons_done', (select count(*) from public.lessons l where l.school_id = v_school and l.status = 'completed'),
    'lessons_upcoming', (select count(*) from public.lessons l
                         where l.school_id = v_school and l.status = 'scheduled' and l.ends_at > now()),
    'private_unpaid_count', (select count(*) from public.lessons l
                             where l.school_id = v_school and l.student_package_id is null
                               and l.status <> 'cancelled'
                               and exists (select 1 from public.lesson_payers(l.id) p
                                           where not exists (select 1 from active_lesson_receipts a
                                                             where a.lesson_id = l.id and a.student_id = p.student_id))),
    'package_alerts', coalesce((
      select jsonb_agg(jsonb_build_object(
               'package_id', id, 'student', student,
               'available', lessons_purchased - lessons_used - scheduled,
               'used', lessons_used, 'scheduled', scheduled, 'purchased', lessons_purchased)
             order by lessons_purchased - lessons_used - scheduled, student)
      from pkg where lessons_purchased - lessons_used - scheduled <= 3), '[]'::jsonb),
    'teachers', coalesce((
      select jsonb_agg(jsonb_build_object(
               'teacher_id', t.id, 'name', t.name,
               'lessons', (select count(*) from fin where fin.teacher_id = t.id),
               'total', coalesce((select sum(teacher_payout_amount) from fin where fin.teacher_id = t.id), 0),
               'paid', coalesce((select sum(paid_amount) from fin where fin.teacher_id = t.id and paid), 0),
               'due', coalesce((select sum(teacher_payout_amount) from fin where fin.teacher_id = t.id and not paid), 0))
             order by t.name)
      from public.teachers t where t.school_id = v_school and t.active = true), '[]'::jsonb),
    'payouts', coalesce((
      select jsonb_agg(jsonb_build_object(
               'lesson_id', fin.lesson_id, 'starts_at', fin.starts_at, 'teacher', t.name,
               'student', s.name, 'amount', fin.teacher_payout_amount, 'paid', fin.paid)
             order by fin.paid, fin.starts_at desc)
      from fin
      join public.teachers t on t.school_id = v_school and t.id = fin.teacher_id
      join public.students s on s.school_id = v_school and s.id = fin.student_id), '[]'::jsonb),
    'expenses', coalesce((
      select jsonb_agg(jsonb_build_object('id', e.id, 'description', e.description,
               'amount', e.amount, 'expense_date', e.expense_date)
             order by e.expense_date desc, e.created_at desc)
      from (select * from public.school_expenses where school_id = v_school
            order by expense_date desc, created_at desc limit 50) e), '[]'::jsonb)
  ) into v_result;

  -- Saldo = tudo que entrou − repasses pagos − despesas.
  return v_result || jsonb_build_object('balance',
    (v_result ->> 'received_total')::numeric - (v_result ->> 'teacher_paid')::numeric
    - (v_result ->> 'expenses_total')::numeric);
end;
$function$;

CREATE OR REPLACE FUNCTION public.get_payment_fee_summary(p_reference date DEFAULT CURRENT_DATE)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_school uuid := public.current_owner_school();
  v_from timestamptz := date_trunc('month', p_reference::timestamp) at time zone 'America/Sao_Paulo';
  v_to timestamptz := (date_trunc('month', p_reference::timestamp) + interval '1 month') at time zone 'America/Sao_Paulo';
begin
  return (
    with r as (
      select lr.amount, coalesce(lr.charged_amount, lr.amount) charged, lr.fee_amount, lr.payment_channel
      from public.lesson_receipts lr
      where lr.school_id = v_school and lr.received_at >= v_from and lr.received_at < v_to
        and not exists (select 1 from public.lesson_receipt_voids v where v.lesson_receipt_id = lr.id)
      union all
      select pr.amount, coalesce(pr.charged_amount, pr.amount), pr.fee_amount, pr.payment_channel
      from public.package_receipts pr
      where pr.school_id = v_school and pr.received_at >= v_from and pr.received_at < v_to
      union all
      select rt.total_amount, coalesce(rt.charged_amount, rt.total_amount), coalesce(rt.fee_amount, 0), coalesce(rt.payment_channel, 'direct')
      from public.rentals rt
      where rt.school_id = v_school and rt.paid and rt.status <> 'cancelled'
        and rt.paid_at >= v_from and rt.paid_at < v_to
    )
    select jsonb_build_object(
      'card_payments', count(*) filter (where payment_channel <> 'direct'),
      'charged_total', coalesce(sum(charged), 0),
      'fees_total', coalesce(sum(fee_amount), 0),
      'school_total', coalesce(sum(amount), 0))
    from r
  );
end;
$function$;

-- ------------------------------------------------------------ permissões
revoke all on function public.rental_due_at(timestamptz, text, numeric) from public, anon;
revoke all on function public.rental_json(uuid) from public, anon, authenticated;
revoke all on function public.list_rental_items() from public, anon;
revoke all on function public.save_rental_items(jsonb) from public, anon;
revoke all on function public.setup_default_rental_items() from public, anon;
revoke all on function public.create_rental(jsonb) from public, anon;
revoke all on function public.pay_rental(uuid, text, text, integer) from public, anon;
revoke all on function public.undo_rental_payment(uuid) from public, anon;
revoke all on function public.return_rental(uuid) from public, anon;
revoke all on function public.cancel_rental(uuid) from public, anon;
revoke all on function public.list_rentals(date, date) from public, anon;
grant execute on function public.rental_due_at(timestamptz, text, numeric) to authenticated;
grant execute on function public.list_rental_items() to authenticated;
grant execute on function public.save_rental_items(jsonb) to authenticated;
grant execute on function public.setup_default_rental_items() to authenticated;
grant execute on function public.create_rental(jsonb) to authenticated;
grant execute on function public.pay_rental(uuid, text, text, integer) to authenticated;
grant execute on function public.undo_rental_payment(uuid) to authenticated;
grant execute on function public.return_rental(uuid) to authenticated;
grant execute on function public.cancel_rental(uuid) to authenticated;
grant execute on function public.list_rentals(date, date) to authenticated;
