create temp table if not exists kwmt_t043 (ordem serial, caso text, esperado text, obtido text, status text);
truncate kwmt_t043;
do $t$
declare
  sfx text := substr(md5(random()::text), 1, 8);
  u_o uuid := gen_random_uuid(); u_o2 uuid := gen_random_uuid();
  s1 uuid; loc uuid; ta uuid; tb uuid; lt60 uuid; ltp uuid; pk uuid; ab uuid; aa uuid;
  l1 uuid; l2 uuid; l3 uuid; l4 uuid;
  v jsonb; g text; n integer;
  res text[] := '{}';
  as_o text; as_o2 text;
  today date := (now() at time zone 'America/Sao_Paulo')::date;
  d1 date; d2 date; at10 timestamptz; out10 timestamptz;
begin
  begin
    insert into auth.users (instance_id, id, aud, role, email, raw_user_meta_data, raw_app_meta_data, created_at, updated_at, email_confirmed_at)
    select '00000000-0000-0000-0000-000000000000', x.id, 'authenticated', 'authenticated', x.e, '{}'::jsonb,
           '{"provider":"email","providers":["email"]}'::jsonb, now(), now(), now()
    from (values (u_o, 'ta.o.' || sfx || '@example.com'), (u_o2, 'ta.o2.' || sfx || '@example.com')) x(id, e);
    as_o := json_build_object('sub', u_o, 'email', 'ta.o.' || sfx || '@example.com', 'role', 'authenticated')::text;
    as_o2 := json_build_object('sub', u_o2, 'email', 'ta.o2.' || sfx || '@example.com', 'role', 'authenticated')::text;
    perform set_config('role', 'authenticated', true);
    perform set_config('request.jwt.claims', as_o, true);
    s1 := public.create_school('[TESTE-CLAUDE] 043', 'surf_school');
    insert into public.school_locations (school_id, location_name, city, state, is_primary) values (s1, 'Praia', 'Ubatuba', 'SP', true) returning id into loc;
    ta := (public.create_school_teacher('Prof Ana', 'fixed_amount', 70) ->> 'teacher_id')::uuid;
    tb := (public.create_school_teacher('Prof Beto', 'fixed_amount', 70) ->> 'teacher_id')::uuid;
    v := public.set_lesson_prices('[{"kind":"avulsa","audience":"adulto","price":200,"duration_minutes":60},{"kind":"pacote","audience":"adulto","price":150,"duration_minutes":60}]'::jsonb);
    select (e->>'lesson_type_id')::uuid into lt60 from jsonb_array_elements(v) e where e->>'kind'='avulsa';
    select (e->>'lesson_type_id')::uuid into ltp from jsonb_array_elements(v) e where e->>'kind'='pacote';
    d1 := today + 5; d2 := today + 9;
    at10 := ((d1 + 1) + time '10:00') at time zone 'America/Sao_Paulo';      -- dentro da ausência
    out10 := ((d2 + 1) + time '10:00') at time zone 'America/Sao_Paulo';     -- primeiro dia depois

    -- A1 marcar ausência sem aulas no período
    v := public.create_teacher_absence(ta, d1, d2, 'Campeonato');
    aa := (v->>'id')::uuid;
    res := res || array['A1 marca a ausência da Ana', 'true|0', (v->>'created') || '|' || (v->>'unassigned')];

    -- A2 não marca aula com ela no período; A3 com o Beto pode; A4 depois do período pode
    begin perform public.create_private_lesson(null, 'Aluno 1', ta, lt60, loc, at10, false, null, null); g := 'aceitou';
    exception when others then g := case when sqlerrm ilike '%ausente de ' || to_char(d1, 'DD/MM') || ' a ' || to_char(d2, 'DD/MM') || ' (Campeonato)%' then 'recusou com datas' else 'erro: ' || sqlerrm end; end;
    res := res || array['A2 aula com professor ausente é recusada e explica as datas', 'recusou com datas', g];
    l1 := (public.create_private_lesson(null, 'Aluno 1', tb, lt60, loc, at10, false, null, null) ->> 'lesson_id')::uuid;
    l2 := (public.create_private_lesson(null, 'Aluno 2', ta, lt60, loc, out10, false, null, null) ->> 'lesson_id')::uuid;
    res := res || array['A3 outro professor no período e a Ana depois do período: aceitos', 'sim', case when l1 is not null and l2 is not null then 'sim' else 'nao' end];

    -- A4 trocar o professor para a Ana, ou mover a aula dela para dentro do período: recusado
    begin perform public.set_lesson_teacher(l1, ta); g := 'aceitou'; exception when others then g := case when sqlerrm ilike '%ausente%' then 'recusou' else 'erro: ' || sqlerrm end; end;
    begin perform public.update_lesson(l2, at10 - interval '2 hours'); g := g || '|aceitou'; exception when others then g := g || case when sqlerrm ilike '%ausente%' then '|recusou' else '|erro: ' || sqlerrm end; end;
    res := res || array['A4 não dá para passar aula para a Ana nem mover aula dela para dentro do período', 'recusou|recusou', g];

    -- A5 ausência do Beto, que tem aula no período: primeiro pergunta, não cria nada
    v := public.create_teacher_absence(tb, d1, d1 + 2, null);
    perform set_config('role', 'none', true);
    g := (v->>'created') || '|' || (v->>'conflict_count') || '|' || (v->'conflicts'->0->>'student') || '|' ||
         (select count(*)::text from public.teacher_absences where teacher_id = tb);
    perform set_config('role', 'authenticated', true);
    res := res || array['A5 professor com aula no período: avisa quais aulas e não cria', 'false|1|Aluno 1|0', g];

    -- A6 confirmando: cria e a aula fica com professor a definir
    v := public.create_teacher_absence(tb, d1, d1 + 2, 'Viagem', 'unassign');
    ab := (v->>'id')::uuid;
    perform set_config('role', 'none', true);
    g := (v->>'created') || '|' || (v->>'unassigned') || '|' || coalesce((select teacher_id::text from public.lessons where id = l1), 'a definir') || '|' ||
         (select status from public.lessons where id = l1);
    perform set_config('role', 'authenticated', true);
    res := res || array['A6 confirmando: cria a ausência e a aula fica "a definir" (continua marcada)', 'true|1|a definir|scheduled', g];

    -- A7 ausência sobreposta, data passada, datas trocadas
    begin perform public.create_teacher_absence(ta, d2, d2 + 3, null); g := 'aceitou'; exception when others then g := case when sqlerrm ilike '%Já existe uma ausência%' then 'recusou' else 'erro: ' || sqlerrm end; end;
    begin perform public.create_teacher_absence(ta, today - 10, today - 5, null); g := g || '|aceitou'; exception when others then g := g || '|recusou'; end;
    begin perform public.create_teacher_absence(ta, today + 30, today + 20, null); g := g || '|aceitou'; exception when others then g := g || '|recusou'; end;
    res := res || array['A7 recusa ausência sobreposta, já passada ou com datas trocadas', 'recusou|recusou|recusou', g];

    -- A8 agendamento online: Ana sem horário e fora das vagas no período
    perform set_config('role', 'none', true);
    g := public.booking_teacher_free(s1, ta, at10 + interval '2 hours', at10 + interval '3 hours')::text || '|' ||
         public.booking_teacher_free(s1, ta, out10 + interval '2 hours', out10 + interval '3 hours')::text || '|' ||
         public.booking_free_capacity(s1, at10 + interval '2 hours', at10 + interval '3 hours')::text || '|' ||
         public.booking_free_capacity(s1, out10 + interval '2 hours', out10 + interval '3 hours')::text;
    perform set_config('role', 'authenticated', true);
    res := res || array['A8 online: Ana não tem horário no período; vagas 0 (os dois ausentes) e 2 depois', 'false|true|0|2', g];

    -- A9 pacote: agenda o que dá e pula o dia da ausência com o motivo
    v := public.create_student_package('Aluno Pacote', 150, 4, true, 'pix', today);
    pk := (v->>'student_package_id')::uuid;
    v := public.schedule_package_lessons(pk, jsonb_build_array(at10 + interval '4 hours', out10 + interval '4 hours'), ta, ltp, loc);
    g := jsonb_array_length(v->'created') || '|' || jsonb_array_length(v->'skipped') || '|' ||
         case when (v->'skipped'->0->>'reason') ilike '%ausente%' then 'motivo ok' else coalesce(v->'skipped'->0->>'reason', '-') end;
    res := res || array['A9 pacote: marca fora do período e pula o dia da ausência', '1|1|motivo ok', g];

    -- A10 lista
    v := public.list_teacher_absences();
    g := jsonb_array_length(v) || '|' || (v->0->>'teacher') || '|' || (v->0->>'days') || '|' || (v->0->>'active_now');
    res := res || array['A10 lista as ausências da escola', '2|Prof Ana|5|false', g];

    -- A11 outra escola e visitante não veem nem apagam
    perform set_config('request.jwt.claims', as_o2, true);
    perform public.create_school('[TESTE-CLAUDE] 043 B', 'surf_school');
    v := public.list_teacher_absences();
    g := jsonb_array_length(v)::text;
    begin perform public.delete_teacher_absence(aa); g := g || '|apagou'; exception when others then g := g || '|recusou'; end;
    begin perform public.create_teacher_absence(ta, d1, d2, null); g := g || '|criou'; exception when others then g := g || '|recusou'; end;
    perform set_config('role', 'anon', true);
    begin perform public.list_teacher_absences(); g := g || '|viu'; exception when others then g := g || '|recusou'; end;
    begin perform 1 from public.teacher_absences; g := g || '|leu tabela'; exception when others then g := g || '|recusou'; end;
    perform set_config('role', 'authenticated', true);
    perform set_config('request.jwt.claims', as_o, true);
    begin perform 1 from public.teacher_absences; g := g || '|leu tabela'; exception when others then g := g || '|recusou'; end;
    res := res || array['A11 outra escola, visitante e acesso direto à tabela: nada', '0|recusou|recusou|recusou|recusou|recusou', g];

    -- A12 apagar a ausência libera a agenda
    v := public.delete_teacher_absence(aa);
    l3 := (public.create_private_lesson(null, 'Aluno 3', ta, lt60, loc, at10, false, null, null) ->> 'lesson_id')::uuid;
    res := res || array['A12 apagando a ausência, volta a marcar aula com a Ana', 'true|sim', (v->>'deleted') || '|' || case when l3 is not null then 'sim' else 'nao' end];

    perform set_config('role', 'none', true);
    raise exception 'KWT43';
  exception when raise_exception then
    if sqlerrm <> 'KWT43' then raise; end if;
  end;
  perform set_config('role', 'none', true);
  perform set_config('request.jwt.claims', '', true);
  for i in 1 .. array_length(res, 1) / 3 loop
    insert into kwmt_t043 (caso, esperado, obtido, status)
    values (res[i*3-2], res[i*3-1], res[i*3], case when res[i*3] is not distinct from res[i*3-1] then 'PASSOU' else 'FALHOU' end);
  end loop;
  insert into kwmt_t043 (caso, esperado, obtido, status)
  select 'FIM nada sobrou (contas|escolas|ausências)', '0|0|0',
         (select count(*) from auth.users where email like '%.' || sfx || '@example.com')::text || '|' ||
         (select count(*) from public.schools where name like '[TESTE-CLAUDE] 043%')::text || '|' ||
         (select count(*) from public.teacher_absences a join public.schools s on s.id = a.school_id where s.name like '[TESTE-CLAUDE] 043%')::text, null;
  update kwmt_t043 set status = case when obtido = '0|0|0' then 'PASSOU' else 'FALHOU' end where status is null;
end $t$;
select status, caso, esperado, obtido from kwmt_t043 order by ordem;
