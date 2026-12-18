-- 013 · Taxas do Mercado Pago repassadas ao aluno + excluir/remover aluno
--
-- Taxas
--   * school_payment_fees: taxa (%) por canal/forma/parcelas, editável pelo dono.
--     Sem linha salva, vale o padrão (taxas públicas do Mercado Pago, dez/2026).
--   * Canais: direct (Pix na chave, dinheiro, transferência: sem taxa),
--     mp_tap (celular como maquininha: débito e crédito 1x-12x),
--     mp_link (link de pagamento: Pix e crédito).
--   * A taxa é REPASSADA ao aluno: cobrado = valor / (1 - taxa), arredondado para cima
--     no centavo. A escola recebe o valor cheio; "amount" dos recebimentos continua
--     sendo o valor da aula/pacote (repasse dos professores e caixa não mudam).
--     Os recebimentos guardam canal, parcelas, taxa, valor cobrado e valor da taxa.
--
-- Remover aluno
--   * Sem histórico (nenhuma aula, pacote, pedido ou conta no app): excluído de vez.
--   * Com histórico: nome vira "Aluno removido", celular e dados privados apagados,
--     acesso ao app desativado, convites pendentes apagados, pedidos pendentes
--     recusados, pacotes ativos encerrados. Aulas e recebimentos ficam (financeiro certo).
--   * Bloqueado se houver aula marcada no futuro (cancele antes).
--
-- Idempotente: pode ser reaplicada.

-- ================================================================ taxas
create table if not exists public.school_payment_fees (
  school_id uuid not null references public.schools(id) on delete cascade,
  channel text not null check (channel in ('mp_tap', 'mp_link')),
  method text not null check (method in ('debit_card', 'credit_card', 'pix')),
  installments integer not null check (installments between 1 and 12),
  rate numeric(6,3) not null check (rate >= 0 and rate < 50),
  updated_at timestamptz not null default now(),
  primary key (school_id, channel, method, installments)
);
alter table public.school_payment_fees enable row level security;
revoke all on public.school_payment_fees from public, anon, authenticated;

-- Taxas padrão (páginas oficiais do Mercado Pago, recebimento na hora).
create or replace function public.payment_fee_defaults()
returns table (channel text, method text, installments integer, rate numeric)
language sql
immutable
set search_path = ''
as $$
  values
    ('mp_tap',  'debit_card',  1,  0.89::numeric),
    ('mp_tap',  'credit_card', 1,  3.09), ('mp_tap', 'credit_card', 2,  5.79),
    ('mp_tap',  'credit_card', 3,  6.09), ('mp_tap', 'credit_card', 4,  7.99),
    ('mp_tap',  'credit_card', 5,  8.09), ('mp_tap', 'credit_card', 6,  8.19),
    ('mp_tap',  'credit_card', 7,  9.49), ('mp_tap', 'credit_card', 8,  9.68),
    ('mp_tap',  'credit_card', 9, 10.37), ('mp_tap', 'credit_card', 10, 11.05),
    ('mp_tap',  'credit_card', 11, 12.27), ('mp_tap', 'credit_card', 12, 12.38),
    ('mp_link', 'pix',         1,  0.99),
    ('mp_link', 'credit_card', 1,  4.98)
$$;

-- Combinação válida? Devolve a taxa (%) da escola; erro em português se não for válida.
create or replace function public.school_fee_rate(p_school uuid, p_channel text, p_method text, p_installments integer)
returns numeric
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_rate numeric;
begin
  p_channel := coalesce(p_channel, 'direct');
  p_installments := coalesce(p_installments, 1);
  if p_channel = 'direct' then
    if p_method not in ('cash', 'pix', 'bank_transfer', 'other') then
      raise exception 'Para cartão, escolha Mercado Pago (celular ou link).';
    end if;
    if p_installments <> 1 then raise exception 'Parcelamento só existe no cartão de crédito.'; end if;
    return 0;
  end if;
  if not exists (select 1 from public.payment_fee_defaults() d
                 where d.channel = p_channel and d.method = p_method and d.installments = p_installments) then
    raise exception 'Forma de pagamento do Mercado Pago inválida (%, %, %x).', p_channel, p_method, p_installments;
  end if;
  select f.rate into v_rate from public.school_payment_fees f
  where f.school_id = p_school and f.channel = p_channel and f.method = p_method and f.installments = p_installments;
  if v_rate is null then
    select d.rate into v_rate from public.payment_fee_defaults() d
    where d.channel = p_channel and d.method = p_method and d.installments = p_installments;
  end if;
  return v_rate;
end;
$$;

-- Cálculo puro: quanto cobrar para a escola receber "p_amount" com taxa "p_rate" (%).
create or replace function public.compute_payment_quote(p_amount numeric, p_rate numeric)
returns jsonb
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_charged numeric(10,2);
  v_fee numeric(10,2);
begin
  if p_amount is null or p_amount <= 0 then raise exception 'Valor inválido.'; end if;
  if coalesce(p_rate, 0) <= 0 then
    return jsonb_build_object('amount', round(p_amount, 2), 'rate', 0, 'charged', round(p_amount, 2), 'fee', 0, 'net', round(p_amount, 2));
  end if;
  v_charged := ceil(p_amount / (1 - p_rate / 100) * 100) / 100;
  v_fee := round(v_charged * p_rate / 100, 2);
  return jsonb_build_object('amount', round(p_amount, 2), 'rate', p_rate, 'charged', v_charged,
                            'fee', v_fee, 'net', v_charged - v_fee);
end;
$$;

-- Para a tela: quanto cobrar do aluno nessa forma de pagamento.
create or replace function public.payment_quote(p_amount numeric, p_channel text, p_method text, p_installments integer default 1)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
begin
  return public.compute_payment_quote(p_amount, public.school_fee_rate(v_school, p_channel, p_method, p_installments));
end;
$$;

-- Taxas da escola (salvas ou padrão), para a tela de Ajustes.
create or replace function public.get_payment_fees()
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
      'channel', d.channel, 'method', d.method, 'installments', d.installments,
      'rate', coalesce(f.rate, d.rate), 'default_rate', d.rate, 'custom', f.rate is not null)
      order by d.channel desc, d.method, d.installments)
    from public.payment_fee_defaults() d
    left join public.school_payment_fees f
      on f.school_id = v_school and f.channel = d.channel and f.method = d.method and f.installments = d.installments
  ), '[]'::jsonb);
end;
$$;

-- Salva taxas: [{channel, method, installments, rate}]. Taxa igual à padrão remove o ajuste.
create or replace function public.save_payment_fees(p_rates jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  r jsonb;
  v_default numeric;
  v_rate numeric;
begin
  if jsonb_typeof(p_rates) is distinct from 'array' then raise exception 'Lista de taxas inválida.'; end if;
  for r in select * from jsonb_array_elements(p_rates) loop
    select d.rate into v_default from public.payment_fee_defaults() d
    where d.channel = r->>'channel' and d.method = r->>'method' and d.installments = (r->>'installments')::int;
    if v_default is null then raise exception 'Taxa desconhecida: %.', r; end if;
    v_rate := (r->>'rate')::numeric;
    if v_rate is null or v_rate < 0 or v_rate >= 50 then
      raise exception 'Taxa inválida (%%): use um número entre 0 e 49,99.';
    end if;
    if v_rate = v_default then
      delete from public.school_payment_fees f
      where f.school_id = v_school and f.channel = r->>'channel' and f.method = r->>'method' and f.installments = (r->>'installments')::int;
    else
      insert into public.school_payment_fees (school_id, channel, method, installments, rate, updated_at)
      values (v_school, r->>'channel', r->>'method', (r->>'installments')::int, v_rate, now())
      on conflict (school_id, channel, method, installments)
      do update set rate = excluded.rate, updated_at = now();
    end if;
  end loop;
  return public.get_payment_fees();
end;
$$;

-- Recebimentos guardam como foi cobrado.
alter table public.lesson_receipts  add column if not exists payment_channel text not null default 'direct';
alter table public.lesson_receipts  add column if not exists installments integer not null default 1;
alter table public.lesson_receipts  add column if not exists fee_rate numeric(6,3) not null default 0;
alter table public.lesson_receipts  add column if not exists charged_amount numeric(10,2);
alter table public.lesson_receipts  add column if not exists fee_amount numeric(10,2) not null default 0;
alter table public.package_receipts add column if not exists payment_channel text not null default 'direct';
alter table public.package_receipts add column if not exists installments integer not null default 1;
alter table public.package_receipts add column if not exists fee_rate numeric(6,3) not null default 0;
alter table public.package_receipts add column if not exists charged_amount numeric(10,2);
alter table public.package_receipts add column if not exists fee_amount numeric(10,2) not null default 0;

alter table public.lesson_receipts drop constraint if exists lesson_receipts_fee_fields;
alter table public.lesson_receipts add constraint lesson_receipts_fee_fields check (
  payment_channel in ('direct', 'mp_tap', 'mp_link') and installments between 1 and 12
  and fee_rate >= 0 and fee_amount >= 0 and (charged_amount is null or charged_amount >= amount));
alter table public.package_receipts drop constraint if exists package_receipts_fee_fields;
alter table public.package_receipts add constraint package_receipts_fee_fields check (
  payment_channel in ('direct', 'mp_tap', 'mp_link') and installments between 1 and 12
  and fee_rate >= 0 and fee_amount >= 0 and (charged_amount is null or charged_amount >= amount));

-- ================================================================ aula particular (com taxa)
drop function if exists public.create_private_lesson(uuid, text, uuid, uuid, uuid, timestamptz, boolean, text, text);

create or replace function public.create_private_lesson(
  p_student_id uuid,
  p_student_name text,
  p_teacher_id uuid,
  p_lesson_type_id uuid,
  p_location_id uuid,
  p_starts_at timestamptz,
  p_paid boolean default false,
  p_payment_method text default null,
  p_student_phone text default null,
  p_payment_channel text default 'direct',
  p_installments integer default 1
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_student uuid;
  v_type public.lesson_types%rowtype;
  v_lesson uuid;
  v_quote jsonb := null;
begin
  if p_starts_at is null then raise exception 'Informe a data e o horário da aula.'; end if;

  select * into v_type from public.lesson_types lt
  where lt.id = p_lesson_type_id and lt.school_id = v_school and lt.active = true;
  if not found then raise exception 'Escolha uma modalidade ativa.'; end if;
  if v_type.price <= 0 then raise exception 'A modalidade escolhida não tem preço definido.'; end if;

  if not exists (select 1 from public.teachers t where t.id = p_teacher_id and t.school_id = v_school and t.active = true) then
    raise exception 'Escolha um professor ativo da escola.';
  end if;

  if p_paid then
    if p_payment_method is null or p_payment_method not in ('cash','pix','credit_card','debit_card','bank_transfer','other') then
      raise exception 'Informe a forma de pagamento.';
    end if;
    v_quote := public.compute_payment_quote(v_type.price,
      public.school_fee_rate(v_school, p_payment_channel, p_payment_method, p_installments));
  end if;

  v_student := public.resolve_owner_student(v_school, p_student_id, p_student_name, p_student_phone);

  insert into public.lessons (school_id, student_id, teacher_id, starts_at, ends_at, status,
                              lesson_type_id, location_id)
  values (v_school, v_student, p_teacher_id, p_starts_at,
          p_starts_at + make_interval(mins => v_type.duration_minutes), 'scheduled',
          v_type.id, p_location_id)
  returning id into v_lesson;

  if p_paid then
    insert into public.lesson_receipts (school_id, lesson_id, amount, payment_method,
                                        payment_channel, installments, fee_rate, charged_amount, fee_amount)
    values (v_school, v_lesson, v_type.price, p_payment_method,
            coalesce(p_payment_channel, 'direct'), coalesce(p_installments, 1),
            (v_quote->>'rate')::numeric, (v_quote->>'charged')::numeric, (v_quote->>'fee')::numeric);
  end if;

  return jsonb_build_object('lesson_id', v_lesson, 'student_id', v_student, 'price', v_type.price,
                            'quote', v_quote, 'student', public.student_summary(v_student));
end;
$$;

-- ================================================================ pagamento de aula depois (com taxa)
drop function if exists public.record_lesson_payment(uuid, text);

create or replace function public.record_lesson_payment(
  p_lesson_id uuid,
  p_payment_method text,
  p_payment_channel text default 'direct',
  p_installments integer default 1
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_amount numeric(10,2);
  v_receipt uuid;
  v_quote jsonb;
begin
  if p_payment_method is null or p_payment_method not in ('cash','pix','credit_card','debit_card','bank_transfer','other') then
    raise exception 'Informe a forma de pagamento.';
  end if;

  -- Valor: o registrado na conclusão da aula ou, antes dela, o preço atual da modalidade.
  select coalesce(f.gross_amount, lt.price) into v_amount
  from public.lessons l
  left join public.lesson_financial_records f on f.school_id = l.school_id and f.lesson_id = l.id
  left join public.lesson_types lt on lt.school_id = l.school_id and lt.id = l.lesson_type_id
  where l.id = p_lesson_id and l.school_id = v_school;

  if not found then raise exception 'Aula não encontrada nesta escola.'; end if;
  if v_amount is null or v_amount <= 0 then raise exception 'Esta aula não tem valor definido.'; end if;

  v_quote := public.compute_payment_quote(v_amount,
    public.school_fee_rate(v_school, p_payment_channel, p_payment_method, p_installments));

  insert into public.lesson_receipts (school_id, lesson_id, amount, payment_method,
                                      payment_channel, installments, fee_rate, charged_amount, fee_amount)
  values (v_school, p_lesson_id, v_amount, p_payment_method,
          coalesce(p_payment_channel, 'direct'), coalesce(p_installments, 1),
          (v_quote->>'rate')::numeric, (v_quote->>'charged')::numeric, (v_quote->>'fee')::numeric)
  returning id into v_receipt;

  return jsonb_build_object('receipt_id', v_receipt, 'amount', v_amount, 'quote', v_quote);
end;
$$;

-- ================================================================ pacote (com taxa)
drop function if exists public.create_student_package(text, numeric, integer, boolean, text, date, uuid, text);

create or replace function public.create_student_package(
  student_name text,
  unit_price numeric,
  lesson_count integer,
  is_paid boolean default false,
  payment_method text default null,
  purchase_date date default current_date,
  target_student uuid default null,
  student_phone text default null,
  pay_channel text default 'direct',
  pay_installments integer default 1
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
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
    v_total, v_purchased_at, null, 'active'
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
    'quote', v_quote
  );
end;
$$;

-- ================================================================ resumo das taxas do mês
create or replace function public.get_payment_fee_summary(p_reference date default current_date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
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
    )
    select jsonb_build_object(
      'card_payments', count(*) filter (where payment_channel <> 'direct'),
      'charged_total', coalesce(sum(charged), 0),
      'fees_total', coalesce(sum(fee_amount), 0),
      'school_total', coalesce(sum(amount), 0))
    from r
  );
end;
$$;

-- ================================================================ remover / excluir aluno
alter table public.students add column if not exists removed_at timestamptz;
grant select (removed_at) on public.students to authenticated;

-- Resumo do aluno ganha "can_delete" (nenhum histórico) e "removed".
create or replace function public.student_summary(p_student_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', s.id,
    'name', s.name,
    'phone', s.phone,
    'kind', case when exists (select 1 from public.student_packages p where p.student_id = s.id)
                   or exists (select 1 from public.student_accounts a where a.student_id = s.id and a.active)
                 then 'fixo' else 'avulso' end,
    'lessons_done', (select count(*) from public.lessons l
                     where l.student_id = s.id and l.status <> 'cancelled' and l.starts_at <= now()),
    'lessons_upcoming', (select count(*) from public.lessons l
                         where l.student_id = s.id and l.status = 'scheduled' and l.starts_at > now()),
    'last_lesson_at', (select max(l.starts_at) from public.lessons l
                       where l.student_id = s.id and l.status <> 'cancelled' and l.starts_at <= now()),
    'has_app', exists (select 1 from public.student_accounts a where a.student_id = s.id and a.active),
    'active_packages', (select count(*) from public.student_packages p
                        where p.student_id = s.id and p.status = 'active'),
    'can_delete', not exists (select 1 from public.lessons l where l.student_id = s.id)
              and not exists (select 1 from public.student_packages p where p.student_id = s.id)
              and not exists (select 1 from public.booking_requests b where b.student_id = s.id)
              and not exists (select 1 from public.student_accounts a where a.student_id = s.id),
    'removed', s.removed_at is not null
  )
  from public.students s
  where s.id = p_student_id;
$$;
revoke all on function public.student_summary(uuid) from public, anon, authenticated;

-- Lista sem os removidos.
create or replace function public.list_school_students()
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
    select jsonb_agg(public.student_summary(s.id) order by lower(s.name))
    from public.students s where s.school_id = v_school and s.removed_at is null
  ), '[]'::jsonb);
end;
$$;

-- Busca por celular e escolha de aluno ignoram removidos.
create or replace function public.resolve_owner_student(
  p_school uuid, p_student_id uuid, p_student_name text, p_student_phone text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_phone text := public.normalize_student_phone(p_student_phone);
  v_student uuid;
  v_current_phone text;
  v_other text;
begin
  if p_student_id is not null then
    select s.id, s.phone into v_student, v_current_phone
    from public.students s where s.id = p_student_id and s.school_id = p_school and s.removed_at is null;
    if v_student is null then raise exception 'Aluno não encontrado nesta escola.'; end if;
    if v_phone is not null and v_current_phone is null then
      select s.name into v_other from public.students s
      where s.school_id = p_school and s.phone = v_phone and s.id <> v_student;
      if v_other is not null then raise exception 'Esse celular já é de outro aluno: %.', v_other; end if;
      update public.students set phone = v_phone where id = v_student;
    end if;
    return v_student;
  end if;

  if v_phone is not null then
    select s.id into v_student from public.students s where s.school_id = p_school and s.phone = v_phone;
    if v_student is not null then return v_student; end if;
  end if;

  if nullif(trim(coalesce(p_student_name, '')), '') is null then
    raise exception 'Escolha um aluno ou informe o nome de um novo aluno.';
  end if;
  insert into public.students (school_id, name, phone)
  values (p_school, regexp_replace(trim(p_student_name), '\s+', ' ', 'g'), v_phone)
  returning id into v_student;
  return v_student;
end;
$$;
revoke all on function public.resolve_owner_student(uuid, uuid, text, text) from public, anon, authenticated;

create or replace function public.remove_student(p_student_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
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
  where l.student_id = p_student_id and l.status = 'scheduled' and l.starts_at > now();
  if v_future > 0 then
    raise exception 'Este aluno tem % aula(s) marcada(s). Cancele essas aulas antes de remover.', v_future;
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
$$;

-- ================================================================ permissões
revoke all on function public.payment_fee_defaults() from public, anon;
revoke all on function public.school_fee_rate(uuid, text, text, integer) from public, anon, authenticated;
revoke all on function public.compute_payment_quote(numeric, numeric) from public, anon;
revoke all on function public.payment_quote(numeric, text, text, integer) from public, anon;
revoke all on function public.get_payment_fees() from public, anon;
revoke all on function public.save_payment_fees(jsonb) from public, anon;
revoke all on function public.get_payment_fee_summary(date) from public, anon;
revoke all on function public.list_school_students() from public, anon;
revoke all on function public.remove_student(uuid) from public, anon;
revoke all on function public.create_private_lesson(uuid, text, uuid, uuid, uuid, timestamptz, boolean, text, text, text, integer) from public, anon;
revoke all on function public.record_lesson_payment(uuid, text, text, integer) from public, anon;
revoke all on function public.create_student_package(text, numeric, integer, boolean, text, date, uuid, text, text, integer) from public, anon;

grant execute on function public.payment_fee_defaults() to authenticated;
grant execute on function public.compute_payment_quote(numeric, numeric) to authenticated;
grant execute on function public.payment_quote(numeric, text, text, integer) to authenticated;
grant execute on function public.get_payment_fees() to authenticated;
grant execute on function public.save_payment_fees(jsonb) to authenticated;
grant execute on function public.get_payment_fee_summary(date) to authenticated;
grant execute on function public.list_school_students() to authenticated;
grant execute on function public.remove_student(uuid) to authenticated;
grant execute on function public.create_private_lesson(uuid, text, uuid, uuid, uuid, timestamptz, boolean, text, text, text, integer) to authenticated;
grant execute on function public.record_lesson_payment(uuid, text, text, integer) to authenticated;
grant execute on function public.create_student_package(text, numeric, integer, boolean, text, date, uuid, text, text, integer) to authenticated;
