create temp table if not exists kwmt_t027 (ordem serial, caso text, esperado text, obtido text, status text);
truncate kwmt_t027;
do $t$
declare
  sfx text := substr(md5(random()::text), 1, 8);
  u_o uuid := gen_random_uuid(); u_o2 uuid := gen_random_uuid(); u_p uuid := gen_random_uuid();
  s1 uuid; loc uuid; ta uuid; lt60 uuid; l1 uuid; l2 uuid; l3 uuid; l4 uuid; st uuid; pk uuid; v jsonb; g text; code text;
  res text[] := '{}';
  as_o text; as_o2 text; as_p text;
begin
  begin
    insert into auth.users (instance_id, id, aud, role, email, raw_user_meta_data, raw_app_meta_data, created_at, updated_at, email_confirmed_at)
    select '00000000-0000-0000-0000-000000000000', x.id, 'authenticated', 'authenticated', x.e, '{}'::jsonb,
           '{"provider":"email","providers":["email"]}'::jsonb, now(), now(), now()
    from (values (u_o, 'und.o.' || sfx || '@example.com'), (u_o2, 'und.o2.' || sfx || '@example.com'), (u_p, 'und.p.' || sfx || '@example.com')) x(id, e);
    as_o := json_build_object('sub', u_o, 'email', 'und.o.' || sfx || '@example.com', 'role', 'authenticated')::text;
    as_o2 := json_build_object('sub', u_o2, 'email', 'und.o2.' || sfx || '@example.com', 'role', 'authenticated')::text;
    as_p := json_build_object('sub', u_p, 'email', 'und.p.' || sfx || '@example.com', 'role', 'authenticated')::text;
    perform set_config('role', 'authenticated', true);
    perform set_config('request.jwt.claims', as_o, true);
    s1 := public.create_school('[TESTE-CLAUDE] 027', 'surf_school');
    insert into public.school_locations (school_id, location_name, city, state, is_primary) values (s1, 'Praia', 'Floripa', 'SC', true) returning id into loc;
    ta := (public.create_school_teacher('Prof U', 'fixed_amount', 70) ->> 'teacher_id')::uuid;
    perform public.set_teacher_rates(ta, '[{"kind":"avulsa","payout_type":"fixed_amount","payout_value":70},{"kind":"pacote","payout_type":"fixed_amount","payout_value":50}]'::jsonb);
    v := public.set_lesson_prices('[{"kind":"avulsa","audience":"adulto","lesson_type_id":null,"price":200,"duration_minutes":60}]'::jsonb);
    select (e->>'lesson_type_id')::uuid into lt60 from jsonb_array_elements(v) e where e->>'kind'='avulsa' and e->>'audience'='adulto';

    -- U1 avulsa realizada sem pagamento → cancelar
    l1 := (public.create_private_lesson(null, 'Aluno U1', ta, lt60, loc, now() - interval '26 hours', false, null, null) ->> 'lesson_id')::uuid;
    perform public.confirm_lesson_attendance(l1);
    v := public.undo_lesson_completion(l1, 'cancelled');
    perform set_config('role', 'none', true);
    g := (select status || '|' || (attendance_confirmed_at is null)::text from public.lessons where id = l1) || '|' || (select count(*) from public.lesson_financial_records where lesson_id = l1) || '|' || (v->>'teacher_payout_removed');
    perform set_config('role', 'authenticated', true);
    res := res || array['U1 realizada por engano → cancelada: some o valor do professor', 'cancelled|true|0|70.00', g];
    g := coalesce((select (e->>'due')::numeric::int::text from jsonb_array_elements(public.get_teacher_payout_report(null, true)->'teachers') e where (e->>'teacher_id')::uuid = ta), '0');
    res := res || array['U2 relatório do professor não cobra mais a aula cancelada', '0', g];

    -- U3 aula com pagamento do aluno: cancelar recusa; voltar para agendada mantém o pagamento
    l2 := (public.create_private_lesson(null, 'Aluno U2', ta, lt60, loc, now() - interval '28 hours', true, 'pix', null) ->> 'lesson_id')::uuid;
    perform public.confirm_lesson_attendance(l2);
    begin perform public.undo_lesson_completion(l2, 'cancelled'); g := 'aceitou'; exception when others then g := case when sqlerrm like '%pagamento(s) de aluno%' then 'recusou' else sqlerrm end; end;
    res := res || array['U3 aluno já pagou: cancelar pede estorno antes', 'recusou', g];
    v := public.undo_lesson_completion(l2, 'scheduled');
    perform set_config('role', 'none', true);
    g := (select status from public.lessons where id = l2) || '|' || (v->>'student_payments_kept') || '|' || (select count(*) from public.lesson_financial_records where lesson_id = l2);
    perform set_config('role', 'authenticated', true);
    res := res || array['U4 voltar para agendada mantém o pagamento do aluno', 'scheduled|1|0', g];
    perform public.confirm_lesson_attendance(l2);
    perform set_config('role', 'none', true);
    g := (select status from public.lessons where id = l2) || '|' || (select teacher_payout_amount::text from public.lesson_financial_records where lesson_id = l2);
    perform set_config('role', 'authenticated', true);
    res := res || array['U5 confirmar de novo recria o valor do professor', 'completed|70.00', g];

    -- U6 professor já pago: recusa até desmarcar
    perform public.set_lesson_payout_paid(l2, true);
    begin perform public.undo_lesson_completion(l2, 'scheduled'); g := 'aceitou'; exception when others then g := case when sqlerrm like 'O professor já recebeu%' then 'recusou' else sqlerrm end; end;
    res := res || array['U6 professor já recebeu: pede para desmarcar no Financeiro', 'recusou', g];
    perform public.set_lesson_payout_paid(l2, false);
    v := public.undo_lesson_completion(l2, 'scheduled');
    res := res || array['U7 depois de desmarcar o pagamento ao professor, desfaz', 'scheduled', v->>'status'];

    -- U8 pacote de 1 aula: concluir encerra o pacote; desfazer devolve o crédito e reativa
    v := public.create_student_package('Aluno Pacote', 100, 1, true, 'pix', current_date);
    st := (v->>'student_id')::uuid; pk := (v->>'student_package_id')::uuid;
    insert into public.lessons (school_id, student_id, teacher_id, starts_at, ends_at, status, lesson_type_id, student_package_id, location_id)
    values (s1, st, ta, now() - interval '3 hours', now() - interval '2 hours', 'scheduled', lt60, pk, loc) returning id into l3;
    perform public.confirm_lesson_attendance(l3);
    perform set_config('role', 'none', true);
    g := (select status || ':' || lessons_used from public.student_packages where id = pk);
    perform set_config('role', 'authenticated', true);
    v := public.undo_lesson_completion(l3, 'scheduled');
    perform set_config('role', 'none', true);
    g := g || '|' || (select status || ':' || lessons_used from public.student_packages where id = pk) || '|' || (v->>'package_credit_returned');
    perform set_config('role', 'authenticated', true);
    res := res || array['U8 pacote: crédito volta e o pacote reabre', 'completed:1|active:0|true', g];
    perform public.confirm_lesson_attendance(l3);
    v := public.undo_lesson_completion(l3, 'cancelled');
    perform set_config('role', 'none', true);
    g := (select status from public.lessons where id = l3) || '|' || (select status || ':' || lessons_used from public.student_packages where id = pk);
    perform set_config('role', 'authenticated', true);
    res := res || array['U9 pacote: cancelar também devolve o crédito', 'cancelled|active:0', g];

    -- travas continuam valendo fora da função
    l4 := (public.create_private_lesson(null, 'Aluno U4', ta, lt60, loc, now() - interval '30 hours', false, null, null) ->> 'lesson_id')::uuid;
    perform public.confirm_lesson_attendance(l4);
    begin update public.lessons set status = 'cancelled' where id = l4; g := 'aceitou'; exception when others then g := 'recusou'; end;
    res := res || array['U10 reabrir aula realizada direto na tabela continua bloqueado', 'recusou', g];
    perform set_config('role', 'none', true);
    v := public.create_student_package('Aluno Pacote 2', 100, 2, true, 'pix', current_date);
    begin
      update public.student_packages set lessons_used = 1 where id = (v->>'student_package_id')::uuid;
      update public.student_packages set lessons_used = 0 where id = (v->>'student_package_id')::uuid;
      g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Consumed package credits cannot be restored%' then 'recusou' else sqlerrm end; end;
    res := res || array['U10b devolver crédito de pacote direto na tabela continua bloqueado', 'recusou', g];
    perform set_config('role', 'authenticated', true);
    begin perform public.undo_lesson_completion(l4, 'apagar'); g := 'aceitou'; exception when others then g := 'recusou'; end;
    res := res || array['U11 destino inválido é recusado', 'recusou', g];
    begin perform public.undo_lesson_completion(l1, 'scheduled'); g := 'aceitou'; exception when others then g := case when sqlerrm like 'Só aulas marcadas como realizadas%' then 'recusou' else sqlerrm end; end;
    res := res || array['U12 aula que não está realizada não é desfeita', 'recusou', g];

    -- outras pessoas
    code := public.create_teacher_access_invite(ta, 'und.p.' || sfx || '@example.com');
    perform set_config('request.jwt.claims', as_p, true);
    perform public.claim_teacher_access(code);
    begin perform public.undo_lesson_completion(l4, 'cancelled'); g := 'aceitou'; exception when others then g := 'recusou'; end;
    res := res || array['U13 professor não desfaz (só o dono)', 'recusou', g];
    perform set_config('request.jwt.claims', as_o2, true);
    perform public.create_school('[TESTE-CLAUDE] 027 B', 'surf_school');
    begin perform public.undo_lesson_completion(l4, 'cancelled'); g := 'aceitou'; exception when others then g := 'recusou'; end;
    res := res || array['U14 dono de outra escola não desfaz', 'recusou', g];
    perform set_config('role', 'anon', true);
    begin perform public.undo_lesson_completion(l4, 'cancelled'); g := 'aceitou'; exception when others then g := 'recusou'; end;
    res := res || array['U15 visitante não desfaz', 'recusou', g];

    perform set_config('role', 'none', true);
    raise exception 'KWT27';
  exception when raise_exception then
    if sqlerrm <> 'KWT27' then raise; end if;
  end;
  perform set_config('role', 'none', true);
  perform set_config('request.jwt.claims', '', true);
  for i in 1 .. array_length(res, 1) / 3 loop
    insert into kwmt_t027 (caso, esperado, obtido, status)
    values (res[i*3-2], res[i*3-1], res[i*3], case when res[i*3] is not distinct from res[i*3-1] then 'PASSOU' else 'FALHOU' end);
  end loop;
  insert into kwmt_t027 (caso, esperado, obtido, status)
  select 'FIM nada sobrou (contas|escolas)', '0|0',
         (select count(*) from auth.users where email like '%.' || sfx || '@example.com')::text || '|' ||
         (select count(*) from public.schools where name like '[TESTE-CLAUDE] 027%')::text, null;
  update kwmt_t027 set status = case when obtido = '0|0' then 'PASSOU' else 'FALHOU' end where status is null;
end $t$;
select status, caso, esperado, obtido from kwmt_t027 order by ordem;
