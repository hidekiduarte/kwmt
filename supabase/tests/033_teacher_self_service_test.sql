-- Testes da 033 (aviso de teste, horário do lembrete, perfil pelo professor, status para o dono). Desfeito no fim (KWT33).
create temp table if not exists kwmt_t033 (ordem serial, caso text, esperado text, obtido text, status text);
truncate kwmt_t033;
do $t$
declare
  sfx text := substr(md5(random()::text), 1, 8);
  u_o uuid := gen_random_uuid(); u_t uuid := gen_random_uuid(); u_t2 uuid := gen_random_uuid(); u_x uuid := gen_random_uuid();
  s1 uuid; loc uuid; ta uuid; tb uuid; lt uuid; v jsonb; g text; n integer; res text[] := '{}';
  as_o text; as_t text; as_t2 text; as_x text;
  tomorrow9 timestamptz := ((now() at time zone 'America/Sao_Paulo')::date + 1 + time '09:00') at time zone 'America/Sao_Paulo';
begin
  begin
    insert into auth.users (instance_id, id, aud, role, email, raw_user_meta_data, raw_app_meta_data, created_at, updated_at, email_confirmed_at)
    select '00000000-0000-0000-0000-000000000000', x.id, 'authenticated', 'authenticated', x.e, '{}'::jsonb, '{"provider":"email","providers":["email"]}'::jsonb, now(), now(), now()
    from (values (u_o, 'ss.o.' || sfx || '@example.com'), (u_t, 'ss.t.' || sfx || '@example.com'), (u_t2, 'ss.t2.' || sfx || '@example.com'), (u_x, 'ss.x.' || sfx || '@example.com')) x(id, e);
    as_o := json_build_object('sub', u_o, 'role', 'authenticated')::text; as_t := json_build_object('sub', u_t, 'role', 'authenticated')::text;
    as_t2 := json_build_object('sub', u_t2, 'role', 'authenticated')::text; as_x := json_build_object('sub', u_x, 'role', 'authenticated')::text;
    perform set_config('role', 'authenticated', true);
    perform set_config('request.jwt.claims', as_o, true);
    s1 := public.create_school('[TESTE-CLAUDE] 033', 'surf_school');
    insert into public.school_locations (school_id, location_name, city, state, is_primary) values (s1, 'Praia', 'Floripa', 'SC', true) returning id into loc;
    ta := (public.create_school_teacher('Prof Um', 'fixed_amount', 70) ->> 'teacher_id')::uuid;
    tb := (public.create_school_teacher('Prof Dois', 'fixed_amount', 70) ->> 'teacher_id')::uuid;
    v := public.set_lesson_prices('[{"kind":"avulsa","audience":"adulto","price":200,"duration_minutes":60}]'::jsonb);
    select (e->>'lesson_type_id')::uuid into lt from jsonb_array_elements(v) e where e->>'kind'='avulsa';
    perform public.create_private_lesson(null, 'Aluno Um', ta, lt, loc, tomorrow9, false, null, null);
    perform public.create_private_lesson(null, 'Aluno Dois', tb, lt, loc, tomorrow9 + interval '2 hours', false, null, null);
    perform set_config('role', 'none', true);
    update public.teachers set user_id = u_t where id = ta;
    update public.teachers set user_id = u_t2 where id = tb;
    insert into public.school_members (school_id, user_id, role) values (s1, u_t, 'teacher'), (s1, u_t2, 'teacher');
    perform set_config('role', 'authenticated', true);

    -- status para o dono antes de tudo
    perform set_config('request.jwt.claims', as_o, true);
    v := public.list_teacher_app_status();
    res := res || array['S1 dono vê quem tem app e celulares com aviso', 'true|0|20',
      (select (x->>'has_app') || '|' || (x->>'push_devices') || '|' || (x->>'reminder_hour') from jsonb_array_elements(v) x where (x->>'teacher_id')::uuid = ta)];

    -- aviso de teste
    perform set_config('request.jwt.claims', as_t, true);
    v := public.send_my_test_notification();
    res := res || array['S2 aviso de teste cai na lista do professor', 'test|Aviso de teste|1',
      (select (x->>'kind') || '|' || (x->>'title') from jsonb_array_elements(public.list_my_notifications()->'items') x where x->>'kind' = 'test') || '|' || (public.list_my_notifications()->>'unread')];
    begin perform public.send_my_test_notification(); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Espere alguns segundos%' then 'recusou' else sqlerrm end; end;
    res := res || array['S3 não deixa mandar vários testes seguidos', 'recusou', g];
    res := res || array['S4 teste fica pendente para ir ao celular', 'true',
      (select push_sent_at is null from public.teacher_notifications where teacher_id = ta and kind = 'test' limit 1)::text];

    -- horário do lembrete
    v := public.set_my_reminder_hour(18);
    perform set_config('request.jwt.claims', as_t2, true);
    v := public.set_my_reminder_hour(null);
    perform set_config('role', 'none', true);
    n := public.enqueue_teacher_reminders_at(20);
    res := res || array['S5 às 20h ninguém recebe (um escolheu 18h, outro desligou)', '0', n::text];
    n := public.enqueue_teacher_reminders_at(18);
    res := res || array['S6 às 18h recebe só quem escolheu 18h', '1|Amanhã: 1 aula|09:00 Aluno Um', n || '|' ||
      (select title || '|' || body from public.teacher_notifications where teacher_id = ta and kind = 'reminder')];
    res := res || array['S7 quem desligou não recebe', '0', (select count(*) from public.teacher_notifications where teacher_id = tb and kind = 'reminder')::text];
    res := res || array['S8 não repete no mesmo dia', '0', public.enqueue_teacher_reminders_at(18)::text];
    perform set_config('role', 'authenticated', true);
    perform set_config('request.jwt.claims', as_t, true);
    begin perform public.set_my_reminder_hour(3); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Escolha um horário%' then 'recusou' else sqlerrm end; end;
    res := res || array['S9 horário fora do permitido é recusado', 'recusou', g];

    -- perfil pelo próprio professor
    v := public.save_my_teacher_profile(jsonb_build_object('bio', 'Surfo desde criança.', 'instagram', '@prof.um', 'photo', s1::text || '/tself-' || ta::text || '-abc123.jpg'));
    res := res || array['S10 professor salva foto, apresentação e Instagram', 'Surfo desde criança.|prof.um|true|18',
      (v->>'bio') || '|' || (v->>'instagram') || '|' || ((v->>'photo') like '%/tself-' || ta::text || '-abc123.jpg')::text || '|' || (v->>'reminder_hour')];
    begin perform public.save_my_teacher_profile(jsonb_build_object('photo', s1::text || '/capa-da-escola.jpg')); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Foto inválida%' then 'recusou' else sqlerrm end; end;
    res := res || array['S11 não usa foto que não é dele', 'recusou', g];
    begin perform public.save_my_teacher_profile(jsonb_build_object('photo', s1::text || '/tself-' || tb::text || '-abc123.jpg')); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Foto inválida%' then 'recusou' else sqlerrm end; end;
    res := res || array['S12 nem a foto de outro professor', 'recusou', g];
    res := res || array['S13 envio de foto: só o próprio nome na pasta da escola', 'true|false|false|false',
      public.can_teacher_upload_media(s1::text || '/tself-' || ta::text || '-k9x2a1.jpg')::text || '|' ||
      public.can_teacher_upload_media(s1::text || '/tself-' || tb::text || '-k9x2a1.jpg')::text || '|' ||
      public.can_teacher_upload_media(s1::text || '/capa.jpg')::text || '|' ||
      public.can_teacher_upload_media(gen_random_uuid()::text || '/tself-' || ta::text || '-k9x2a1.jpg')::text];
    perform set_config('request.jwt.claims', as_o, true);
    v := public.list_teacher_profiles();
    res := res || array['S14 dono vê a apresentação que o professor escreveu', 'Surfo desde criança.', (select x->>'bio' from jsonb_array_elements(v) x where (x->>'teacher_id')::uuid = ta)];
    res := res || array['S15 dono vê o horário escolhido e o desligado', '18|null',
      (select string_agg(coalesce(x->>'reminder_hour', 'null'), '|' order by (x->>'teacher_id')::uuid = tb) from jsonb_array_elements(public.list_teacher_app_status()) x)];

    -- quem não pode
    perform set_config('request.jwt.claims', as_x, true);
    begin perform public.send_my_test_notification(); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Esta conta ainda não está ligada%' then 'recusou' else sqlerrm end; end;
    res := res || array['S16 quem não é professor não manda teste', 'recusou', g];
    begin perform public.list_teacher_app_status(); g := 'aceitou';
    exception when others then g := 'recusou'; end;
    res := res || array['S17 nem vê o status dos professores', 'recusou', g];
    res := res || array['S18 nem envia foto', 'false', public.can_teacher_upload_media(s1::text || '/tself-' || ta::text || '-k9x2a1.jpg')::text];
    perform set_config('role', 'anon', true);
    begin perform public.save_my_teacher_profile('{}'::jsonb); g := 'aceitou';
    exception when insufficient_privilege then g := 'sem permissão'; when others then g := sqlerrm; end;
    res := res || array['S19 visitante sem conta não chama', 'sem permissão', g];
    perform set_config('role', 'none', true);
    raise exception 'KWT33';
  exception when raise_exception then if sqlerrm <> 'KWT33' then raise; end if;
  end;
  perform set_config('role', 'none', true); perform set_config('request.jwt.claims', '', true);
  for i in 1 .. array_length(res, 1) / 3 loop
    insert into kwmt_t033 (caso, esperado, obtido, status)
    values (res[i*3-2], res[i*3-1], res[i*3], case when res[i*3] is not distinct from res[i*3-1] then 'PASSOU' else 'FALHOU' end);
  end loop;
  insert into kwmt_t033 (caso, esperado, obtido, status)
  select 'FIM nada sobrou (contas|escolas)', '0|0',
         (select count(*) from auth.users where email like '%.' || sfx || '@example.com')::text || '|' ||
         (select count(*) from public.schools where name like '[TESTE-CLAUDE] 033%')::text, null;
  update kwmt_t033 set status = case when obtido = '0|0' then 'PASSOU' else 'FALHOU' end where status is null;
end $t$;
select status, caso, esperado, obtido from kwmt_t033 order by ordem;
