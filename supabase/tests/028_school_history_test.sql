-- Testes da 028 (aba Histórico). Tudo dentro de um bloco que termina com erro de propósito (KWT28):
-- nada fica gravado. Os resultados vão para a tabela temporária kwmt_t028.
create temp table if not exists kwmt_t028 (ordem serial, caso text, esperado text, obtido text, status text);
truncate kwmt_t028;
do $t$
declare
  sfx text := substr(md5(random()::text), 1, 8);
  u_o uuid := gen_random_uuid(); u_o2 uuid := gen_random_uuid(); u_p uuid := gen_random_uuid();
  s1 uuid; s2 uuid; loc uuid; ta uuid; lt60 uuid; ltg uuid; l1 uuid; l2 uuid; l3 uuid; l4 uuid; lg uuid; eq uuid;
  v jsonb; h jsonb; g text; mon date;
  res text[] := '{}';
  as_o text; as_o2 text; as_p text;
begin
  begin
    insert into auth.users (instance_id, id, aud, role, email, raw_user_meta_data, raw_app_meta_data, created_at, updated_at, email_confirmed_at)
    select '00000000-0000-0000-0000-000000000000', x.id, 'authenticated', 'authenticated', x.e, '{}'::jsonb,
           '{"provider":"email","providers":["email"]}'::jsonb, now(), now(), now()
    from (values (u_o, 'his.o.' || sfx || '@example.com'), (u_o2, 'his.o2.' || sfx || '@example.com'), (u_p, 'his.p.' || sfx || '@example.com')) x(id, e);
    as_o := json_build_object('sub', u_o, 'email', 'his.o.' || sfx || '@example.com', 'role', 'authenticated')::text;
    as_o2 := json_build_object('sub', u_o2, 'email', 'his.o2.' || sfx || '@example.com', 'role', 'authenticated')::text;
    as_p := json_build_object('sub', u_p, 'email', 'his.p.' || sfx || '@example.com', 'role', 'authenticated')::text;
    mon := date_trunc('month', ((now() - interval '40 hours') at time zone 'America/Sao_Paulo')::date)::date;

    perform set_config('role', 'authenticated', true);
    perform set_config('request.jwt.claims', as_o, true);
    s1 := public.create_school('[TESTE-CLAUDE] 028', 'surf_school');
    insert into public.school_locations (school_id, location_name, city, state, is_primary) values (s1, 'Praia', 'Floripa', 'SC', true) returning id into loc;
    ta := (public.create_school_teacher('Prof H', 'fixed_amount', 70) ->> 'teacher_id')::uuid;
    perform public.set_teacher_rates(ta, '[{"kind":"avulsa","payout_type":"fixed_amount","payout_value":70},{"kind":"grupo","payout_type":"fixed_amount","payout_value":90}]'::jsonb);
    v := public.set_lesson_prices('[{"kind":"avulsa","audience":"adulto","price":200,"duration_minutes":60},{"kind":"grupo","audience":"adulto","price":150,"duration_minutes":60}]'::jsonb);
    select (e->>'lesson_type_id')::uuid into lt60 from jsonb_array_elements(v) e where e->>'kind'='avulsa' and e->>'audience'='adulto';
    select (e->>'lesson_type_id')::uuid into ltg from jsonb_array_elements(v) e where e->>'kind'='grupo' and e->>'audience'='adulto';

    -- l1: avulsa paga no Pix e realizada; professor pago
    l1 := (public.create_private_lesson(null, 'Ana Hist', ta, lt60, loc, now() - interval '40 hours', true, 'pix', null) ->> 'lesson_id')::uuid;
    perform public.confirm_lesson_attendance(l1);
    perform public.set_lesson_payout_paid(l1, true);
    -- l2: avulsa realizada sem pagamento
    l2 := (public.create_private_lesson(null, 'Bia Hist', ta, lt60, loc, now() - interval '38 hours', false, null, null) ->> 'lesson_id')::uuid;
    perform public.confirm_lesson_attendance(l2);
    -- l3: paga e depois estornada, continua agendada (não é aula feita)
    l3 := (public.create_private_lesson(null, 'Caio Hist', ta, lt60, loc, now() + interval '30 days', true, 'cash', null) ->> 'lesson_id')::uuid;
    perform public.void_lesson_payment(l3, 'Pagou errado');
    -- l4: cancelada (não aparece)
    l4 := (public.create_private_lesson(null, 'Dani Hist', ta, lt60, loc, now() - interval '36 hours', false, null, null) ->> 'lesson_id')::uuid;
    perform public.cancel_lesson(l4);
    -- lg: turma de 2, realizada, só o 1º pagou
    lg := (public.create_private_lesson(null, 'Edu Turma', ta, ltg, loc, now() - interval '34 hours', false, null, null, 'direct', 1, '[{"name":"Fe Turma"}]'::jsonb) ->> 'lesson_id')::uuid;
    perform public.confirm_lesson_attendance(lg);
    perform public.record_lesson_payment(lg, 'pix', 'direct', 1, (select id from public.students where school_id = s1 and name = 'Edu Turma'));
    -- pacote pago
    perform public.create_student_package('Gil Pacote', 100, 1, true, 'pix', current_date);

    -- aluguel pago e despesa (gravados direto, como o app faria)
    perform set_config('role', 'none', true);
    insert into public.equipment (school_id, name) values (s1, 'SUP') returning id into eq;
    insert into public.rentals (school_id, equipment_id, customer_name, starts_at, due_at, returned_at, status, total_amount, paid, paid_at, payment_method)
    values (s1, eq, 'Turista Hist', now() - interval '5 hours', now() - interval '4 hours', now() - interval '4 hours', 'returned', 80, true, now(), 'pix');
    insert into public.rentals (school_id, equipment_id, customer_name, starts_at, due_at, status, total_amount, paid, paid_at, payment_method)
    values (s1, eq, 'Cancelado Hist', now() - interval '3 hours', now() - interval '2 hours', 'cancelled', 999, true, now(), 'pix');
    insert into public.school_expenses (school_id, description, amount, expense_date)
    values (s1, 'Parafina', 50, (now() at time zone 'America/Sao_Paulo')::date);
    perform set_config('role', 'authenticated', true);

    h := public.get_school_history(null);
    -- H1 totais do mês: 200 (Ana) + 150 (Edu, preço da turma é por aluno) + 100 (pacote) + 80 (aluguel); estorno e cancelado fora
    res := res || array['H1 recebido no mês ignora estorno e aluguel cancelado',
                        '530.00', (h->'totals'->>'received')::numeric(10,2)::text];
    -- H1b bate com o painel (Início/Financeiro) do mesmo mês
    res := res || array['H1b recebido bate com o painel do mês',
                        (public.get_owner_dashboard(null)->>'received_month')::numeric(10,2)::text, (h->'totals'->>'received')::numeric(10,2)::text];
    res := res || array['H2 professores pagos e despesas',
                        '70.00|50.00', (h->'totals'->>'teachers_paid')::numeric(10,2)::text || '|' || (h->'totals'->>'expenses')::numeric(10,2)::text];
    g := (select string_agg(e->>'type', ',' order by e->>'type') from jsonb_array_elements(h->'payments') e);
    res := res || array['H3 tipos de pagamento listados (estornado aparece marcado)',
                        'aluguel,aula,aula,aula,despesa,pacote,professor', g];
    g := (select (e->>'voided') || '|' || (e->>'void_reason') || '|' || (e->>'person') from jsonb_array_elements(h->'payments') e where (e->>'voided')::boolean);
    res := res || array['H4 estorno vem com motivo e aluno', 'true|Pagou errado|Caio Hist', g];
    g := (select (e->>'amount')::numeric(10,2)::text || '|' || (e->>'person') || '|' || (e->>'detail') from jsonb_array_elements(h->'payments') e where e->>'type' = 'professor');
    res := res || array['H5 pagamento ao professor sai negativo e agrupado', '-70.00|Prof H|Pagamento ao professor · 1 aula', g];

    -- aulas feitas
    res := res || array['H6 aulas feitas: só realizadas do mês (sem cancelada e sem agendada)',
                        '3', h->'totals'->>'lessons_done'];
    res := res || array['H7 contagem por tipo', '{"grupo": 1, "avulsa": 2}', (h->'totals'->'lessons_by_kind')::text];
    g := (select (x->>'amount')::numeric(10,2)::text || '|' || (x->>'teacher_amount')::numeric(10,2)::text || '|' || (x->>'teacher_paid') || '|' || (x->>'paid_count') || '/' || (x->>'payers') || '|' || (x->'students')::text
          from jsonb_array_elements(h->'lessons') x where (x->>'id')::uuid = l1);
    res := res || array['H8 aula paga: valor, professor pago, 1/1 pagou', '200.00|70.00|true|1/1|["Ana Hist"]', g];
    g := (select (x->>'paid_count') || '/' || (x->>'payers') || '|' || (x->>'teacher_paid') from jsonb_array_elements(h->'lessons') x where (x->>'id')::uuid = l2);
    res := res || array['H9 aula sem pagamento: 0/1 e professor a pagar', '0/1|false', g];
    g := (select (x->>'paid_count') || '/' || (x->>'payers') || '|' || (x->'students')::text || '|' || (x->>'kind') from jsonb_array_elements(h->'lessons') x where (x->>'id')::uuid = lg);
    res := res || array['H10 turma: nomes dos 2 alunos e 1/2 pagaram', '1/2|["Edu Turma", "Fe Turma"]|grupo', g];

    -- outro mês fica vazio
    h := public.get_school_history((mon - interval '6 months')::date);
    res := res || array['H11 mês sem movimento volta vazio',
                        '0|0|0.00', jsonb_array_length(h->'payments') || '|' || jsonb_array_length(h->'lessons') || '|' || (h->'totals'->>'received')::numeric(10,2)::text];

    -- isolamento: outro dono não vê nada da escola 1
    perform set_config('request.jwt.claims', as_o2, true);
    s2 := public.create_school('[TESTE-CLAUDE] 028b', 'surf_school');
    h := public.get_school_history(null);
    res := res || array['H12 outra escola não vê os dados', '0|0', jsonb_array_length(h->'payments') || '|' || jsonb_array_length(h->'lessons')];

    -- sem escola: recusa
    perform set_config('request.jwt.claims', as_p, true);
    begin perform public.get_school_history(null); g := 'aceitou'; exception when others then g := case when sqlerrm like '%proprietária%' then 'recusou' else sqlerrm end; end;
    res := res || array['H13 quem não é dono não consegue ver', 'recusou', g];

    -- anônimo nem tem permissão de chamar
    perform set_config('role', 'anon', true);
    begin perform public.get_school_history(null); g := 'aceitou'; exception when insufficient_privilege then g := 'sem permissão'; when others then g := sqlerrm; end;
    res := res || array['H14 visitante sem conta não pode chamar', 'sem permissão', g];
    perform set_config('role', 'none', true);

    raise exception 'KWT28';
  exception when raise_exception then
    if sqlerrm <> 'KWT28' then raise; end if;
  end;
  perform set_config('role', 'none', true);
  perform set_config('request.jwt.claims', '', true);
  for i in 1 .. array_length(res, 1) / 3 loop
    insert into kwmt_t028 (caso, esperado, obtido, status)
    values (res[i*3-2], res[i*3-1], res[i*3], case when res[i*3] is not distinct from res[i*3-1] then 'PASSOU' else 'FALHOU' end);
  end loop;
  insert into kwmt_t028 (caso, esperado, obtido, status)
  select 'FIM nada sobrou (contas|escolas)', '0|0',
         (select count(*) from auth.users where email like '%.' || sfx || '@example.com')::text || '|' ||
         (select count(*) from public.schools where name like '[TESTE-CLAUDE] 028%')::text, null;
  update kwmt_t028 set status = case when obtido = '0|0' then 'PASSOU' else 'FALHOU' end where status is null;
end $t$;
select status, caso, esperado, obtido from kwmt_t028 order by ordem;
