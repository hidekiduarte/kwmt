-- Teste da 044 (só para banco de teste). Dados marcados [TESTE-CLAUDE]; tudo é desfeito no fim.
create temp table if not exists kwmt_t044 (ordem serial, caso text, esperado text, obtido text, status text);
truncate kwmt_t044;
do $t$
declare
  sfx text := substr(md5(random()::text), 1, 8);
  u_o uuid := gen_random_uuid();
  s1 uuid; loc uuid; tg uuid; tr uuid; lt60 uuid; ltk uuid; ltg uuid; v jsonb; g text; slug text; d date; slot timestamptz;
  l1 uuid; l2 uuid; l3 uuid;
  res text[] := '{}';
  as_o text; base jsonb;
begin
  begin
    insert into auth.users (instance_id, id, aud, role, email, raw_user_meta_data, raw_app_meta_data, created_at, updated_at, email_confirmed_at)
    values ('00000000-0000-0000-0000-000000000000', u_o, 'authenticated', 'authenticated', 't44.o.' || sfx || '@example.com', '{}'::jsonb,
            '{"provider":"email","providers":["email"]}'::jsonb, now(), now(), now());
    as_o := json_build_object('sub', u_o, 'email', 't44.o.' || sfx || '@example.com', 'role', 'authenticated')::text;
    perform set_config('role', 'authenticated', true);
    perform set_config('request.jwt.claims', as_o, true);
    s1 := public.create_school('[TESTE-CLAUDE] 044', 'surf_school');
    insert into public.school_locations (school_id, location_name, city, state, is_primary) values (s1, 'Praia', 'Ubatuba', 'SP', true) returning id into loc;
    tg := (public.create_school_teacher('Gustavo T44', 'percentage', 50) ->> 'teacher_id')::uuid;
    tr := (public.create_school_teacher('Renan T44', 'percentage', 50) ->> 'teacher_id')::uuid;
    v := public.set_lesson_prices('[{"kind":"avulsa","audience":"adulto","price":200,"duration_minutes":60},
                                    {"kind":"avulsa","audience":"crianca","price":180,"duration_minutes":60},
                                    {"kind":"grupo","audience":"adulto","price":120,"duration_minutes":60}]'::jsonb);
    select (e->>'lesson_type_id')::uuid into lt60 from jsonb_array_elements(v) e where e->>'kind'='avulsa' and e->>'audience'='adulto' and e->>'lesson_type_id' is not null;
    select (e->>'lesson_type_id')::uuid into ltk from jsonb_array_elements(v) e where e->>'kind'='avulsa' and e->>'audience'='crianca' and e->>'lesson_type_id' is not null;
    select (e->>'lesson_type_id')::uuid into ltg from jsonb_array_elements(v) e where e->>'kind'='grupo' and e->>'audience'='adulto' and e->>'lesson_type_id' is not null;
    perform public.save_teacher_profile(tg, jsonb_build_object('role', 'Head coach', 'show_on_site', true, 'sort_order', 1));
    perform public.save_teacher_profile(tr, jsonb_build_object('role', 'Professor', 'show_on_site', true, 'sort_order', 2));
    slug := 'teste-t44-' || sfx;
    perform public.save_booking_settings(jsonb_build_object('slug', slug, 'enabled', true, 'whatsapp', '(12) 99999-0000',
      'open_time', '08:00', 'close_time', '12:00', 'weekdays', '[0,1,2,3,4,5,6]'::jsonb,
      'slot_minutes', 60, 'min_notice_hours', 0, 'max_days_ahead', 30, 'hold_hours', 12));
    d := (now() at time zone 'America/Sao_Paulo')::date + 3;
    slot := (d + time '09:00') at time zone 'America/Sao_Paulo';
    base := jsonb_build_object('lesson_type_id', lt60, 'for_whom', 'self', 'level', 'nunca',
                               'weight_kg', 70, 'height_cm', 175, 'has_board', false, 'privacy_ok', true);

    -- antes de marcar: tudo igual
    perform set_config('role', 'none', true); g := public.lesson_price(lt60, tg)::text; perform set_config('role', 'authenticated', true);
    res := res || array['P1 sem marcar como especial, o preço é o da escola', '200.00', g];

    -- proprietário marca o Gustavo como especial
    v := public.save_teacher_special(tg, jsonb_build_object('is_special', true,
           'reasons', jsonb_build_array('Treina atletas de competição.', '  ', 'Leitura do mar e posicionamento.'),
           'prices', jsonb_build_array(jsonb_build_object('lesson_type_id', lt60, 'price', '350'),
                                       jsonb_build_object('lesson_type_id', ltk, 'price', ''))));
    g := (v->>'is_special') || '|' || jsonb_array_length(v->'reasons') || '|' ||
         (select e->>'price' from jsonb_array_elements(v->'prices') e where (e->>'lesson_type_id')::uuid = lt60) || '|' ||
         coalesce((select e->>'price' from jsonb_array_elements(v->'prices') e where (e->>'lesson_type_id')::uuid = ltk), 'normal');
    res := res || array['P2 Gustavo especial: 2 motivos (linha vazia sai), adulto R$350, criança no preço normal', 'true|2|350.00|normal', g];

    begin perform public.save_teacher_special(tg, jsonb_build_object('prices', jsonb_build_array(jsonb_build_object('lesson_type_id', ltg, 'price', 300)))); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Preço especial só vale para aula individual%' then 'recusou' else sqlerrm end; end;
    res := res || array['P3 aula em grupo não aceita preço especial', 'recusou', g];

    perform set_config('role', 'none', true);
    g := public.lesson_price(lt60, tg)::text || '|' || public.lesson_price(ltk, tg)::text || '|' || public.lesson_price(lt60, tr)::text || '|' ||
         public.lesson_price(lt60, null)::text || '|' || public.lesson_price(ltg, tg)::text;
    perform set_config('role', 'authenticated', true);
    res := res || array['P4 preços: Gustavo adulto | Gustavo criança | Renan | sem professor | grupo', '350.00|180.00|200.00|200.00|120.00', g];

    -- agendamento do site
    perform set_config('request.jwt.claims', '{"role":"anon"}', true); perform set_config('role', 'anon', true);
    v := public.public_booking_page(slug);
    g := (select string_agg((e->>'name') || ':' || coalesce(e->>'special', '-') || ':' || coalesce(e->'prices'->>lt60::text, '-') || ':' ||
                            coalesce(jsonb_array_length(e->'reasons')::text, '-'), ',' order by e->>'name')
          from jsonb_array_elements(v->'teachers') e);
    res := res || array['P5 página de agendamento mostra o Gustavo especial com preço e motivos; Renan normal', 'Gustavo T44:true:350.00:2,Renan T44:-:-:-', g];

    v := public.create_public_booking(slug, base || jsonb_build_object('starts_at', slot, 'student_name', 'Ana', 'phone', '(12) 98888-0001', 'teacher_id', tg));
    v := public.create_public_booking(slug, base || jsonb_build_object('starts_at', slot, 'student_name', 'Bia', 'phone', '(12) 98888-0002', 'teacher_id', tr));
    v := public.create_public_booking(slug, base || jsonb_build_object('starts_at', slot + interval '1 hour', 'student_name', 'Caio', 'phone', '(12) 98888-0003'));
    perform set_config('role', 'none', true);
    g := (select string_agg(b.student_name || ':' || b.price::text, ',' order by b.student_name) from public.public_bookings b where b.school_id = s1);
    perform set_config('role', 'anon', true);
    res := res || array['P6 reserva com Gustavo R$350; com Renan e "qualquer professor" R$200', 'Ana:350.00,Bia:200.00,Caio:200.00', g];

    begin perform 1 from public.teacher_lesson_prices; g := 'leu';
    exception when others then g := 'bloqueado'; end;
    res := res || array['P7 visitante não lê a tabela de preços direto', 'bloqueado', g];
    begin perform public.save_teacher_special(tg, '{"is_special":false}'::jsonb); g := 'mudou';
    exception when others then g := 'bloqueado'; end;
    res := res || array['P8 visitante não consegue mudar o professor especial', 'bloqueado', g];

    -- proprietário marca aula com o Gustavo (paga) e conclui
    perform set_config('role', 'authenticated', true); perform set_config('request.jwt.claims', as_o, true);
    v := public.create_private_lesson(null, 'Aluno P9', tg, lt60, loc, now() - interval '30 hours', true, 'pix', null);
    l1 := (v->>'lesson_id')::uuid;
    perform set_config('role', 'none', true);
    g := (v->>'price') || '|' || (select amount::text from public.lesson_receipts where lesson_id = l1);
    perform set_config('role', 'authenticated', true);
    res := res || array['P9 aula com o Gustavo: preço e pagamento de R$350', '350.00|350.00', g];

    perform public.confirm_lesson_attendance(l1);
    perform set_config('role', 'none', true);
    g := (select gross_amount::text || '|' || teacher_payout_amount::text from public.lesson_financial_records where lesson_id = l1);
    perform set_config('role', 'authenticated', true);
    res := res || array['P10 aula dada com o Gustavo: R$350 e repasse de 50% = R$175', '350.00|175.00', g];

    l2 := (public.create_private_lesson(null, 'Aluno P11', tr, lt60, loc, now() - interval '50 hours', false, null, null) ->> 'lesson_id')::uuid;
    perform public.confirm_lesson_attendance(l2);
    perform set_config('role', 'none', true);
    g := (select gross_amount::text || '|' || teacher_payout_amount::text from public.lesson_financial_records where lesson_id = l2);
    perform set_config('role', 'authenticated', true);
    res := res || array['P11 aula dada com o Renan continua R$200 (repasse R$100)', '200.00|100.00', g];

    v := public.update_lesson(l2, null, tg, null, null, null, null);
    perform set_config('role', 'none', true);
    g := (select gross_amount::text || '|' || teacher_payout_amount::text from public.lesson_financial_records where lesson_id = l2);
    perform set_config('role', 'authenticated', true);
    res := res || array['P12 trocar a aula dada para o Gustavo recalcula: R$350 / R$175', '350.00|175.00', g];

    -- aula futura com o Gustavo aparece com o preço dele na lista
    l3 := (public.create_private_lesson(null, 'Aluno P13', tg, lt60, loc, now() + interval '5 days', false, null, null) ->> 'lesson_id')::uuid;
    g := (select (e->>'total') from jsonb_array_elements(public.list_private_lessons(50)) e where (e->>'lesson_id')::uuid = l3);
    perform set_config('role', 'none', true);
    g := g || '|' || public.teacher_lesson_payout_estimate(l3)::text;
    perform set_config('role', 'authenticated', true);
    res := res || array['P13 aula marcada com o Gustavo: lista R$350 e repasse previsto R$175', '350.00|175.00', g];

    -- desligar o especial volta ao preço da escola (preços dele ficam guardados)
    v := public.save_teacher_special(tg, '{"is_special": false}'::jsonb);
    perform set_config('role', 'none', true);
    g := public.lesson_price(lt60, tg)::text || '|' ||
         (select e->>'price' from jsonb_array_elements(v->'prices') e where (e->>'lesson_type_id')::uuid = lt60) || '|' ||
         (select gross_amount::text from public.lesson_financial_records where lesson_id = l1);
    res := res || array['P14 desligado: preço volta a R$200, o R$350 fica guardado e a aula dada não muda', '200.00|350.00|350.00', g];

    perform set_config('role', 'none', true);
    raise exception 'KWT44';
  exception when others then
    if sqlerrm <> 'KWT44' then res := res || array['ERRO NA PREPARAÇÃO', '', sqlerrm]; end if;
  end;
  perform set_config('role', 'none', true);
  perform set_config('request.jwt.claims', '', true);
  for i in 1 .. array_length(res, 1) / 3 loop
    insert into kwmt_t044 (caso, esperado, obtido, status)
    values (res[i*3-2], res[i*3-1], res[i*3], case when res[i*3] is not distinct from res[i*3-1] then 'PASSOU' else 'FALHOU' end);
  end loop;
  insert into kwmt_t044 (caso, esperado, obtido, status)
  select 'FIM nada sobrou (contas|escolas)', '0|0',
         (select count(*) from auth.users where email like '%.' || sfx || '@example.com')::text || '|' ||
         (select count(*) from public.schools where name like '[TESTE-CLAUDE] 044%')::text, null;
  update kwmt_t044 set status = case when obtido = '0|0' then 'PASSOU' else 'FALHOU' end where status is null;
end;
$t$;
select status, caso, esperado, obtido from kwmt_t044 order by ordem;
