create temp table if not exists kwmt_t035 (ordem serial, caso text, esperado text, obtido text, status text);
truncate kwmt_t035;
do $t$
declare
  sfx text := substr(md5(random()::text), 1, 8);
  u_o uuid := gen_random_uuid(); u_o2 uuid := gen_random_uuid(); u_p uuid := gen_random_uuid();
  s1 uuid; loc uuid; loc2 uuid; ta uuid; tb uuid; lt60 uuid; ltk uuid; ltg uuid;
  l1 uuid; l2 uuid; l3 uuid; l4 uuid; l5 uuid; l6 uuid; l7 uuid; l8 uuid; l9 uuid; lg uuid;
  st uuid; st2 uuid; pk uuid; v jsonb; g text; code text; t0 timestamptz; rcv timestamptz;
  res text[] := '{}';
  as_o text; as_o2 text; as_p text;
begin
  begin
    insert into auth.users (instance_id, id, aud, role, email, raw_user_meta_data, raw_app_meta_data, created_at, updated_at, email_confirmed_at)
    select '00000000-0000-0000-0000-000000000000', x.id, 'authenticated', 'authenticated', x.e, '{}'::jsonb,
           '{"provider":"email","providers":["email"]}'::jsonb, now(), now(), now()
    from (values (u_o, 'ed.o.' || sfx || '@example.com'), (u_o2, 'ed.o2.' || sfx || '@example.com'), (u_p, 'ed.p.' || sfx || '@example.com')) x(id, e);
    as_o := json_build_object('sub', u_o, 'email', 'ed.o.' || sfx || '@example.com', 'role', 'authenticated')::text;
    as_o2 := json_build_object('sub', u_o2, 'email', 'ed.o2.' || sfx || '@example.com', 'role', 'authenticated')::text;
    as_p := json_build_object('sub', u_p, 'email', 'ed.p.' || sfx || '@example.com', 'role', 'authenticated')::text;
    perform set_config('role', 'authenticated', true);
    perform set_config('request.jwt.claims', as_o, true);
    s1 := public.create_school('[TESTE-CLAUDE] 035', 'surf_school');
    insert into public.school_locations (school_id, location_name, city, state, is_primary) values (s1, 'Praia A', 'Floripa', 'SC', true) returning id into loc;
    insert into public.school_locations (school_id, location_name, city, state, is_primary) values (s1, 'Praia B', 'Floripa', 'SC', false) returning id into loc2;
    ta := (public.create_school_teacher('Prof A', 'fixed_amount', 70) ->> 'teacher_id')::uuid;
    tb := (public.create_school_teacher('Prof B', 'fixed_amount', 50) ->> 'teacher_id')::uuid;
    perform public.set_teacher_rates(ta, '[{"kind":"avulsa","payout_type":"fixed_amount","payout_value":70},{"kind":"pacote","payout_type":"fixed_amount","payout_value":40},{"kind":"grupo","payout_type":"fixed_amount","payout_value":90}]'::jsonb);
    perform public.set_teacher_rates(tb, '[{"kind":"avulsa","payout_type":"percentage","payout_value":25},{"kind":"pacote","payout_type":"fixed_amount","payout_value":30},{"kind":"grupo","payout_type":"fixed_amount","payout_value":80}]'::jsonb);
    v := public.set_lesson_prices('[{"kind":"avulsa","audience":"adulto","price":200,"duration_minutes":60},{"kind":"avulsa","audience":"crianca","price":160,"duration_minutes":30},{"kind":"grupo","audience":"adulto","price":150,"duration_minutes":60}]'::jsonb);
    select (e->>'lesson_type_id')::uuid into lt60 from jsonb_array_elements(v) e where e->>'kind'='avulsa' and e->>'audience'='adulto';
    select (e->>'lesson_type_id')::uuid into ltk from jsonb_array_elements(v) e where e->>'kind'='avulsa' and e->>'audience'<>'adulto';
    select (e->>'lesson_type_id')::uuid into ltg from jsonb_array_elements(v) e where e->>'kind'='grupo';

    -- ============================================================ editar
    t0 := date_trunc('hour', now()) + interval '2 days 9 hours';
    l1 := (public.create_private_lesson(null, 'Aluna E1', ta, lt60, loc, t0, false, null, null) ->> 'lesson_id')::uuid;
    v := public.get_lesson_for_edit(l1);
    g := (v->'lesson'->>'student') || '|' || jsonb_array_length(v->'options'->'teachers') || '|' || jsonb_array_length(v->'options'->'types') || '|' ||
         jsonb_array_length(v->'options'->'locations') || '|' || (v->'flags'->>'payments') || '|' || (v->'flags'->>'teacher_paid');
    res := res || array['E1 formulário traz a aula e as listas', 'Aluna E1|2|3|2|0|false', g];

    v := public.update_lesson(l1, t0 + interval '1 day 2 hours', tb, null, loc2, null, null);
    perform set_config('role', 'none', true);
    g := (select (starts_at = t0 + interval '1 day 2 hours')::text || '|' || (ends_at - starts_at)::text || '|' || (teacher_id = tb)::text || '|' || (location_id = loc2)::text from public.lessons where id = l1)
         || '|' || (select string_agg(x, ',' order by x) from jsonb_array_elements_text(v->'changed') x) || '|' || (v->>'teacher_notified');
    perform set_config('role', 'authenticated', true);
    res := res || array['E2 agendada: muda dia, horário, professor e local', 'true|01:00:00|true|true|horario,local,professor|true', g];

    v := public.update_lesson(l1, null, null, ltk, null, null, null);
    perform set_config('role', 'none', true);
    g := (select (ends_at - starts_at)::text || '|' || (lesson_type_id = ltk)::text from public.lessons where id = l1);
    perform set_config('role', 'authenticated', true);
    res := res || array['E3 trocar para aula de 30 min ajusta o término', '00:30:00|true', g];

    v := public.update_lesson(l1, null, null, null, null, null, null);
    res := res || array['E4 sem mudança não altera nada', '0', jsonb_array_length(v->'changed')::text];

    -- aluno errado numa aula paga: o pagamento vai para o aluno certo
    l2 := (public.create_private_lesson(null, 'Aluno Errado', ta, lt60, loc, now() - interval '30 hours', true, 'pix', null) ->> 'lesson_id')::uuid;
    perform set_config('role', 'none', true);
    rcv := (select received_at from public.lesson_receipts where lesson_id = l2);
    perform set_config('role', 'authenticated', true);
    v := public.update_lesson(l2, null, null, null, null, null, 'Aluno Certo');
    perform set_config('role', 'none', true);
    st := (select student_id from public.lessons where id = l2);
    g := (select name from public.students where id = st) || '|' || (v->>'payments_moved') || '|' ||
         (select count(*) from public.lesson_receipts r where r.lesson_id = l2 and r.student_id = st and r.received_at = rcv and r.amount = 200
            and not exists (select 1 from public.lesson_receipt_voids x where x.lesson_receipt_id = r.id)) || '|' ||
         (select count(*) from public.lesson_receipt_voids x join public.lesson_receipts r on r.id = x.lesson_receipt_id where r.lesson_id = l2);
    perform set_config('role', 'authenticated', true);
    res := res || array['E5 trocar o aluno leva o pagamento (mesma data e valor) e estorna o antigo', 'Aluno Certo|1|1|1', g];
    g := (select e->>'paid_amount' from jsonb_array_elements(public.list_private_lessons(50)) e where (e->>'lesson_id')::uuid = l2);
    res := res || array['E6 a lista mostra a aula paga pelo aluno certo', '200.00', g];

    -- aula dada: trocar professor recalcula o valor dele; o valor da aula fica
    l3 := (public.create_private_lesson(null, 'Aluno E7', ta, lt60, loc, now() - interval '50 hours', false, null, null) ->> 'lesson_id')::uuid;
    perform public.confirm_lesson_attendance(l3);
    perform public.correct_lesson_price(l3, 300);
    v := public.update_lesson(l3, null, tb, null, null, null, null);
    perform set_config('role', 'none', true);
    g := (select gross_amount::text || '|' || teacher_payout_amount::text from public.lesson_financial_records where lesson_id = l3) || '|' || (v->>'teacher_notified');
    perform set_config('role', 'authenticated', true);
    res := res || array['E7 aula dada: outro professor (25%) e o valor corrigido R$300 fica', '300.00|75.00|false', g];

    v := public.update_lesson(l3, null, null, ltk, null, null, null);
    perform set_config('role', 'none', true);
    g := (select gross_amount::text || '|' || teacher_payout_amount::text from public.lesson_financial_records where lesson_id = l3);
    perform set_config('role', 'authenticated', true);
    res := res || array['E8 aula dada: trocar o tipo recalcula o valor (R$160, 25%)', '160.00|40.00', g];

    begin perform public.update_lesson(l3, now() + interval '3 hours', null, null, null, null, null); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Esta aula já foi dada%' then 'recusou' else sqlerrm end; end;
    res := res || array['E9 aula dada não vai para o futuro', 'recusou', g];

    perform public.set_lesson_payout_paid(l3, true);
    begin perform public.update_lesson(l3, null, ta, null, null, null, null); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'O professor já recebeu%' then 'recusou' else sqlerrm end; end;
    v := public.update_lesson(l3, null, null, null, loc2, null, null);
    res := res || array['E10 professor já pago: trocar professor recusa, trocar o local pode', 'recusou|local', g || '|' || (v->'changed'->>0)];

    begin update public.lessons set location_id = loc where id = l3; g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Completed lesson location cannot be changed%' then 'recusou' else sqlerrm end; end;
    res := res || array['E10b mudar o local de aula dada direto na tabela continua bloqueado', 'recusou', g];

    begin perform public.update_lesson(l1, null, null, ltg, null, null, null); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Não dá para trocar aula individual%' then 'recusou' else sqlerrm end; end;
    res := res || array['E11 individual não vira turma', 'recusou', g];

    l4 := (public.create_private_lesson(null, 'Aluno E12', ta, lt60, loc, t0 + interval '5 days', false, null, null) ->> 'lesson_id')::uuid;
    perform public.cancel_lesson(l4);
    begin perform public.update_lesson(l4, null, tb, null, null, null, null); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Aula cancelada não pode%' then 'recusou' else sqlerrm end; end;
    res := res || array['E12 aula cancelada não é editada', 'recusou', g];

    l5 := (public.create_private_lesson(null, 'Aluno E13', ta, lt60, loc, t0 + interval '1 day 2 hours', false, null, null) ->> 'lesson_id')::uuid;
    begin perform public.update_lesson(l5, t0 + interval '1 day 2 hours 15 minutes', tb, null, null, null, null); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Este professor já tem uma aula%' or sqlerrm like '%lessons_teacher_no_overlap%' then 'recusou' else sqlerrm end; end;
    perform public.update_lesson(l5, null, null, null, null, null, null);
    res := res || array['E13 choque de horário com outra aula do professor é recusado', 'recusou', g];

    -- turma: muda professor; não muda alunos
    lg := (public.create_private_lesson(null, 'Turma 1', ta, ltg, loc, now() - interval '70 hours', false, null, null, 'direct', 1,
            '[{"name":"Turma 2"}]'::jsonb) ->> 'lesson_id')::uuid;
    perform public.confirm_lesson_attendance(lg);
    v := public.update_lesson(lg, null, tb, null, null, null, null);
    perform set_config('role', 'none', true);
    g := (select gross_amount::text || '|' || teacher_payout_amount::text from public.lesson_financial_records where lesson_id = lg);
    perform set_config('role', 'authenticated', true);
    begin perform public.update_lesson(lg, null, null, null, null, null, 'Outro'); g := g || '|aceitou';
    exception when others then g := g || case when sqlerrm like 'Para mudar os alunos de uma turma%' then '|recusou' else '|' || sqlerrm end; end;
    res := res || array['E14 turma: troca o professor (R$80) e não troca alunos por aqui', '300.00|80.00|recusou', g];

    -- ============================================================ apagar
    l6 := (public.create_private_lesson(null, 'Aluno D1', ta, lt60, loc, t0 + interval '3 days', false, null, null) ->> 'lesson_id')::uuid;
    v := public.delete_lesson(l6, 'lancei duas vezes');
    perform set_config('role', 'none', true);
    g := (v->>'mode') || '|' || (select count(*) from public.lessons where id = l6) || '|' ||
         (select count(*) from public.deleted_lessons where lesson_id = l6 and reason = 'lancei duas vezes' and snapshot->'lesson'->>'id' = l6::text) || '|' || (v->>'teacher_notified');
    perform set_config('role', 'authenticated', true);
    res := res || array['D1 agendada sem pagamento: sai do sistema e fica uma cópia', 'deleted|0|1|true', g];
    g := (select count(*) from public.deleted_lessons where lesson_id = l6)::text;
    res := res || array['D2 o dono consegue ver a cópia guardada', '1', g];

    l7 := (public.create_private_lesson(null, 'Aluno D3', ta, lt60, loc, now() - interval '80 hours', false, null, null) ->> 'lesson_id')::uuid;
    perform public.confirm_lesson_attendance(l7);
    v := public.delete_lesson(l7, null);
    perform set_config('role', 'none', true);
    g := (v->>'mode') || '|' || (select count(*) from public.lessons where id = l7) || '|' || (select count(*) from public.lesson_financial_records where lesson_id = l7);
    perform set_config('role', 'authenticated', true);
    g := g || '|' || coalesce((select count(*) from jsonb_array_elements(public.get_teacher_payout_report(null, true)->'teachers') e,
                                  jsonb_array_elements(e->'items') i where (i->>'lesson_id')::uuid = l7)::text, '0');
    res := res || array['D3 aula dada sem pagamento: some também do relatório do professor', 'deleted|0|0|0', g];

    v := public.create_student_package('Aluno Pacote D', 100, 1, true, 'pix', current_date);
    st2 := (v->>'student_id')::uuid; pk := (v->>'student_package_id')::uuid;
    perform set_config('role', 'none', true);
    insert into public.lessons (school_id, student_id, teacher_id, starts_at, ends_at, status, lesson_type_id, student_package_id, location_id)
    values (s1, st2, ta, now() - interval '5 hours', now() - interval '4 hours', 'scheduled', lt60, pk, loc) returning id into l8;
    perform set_config('role', 'authenticated', true);
    perform public.confirm_lesson_attendance(l8);
    v := public.delete_lesson(l8, null);
    perform set_config('role', 'none', true);
    g := (v->>'mode') || '|' || (v->>'package_credit_returned') || '|' || (select status || ':' || lessons_used from public.student_packages where id = pk);
    perform set_config('role', 'authenticated', true);
    res := res || array['D4 aula de pacote dada: crédito volta e o pacote reabre', 'deleted|true|active:0', g];

    -- com pagamento: estorna e cancela
    v := public.delete_lesson(l2, null);
    perform set_config('role', 'none', true);
    g := (v->>'mode') || '|' || (v->>'payments_voided') || '|' || (v->>'voided_amount') || '|' || (select status from public.lessons where id = l2) || '|' ||
         (select count(*) from public.lesson_receipts r where r.lesson_id = l2 and not exists (select 1 from public.lesson_receipt_voids x where x.lesson_receipt_id = r.id));
    perform set_config('role', 'authenticated', true);
    res := res || array['D5 aula paga: pagamento estornado e aula cancelada (não some o dinheiro)', 'cancelled|1|200.00|cancelled|0', g];

    l9 := (public.create_private_lesson(null, 'Aluno D6', ta, lt60, loc, t0 + interval '4 days', true, 'cash', null) ->> 'lesson_id')::uuid;
    v := public.delete_lesson(l9, null);
    perform set_config('role', 'none', true);
    g := (v->>'mode') || '|' || (select status from public.lessons where id = l9);
    perform set_config('role', 'authenticated', true);
    res := res || array['D6 agendada e paga: estorna e cancela', 'cancelled|cancelled', g];

    begin perform public.delete_lesson(l3, null); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'O professor já recebeu%' then 'recusou' else sqlerrm end; end;
    res := res || array['D7 professor já recebeu: não apaga', 'recusou', g];

    v := public.delete_lesson(lg, null);
    perform set_config('role', 'none', true);
    g := (v->>'mode') || '|' || (select count(*) from public.lesson_group_students where lesson_id = lg) || '|' || (select count(*) from public.lessons where id = lg);
    perform set_config('role', 'authenticated', true);
    res := res || array['D8 turma sem pagamento: sai com os alunos da turma', 'deleted|0|0', g];

    -- veio do site
    perform set_config('role', 'none', true);
    insert into public.public_bookings (school_id, token_hash, lesson_type_id, starts_at, ends_at, status, expires_at, for_whom,
                                        student_name, phone, profile, price, lesson_id, teacher_id)
    values (s1, md5(sfx), lt60, t0 + interval '1 day 2 hours', t0 + interval '1 day 3 hours', 'confirmed', now() + interval '1 hour', 'self',
            'Aluno Site', '5511999990000', '{}'::jsonb, 200, l5, ta);
    perform set_config('role', 'authenticated', true);
    begin perform public.delete_lesson(l5, null); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Esta aula veio do agendamento pelo site%' then 'recusou' else sqlerrm end; end;
    perform public.update_lesson(l5, t0 + interval '1 day 5 hours', null, null, null, null, null);
    perform set_config('role', 'none', true);
    g := g || '|' || (select (starts_at = t0 + interval '1 day 5 hours')::text from public.public_bookings where lesson_id = l5);
    perform set_config('role', 'authenticated', true);
    res := res || array['D9 aula do site: não apaga; remarcar atualiza a reserva', 'recusou|true', g];

    -- outras pessoas
    code := public.create_teacher_access_invite(ta, 'ed.p.' || sfx || '@example.com');
    perform set_config('request.jwt.claims', as_p, true);
    perform public.claim_teacher_access(code);
    begin perform public.delete_lesson(l4, null); g := 'aceitou'; exception when others then g := 'recusou'; end;
    begin perform public.update_lesson(l5, null, tb, null, null, null, null); g := g || '|aceitou'; exception when others then g := g || '|recusou'; end;
    begin perform public.get_lesson_for_edit(l5); g := g || '|aceitou'; exception when others then g := g || '|recusou'; end;
    res := res || array['D10 professor não apaga, não edita, não abre o formulário', 'recusou|recusou|recusou', g];
    perform set_config('request.jwt.claims', as_o2, true);
    perform public.create_school('[TESTE-CLAUDE] 035 B', 'surf_school');
    begin perform public.delete_lesson(l4, null); g := 'aceitou'; exception when others then g := 'recusou'; end;
    begin perform public.update_lesson(l5, null, null, null, null, null, 'X'); g := g || '|aceitou'; exception when others then g := g || '|recusou'; end;
    g := g || '|' || (select count(*) from public.deleted_lessons)::text;
    res := res || array['D11 dono de outra escola não mexe e não vê as cópias', 'recusou|recusou|0', g];
    perform set_config('role', 'anon', true);
    begin perform public.delete_lesson(l4, null); g := 'aceitou'; exception when others then g := 'recusou'; end;
    begin perform public.update_lesson(l5, null, null, null, null, null, 'X'); g := g || '|aceitou'; exception when others then g := g || '|recusou'; end;
    res := res || array['D12 visitante não mexe', 'recusou|recusou', g];

    perform set_config('role', 'none', true);
    raise exception 'KWT35';
  exception when raise_exception then
    if sqlerrm <> 'KWT35' then raise; end if;
  end;
  perform set_config('role', 'none', true);
  perform set_config('request.jwt.claims', '', true);
  for i in 1 .. array_length(res, 1) / 3 loop
    insert into kwmt_t035 (caso, esperado, obtido, status)
    values (res[i*3-2], res[i*3-1], res[i*3], case when res[i*3] is not distinct from res[i*3-1] then 'PASSOU' else 'FALHOU' end);
  end loop;
  insert into kwmt_t035 (caso, esperado, obtido, status)
  select 'FIM nada sobrou (contas|escolas|cópias)', '0|0|0',
         (select count(*) from auth.users where email like '%.' || sfx || '@example.com')::text || '|' ||
         (select count(*) from public.schools where name like '[TESTE-CLAUDE] 035%')::text || '|' ||
         (select count(*) from public.deleted_lessons where reason = 'lancei duas vezes')::text, null;
  update kwmt_t035 set status = case when obtido = '0|0|0' then 'PASSOU' else 'FALHOU' end where status is null;
end $t$;
select status, caso, esperado, obtido from kwmt_t035 order by ordem;
