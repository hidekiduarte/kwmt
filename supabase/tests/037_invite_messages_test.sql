create temp table if not exists kwmt_t037 (ordem serial, caso text, esperado text, obtido text, status text);
truncate kwmt_t037;
do $t$
declare
  sfx text := substr(md5(random()::text), 1, 8);
  u_o uuid := gen_random_uuid(); u_x uuid := gen_random_uuid(); u_s uuid := gen_random_uuid(); u_p uuid := gen_random_uuid();
  s1 uuid; ta uuid; st uuid; c_al text; c_pr text; c_so text; c_old text; g text;
  res text[] := '{}';
  as_o text; as_x text; as_s text; as_p text;
  function_msg text;
begin
  begin
    insert into auth.users (instance_id, id, aud, role, email, raw_user_meta_data, raw_app_meta_data, created_at, updated_at, email_confirmed_at)
    select '00000000-0000-0000-0000-000000000000', x.id, 'authenticated', 'authenticated', x.e, '{}'::jsonb,
           '{"provider":"email","providers":["email"]}'::jsonb, now(), now(), now()
    from (values (u_o, 'iv.o.' || sfx || '@example.com'), (u_x, 'iv.x.' || sfx || '@example.com'),
                 (u_s, 'iv.s.' || sfx || '@example.com'), (u_p, 'iv.p.' || sfx || '@example.com')) x(id, e);
    as_o := json_build_object('sub', u_o, 'email', 'iv.o.' || sfx || '@example.com', 'role', 'authenticated')::text;
    as_x := json_build_object('sub', u_x, 'email', 'iv.x.' || sfx || '@example.com', 'role', 'authenticated')::text;
    as_s := json_build_object('sub', u_s, 'email', 'iv.s.' || sfx || '@example.com', 'role', 'authenticated')::text;
    as_p := json_build_object('sub', u_p, 'email', 'iv.p.' || sfx || '@example.com', 'role', 'authenticated')::text;
    perform set_config('role', 'authenticated', true);
    perform set_config('request.jwt.claims', as_o, true);
    s1 := public.create_school('[TESTE-CLAUDE] 037', 'surf_school');
    ta := (public.create_school_teacher('Prof Convite', 'fixed_amount', 70) ->> 'teacher_id')::uuid;
    perform set_config('role', 'none', true);
    insert into public.students (school_id, name) values (s1, 'Aluno Convite') returning id into st;
    perform set_config('role', 'authenticated', true);
    c_al := public.create_student_access_invite(st, 'iv.s.' || sfx || '@example.com');
    c_pr := public.create_teacher_access_invite(ta, 'iv.p.' || sfx || '@example.com');
    c_so := public.create_owner_access_invite('iv.x.' || sfx || '@example.com', 'Sócio');

    -- e-mail errado: mostra para qual e-mail foi feito (mascarado)
    perform set_config('request.jwt.claims', as_x, true);
    begin perform public.claim_student_access(c_al); g := 'aceitou'; exception when others then g := sqlerrm; end;
    res := res || array['C1 aluno com outro e-mail: mostra o e-mail do convite mascarado',
                        'Este convite foi feito para iv•••@example.com. Entre (ou crie a conta) com esse e-mail.', g];

    -- convite de professor digitado como aluno
    perform set_config('request.jwt.claims', as_p, true);
    begin perform public.claim_student_access(c_pr); g := 'aceitou'; exception when others then g := sqlerrm; end;
    res := res || array['C2 código de professor no campo de aluno: diz para tocar em "Professor"', 'PROFESSOR', case when g like '%PROFESSOR%' then 'PROFESSOR' else g end];

    -- convite de aluno digitado como professor
    perform set_config('request.jwt.claims', as_s, true);
    begin perform public.claim_teacher_access(c_al); g := 'aceitou'; exception when others then g := sqlerrm; end;
    res := res || array['C3 código de aluno no campo de professor: diz para tocar em "Aluno"', 'ALUNO', case when g like '%ALUNO%' then 'ALUNO' else g end];

    -- código de sócio usado como aluno
    begin perform public.claim_student_access(c_so); g := 'aceitou'; exception when others then g := sqlerrm; end;
    res := res || array['C4 código de sócio no campo de aluno: manda abrir o link de sócio', 'SÓCIO', case when g like '%SÓCIO%' then 'SÓCIO' else g end];

    -- código inexistente
    begin perform public.claim_student_access('ABCD-0000-FFFF'); g := 'aceitou'; exception when others then g := sqlerrm; end;
    res := res || array['C5 código que não existe: pede para conferir', 'Código não encontrado', case when g like 'Código não encontrado%' then 'Código não encontrado' else g end];

    -- código com traços, minúsculas e espaços continua valendo (aluno)
    perform public.claim_student_access('  ' || lower(regexp_replace(c_al, '(.{4})', '\1-', 'g')) || ' ');
    perform set_config('role', 'none', true);
    g := (select count(*)::text from public.student_accounts where user_id = u_s and student_id = st);
    perform set_config('role', 'authenticated', true);
    res := res || array['C6 código com traços/minúsculas/espaços entra normalmente', '1', g];

    -- já usado
    begin perform public.claim_student_access(c_al); g := 'aceitou'; exception when others then g := sqlerrm; end;
    res := res || array['C7 convite já usado: avisa e manda entrar com e-mail e senha', 'Este convite já foi usado.', case when g like 'Este convite já foi usado.%' then 'Este convite já foi usado.' else g end];

    -- vencido
    perform set_config('role', 'none', true);
    update public.teacher_access_invites set expires_at = now() - interval '1 minute'
    where token_hash = encode(extensions.digest(upper(c_pr), 'sha256'), 'hex');
    perform set_config('role', 'authenticated', true);
    perform set_config('request.jwt.claims', as_p, true);
    begin perform public.claim_teacher_access(c_pr); g := 'aceitou'; exception when others then g := sqlerrm; end;
    res := res || array['C8 convite de professor vencido: pede um novo', 'passou da validade', case when g like '%passou da validade%' then 'passou da validade' else g end];

    -- sócio: e-mail errado e cancelado
    perform set_config('request.jwt.claims', as_p, true);
    begin perform public.claim_owner_access(c_so); g := 'aceitou'; exception when others then g := sqlerrm; end;
    res := res || array['C9 sócio com outro e-mail: mostra o e-mail mascarado', 'iv•••@example.com', case when g like '%iv•••@example.com%' then 'iv•••@example.com' else g end];
    perform set_config('role', 'none', true);
    update public.owner_access_invites set revoked_at = now() where email = 'iv.x.' || sfx || '@example.com';
    perform set_config('role', 'authenticated', true);
    perform set_config('request.jwt.claims', as_x, true);
    begin perform public.claim_owner_access(c_so); g := 'aceitou'; exception when others then g := sqlerrm; end;
    res := res || array['C10 convite de sócio cancelado: avisa', 'cancelado pela escola', case when g like '%cancelado pela escola%' then 'cancelado pela escola' else g end];

    -- as funções de apoio não são chamáveis de fora
    begin perform public.invite_explain('x', 'student'); g := 'aceitou'; exception when others then g := 'recusou'; end;
    begin perform public.invite_mask_email('a@b.c'); g := g || '|aceitou'; exception when others then g := g || '|recusou'; end;
    perform set_config('role', 'anon', true);
    begin perform public.invite_explain('x', 'student'); g := g || '|aceitou'; exception when others then g := g || '|recusou'; end;
    res := res || array['C11 ninguém chama as funções de apoio direto', 'recusou|recusou|recusou', g];

    perform set_config('role', 'none', true);
    raise exception 'KWT37';
  exception when raise_exception then
    if sqlerrm <> 'KWT37' then raise; end if;
  end;
  perform set_config('role', 'none', true);
  perform set_config('request.jwt.claims', '', true);
  for i in 1 .. array_length(res, 1) / 3 loop
    insert into kwmt_t037 (caso, esperado, obtido, status)
    values (res[i*3-2], res[i*3-1], res[i*3], case when res[i*3] is not distinct from res[i*3-1] then 'PASSOU' else 'FALHOU' end);
  end loop;
  insert into kwmt_t037 (caso, esperado, obtido, status)
  select 'FIM nada sobrou (contas|escolas)', '0|0',
         (select count(*) from auth.users where email like '%.' || sfx || '@example.com')::text || '|' ||
         (select count(*) from public.schools where name like '[TESTE-CLAUDE] 037%')::text, null;
  update kwmt_t037 set status = case when obtido = '0|0' then 'PASSOU' else 'FALHOU' end where status is null;
end $t$;
select status, caso, esperado, obtido from kwmt_t037 order by ordem;
