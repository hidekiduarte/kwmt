create temp table if not exists kwmt_t040 (ordem serial, caso text, esperado text, obtido text, status text);
truncate kwmt_t040;
do $t$
declare
  sfx text := substr(md5(random()::text), 1, 8);
  u_o uuid := gen_random_uuid();
  s1 uuid; loc uuid; ta uuid; lt60 uuid;
  st1 uuid; pk1 uuid; st2 uuid; pk2 uuid; st3 uuid; pk3 uuid; st4 uuid; pk4 uuid; st5 uuid; pk5 uuid;
  l1 uuid; l2 uuid; l3 uuid; l4 uuid;
  v jsonb; g text; n integer;
  res text[] := '{}';
  as_o text;
  sp_today date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  begin
    insert into auth.users (instance_id, id, aud, role, email, raw_user_meta_data, raw_app_meta_data, created_at, updated_at, email_confirmed_at)
    values ('00000000-0000-0000-0000-000000000000', u_o, 'authenticated', 'authenticated', 'pv.o.' || sfx || '@example.com', '{}'::jsonb,
            '{"provider":"email","providers":["email"]}'::jsonb, now(), now(), now());
    as_o := json_build_object('sub', u_o, 'email', 'pv.o.' || sfx || '@example.com', 'role', 'authenticated')::text;
    perform set_config('role', 'authenticated', true);
    perform set_config('request.jwt.claims', as_o, true);
    s1 := public.create_school('[TESTE-CLAUDE] 040', 'surf_school');
    insert into public.school_locations (school_id, location_name, city, state, is_primary) values (s1, 'Praia', 'Ubatuba', 'SP', true) returning id into loc;
    ta := (public.create_school_teacher('Prof Pacote', 'fixed_amount', 70) ->> 'teacher_id')::uuid;
    perform public.set_teacher_rates(ta, '[{"kind":"avulsa","payout_type":"fixed_amount","payout_value":70},{"kind":"pacote","payout_type":"fixed_amount","payout_value":40},{"kind":"grupo","payout_type":"fixed_amount","payout_value":90}]'::jsonb);
    v := public.set_lesson_prices('[{"kind":"avulsa","audience":"adulto","price":200,"duration_minutes":60}]'::jsonb);
    select (e->>'lesson_type_id')::uuid into lt60 from jsonb_array_elements(v) e where e->>'kind'='avulsa';

    -- P1 pacote novo: vale 6 meses da compra, até o fim do dia (SP)
    v := public.create_student_package('Aluno Seis Meses', 100, 10, true, 'pix', sp_today);
    st1 := (v->>'student_id')::uuid; pk1 := (v->>'student_package_id')::uuid;
    perform set_config('role', 'none', true);
    g := (select to_char(expires_at at time zone 'America/Sao_Paulo', 'YYYY-MM-DD HH24:MI:SS') from public.student_packages where id = pk1);
    perform set_config('role', 'authenticated', true);
    res := res || array['P1 pacote novo vale 6 meses da compra, até 23:59:59', to_char((sp_today + interval '6 months')::date, 'YYYY-MM-DD') || ' 23:59:59', g];
    res := res || array['P1b a resposta da criação já traz a validade', 'sim', case when v ? 'expires_at' and v->>'expires_at' is not null then 'sim' else 'nao' end];

    -- P2 compra lançada com data antiga (8 meses): conta 6 meses a partir de hoje
    v := public.create_student_package('Aluno Data Antiga', 100, 5, true, 'pix', sp_today - 240);
    pk2 := (v->>'student_package_id')::uuid;
    perform set_config('role', 'none', true);
    g := (select to_char(expires_at at time zone 'America/Sao_Paulo', 'YYYY-MM-DD') from public.student_packages where id = pk2);
    perform set_config('role', 'authenticated', true);
    res := res || array['P2 compra antiga (6 meses já passaram): vale 6 meses a partir de hoje', to_char((sp_today + interval '6 months')::date, 'YYYY-MM-DD'), g];

    -- P3 aula dada dentro da validade, marcada como realizada depois que o pacote venceu
    v := public.create_student_package('Aluno Venceu', 100, 4, true, 'pix', sp_today);
    st3 := (v->>'student_id')::uuid; pk3 := (v->>'student_package_id')::uuid;
    perform set_config('role', 'none', true);
    insert into public.lessons (school_id, student_id, teacher_id, starts_at, ends_at, status, lesson_type_id, student_package_id, location_id)
    values (s1, st3, ta, now() - interval '30 hours', now() - interval '29 hours', 'scheduled', lt60, pk3, loc) returning id into l1;
    update public.student_packages set expires_at = now() - interval '2 hours' where id = pk3;   -- venceu depois da aula
    perform set_config('role', 'authenticated', true);
    v := public.complete_past_lessons(array[l1]);
    perform set_config('role', 'none', true);
    g := (v->>'done') || '|' || jsonb_array_length(v->'failed') || '|' || (select status from public.lessons where id = l1) || '|' ||
         (select lessons_used::text from public.student_packages where id = pk3);
    perform set_config('role', 'authenticated', true);
    res := res || array['P3 aula dentro da validade pode virar realizada mesmo depois do vencimento', '1|0|completed|1', g];

    -- P4 pacote cancelado com aula que já aconteceu: o automático não mexe, o botão do dono registra
    v := public.create_student_package('Aluno Cancelado', 180, 10, true, 'pix', sp_today);
    st4 := (v->>'student_id')::uuid; pk4 := (v->>'student_package_id')::uuid;
    perform set_config('role', 'none', true);
    insert into public.lessons (school_id, student_id, teacher_id, starts_at, ends_at, status, lesson_type_id, student_package_id, location_id)
    values (s1, st4, ta, now() - interval '50 hours', now() - interval '49 hours', 'scheduled', lt60, pk4, loc) returning id into l2;
    update public.student_packages set status = 'cancelled' where id = pk4;
    n := public.auto_complete_past_lessons();
    g := (select status from public.lessons where id = l2);
    perform set_config('role', 'authenticated', true);
    res := res || array['P4 automático deixa a aula de pacote cancelado para o dono decidir', 'scheduled', g];

    v := public.complete_past_lessons(array[l2]);
    perform set_config('role', 'none', true);
    g := (v->>'done') || '|' || jsonb_array_length(v->'failed') || '|' || (select status from public.lessons where id = l2) || '|' ||
         (select lessons_used || '/' || lessons_purchased || ' ' || status from public.student_packages where id = pk4) || '|' ||
         (select teacher_payout_amount::text from public.lesson_financial_records where lesson_id = l2);
    perform set_config('role', 'authenticated', true);
    res := res || array['P5 botão do dono: aula vira realizada, desconta 1, pacote volta a cancelado, professor recebe R$40',
                        '1|0|completed|1/10 cancelled|40.00', g];

    -- P6 último crédito de um pacote cancelado: fica "completed" (todas usadas)
    v := public.create_student_package('Aluno Uma Aula', 100, 1, true, 'pix', sp_today);
    st5 := (v->>'student_id')::uuid; pk5 := (v->>'student_package_id')::uuid;
    perform set_config('role', 'none', true);
    insert into public.lessons (school_id, student_id, teacher_id, starts_at, ends_at, status, lesson_type_id, student_package_id, location_id)
    values (s1, st5, ta, now() - interval '10 hours', now() - interval '9 hours', 'scheduled', lt60, pk5, loc) returning id into l3;
    update public.student_packages set status = 'cancelled' where id = pk5;
    perform set_config('role', 'authenticated', true);
    v := public.complete_past_lessons(array[l3]);
    perform set_config('role', 'none', true);
    g := (v->>'done') || '|' || (select status from public.lessons where id = l3) || '|' ||
         (select lessons_used || '/' || lessons_purchased || ' ' || status from public.student_packages where id = pk5);
    perform set_config('role', 'authenticated', true);
    res := res || array['P6 última aula de pacote cancelado: realizada e pacote fica completo', '1|completed|1/1 completed', g];

    -- P7 a reabertura não serve para mexer em contador nem em valor
    perform set_config('role', 'none', true);
    perform set_config('kwmt.package_reopen', pk4::text, true);
    begin
      update public.student_packages set status = 'active', lessons_used = 0 where id = pk4; g := 'aceitou';
    exception when others then g := 'recusou';
    end;
    begin
      update public.student_packages set status = 'active', contracted_amount = 1 where id = pk4; g := g || '|aceitou';
    exception when others then g := g || '|recusou';
    end;
    perform set_config('kwmt.package_reopen', '', true);
    begin
      update public.student_packages set status = 'active' where id = pk4; g := g || '|aceitou';
    exception when others then g := g || '|recusou';
    end;
    perform set_config('role', 'authenticated', true);
    res := res || array['P7 reabertura só muda status; sem a chave, pacote cancelado não reabre', 'recusou|recusou|recusou', g];

    -- P8 remover aluno com aula passada ainda agendada é recusado com explicação
    v := public.create_student_package('Aluno Remover', 100, 4, true, 'pix', sp_today);
    perform set_config('role', 'none', true);
    insert into public.lessons (school_id, student_id, teacher_id, starts_at, ends_at, status, lesson_type_id, student_package_id, location_id)
    values (s1, (v->>'student_id')::uuid, ta, now() - interval '4 hours', now() - interval '3 hours', 'scheduled', lt60, (v->>'student_package_id')::uuid, loc)
    returning id into l4;
    perform set_config('role', 'authenticated', true);
    -- (041) remover o aluno cancela a aula passada que estava "agendada": ela sai de "Aulas que já passaram"
    g := public.remove_student((v->>'student_id')::uuid) ->> 'lessons_cancelled';
    perform set_config('role', 'none', true);
    g := g || '|' || (select status from public.lessons where id = l4) || '|' ||
         (select count(*)::text from public.lessons where school_id = s1 and status = 'scheduled' and ends_at <= now() and student_id = (v->>'student_id')::uuid) || '|' ||
         (select status from public.student_packages where id = (v->>'student_package_id')::uuid);
    perform set_config('role', 'authenticated', true);
    res := res || array['P8 remover aluno: aula passada não realizada vira cancelada e some da lista; pacote encerrado', '1|cancelled|0|cancelled', g];
    -- aula futura continua impedindo a remoção
    v := public.create_student_package('Aluno Futuro', 100, 4, true, 'pix', sp_today);
    perform public.create_private_lesson((v->>'student_id')::uuid, null, ta, lt60, loc, now() + interval '3 days', false, null, null);
    begin perform public.remove_student((v->>'student_id')::uuid); g := 'aceitou';
    exception when others then g := case when sqlerrm ilike '%aula(s) marcada(s)%' then 'recusou' else 'erro: ' || sqlerrm end; end;
    res := res || array['P8b aula futura ainda impede a remoção', 'recusou', g];

    -- P9 mensagens
    perform set_config('role', 'none', true);
    res := res || array['P9 motivo claro para pacote cancelado', 'sim',
                        case when public.complete_lesson_reason('Student package was cancelled') ilike 'O pacote desta aula foi cancelado%' then 'sim' else 'nao' end];
    perform set_config('role', 'authenticated', true);

    -- P10 ajustar continua podendo tirar a validade
    v := public.adjust_student_package(pk1, 10, 1000, null, true);
    perform set_config('role', 'none', true);
    g := coalesce((select expires_at::text from public.student_packages where id = pk1), 'sem validade');
    perform set_config('role', 'authenticated', true);
    res := res || array['P10 dono ainda pode deixar "sem validade" em Ajustar', 'sem validade', g];

    perform set_config('role', 'none', true);
    raise exception 'KWT40';
  exception when raise_exception then
    if sqlerrm <> 'KWT40' then raise; end if;
  end;
  perform set_config('role', 'none', true);
  perform set_config('request.jwt.claims', '', true);
  for i in 1 .. array_length(res, 1) / 3 loop
    insert into kwmt_t040 (caso, esperado, obtido, status)
    values (res[i*3-2], res[i*3-1], res[i*3], case when res[i*3] is not distinct from res[i*3-1] then 'PASSOU' else 'FALHOU' end);
  end loop;
  insert into kwmt_t040 (caso, esperado, obtido, status)
  select 'FIM nada sobrou (contas|escolas)', '0|0',
         (select count(*) from auth.users where email like '%.' || sfx || '@example.com')::text || '|' ||
         (select count(*) from public.schools where name like '[TESTE-CLAUDE] 040%')::text, null;
  update kwmt_t040 set status = case when obtido = '0|0' then 'PASSOU' else 'FALHOU' end where status is null;
end $t$;
select status, caso, esperado, obtido from kwmt_t040 order by ordem;
