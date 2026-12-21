create temp table if not exists kwmt_t026 (ordem serial, caso text, esperado text, obtido text, status text);
truncate kwmt_t026;
do $t$
declare
  sfx text := substr(md5(random()::text), 1, 8);
  u_a uuid := gen_random_uuid(); u_b uuid := gen_random_uuid(); u_p uuid := gen_random_uuid();
  s_a uuid; s_b uuid; t_a uuid; v jsonb; g text; conv uuid; us bigint; us2 bigint; code text;
  res text[] := '{}';
  as_a text; as_b text; as_p text;
begin
  begin
    insert into auth.users (instance_id, id, aud, role, email, raw_user_meta_data, raw_app_meta_data, created_at, updated_at, email_confirmed_at)
    select '00000000-0000-0000-0000-000000000000', x.id, 'authenticated', 'authenticated', x.e, '{}'::jsonb,
           '{"provider":"email","providers":["email"]}'::jsonb, now(), now(), now()
    from (values (u_a, 'say.a.' || sfx || '@example.com'), (u_b, 'say.b.' || sfx || '@example.com'), (u_p, 'say.p.' || sfx || '@example.com')) x(id, e);
    as_a := json_build_object('sub', u_a, 'email', 'say.a.' || sfx || '@example.com', 'role', 'authenticated')::text;
    as_b := json_build_object('sub', u_b, 'email', 'say.b.' || sfx || '@example.com', 'role', 'authenticated')::text;
    as_p := json_build_object('sub', u_p, 'email', 'say.p.' || sfx || '@example.com', 'role', 'authenticated')::text;
    perform set_config('role', 'authenticated', true);
    perform set_config('request.jwt.claims', as_b, true);
    s_b := public.create_school('[TESTE-CLAUDE] 026 B', 'surf_school');
    perform set_config('request.jwt.claims', as_a, true);
    s_a := public.create_school('[TESTE-CLAUDE] 026 A', 'surf_school');
    t_a := (public.create_school_teacher('Prof SAY', 'fixed_amount', 70) ->> 'teacher_id')::uuid;
    code := public.create_teacher_access_invite(t_a, 'say.p.' || sfx || '@example.com');

    -- S1 primeira pergunta cria conversa e devolve a memória
    v := public.say_begin_turn(null, '  Quanto recebi este mês?  ');
    conv := (v->>'conversation_id')::uuid; us := (v->>'usage_id')::bigint;
    g := (v->>'school_id' = s_a::text)::text || '|' || jsonb_array_length(v->'history') || '|' || (v->'history'->0->>'content') || '|' || (v->>'role');
    res := res || array['S1 começa conversa: escola certa, memória com a pergunta', 'true|1|Quanto recebi este mês?|owner', g];
    perform public.say_finish_turn(us, 'Você recebeu R$ 500,00.', '[{"title":"Receita"}]'::jsonb, array['get_financial_summary'], 'gpt-test', 1200, 80, 1, 900, 'ok', null);
    v := public.say_begin_turn(conv, 'E no mês passado?');
    us2 := (v->>'usage_id')::bigint;
    g := jsonb_array_length(v->'history') || '|' || (v->'history'->1->>'role') || '|' || (v->'history'->1->>'content');
    res := res || array['S2 segunda pergunta lembra da conversa (3 mensagens)', '3|assistant|Você recebeu R$ 500,00.', g];
    begin perform public.say_finish_turn(us, 'de novo', null, null, 'x', 0, 0, 0, 0, 'ok', null); g := 'aceitou'; exception when others then g := 'recusou'; end;
    res := res || array['S3 não encerra a mesma pergunta duas vezes', 'recusou', g];
    perform public.say_finish_turn(us2, null, null, null, 'gpt-test', 300, 0, 0, 1500, 'error', 'modelo fora do ar');
    g := (select string_agg(status || ':' || coalesce(error, '-'), ',' order by id) from public.say_usage where user_id = u_a);
    res := res || array['S4 uso registra sucesso e erro', 'ok:-,error:modelo fora do ar', g];
    g := (public.say_list_conversations()->0->>'id' = conv::text)::text || '|' || jsonb_array_length(public.say_get_conversation(conv)->'messages');
    res := res || array['S5 histórico lista a conversa e as mensagens', 'true|3', g];
    begin insert into public.say_messages (conversation_id, school_id, user_id, role, content) values (conv, s_a, u_a, 'assistant', 'falso'); g := 'aceitou'; exception when others then g := 'recusou'; end;
    res := res || array['S6 ninguém grava mensagem direto na tabela', 'recusou', g];
    begin perform public.say_begin_turn(null, repeat('a', 2001)); g := 'aceitou'; exception when others then g := case when sqlerrm like '%2.000%' then 'recusou' else sqlerrm end; end;
    res := res || array['S7 mensagem longa demais é recusada', 'recusou', g];

    -- outra escola
    perform set_config('request.jwt.claims', as_b, true);
    g := (select count(*) from public.say_messages where conversation_id = conv)::text || '|' || (select count(*) from public.say_usage where school_id = s_a)::text || '|' || coalesce(public.say_get_conversation(conv)::text, 'null');
    res := res || array['S8 dono da escola B não vê conversa nem uso da escola A', '0|0|null', g];
    begin perform public.say_begin_turn(conv, 'oi'); g := 'aceitou'; exception when others then g := 'recusou'; end;
    res := res || array['S9 dono da escola B não escreve na conversa da A', 'recusou', g];
    begin perform public.say_finish_turn(us2, 'x', null, null, 'x', 0, 0, 0, 0, 'ok', null); g := 'aceitou'; exception when others then g := 'recusou'; end;
    res := res || array['S10 dono da escola B não encerra pergunta da A', 'recusou', g];
    begin perform public.say_delete_conversation(conv); g := 'aceitou'; exception when others then g := 'recusou'; end;
    res := res || array['S11 dono da escola B não apaga conversa da A', 'recusou', g];

    -- professor e visitante
    perform set_config('request.jwt.claims', as_p, true);
    perform public.claim_teacher_access(code);
    begin perform public.say_begin_turn(null, 'quanto eu recebo?'); g := 'aceitou'; exception when others then g := case when sqlerrm like '%dono da escola%' then 'recusou' else sqlerrm end; end;
    res := res || array['S12 professor não usa a SAY de dono', 'recusou', g];
    perform set_config('role', 'anon', true);
    begin perform public.say_begin_turn(null, 'oi'); g := 'aceitou'; exception when others then g := 'recusou'; end;
    res := res || array['S13 visitante sem conta não usa', 'recusou', g];

    -- limites (o administrador ajusta)
    perform set_config('role', 'none', true);
    insert into public.say_limits (school_id, per_minute, daily_per_user) values (s_a, 3, 60);
    perform set_config('role', 'authenticated', true);
    perform set_config('request.jwt.claims', as_a, true);
    perform public.say_begin_turn(conv, 'terceira');
    begin perform public.say_begin_turn(conv, 'quarta'); g := 'aceitou'; exception when others then g := case when sqlerrm like 'Muitas perguntas seguidas%' then 'recusou' else sqlerrm end; end;
    res := res || array['S14 limite por minuto segura a 4ª pergunta', 'recusou', g];
    perform set_config('role', 'none', true);
    update public.say_limits set per_minute = 60, daily_per_user = 3 where school_id = s_a;
    perform set_config('role', 'authenticated', true);
    begin perform public.say_begin_turn(conv, 'quinta'); g := 'aceitou'; exception when others then g := case when sqlerrm like '%limite de 3 perguntas%' then 'recusou' else sqlerrm end; end;
    res := res || array['S15 limite diário por pessoa', 'recusou', g];
    begin update public.say_limits set daily_per_user = 999 where school_id = s_a; g := (select daily_per_user::text from public.say_limits where school_id = s_a); exception when others then g := 'recusou'; end;
    res := res || array['S16 dono não aumenta o próprio limite', 'recusou', g];
    v := public.say_usage_summary();
    g := (v->>'today') || '|' || (v->>'month_input_tokens') || '|' || (v->'limits'->>'daily_per_user');
    res := res || array['S17 resumo de consumo do dono', '3|1500|3', g];
    perform public.say_delete_conversation(conv);
    g := (select count(*) from public.say_conversations where id = conv)::text || '|' || (select count(*) from public.say_messages where conversation_id = conv)::text;
    res := res || array['S18 dono apaga a própria conversa (mensagens saem junto)', '0|0', g];

    perform set_config('role', 'none', true);
    raise exception 'KWT26';
  exception when raise_exception then
    if sqlerrm <> 'KWT26' then raise; end if;
  end;
  perform set_config('role', 'none', true);
  perform set_config('request.jwt.claims', '', true);
  for i in 1 .. array_length(res, 1) / 3 loop
    insert into kwmt_t026 (caso, esperado, obtido, status)
    values (res[i*3-2], res[i*3-1], res[i*3], case when res[i*3] is not distinct from res[i*3-1] then 'PASSOU' else 'FALHOU' end);
  end loop;
  insert into kwmt_t026 (caso, esperado, obtido, status)
  select 'FIM nada sobrou (contas|escolas)', '0|0',
         (select count(*) from auth.users where email like '%.' || sfx || '@example.com')::text || '|' ||
         (select count(*) from public.schools where name like '[TESTE-CLAUDE] 026%')::text, null;
  update kwmt_t026 set status = case when obtido = '0|0' then 'PASSOU' else 'FALHOU' end where status is null;
end $t$;
select status, caso, esperado, obtido from kwmt_t026 order by ordem;
