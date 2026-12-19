-- =====================================================================
-- KWMT · 016 · Aula em grupo (2 a 3 alunos), pagamento por aluno
-- ---------------------------------------------------------------------
-- * lesson_group_students: os alunos de uma aula em grupo (todos,
--   inclusive o primeiro, que continua em lessons.student_id).
--   Aulas que não são em grupo não têm linhas aqui.
-- * lesson_student_count passa a contar a turma (repasse por aluno).
-- * lesson_receipts.student_id: quem pagou. Vazio = o aluno da aula
--   (recibos antigos continuam válidos, sem alteração).
--   Um pagamento ativo por aluno por aula.
-- * create_private_lesson ganha p_group_students (2º e 3º alunos).
-- * record_lesson_payment / void_lesson_payment ganham p_student_id.
-- * list_private_lessons mostra a turma e o pagamento de cada aluno.
-- * Painel: aula conta como "a receber" enquanto algum aluno não pagou.
-- * Aluno da turma com app vê a aula na área dele.
-- * student_summary / remove_student consideram a participação em turma.
-- Sem CASCADE. Não remove funções de extensões. Não apaga dados.
-- =====================================================================

-- ------------------------------------------------------------ turma
create table if not exists public.lesson_group_students (
  id uuid primary key default gen_random_uuid(),
  school_id uuid not null,
  lesson_id uuid not null,
  student_id uuid not null,
  position smallint not null default 1 check (position between 1 and 3),
  created_at timestamptz not null default now(),
  constraint lesson_group_students_lesson_fkey foreign key (school_id, lesson_id)
    references public.lessons (school_id, id) on delete restrict,
  constraint lesson_group_students_student_fkey foreign key (school_id, student_id)
    references public.students (school_id, id) on delete restrict,
  constraint lesson_group_students_unique unique (lesson_id, student_id)
);
create index if not exists lesson_group_students_student_idx on public.lesson_group_students (student_id);
create index if not exists lessons_student_idx on public.lessons (student_id);
alter table public.lesson_group_students enable row level security;
revoke all on public.lesson_group_students from public, anon, authenticated;

-- Quem paga a aula: a turma, ou o aluno da aula quando não é em grupo.
create or replace function public.lesson_payers(p_lesson_id uuid)
returns table (student_id uuid)
language sql stable security definer set search_path = ''
as $$
  select g.student_id from public.lesson_group_students g where g.lesson_id = p_lesson_id
  union all
  select l.student_id from public.lessons l
  where l.id = p_lesson_id
    and not exists (select 1 from public.lesson_group_students g where g.lesson_id = p_lesson_id)
$$;

create or replace function public.lesson_student_count(p_lesson_id uuid)
returns integer
language sql stable security definer set search_path = ''
as $$ select greatest((select count(*)::integer from public.lesson_group_students g where g.lesson_id = p_lesson_id), 1) $$;

-- O aluno logado faz parte da turma desta aula?
create or replace function public.is_linked_group_member(p_lesson_id uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from public.lesson_group_students g
                 where g.lesson_id = p_lesson_id and public.is_linked_student(g.student_id))
$$;

-- Aulas de um aluno (sozinho ou na turma), usando os índices.
create or replace function public.student_lesson_ids(p_student_id uuid)
returns setof uuid
language sql stable security definer set search_path = ''
as $$
  select l.id from public.lessons l where l.student_id = p_student_id
  union
  select g.lesson_id from public.lesson_group_students g where g.student_id = p_student_id
$$;

drop policy if exists "student reads own lessons" on public.lessons;
create policy "student reads own lessons" on public.lessons
  for select to authenticated
  using (public.is_linked_student(student_id) or public.is_linked_group_member(id));

-- ------------------------------------------------------------ recibos por aluno
alter table public.lesson_receipts add column if not exists student_id uuid;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'lesson_receipts_student_fkey') then
    alter table public.lesson_receipts add constraint lesson_receipts_student_fkey
      foreign key (school_id, student_id) references public.students (school_id, id) on delete restrict;
  end if;
end $$;
create index if not exists lesson_receipts_lesson_student_idx on public.lesson_receipts (lesson_id, student_id);

create or replace function public.validate_lesson_receipt()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  v_lesson public.lessons%rowtype;
  v_group boolean;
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

  v_group := exists (select 1 from public.lesson_group_students g where g.lesson_id = new.lesson_id);
  if v_group then
    if new.student_id is null then
      raise exception 'Escolha qual aluno da turma está pagando.';
    end if;
    if not exists (select 1 from public.lesson_group_students g
                   where g.lesson_id = new.lesson_id and g.student_id = new.student_id) then
      raise exception 'Este aluno não faz parte da turma desta aula.';
    end if;
  else
    new.student_id := coalesce(new.student_id, v_lesson.student_id);
    if new.student_id <> v_lesson.student_id then
      raise exception 'Este aluno não faz parte desta aula.';
    end if;
  end if;

  if exists (
    select 1 from public.lesson_receipts r
    where r.school_id = new.school_id and r.lesson_id = new.lesson_id
      and coalesce(r.student_id, v_lesson.student_id) = new.student_id
      and not exists (select 1 from public.lesson_receipt_voids v
                      where v.school_id = r.school_id and v.lesson_receipt_id = r.id)
  ) then
    if v_group then raise exception 'Este aluno já pagou esta aula.'; end if;
    raise exception 'Esta aula já tem pagamento registrado.';
  end if;

  new.received_by := auth.uid();
  if new.received_by is null then
    raise exception 'Entre na sua conta para registrar pagamentos.';
  end if;
  return new;
end;
$$;

-- Valor que cada aluno paga: depois da presença, a parte do valor registrado;
-- antes, o preço atual do tipo de aula (na aula em grupo o preço já é por aluno).
create or replace function public.lesson_amount_per_student(p_lesson_id uuid)
returns numeric
language sql stable security definer set search_path = ''
as $$
  select coalesce(round(f.gross_amount / public.lesson_student_count(l.id), 2), lt.price)
  from public.lessons l
  left join public.lesson_financial_records f on f.school_id = l.school_id and f.lesson_id = l.id
  left join public.lesson_types lt on lt.school_id = l.school_id and lt.id = l.lesson_type_id
  where l.id = p_lesson_id
$$;

-- ------------------------------------------------------------ criar aula (com turma)
drop function if exists public.create_private_lesson(uuid, text, uuid, uuid, uuid, timestamptz, boolean, text, text, text, integer);

create or replace function public.create_private_lesson(
  p_student_id uuid, p_student_name text, p_teacher_id uuid, p_lesson_type_id uuid,
  p_location_id uuid, p_starts_at timestamptz, p_paid boolean default false,
  p_payment_method text default null, p_student_phone text default null,
  p_payment_channel text default 'direct', p_installments integer default 1,
  p_group_students jsonb default '[]'::jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_student uuid;
  v_type public.lesson_types%rowtype;
  v_lesson uuid;
  v_quote jsonb := null;
  v_extras jsonb := coalesce(p_group_students, '[]'::jsonb);
  v_group boolean;
  v_members uuid[] := '{}';
  v_extra jsonb;
  v_id uuid;
begin
  if p_starts_at is null then raise exception 'Informe a data e o horário da aula.'; end if;
  if jsonb_typeof(v_extras) <> 'array' then raise exception 'Lista de alunos da turma inválida.'; end if;

  select * into v_type from public.lesson_types lt
  where lt.id = p_lesson_type_id and lt.school_id = v_school and lt.active = true;
  if not found then raise exception 'Escolha o tipo de aula (adulto ou criança).'; end if;
  if v_type.price <= 0 then raise exception 'Este tipo de aula não tem preço definido.'; end if;
  v_group := v_type.kind = 'grupo';

  if v_group then
    if jsonb_array_length(v_extras) < 1 or jsonb_array_length(v_extras) > 2 then
      raise exception 'A aula em grupo é para 2 ou 3 alunos.';
    end if;
    if p_paid then
      raise exception 'Na aula em grupo, cada aluno paga a sua parte: registre os pagamentos no histórico.';
    end if;
  elsif jsonb_array_length(v_extras) > 0 then
    raise exception 'Só a aula em grupo pode ter mais de um aluno.';
  end if;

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
  v_members := array[v_student];

  for v_extra in select * from jsonb_array_elements(v_extras) loop
    if jsonb_typeof(v_extra) <> 'object' then raise exception 'Lista de alunos da turma inválida.'; end if;
    v_id := public.resolve_owner_student(v_school, nullif(v_extra->>'student_id', '')::uuid,
                                         v_extra->>'name', v_extra->>'phone');
    if v_id = any(v_members) then
      raise exception 'O mesmo aluno foi escolhido duas vezes na turma.';
    end if;
    v_members := v_members || v_id;
  end loop;

  insert into public.lessons (school_id, student_id, teacher_id, starts_at, ends_at, status,
                              lesson_type_id, location_id)
  values (v_school, v_student, p_teacher_id, p_starts_at,
          p_starts_at + make_interval(mins => v_type.duration_minutes), 'scheduled',
          v_type.id, p_location_id)
  returning id into v_lesson;

  if v_group then
    insert into public.lesson_group_students (school_id, lesson_id, student_id, position)
    select v_school, v_lesson, u.m, u.o from unnest(v_members) with ordinality u(m, o);
  end if;

  if p_paid then
    insert into public.lesson_receipts (school_id, lesson_id, student_id, amount, payment_method,
                                        payment_channel, installments, fee_rate, charged_amount, fee_amount)
    values (v_school, v_lesson, v_student, v_type.price, p_payment_method,
            coalesce(p_payment_channel, 'direct'), coalesce(p_installments, 1),
            (v_quote->>'rate')::numeric, (v_quote->>'charged')::numeric, (v_quote->>'fee')::numeric);
  end if;

  return jsonb_build_object('lesson_id', v_lesson, 'student_id', v_student, 'price', v_type.price,
                            'total', v_type.price * cardinality(v_members), 'group', v_group,
                            'quote', v_quote, 'student', public.student_summary(v_student),
                            'students', (select jsonb_agg(public.student_summary(m) order by o)
                                         from unnest(v_members) with ordinality u(m, o)));
end;
$$;

-- ------------------------------------------------------------ pagar / estornar por aluno
drop function if exists public.record_lesson_payment(uuid, text, text, integer);

create or replace function public.record_lesson_payment(
  p_lesson_id uuid, p_payment_method text, p_payment_channel text default 'direct',
  p_installments integer default 1, p_student_id uuid default null)
returns jsonb
language plpgsql security definer set search_path = ''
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
  if not exists (select 1 from public.lessons l where l.id = p_lesson_id and l.school_id = v_school) then
    raise exception 'Aula não encontrada nesta escola.';
  end if;

  v_amount := public.lesson_amount_per_student(p_lesson_id);
  if v_amount is null or v_amount <= 0 then raise exception 'Esta aula não tem valor definido.'; end if;

  v_quote := public.compute_payment_quote(v_amount,
    public.school_fee_rate(v_school, p_payment_channel, p_payment_method, p_installments));

  insert into public.lesson_receipts (school_id, lesson_id, student_id, amount, payment_method,
                                      payment_channel, installments, fee_rate, charged_amount, fee_amount)
  values (v_school, p_lesson_id, p_student_id, v_amount, p_payment_method,
          coalesce(p_payment_channel, 'direct'), coalesce(p_installments, 1),
          (v_quote->>'rate')::numeric, (v_quote->>'charged')::numeric, (v_quote->>'fee')::numeric)
  returning id into v_receipt;

  return jsonb_build_object('receipt_id', v_receipt, 'amount', v_amount, 'quote', v_quote);
end;
$$;

drop function if exists public.void_lesson_payment(uuid, text);

create or replace function public.void_lesson_payment(
  p_lesson_id uuid, p_reason text default null, p_student_id uuid default null)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_lesson public.lessons%rowtype;
  v_receipt uuid;
begin
  select * into v_lesson from public.lessons l where l.id = p_lesson_id and l.school_id = v_school;
  if not found then raise exception 'Aula não encontrada nesta escola.'; end if;
  if p_student_id is null and exists (select 1 from public.lesson_group_students g where g.lesson_id = p_lesson_id) then
    raise exception 'Escolha qual aluno da turma terá o pagamento estornado.';
  end if;

  select r.id into v_receipt
  from public.lesson_receipts r
  where r.school_id = v_school and r.lesson_id = p_lesson_id
    and coalesce(r.student_id, v_lesson.student_id) = coalesce(p_student_id, v_lesson.student_id)
    and not exists (select 1 from public.lesson_receipt_voids v
                    where v.school_id = r.school_id and v.lesson_receipt_id = r.id)
  for update;
  if not found then raise exception 'Este pagamento não está ativo para estornar.'; end if;

  insert into public.lesson_receipt_voids (school_id, lesson_receipt_id, reason, recorded_by)
  values (v_school, v_receipt, coalesce(nullif(trim(p_reason), ''), 'Estorno registrado pelo proprietário'), auth.uid());
end;
$$;

-- ------------------------------------------------------------ histórico com a turma
create or replace function public.list_private_lessons(p_limit integer default 100)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
begin
  return coalesce((
    select jsonb_agg(x order by x ->> 'starts_at' desc)
    from (
      select jsonb_build_object(
        'lesson_id', l.id, 'starts_at', l.starts_at, 'ends_at', l.ends_at, 'status', l.status,
        'student', st.names, 'teacher', t.name, 'lesson_type', lt.name,
        'kind', lt.kind, 'audience', lt.audience,
        'group', st.is_group, 'student_count', st.n,
        'price', public.lesson_amount_per_student(l.id),
        'total', coalesce(f.gross_amount, lt.price * st.n),
        'location', loc.location_name,
        'paid_amount', case when st.is_group then nullif(st.paid_sum, 0) else st.first_paid end,
        'paid_count', st.paid_n,
        'payment_method', case when st.is_group then null else st.first_method end,
        'paid_at', case when st.is_group then null else st.first_at end,
        'students', st.list) as x
      from public.lessons l
      join public.teachers t on t.school_id = l.school_id and t.id = l.teacher_id
      left join public.lesson_types lt on lt.school_id = l.school_id and lt.id = l.lesson_type_id
      left join public.school_locations loc on loc.school_id = l.school_id and loc.id = l.location_id
      left join public.lesson_financial_records f on f.school_id = l.school_id and f.lesson_id = l.id
      cross join lateral (
        select
          exists (select 1 from public.lesson_group_students g where g.lesson_id = l.id) as is_group,
          count(*)::integer as n,
          string_agg(s.name, ', ' order by p.o) as names,
          count(r.amount)::integer as paid_n,
          coalesce(sum(r.amount), 0) as paid_sum,
          (array_agg(r.amount order by p.o))[1] as first_paid,
          (array_agg(r.payment_method order by p.o))[1] as first_method,
          (array_agg(r.received_at order by p.o))[1] as first_at,
          jsonb_agg(jsonb_build_object('student_id', s.id, 'name', s.name,
                                       'paid_amount', r.amount, 'payment_method', r.payment_method,
                                       'paid_at', r.received_at) order by p.o) as list
        from (
          select g.student_id, g.position::integer as o from public.lesson_group_students g where g.lesson_id = l.id
          union all
          select l.student_id, 1
          where not exists (select 1 from public.lesson_group_students g where g.lesson_id = l.id)
        ) p
        join public.students s on s.school_id = l.school_id and s.id = p.student_id
        left join lateral (
          select r.amount, r.payment_method, r.received_at from public.lesson_receipts r
          where r.school_id = l.school_id and r.lesson_id = l.id
            and coalesce(r.student_id, l.student_id) = p.student_id
            and not exists (select 1 from public.lesson_receipt_voids v
                            where v.school_id = r.school_id and v.lesson_receipt_id = r.id)
          limit 1) r on true
      ) st
      where l.school_id = v_school and l.student_package_id is null
      order by l.starts_at desc
      limit greatest(1, least(coalesce(p_limit, 100), 500))
    ) q
  ), '[]'::jsonb);
end;
$$;

-- ------------------------------------------------------------ resumo e remoção do aluno
create or replace function public.student_summary(p_student_id uuid)
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select jsonb_build_object(
    'id', s.id,
    'name', s.name,
    'phone', s.phone,
    'kind', case when exists (select 1 from public.student_packages p where p.student_id = s.id)
                   or exists (select 1 from public.student_accounts a where a.student_id = s.id and a.active)
                 then 'fixo' else 'avulso' end,
    'lessons_done', (select count(*) from public.lessons l
                     where l.id in (select public.student_lesson_ids(s.id)) and l.status <> 'cancelled' and l.starts_at <= now()),
    'lessons_upcoming', (select count(*) from public.lessons l
                         where l.id in (select public.student_lesson_ids(s.id)) and l.status = 'scheduled' and l.starts_at > now()),
    'last_lesson_at', (select max(l.starts_at) from public.lessons l
                       where l.id in (select public.student_lesson_ids(s.id)) and l.status <> 'cancelled' and l.starts_at <= now()),
    'has_app', exists (select 1 from public.student_accounts a where a.student_id = s.id and a.active),
    'active_packages', (select count(*) from public.student_packages p
                        where p.student_id = s.id and p.status = 'active'),
    'can_delete', not exists (select 1 from public.lessons l where l.student_id = s.id)
              and not exists (select 1 from public.lesson_group_students g where g.student_id = s.id)
              and not exists (select 1 from public.lesson_receipts r where r.student_id = s.id)
              and not exists (select 1 from public.student_packages p where p.student_id = s.id)
              and not exists (select 1 from public.booking_requests b where b.student_id = s.id)
              and not exists (select 1 from public.student_accounts a where a.student_id = s.id),
    'removed', s.removed_at is not null
  )
  from public.students s
  where s.id = p_student_id;
$$;

create or replace function public.remove_student(p_student_id uuid)
returns jsonb
language plpgsql security definer set search_path = ''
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
  where l.school_id = v_school and l.status = 'scheduled' and l.starts_at > now()
    and l.id in (select public.student_lesson_ids(p_student_id));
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

-- ------------------------------------------------------------ painel do proprietário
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

-- ------------------------------------------------------------ permissões
revoke all on function public.lesson_payers(uuid) from public, anon, authenticated;
revoke all on function public.lesson_student_count(uuid) from public, anon, authenticated;
revoke all on function public.student_lesson_ids(uuid) from public, anon, authenticated;
revoke all on function public.lesson_amount_per_student(uuid) from public, anon, authenticated;
revoke all on function public.is_linked_group_member(uuid) from public, anon;
grant execute on function public.is_linked_group_member(uuid) to authenticated;

revoke all on function public.create_private_lesson(uuid, text, uuid, uuid, uuid, timestamptz, boolean, text, text, text, integer, jsonb) from public, anon;
revoke all on function public.record_lesson_payment(uuid, text, text, integer, uuid) from public, anon;
revoke all on function public.void_lesson_payment(uuid, text, uuid) from public, anon;
grant execute on function public.create_private_lesson(uuid, text, uuid, uuid, uuid, timestamptz, boolean, text, text, text, integer, jsonb) to authenticated;
grant execute on function public.record_lesson_payment(uuid, text, text, integer, uuid) to authenticated;
grant execute on function public.void_lesson_payment(uuid, text, uuid) to authenticated;
