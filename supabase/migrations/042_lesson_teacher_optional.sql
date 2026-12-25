-- 042_lesson_teacher_optional.sql
-- KWMT · Aula agendada com "Professor a definir".
--
-- O dono pode marcar a aula sem escolher o professor e decidir até a hora da aula.
--  1) lessons.teacher_id passa a aceitar vazio (null = a definir). Aula REALIZADA continua exigindo professor
--     (record_lesson_financials recusa com mensagem clara), então repasse e financeiro não mudam.
--  2) create_private_lesson, schedule_package_lessons e confirm_public_booking aceitam professor vazio.
--  3) set_lesson_teacher(aula, professor|null): escolher, trocar ou voltar para "a definir" numa aula agendada.
--     Ao escolher, o professor recebe o aviso "Aula marcada" (gatilho que já existe).
--  4) list_private_lessons mostra também as aulas sem professor (antes o join escondia).
--  5) booking_free_capacity: aula sem professor ocupa uma vaga do horário no agendamento online.
-- Conflito de horário: só vale para quem tem professor (null não colide). Lembretes do professor ignoram
-- aulas sem professor. O automático de "realizada" deixa essas aulas na lista com o motivo.
-- Sem DROP, sem CASCADE, sem apagar dados.

begin;

alter table public.lessons alter column teacher_id drop not null;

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

CREATE OR REPLACE FUNCTION public.schedule_package_lessons(p_package_id uuid, p_starts jsonb, p_teacher_id uuid, p_lesson_type_id uuid, p_location_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_school uuid := public.current_owner_school();
  v_pkg public.student_packages%rowtype;
  v_minutes integer;
  v_start timestamptz;
  v_id uuid;
  v_created jsonb := '[]'::jsonb;
  v_skipped jsonb := '[]'::jsonb;
  v_item jsonb;
begin
  select * into v_pkg from public.student_packages p where p.school_id = v_school and p.id = p_package_id;
  if not found then raise exception 'Pacote não encontrado nesta escola.'; end if;
  if v_pkg.status <> 'active' then raise exception 'Este pacote não está ativo. Ajuste ou renove o pacote antes de agendar.'; end if;
  if p_starts is null or jsonb_typeof(p_starts) <> 'array' or jsonb_array_length(p_starts) = 0 then
    raise exception 'Escolha pelo menos um horário.';
  end if;
  if jsonb_array_length(p_starts) > 60 then raise exception 'Agende no máximo 60 aulas por vez.'; end if;
  if p_teacher_id is not null and not exists (select 1 from public.teachers t where t.school_id = v_school and t.id = p_teacher_id and t.active) then  -- 042: null = a definir
    raise exception 'Escolha um professor ativo desta escola.';
  end if;
  select lt.duration_minutes into v_minutes from public.lesson_types lt
  where lt.school_id = v_school and lt.id = p_lesson_type_id and lt.active and coalesce(lt.kind, 'pacote') = 'pacote';
  if not found then raise exception 'Escolha uma aula de pacote ativa (Ajustes → Preços das aulas).'; end if;
  if not exists (select 1 from public.school_locations l where l.school_id = v_school and l.id = p_location_id and l.active) then
    raise exception 'Escolha um local de atendimento ativo.';
  end if;

  for v_item in select e from jsonb_array_elements(p_starts) e loop
    begin
      v_start := (v_item #>> '{}')::timestamptz;
    exception when others then
      v_skipped := v_skipped || jsonb_build_array(jsonb_build_object('starts_at', v_item #>> '{}', 'reason', 'Data inválida.'));
      continue;
    end;
    begin
      insert into public.lessons (school_id, student_id, teacher_id, student_package_id, lesson_type_id, location_id, starts_at, ends_at, status)
      values (v_school, v_pkg.student_id, p_teacher_id, v_pkg.id, p_lesson_type_id, p_location_id,
              v_start, v_start + make_interval(mins => v_minutes), 'scheduled')
      returning id into v_id;
      v_created := v_created || jsonb_build_array(jsonb_build_object('id', v_id, 'starts_at', v_start));
    exception when others then
      v_skipped := v_skipped || jsonb_build_array(jsonb_build_object('starts_at', v_start, 'reason', sqlerrm));
    end;
  end loop;

  return jsonb_build_object('created', v_created, 'skipped', v_skipped) || public.package_numbers(v_school, v_pkg.id);
end;
$function$;

CREATE OR REPLACE FUNCTION public.confirm_public_booking(p_booking_id uuid, p_teacher_id uuid, p_payment_method text DEFAULT 'pix'::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_school uuid := public.current_owner_school();
  b public.public_bookings%rowtype;
  c public.school_booking_settings%rowtype;
  v_location uuid;
  v_student uuid;
  v_lesson uuid;
  v_quote jsonb;
  v_note text;
  v_level text;
begin
  select * into b from public.public_bookings x where x.id = p_booking_id and x.school_id = v_school for update;
  if not found then raise exception 'Agendamento não encontrado nesta escola.'; end if;
  if b.status <> 'awaiting_payment' then raise exception 'Este agendamento já foi confirmado ou cancelado.'; end if;
  if b.starts_at <= now() then raise exception 'O horário deste agendamento já passou. Cancele e combine outro horário.'; end if;
  if p_payment_method is null or p_payment_method not in ('cash','pix','credit_card','debit_card','bank_transfer','other') then
    raise exception 'Informe a forma de pagamento.';
  end if;
  if p_teacher_id is not null and not exists (select 1 from public.teachers t where t.id = p_teacher_id and t.school_id = v_school and t.active) then  -- 042: null = a definir
    raise exception 'Escolha um professor ativo da escola.';
  end if;

  select * into c from public.school_booking_settings s where s.school_id = v_school;
  v_location := coalesce(c.location_id, (select l.id from public.school_locations l
                                         where l.school_id = v_school and l.active
                                         order by l.is_primary desc, l.created_at limit 1));
  if v_location is null then raise exception 'Cadastre um local de atendimento ativo.'; end if;

  v_student := public.resolve_owner_student(v_school, null, b.student_name, b.phone);

  insert into public.lessons (school_id, student_id, teacher_id, starts_at, ends_at, status, lesson_type_id, location_id)
  values (v_school, v_student, p_teacher_id, b.starts_at, b.ends_at, 'scheduled', b.lesson_type_id, v_location)
  returning id into v_lesson;

  v_quote := public.compute_payment_quote(b.price, public.school_fee_rate(v_school, 'direct', p_payment_method, 1));
  insert into public.lesson_receipts (school_id, lesson_id, student_id, amount, payment_method,
                                      payment_channel, installments, fee_rate, charged_amount, fee_amount)
  values (v_school, v_lesson, v_student, b.price, p_payment_method, 'direct', 1,
          (v_quote ->> 'rate')::numeric, (v_quote ->> 'charged')::numeric, (v_quote ->> 'fee')::numeric);

  v_level := case b.profile ->> 'level' when 'nunca' then 'nunca surfou' when 'poucas' then 'surfou poucas vezes'
                                         when 'em_pe' then 'já fica em pé' when 'sozinho' then 'surfa sozinho' end;
  v_note := 'Agendamento online ' || to_char(now() at time zone 'America/Sao_Paulo', 'DD/MM/YYYY') || ': ' ||
            coalesce(v_level, '-') || ', ' || coalesce(b.profile ->> 'weight_kg', '?') || ' kg, ' ||
            coalesce(b.profile ->> 'height_cm', '?') || ' cm, ' ||
            case when (b.profile ->> 'has_board')::boolean then 'tem prancha' else 'sem prancha' end ||
            case when b.contact_name is not null then '. Responsável: ' || b.contact_name else '' end ||
            case when b.email is not null then '. E-mail: ' || b.email else '' end;
  insert into public.student_private_details (student_id, school_id, notes)
  values (v_student, v_school, v_note)
  on conflict (student_id) do update
    set notes = left(coalesce(public.student_private_details.notes || E'\n', '') || excluded.notes, 4000);

  update public.public_bookings
  set status = 'confirmed', lesson_id = v_lesson, student_id = v_student, teacher_id = p_teacher_id,
      confirmed_at = now(), confirmed_by = auth.uid()
  where id = b.id;

  return jsonb_build_object('lesson_id', v_lesson, 'student_id', v_student, 'student', public.student_summary(v_student));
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
        'total', coalesce(f.gross_amount, lt.price * st.n),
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

-- 042: aula com professor "a definir" ocupa uma vaga do horário no agendamento online
create or replace function public.booking_free_capacity(p_school uuid, p_start timestamp with time zone, p_end timestamp with time zone, p_ignore_booking uuid default null::uuid)
returns integer
language sql
stable security definer
set search_path to ''
as $function$
  select (select count(*)::integer from public.teachers t
          where t.school_id = p_school and t.active = true
            and not exists (select 1 from public.lessons l
                            where l.teacher_id = t.id and l.status = 'scheduled'
                              and tstzrange(l.starts_at, l.ends_at, '[)') && tstzrange(p_start, p_end, '[)')))
       - (select count(*)::integer from public.public_bookings b
          where b.school_id = p_school and b.status = 'awaiting_payment' and b.expires_at > now()
            and b.id is distinct from p_ignore_booking
            and tstzrange(b.starts_at, b.ends_at, '[)') && tstzrange(p_start, p_end, '[)'))
       - (select count(*)::integer from public.lessons l
          where l.school_id = p_school and l.teacher_id is null and l.status = 'scheduled'
            and tstzrange(l.starts_at, l.ends_at, '[)') && tstzrange(p_start, p_end, '[)'))
$function$;

create or replace function public.set_lesson_teacher(p_lesson_id uuid, p_teacher_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_school uuid := public.current_owner_school();
  l public.lessons%rowtype;
  v_name text;
begin
  select * into l from public.lessons x where x.id = p_lesson_id and x.school_id = v_school for update;
  if not found then raise exception 'Aula não encontrada nesta escola.'; end if;
  if l.status <> 'scheduled' then
    raise exception 'Só dá para escolher o professor de aula agendada. Em aula realizada, use Editar.';
  end if;
  if p_teacher_id is not null then
    select t.name into v_name from public.teachers t where t.id = p_teacher_id and t.school_id = v_school and t.active;
    if not found then raise exception 'Escolha um professor ativo da escola.'; end if;
  end if;
  if l.teacher_id is not distinct from p_teacher_id then
    return jsonb_build_object('lesson_id', l.id, 'teacher_id', p_teacher_id, 'teacher', v_name, 'changed', false);
  end if;

  update public.lessons set teacher_id = p_teacher_id where id = l.id;
  update public.public_bookings b set teacher_id = p_teacher_id
   where b.school_id = v_school and b.lesson_id = l.id and b.teacher_id is distinct from p_teacher_id;

  insert into public.audit_logs(school_id, actor_id, action, entity_table, entity_id)
  values (v_school, auth.uid(), case when p_teacher_id is null then 'lesson_teacher_cleared' else 'lesson_teacher_set' end, 'lessons', l.id::text);

  return jsonb_build_object('lesson_id', l.id, 'teacher_id', p_teacher_id, 'teacher', v_name, 'changed', true);
end;
$function$;
revoke all on function public.set_lesson_teacher(uuid, uuid) from public, anon;
grant execute on function public.set_lesson_teacher(uuid, uuid) to authenticated;

commit;
