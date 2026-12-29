-- Teste da 043 (só para banco de teste). Dados marcados [TESTE-CLAUDE].
create temp table if not exists kwmt_t043 (ordem serial, caso text, esperado text, obtido text, status text);
truncate kwmt_t043;
do $t$
declare
  sfx text := substr(md5(random()::text), 1, 8);
  u_o uuid := gen_random_uuid(); u_s uuid := gen_random_uuid();
  s1 uuid; loc uuid; ta uuid; lt60 uuid; lt30 uuid; st uuid; v jsonb; g text; slug text; d date; slot timestamptz;
  res text[] := '{}';
  as_o text; as_s text; base jsonb; antes integer;
begin
  begin
    insert into auth.users (instance_id, id, aud, role, email, raw_user_meta_data, raw_app_meta_data, created_at, updated_at, email_confirmed_at)
    values ('00000000-0000-0000-0000-000000000000', u_o, 'authenticated', 'authenticated', 't43.o.' || sfx || '@example.com', '{}'::jsonb,
            '{"provider":"email","providers":["email"]}'::jsonb, now(), now(), now()),
           ('00000000-0000-0000-0000-000000000000', u_s, 'authenticated', 'authenticated', 't43.s.' || sfx || '@example.com', '{}'::jsonb,
            '{"provider":"email","providers":["email"]}'::jsonb, now(), now(), now());
    as_o := json_build_object('sub', u_o, 'email', 't43.o.' || sfx || '@example.com', 'role', 'authenticated')::text;
    as_s := json_build_object('sub', u_s, 'email', 't43.s.' || sfx || '@example.com', 'role', 'authenticated')::text;
    perform set_config('role', 'authenticated', true);
    perform set_config('request.jwt.claims', as_o, true);
    s1 := public.create_school('[TESTE-CLAUDE] 043', 'surf_school');
    insert into public.school_locations (school_id, location_name, city, state, is_primary) values (s1, 'Praia', 'Ubatuba', 'SP', true) returning id into loc;
    ta := (public.create_school_teacher('Prof T43', 'fixed_amount', 70) ->> 'teacher_id')::uuid;
    -- como na tela de Ajustes: primeiro a aula de 1 hora, depois "+ Outra duração" de 30 min
    v := public.set_lesson_prices('[{"kind":"avulsa","audience":"adulto","price":200,"duration_minutes":60}]'::jsonb);
    select (e->>'lesson_type_id')::uuid into lt60 from jsonb_array_elements(v) e
      where e->>'kind' = 'avulsa' and e->>'audience' = 'adulto' and e->>'lesson_type_id' is not null;
    v := public.set_lesson_prices(jsonb_build_array(
      jsonb_build_object('kind','avulsa','audience','adulto','lesson_type_id',lt60,'price',200,'duration_minutes',60),
      jsonb_build_object('kind','avulsa','audience','adulto','lesson_type_id','','price',100,'duration_minutes',30)));
    select (e->>'lesson_type_id')::uuid into lt30 from jsonb_array_elements(v) e
      where e->>'kind' = 'avulsa' and e->>'audience' = 'adulto' and (e->>'duration_minutes')::int = 30 and e->>'lesson_type_id' is not null;
    slug := 'teste-t43-' || sfx;
    perform public.save_booking_settings(jsonb_build_object('slug', slug, 'enabled', true, 'whatsapp', '(12) 99999-0000',
      'open_time', '08:00', 'close_time', '12:00', 'weekdays', '[0,1,2,3,4,5,6]'::jsonb,
      'slot_minutes', 60, 'min_notice_hours', 0, 'max_days_ahead', 30, 'hold_hours', 12));
    d := (now() at time zone 'America/Sao_Paulo')::date + 3;
    slot := (d + time '09:00') at time zone 'America/Sao_Paulo';
    base := jsonb_build_object('starts_at', slot, 'for_whom', 'self', 'level', 'nunca',
                               'weight_kg', 70, 'height_cm', 175, 'has_board', false, 'privacy_ok', true);

    -- 1) visitante (agendamento público)
    perform set_config('request.jwt.claims', '{"role":"anon"}', true); perform set_config('role', 'anon', true);
    begin perform public.create_public_booking(slug, base || jsonb_build_object('lesson_type_id', lt30, 'student_name', 'Rui', 'phone', '(12) 98888-1111')); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Aula de 30 minutos só pode ser marcada pela escola%' then 'recusou' else sqlerrm end; end;
    res := res || array['T1 visitante NÃO consegue pedir aula de 30 min', 'recusou', g];

    begin perform public.create_public_booking(slug, base || jsonb_build_object('lesson_type_id', lt60, 'student_name', 'Lia', 'phone', '(12) 98888-2222')); g := 'aceitou';
    exception when others then g := sqlerrm; end;
    res := res || array['T2 visitante continua pedindo aula de 1 hora', 'aceitou', g];

    -- 2) aluno com conta (área do aluno)
    perform set_config('role', 'none', true);
    insert into public.students (school_id, name) values (s1, 'Aluno T43') returning id into st;
    insert into public.student_accounts (user_id, school_id, student_id, active) values (u_s, s1, st, true);
    perform set_config('role', 'authenticated', true); perform set_config('request.jwt.claims', as_s, true);
    begin perform public.request_student_booking(ta, lt30, loc, slot + interval '1 hour'); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Aula de 30 minutos só pode ser marcada pela escola%' then 'recusou' else sqlerrm end; end;
    res := res || array['T3 aluno NÃO consegue pedir aula de 30 min', 'recusou', g];

    begin perform public.request_student_booking(ta, lt60, loc, slot + interval '2 hours'); g := 'aceitou';
    exception when others then g := sqlerrm; end;
    res := res || array['T4 aluno continua pedindo aula de 1 hora', 'aceitou', g];

    -- 3) proprietário marca aula de 30 min para o professor
    perform set_config('request.jwt.claims', as_o, true);
    begin perform public.create_private_lesson(null, 'Aluno 30', ta, lt30, loc, slot + interval '3 hours', false, null, null); g := 'aceitou';
    exception when others then g := sqlerrm; end;
    res := res || array['T5 proprietário marca aula de 30 min normalmente', 'aceitou', g];

    -- 4) preço de 30 min continua salvo (nada apagado)
    perform set_config('role', 'none', true);
    select count(*) into antes from public.lesson_types where school_id = s1 and duration_minutes = 30 and active;
    res := res || array['T6 o tipo de aula de 30 min continua salvo e ativo', '1', antes::text];

    perform set_config('role', 'none', true);
    raise exception 'KWT43';
  exception when others then
    if sqlerrm <> 'KWT43' then res := res || array['ERRO NA PREPARAÇÃO', '', sqlerrm]; end if;
  end;
  perform set_config('role', 'none', true);
  perform set_config('request.jwt.claims', '', true);
  for i in 1 .. array_length(res, 1) / 3 loop
    insert into kwmt_t043 (caso, esperado, obtido, status)
    values (res[i*3-2], res[i*3-1], res[i*3], case when res[i*3] is not distinct from res[i*3-1] then 'PASSOU' else 'FALHOU' end);
  end loop;
  insert into kwmt_t043 (caso, esperado, obtido, status)
  select 'FIM nada sobrou (contas|escolas)', '0|0',
         (select count(*) from auth.users where email like '%.' || sfx || '@example.com')::text || '|' ||
         (select count(*) from public.schools where name like '[TESTE-CLAUDE] 043%')::text, null;
  update kwmt_t043 set status = case when obtido = '0|0' then 'PASSOU' else 'FALHOU' end where status is null;
end;
$t$;
select status, caso, esperado, obtido from kwmt_t043 order by ordem;
