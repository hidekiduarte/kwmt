-- Testes da 030 (aba Professores e vitrine completa). Tudo num bloco que termina com erro de propósito (KWT30).
create temp table if not exists kwmt_t030 (ordem serial, caso text, esperado text, obtido text, status text);
truncate kwmt_t030;
do $t$
declare
  sfx text := substr(md5(random()::text), 1, 8);
  u_o uuid := gen_random_uuid(); u_o2 uuid := gen_random_uuid(); u_p uuid := gen_random_uuid();
  s1 uuid; ta uuid; tb uuid; tc uuid;
  v jsonb; h jsonb; g text;
  res text[] := '{}';
  as_o text; as_o2 text; as_p text;
  y integer := date_part('year', now() at time zone 'America/Sao_Paulo')::integer;
begin
  begin
    insert into auth.users (instance_id, id, aud, role, email, raw_user_meta_data, raw_app_meta_data, created_at, updated_at, email_confirmed_at)
    select '00000000-0000-0000-0000-000000000000', x.id, 'authenticated', 'authenticated', x.e, '{}'::jsonb,
           '{"provider":"email","providers":["email"]}'::jsonb, now(), now(), now()
    from (values (u_o, 'tch.o.' || sfx || '@example.com'), (u_o2, 'tch.o2.' || sfx || '@example.com'), (u_p, 'tch.p.' || sfx || '@example.com')) x(id, e);
    as_o := json_build_object('sub', u_o, 'email', 'tch.o.' || sfx || '@example.com', 'role', 'authenticated')::text;
    as_o2 := json_build_object('sub', u_o2, 'email', 'tch.o2.' || sfx || '@example.com', 'role', 'authenticated')::text;
    as_p := json_build_object('sub', u_p, 'email', 'tch.p.' || sfx || '@example.com', 'role', 'authenticated')::text;

    perform set_config('role', 'authenticated', true);
    perform set_config('request.jwt.claims', as_o, true);
    s1 := public.create_school('[TESTE-CLAUDE] 030', 'surf_school');
    ta := (public.create_school_teacher('Gustavo T', 'fixed_amount', 100) ->> 'teacher_id')::uuid;
    tb := (public.create_school_teacher('Allan T', 'fixed_amount', 70) ->> 'teacher_id')::uuid;
    tc := (public.create_school_teacher('Sem Perfil T', 'fixed_amount', 50) ->> 'teacher_id')::uuid;
    perform public.set_teacher_rates(tb, '[{"kind":"avulsa","payout_type":"fixed_amount","payout_value":70},{"kind":"pacote","payout_type":"percentage","payout_value":40}]'::jsonb);

    h := public.list_teacher_profiles();
    res := res || array['T1 lista os 3 professores, sem perfil ainda', '3|false|[]',
                        jsonb_array_length(h) || '|' || (h->0->>'show_on_site') || '|' || (h->0->'specialties')::text];
    g := (select (x->'rates'->'pacote'->>'payout_type') || '|' || (x->'rates'->'avulsa'->>'payout_value')::numeric(10,2)::text from jsonb_array_elements(h) x where (x->>'teacher_id')::uuid = tb);
    res := res || array['T2 lista traz os valores do professor', 'percentage|70.00', g];

    v := public.save_teacher_profile(ta, jsonb_build_object(
      'name', ' Gustavo  Lucas ', 'role', 'Head coach', 'birth_date', (make_date(y - 40, 1, 1))::text, 'surfing_since', (y - 30)::text,
      'bio', E'Coach profissional.\n\n\n\nFamília no surf desde os anos 70.', 'specialties', '["Pranchinha","Longboard","Pranchinha","  "]'::jsonb,
      'achievements', '["Coach de atletas profissionais"]'::jsonb, 'instagram', '@gustavolucascoach', 'show_on_site', true, 'sort_order', 1));
    res := res || array['T3 salva perfil (nome limpo, idade, anos de surf, sem repetidos)',
                        'Gustavo Lucas|40|30|["Pranchinha", "Longboard"]|gustavolucascoach|true',
                        (v->>'name') || '|' || (v->>'age') || '|' || (v->>'surf_years') || '|' || (v->'specialties')::text || '|' || (v->>'instagram') || '|' || (v->>'show_on_site')];
    res := res || array['T4 apresentação sem linhas em branco demais', E'Coach profissional.\n\nFamília no surf desde os anos 70.', v->>'bio'];

    begin perform public.save_teacher_profile(tb, '{"surfing_since":"1800"}'::jsonb); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Em "surfa desde"%' then 'recusou' else sqlerrm end; end;
    res := res || array['T5 ano de início inválido é recusado', 'recusou', g];
    begin perform public.save_teacher_profile(tb, jsonb_build_object('birth_date', (now()::date)::text)); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Confira a data de nascimento%' then 'recusou' else sqlerrm end; end;
    res := res || array['T6 nascimento impossível é recusado', 'recusou', g];
    begin perform public.save_teacher_profile(tb, '{"birth_date":"1990-05-10","surfing_since":"1985"}'::jsonb); g := 'aceitou';
    exception when others then g := case when sqlerrm like '%antes do nascimento%' then 'recusou' else sqlerrm end; end;
    res := res || array['T7 começou a surfar antes de nascer: recusado', 'recusou', g];
    begin perform public.save_teacher_profile(tb, '{"instagram":"nome com espaço"}'::jsonb); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Instagram inválido%' then 'recusou' else sqlerrm end; end;
    res := res || array['T8 Instagram inválido é recusado', 'recusou', g];
    begin perform public.save_teacher_profile(tb, '{"photo":"00000000-0000-0000-0000-000000000000/foto.jpg"}'::jsonb); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Foto inválida%' then 'recusou' else sqlerrm end; end;
    res := res || array['T9 foto de fora da pasta da escola é recusada', 'recusou', g];
    begin perform public.save_teacher_profile(tb, '{"name":" "}'::jsonb); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Escreva o nome%' then 'recusou' else sqlerrm end; end;
    res := res || array['T10 nome vazio é recusado', 'recusou', g];
    v := public.save_teacher_profile(tb, jsonb_build_object('role', 'Instrutor', 'photo', s1::text || '/allan.jpg', 'show_on_site', true, 'sort_order', 2));
    res := res || array['T11 foto da própria escola aceita; nome continua o mesmo', 'Allan T|' || s1::text || '/allan.jpg', (v->>'name') || '|' || (v->>'photo')];

    -- vitrine com as partes novas
    perform public.save_showcase(jsonb_build_object('enabled', true, 'slug', 'teste-030-' || sfx, 'content', jsonb_build_object(
      'headline', 'Surf com quem vive o surf', 'about_title', 'Quem é Gustavo Lucas', 'about_photo', s1::text || '/gustavo.jpg',
      'team_title', 'Nossa equipe', 'site_title', 'Como funciona',
      'site_steps', '[{"title":"Escolha a aula","text":"Veja os horários"},{"title":"  "}]'::jsonb,
      'shop', jsonb_build_object('title', 'Pranchas', 'text', 'Venda e consultoria.', 'brands', '[{"name":"DHD"},"Lost",{"name":""},{"name":"Surface"}]'::jsonb))));
    v := public.get_showcase();
    res := res || array['T12 vitrine guarda foto do Gustavo, passos e marcas (limpos)',
                        s1::text || '/gustavo.jpg|1|DHD,Lost,Surface|Pranchas|Nossa equipe',
                        (v->'content'->>'about_photo') || '|' || jsonb_array_length(v->'content'->'site_steps') || '|' ||
                        (select string_agg(b->>'name', ',') from jsonb_array_elements(v->'content'->'shop'->'brands') b) || '|' ||
                        (v->'content'->'shop'->>'title') || '|' || (v->'content'->>'team_title')];
    begin perform public.save_showcase(jsonb_build_object('enabled', false, 'slug', 'teste-030-' || sfx, 'content', jsonb_build_object('about_photo', 'outra/escola.jpg'))); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Foto inválida%' then 'recusou' else sqlerrm end; end;
    res := res || array['T13 foto do Gustavo de fora da escola é recusada', 'recusou', g];

    -- página pública (sem login): equipe marcada, em ordem, sem dados de quem não está marcado
    perform set_config('role', 'anon', true);
    perform set_config('request.jwt.claims', '', true);
    h := public.public_school_page('teste-030-' || sfx);
    res := res || array['T14 página pública mostra a equipe marcada, na ordem',
                        'Gustavo Lucas,Allan T|40|30|Head coach',
                        (select string_agg(x->>'name', ',') from jsonb_array_elements(h->'teachers') x) || '|' ||
                        (h->'teachers'->0->>'age') || '|' || (h->'teachers'->0->>'surf_years') || '|' || (h->'teachers'->0->>'role')];
    res := res || array['T15 página pública não mostra data de nascimento nem valores', 'false|false',
                        ((h->'teachers')::text like '%birth%')::text || '|' || ((h->'teachers')::text like '%payout%')::text];
    res := res || array['T16 página pública traz marcas e passos', '3|1', jsonb_array_length(h->'content'->'shop'->'brands') || '|' || jsonb_array_length(h->'content'->'site_steps')];
    begin perform public.list_teacher_profiles(); g := 'aceitou';
    exception when insufficient_privilege then g := 'sem permissão'; when others then g := sqlerrm; end;
    res := res || array['T17 visitante não lista professores', 'sem permissão', g];
    perform set_config('role', 'authenticated', true);

    perform set_config('request.jwt.claims', as_o, true);
    perform public.save_teacher_profile(tb, jsonb_build_object('role', 'Instrutor', 'show_on_site', false));
    perform set_config('role', 'anon', true);
    perform set_config('request.jwt.claims', '', true);
    h := public.public_school_page('teste-030-' || sfx);
    res := res || array['T18 desmarcar tira o professor da página', 'Gustavo Lucas', (select string_agg(x->>'name', ',') from jsonb_array_elements(h->'teachers') x)];
    perform set_config('role', 'authenticated', true);

    perform set_config('request.jwt.claims', as_o, true);
    begin insert into public.teacher_profiles (school_id, teacher_id) values (s1, tc); g := 'aceitou';
    exception when insufficient_privilege then g := 'sem permissão'; when others then g := sqlerrm; end;
    res := res || array['T19 perfil só muda pela função', 'sem permissão', g];
    perform public.remove_school_teacher(tc);
    res := res || array['T20 professor excluído some da lista', '2', jsonb_array_length(public.list_teacher_profiles())::text];

    perform set_config('request.jwt.claims', as_o2, true);
    perform public.create_school('[TESTE-CLAUDE] 030b', 'surf_school');
    begin perform public.save_teacher_profile(ta, '{"role":"x"}'::jsonb); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Professor não encontrado%' then 'recusou' else sqlerrm end; end;
    res := res || array['T21 outra escola não mexe no professor', 'recusou', g];
    res := res || array['T22 outra escola vê lista vazia', '0', jsonb_array_length(public.list_teacher_profiles())::text];

    perform set_config('request.jwt.claims', as_p, true);
    begin perform public.list_teacher_profiles(); g := 'aceitou';
    exception when others then g := case when sqlerrm like '%proprietária%' then 'recusou' else sqlerrm end; end;
    res := res || array['T23 quem não é dono não vê', 'recusou', g];
    perform set_config('role', 'none', true);

    raise exception 'KWT30';
  exception when raise_exception then
    if sqlerrm <> 'KWT30' then raise; end if;
  end;
  perform set_config('role', 'none', true);
  perform set_config('request.jwt.claims', '', true);
  for i in 1 .. array_length(res, 1) / 3 loop
    insert into kwmt_t030 (caso, esperado, obtido, status)
    values (res[i*3-2], res[i*3-1], res[i*3], case when res[i*3] is not distinct from res[i*3-1] then 'PASSOU' else 'FALHOU' end);
  end loop;
  insert into kwmt_t030 (caso, esperado, obtido, status)
  select 'FIM nada sobrou (contas|escolas)', '0|0',
         (select count(*) from auth.users where email like '%.' || sfx || '@example.com')::text || '|' ||
         (select count(*) from public.schools where name like '[TESTE-CLAUDE] 030%')::text, null;
  update kwmt_t030 set status = case when obtido = '0|0' then 'PASSOU' else 'FALHOU' end where status is null;
end $t$;
select status, caso, esperado, obtido from kwmt_t030 order by ordem;
