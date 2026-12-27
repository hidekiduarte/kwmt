-- KWMT · base nova · 007_financeiro
-- Recebimentos (com estornos), despesas, regras de repasse aos professores,
-- pagamentos feitos aos professores e fechamento de período.
-- Depois que um período é FECHADO, nada com data dentro dele pode ser lançado,
-- alterado ou apagado (até a proprietária reabrir, o que fica no histórico).

-- ---------------------------------------------------------------- fechamento de período
create table if not exists public.period_closings (
  id uuid primary key default gen_random_uuid(),
  school_id uuid not null references public.schools (id) on delete cascade,
  period_start date not null,
  period_end date not null,
  closed_by uuid default auth.uid(),
  closed_at timestamptz not null default now(),
  check (period_end >= period_start)
);
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'period_closings_no_overlap') then
    alter table public.period_closings add constraint period_closings_no_overlap
      exclude using gist (school_id with =, daterange(period_start, period_end, '[]') with &&);
  end if;
end $$;
alter table public.period_closings enable row level security;

create or replace function public.kwmt_is_period_closed(p_school uuid, p_day date)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.period_closings c
     where c.school_id = p_school and p_day between c.period_start and c.period_end
  );
$$;

-- Trava de período fechado para qualquer tabela financeira com data.
-- O nome da coluna de data vem como argumento do gatilho.
create or replace function public.kwmt_block_closed_period()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_col text := tg_argv[0];
  v_old date;
  v_new date;
begin
  if tg_op in ('UPDATE', 'DELETE') then
    v_old := (to_jsonb(old) ->> v_col)::date;
    if public.kwmt_is_period_closed(old.school_id, v_old) then
      perform public.kwmt_fail('KWMT_PERIOD_CLOSED', v_old::text);
    end if;
  end if;
  if tg_op in ('INSERT', 'UPDATE') then
    v_new := (to_jsonb(new) ->> v_col)::date;
    if public.kwmt_is_period_closed(new.school_id, v_new) then
      perform public.kwmt_fail('KWMT_PERIOD_CLOSED', v_new::text);
    end if;
    return new;
  end if;
  return old;
end;
$$;
revoke all on function public.kwmt_block_closed_period() from public, anon, authenticated;

-- ---------------------------------------------------------------- recebimentos
create table if not exists public.payments (
  id uuid primary key default gen_random_uuid(),
  school_id uuid not null references public.schools (id) on delete cascade,
  student_id uuid,
  package_id uuid,
  participation_id uuid,
  amount numeric(10, 2) not null check (amount > 0),
  method text not null check (method in ('pix', 'cash', 'card', 'transfer', 'other')),
  paid_on date not null,
  note text check (note is null or length(note) <= 300),
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (school_id, id),
  foreign key (school_id, student_id) references public.students (school_id, id),
  foreign key (school_id, package_id) references public.student_packages (school_id, id),
  foreign key (school_id, participation_id) references public.participations (school_id, id)
);
create index if not exists idx_payments_school_day on public.payments (school_id, paid_on);
alter table public.payments enable row level security;

create table if not exists public.payment_refunds (
  id uuid primary key default gen_random_uuid(),
  school_id uuid not null,
  payment_id uuid not null,
  amount numeric(10, 2) not null check (amount > 0),
  reason text not null check (length(reason) between 1 and 300),
  refunded_on date not null,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  foreign key (school_id, payment_id) references public.payments (school_id, id)
);
alter table public.payment_refunds enable row level security;

-- Estornos somados nunca passam do valor recebido.
create or replace function public.kwmt_check_refund_total()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_amount numeric;
begin
  select amount into v_amount from public.payments where id = new.payment_id for update;
  if (select coalesce(sum(amount), 0) from public.payment_refunds where payment_id = new.payment_id) > v_amount then
    perform public.kwmt_fail('KWMT_REFUND_TOO_HIGH', 'O estorno passa do valor recebido.');
  end if;
  return new;
end;
$$;
revoke all on function public.kwmt_check_refund_total() from public, anon, authenticated;
drop trigger if exists trg_payment_refunds_total on public.payment_refunds;
create trigger trg_payment_refunds_total
after insert or update on public.payment_refunds
for each row execute function public.kwmt_check_refund_total();

-- ---------------------------------------------------------------- despesas
create table if not exists public.expenses (
  id uuid primary key default gen_random_uuid(),
  school_id uuid not null references public.schools (id) on delete cascade,
  description text not null check (public.kwmt_clean(description) = description and length(description) <= 200),
  category text not null default 'other'
    check (category in ('equipment', 'rent', 'marketing', 'staff', 'tax', 'maintenance', 'other')),
  amount numeric(10, 2) not null check (amount > 0),
  spent_on date not null,
  location_id uuid,
  note text check (note is null or length(note) <= 300),
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (school_id, location_id) references public.locations (school_id, id)
);
create index if not exists idx_expenses_school_day on public.expenses (school_id, spent_on);
alter table public.expenses enable row level security;

-- ---------------------------------------------------------------- repasse aos professores
-- Regra mais específica vence: professor+modalidade > professor > modalidade > padrão da escola.
-- 'fixed' = valor por aula (em grupo, por aluno presente se a escola usar 'per_student');
-- 'percent' = porcentagem do valor das aulas.
create table if not exists public.teacher_payout_rules (
  id uuid primary key default gen_random_uuid(),
  school_id uuid not null references public.schools (id) on delete cascade,
  teacher_id uuid,
  lesson_type_id uuid,
  mode text not null check (mode in ('fixed', 'percent')),
  value numeric(10, 2) not null check (value >= 0),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (school_id, teacher_id) references public.teachers (school_id, id) on delete cascade,
  foreign key (school_id, lesson_type_id) references public.lesson_types (school_id, id) on delete cascade,
  check (mode = 'fixed' or value <= 100),
  unique nulls not distinct (school_id, teacher_id, lesson_type_id)
);
alter table public.teacher_payout_rules enable row level security;

create table if not exists public.teacher_payouts (
  id uuid primary key default gen_random_uuid(),
  school_id uuid not null references public.schools (id) on delete cascade,
  teacher_id uuid not null,
  period_start date not null,
  period_end date not null,
  amount numeric(10, 2) not null check (amount > 0),
  paid_on date not null,
  note text check (note is null or length(note) <= 300),
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  foreign key (school_id, teacher_id) references public.teachers (school_id, id),
  check (period_end >= period_start)
);
alter table public.teacher_payouts enable row level security;

-- Travas de período fechado
drop trigger if exists trg_payments_closed on public.payments;
create trigger trg_payments_closed before insert or update or delete on public.payments
  for each row execute function public.kwmt_block_closed_period('paid_on');
drop trigger if exists trg_payment_refunds_closed on public.payment_refunds;
create trigger trg_payment_refunds_closed before insert or update or delete on public.payment_refunds
  for each row execute function public.kwmt_block_closed_period('refunded_on');
drop trigger if exists trg_expenses_closed on public.expenses;
create trigger trg_expenses_closed before insert or update or delete on public.expenses
  for each row execute function public.kwmt_block_closed_period('spent_on');
drop trigger if exists trg_teacher_payouts_closed on public.teacher_payouts;
create trigger trg_teacher_payouts_closed before insert or update or delete on public.teacher_payouts
  for each row execute function public.kwmt_block_closed_period('paid_on');

-- ---------------------------------------------------------------- valores calculados
-- Valor de uma participação: aula avulsa = preço guardado; com pacote = preço do pacote ÷ créditos.
create or replace function public.kwmt_participation_value(p_participation uuid)
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
  select case
           when p.package_id is null then p.price
           else round(sp.price / sp.credits_total, 2)
         end
    from public.participations p
    left join public.student_packages sp on sp.id = p.package_id
   where p.id = p_participation;
$$;

-- Repasse de uma sessão realizada (0 se não houver regra ou ninguém presente).
create or replace function public.kwmt_session_payout(p_session uuid)
returns numeric
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_s public.sessions%rowtype;
  v_kind text;
  v_group_mode text;
  v_rule public.teacher_payout_rules%rowtype;
  v_present int;
  v_value numeric;
begin
  select * into v_s from public.sessions where id = p_session;
  if v_s.status <> 'completed' then return 0; end if;
  select kind into v_kind from public.lesson_types where id = v_s.lesson_type_id;
  select group_payout_mode into v_group_mode from public.school_settings where school_id = v_s.school_id;
  select * into v_rule
    from public.teacher_payout_rules r
   where r.school_id = v_s.school_id
     and (r.teacher_id = v_s.teacher_id or r.teacher_id is null)
     and (r.lesson_type_id = v_s.lesson_type_id or r.lesson_type_id is null)
   order by (r.teacher_id is not null) desc, (r.lesson_type_id is not null) desc
   limit 1;
  if not found then return 0; end if;

  select count(*), coalesce(sum(public.kwmt_participation_value(p.id)), 0)
    into v_present, v_value
    from public.participations p
   where p.session_id = p_session and p.status = 'attended';
  if v_present = 0 then return 0; end if;

  if v_rule.mode = 'percent' then
    return round(v_value * v_rule.value / 100, 2);
  elsif v_kind = 'group' and v_group_mode = 'per_student' then
    return v_rule.value * v_present;
  end if;
  return v_rule.value;
end;
$$;

-- ---------------------------------------------------------------- leitura (RLS)
drop policy if exists period_closings_select on public.period_closings;
create policy period_closings_select on public.period_closings
  for select to authenticated using (public.kwmt_has_role(school_id, array['owner']));

drop policy if exists payments_select on public.payments;
create policy payments_select on public.payments
  for select to authenticated
  using (public.kwmt_has_role(school_id, array['owner']) or public.kwmt_is_my_student(student_id));

drop policy if exists payment_refunds_select on public.payment_refunds;
create policy payment_refunds_select on public.payment_refunds
  for select to authenticated
  using (
    public.kwmt_has_role(school_id, array['owner'])
    or exists (select 1 from public.payments p where p.id = payment_id and public.kwmt_is_my_student(p.student_id))
  );

drop policy if exists expenses_select on public.expenses;
create policy expenses_select on public.expenses
  for select to authenticated using (public.kwmt_has_role(school_id, array['owner']));

create or replace function public.kwmt_is_my_teacher(p_teacher uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.teachers t where t.id = p_teacher and t.user_id = auth.uid() and t.active);
$$;

drop policy if exists payout_rules_select on public.teacher_payout_rules;
create policy payout_rules_select on public.teacher_payout_rules
  for select to authenticated
  using (public.kwmt_has_role(school_id, array['owner']) or public.kwmt_is_my_teacher(teacher_id));

drop policy if exists teacher_payouts_select on public.teacher_payouts;
create policy teacher_payouts_select on public.teacher_payouts
  for select to authenticated
  using (public.kwmt_has_role(school_id, array['owner']) or public.kwmt_is_my_teacher(teacher_id));

-- ---------------------------------------------------------------- funções do proprietário
-- Dia de hoje no fuso da escola.
create or replace function public.kwmt_school_today(p_school uuid)
returns date
language sql
stable
security definer
set search_path = ''
as $$
  select (now() at time zone s.timezone)::date from public.schools s where s.id = p_school;
$$;

create or replace function public.record_payment(
  p_school uuid, p_amount numeric, p_method text, p_paid_on date default null,
  p_student uuid default null, p_package uuid default null, p_participation uuid default null,
  p_note text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_student uuid := p_student;
  v_id uuid;
begin
  perform public.kwmt_require_owner(p_school);
  if p_amount is null or p_amount <= 0 then perform public.kwmt_fail('KWMT_INVALID_AMOUNT'); end if;
  if p_package is not null then
    select student_id into v_student from public.student_packages
     where id = p_package and school_id = p_school and (p_student is null or student_id = p_student);
    if v_student is null then perform public.kwmt_fail('KWMT_NOT_FOUND', 'pacote do aluno'); end if;
  end if;
  if p_participation is not null then
    select student_id into v_student from public.participations
     where id = p_participation and school_id = p_school and (v_student is null or student_id = v_student);
    if v_student is null then perform public.kwmt_fail('KWMT_NOT_FOUND', 'aula do aluno'); end if;
  end if;
  insert into public.payments (school_id, student_id, package_id, participation_id, amount, method, paid_on, note)
  values (p_school, v_student, p_package, p_participation, round(p_amount, 2), p_method,
          coalesce(p_paid_on, public.kwmt_school_today(p_school)), public.kwmt_clean(p_note))
  returning id into v_id;
  return v_id;
exception
  when check_violation then perform public.kwmt_fail('KWMT_INVALID_PAYMENT', sqlerrm); return null;
  when foreign_key_violation then perform public.kwmt_fail('KWMT_NOT_FOUND', 'aluno'); return null;
end;
$$;

create or replace function public.refund_payment(p_payment uuid, p_amount numeric, p_reason text, p_refunded_on date default null)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid;
  v_id uuid;
begin
  select school_id into v_school from public.payments where id = p_payment;
  if v_school is null then perform public.kwmt_fail('KWMT_NOT_FOUND', 'recebimento'); end if;
  perform public.kwmt_require_owner(v_school);
  if public.kwmt_clean(p_reason) is null then perform public.kwmt_fail('KWMT_REASON_REQUIRED'); end if;
  if p_amount is null or p_amount <= 0 then perform public.kwmt_fail('KWMT_INVALID_AMOUNT'); end if;
  insert into public.payment_refunds (school_id, payment_id, amount, reason, refunded_on)
  values (v_school, p_payment, round(p_amount, 2), public.kwmt_clean(p_reason),
          coalesce(p_refunded_on, public.kwmt_school_today(v_school)))
  returning id into v_id;
  return v_id;
end;
$$;

create or replace function public.save_expense(
  p_school uuid, p_id uuid, p_description text, p_amount numeric, p_spent_on date,
  p_category text default 'other', p_location uuid default null, p_note text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_desc text := public.kwmt_clean(p_description);
  v_id uuid;
begin
  perform public.kwmt_require_owner(p_school);
  if v_desc is null then perform public.kwmt_fail('KWMT_NAME_REQUIRED'); end if;
  if p_amount is null or p_amount <= 0 then perform public.kwmt_fail('KWMT_INVALID_AMOUNT'); end if;
  if p_id is null then
    insert into public.expenses (school_id, description, category, amount, spent_on, location_id, note)
    values (p_school, v_desc, coalesce(p_category, 'other'), round(p_amount, 2),
            coalesce(p_spent_on, public.kwmt_school_today(p_school)), p_location, public.kwmt_clean(p_note))
    returning id into v_id;
  else
    update public.expenses
       set description = v_desc, category = coalesce(p_category, category), amount = round(p_amount, 2),
           spent_on = coalesce(p_spent_on, spent_on), location_id = p_location, note = public.kwmt_clean(p_note)
     where id = p_id and school_id = p_school
    returning id into v_id;
    if v_id is null then perform public.kwmt_fail('KWMT_NOT_FOUND', 'despesa'); end if;
  end if;
  return v_id;
exception when check_violation then
  perform public.kwmt_fail('KWMT_INVALID_EXPENSE', sqlerrm);
  return null;
end;
$$;

create or replace function public.delete_expense(p_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid;
begin
  select school_id into v_school from public.expenses where id = p_id;
  if v_school is null then perform public.kwmt_fail('KWMT_NOT_FOUND', 'despesa'); end if;
  perform public.kwmt_require_owner(v_school);
  delete from public.expenses where id = p_id;
end;
$$;

create or replace function public.save_payout_rule(p_school uuid, p_teacher uuid, p_lesson_type uuid, p_mode text, p_value numeric)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  perform public.kwmt_require_owner(p_school);
  insert into public.teacher_payout_rules (school_id, teacher_id, lesson_type_id, mode, value)
  values (p_school, p_teacher, p_lesson_type, p_mode, round(p_value, 2))
  on conflict (school_id, teacher_id, lesson_type_id)
  do update set mode = excluded.mode, value = excluded.value
  returning id into v_id;
  return v_id;
exception
  when check_violation or not_null_violation then perform public.kwmt_fail('KWMT_INVALID_PAYOUT_RULE', sqlerrm); return null;
  when foreign_key_violation then perform public.kwmt_fail('KWMT_NOT_FOUND', 'professor ou modalidade'); return null;
end;
$$;

create or replace function public.delete_payout_rule(p_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid;
begin
  select school_id into v_school from public.teacher_payout_rules where id = p_id;
  if v_school is null then perform public.kwmt_fail('KWMT_NOT_FOUND', 'regra'); end if;
  perform public.kwmt_require_owner(v_school);
  delete from public.teacher_payout_rules where id = p_id;
end;
$$;

create or replace function public.record_teacher_payout(
  p_school uuid, p_teacher uuid, p_period_start date, p_period_end date, p_amount numeric,
  p_paid_on date default null, p_note text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  perform public.kwmt_require_owner(p_school);
  if p_amount is null or p_amount <= 0 then perform public.kwmt_fail('KWMT_INVALID_AMOUNT'); end if;
  insert into public.teacher_payouts (school_id, teacher_id, period_start, period_end, amount, paid_on, note)
  values (p_school, p_teacher, p_period_start, p_period_end, round(p_amount, 2),
          coalesce(p_paid_on, public.kwmt_school_today(p_school)), public.kwmt_clean(p_note))
  returning id into v_id;
  return v_id;
exception
  when check_violation or not_null_violation then perform public.kwmt_fail('KWMT_INVALID_PERIOD', sqlerrm); return null;
  when foreign_key_violation then perform public.kwmt_fail('KWMT_NOT_FOUND', 'professor'); return null;
end;
$$;

create or replace function public.close_period(p_school uuid, p_start date, p_end date)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  perform public.kwmt_require_owner(p_school);
  if p_start is null or p_end is null or p_end < p_start then perform public.kwmt_fail('KWMT_INVALID_PERIOD'); end if;
  if p_end >= public.kwmt_school_today(p_school) then
    perform public.kwmt_fail('KWMT_PERIOD_NOT_OVER', 'Só é possível fechar períodos que já terminaram.');
  end if;
  insert into public.period_closings (school_id, period_start, period_end)
  values (p_school, p_start, p_end)
  returning id into v_id;
  return v_id;
exception when exclusion_violation then
  perform public.kwmt_fail('KWMT_PERIOD_OVERLAP', 'Parte desse período já está fechada.');
  return null;
end;
$$;

create or replace function public.reopen_period(p_closing uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid;
begin
  select school_id into v_school from public.period_closings where id = p_closing;
  if v_school is null then perform public.kwmt_fail('KWMT_NOT_FOUND', 'fechamento'); end if;
  perform public.kwmt_require_owner(v_school);
  delete from public.period_closings where id = p_closing;
end;
$$;

select public.kwmt_attach_standard_triggers('public.period_closings', false);
select public.kwmt_attach_standard_triggers('public.payments');
select public.kwmt_attach_standard_triggers('public.payment_refunds', false);
select public.kwmt_attach_standard_triggers('public.expenses');
select public.kwmt_attach_standard_triggers('public.teacher_payout_rules');
select public.kwmt_attach_standard_triggers('public.teacher_payouts', false);
