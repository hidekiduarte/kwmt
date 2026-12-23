-- Testes da 031 (limites maiores no perfil do professor). Tudo num bloco desfeito no fim (KWT31).
create temp table if not exists kwmt_t031 (ordem serial, caso text, esperado text, obtido text, status text);
truncate kwmt_t031;
do $t$
declare
  sfx text := substr(md5(random()::text), 1, 8);
  u_o uuid := gen_random_uuid();
  s1 uuid; ta uuid; v jsonb; g text;
  res text[] := '{}';
  ach jsonb; spec jsonb;
begin
  begin
    insert into auth.users (instance_id, id, aud, role, email, raw_user_meta_data, raw_app_meta_data, created_at, updated_at, email_confirmed_at)
    values ('00000000-0000-0000-0000-000000000000', u_o, 'authenticated', 'authenticated', 'lim.o.' || sfx || '@example.com', '{}'::jsonb,
            '{"provider":"email","providers":["email"]}'::jsonb, now(), now(), now());
    perform set_config('role', 'authenticated', true);
    perform set_config('request.jwt.claims', json_build_object('sub', u_o, 'email', 'lim.o.' || sfx || '@example.com', 'role', 'authenticated')::text, true);
    s1 := public.create_school('[TESTE-CLAUDE] 031', 'surf_school');
    ta := (public.create_school_teacher('Prof Limite', 'fixed_amount', 50) ->> 'teacher_id')::uuid;

    select jsonb_agg('Conquista número ' || i || ' ' || repeat('x', 250)) into ach from generate_series(1, 22) i;
    select jsonb_agg('Especialidade ' || i || repeat('y', 20)) into spec from generate_series(1, 14) i;
    v := public.save_teacher_profile(ta, jsonb_build_object('role', repeat('F', 190), 'bio', repeat('Texto da apresentação. ', 170), 'achievements', ach, 'specialties', spec));
    res := res || array['L1 função com 190 letras fica inteira', '190', char_length(v->>'role')::text];
    res := res || array['L2 apresentação com mais de 3.500 letras fica inteira', 'true', (char_length(v->>'bio') > 3500)::text];
    res := res || array['L3 até 20 conquistas de até 300 letras', '20|true', jsonb_array_length(v->'achievements') || '|' || (char_length(v->'achievements'->>0) > 250)::text];
    res := res || array['L4 até 12 especialidades de até 40 letras', '12|35', jsonb_array_length(v->'specialties') || '|' || char_length(v->'specialties'->>0)];
    v := public.save_teacher_profile(ta, jsonb_build_object('role', repeat('G', 260), 'bio', repeat('z', 5000)));
    res := res || array['L5 texto maior que o limite é cortado no limite (sem erro)', '200|4000', char_length(v->>'role') || '|' || char_length(v->>'bio')];
    perform set_config('role', 'none', true);
    raise exception 'KWT31';
  exception when raise_exception then
    if sqlerrm <> 'KWT31' then raise; end if;
  end;
  perform set_config('role', 'none', true);
  perform set_config('request.jwt.claims', '', true);
  for i in 1 .. array_length(res, 1) / 3 loop
    insert into kwmt_t031 (caso, esperado, obtido, status)
    values (res[i*3-2], res[i*3-1], res[i*3], case when res[i*3] is not distinct from res[i*3-1] then 'PASSOU' else 'FALHOU' end);
  end loop;
  insert into kwmt_t031 (caso, esperado, obtido, status)
  select 'FIM nada sobrou (contas|escolas)', '0|0',
         (select count(*) from auth.users where email like '%.' || sfx || '@example.com')::text || '|' ||
         (select count(*) from public.schools where name like '[TESTE-CLAUDE] 031%')::text, null;
  update kwmt_t031 set status = case when obtido = '0|0' then 'PASSOU' else 'FALHOU' end where status is null;
end $t$;
select status, caso, esperado, obtido from kwmt_t031 order by ordem;
