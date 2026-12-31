create temp table if not exists kwmt_t046 (ordem serial, caso text, esperado text, obtido text, status text);
truncate kwmt_t046;
do $t$
declare
  sfx text := substr(md5(random()::text), 1, 8);
  u_o uuid := gen_random_uuid(); u_x uuid := gen_random_uuid();
  s1 uuid; ta uuid; st uuid; c_t text; c_s text; c_o text;
  v jsonb; g text;
  res text[] := '{}';
  as_o text;
  e_t text := 'prof.' || sfx || '@example.com';
begin
  begin
    insert into auth.users (instance_id, id, aud, role, email, raw_user_meta_data, raw_app_meta_data, created_at, updated_at, email_confirmed_at)
    values ('00000000-0000-0000-0000-000000000000', u_o, 'authenticated', 'authenticated', 'ie.o.' || sfx || '@example.com', '{}'::jsonb,
            '{"provider":"email","providers":["email"]}'::jsonb, now(), now(), now());
    as_o := json_build_object('sub', u_o, 'email', 'ie.o.' || sfx || '@example.com', 'role', 'authenticated')::text;
    perform set_config('role', 'authenticated', true);
    perform set_config('request.jwt.claims', as_o, true);
    s1 := public.create_school('[TESTE-CLAUDE] 046 Escola Maré', 'surf_school');
    ta := (public.create_school_teacher('Bruno Lima', 'fixed_amount', 70) ->> 'teacher_id')::uuid;
    c_t := public.create_teacher_access_invite(ta, upper(e_t));
    v := public.create_student_package('Lia Mar', 100, 4, true, 'pix', (now() at time zone 'America/Sao_Paulo')::date);
    st := (v->>'student_id')::uuid;
    c_s := public.create_student_access_invite(st, 'lia.' || sfx || '@example.com');
    v := to_jsonb(public.create_owner_access_invite('socia.' || sfx || '@example.com', 'Evelyn'));
    c_o := coalesce(v->>'code', v #>> '{}');

    -- I1 prévia (visitante sem conta): escola, papel, nome, e-mail escondido — com o código cheio de traços e minúsculo
    perform set_config('request.jwt.claims', '{"role":"anon"}', true); perform set_config('role', 'anon', true);
    v := public.invite_preview(lower(substr(c_t, 1, 4) || '-' || substr(c_t, 5, 4) || ' ' || substr(c_t, 9, 4)));
    g := (v->>'ok') || '|' || (v->>'kind') || '|' || (v->>'school') || '|' || (v->>'person') || '|' ||
         case when (v->>'email_hint') like 'p%@example.com' and position(e_t in v::text) = 0 then 'e-mail escondido' else coalesce(v->>'email_hint', '-') end;
    res := res || array['I1 prévia do convite de professor para quem ainda não tem conta', 'true|teacher|[TESTE-CLAUDE] 046 Escola Maré|Bruno Lima|e-mail escondido', g];

    v := public.invite_preview(c_s); g := (v->>'kind') || '|' || (v->>'person');
    v := public.invite_preview(c_o); g := g || '|' || (v->>'kind') || '|' || (v->>'person');
    res := res || array['I2 prévia do convite de aluno e de sócio', 'student|Lia Mar|owner|Evelyn', g];

    v := public.invite_preview('ABCDEF123456'); g := (v->>'ok') || '|' || case when (v->>'message') ilike 'Código não encontrado%' then 'msg ok' else coalesce(v->>'message', '-') end;
    v := public.invite_preview('12'); g := g || '|' || case when (v->>'message') ilike '%12 letras%' then 'msg ok' else coalesce(v->>'message', '-') end;
    res := res || array['I3 código errado ou curto explica', 'false|msg ok|msg ok', g];

    -- I4 a conferência do servidor não é aberta para visitante nem para quem tem conta
    begin perform public.invite_signup_check(c_t, e_t); g := 'aceitou'; exception when others then g := 'recusou'; end;
    perform set_config('role', 'authenticated', true); perform set_config('request.jwt.claims', as_o, true);
    begin perform public.invite_signup_check(c_t, e_t); g := g || '|aceitou'; exception when others then g := g || '|recusou'; end;
    begin perform public.invite_find(c_t); g := g || '|aceitou'; exception when others then g := g || '|recusou'; end;
    res := res || array['I4 conferência e busca interna fechadas para visitante e para quem tem conta', 'recusou|recusou|recusou', g];

    -- I5 servidor: convite certo, e-mail em maiúsculas → sem conta ainda
    perform set_config('role', 'service_role', true);
    v := public.invite_signup_check(lower(c_t), '  ' || upper(e_t) || ' ');
    g := (v->>'ok') || '|' || (v->>'kind') || '|' || coalesce(v->>'user_id', 'sem conta') || '|' || (v->>'confirmed');
    res := res || array['I5 servidor: convite e e-mail conferem, ainda sem conta', 'true|teacher|sem conta|false', g];

    -- I6 e-mail diferente do convite
    v := public.invite_signup_check(c_t, 'outro@example.com');
    g := (v->>'ok') || '|' || case when (v->>'message') ilike 'Este convite foi feito para p%' and position(e_t in v::text) = 0 then 'msg ok' else coalesce(v->>'message', '-') end;
    res := res || array['I6 servidor: e-mail diferente do convite é recusado (sem mostrar o e-mail inteiro)', 'false|msg ok', g];

    -- I7 conta que ficou presa esperando confirmação
    perform set_config('role', 'none', true);
    insert into auth.users (instance_id, id, aud, role, email, raw_user_meta_data, raw_app_meta_data, created_at, updated_at, email_confirmed_at)
    values ('00000000-0000-0000-0000-000000000000', u_x, 'authenticated', 'authenticated', e_t, '{}'::jsonb,
            '{"provider":"email","providers":["email"]}'::jsonb, now(), now(), null);
    perform set_config('role', 'service_role', true);
    v := public.invite_signup_check(c_t, e_t);
    g := (v->>'ok') || '|' || case when v->>'user_id' = u_x::text then 'achou a conta' else coalesce(v->>'user_id', '-') end || '|' || (v->>'confirmed');
    res := res || array['I7 servidor: acha a conta que ficou esperando o e-mail de confirmação', 'true|achou a conta|false', g];

    -- I8 convite vencido e convite já usado
    perform set_config('role', 'none', true);
    update public.teacher_access_invites set expires_at = now() - interval '1 minute' where school_id = s1;
    perform set_config('role', 'service_role', true);
    v := public.invite_signup_check(c_t, e_t); g := (v->>'ok') || '|' || case when (v->>'message') ilike '%validade%' then 'vencido' else coalesce(v->>'message', '-') end;
    perform set_config('role', 'anon', true);
    v := public.invite_preview(c_t); g := g || '|' || (v->>'ok') || '|' || case when (v->>'message') ilike '%validade%' then 'vencido' else coalesce(v->>'message', '-') end;
    res := res || array['I8 convite vencido explica no servidor e na prévia', 'false|vencido|false|vencido', g];

    perform set_config('role', 'none', true);
    raise exception 'KWT46';
  exception when raise_exception then
    if sqlerrm <> 'KWT46' then raise; end if;
  end;
  perform set_config('role', 'none', true);
  perform set_config('request.jwt.claims', '', true);
  for i in 1 .. array_length(res, 1) / 3 loop
    insert into kwmt_t046 (caso, esperado, obtido, status)
    values (res[i*3-2], res[i*3-1], res[i*3], case when res[i*3] is not distinct from res[i*3-1] then 'PASSOU' else 'FALHOU' end);
  end loop;
  insert into kwmt_t046 (caso, esperado, obtido, status)
  select 'FIM nada sobrou (contas|escolas)', '0|0',
         (select count(*) from auth.users where email like '%' || sfx || '@example.com')::text || '|' ||
         (select count(*) from public.schools where name like '[TESTE-CLAUDE] 046%')::text, null;
  update kwmt_t046 set status = case when obtido = '0|0' then 'PASSOU' else 'FALHOU' end where status is null;
end $t$;
select status, caso, esperado, obtido from kwmt_t046 order by ordem;
