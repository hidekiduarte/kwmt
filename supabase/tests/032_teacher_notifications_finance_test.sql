-- Testes da 032 (avisos, financeiro e meta do professor). Tudo num bloco desfeito no fim (KWT32).
create temp table if not exists kwmt_t032 (ordem serial, caso text, esperado text, obtido text, status text);
truncate kwmt_t032;
do $t$
declare
  sfx text := substr(md5(random()::text), 1, 8);
  u_o uuid := gen_random_uuid(); u_t uuid := gen_random_uuid(); u_t2 uuid := gen_random_uuid(); u_x uuid := gen_random_uuid();
  s1 uuid; loc uuid; ta uuid; tb uuid; tc uuid; lt60 uuid; l1 uuid; l2 uuid; lpast uuid;
  v jsonb; h jsonb; g text; n integer;
  res text[] := '{}';
  as_o text; as_t text; as_t2 text; as_x text;
  t0 timestamptz := date_trunc('hour', now()) + interval '3 days';
begin
  begin
    insert into auth.users (instance_id, id, aud, role, email, raw_user_meta_data, raw_app_meta_data, created_at, updated_at, email_confirmed_at)
    select '00000000-0000-0000-0000-000000000000', x.id, 'authenticated', 'authenticated', x.e, '{}'::jsonb,
           '{"provider":"email","providers":["email"]}'::jsonb, now(), now(), now()
    from (values (u_o, 'ntf.o.' || sfx || '@example.com'), (u_t, 'ntf.t.' || sfx || '@example.com'), (u_t2, 'ntf.t2.' || sfx || '@example.com'), (u_x, 'ntf.x.' || sfx || '@example.com')) x(id, e);
    as_o := json_build_object('sub', u_o, 'email', 'ntf.o.' || sfx || '@example.com', 'role', 'authenticated')::text;
    as_t := json_build_object('sub', u_t, 'email', 'ntf.t.' || sfx || '@example.com', 'role', 'authenticated')::text;
    as_t2 := json_build_object('sub', u_t2, 'email', 'ntf.t2.' || sfx || '@example.com', 'role', 'authenticated')::text;
    as_x := json_build_object('sub', u_x, 'email', 'ntf.x.' || sfx || '@example.com', 'role', 'authenticated')::text;

    perform set_config('role', 'authenticated', true);
    perform set_config('request.jwt.claims', as_o, true);
    s1 := public.create_school('[TESTE-CLAUDE] 032', 'surf_school');
    insert into public.school_locations (school_id, location_name, city, state, is_primary) values (s1, 'Praia', 'Floripa', 'SC', true) returning id into loc;
    ta := (public.create_school_teacher('Prof Com App', 'fixed_amount', 70) ->> 'teacher_id')::uuid;
    tb := (public.create_school_teacher('Prof Dois', 'fixed_amount', 70) ->> 'teacher_id')::uuid;
    tc := (public.create_school_teacher('Prof Sem App', 'fixed_amount', 70) ->> 'teacher_id')::uuid;
    v := public.set_lesson_prices('[{"kind":"avulsa","audience":"adulto","price":200,"duration_minutes":60}]'::jsonb);
    select (e->>'lesson_type_id')::uuid into lt60 from jsonb_array_elements(v) e where e->>'kind'='avulsa';

    -- liga as contas dos professores A e B (como o convite faria)
    perform set_config('role', 'none', true);
    update public.teachers set user_id = u_t where id = ta;
    update public.teachers set user_id = u_t2 where id = tb;
    insert into public.school_members (school_id, user_id, role) values (s1, u_t, 'teacher'), (s1, u_t2, 'teacher');
    perform set_config('role', 'authenticated', true);

    -- aula nova, remarcada, troca de professor, cancelada
    l1 := (public.create_private_lesson(null, 'Ana Aviso', ta, lt60, loc, t0, false, null, null) ->> 'lesson_id')::uuid;
    perform public.create_private_lesson(null, 'Sem App Aluno', tc, lt60, loc, t0 + interval '2 hours', false, null, null);
    perform public.reschedule_lesson(l1, t0 + interval '1 day');
    l2 := (public.create_private_lesson(null, 'Bia Aviso', ta, lt60, loc, t0 + interval '5 hours', false, null, null) ->> 'lesson_id')::uuid;
    perform public.reschedule_lesson(l2, t0 + interval '5 hours', tb);
    perform public.cancel_lesson(l1);

    perform set_config('request.jwt.claims', as_t, true);
    h := public.list_my_notifications();
    g := (select string_agg(x->>'kind', ',' order by (x->>'created_at'), x->>'kind') from jsonb_array_elements(h->'items') x);
    res := res || array['N1 professor recebe: marcada, remarcada, marcada (2ª), saiu da agenda, cancelada', '5|5', jsonb_array_length(h->'items') || '|' || (h->>'unread')];
    res := res || array['N2 tipos certos', 'lesson_cancelled,lesson_moved,lesson_new,lesson_new,lesson_removed',
                        (select string_agg(x->>'kind', ',' order by x->>'kind') from jsonb_array_elements(h->'items') x)];
    g := (select x->>'body' from jsonb_array_elements(h->'items') x where x->>'kind' = 'lesson_moved');
    res := res || array['N3 remarcada diz de quando para quando, com aluno e local', 'true',
                        (g like 'De ' || to_char(t0 at time zone 'America/Sao_Paulo', 'DD/MM HH24:MI') || ' para %Ana Aviso · Praia')::text];
    g := (select x->>'body' from jsonb_array_elements(h->'items') x where x->>'kind' = 'lesson_new' order by x->>'created_at' limit 1);
    res := res || array['N4 dia da semana em português', 'true', (g ~ '^(Dom|Seg|Ter|Qua|Qui|Sex|Sáb), ')::text];

    perform set_config('request.jwt.claims', as_t2, true);
    h := public.list_my_notifications();
    res := res || array['N5 professor que recebeu a aula vê "Aula marcada"', 'lesson_new', (select string_agg(x->>'kind', ',') from jsonb_array_elements(h->'items') x)];
    res := res || array['N6 professor sem app não recebe nada', '0', (select count(*) from public.teacher_notifications where teacher_id = tc)::text];

    -- marcar como lido
    perform set_config('request.jwt.claims', as_t, true);
    n := public.mark_my_notifications_read(array[(select (x->>'id')::uuid from jsonb_array_elements(public.list_my_notifications()->'items') x limit 1)]);
    res := res || array['N7 marcar um como lido', '1|4', n || '|' || (public.list_my_notifications()->>'unread')];
    n := public.mark_my_notifications_read(null);
    res := res || array['N8 marcar todos como lidos', '4|0', n || '|' || (public.list_my_notifications()->>'unread')];

    -- ação do próprio professor não gera aviso para ele
    perform set_config('request.jwt.claims', as_o, true);
    lpast := (public.create_private_lesson(null, 'Caio Pago', ta, lt60, loc, date_trunc('hour', now()) - interval '4 hours', false, null, null) ->> 'lesson_id')::uuid;
    perform set_config('request.jwt.claims', as_t, true);
    perform public.confirm_lesson_attendance(lpast);
    res := res || array['N9 confirmar presença não gera aviso', '0', (public.list_my_notifications()->>'unread')];

    -- pagamento: um aviso por pagamento, com valor e aulas
    perform set_config('request.jwt.claims', as_o, true);
    perform public.set_lesson_payout_paid(lpast, true);
    perform set_config('request.jwt.claims', as_t, true);
    h := public.list_my_notifications();
    g := (select (x->>'title') || '|' || (x->>'body') from jsonb_array_elements(h->'items') x where x->>'kind' = 'payment');
    res := res || array['N10 pagamento recebido com valor em reais', 'Pagamento recebido|A escola registrou R$ 70,00 por 1 aula.', g];

    -- pedido de aluno
    perform set_config('role', 'none', true);
    perform set_config('request.jwt.claims', as_x, true);
    insert into public.booking_requests (school_id, student_id, teacher_id, lesson_type_id, location_id, starts_at, ends_at)
    select s1, s.id, ta, lt60, loc, t0 + interval '6 days', t0 + interval '6 days 1 hour' from public.students s where s.school_id = s1 and s.name = 'Ana Aviso';
    perform set_config('role', 'authenticated', true);
    perform set_config('request.jwt.claims', as_t, true);
    h := public.list_my_notifications();
    g := (select x->>'body' from jsonb_array_elements(h->'items') x where x->>'kind' = 'request');
    res := res || array['N11 pedido de aluno avisa o professor', 'true', (g like 'Ana Aviso pediu aula %Abra o app para responder.')::text];

    -- lembrete do dia seguinte (uma vez só)
    perform set_config('request.jwt.claims', as_o, true);
    perform public.create_private_lesson(null, 'Dani Amanha', ta, lt60, loc,
      ((now() at time zone 'America/Sao_Paulo')::date + 1 + time '09:00') at time zone 'America/Sao_Paulo', false, null, null);
    perform set_config('role', 'none', true);
    -- a partir da 033 o lembrete sai no horário de cada professor (padrão 20h)
    if to_regprocedure('public.enqueue_teacher_reminders_at(integer)') is not null then
      execute 'select public.enqueue_teacher_reminders_at(20)' into n;
    else n := public.enqueue_teacher_reminders(); end if;
    res := res || array['N12 lembrete das aulas de amanhã', '1|Amanhã: 1 aula|09:00 Dani Amanha', n || '|' ||
      (select title || '|' || body from public.teacher_notifications where teacher_id = ta and kind = 'reminder')];
    if to_regprocedure('public.enqueue_teacher_reminders_at(integer)') is not null then
      execute 'select public.enqueue_teacher_reminders_at(20)' into n;
    else n := public.enqueue_teacher_reminders(); end if;
    res := res || array['N13 lembrete não repete no mesmo dia', '0', n::text];
    res := res || array['N14 aviso sem endereço de envio não quebra nada (fica pendente para o celular)', 'true',
      (exists (select 1 from public.teacher_notifications where teacher_id = ta and push_sent_at is null))::text];
    perform set_config('role', 'authenticated', true);

    -- inscrição do celular
    perform set_config('request.jwt.claims', as_t, true);
    v := public.save_push_subscription('https://push.example.com/abc', repeat('B', 87), repeat('a', 22), 'iPhone');
    v := public.save_push_subscription('https://push.example.com/abc', repeat('C', 87), repeat('b', 22), 'iPhone');
    res := res || array['N15 inscrição do celular (sem duplicar)', '1', v->>'devices'];
    begin perform public.save_push_subscription('http://inseguro', repeat('B', 87), repeat('a', 22)); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Inscrição de notificação inválida%' then 'recusou' else sqlerrm end; end;
    res := res || array['N16 endereço sem https é recusado', 'recusou', g];
    begin perform 1 from public.push_vapid; g := 'leu';
    exception when insufficient_privilege then g := 'sem permissão'; end;
    res := res || array['N17 ninguém lê as chaves de envio', 'sem permissão', g];
    begin perform 1 from public.kwmt_config; g := 'leu';
    exception when insufficient_privilege then g := 'sem permissão'; end;
    res := res || array['N18 configuração do servidor fechada', 'sem permissão', g];
    begin insert into public.teacher_notifications (school_id, teacher_id, kind, title) values (s1, ta, 'payment', 'falso'); g := 'aceitou';
    exception when insufficient_privilege then g := 'sem permissão'; end;
    res := res || array['N19 ninguém cria aviso falso direto na tabela', 'sem permissão', g];

    -- financeiro e meta
    v := public.set_my_goal(3000);
    h := public.get_teacher_finance(null);
    res := res || array['N20 financeiro do ano: ganho e recebido no mês, meta, média',
                        '70.00|70.00|3000.00|70.00|1',
                        (h->'months'->((h->>'current_month')::integer - 1)->>'earned')::numeric(10,2)::text || '|' ||
                        (h->'months'->((h->>'current_month')::integer - 1)->>'paid')::numeric(10,2)::text || '|' ||
                        (h->>'goal')::numeric(10,2)::text || '|' || (h->>'avg_per_lesson')::numeric(10,2)::text || '|' || jsonb_array_length(h->'payments')];
    res := res || array['N21 extrato com a aula paga', 'Caio Pago|70.00', (h->'payments'->0->'items'->0->>'student') || '|' || (h->'payments'->0->'items'->0->>'amount')::numeric(10,2)::text];
    res := res || array['N22 previsto das aulas marcadas e 12 meses', 'true|12', ((select sum((m->>'expected')::numeric) from jsonb_array_elements(h->'months') m) > 0)::text || '|' || jsonb_array_length(h->'months')];
    begin perform public.set_my_goal(-5); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Escreva uma meta%' then 'recusou' else sqlerrm end; end;
    res := res || array['N23 meta negativa recusada', 'recusou', g];
    v := public.set_my_goal(null);
    res := res || array['N24 tirar a meta', 'null', coalesce(public.get_teacher_finance(null)->>'goal', 'null')];

    -- quem não é professor
    perform set_config('request.jwt.claims', as_x, true);
    begin perform public.get_teacher_finance(null); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Esta conta ainda não está ligada%' then 'recusou' else sqlerrm end; end;
    res := res || array['N25 quem não é professor não vê financeiro', 'recusou', g];
    begin perform public.list_my_notifications(); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Esta conta ainda não está ligada%' then 'recusou' else sqlerrm end; end;
    res := res || array['N26 nem avisos', 'recusou', g];
    res := res || array['N27 e não lê avisos dos outros pela tabela', '0', (select count(*) from public.teacher_notifications)::text];
    perform set_config('request.jwt.claims', as_t2, true);
    res := res || array['N28 professor B só vê os dele pela tabela', '1', (select count(*) from public.teacher_notifications)::text];
    perform set_config('role', 'anon', true);
    begin perform public.list_my_notifications(); g := 'aceitou';
    exception when insufficient_privilege then g := 'sem permissão'; when others then g := sqlerrm; end;
    res := res || array['N29 visitante sem conta não chama', 'sem permissão', g];
    perform set_config('role', 'none', true);

    raise exception 'KWT32';
  exception when raise_exception then
    if sqlerrm <> 'KWT32' then raise; end if;
  end;
  perform set_config('role', 'none', true);
  perform set_config('request.jwt.claims', '', true);
  for i in 1 .. array_length(res, 1) / 3 loop
    insert into kwmt_t032 (caso, esperado, obtido, status)
    values (res[i*3-2], res[i*3-1], res[i*3], case when res[i*3] is not distinct from res[i*3-1] then 'PASSOU' else 'FALHOU' end);
  end loop;
  insert into kwmt_t032 (caso, esperado, obtido, status)
  select 'FIM nada sobrou (contas|escolas)', '0|0',
         (select count(*) from auth.users where email like '%.' || sfx || '@example.com')::text || '|' ||
         (select count(*) from public.schools where name like '[TESTE-CLAUDE] 032%')::text, null;
  update kwmt_t032 set status = case when obtido = '0|0' then 'PASSOU' else 'FALHOU' end where status is null;
end $t$;
select status, caso, esperado, obtido from kwmt_t032 order by ordem;

-- Parte 2: funções do envio (só service_role). Também desfeito no fim.
create temp table if not exists kwmt_t032b (caso text, esperado text, obtido text, status text);
truncate kwmt_t032b;
do $t$
declare
  sfx text := substr(md5(random()::text), 1, 8);
  u_o uuid := gen_random_uuid(); u_t uuid := gen_random_uuid();
  s1 uuid; ta uuid; v jsonb; g text;
  res text[] := '{}';
begin
  begin
    insert into auth.users (instance_id, id, aud, role, email, raw_user_meta_data, raw_app_meta_data, created_at, updated_at, email_confirmed_at)
    select '00000000-0000-0000-0000-000000000000', x.id, 'authenticated', 'authenticated', x.e, '{}'::jsonb, '{"provider":"email","providers":["email"]}'::jsonb, now(), now(), now()
    from (values (u_o, 'psh.o.' || sfx || '@example.com'), (u_t, 'psh.t.' || sfx || '@example.com')) x(id, e);
    perform set_config('role', 'authenticated', true);
    perform set_config('request.jwt.claims', json_build_object('sub', u_o, 'role', 'authenticated')::text, true);
    s1 := public.create_school('[TESTE-CLAUDE] 032b', 'surf_school');
    ta := (public.create_school_teacher('Prof Push', 'fixed_amount', 70) ->> 'teacher_id')::uuid;
    perform set_config('role', 'none', true);
    update public.teachers set user_id = u_t where id = ta;
    insert into public.school_members (school_id, user_id, role) values (s1, u_t, 'teacher');
    insert into public.push_subscriptions (user_id, endpoint, p256dh, auth_key) values (u_t, 'https://push.example.com/' || sfx, repeat('B', 87), repeat('a', 22));
    perform public.notify_teacher(s1, ta, 'payment', 'Pagamento recebido', 'Teste', '{}'::jsonb);
    begin
      perform set_config('role', 'authenticated', true);
      perform public.push_take_pending(10); g := 'aceitou';
    exception when insufficient_privilege then g := 'sem permissão'; end;
    res := res || array['P1 usuário comum não pega a fila de envio', 'sem permissão', g];
    perform set_config('role', 'service_role', true);
    v := public.push_take_pending(500);
    g := (select count(*)::text from jsonb_array_elements(v) x where (x->>'user_id')::uuid = u_t);
    res := res || array['P2 envio pega o aviso com o usuário do professor', '1', g];
    v := public.push_take_pending(500);
    res := res || array['P3 o mesmo aviso não sai duas vezes', '0', (select count(*)::text from jsonb_array_elements(v) x where (x->>'user_id')::uuid = u_t)];
    v := public.push_targets(array[u_t]);
    res := res || array['P4 encontra o celular do professor', '1', jsonb_array_length(v)::text];
    perform public.push_result(null, array['https://push.example.com/' || sfx]);
    res := res || array['P5 celular que saiu do ar é apagado', '0', jsonb_array_length(public.push_targets(array[u_t]))::text];
    perform set_config('role', 'none', true);
    raise exception 'KWT32B';
  exception when raise_exception then
    if sqlerrm <> 'KWT32B' then raise; end if;
  end;
  perform set_config('role', 'none', true);
  perform set_config('request.jwt.claims', '', true);
  for i in 1 .. array_length(res, 1) / 3 loop
    insert into kwmt_t032b values (res[i*3-2], res[i*3-1], res[i*3], case when res[i*3] is not distinct from res[i*3-1] then 'PASSOU' else 'FALHOU' end);
  end loop;
  insert into kwmt_t032b select 'FIM nada sobrou', '0', (select count(*) from auth.users where email like '%.' || sfx || '@example.com')::text, null;
  update kwmt_t032b set status = case when obtido = '0' then 'PASSOU' else 'FALHOU' end where status is null;
end $t$;
select status, caso, esperado, obtido from kwmt_t032b;
