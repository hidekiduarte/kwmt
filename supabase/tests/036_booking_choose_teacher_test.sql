create temp table if not exists kwmt_t036 (ordem serial, caso text, esperado text, obtido text, status text);
truncate kwmt_t036;
do $t$
declare
  sfx text := substr(md5(random()::text), 1, 8);
  u_o uuid := gen_random_uuid();
  s1 uuid; loc uuid; ta uuid; tb uuid; tc uuid; lt60 uuid; v jsonb; g text; slug text; d date; slot timestamptz; l1 uuid;
  y integer := extract(year from now())::integer;
  res text[] := '{}';
  as_o text;
  base jsonb;
begin
  begin
    insert into auth.users (instance_id, id, aud, role, email, raw_user_meta_data, raw_app_meta_data, created_at, updated_at, email_confirmed_at)
    values ('00000000-0000-0000-0000-000000000000', u_o, 'authenticated', 'authenticated', 'bk.o.' || sfx || '@example.com', '{}'::jsonb,
            '{"provider":"email","providers":["email"]}'::jsonb, now(), now(), now());
    as_o := json_build_object('sub', u_o, 'email', 'bk.o.' || sfx || '@example.com', 'role', 'authenticated')::text;
    perform set_config('role', 'authenticated', true);
    perform set_config('request.jwt.claims', as_o, true);
    s1 := public.create_school('[TESTE-CLAUDE] 036', 'surf_school');
    insert into public.school_locations (school_id, location_name, city, state, is_primary) values (s1, 'Praia', 'Ubatuba', 'SP', true) returning id into loc;
    ta := (public.create_school_teacher('Gustavo K', 'fixed_amount', 70) ->> 'teacher_id')::uuid;
    tb := (public.create_school_teacher('Renan K', 'fixed_amount', 70) ->> 'teacher_id')::uuid;
    tc := (public.create_school_teacher('Escondido K', 'fixed_amount', 70) ->> 'teacher_id')::uuid;
    v := public.set_lesson_prices('[{"kind":"avulsa","audience":"adulto","price":200,"duration_minutes":60}]'::jsonb);
    select (e->>'lesson_type_id')::uuid into lt60 from jsonb_array_elements(v) e where e->>'kind'='avulsa';
    perform public.save_teacher_profile(ta, jsonb_build_object('role', 'Head coach', 'birth_date', make_date(y - 40, 1, 1)::text,
      'surfing_since', (y - 30)::text, 'bio', 'Treina atletas.', 'specialties', '["Pranchinha","Iniciantes"]'::jsonb, 'show_on_site', true, 'sort_order', 1));
    perform public.save_teacher_profile(tb, jsonb_build_object('role', 'Professor', 'bio', 'Vice-campeão.', 'show_on_site', true, 'sort_order', 2));
    perform public.save_teacher_profile(tc, jsonb_build_object('role', 'Professor', 'show_on_site', false));
    slug := 'teste-k-' || sfx;
    perform public.save_booking_settings(jsonb_build_object('slug', slug, 'enabled', true, 'whatsapp', '(12) 99999-0000',
      'open_time', '08:00', 'close_time', '12:00', 'weekdays', '[0,1,2,3,4,5,6]'::jsonb,
      'slot_minutes', 60, 'min_notice_hours', 0, 'max_days_ahead', 30, 'hold_hours', 12));
    d := (now() at time zone 'America/Sao_Paulo')::date + 3;
    slot := (d + time '09:00') at time zone 'America/Sao_Paulo';
    base := jsonb_build_object('lesson_type_id', lt60, 'starts_at', slot, 'for_whom', 'self', 'level', 'nunca',
                               'weight_kg', 70, 'height_cm', 175, 'has_board', false, 'privacy_ok', true);

    perform set_config('request.jwt.claims', '{"role":"anon"}', true); perform set_config('role', 'anon', true);
    v := public.public_booking_page(slug);
    g := jsonb_array_length(v->'teachers') || '|' || (v->'teachers'->0->>'name') || '|' || (v->'teachers'->0->>'age') || '|' ||
         (v->'teachers'->0->>'surf_years') || '|' || (v->'teachers'->0->'specialties'->>0) || '|' || ((v->'teachers'->0) ? 'birth_date')::text || '|' ||
         ((v->'teachers'->0) ? 'id')::text;
    res := res || array['K1 visitante vê os professores (idade, anos de surf, modalidade; sem data de nascimento)', '2|Gustavo K|40|30|Pranchinha|false|true', g];

    g := jsonb_array_length(public.public_booking_slots(slug, d, lt60)) || '|' || jsonb_array_length(public.public_booking_slots(slug, d, lt60, ta));
    res := res || array['K2 horários: qualquer professor e só do Gustavo (4 cada)', '4|4', g];

    begin perform public.public_booking_slots(slug, d, lt60, tc); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Este professor não está disponível%' then 'recusou' else sqlerrm end; end;
    res := res || array['K3 professor escondido não pode ser escolhido', 'recusou', g];

    -- Gustavo tem aula às 9h: some o horário dele, os outros continuam
    perform set_config('role', 'authenticated', true); perform set_config('request.jwt.claims', as_o, true);
    l1 := (public.create_private_lesson(null, 'Aluno K', ta, lt60, loc, slot, false, null, null) ->> 'lesson_id')::uuid;
    perform set_config('request.jwt.claims', '{"role":"anon"}', true); perform set_config('role', 'anon', true);
    g := jsonb_array_length(public.public_booking_slots(slug, d, lt60, ta)) || '|' || jsonb_array_length(public.public_booking_slots(slug, d, lt60, tb)) || '|' ||
         jsonb_array_length(public.public_booking_slots(slug, d, lt60));
    res := res || array['K4 Gustavo ocupado às 9h: só ele perde o horário', '3|4|4', g];

    begin perform public.create_public_booking(slug, base || jsonb_build_object('student_name', 'Pedro', 'phone', '(12) 98888-0001', 'teacher_id', ta)); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Esse horário não está mais disponível com este professor%' then 'recusou' else sqlerrm end; end;
    res := res || array['K5 reservar o Gustavo num horário ocupado é recusado', 'recusou', g];

    v := public.create_public_booking(slug, base || jsonb_build_object('student_name', 'Ana', 'phone', '(12) 98888-0002', 'teacher_id', tb));
    g := (v->>'status') || '|' || (v->>'teacher');
    res := res || array['K6 reserva com o Renan guarda o professor e mostra no acompanhamento', 'awaiting_payment|Renan K', g];

    g := jsonb_array_length(public.public_booking_slots(slug, d, lt60, tb)) || '|' || jsonb_array_length(public.public_booking_slots(slug, d, lt60));
    res := res || array['K7 Renan reservado às 9h: some para o Renan; "qualquer" ainda tem o 3º professor livre', '3|4', g];

    v := public.create_public_booking(slug, base || jsonb_build_object('student_name', 'Bia', 'phone', '(12) 98888-0003', 'starts_at', slot + interval '1 hour'));
    g := (v->>'status') || '|' || coalesce(v->>'teacher', '-');
    res := res || array['K8 sem escolher professor continua como antes', 'awaiting_payment|-', g];

    perform set_config('role', 'none', true);
    g := (select string_agg(coalesce(t.name, '-'), ',' order by b.starts_at) from public.public_bookings b left join public.teachers t on t.id = b.teacher_id where b.school_id = s1);
    res := res || array['K9 na escola as reservas ficam com o professor pedido', 'Renan K,-', g];

    perform set_config('role', 'none', true);
    raise exception 'KWT36';
  exception when raise_exception then
    if sqlerrm <> 'KWT36' then raise; end if;
  end;
  perform set_config('role', 'none', true);
  perform set_config('request.jwt.claims', '', true);
  for i in 1 .. array_length(res, 1) / 3 loop
    insert into kwmt_t036 (caso, esperado, obtido, status)
    values (res[i*3-2], res[i*3-1], res[i*3], case when res[i*3] is not distinct from res[i*3-1] then 'PASSOU' else 'FALHOU' end);
  end loop;
  insert into kwmt_t036 (caso, esperado, obtido, status)
  select 'FIM nada sobrou (contas|escolas)', '0|0',
         (select count(*) from auth.users where email like '%.' || sfx || '@example.com')::text || '|' ||
         (select count(*) from public.schools where name like '[TESTE-CLAUDE] 036%')::text, null;
  update kwmt_t036 set status = case when obtido = '0|0' then 'PASSOU' else 'FALHOU' end where status is null;
end $t$;
select status, caso, esperado, obtido from kwmt_t036 order by ordem;
