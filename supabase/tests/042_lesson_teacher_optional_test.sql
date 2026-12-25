create temp table if not exists kwmt_t042 (ordem serial, caso text, esperado text, obtido text, status text);
truncate kwmt_t042;
do $t$
declare
  sfx text := substr(md5(random()::text), 1, 8);
  u_o uuid := gen_random_uuid(); u_p uuid := gen_random_uuid(); u_o2 uuid := gen_random_uuid();
  s1 uuid; s2 uuid; loc uuid; ta uuid; tb uuid; tx uuid; lt60 uuid; ltp uuid;
  l1 uuid; l2 uuid; l3 uuid; l4 uuid; pk uuid; bk uuid;
  v jsonb; g text; n integer; code text; slug text; d date; slot timestamptz; base jsonb;
  res text[] := '{}';
  as_o text; as_p text; as_o2 text;
  y integer := extract(year from now())::integer;
begin
  begin
    insert into auth.users (instance_id, id, aud, role, email, raw_user_meta_data, raw_app_meta_data, created_at, updated_at, email_confirmed_at)
    select '00000000-0000-0000-0000-000000000000', x.id, 'authenticated', 'authenticated', x.e, '{}'::jsonb,
           '{"provider":"email","providers":["email"]}'::jsonb, now(), now(), now()
    from (values (u_o, 'td.o.' || sfx || '@example.com'), (u_p, 'td.p.' || sfx || '@example.com'), (u_o2, 'td.o2.' || sfx || '@example.com')) x(id, e);
    as_o := json_build_object('sub', u_o, 'email', 'td.o.' || sfx || '@example.com', 'role', 'authenticated')::text;
    as_p := json_build_object('sub', u_p, 'email', 'td.p.' || sfx || '@example.com', 'role', 'authenticated')::text;
    as_o2 := json_build_object('sub', u_o2, 'email', 'td.o2.' || sfx || '@example.com', 'role', 'authenticated')::text;
    perform set_config('role', 'authenticated', true);
    perform set_config('request.jwt.claims', as_o, true);
    s1 := public.create_school('[TESTE-CLAUDE] 042', 'surf_school');
    insert into public.school_locations (school_id, location_name, city, state, is_primary) values (s1, 'Praia', 'Ubatuba', 'SP', true) returning id into loc;
    ta := (public.create_school_teacher('Prof Ana', 'fixed_amount', 70) ->> 'teacher_id')::uuid;
    tb := (public.create_school_teacher('Prof Beto', 'fixed_amount', 70) ->> 'teacher_id')::uuid;
    perform public.set_teacher_rates(ta, '[{"kind":"avulsa","payout_type":"fixed_amount","payout_value":70},{"kind":"pacote","payout_type":"fixed_amount","payout_value":40},{"kind":"grupo","payout_type":"fixed_amount","payout_value":90}]'::jsonb);
    v := public.set_lesson_prices('[{"kind":"avulsa","audience":"adulto","price":200,"duration_minutes":60},{"kind":"pacote","audience":"adulto","price":150,"duration_minutes":60}]'::jsonb);
    select (e->>'lesson_type_id')::uuid into lt60 from jsonb_array_elements(v) e where e->>'kind'='avulsa';
    select (e->>'lesson_type_id')::uuid into ltp from jsonb_array_elements(v) e where e->>'kind'='pacote';
    code := public.create_teacher_access_invite(ta, 'td.p.' || sfx || '@example.com');
    perform set_config('request.jwt.claims', as_p, true);
    perform public.claim_teacher_access(code);
    perform set_config('request.jwt.claims', as_o, true);

    -- D1 aula sem professor
    l1 := (public.create_private_lesson(null, 'Aluno Sem Prof', null, lt60, loc, now() + interval '2 days', false, null, null) ->> 'lesson_id')::uuid;
    v := public.list_private_lessons(100);
    g := coalesce((select l.teacher_id::text from public.lessons l where l.id = l1), 'a definir') || '|' ||
         (select count(*)::text from jsonb_array_elements(case when jsonb_typeof(v) = 'array' then v else coalesce(v->'lessons', v->'rows', '[]'::jsonb) end) e
           where e->>'lesson_id' = l1::text or e->>'id' = l1::text);
    res := res || array['D1 aula marcada com professor a definir aparece na lista de aulas', 'a definir|1', g];

    -- D2 duas aulas sem professor no mesmo horário não dão conflito
    l2 := (public.create_private_lesson(null, 'Outro Sem Prof', null, lt60, loc, now() + interval '2 days', false, null, null) ->> 'lesson_id')::uuid;
    res := res || array['D2 duas aulas a definir no mesmo horário são aceitas', 'sim', case when l2 is not null then 'sim' else 'nao' end];

    -- D3 escolher o professor depois: Ana recebe aviso "Aula marcada"
    v := public.set_lesson_teacher(l1, ta);
    perform set_config('role', 'none', true);
    g := (v->>'teacher') || '|' || (select count(*)::text from public.teacher_notifications x where x.teacher_id = ta and x.kind = 'lesson_new' and x.data->>'lesson_id' = l1::text);
    perform set_config('role', 'authenticated', true);
    res := res || array['D3 escolher o professor depois avisa o professor', 'Prof Ana|1', g];

    -- D4 a Ana já tem aula nesse horário: não pode pegar a outra
    begin perform public.set_lesson_teacher(l2, ta); g := 'aceitou';
    exception when others then g := case when sqlerrm ilike '%já tem uma aula nesse horário%' then 'recusou' else 'erro: ' || sqlerrm end; end;
    res := res || array['D4 professor ocupado no horário não pode ser escolhido', 'recusou', g];

    -- D5 voltar para a definir
    v := public.set_lesson_teacher(l1, null);
    perform set_config('role', 'none', true);
    g := coalesce((select teacher_id::text from public.lessons where id = l1), 'a definir') || '|' ||
         (select count(*)::text from public.teacher_notifications x where x.teacher_id = ta and x.kind = 'lesson_removed' and x.data->>'lesson_id' = l1::text);
    perform set_config('role', 'authenticated', true);
    res := res || array['D5 voltar para "a definir" tira da agenda da Ana e avisa', 'a definir|1', g];

    -- D6 aula que já passou sem professor: não vira realizada (nem pelo botão nem pelo automático) e explica
    perform set_config('role', 'none', true);
    insert into public.lessons (school_id, student_id, teacher_id, starts_at, ends_at, status, lesson_type_id, location_id)
    values (s1, (select student_id from public.lessons where id = l1), null, now() - interval '5 hours', now() - interval '4 hours', 'scheduled', lt60, loc)
    returning id into l3;
    n := public.auto_complete_past_lessons();
    g := (select status from public.lessons where id = l3);
    perform set_config('role', 'authenticated', true);
    v := public.complete_past_lessons(array[l3]);
    g := g || '|' || (v->>'done') || '|' || coalesce(v->'failed'->0->>'reason', '-');
    res := res || array['D6 passou sem professor: fica agendada e mostra o motivo', 'scheduled|0|Escolha o professor da aula antes de marcar como realizada.', g];

    -- D7 escolhe o professor e aí vira realizada com repasse
    perform public.set_lesson_teacher(l3, ta);
    v := public.complete_past_lessons(array[l3]);
    perform set_config('role', 'none', true);
    g := (v->>'done') || '|' || (select status from public.lessons where id = l3) || '|' ||
         (select teacher_payout_amount::text from public.lesson_financial_records where lesson_id = l3);
    perform set_config('role', 'authenticated', true);
    res := res || array['D7 depois de escolher o professor vira realizada e o professor recebe R$70', '1|completed|70.00', g];

    -- D8 aula realizada não troca por aqui
    begin perform public.set_lesson_teacher(l3, null); g := 'aceitou';
    exception when others then g := 'recusou'; end;
    res := res || array['D8 aula realizada não volta para "a definir"', 'recusou', g];

    -- D9 pacote: agendar aulas sem professor
    v := public.create_student_package('Aluno Pacote', 150, 4, true, 'pix', (now() at time zone 'America/Sao_Paulo')::date);
    pk := (v->>'student_package_id')::uuid;
    v := public.schedule_package_lessons(pk, jsonb_build_array(now() + interval '3 days', now() + interval '4 days'), null, ltp, loc);
    perform set_config('role', 'none', true);
    g := jsonb_array_length(v->'created') || '|' ||
         (select count(*)::text from public.lessons where student_package_id = pk and teacher_id is null and status = 'scheduled');
    perform set_config('role', 'authenticated', true);
    res := res || array['D9 aulas de pacote podem ser agendadas com professor a definir', '2|2', g];

    -- D10 professor de outra escola e professor do app não podem usar
    perform set_config('request.jwt.claims', as_o2, true);
    s2 := public.create_school('[TESTE-CLAUDE] 042 B', 'surf_school');
    tx := (public.create_school_teacher('Prof Outra', 'fixed_amount', 50) ->> 'teacher_id')::uuid;
    perform set_config('request.jwt.claims', as_o, true);
    begin perform public.set_lesson_teacher(l2, tx); g := 'aceitou'; exception when others then g := 'recusou'; end;
    perform set_config('request.jwt.claims', as_p, true);
    begin perform public.set_lesson_teacher(l2, ta); g := g || '|aceitou'; exception when others then g := g || '|recusou'; end;
    perform set_config('request.jwt.claims', as_o2, true);
    begin perform public.set_lesson_teacher(l2, tx); g := g || '|aceitou'; exception when others then g := g || '|recusou'; end;
    perform set_config('role', 'anon', true);
    begin perform public.set_lesson_teacher(l2, null); g := g || '|aceitou'; exception when others then g := g || '|recusou'; end;
    perform set_config('role', 'authenticated', true);
    perform set_config('request.jwt.claims', as_o, true);
    res := res || array['D10 só o dono da escola escolhe (outra escola, professor e visitante não)', 'recusou|recusou|recusou|recusou', g];

    -- D11 agendamento online: aula a definir ocupa uma vaga; confirmar reserva sem professor
    slug := 'teste-td-' || sfx;
    perform public.save_booking_settings(jsonb_build_object('slug', slug, 'enabled', true, 'whatsapp', '(12) 99999-0000',
      'open_time', '08:00', 'close_time', '12:00', 'weekdays', '[0,1,2,3,4,5,6]'::jsonb,
      'slot_minutes', 60, 'min_notice_hours', 0, 'max_days_ahead', 30, 'hold_hours', 12));
    d := (now() at time zone 'America/Sao_Paulo')::date + 6;
    slot := (d + time '09:00') at time zone 'America/Sao_Paulo';
    l4 := (public.create_private_lesson(null, 'Vaga Ocupada', null, lt60, loc, slot, false, null, null) ->> 'lesson_id')::uuid;
    perform set_config('role', 'none', true);
    g := public.booking_free_capacity(s1, slot, slot + interval '1 hour')::text || '|' ||
         public.booking_free_capacity(s1, slot + interval '1 hour', slot + interval '2 hours')::text;
    perform set_config('role', 'authenticated', true);
    res := res || array['D11 aula a definir ocupa 1 vaga (2 professores: sobra 1 às 9h, 2 às 10h)', '1|2', g];

    perform set_config('request.jwt.claims', '{"role":"anon"}', true); perform set_config('role', 'anon', true);
    base := jsonb_build_object('lesson_type_id', lt60, 'starts_at', slot + interval '1 hour', 'for_whom', 'self', 'level', 'nunca',
                               'weight_kg', 70, 'height_cm', 175, 'has_board', false, 'privacy_ok', true);
    v := public.create_public_booking(slug, base || jsonb_build_object('student_name', 'Carla', 'phone', '(12) 98888-0101'));
    perform set_config('role', 'authenticated', true); perform set_config('request.jwt.claims', as_o, true);
    perform set_config('role', 'none', true);
    bk := (select id from public.public_bookings where school_id = s1 and student_name = 'Carla');
    perform set_config('role', 'authenticated', true);
    v := public.confirm_public_booking(bk, null, 'pix');
    perform set_config('role', 'none', true);
    g := (select status from public.public_bookings where id = bk) || '|' ||
         coalesce((select l.teacher_id::text from public.public_bookings b join public.lessons l on l.id = b.lesson_id where b.id = bk), 'a definir');
    perform set_config('role', 'authenticated', true);
    res := res || array['D12 confirmar reserva online com professor a definir', 'confirmed|a definir', g];

    perform set_config('role', 'none', true);
    raise exception 'KWT42';
  exception when raise_exception then
    if sqlerrm <> 'KWT42' then raise; end if;
  end;
  perform set_config('role', 'none', true);
  perform set_config('request.jwt.claims', '', true);
  for i in 1 .. array_length(res, 1) / 3 loop
    insert into kwmt_t042 (caso, esperado, obtido, status)
    values (res[i*3-2], res[i*3-1], res[i*3], case when res[i*3] is not distinct from res[i*3-1] then 'PASSOU' else 'FALHOU' end);
  end loop;
  insert into kwmt_t042 (caso, esperado, obtido, status)
  select 'FIM nada sobrou (contas|escolas)', '0|0',
         (select count(*) from auth.users where email like '%.' || sfx || '@example.com')::text || '|' ||
         (select count(*) from public.schools where name like '[TESTE-CLAUDE] 042%')::text, null;
  update kwmt_t042 set status = case when obtido = '0|0' then 'PASSOU' else 'FALHOU' end where status is null;
end $t$;
select status, caso, esperado, obtido from kwmt_t042 order by ordem;
