create temp table if not exists kwmt_t038 (ordem serial, caso text, esperado text, obtido text, status text);
truncate kwmt_t038;
do $t$
declare
  sfx text := substr(md5(random()::text), 1, 8);
  u_o uuid := gen_random_uuid(); u_o2 uuid := gen_random_uuid();
  s1 uuid; loc uuid; ta uuid; lt60 uuid; bid uuid; v jsonb; g text; slug text; d date; slot timestamptz; code text;
  res text[] := '{}';
  as_o text; as_o2 text;
  base jsonb;
begin
  begin
    insert into auth.users (instance_id, id, aud, role, email, raw_user_meta_data, raw_app_meta_data, created_at, updated_at, email_confirmed_at)
    select '00000000-0000-0000-0000-000000000000', x.id, 'authenticated', 'authenticated', x.e, '{}'::jsonb,
           '{"provider":"email","providers":["email"]}'::jsonb, now(), now(), now()
    from (values (u_o, 'fn.o.' || sfx || '@example.com'), (u_o2, 'fn.o2.' || sfx || '@example.com')) x(id, e);
    as_o := json_build_object('sub', u_o, 'email', 'fn.o.' || sfx || '@example.com', 'role', 'authenticated')::text;
    as_o2 := json_build_object('sub', u_o2, 'email', 'fn.o2.' || sfx || '@example.com', 'role', 'authenticated')::text;
    perform set_config('role', 'authenticated', true);
    perform set_config('request.jwt.claims', as_o, true);
    s1 := public.create_school('[TESTE-CLAUDE] 038', 'surf_school');
    insert into public.school_locations (school_id, location_name, city, state, is_primary) values (s1, 'Praia', 'Ubatuba', 'SP', true) returning id into loc;
    ta := (public.create_school_teacher('Prof F', 'fixed_amount', 70) ->> 'teacher_id')::uuid;
    v := public.set_lesson_prices('[{"kind":"avulsa","audience":"adulto","price":200,"duration_minutes":60}]'::jsonb);
    select (e->>'lesson_type_id')::uuid into lt60 from jsonb_array_elements(v) e where e->>'kind'='avulsa';
    slug := 'funil-' || sfx;
    perform public.save_booking_settings(jsonb_build_object('slug', slug, 'enabled', true, 'whatsapp', '(12) 99999-0000',
      'open_time', '08:00', 'close_time', '12:00', 'weekdays', '[0,1,2,3,4,5,6]'::jsonb,
      'slot_minutes', 60, 'min_notice_hours', 0, 'max_days_ahead', 30, 'hold_hours', 12));

    -- visitante (sem login) passando pelas etapas
    perform set_config('request.jwt.claims', '{"role":"anon"}', true); perform set_config('role', 'anon', true);
    perform public.track_booking_event(slug, 'landing_view', 'visita0001aaaa');
    perform public.track_booking_event(slug, 'landing_view', 'visita0002bbbb');
    perform public.track_booking_event(slug, 'landing_view', 'visita0003cccc');
    perform public.track_booking_event(slug, 'landing_view', 'visita0001aaaa');            -- repetida: conta 1 vez
    perform public.track_booking_event(slug, 'landing_book_click', 'visita0001aaaa');
    perform public.track_booking_event(slug, 'landing_book_click', 'visita0002bbbb');
    perform public.track_booking_event(slug, 'booking_view', 'visita0001aaaa');
    perform public.track_booking_event(slug, 'booking_view', 'visita0002bbbb');
    perform public.track_booking_event(slug, 'booking_start', 'visita0001aaaa');
    perform public.track_booking_event(slug, 'booking_time', 'visita0001aaaa');
    perform public.track_booking_event(slug, 'booking_details', 'visita0001aaaa');
    -- lixo: ignorado sem erro
    perform public.track_booking_event(slug, 'hackear', 'visita0001aaaa');
    perform public.track_booking_event(slug, 'landing_view', 'X; drop table');
    perform public.track_booking_event('escola-que-nao-existe', 'landing_view', 'visita0009zzzz');
    perform public.track_booking_event(null, null, null);
    res := res || array['F1 visitante registra etapas sem erro, lixo é ignorado', 'ok', 'ok'];

    d := (now() at time zone 'America/Sao_Paulo')::date + 3;
    slot := (d + time '09:00') at time zone 'America/Sao_Paulo';
    base := jsonb_build_object('lesson_type_id', lt60, 'starts_at', slot, 'for_whom', 'self', 'level', 'nunca',
                               'weight_kg', 70, 'height_cm', 175, 'has_board', false, 'privacy_ok', true);
    v := public.create_public_booking(slug, base || jsonb_build_object('student_name', 'Rui', 'phone', '(12) 98888-1111'));
    code := v->>'code';
    v := public.create_public_booking(slug, base || jsonb_build_object('student_name', 'Lia', 'phone', '(12) 98888-2222', 'starts_at', slot + interval '1 hour'));

    begin perform public.get_booking_funnel(30); g := 'aceitou'; exception when others then g := 'recusou'; end;
    res := res || array['F2 visitante não vê o painel', 'recusou', g];
    begin perform 1 from public.booking_funnel_events limit 1; g := 'leu'; exception when others then g := 'bloqueado'; end;
    res := res || array['F3 visitante não lê a tabela de eventos', 'bloqueado', g];

    -- dono confirma uma reserva (pagou)
    perform set_config('role', 'none', true);
    bid := (select b.id from public.public_bookings b where b.school_id = s1 and b.student_name = 'Rui');
    perform set_config('role', 'authenticated', true); perform set_config('request.jwt.claims', as_o, true);
    perform public.confirm_public_booking(bid, ta, 'pix');

    v := public.get_booking_funnel(30);
    g := concat_ws('|', v->'steps'->>'landing_view', v->'steps'->>'landing_book_click', v->'steps'->>'booking_view', v->'steps'->>'booking_start',
                   v->'steps'->>'booking_time', v->'steps'->>'booking_details', v->'steps'->>'created', v->'steps'->>'paid', v->>'revenue', v->>'days');
    res := res || array['F4 dono vê o funil: 3 viram, 2 clicaram, 2 abriram, 1 começou, 1 horário, 1 dados, 2 reservas, 1 paga, R$200, 30 dias',
                        '3|2|2|1|1|1|2|1|200.00|30', g];

    v := public.get_booking_funnel(1);
    res := res || array['F5 período mínimo é 7 dias', '7', v->>'days'];

    perform set_config('request.jwt.claims', as_o2, true);
    perform public.create_school('[TESTE-CLAUDE] 038 B', 'surf_school');
    v := public.get_booking_funnel(30);
    res := res || array['F6 dono de outra escola vê só a dele (zero)', '0|0', concat_ws('|', v->'steps'->>'landing_view', v->'steps'->>'created')];

    -- teto diário
    perform set_config('role', 'none', true);
    insert into public.booking_funnel_events (school_id, day, step, visit)
    select s1, (now() at time zone 'America/Sao_Paulo')::date, 'booking_view', 'massa' || lpad(i::text, 8, '0')
    from generate_series(1, 5000) i;
    perform set_config('request.jwt.claims', '{"role":"anon"}', true); perform set_config('role', 'anon', true);
    perform public.track_booking_event(slug, 'landing_view', 'depoisdoteto1');
    perform set_config('role', 'none', true);
    g := (select count(*)::text from public.booking_funnel_events where school_id = s1 and visit = 'depoisdoteto1');
    res := res || array['F7 passou de 5.000 no dia: para de gravar', '0', g];

    perform set_config('role', 'none', true);
    raise exception 'KWT38';
  exception when raise_exception then
    if sqlerrm <> 'KWT38' then raise; end if;
  end;
  perform set_config('role', 'none', true);
  perform set_config('request.jwt.claims', '', true);
  for i in 1 .. array_length(res, 1) / 3 loop
    insert into kwmt_t038 (caso, esperado, obtido, status)
    values (res[i*3-2], res[i*3-1], res[i*3], case when res[i*3] is not distinct from res[i*3-1] then 'PASSOU' else 'FALHOU' end);
  end loop;
  insert into kwmt_t038 (caso, esperado, obtido, status)
  select 'FIM nada sobrou (contas|escolas|eventos)', '0|0|0',
         (select count(*) from auth.users where email like '%.' || sfx || '@example.com')::text || '|' ||
         (select count(*) from public.schools where name like '[TESTE-CLAUDE] 038%')::text || '|' ||
         (select count(*) from public.booking_funnel_events where visit like 'visita%' or visit like 'massa%')::text, null;
  update kwmt_t038 set status = case when obtido = '0|0|0' then 'PASSOU' else 'FALHOU' end where status is null;
end $t$;
select status, caso, esperado, obtido from kwmt_t038 order by ordem;
