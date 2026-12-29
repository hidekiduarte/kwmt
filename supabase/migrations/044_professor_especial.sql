-- KWMT · 044 — Professor especial: preços próprios e "por que a aula é diferente"
-- O que faz:
--   1) Cada professor pode ser marcado como "especial" pelo proprietário, com preço próprio para as aulas
--      INDIVIDUAIS (avulsas) e uma lista de motivos ("por que a aula é diferente").
--      Preço em branco = vale o preço normal da escola. Pacotes e aulas em grupo continuam com o preço da escola.
--   2) Os cálculos passam a usar o preço do professor da aula: ao marcar, ao concluir (financeiro e repasse em %),
--      na estimativa do repasse, na lista de aulas e no agendamento do site (quem escolhe o professor especial vê o preço dele).
-- O que NÃO faz:
--   Não apaga nada. Não muda aulas já concluídas nem pagamentos já registrados.
--   Enquanto nenhum professor for marcado como especial, tudo funciona exatamente como antes.
-- Sem CASCADE em comandos.

-- ================================================================ 1) dados do professor especial
alter table public.teachers add column if not exists is_special boolean not null default false;
alter table public.teachers add column if not exists special_reasons jsonb not null default '[]'::jsonb;
do $c$ begin
  if not exists (select 1 from pg_constraint where conname = 'teachers_special_reasons_list') then
    alter table public.teachers add constraint teachers_special_reasons_list
      check (jsonb_typeof(special_reasons) = 'array' and jsonb_array_length(special_reasons) <= 8);
  end if;
end $c$;

create table if not exists public.teacher_lesson_prices (
  school_id uuid not null references public.schools(id) on delete cascade,
  teacher_id uuid not null,
  lesson_type_id uuid not null references public.lesson_types(id) on delete cascade,
  price numeric(10,2) not null check (price > 0 and price <= 100000),
  updated_at timestamptz not null default now(),
  primary key (teacher_id, lesson_type_id),
  foreign key (school_id, teacher_id) references public.teachers(school_id, id) on delete cascade
);
alter table public.teacher_lesson_prices enable row level security;
drop policy if exists "owner reads teacher lesson prices" on public.teacher_lesson_prices;
create policy "owner reads teacher lesson prices" on public.teacher_lesson_prices
  for select to authenticated using (public.is_school_owner(school_id));
revoke all on public.teacher_lesson_prices from anon, authenticated;
grant select on public.teacher_lesson_prices to authenticated;

-- preço de uma aula com um professor: o do professor especial (só aula individual) ou o da escola
create or replace function public.lesson_price(p_type uuid, p_teacher uuid)
returns numeric
language sql stable security definer set search_path = ''
as $$
  select coalesce(
    (select tp.price from public.teacher_lesson_prices tp
       join public.teachers t on t.id = tp.teacher_id and t.is_special
     where tp.lesson_type_id = lt.id and tp.teacher_id = p_teacher
       and coalesce(lt.kind, case lt.category when 'group' then 'grupo' else 'avulsa' end) = 'avulsa'),
    lt.price)
  from public.lesson_types lt where lt.id = p_type
$$;
revoke all on function public.lesson_price(uuid, uuid) from public, anon, authenticated;

-- ================================================================ 2) tela do proprietário
create or replace function public.get_teacher_special(p_teacher_id uuid)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  t public.teachers%rowtype;
begin
  select * into t from public.teachers x where x.id = p_teacher_id and x.school_id = v_school;
  if not found then raise exception 'Professor não encontrado nesta escola.'; end if;
  return jsonb_build_object(
    'teacher_id', t.id, 'name', t.name, 'is_special', t.is_special, 'reasons', t.special_reasons,
    'prices', coalesce((
      select jsonb_agg(jsonb_build_object('lesson_type_id', lt.id, 'audience', lt.audience,
               'duration_minutes', lt.duration_minutes, 'label', public.lesson_kind_label(lt.kind, lt.audience),
               'school_price', lt.price, 'price', tp.price)
             order by case lt.audience when 'adulto' then 1 else 2 end, lt.duration_minutes desc)
      from public.lesson_types lt
      left join public.teacher_lesson_prices tp on tp.lesson_type_id = lt.id and tp.teacher_id = t.id
      where lt.school_id = v_school and lt.kind = 'avulsa' and lt.active), '[]'::jsonb));
end;
$$;
revoke all on function public.get_teacher_special(uuid) from public, anon;
grant execute on function public.get_teacher_special(uuid) to authenticated;

-- p = {"is_special": true, "reasons": ["...", "..."], "prices": [{"lesson_type_id": "...", "price": 350}]}
-- preço vazio ou 0 = usa o preço normal da escola
create or replace function public.save_teacher_special(p_teacher_id uuid, p jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_reasons jsonb := '[]'::jsonb;
  r jsonb;
  v_type uuid;
  v_price numeric;
  v_txt text;
begin
  if v_school is null then raise exception 'Só o proprietário pode mudar isso.'; end if;
  if jsonb_typeof(p) is distinct from 'object' then raise exception 'Dados inválidos.'; end if;
  if not exists (select 1 from public.teachers t where t.id = p_teacher_id and t.school_id = v_school) then
    raise exception 'Professor não encontrado nesta escola.';
  end if;
  if p ? 'reasons' then
    if jsonb_typeof(p->'reasons') <> 'array' then raise exception 'Motivos inválidos.'; end if;
    for r in select * from jsonb_array_elements(p->'reasons') loop
      v_txt := btrim(r #>> '{}');
      if v_txt is null or v_txt = '' then continue; end if;
      if char_length(v_txt) > 160 then raise exception 'Cada motivo pode ter até 160 letras.'; end if;
      v_reasons := v_reasons || to_jsonb(v_txt);
    end loop;
    if jsonb_array_length(v_reasons) > 8 then raise exception 'Use no máximo 8 motivos.'; end if;
  end if;
  update public.teachers set
    is_special = coalesce((p->>'is_special')::boolean, is_special),
    special_reasons = case when p ? 'reasons' then v_reasons else special_reasons end
  where id = p_teacher_id and school_id = v_school;

  if p ? 'prices' then
    if jsonb_typeof(p->'prices') <> 'array' then raise exception 'Preços inválidos.'; end if;
    for r in select * from jsonb_array_elements(p->'prices') loop
      v_type := nullif(r->>'lesson_type_id', '')::uuid;
      v_price := nullif(replace(coalesce(r->>'price', ''), ',', '.'), '')::numeric;
      if not exists (select 1 from public.lesson_types lt where lt.id = v_type and lt.school_id = v_school and lt.kind = 'avulsa') then
        raise exception 'Preço especial só vale para aula individual desta escola.';
      end if;
      if v_price is null or v_price = 0 then
        delete from public.teacher_lesson_prices where teacher_id = p_teacher_id and lesson_type_id = v_type;
      else
        if v_price < 0 or v_price > 100000 then raise exception 'Preço inválido.'; end if;
        insert into public.teacher_lesson_prices (school_id, teacher_id, lesson_type_id, price)
        values (v_school, p_teacher_id, v_type, round(v_price, 2))
        on conflict (teacher_id, lesson_type_id) do update set price = excluded.price, updated_at = now();
      end if;
    end loop;
  end if;
  return public.get_teacher_special(p_teacher_id);
end;
$$;
revoke all on function public.save_teacher_special(uuid, jsonb) from public, anon;
grant execute on function public.save_teacher_special(uuid, jsonb) to authenticated;

-- ================================================================ 3) cálculos usam o preço do professor


CREATE OR REPLACE FUNCTION public.create_private_lesson(p_student_id uuid, p_student_name text, p_teacher_id uuid, p_lesson_type_id uuid, p_location_id uuid, p_starts_at timestamp with time zone, p_paid boolean DEFAULT false, p_payment_method text DEFAULT NULL::text, p_student_phone text DEFAULT NULL::text, p_payment_channel text DEFAULT 'direct'::text, p_installments integer DEFAULT 1, p_group_students jsonb DEFAULT '[]'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
  v_type.price := public.lesson_price(v_type.id, p_teacher_id);  -- 044: preço do professor especial
  if v_type.price <= 0 then raise exception 'Este tipo de aula não tem preço definido.'; end if;
  v_group := v_type.kind = 'grupo';

  if v_group then
    if jsonb_array_length(v_extras) < 1 or jsonb_array_length(v_extras) > 9 then
      raise exception 'A aula em grupo é de 2 a 10 alunos.';
    end if;
    if p_paid then
      raise exception 'Na aula em grupo, cada aluno paga a sua parte: registre os pagamentos no histórico.';
    end if;
  elsif jsonb_array_length(v_extras) > 0 then
    raise exception 'Só a aula em grupo pode ter mais de um aluno.';
  end if;

  -- 042: professor pode ficar "a definir" (null) até a hora da aula
  if p_teacher_id is not null and not exists (select 1 from public.teachers t where t.id = p_teacher_id and t.school_id = v_school and t.active = true) then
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
  -- 042: aula com professor "a definir" só vira realizada depois de escolher quem deu a aula
  if new.teacher_id is null then
    raise exception 'Escolha o professor da aula antes de marcar como realizada.';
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
    select public.lesson_price(lt.id, new.teacher_id), coalesce(lt.kind, case lt.category when 'group' then 'grupo' else 'avulsa' end)  -- 044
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

create or replace function public.lesson_amount_per_student(p_lesson_id uuid)
returns numeric
language sql stable security definer set search_path = ''
as $$
  select coalesce(round(f.gross_amount / public.lesson_student_count(l.id), 2), public.lesson_price(lt.id, l.teacher_id))
  from public.lessons l
  left join public.lesson_financial_records f on f.school_id = l.school_id and f.lesson_id = l.id
  left join public.lesson_types lt on lt.school_id = l.school_id and lt.id = l.lesson_type_id
  where l.id = p_lesson_id
$$;

CREATE OR REPLACE FUNCTION public.list_private_lessons(p_limit integer DEFAULT 100)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
        'total', coalesce(f.gross_amount, public.lesson_price(lt.id, l.teacher_id) * st.n),
        'location', loc.location_name,
        'paid_amount', case when st.is_group then nullif(st.paid_sum, 0) else st.first_paid end,
        'paid_count', st.paid_n,
        'payment_method', case when st.is_group then null else st.first_method end,
        'paid_at', case when st.is_group then null else st.first_at end,
        'students', st.list) as x
      from public.lessons l
      left join public.teachers t on t.school_id = l.school_id and t.id = l.teacher_id  -- 042: professor a definir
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
    select public.lesson_price(lt.id, v_lesson.teacher_id) * v_count into v_gross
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
        if v_type_id is distinct from l.lesson_type_id
           or public.lesson_price(v_type_id, v_teacher) is distinct from public.lesson_price(l.lesson_type_id, l.teacher_id) then  -- 044
          select public.lesson_price(lt.id, v_teacher) * case when v_kind = 'grupo' then greatest(public.lesson_student_count(l.id), 1) else 1 end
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

create or replace function public.create_public_booking(p_slug text, p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  c public.school_booking_settings%rowtype := public.booking_school_by_slug(p_slug);
  v_type public.lesson_types%rowtype;
  v_start timestamptz;
  v_end timestamptz;
  v_for text := coalesce(p ->> 'for_whom', 'self');
  v_name text := regexp_replace(trim(coalesce(p ->> 'student_name', '')), '\s+', ' ', 'g');
  v_contact text := nullif(regexp_replace(trim(coalesce(p ->> 'contact_name', '')), '\s+', ' ', 'g'), '');
  v_phone text;
  v_email text := nullif(lower(trim(coalesce(p ->> 'email', ''))), '');
  v_level text := p ->> 'level';
  v_weight numeric := nullif(p ->> 'weight_kg', '')::numeric;
  v_height numeric := nullif(p ->> 'height_cm', '')::numeric;
  v_board boolean := coalesce((p ->> 'has_board')::boolean, false);
  v_code text;
  v_id uuid;
  v_expires timestamptz;
  v_teacher uuid := nullif(p ->> 'teacher_id', '')::uuid;
begin
  if jsonb_typeof(p) <> 'object' then raise exception 'Dados do agendamento inválidos.'; end if;
  if coalesce((p ->> 'privacy_ok')::boolean, false) is not true then
    raise exception 'Para agendar, aceite a política de privacidade.';
  end if;
  -- uma reserva por vez por escola: evita dois alunos no mesmo último horário
  perform pg_advisory_xact_lock(hashtextextended('kwmt_booking:' || c.school_id::text, 0));

  select * into v_type from public.lesson_types lt
  where lt.id = nullif(p ->> 'lesson_type_id', '')::uuid and lt.school_id = c.school_id
    and lt.kind = 'avulsa' and lt.active = true and lt.price > 0;
  if not found then raise exception 'Escolha adulto ou criança.'; end if;

  if v_for not in ('self', 'other') then raise exception 'Diga para quem é a aula.'; end if;
  if length(v_name) < 2 or length(v_name) > 80 then raise exception 'Informe o nome de quem vai para a água.'; end if;
  if v_for = 'other' and (v_contact is null or length(v_contact) > 80) then raise exception 'Informe o seu nome (responsável pelo agendamento).'; end if;
  if v_level is null or v_level not in ('nunca', 'poucas', 'em_pe', 'sozinho') then raise exception 'Conte a experiência no surf.'; end if;
  if v_weight is null or v_weight < 10 or v_weight > 200 then raise exception 'Informe o peso em kg (entre 10 e 200).'; end if;
  if v_height is null or v_height < 80 or v_height > 230 then raise exception 'Informe a altura em cm (entre 80 e 230).'; end if;
  if v_email is not null and (length(v_email) > 120 or v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$') then raise exception 'E-mail inválido.'; end if;
  v_phone := public.normalize_student_phone(p ->> 'phone');
  if v_phone is null then raise exception 'Informe um WhatsApp para a escola falar com você.'; end if;

  begin
    v_start := (p ->> 'starts_at')::timestamptz;
  exception when others then raise exception 'Escolha um horário.';
  end;
  if v_start is null then raise exception 'Escolha um horário.'; end if;
  v_end := v_start + make_interval(mins => v_type.duration_minutes);
  if not exists (select 1 from public.booking_day_slots(c.school_id, (v_start at time zone 'America/Sao_Paulo')::date, v_type.duration_minutes) s
                 where s.starts_at = v_start) then
    raise exception 'Esse horário não está mais disponível. Escolha outro.';
  end if;

  if v_teacher is not null then
    if not public.booking_teacher_listed(c.school_id, v_teacher) then
      raise exception 'Este professor não está disponível para agendamento. Escolha outro.';
    end if;
    if not public.booking_teacher_free(c.school_id, v_teacher, v_start, v_end) then
      raise exception 'Esse horário não está mais disponível com este professor. Escolha outro.';
    end if;
  end if;

  if (select count(*) from public.public_bookings b
      where b.school_id = c.school_id and b.phone = v_phone
        and b.status = 'awaiting_payment' and b.expires_at > now()) >= 2 then
    raise exception 'Este WhatsApp já tem 2 agendamentos aguardando pagamento. Pague ou fale com a escola antes de marcar outro.';
  end if;
  if (select count(*) from public.public_bookings b
      where b.school_id = c.school_id and b.status = 'awaiting_payment' and b.expires_at > now()) >= 40 then
    raise exception 'A escola está com muitos agendamentos aguardando. Fale com a escola pelo WhatsApp.';
  end if;

  perform public.purge_old_public_bookings(c.school_id);

  v_code := upper(encode(extensions.gen_random_bytes(6), 'hex'));
  v_expires := least(now() + make_interval(hours => c.hold_hours), v_start);

  insert into public.public_bookings (school_id, token_hash, lesson_type_id, starts_at, ends_at, expires_at,
                                      for_whom, student_name, contact_name, phone, email, profile, price, teacher_id)
  values (c.school_id, encode(extensions.digest(v_code, 'sha256'), 'hex'), v_type.id, v_start, v_end, v_expires,
          v_for, v_name, case when v_for = 'other' then v_contact end, v_phone, v_email,
          jsonb_build_object('level', v_level, 'weight_kg', v_weight, 'height_cm', v_height,
                             'has_board', v_board, 'audience', v_type.audience,
                             'privacy_consent_at', now(), 'policy_consent_at', now()),
          public.lesson_price(v_type.id, v_teacher), v_teacher)  -- 044
  returning id into v_id;

  return jsonb_build_object('code', v_code) || public.public_booking_status(v_code);
end;
$function$;

create or replace function public.public_booking_page(p_slug text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  c public.school_booking_settings%rowtype := public.booking_school_by_slug(p_slug);
  v_school public.schools%rowtype;
begin
  select * into v_school from public.schools s where s.id = c.school_id;
  return jsonb_build_object(
    'slug', c.slug,
    'school', coalesce(nullif(v_school.brand_name, ''), v_school.name),
    'logo_url', v_school.logo_url,
    'region', coalesce(c.region_label, nullif(concat_ws(' · ', v_school.city, v_school.state), '')),
    'open_time', to_char(c.open_time, 'HH24:MI'), 'close_time', to_char(c.close_time, 'HH24:MI'),
    'weekdays', to_jsonb(c.weekdays),
    'max_days_ahead', c.max_days_ahead, 'min_notice_hours', c.min_notice_hours, 'hold_hours', c.hold_hours,
    'has_whatsapp', c.whatsapp is not null,
    'policy', coalesce(c.policy_text, public.booking_default_policy()),
    'prices', coalesce((
      select jsonb_agg(jsonb_build_object('lesson_type_id', lt.id, 'audience', lt.audience,
                                          'price', lt.price, 'duration_minutes', lt.duration_minutes)
                       order by case lt.audience when 'adulto' then 1 else 2 end)
      from public.lesson_types lt
      where lt.school_id = c.school_id and lt.kind = 'avulsa' and lt.active = true and lt.price > 0), '[]'::jsonb),
    -- professores para escolher: só os ativos marcados para aparecer na página
    'teachers', coalesce((
      select jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
          'id', t.id, 'name', t.name, 'role', tp.role, 'photo', tp.photo,
          'age', case when tp.birth_date is not null then date_part('year', age((now() at time zone 'America/Sao_Paulo')::date, tp.birth_date))::integer end,
          'surf_years', case when tp.surfing_since is not null then greatest(0, date_part('year', now() at time zone 'America/Sao_Paulo')::integer - tp.surfing_since) end,
          'bio', tp.bio, 'specialties', tp.specialties, 'instagram', tp.instagram,
           -- 044: professor especial (preço próprio e motivos)
           'special', case when t.is_special then true end,
           'reasons', case when t.is_special and jsonb_array_length(t.special_reasons) > 0 then t.special_reasons end,
           'prices', case when t.is_special then (
             select jsonb_object_agg(x.lesson_type_id, x.price) from public.teacher_lesson_prices x
             join public.lesson_types y on y.id = x.lesson_type_id and y.active and y.kind = 'avulsa'
             where x.teacher_id = t.id) end))
        order by tp.sort_order, lower(t.name))
      from public.teacher_profiles tp
      join public.teachers t on t.school_id = tp.school_id and t.id = tp.teacher_id
      where tp.school_id = c.school_id and tp.show_on_site and t.active), '[]'::jsonb));
end;
$function$;
