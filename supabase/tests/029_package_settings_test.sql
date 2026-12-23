-- Testes da 029 (página Pacotes). Tudo num bloco que termina com erro de propósito (KWT29): nada fica gravado.
create temp table if not exists kwmt_t029 (ordem serial, caso text, esperado text, obtido text, status text);
truncate kwmt_t029;
do $t$
declare
  sfx text := substr(md5(random()::text), 1, 8);
  u_o uuid := gen_random_uuid(); u_o2 uuid := gen_random_uuid(); u_p uuid := gen_random_uuid();
  s1 uuid; loc uuid; ta uuid; tb uuid; ltp uuid; lta uuid;
  ana uuid; pa uuid; bia uuid; pb uuid; caio uuid; pc uuid; rcpt uuid; l1 uuid; lpast uuid;
  t0 timestamptz := date_trunc('hour', now()) + interval '2 days';
  v jsonb; h jsonb; g text;
  res text[] := '{}';
  as_o text; as_o2 text; as_p text;
begin
  begin
    insert into auth.users (instance_id, id, aud, role, email, raw_user_meta_data, raw_app_meta_data, created_at, updated_at, email_confirmed_at)
    select '00000000-0000-0000-0000-000000000000', x.id, 'authenticated', 'authenticated', x.e, '{}'::jsonb,
           '{"provider":"email","providers":["email"]}'::jsonb, now(), now(), now()
    from (values (u_o, 'pkg.o.' || sfx || '@example.com'), (u_o2, 'pkg.o2.' || sfx || '@example.com'), (u_p, 'pkg.p.' || sfx || '@example.com')) x(id, e);
    as_o := json_build_object('sub', u_o, 'email', 'pkg.o.' || sfx || '@example.com', 'role', 'authenticated')::text;
    as_o2 := json_build_object('sub', u_o2, 'email', 'pkg.o2.' || sfx || '@example.com', 'role', 'authenticated')::text;
    as_p := json_build_object('sub', u_p, 'email', 'pkg.p.' || sfx || '@example.com', 'role', 'authenticated')::text;

    perform set_config('role', 'authenticated', true);
    perform set_config('request.jwt.claims', as_o, true);
    s1 := public.create_school('[TESTE-CLAUDE] 029', 'surf_school');
    insert into public.school_locations (school_id, location_name, city, state, is_primary) values (s1, 'Praia', 'Floripa', 'SC', true) returning id into loc;
    ta := (public.create_school_teacher('Prof A', 'fixed_amount', 50) ->> 'teacher_id')::uuid;
    tb := (public.create_school_teacher('Prof B', 'fixed_amount', 50) ->> 'teacher_id')::uuid;
    v := public.set_lesson_prices('[{"kind":"pacote","audience":"adulto","price":100,"duration_minutes":60},{"kind":"avulsa","audience":"adulto","price":200,"duration_minutes":60}]'::jsonb);
    select (e->>'lesson_type_id')::uuid into ltp from jsonb_array_elements(v) e where e->>'kind'='pacote' and e->>'audience'='adulto';
    select (e->>'lesson_type_id')::uuid into lta from jsonb_array_elements(v) e where e->>'kind'='avulsa' and e->>'audience'='adulto';

    v := public.create_student_package('Ana Pac', 100, 4, false, null, current_date);
    ana := (v->>'student_id')::uuid; pa := (v->>'student_package_id')::uuid;

    h := public.list_package_students();
    g := (select (e->>'name') || '|' || (e->'package'->>'free') || '|' || (e->'package'->>'outstanding')::numeric(10,2)::text || '|' || (e->'settings'->'weekly_slots')::text
          from jsonb_array_elements(h) e where (e->>'student_id')::uuid = ana);
    res := res || array['P1 lista mostra o aluno com pacote, livres e quanto falta', 'Ana Pac|4|400.00|[]', g];

    v := public.save_student_package_settings(ana, ta, ltp, loc, '[{"dow":4,"time":"09:00"},{"dow":2,"time":"09:00"},{"dow":2,"time":"09:00"}]'::jsonb, '  Prefere manhã  ');
    res := res || array['P2 salva configuração (sem repetidos, em ordem, com nomes)',
                        '[{"dow": 2, "time": "09:00"}, {"dow": 4, "time": "09:00"}]|Prof A|Praia|Prefere manhã|60',
                        (v->'weekly_slots')::text || '|' || (v->>'teacher') || '|' || (v->>'location') || '|' || (v->>'notes') || '|' || (v->>'duration_minutes')];
    begin perform public.save_student_package_settings(ana, ta, ltp, loc, '[{"dow":7,"time":"09:00"}]'::jsonb, null); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Cada horário fixo%' then 'recusou' else sqlerrm end; end;
    res := res || array['P3 horário com dia inválido é recusado', 'recusou', g];
    begin perform public.save_student_package_settings(ana, ta, lta, loc, '[]'::jsonb, null); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Escolha uma aula de pacote%' then 'recusou' else sqlerrm end; end;
    res := res || array['P4 aula avulsa não serve como aula de pacote', 'recusou', g];

    v := public.schedule_package_lessons(pa, jsonb_build_array(t0, t0 + interval '2 days', t0 + interval '4 days'), ta, ltp, loc);
    l1 := (v->'created'->0->>'id')::uuid;
    res := res || array['P5 agenda 3 aulas de uma vez', '3|0|1', jsonb_array_length(v->'created') || '|' || jsonb_array_length(v->'skipped') || '|' || (v->>'free')];
    v := public.schedule_package_lessons(pa, jsonb_build_array(t0 + interval '6 days', t0 + interval '8 days'), ta, ltp, loc);
    res := res || array['P6 sem crédito: agenda o que dá e explica o resto', '1|1|true',
                        jsonb_array_length(v->'created') || '|' || jsonb_array_length(v->'skipped') || '|' || ((v->'skipped'->0->>'reason') like '%créditos%')::text];

    v := public.create_student_package('Bia Pac', 100, 2, true, 'pix', current_date);
    bia := (v->>'student_id')::uuid; pb := (v->>'student_package_id')::uuid;
    v := public.schedule_package_lessons(pb, jsonb_build_array(t0), ta, ltp, loc);
    res := res || array['P7 professor ocupado no horário: pula com o motivo', '0|true',
                        jsonb_array_length(v->'created') || '|' || ((v->'skipped'->0->>'reason') like '%professor já tem%')::text];

    begin perform public.adjust_student_package(pa, 3, 400, null, false); g := 'aceitou';
    exception when others then g := case when sqlerrm like '%agendada%' then 'recusou' else sqlerrm end; end;
    res := res || array['P8 não deixa ficar com menos aulas que as agendadas', 'recusou', g];
    v := public.adjust_student_package(pa, 6, 550, null, false);
    res := res || array['P9 aumenta para 6 aulas e R$ 550', '6|2|550.00|active', (v->>'purchased') || '|' || (v->>'free') || '|' || (v->>'outstanding')::numeric(10,2)::text || '|' || (v->>'status')];

    begin perform public.record_package_payment(pa, 600, 'pix'); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'O valor passa do que falta pagar%' then 'recusou' else sqlerrm end; end;
    res := res || array['P10 pagamento maior que o que falta é recusado', 'recusou', g];
    v := public.record_package_payment(pa, 200, 'pix');
    rcpt := (v->>'receipt_id')::uuid;
    res := res || array['P11 pagamento parcial', '200.00|350.00', (v->>'paid')::numeric(10,2)::text || '|' || (v->>'outstanding')::numeric(10,2)::text];
    begin perform public.record_package_payment(pa, 50, 'credit_card', 'direct'); g := 'aceitou';
    exception when others then g := case when sqlerrm like '%cartão%Mercado Pago%' then 'recusou' else sqlerrm end; end;
    res := res || array['P11b cartão sem Mercado Pago é recusado', 'recusou', g];
    begin perform public.adjust_student_package(pa, 6, 150, null, false); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Já foram recebidos R$ 200,00%' or sqlerrm like 'Já foram recebidos R$ 200.00%' then 'recusou' else sqlerrm end; end;
    res := res || array['P12 não baixa o valor abaixo do que já foi pago', 'recusou', g];

    v := public.void_package_payment(rcpt, 'Lancei errado');
    res := res || array['P13 estorno volta o valor para "falta pagar"', '550.00', (v->>'outstanding')::numeric(10,2)::text];
    begin perform public.void_package_payment(rcpt, 'De novo'); g := 'aceitou';
    exception when others then g := case when sqlerrm like '%já foi estornado%' then 'recusou' else sqlerrm end; end;
    res := res || array['P13b não estorna duas vezes', 'recusou', g];

    begin perform public.adjust_student_package(pa, 6, 550, ((now() at time zone 'America/Sao_Paulo')::date + 3), false); g := 'aceitou';
    exception when others then g := case when sqlerrm like '%passam dessa validade%' then 'recusou' else sqlerrm end; end;
    res := res || array['P14 validade antes das aulas agendadas é recusada', 'recusou', g];
    v := public.adjust_student_package(pa, 6, 550, ((now() at time zone 'America/Sao_Paulo')::date + 30), false);
    res := res || array['P14b validade de 30 dias', 'true', ((v->>'expires_at')::timestamptz > now() + interval '29 days')::text];
    v := public.adjust_student_package(pa, 6, 550, null, true);
    res := res || array['P14c tirar a validade', 'null', coalesce(v->>'expires_at', 'null')];

    v := public.reschedule_lesson(l1, t0 + interval '9 days 1 hour', tb);
    g := (select extract(epoch from ends_at - starts_at)::integer::text || '|' || (teacher_id = tb)::text from public.lessons where id = l1);
    res := res || array['P15 remarca mantendo a duração e troca o professor', '3600|true', g];

    -- aula no passado (para confirmar presença): com dívida não confirma; depois de pagar, confirma
    v := public.schedule_package_lessons(pa, jsonb_build_array(date_trunc('hour', now()) - interval '3 hours'), ta, ltp, loc);
    lpast := (v->'created'->0->>'id')::uuid;
    begin perform public.confirm_lesson_attendance(lpast); g := 'aceitou';
    exception when others then g := 'recusou'; end;
    res := res || array['P16 com pacote sem pagar, presença não confirma (limite da escola = 0)', 'recusou', g];
    perform public.record_package_payment(pa, 550, 'cash');
    perform public.confirm_lesson_attendance(lpast);
    h := public.list_package_students();
    g := (select (e->'package'->>'used') || '|' || (e->'package'->>'scheduled') || '|' || (e->'package'->>'free') || '|' || (e->'package'->>'outstanding')::numeric(10,2)::text
          from jsonb_array_elements(h) e where (e->>'student_id')::uuid = ana);
    res := res || array['P16b pago e confirmado: 1 feita, 4 agendadas, 1 livre', '1|4|1|0.00', g];

    -- pacote que acabou volta a ficar ativo quando ganha mais aulas
    v := public.create_student_package('Caio Pac', 100, 1, true, 'pix', current_date);
    caio := (v->>'student_id')::uuid; pc := (v->>'student_package_id')::uuid;
    v := public.schedule_package_lessons(pc, jsonb_build_array(date_trunc('hour', now()) - interval '5 hours'), tb, ltp, loc);
    perform public.confirm_lesson_attendance((v->'created'->0->>'id')::uuid);
    g := (select status from public.student_packages where id = pc);
    res := res || array['P17 pacote usado até o fim fica encerrado', 'completed', g];
    v := public.adjust_student_package(pc, 3, 300, null, false);
    res := res || array['P17b ganhar mais aulas reativa o pacote', 'active|2|200.00', (v->>'status') || '|' || (v->>'free') || '|' || (v->>'outstanding')::numeric(10,2)::text];
    v := public.adjust_student_package(pc, 1, 100, null, false);
    res := res || array['P17c voltar para 1 aula encerra de novo', 'completed', v->>'status'];

    begin perform public.cancel_student_package(pa, false); g := 'aceitou';
    exception when others then g := case when sqlerrm like '%aula(s) agendada(s)%' then 'recusou' else sqlerrm end; end;
    res := res || array['P18 cancelar com aulas agendadas pede confirmação', 'recusou', g];
    v := public.cancel_student_package(pa, true);
    res := res || array['P18b cancela o pacote e as 4 aulas agendadas', 'cancelled|4', (v->>'status') || '|' || (v->>'lessons_cancelled')];
    begin perform public.adjust_student_package(pa, 8, 800, null, false); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Pacote cancelado%' then 'recusou' else sqlerrm end; end;
    res := res || array['P18c pacote cancelado não se ajusta', 'recusou', g];

    h := public.get_student_package_detail(ana);
    res := res || array['P19 detalhe: 1 pacote, 5 aulas, 2 pagamentos (1 estornado), opções certas',
                        '1|5|2|1|2|1|1',
                        jsonb_array_length(h->'packages') || '|' || jsonb_array_length(h->'packages'->0->'lessons') || '|' ||
                        jsonb_array_length(h->'packages'->0->'receipts') || '|' ||
                        (select count(*) from jsonb_array_elements(h->'packages'->0->'receipts') r where (r->>'voided')::boolean) || '|' ||
                        jsonb_array_length(h->'options'->'teachers') || '|' || jsonb_array_length(h->'options'->'lesson_types') || '|' ||
                        jsonb_array_length(h->'options'->'locations')];

    -- segurança
    begin update public.student_packages set lessons_purchased = 99 where id = pb; g := 'aceitou';
    exception when insufficient_privilege then g := 'sem permissão'; when others then g := sqlerrm; end;
    res := res || array['P20 dono não muda o pacote direto na tabela (só pelas funções)', 'sem permissão', g];
    begin insert into public.student_package_settings (school_id, student_id) values (s1, bia); g := 'aceitou';
    exception when insufficient_privilege then g := 'sem permissão'; when others then g := sqlerrm; end;
    res := res || array['P21 configuração só muda pela função', 'sem permissão', g];

    perform set_config('request.jwt.claims', as_o2, true);
    perform public.create_school('[TESTE-CLAUDE] 029b', 'surf_school');
    begin perform public.get_student_package_detail(ana); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Aluno não encontrado%' then 'recusou' else sqlerrm end; end;
    res := res || array['P22 outra escola não abre o aluno', 'recusou', g];
    begin perform public.record_package_payment(pb, 10, 'pix'); g := 'aceitou';
    exception when others then g := case when sqlerrm like 'Pacote não encontrado%' then 'recusou' else sqlerrm end; end;
    res := res || array['P23 outra escola não lança pagamento', 'recusou', g];
    res := res || array['P24 lista de outra escola vem vazia', '0', jsonb_array_length(public.list_package_students())::text];

    perform set_config('request.jwt.claims', as_p, true);
    begin perform public.list_package_students(); g := 'aceitou';
    exception when others then g := case when sqlerrm like '%proprietária%' then 'recusou' else sqlerrm end; end;
    res := res || array['P25 quem não é dono não vê', 'recusou', g];
    perform set_config('role', 'anon', true);
    begin perform public.list_package_students(); g := 'aceitou';
    exception when insufficient_privilege then g := 'sem permissão'; when others then g := sqlerrm; end;
    res := res || array['P26 visitante sem conta não chama', 'sem permissão', g];
    perform set_config('role', 'none', true);

    raise exception 'KWT29';
  exception when raise_exception then
    if sqlerrm <> 'KWT29' then raise; end if;
  end;
  perform set_config('role', 'none', true);
  perform set_config('request.jwt.claims', '', true);
  for i in 1 .. array_length(res, 1) / 3 loop
    insert into kwmt_t029 (caso, esperado, obtido, status)
    values (res[i*3-2], res[i*3-1], res[i*3], case when res[i*3] is not distinct from res[i*3-1] then 'PASSOU' else 'FALHOU' end);
  end loop;
  insert into kwmt_t029 (caso, esperado, obtido, status)
  select 'FIM nada sobrou (contas|escolas)', '0|0',
         (select count(*) from auth.users where email like '%.' || sfx || '@example.com')::text || '|' ||
         (select count(*) from public.schools where name like '[TESTE-CLAUDE] 029%')::text, null;
  update kwmt_t029 set status = case when obtido = '0|0' then 'PASSOU' else 'FALHOU' end where status is null;
end $t$;
select status, caso, esperado, obtido from kwmt_t029 order by ordem;
