-- KWMT migration 011: tudo que o painel do proprietário usa passa a viver no banco.
-- Motivo: parte do painel (aulas particulares, despesas, financeiro, alertas, SAY) gravava
-- no localStorage do navegador, e os dados não apareciam em outros aparelhos.
-- Aplicar somente no STAGING, depois das migrations 001 a 010.
--
--   1. Recebimento de aula avulsa (lesson_receipts) com estorno (lesson_receipt_voids):
--      eventos append-only, como os recebimentos de pacote da migration 004.
--   2. RPCs do proprietário: criar aula particular, registrar/estornar pagamento,
--      marcar/reabrir repasse do professor, cancelar aula.
--   3. RPCs de leitura: painel/financeiro calculado a partir dos registros reais e
--      histórico de aulas particulares.

-- ---------------------------------------------------------------------------
-- 1. Recebimentos de aulas avulsas
-- ---------------------------------------------------------------------------
create table if not exists public.lesson_receipts (
  id uuid primary key default gen_random_uuid(),
  school_id uuid not null references public.schools(id) on delete restrict,
  lesson_id uuid not null,
  amount numeric(10,2) not null check (amount > 0),
  payment_method text not null
    check (payment_method in ('cash','pix','credit_card','debit_card','bank_transfer','other')),
  received_at timestamptz not null default now(),
  received_by uuid not null default auth.uid() references auth.users(id),
  created_at timestamptz not null default now(),
  unique (school_id, id),
  foreign key (school_id, lesson_id) references public.lessons(school_id, id) on delete restrict
);

create table if not exists public.lesson_receipt_voids (
  id uuid primary key default gen_random_uuid(),
  school_id uuid not null references public.schools(id) on delete restrict,
  lesson_receipt_id uuid not null,
  reason text not null,
  voided_at timestamptz not null default now(),
  recorded_by uuid not null default auth.uid() references auth.users(id),
  created_at timestamptz not null default now(),
  unique (school_id, lesson_receipt_id),
  foreign key (school_id, lesson_receipt_id)
    references public.lesson_receipts(school_id, id) on delete restrict
);

create index if not exists idx_lesson_receipts_lesson on public.lesson_receipts(school_id, lesson_id);
create index if not exists idx_lesson_receipts_date on public.lesson_receipts(school_id, received_at);
create index if not exists idx_school_expenses_date on public.school_expenses(school_id, expense_date);

alter table public.lesson_receipts enable row level security;
alter table public.lesson_receipt_voids enable row level security;

drop policy if exists "owners read lesson receipts" on public.lesson_receipts;
create policy "owners read lesson receipts" on public.lesson_receipts
  for select to authenticated using (public.is_school_owner(school_id));
drop policy if exists "owners read lesson receipt voids" on public.lesson_receipt_voids;
create policy "owners read lesson receipt voids" on public.lesson_receipt_voids
  for select to authenticated using (public.is_school_owner(school_id));

-- Escritas somente pelas RPCs abaixo (SECURITY DEFINER).
revoke all on public.lesson_receipts, public.lesson_receipt_voids from anon, authenticated;
grant select on public.lesson_receipts, public.lesson_receipt_voids to authenticated;

-- Eventos de caixa são imutáveis: correção é feita por estorno.
create or replace function public.reject_cash_event_mutation()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  raise exception 'Registros de pagamento não podem ser alterados nem apagados; registre um estorno.';
end;
$$;
revoke all on function public.reject_cash_event_mutation() from public, anon, authenticated;

drop trigger if exists trg_lesson_receipts_immutable on public.lesson_receipts;
create trigger trg_lesson_receipts_immutable
before update or delete on public.lesson_receipts
for each row execute function public.reject_cash_event_mutation();

drop trigger if exists trg_lesson_receipt_voids_immutable on public.lesson_receipt_voids;
create trigger trg_lesson_receipt_voids_immutable
before update or delete on public.lesson_receipt_voids
for each row execute function public.reject_cash_event_mutation();

-- Uma aula avulsa tem no máximo um pagamento ativo (não estornado).
create or replace function public.validate_lesson_receipt()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_lesson public.lessons%rowtype;
begin
  select * into v_lesson from public.lessons l
  where l.school_id = new.school_id and l.id = new.lesson_id
  for update;

  if not found then
    raise exception 'Aula não encontrada nesta escola.';
  end if;
  if v_lesson.student_package_id is not null then
    raise exception 'Aulas de pacote são pagas pelo pacote; registre o recebimento no pacote.';
  end if;
  if v_lesson.status = 'cancelled' then
    raise exception 'Não é possível registrar pagamento de uma aula cancelada.';
  end if;
  if exists (
    select 1 from public.lesson_receipts r
    where r.school_id = new.school_id and r.lesson_id = new.lesson_id
      and not exists (select 1 from public.lesson_receipt_voids v
                      where v.school_id = r.school_id and v.lesson_receipt_id = r.id)
  ) then
    raise exception 'Esta aula já tem pagamento registrado.';
  end if;

  new.received_by := auth.uid();
  if new.received_by is null then
    raise exception 'Entre na sua conta para registrar pagamentos.';
  end if;
  return new;
end;
$$;
revoke all on function public.validate_lesson_receipt() from public, anon, authenticated;

drop trigger if exists trg_validate_lesson_receipt on public.lesson_receipts;
create trigger trg_validate_lesson_receipt
before insert on public.lesson_receipts
for each row execute function public.validate_lesson_receipt();

-- ---------------------------------------------------------------------------
-- 2. RPCs do proprietário
-- ---------------------------------------------------------------------------
-- Helper interno: escola única do proprietário (mesma regra das RPCs anteriores).
create or replace function public.current_owner_school()
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_school uuid;
  v_count integer;
begin
  if auth.uid() is null then
    raise exception 'Entre na sua conta para continuar.';
  end if;
  select count(*)::integer, min(m.school_id::text)::uuid into v_count, v_school
  from public.school_members m
  where m.user_id = auth.uid() and m.role = 'owner' and m.active = true;
  if v_count = 0 then
    raise exception 'Sua conta não está vinculada como proprietária de uma escola.';
  end if;
  if v_count > 1 then
    raise exception 'Sua conta administra mais de uma escola. A seleção de escola ainda não está disponível.';
  end if;
  return v_school;
end;
$$;

create or replace function public.create_private_lesson(
  p_student_id uuid,
  p_student_name text,
  p_teacher_id uuid,
  p_lesson_type_id uuid,
  p_location_id uuid,
  p_starts_at timestamptz,
  p_paid boolean default false,
  p_payment_method text default null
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
begin
  if p_starts_at is null then raise exception 'Informe a data e o horário da aula.'; end if;

  select * into v_type from public.lesson_types lt
  where lt.id = p_lesson_type_id and lt.school_id = v_school and lt.active = true;
  if not found then raise exception 'Escolha uma modalidade ativa.'; end if;
  if v_type.price <= 0 then raise exception 'A modalidade escolhida não tem preço definido.'; end if;

  if not exists (select 1 from public.teachers t where t.id = p_teacher_id and t.school_id = v_school and t.active = true) then
    raise exception 'Escolha um professor ativo da escola.';
  end if;

  if p_student_id is not null then
    select s.id into v_student from public.students s where s.id = p_student_id and s.school_id = v_school;
    if not found then raise exception 'Aluno não encontrado nesta escola.'; end if;
  else
    if nullif(trim(coalesce(p_student_name, '')), '') is null then
      raise exception 'Escolha um aluno ou informe o nome de um novo aluno.';
    end if;
    insert into public.students (school_id, name) values (v_school, trim(p_student_name))
    returning id into v_student;
  end if;

  if p_paid and (p_payment_method is null or p_payment_method not in ('cash','pix','credit_card','debit_card','bank_transfer','other')) then
    raise exception 'Informe a forma de pagamento.';
  end if;

  insert into public.lessons (school_id, student_id, teacher_id, starts_at, ends_at, status,
                              lesson_type_id, location_id)
  values (v_school, v_student, p_teacher_id, p_starts_at,
          p_starts_at + make_interval(mins => v_type.duration_minutes), 'scheduled',
          v_type.id, p_location_id)
  returning id into v_lesson;

  if p_paid then
    insert into public.lesson_receipts (school_id, lesson_id, amount, payment_method)
    values (v_school, v_lesson, v_type.price, p_payment_method);
  end if;

  return jsonb_build_object('lesson_id', v_lesson, 'student_id', v_student, 'price', v_type.price);
end;
$$;

create or replace function public.record_lesson_payment(p_lesson_id uuid, p_payment_method text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_amount numeric(10,2);
  v_receipt uuid;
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

  insert into public.lesson_receipts (school_id, lesson_id, amount, payment_method)
  values (v_school, p_lesson_id, v_amount, p_payment_method)
  returning id into v_receipt;

  return jsonb_build_object('receipt_id', v_receipt, 'amount', v_amount);
end;
$$;

create or replace function public.void_lesson_payment(p_lesson_id uuid, p_reason text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_receipt uuid;
begin
  select r.id into v_receipt
  from public.lesson_receipts r
  where r.school_id = v_school and r.lesson_id = p_lesson_id
    and not exists (select 1 from public.lesson_receipt_voids v
                    where v.school_id = r.school_id and v.lesson_receipt_id = r.id)
  for update;
  if not found then raise exception 'Esta aula não tem pagamento ativo para estornar.'; end if;

  insert into public.lesson_receipt_voids (school_id, lesson_receipt_id, reason, recorded_by)
  values (v_school, v_receipt, coalesce(nullif(trim(p_reason), ''), 'Estorno registrado pelo proprietário'), auth.uid());
end;
$$;

create or replace function public.set_lesson_payout_paid(p_lesson_id uuid, p_paid boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_amount numeric(10,2);
  v_teacher uuid;
begin
  select f.teacher_payout_amount, l.teacher_id into v_amount, v_teacher
  from public.lessons l
  join public.lesson_financial_records f on f.school_id = l.school_id and f.lesson_id = l.id
  where l.id = p_lesson_id and l.school_id = v_school and l.status = 'completed';
  if not found then
    raise exception 'O repasse só existe para aulas concluídas desta escola.';
  end if;

  if p_paid then
    insert into public.lesson_payouts (school_id, lesson_id, teacher_id, amount, paid_at)
    values (v_school, p_lesson_id, v_teacher, v_amount, now())
    on conflict (school_id, lesson_id) do nothing;
  else
    delete from public.lesson_payouts where school_id = v_school and lesson_id = p_lesson_id;
  end if;
end;
$$;

create or replace function public.cancel_lesson(p_lesson_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
begin
  update public.lessons set status = 'cancelled'
  where id = p_lesson_id and school_id = v_school and status = 'scheduled';
  if not found then raise exception 'Somente aulas agendadas desta escola podem ser canceladas.'; end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- 3. Leitura: painel/financeiro e histórico de particulares
-- ---------------------------------------------------------------------------
create or replace function public.get_owner_dashboard(p_reference date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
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
    select r.lesson_id, r.amount, r.received_at
    from public.lesson_receipts r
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
                               and not exists (select 1 from active_lesson_receipts a where a.lesson_id = l.id)),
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
$$;

create or replace function public.list_private_lessons(p_limit integer default 100)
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
    select jsonb_agg(x order by x ->> 'starts_at' desc)
    from (
      select jsonb_build_object(
        'lesson_id', l.id, 'starts_at', l.starts_at, 'ends_at', l.ends_at, 'status', l.status,
        'student', s.name, 'teacher', t.name, 'lesson_type', lt.name,
        'price', coalesce(f.gross_amount, lt.price),
        'location', loc.location_name,
        'paid_amount', r.amount, 'payment_method', r.payment_method, 'paid_at', r.received_at) as x
      from public.lessons l
      join public.students s on s.school_id = l.school_id and s.id = l.student_id
      join public.teachers t on t.school_id = l.school_id and t.id = l.teacher_id
      left join public.lesson_types lt on lt.school_id = l.school_id and lt.id = l.lesson_type_id
      left join public.school_locations loc on loc.school_id = l.school_id and loc.id = l.location_id
      left join public.lesson_financial_records f on f.school_id = l.school_id and f.lesson_id = l.id
      left join lateral (
        select r.amount, r.payment_method, r.received_at from public.lesson_receipts r
        where r.school_id = l.school_id and r.lesson_id = l.id
          and not exists (select 1 from public.lesson_receipt_voids v
                          where v.school_id = r.school_id and v.lesson_receipt_id = r.id)
        limit 1) r on true
      where l.school_id = v_school and l.student_package_id is null
      order by l.starts_at desc
      limit greatest(1, least(coalesce(p_limit, 100), 500))
    ) q
  ), '[]'::jsonb);
end;
$$;

-- ---------------------------------------------------------------------------
-- Privilégios das rotinas novas
-- ---------------------------------------------------------------------------
revoke all on function public.current_owner_school() from public, anon, authenticated;
revoke all on function public.validate_lesson_receipt() from public, anon, authenticated;

revoke all on function public.create_private_lesson(uuid, text, uuid, uuid, uuid, timestamptz, boolean, text) from public, anon;
revoke all on function public.record_lesson_payment(uuid, text) from public, anon;
revoke all on function public.void_lesson_payment(uuid, text) from public, anon;
revoke all on function public.set_lesson_payout_paid(uuid, boolean) from public, anon;
revoke all on function public.cancel_lesson(uuid) from public, anon;
revoke all on function public.get_owner_dashboard(date) from public, anon;
revoke all on function public.list_private_lessons(integer) from public, anon;

grant execute on function public.create_private_lesson(uuid, text, uuid, uuid, uuid, timestamptz, boolean, text) to authenticated;
grant execute on function public.record_lesson_payment(uuid, text) to authenticated;
grant execute on function public.void_lesson_payment(uuid, text) to authenticated;
grant execute on function public.set_lesson_payout_paid(uuid, boolean) to authenticated;
grant execute on function public.cancel_lesson(uuid) to authenticated;
grant execute on function public.get_owner_dashboard(date) to authenticated;
grant execute on function public.list_private_lessons(integer) to authenticated;

-- Despesas: o proprietário lança e apaga (correção de digitação); TRUNCATE nunca.
revoke all on public.school_expenses from anon;
revoke truncate, references, trigger on public.school_expenses from authenticated;
revoke truncate, references, trigger on public.lesson_receipts, public.lesson_receipt_voids from authenticated;
