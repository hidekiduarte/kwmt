-- KWMT · base nova · 006_pacotes_saldo
-- Ofertas de pacote, pacotes comprados pelo aluno e o EXTRATO DE CRÉDITOS.
-- O saldo de um pacote é sempre a soma do extrato: compra (+N), reserva (−1),
-- devolução (+1), ajuste da escola (±). Nenhum lançamento é apagado ou alterado.

-- ---------------------------------------------------------------- ofertas
create table if not exists public.package_offers (
  id uuid primary key default gen_random_uuid(),
  school_id uuid not null references public.schools (id) on delete cascade,
  name text not null check (public.kwmt_clean(name) = name and length(name) <= 120),
  -- Modalidade aceita pelo pacote (nula = qualquer modalidade).
  lesson_type_id uuid,
  credits int not null check (credits between 1 and 500),
  price numeric(10, 2) not null check (price >= 0),
  -- Validade em dias a partir da compra (nula = não vence).
  validity_days int check (validity_days is null or validity_days between 1 and 1095),
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (school_id, id),
  foreign key (school_id, lesson_type_id) references public.lesson_types (school_id, id)
);
alter table public.package_offers enable row level security;

-- ---------------------------------------------------------------- pacotes do aluno
-- Nome, modalidade, créditos e preço são COPIADOS da oferta na compra:
-- mudar a oferta depois não muda o que o aluno já comprou.
create table if not exists public.student_packages (
  id uuid primary key default gen_random_uuid(),
  school_id uuid not null,
  student_id uuid not null,
  offer_id uuid,
  name text not null,
  lesson_type_id uuid,
  credits_total int not null check (credits_total between 1 and 500),
  price numeric(10, 2) not null check (price >= 0),
  purchased_at timestamptz not null default now(),
  expires_at timestamptz,
  status text not null default 'active' check (status in ('active', 'cancelled')),
  cancelled_at timestamptz,
  note text check (note is null or length(note) <= 500),
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (school_id, id),
  foreign key (school_id, student_id) references public.students (school_id, id),
  foreign key (school_id, offer_id) references public.package_offers (school_id, id),
  foreign key (school_id, lesson_type_id) references public.lesson_types (school_id, id)
);
create index if not exists idx_student_packages_student on public.student_packages (student_id, status);
alter table public.student_packages enable row level security;

-- A participação (005) passa a apontar para o pacote usado.
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'participations_package_fk') then
    alter table public.participations add constraint participations_package_fk
      foreign key (school_id, package_id) references public.student_packages (school_id, id);
  end if;
end $$;

-- ---------------------------------------------------------------- extrato de créditos
create table if not exists public.credit_ledger (
  id bigint generated always as identity primary key,
  school_id uuid not null,
  package_id uuid not null,
  participation_id uuid,
  delta int not null check (delta <> 0),
  reason text not null check (reason in ('purchase', 'reserve', 'release', 'adjust')),
  note text check (note is null or length(note) <= 300),
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  foreign key (school_id, package_id) references public.student_packages (school_id, id),
  foreign key (school_id, participation_id) references public.participations (school_id, id)
);
create index if not exists idx_credit_ledger_package on public.credit_ledger (package_id);
alter table public.credit_ledger enable row level security;

-- O extrato só cresce: alterar ou apagar lançamentos é proibido.
create or replace function public.kwmt_ledger_append_only()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  perform public.kwmt_fail('KWMT_LEDGER_APPEND_ONLY', 'O extrato não pode ser alterado; faça um ajuste.');
  return null;
end;
$$;
drop trigger if exists trg_credit_ledger_append_only on public.credit_ledger;
create trigger trg_credit_ledger_append_only
before update or delete on public.credit_ledger
for each row execute function public.kwmt_ledger_append_only();

-- O saldo nunca fica negativo (pedidos simultâneos esperam na fila do pacote).
create or replace function public.kwmt_ledger_check_balance()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform 1 from public.student_packages where id = new.package_id for update;
  if (select coalesce(sum(delta), 0) from public.credit_ledger where package_id = new.package_id) < 0 then
    perform public.kwmt_fail('KWMT_NO_CREDITS', 'O pacote não tem créditos suficientes.');
  end if;
  return new;
end;
$$;
revoke all on function public.kwmt_ledger_check_balance() from public, anon, authenticated;
drop trigger if exists trg_credit_ledger_balance on public.credit_ledger;
create trigger trg_credit_ledger_balance
after insert on public.credit_ledger
for each row execute function public.kwmt_ledger_check_balance();

-- Saldo por pacote (respeita a RLS de quem consulta).
create or replace view public.package_balances
with (security_invoker = true)
as
select p.id as package_id,
       p.school_id,
       p.student_id,
       p.name,
       p.lesson_type_id,
       p.credits_total,
       p.expires_at,
       p.status,
       coalesce(sum(l.delta), 0)::int as credits_left,
       (p.status = 'active' and (p.expires_at is null or p.expires_at > now())) as usable
  from public.student_packages p
  left join public.credit_ledger l on l.package_id = p.id
 group by p.id;

-- ---------------------------------------------------------------- leitura (RLS)
drop policy if exists package_offers_select on public.package_offers;
create policy package_offers_select on public.package_offers
  for select to authenticated
  using (public.kwmt_has_role(school_id, array['owner', 'teacher', 'student']));

drop policy if exists student_packages_select on public.student_packages;
create policy student_packages_select on public.student_packages
  for select to authenticated
  using (
    public.kwmt_has_role(school_id, array['owner'])
    or public.kwmt_is_my_student(student_id)
  );

drop policy if exists credit_ledger_select on public.credit_ledger;
create policy credit_ledger_select on public.credit_ledger
  for select to authenticated
  using (
    public.kwmt_has_role(school_id, array['owner'])
    or exists (
      select 1 from public.student_packages p
       where p.id = package_id and public.kwmt_is_my_student(p.student_id)
    )
  );

-- ---------------------------------------------------------------- funções internas (usadas pela 008)
-- Escolhe o pacote do aluno para uma aula: o informado ou, se nulo, o que vence primeiro.
create or replace function public.kwmt_pick_package(p_student uuid, p_lesson_type uuid, p_package uuid, p_at timestamptz)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_pkg uuid;
begin
  select b.package_id into v_pkg
    from public.package_balances b
   where b.student_id = p_student
     and (p_package is null or b.package_id = p_package)
     and b.status = 'active'
     and (b.expires_at is null or b.expires_at > p_at)
     and b.credits_left > 0
     and (b.lesson_type_id is null or b.lesson_type_id = p_lesson_type)
   order by b.expires_at nulls last, b.package_id
   limit 1;
  return v_pkg;
end;
$$;

-- Lança no extrato a reserva (−1) ou a devolução (+1) de uma participação.
-- Devolução só acontece se houve reserva ainda não devolvida.
create or replace function public.kwmt_ledger_for_participation(p_participation uuid, p_reason text, p_note text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_part public.participations%rowtype;
  v_net int;
begin
  select * into v_part from public.participations where id = p_participation;
  if v_part.package_id is null then return; end if;
  select coalesce(sum(delta), 0) into v_net
    from public.credit_ledger where participation_id = p_participation;
  if p_reason = 'reserve' and v_net = 0 then
    insert into public.credit_ledger (school_id, package_id, participation_id, delta, reason, note)
    values (v_part.school_id, v_part.package_id, p_participation, -1, 'reserve', p_note);
  elsif p_reason = 'release' and v_net < 0 then
    insert into public.credit_ledger (school_id, package_id, participation_id, delta, reason, note)
    values (v_part.school_id, v_part.package_id, p_participation, 1, 'release', p_note);
  end if;
end;
$$;

revoke all on function public.kwmt_pick_package(uuid, uuid, uuid, timestamptz) from public, anon, authenticated;
revoke all on function public.kwmt_ledger_for_participation(uuid, text, text) from public, anon, authenticated;

-- ---------------------------------------------------------------- funções do proprietário
create or replace function public.save_package_offer(
  p_school uuid, p_id uuid, p_name text, p_lesson_type uuid, p_credits int, p_price numeric,
  p_validity_days int default null, p_active boolean default true
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_name text := public.kwmt_clean(p_name);
  v_id uuid;
begin
  perform public.kwmt_require_owner(p_school);
  if v_name is null then perform public.kwmt_fail('KWMT_NAME_REQUIRED'); end if;
  if p_price is null or p_price < 0 then perform public.kwmt_fail('KWMT_INVALID_PRICE'); end if;
  if p_id is null then
    insert into public.package_offers (school_id, name, lesson_type_id, credits, price, validity_days, active)
    values (p_school, v_name, p_lesson_type, p_credits, round(p_price, 2), p_validity_days, coalesce(p_active, true))
    returning id into v_id;
  else
    update public.package_offers
       set name = v_name, lesson_type_id = p_lesson_type, credits = p_credits, price = round(p_price, 2),
           validity_days = p_validity_days, active = coalesce(p_active, active)
     where id = p_id and school_id = p_school
    returning id into v_id;
    if v_id is null then perform public.kwmt_fail('KWMT_NOT_FOUND', 'oferta'); end if;
  end if;
  return v_id;
exception
  when check_violation then perform public.kwmt_fail('KWMT_INVALID_OFFER', sqlerrm); return null;
  when foreign_key_violation then perform public.kwmt_fail('KWMT_NOT_FOUND', 'modalidade'); return null;
end;
$$;

-- Vende um pacote ao aluno: cria o pacote e lança os créditos no extrato.
-- O pagamento é registrado à parte (007), podendo ser parcelado.
create or replace function public.sell_package(p_school uuid, p_student uuid, p_offer uuid, p_note text default null)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.package_offers%rowtype;
  v_pkg uuid;
begin
  perform public.kwmt_require_owner(p_school);
  select * into v_offer from public.package_offers where id = p_offer and school_id = p_school and active;
  if not found then perform public.kwmt_fail('KWMT_NOT_FOUND', 'oferta'); end if;
  if not exists (select 1 from public.students where id = p_student and school_id = p_school and active) then
    perform public.kwmt_fail('KWMT_NOT_FOUND', 'aluno');
  end if;
  insert into public.student_packages (school_id, student_id, offer_id, name, lesson_type_id, credits_total, price, expires_at, note)
  values (
    p_school, p_student, p_offer, v_offer.name, v_offer.lesson_type_id, v_offer.credits, v_offer.price,
    case when v_offer.validity_days is not null then now() + make_interval(days => v_offer.validity_days) end,
    public.kwmt_clean(p_note)
  )
  returning id into v_pkg;
  insert into public.credit_ledger (school_id, package_id, delta, reason, note)
  values (p_school, v_pkg, v_offer.credits, 'purchase', 'Compra do pacote');
  return v_pkg;
end;
$$;

-- Ajuste manual de créditos (cortesia, correção), sempre com motivo.
create or replace function public.adjust_package_credits(p_package uuid, p_delta int, p_note text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid;
begin
  select school_id into v_school from public.student_packages where id = p_package;
  if v_school is null then perform public.kwmt_fail('KWMT_NOT_FOUND', 'pacote'); end if;
  perform public.kwmt_require_owner(v_school);
  if coalesce(p_delta, 0) = 0 then perform public.kwmt_fail('KWMT_INVALID_AMOUNT'); end if;
  if public.kwmt_clean(p_note) is null then perform public.kwmt_fail('KWMT_REASON_REQUIRED'); end if;
  insert into public.credit_ledger (school_id, package_id, delta, reason, note)
  values (v_school, p_package, p_delta, 'adjust', public.kwmt_clean(p_note));
end;
$$;

-- Altera a validade (ex.: prorrogar por chuva).
create or replace function public.set_package_expiry(p_package uuid, p_expires_at timestamptz)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid;
begin
  select school_id into v_school from public.student_packages where id = p_package;
  if v_school is null then perform public.kwmt_fail('KWMT_NOT_FOUND', 'pacote'); end if;
  perform public.kwmt_require_owner(v_school);
  update public.student_packages set expires_at = p_expires_at where id = p_package;
end;
$$;

-- Cancela o pacote: zera o saldo restante com um ajuste. Aulas futuras já
-- reservadas com ele precisam ser canceladas antes.
create or replace function public.cancel_package(p_package uuid, p_note text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_pkg public.student_packages%rowtype;
  v_left int;
begin
  select * into v_pkg from public.student_packages where id = p_package for update;
  if not found then perform public.kwmt_fail('KWMT_NOT_FOUND', 'pacote'); end if;
  perform public.kwmt_require_owner(v_pkg.school_id);
  if v_pkg.status = 'cancelled' then return; end if;
  if public.kwmt_clean(p_note) is null then perform public.kwmt_fail('KWMT_REASON_REQUIRED'); end if;
  if exists (
    select 1 from public.participations p join public.sessions s on s.id = p.session_id
     where p.package_id = p_package and p.status in ('pending', 'confirmed') and s.starts_at > now()
  ) then
    perform public.kwmt_fail('KWMT_PACKAGE_HAS_BOOKINGS', 'Cancele antes as aulas futuras marcadas com este pacote.');
  end if;
  select coalesce(sum(delta), 0) into v_left from public.credit_ledger where package_id = p_package;
  if v_left > 0 then
    insert into public.credit_ledger (school_id, package_id, delta, reason, note)
    values (v_pkg.school_id, p_package, -v_left, 'adjust', 'Cancelamento: ' || public.kwmt_clean(p_note));
  end if;
  update public.student_packages set status = 'cancelled', cancelled_at = now() where id = p_package;
end;
$$;

select public.kwmt_attach_standard_triggers('public.package_offers');
select public.kwmt_attach_standard_triggers('public.student_packages');
