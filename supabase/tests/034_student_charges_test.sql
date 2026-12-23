-- Testes da 034 (cobranças dos alunos). Desfeito no fim (KWT34).
create temp table if not exists kwmt_t034 (ordem serial, caso text, esperado text, obtido text, status text);
truncate kwmt_t034;
do $t$
declare
  sfx text := substr(md5(random()::text), 1, 8);
  u_o uuid := gen_random_uuid(); u_o2 uuid := gen_random_uuid(); u_t uuid := gen_random_uuid();
  s1 uuid; loc uuid; ta uuid; v jsonb; d jsonb; g text; res text[] := '{}';
  lt_av uuid; lt_gr uuid; st_ana uuid; st_bia uuid; st_caio uuid; st_pk uuid;
  l1 uuid; l2 uuid; l3 uuid; lfut uuid; lcanc uuid; lgr uuid; pk uuid;
  as_o text; as_o2 text; as_t text;
  past timestamptz := date_trunc('hour', now()) - interval '3 days';
begin
  begin
    insert into auth.users (instance_id, id, aud, role, email, raw_user_meta_data, raw_app_meta_data, created_at, updated_at, email_confirmed_at)
    select '00000000-0000-0000-0000-000000000000', x.id, 'authenticated', 'authenticated', x.e, '{}'::jsonb, '{"provider":"email","providers":["email"]}'::jsonb, now(), now(), now()
    from (values (u_o, 'ch.o.' || sfx || '@example.com'), (u_o2, 'ch.o2.' || sfx || '@example.com'), (u_t, 'ch.t.' || sfx || '@example.com')) x(id, e);
    as_o := json_build_object('sub', u_o, 'role', 'authenticated')::text; as_o2 := json_build_object('sub', u_o2, 'role', 'authenticated')::text;
    as_t := json_build_object('sub', u_t, 'role', 'authenticated')::text;
    perform set_config('role', 'authenticated', true);
    perform set_config('request.jwt.claims', as_o, true);
    s1 := public.create_school('[TESTE-CLAUDE] 034', 'surf_school');
    insert into public.school_locations (school_id, location_name, city, state, is_primary) values (s1, 'Praia', 'Floripa', 'SC', true) returning id into loc;
    ta := (public.create_school_teacher('Prof Cobra', 'fixed_amount', 70) ->> 'teacher_id')::uuid;
    v := public.set_lesson_prices('[{"kind":"avulsa","audience":"adulto","price":200,"duration_minutes":60},{"kind":"pacote","audience":"adulto","price":100},{"kind":"grupo","audience":"adulto","price":90}]'::jsonb);
    select (e->>'lesson_type_id')::uuid into lt_av from jsonb_array_elements(v) e where e->>'kind'='avulsa';
    select (e->>'lesson_type_id')::uuid into lt_gr from jsonb_array_elements(v) e where e->>'kind'='grupo';

    -- Ana: 2 aulas dadas sem pagar, 1 dada e paga, 1 marcada (futura), 1 cancelada
    v := public.create_private_lesson(null, 'Ana Deve', ta, lt_av, loc, past, false, null, '(48) 99999-1111');
    l1 := (v->>'lesson_id')::uuid; st_ana := (v->>'student_id')::uuid;
    l2 := (public.create_private_lesson(st_ana, null, ta, lt_av, loc, past + interval '1 day', false, null) ->> 'lesson_id')::uuid;
    l3 := (public.create_private_lesson(st_ana, null, ta, lt_av, loc, past + interval '2 hours', true, 'pix') ->> 'lesson_id')::uuid;
    lfut := (public.create_private_lesson(st_ana, null, ta, lt_av, loc, now() + interval '5 days', false, null) ->> 'lesson_id')::uuid;
    lcanc := (public.create_private_lesson(st_ana, null, ta, lt_av, loc, now() + interval '6 days', false, null) ->> 'lesson_id')::uuid;
    perform public.cancel_lesson(lcanc);
    perform public.confirm_lesson_attendance(l1); perform public.confirm_lesson_attendance(l2); perform public.confirm_lesson_attendance(l3);
    -- Bia e Caio: aula em grupo dada; Bia pagou, Caio não
    v := public.create_private_lesson(null, 'Bia Grupo', ta, lt_gr, loc, past + interval '4 hours', false, null, null, 'direct', 1,
                                      '[{"name":"Caio Grupo"}]'::jsonb);
    lgr := (v->>'lesson_id')::uuid; st_bia := (v->>'student_id')::uuid;
    select s.id into st_caio from public.students s where s.school_id = s1 and s.name = 'Caio Grupo';
    perform public.confirm_lesson_attendance(lgr);
    perform public.record_lesson_payment(lgr, 'pix', 'direct', 1, st_bia);
    -- Pedro: pacote de 4 x 100 sem pagar e um pacote pago (não deve aparecer)
    v := public.create_student_package('Pedro Pacote', 100, 4, false, null, current_date);
    st_pk := (v->>'student_id')::uuid; pk := (v->>'student_package_id')::uuid;
    perform public.create_student_package('Quem Pagou', 100, 2, true, 'pix', current_date);

    d := public.list_student_debts();
    res := res || array['C1 lista só quem deve (Ana, Caio, Pedro)', 'Ana Deve,Caio Grupo,Pedro Pacote',
      (select string_agg(x->>'name', ',' order by x->>'name') from jsonb_array_elements(d) x)];
    v := (select x from jsonb_array_elements(d) x where x->>'name' = 'Ana Deve');
    res := res || array['C2 Ana: R$ 400 de 2 aulas dadas + R$ 200 marcada; celular junto', '400.00|200.00|400.00|5548999991111',
      (v->>'done_total')::numeric(10,2)::text || '|' || (v->>'scheduled_total')::numeric(10,2)::text || '|' || (v->>'total')::numeric(10,2)::text || '|' || coalesce(v->>'phone', '')];
    res := res || array['C3 Ana: não entra a paga nem a cancelada', '3|false|false',
      jsonb_array_length(v->'lessons')::text || '|' ||
      (exists (select 1 from jsonb_array_elements(v->'lessons') x where (x->>'lesson_id')::uuid = l3))::text || '|' ||
      (exists (select 1 from jsonb_array_elements(v->'lessons') x where (x->>'lesson_id')::uuid = lcanc))::text];
    v := (select x from jsonb_array_elements(d) x where x->>'name' = 'Caio Grupo');
    res := res || array['C4 aula em grupo: só o Caio deve a parte dele', '90.00|true', (v->>'total')::numeric(10,2)::text || '|' || (v->'lessons'->0->>'group')];
    v := (select x from jsonb_array_elements(d) x where x->>'name' = 'Pedro Pacote');
    res := res || array['C5 pacote em aberto aparece com o saldo', '400.00|400.00|1', (v->>'package_total')::numeric(10,2)::text || '|' || (v->>'total')::numeric(10,2)::text || '|' || jsonb_array_length(v->'packages')];
    res := res || array['C6 ordenado por quem deve mais', 'Ana Deve', (d->0->>'name')];

    -- cobrança registrada
    v := public.log_student_charge(st_ana, 400, 2, 'whatsapp');
    v := (select x from jsonb_array_elements(public.list_student_debts()) x where x->>'name' = 'Ana Deve');
    res := res || array['C7 cobrança fica registrada (data e quantidade)', 'true|1', ((v->>'last_charge_at') is not null)::text || '|' || (v->>'charges')];
    begin perform public.log_student_charge(st_ana, 0); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Valor da cobrança%' then 'recusou' else sqlerrm end; end;
    res := res || array['C8 cobrança sem valor é recusada', 'recusou', g];

    -- receber várias aulas de uma vez
    v := public.record_student_payment(st_ana, array[l1, l2], 'pix');
    res := res || array['C9 recebe as 2 aulas de uma vez', '2|400.00', (v->>'lessons') || '|' || (v->>'amount')::numeric(10,2)::text];
    v := (select x from jsonb_array_elements(public.list_student_debts()) x where x->>'name' = 'Ana Deve');
    res := res || array['C10 depois de receber, Ana só tem a marcada', '0.00|200.00|1',
      (v->>'done_total')::numeric(10,2)::text || '|' || (v->>'scheduled_total')::numeric(10,2)::text || '|' || jsonb_array_length(v->'lessons')];
    begin perform public.record_student_payment(st_ana, array[l1], 'pix'); g := 'aceitou';
    exception when others then g := case when sqlerrm like '%já tem pagamento%' then 'recusou' else sqlerrm end; end;
    res := res || array['C11 não deixa pagar a mesma aula duas vezes', 'recusou', g];
    begin perform public.record_student_payment(st_caio, array[lfut], 'pix'); g := 'aceitou';
    exception when others then g := case when sqlerrm like '%não é deste aluno%' then 'recusou' else sqlerrm end; end;
    res := res || array['C12 não deixa pagar aula de outro aluno', 'recusou', g];
    begin perform public.record_student_payment(st_ana, array[lcanc], 'pix'); g := 'aceitou';
    exception when others then g := case when sqlerrm like '%não pode ser cobrada%' then 'recusou' else sqlerrm end; end;
    res := res || array['C13 aula cancelada não é cobrada', 'recusou', g];
    v := public.record_student_payment(st_caio, array[lgr], 'cash');
    res := res || array['C14 Caio paga a parte dele da turma e sai da lista', '1|90.00|false', (v->>'lessons') || '|' || (v->>'amount')::numeric(10,2)::text || '|' ||
      (exists (select 1 from jsonb_array_elements(public.list_student_debts()) x where x->>'name' = 'Caio Grupo'))::text];
    -- pacote: pagamento pelo caminho de sempre tira da lista
    perform public.record_package_payment(pk, 400, 'pix');
    res := res || array['C15 pacote pago sai da lista', 'false',
      (exists (select 1 from jsonb_array_elements(public.list_student_debts()) x where x->>'name' = 'Pedro Pacote'))::text];
    v := (select x from jsonb_array_elements(public.list_student_debts()) x where x->>'name' = 'Ana Deve');
    res := res || array['C16 aluno só com aula marcada continua na lista (total devido 0)', '0.00|200.00',
      (v->>'total')::numeric(10,2)::text || '|' || (v->>'scheduled_total')::numeric(10,2)::text];

    -- quem não pode
    perform set_config('request.jwt.claims', as_o2, true);
    perform public.create_school('[TESTE-CLAUDE] 034 outra', 'surf_school');
    res := res || array['C17 dono de outra escola não vê as dívidas desta', '0', jsonb_array_length(public.list_student_debts())::text];
    begin perform public.record_student_payment(st_ana, array[lfut], 'pix'); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Aluno não encontrado%' then 'recusou' else sqlerrm end; end;
    res := res || array['C18 nem recebe por ela', 'recusou', g];
    begin perform public.log_student_charge(st_ana, 10); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Aluno não encontrado%' then 'recusou' else sqlerrm end; end;
    res := res || array['C19 nem registra cobrança', 'recusou', g];
    perform set_config('request.jwt.claims', as_t, true);
    begin perform public.list_student_debts(); g := 'aceitou';
    exception when others then g := 'recusou'; end;
    res := res || array['C20 quem não é dono não vê', 'recusou', g];
    perform set_config('role', 'anon', true);
    begin perform public.list_student_debts(); g := 'aceitou';
    exception when insufficient_privilege then g := 'sem permissão'; when others then g := sqlerrm; end;
    res := res || array['C21 visitante sem conta não chama', 'sem permissão', g];
    perform set_config('role', 'none', true);
    raise exception 'KWT34';
  exception when raise_exception then if sqlerrm <> 'KWT34' then raise; end if;
  end;
  perform set_config('role', 'none', true); perform set_config('request.jwt.claims', '', true);
  for i in 1 .. array_length(res, 1) / 3 loop
    insert into kwmt_t034 (caso, esperado, obtido, status)
    values (res[i*3-2], res[i*3-1], res[i*3], case when res[i*3] is not distinct from res[i*3-1] then 'PASSOU' else 'FALHOU' end);
  end loop;
  insert into kwmt_t034 (caso, esperado, obtido, status)
  select 'FIM nada sobrou (contas|escolas)', '0|0',
         (select count(*) from auth.users where email like '%.' || sfx || '@example.com')::text || '|' ||
         (select count(*) from public.schools where name like '[TESTE-CLAUDE] 034%')::text, null;
  update kwmt_t034 set status = case when obtido = '0|0' then 'PASSOU' else 'FALHOU' end where status is null;
end $t$;
select status, caso, esperado, obtido from kwmt_t034 order by ordem;
