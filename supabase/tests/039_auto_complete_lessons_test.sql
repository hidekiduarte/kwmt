create temp table if not exists kwmt_t039 (ordem serial, caso text, esperado text, obtido text, status text);
truncate kwmt_t039;
do $t$
declare
  sfx text := substr(md5(random()::text), 1, 8);
  u_o uuid := gen_random_uuid(); u_o2 uuid := gen_random_uuid(); u_p uuid := gen_random_uuid();
  s1 uuid; s2 uuid; loc uuid; loc2 uuid; ta uuid; tb uuid; tz uuid; lt60 uuid; lt60b uuid;
  l1 uuid; l2 uuid; l3 uuid; l4 uuid; l5 uuid; l6 uuid; l7 uuid; l8 uuid; l9 uuid; st uuid; pk uuid;
  v jsonb; g text; code text; n integer;
  res text[] := '{}';
  as_o text; as_o2 text; as_p text;
begin
  begin
    insert into auth.users (instance_id, id, aud, role, email, raw_user_meta_data, raw_app_meta_data, created_at, updated_at, email_confirmed_at)
    select '00000000-0000-0000-0000-000000000000', x.id, 'authenticated', 'authenticated', x.e, '{}'::jsonb,
           '{"provider":"email","providers":["email"]}'::jsonb, now(), now(), now()
    from (values (u_o, 'ac.o.' || sfx || '@example.com'), (u_o2, 'ac.o2.' || sfx || '@example.com'), (u_p, 'ac.p.' || sfx || '@example.com')) x(id, e);
    as_o := json_build_object('sub', u_o, 'email', 'ac.o.' || sfx || '@example.com', 'role', 'authenticated')::text;
    as_o2 := json_build_object('sub', u_o2, 'email', 'ac.o2.' || sfx || '@example.com', 'role', 'authenticated')::text;
    as_p := json_build_object('sub', u_p, 'email', 'ac.p.' || sfx || '@example.com', 'role', 'authenticated')::text;
    perform set_config('role', 'authenticated', true);
    perform set_config('request.jwt.claims', as_o, true);
    s1 := public.create_school('[TESTE-CLAUDE] 039', 'surf_school');
    insert into public.school_locations (school_id, location_name, city, state, is_primary) values (s1, 'Praia', 'Ubatuba', 'SP', true) returning id into loc;
    ta := (public.create_school_teacher('Prof Com Valor', 'fixed_amount', 70) ->> 'teacher_id')::uuid;
    perform public.set_teacher_rates(ta, '[{"kind":"avulsa","payout_type":"fixed_amount","payout_value":70},{"kind":"pacote","payout_type":"fixed_amount","payout_value":40},{"kind":"grupo","payout_type":"fixed_amount","payout_value":90}]'::jsonb);
    tz := (public.create_school_teacher('Prof Sem Valor', 'fixed_amount', 70) ->> 'teacher_id')::uuid;
    v := public.set_lesson_prices('[{"kind":"avulsa","audience":"adulto","price":200,"duration_minutes":60}]'::jsonb);
    select (e->>'lesson_type_id')::uuid into lt60 from jsonb_array_elements(v) e where e->>'kind'='avulsa';

    -- aulas: 3 já passaram (uma com professor sem valor), 1 de pacote que passou, 1 futura
    l1 := (public.create_private_lesson(null, 'Aluno Um', ta, lt60, loc, now() - interval '5 hours', false, null, null) ->> 'lesson_id')::uuid;
    l2 := (public.create_private_lesson(null, 'Aluno Dois', ta, lt60, loc, now() - interval '28 hours', false, null, null) ->> 'lesson_id')::uuid;
    l3 := (public.create_private_lesson(null, 'Aluno Tres', tz, lt60, loc, now() - interval '7 hours', false, null, null) ->> 'lesson_id')::uuid;
    l4 := (public.create_private_lesson(null, 'Aluno Futuro', ta, lt60, loc, now() + interval '20 hours', false, null, null) ->> 'lesson_id')::uuid;
    v := public.create_student_package('Aluno Pacote', 100, 4, true, 'pix', current_date);
    st := (v->>'student_id')::uuid; pk := (v->>'student_package_id')::uuid;
    perform set_config('role', 'none', true);
    delete from public.teacher_kind_rates where teacher_id = tz;
    delete from public.teacher_payout_rules where teacher_id = tz;
    insert into public.lessons (school_id, student_id, teacher_id, starts_at, ends_at, status, lesson_type_id, student_package_id, location_id)
    values (s1, st, ta, now() - interval '30 hours', now() - interval '29 hours', 'scheduled', lt60, pk, loc) returning id into l5;
    perform set_config('role', 'authenticated', true);

    v := public.list_past_scheduled_lessons();
    g := jsonb_array_length(v) || '|' || (select string_agg(e->'students'->>0, ',' order by e->>'starts_at') from jsonb_array_elements(v) e) || '|' ||
         (select count(*) from jsonb_array_elements(v) e where e->>'kind' = 'pacote');
    res := res || array['A1 lista só as agendadas que já passaram (sem a futura)', '4|Aluno Pacote,Aluno Dois,Aluno Tres,Aluno Um|1', g];

    -- botão só para duas escolhidas
    v := public.complete_past_lessons(array[l1]);
    perform set_config('role', 'none', true);
    g := (v->>'done') || '|' || jsonb_array_length(v->'failed') || '|' || (select status from public.lessons where id = l1) || '|' ||
         (select teacher_payout_amount::text from public.lesson_financial_records where lesson_id = l1) || '|' || (select status from public.lessons where id = l2);
    perform set_config('role', 'authenticated', true);
    res := res || array['A2 botão com uma aula escolhida: só ela vira realizada, professor R$70', '1|0|completed|70.00|scheduled', g];

    -- botão "todas"
    v := public.complete_past_lessons();
    perform set_config('role', 'none', true);
    g := (v->>'done') || '|' || jsonb_array_length(v->'failed') || '|' || (v->'failed'->0->>'student') || '|' || (v->'failed'->0->>'reason') || '|' ||
         (select status from public.lessons where id = l2) || '|' || (select status from public.lessons where id = l5) || '|' ||
         (select lessons_used::text from public.student_packages where id = pk) || '|' || (select status from public.lessons where id = l4);
    perform set_config('role', 'authenticated', true);
    res := res || array['A3 todas: 2 viram realizadas (uma de pacote desconta 1), a do professor sem valor fica com o motivo, a futura não mexe',
                        '2|1|Aluno Tres|O professor não tem valor por aula definido (Ajustes → Equipe).|completed|completed|1|scheduled', g];

    -- ajuste
    v := public.get_lesson_auto_complete();
    res := res || array['A4 padrão: automático ligado, 2 horas', 'true|2', (v->>'auto_complete') || '|' || (v->>'hours')];
    begin perform public.set_lesson_auto_complete(true, 0); g := 'aceitou'; exception when others then g := 'recusou'; end;
    res := res || array['A5 horas fora de 1 a 48 são recusadas', 'recusou', g];

    -- automático: 1h atrás não, 3h atrás sim; escola com automático desligado não
    l6 := (public.create_private_lesson(null, 'Auto 1h', ta, lt60, loc, now() - interval '2 hours', false, null, null) ->> 'lesson_id')::uuid;     -- terminou há 1h
    l7 := (public.create_private_lesson(null, 'Auto 3h', ta, lt60, loc, now() - interval '4 hours', false, null, null) ->> 'lesson_id')::uuid;     -- terminou há 3h
    perform set_config('role', 'none', true);
    insert into public.lessons (school_id, student_id, teacher_id, starts_at, ends_at, status, lesson_type_id, location_id)
    select s1, (select student_id from public.lessons where id = l7), ta, now() - interval '90 days', now() - interval '90 days' + interval '1 hour', 'scheduled', lt60, loc
    returning id into l9;                                                                                                                         -- antiga (90 dias)
    perform set_config('role', 'authenticated', true);
    perform set_config('request.jwt.claims', as_o2, true);
    s2 := public.create_school('[TESTE-CLAUDE] 039 B', 'surf_school');
    insert into public.school_locations (school_id, location_name, city, state, is_primary) values (s2, 'Praia B', 'Ubatuba', 'SP', true) returning id into loc2;
    tb := (public.create_school_teacher('Prof B', 'fixed_amount', 50) ->> 'teacher_id')::uuid;
    v := public.set_lesson_prices('[{"kind":"avulsa","audience":"adulto","price":150,"duration_minutes":60}]'::jsonb);
    select (e->>'lesson_type_id')::uuid into lt60b from jsonb_array_elements(v) e where e->>'kind'='avulsa';
    l8 := (public.create_private_lesson(null, 'Escola B', tb, lt60b, loc2, now() - interval '6 hours', false, null, null) ->> 'lesson_id')::uuid;
    perform public.set_lesson_auto_complete(false, 2);

    perform set_config('role', 'none', true);
    n := public.auto_complete_past_lessons();
    g := (select status from public.lessons where id = l6) || '|' || (select status from public.lessons where id = l7) || '|' ||
         (select status from public.lessons where id = l8) || '|' || (select status from public.lessons where id = l3) || '|' ||
         (select status from public.lessons where id = l9) || '|' ||
         (select count(*)::text from public.audit_logs where entity_id = l7::text and action = 'attendance_auto_confirmed') || '|' ||
         case when (select attendance_confirmed_by from public.lessons where id = l7) = u_o then 'dono' else 'outro' end;
    res := res || array['A6 automático: terminou há 1h fica; há 3h vira realizada; escola com automático desligado fica; sem valor fica; antiga (90 dias) fica',
                        'scheduled|completed|scheduled|scheduled|scheduled|1|dono', g];

    -- desfazer depois do automático continua funcionando
    perform set_config('role', 'authenticated', true); perform set_config('request.jwt.claims', as_o, true);
    perform public.undo_lesson_completion(l7, 'cancelled');
    perform set_config('role', 'none', true);
    g := (select status from public.lessons where id = l7) || '|' || (select count(*)::text from public.lesson_financial_records where lesson_id = l7);
    res := res || array['A7 "Desfazer realizada" funciona na aula concluída pelo automático', 'cancelled|0', g];

    -- permissões
    perform set_config('role', 'authenticated', true); perform set_config('request.jwt.claims', as_o, true);
    code := public.create_teacher_access_invite(ta, 'ac.p.' || sfx || '@example.com');
    perform set_config('request.jwt.claims', as_p, true);
    perform public.claim_teacher_access(code);
    begin perform public.list_past_scheduled_lessons(); g := 'aceitou'; exception when others then g := 'recusou'; end;
    begin perform public.complete_past_lessons(); g := g || '|aceitou'; exception when others then g := g || '|recusou'; end;
    begin perform public.auto_complete_past_lessons(); g := g || '|aceitou'; exception when others then g := g || '|recusou'; end;
    begin perform public.complete_lesson_internal(l2, null, 'x'); g := g || '|aceitou'; exception when others then g := g || '|recusou'; end;
    res := res || array['A8 professor não lista, não conclui em massa e não chama o automático', 'recusou|recusou|recusou|recusou', g];
    perform set_config('role', 'anon', true);
    begin perform public.auto_complete_past_lessons(); g := 'aceitou'; exception when others then g := 'recusou'; end;
    begin perform public.complete_past_lessons(); g := g || '|aceitou'; exception when others then g := g || '|recusou'; end;
    res := res || array['A9 visitante não chama nada disso', 'recusou|recusou', g];

    -- outra escola não vê as minhas
    perform set_config('role', 'authenticated', true); perform set_config('request.jwt.claims', as_o2, true);
    v := public.list_past_scheduled_lessons();
    res := res || array['A10 dono de outra escola vê só as dele', 'Escola B', coalesce((select string_agg(e->'students'->>0, ',') from jsonb_array_elements(v) e), '-')];

    perform set_config('role', 'none', true);
    raise exception 'KWT39';
  exception when raise_exception then
    if sqlerrm <> 'KWT39' then raise; end if;
  end;
  perform set_config('role', 'none', true);
  perform set_config('request.jwt.claims', '', true);
  for i in 1 .. array_length(res, 1) / 3 loop
    insert into kwmt_t039 (caso, esperado, obtido, status)
    values (res[i*3-2], res[i*3-1], res[i*3], case when res[i*3] is not distinct from res[i*3-1] then 'PASSOU' else 'FALHOU' end);
  end loop;
  insert into kwmt_t039 (caso, esperado, obtido, status)
  select 'FIM nada sobrou (contas|escolas)', '0|0',
         (select count(*) from auth.users where email like '%.' || sfx || '@example.com')::text || '|' ||
         (select count(*) from public.schools where name like '[TESTE-CLAUDE] 039%')::text, null;
  update kwmt_t039 set status = case when obtido = '0|0' then 'PASSOU' else 'FALHOU' end where status is null;
end $t$;
select status, caso, esperado, obtido from kwmt_t039 order by ordem;
