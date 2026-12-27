-- Testes · 007_financeiro, 008_funcoes_portais e 009_seguranca: fluxos do dia a dia
begin;
set client_min_messages = notice;
create temp table ids (k text primary key, v uuid);
create temp table dias as select ((now() at time zone 'America/Sao_Paulo')::date) as hoje;
grant all on ids, dias to anon, authenticated;
create or replace function pg_temp.em(p_dias int, p_hora text) returns timestamptz language sql as
$$ select ((select hoje from dias) + p_dias + p_hora::time) at time zone 'America/Sao_Paulo' $$;
create or replace function pg_temp.v(p_k text) returns uuid language sql as $$ select v from ids where k = p_k $$;

insert into ids values
  ('dona', teste.conta('dona@exemplo.com')), ('prof', teste.conta('prof@exemplo.com')),
  ('prof2', teste.conta('prof2@exemplo.com')),
  ('aluno', teste.conta('aluno@exemplo.com')), ('aluno2', teste.conta('aluno2@exemplo.com')),
  ('aluno3', teste.conta('aluno3@exemplo.com'));

-- Montagem da escola --------------------------------------------------------
select teste.como(pg_temp.v('dona'));
insert into ids values ('escola', public.create_school('Escola Exemplo'));
insert into ids values ('t1', public.save_teacher(pg_temp.v('escola'), null, 'Prof Um', 'prof@exemplo.com', null));
insert into ids values ('t2', public.save_teacher(pg_temp.v('escola'), null, 'Prof Dois', 'prof2@exemplo.com', null));
insert into ids values ('s1', public.save_student(pg_temp.v('escola'), null, 'Aluno Um', 'aluno@exemplo.com', null));
insert into ids values ('s2', public.save_student(pg_temp.v('escola'), null, 'Aluno Dois', 'aluno2@exemplo.com', null));
insert into ids values ('s3', public.save_student(pg_temp.v('escola'), null, 'Aluno Três', 'aluno3@exemplo.com', null));
insert into ids values ('praia', public.save_location(pg_temp.v('escola'), null, 'Praia', null, null, null));
insert into ids values ('part', public.save_lesson_type(pg_temp.v('escola'), null, 'Particular', 'private', 60, 200));
insert into ids values ('grupo', public.save_lesson_type(pg_temp.v('escola'), null, 'Grupo', 'group', 60, 120, 2));
insert into ids values ('oferta', public.save_package_offer(pg_temp.v('escola'), null, 'Pacote 10', null, 10, 1500, 90));
insert into ids values ('pkg1', public.sell_package(pg_temp.v('escola'), pg_temp.v('s1'), pg_temp.v('oferta')));
insert into ids values ('pkg2', public.sell_package(pg_temp.v('escola'), pg_temp.v('s2'), pg_temp.v('oferta')));
create temp table cv as
  select k, (select code from public.create_invite(pg_temp.v('escola'), r, pg_temp.v(k), e)) as code
    from (values ('t1','teacher','prof@exemplo.com'), ('t2','teacher','prof2@exemplo.com'),
                 ('s1','student','aluno@exemplo.com'), ('s2','student','aluno2@exemplo.com'),
                 ('s3','student','aluno3@exemplo.com')) x(k, r, e);
grant select on cv to authenticated;
select teste.como(pg_temp.v('prof'));   select public.claim_invite((select code from cv where k='t1'));
select teste.como(pg_temp.v('prof2'));  select public.claim_invite((select code from cv where k='t2'));
select teste.como(pg_temp.v('aluno'));  select public.claim_invite((select code from cv where k='s1'));
select teste.como(pg_temp.v('aluno2')); select public.claim_invite((select code from cv where k='s2'));
select teste.como(pg_temp.v('aluno3')); select public.claim_invite((select code from cv where k='s3'));

-- Professor Um atende todos os dias das 8h às 12h na praia
select teste.como(pg_temp.v('prof'));
select public.save_weekly_slot(pg_temp.v('t1'), null, d, '08:00', '12:00', pg_temp.v('praia')) from generate_series(0, 6) d;

-- Horários livres ------------------------------------------------------------
select teste.como(pg_temp.v('aluno'));
select teste.ok((select count(*) from public.free_slots(pg_temp.v('escola'), pg_temp.v('part'), (select hoje+1 from dias), (select hoje+1 from dias))) = 7,
  'amanhã: 7 horários de 1 h entre 8h e 12h (de 30 em 30 min)');
select teste.recusa($$select * from public.free_slots(pg_temp.v('escola'), pg_temp.v('part'), (select hoje from dias), (select hoje+40 from dias))$$, 'consulta maior que 31 dias é recusada', 'KWMT_INVALID_PERIOD');

-- Reserva do aluno com pacote: fica pendente e reserva 1 crédito
insert into ids values ('r1', public.book_lesson(pg_temp.v('escola'), pg_temp.v('part'), pg_temp.v('t1'), pg_temp.em(1, '08:00')));
select teste.ok((select status from public.participations where id = pg_temp.v('r1')) = 'pending', 'pedido do aluno espera aprovação');
select teste.ok((select credits_left from public.package_balances where package_id = pg_temp.v('pkg1')) = 9, 'reserva usa 1 crédito do pacote');
select teste.ok((select count(*) from public.free_slots(pg_temp.v('escola'), pg_temp.v('part'), (select hoje+1 from dias), (select hoje+1 from dias))) = 5,
  'horário reservado (e o que se sobrepõe) sai da lista');
select teste.recusa($$select public.book_lesson(pg_temp.v('escola'), pg_temp.v('part'), pg_temp.v('t1'), pg_temp.em(1, '08:15'))$$, 'horário fora da lista é recusado', 'KWMT_SLOT_UNAVAILABLE');
select teste.recusa($$select public.book_lesson(pg_temp.v('escola'), pg_temp.v('part'), pg_temp.v('t2'), pg_temp.em(1, '10:00'))$$, 'professor sem grade não recebe pedido', 'KWMT_SLOT_UNAVAILABLE');
select teste.recusa($$select public.book_lesson(pg_temp.v('escola'), pg_temp.v('part'), pg_temp.v('t1'), pg_temp.em(1, '10:00'), pg_temp.v('s2'))$$, 'aluno não reserva para outro aluno', 'KWMT_NOT_ALLOWED');
select teste.recusa($$select public.review_booking(pg_temp.v('r1'), true)$$, 'aluno não aprova o próprio pedido', 'KWMT_NOT_ALLOWED');
select teste.recusa($$select public.owner_dashboard(pg_temp.v('escola'))$$, 'aluno não vê o painel financeiro', 'KWMT_NOT_OWNER');
select teste.recusa($$select public.kwmt_book_internal(pg_temp.v('escola'), pg_temp.v('part'), pg_temp.v('t1'), now(), pg_temp.v('s1'), null, null, null, true)$$, 'núcleo da reserva não é exposto ao site', 'permission denied');

-- Professor aprova; professor de outra aula não mexe
select teste.como(pg_temp.v('prof2'));
select teste.recusa($$select public.review_booking(pg_temp.v('r1'), true)$$, 'outro professor não aprova', 'KWMT_NOT_ALLOWED');
select teste.como(pg_temp.v('prof'));
select public.review_booking(pg_temp.v('r1'), true, 'Até amanhã!');
select teste.ok((select status from public.participations where id = pg_temp.v('r1')) = 'confirmed', 'professor aprova o pedido');
select teste.ok((select count(*) from public.teacher_agenda(pg_temp.em(0, '00:00'), pg_temp.em(3, '00:00'))) = 1, 'aula aparece na agenda do professor');
select teste.ok((select participants -> 0 ->> 'name' from public.teacher_agenda(pg_temp.em(0, '00:00'), pg_temp.em(3, '00:00'))) = 'Aluno Um', 'agenda do professor mostra o aluno');

-- Cancelamento fora do prazo: crédito consumido
select teste.como(pg_temp.v('dona'));
select public.save_school_settings(pg_temp.v('escola'), null, null, null, 72, null, null, null, null);
select teste.como(pg_temp.v('aluno'));
select teste.ok(public.cancel_booking(pg_temp.v('r1'), 'Imprevisto') = 'late_cancel', 'cancelar fora do prazo não devolve o crédito');
select teste.ok((select credits_left from public.package_balances where package_id = pg_temp.v('pkg1')) = 9, 'saldo continua 9 após cancelamento tardio');
select teste.ok((select s.status from public.sessions s join public.participations p on p.session_id = s.id where p.id = pg_temp.v('r1')) = 'cancelled', 'sessão sem alunos é cancelada');

-- Cancelamento dentro do prazo: crédito devolvido
insert into ids values ('r2', public.book_lesson(pg_temp.v('escola'), pg_temp.v('part'), pg_temp.v('t1'), pg_temp.em(6, '09:00')));
select teste.ok((select credits_left from public.package_balances where package_id = pg_temp.v('pkg1')) = 8, 'nova reserva usa crédito');
select teste.ok(public.cancel_booking(pg_temp.v('r2')) = 'refunded', 'cancelar dentro do prazo devolve o crédito');
select teste.ok((select credits_left from public.package_balances where package_id = pg_temp.v('pkg1')) = 9, 'saldo volta para 9');
select teste.recusa($$select public.cancel_booking(pg_temp.v('r2'))$$, 'não cancela duas vezes', 'KWMT_CANNOT_CANCEL');

-- Remarcar: tudo ou nada
insert into ids values ('r3', public.book_lesson(pg_temp.v('escola'), pg_temp.v('part'), pg_temp.v('t1'), pg_temp.em(7, '08:00')));
insert into ids values ('r4', public.reschedule_booking(pg_temp.v('r3'), null, pg_temp.em(7, '10:00')));
select teste.ok((select status from public.participations where id = pg_temp.v('r3')) = 'cancelled' and (select status from public.participations where id = pg_temp.v('r4')) = 'pending', 'remarcar cancela a antiga e cria a nova');
select teste.ok((select credits_left from public.package_balances where package_id = pg_temp.v('pkg1')) = 8, 'remarcar não gasta crédito a mais');
select teste.recusa($$select public.reschedule_booking(pg_temp.v('r4'), null, pg_temp.em(7, '10:10'))$$, 'remarcar para horário inválido é recusado', 'KWMT_SLOT_UNAVAILABLE');
select teste.ok((select status from public.participations where id = pg_temp.v('r4')) = 'pending', 'se a remarcação falha, a aula original continua');

-- Aula em grupo: entra na mesma turma até lotar
select teste.como(pg_temp.v('aluno2'));
insert into ids values ('g1', public.book_lesson(pg_temp.v('escola'), pg_temp.v('grupo'), pg_temp.v('t1'), pg_temp.em(8, '08:00')));
select teste.como(pg_temp.v('aluno'));
select teste.ok((select seats_left from public.free_slots(pg_temp.v('escola'), pg_temp.v('grupo'), (select hoje+8 from dias), (select hoje+8 from dias)) where session_id is not null) = 1, 'turma em grupo aparece com a vaga restante');
insert into ids values ('g2', public.book_lesson(pg_temp.v('escola'), pg_temp.v('grupo'), pg_temp.v('t1'), pg_temp.em(8, '08:00')));
select teste.ok((select count(distinct session_id) from public.participations where id in (pg_temp.v('g1'), pg_temp.v('g2'))) = 1, 'segundo aluno entra na mesma turma');
select teste.como(pg_temp.v('aluno3'));
select teste.recusa($$select public.book_lesson(pg_temp.v('escola'), pg_temp.v('grupo'), pg_temp.v('t1'), pg_temp.em(8, '08:00'))$$, 'turma lotada não aparece nem aceita mais alunos', 'KWMT_SLOT_UNAVAILABLE');

-- Regra "só com pacote"
select teste.como(pg_temp.v('dona'));
select public.save_school_settings(pg_temp.v('escola'), null, false, null, null, null, null, null, null);
select teste.como(pg_temp.v('aluno3'));
select teste.recusa($$select public.book_lesson(pg_temp.v('escola'), pg_temp.v('part'), pg_temp.v('t1'), pg_temp.em(9, '08:00'))$$, 'sem pacote, escola que exige pacote recusa', 'KWMT_PACKAGE_REQUIRED');

-- Proprietária: encaixe confirmado, conflito de professor, aula passada e presença
select teste.como(pg_temp.v('dona'));
select public.save_school_settings(pg_temp.v('escola'), null, true, null, null, 'refund', null, null, null);
insert into ids values ('o1', public.book_lesson(pg_temp.v('escola'), pg_temp.v('part'), pg_temp.v('t2'), pg_temp.em(-1, '15:00'), pg_temp.v('s3')));
select teste.ok((select status = 'confirmed' and price = 200 from public.participations where id = pg_temp.v('o1')), 'encaixe da proprietária já entra confirmado; avulsa guarda o preço');
select teste.recusa($$select public.book_lesson(pg_temp.v('escola'), pg_temp.v('part'), pg_temp.v('t2'), pg_temp.em(-1, '15:30'), pg_temp.v('s2'))$$, 'professor ocupado não recebe segunda aula', 'KWMT_TEACHER_BUSY');
insert into ids values ('o2', public.book_lesson(pg_temp.v('escola'), pg_temp.v('grupo'), pg_temp.v('t1'), pg_temp.em(-2, '09:00'), pg_temp.v('s1')));
select public.book_lesson(pg_temp.v('escola'), pg_temp.v('grupo'), pg_temp.v('t1'), pg_temp.em(-2, '09:00'), pg_temp.v('s2'));
select public.save_payout_rule(pg_temp.v('escola'), null, null, 'fixed', 50);
select public.save_payout_rule(pg_temp.v('escola'), pg_temp.v('t1'), pg_temp.v('grupo'), 'percent', 40);

select teste.como(pg_temp.v('prof'));
select teste.recusa($$select public.mark_attendance(pg_temp.v('o1'), 'attended')$$, 'professor não marca presença em aula de outro', 'KWMT_NOT_ALLOWED');
select public.mark_attendance(pg_temp.v('o2'), 'attended');
select teste.ok((select s.status from public.sessions s join public.participations p on p.session_id = s.id where p.id = pg_temp.v('o2')) = 'scheduled', 'aula só fica realizada quando todos tiverem presença/falta');
select public.mark_attendance(id, 'no_show') from public.participations
 where session_id = (select session_id from public.participations where id = pg_temp.v('o2')) and id <> pg_temp.v('o2');
select teste.ok((select s.status from public.sessions s join public.participations p on p.session_id = s.id where p.id = pg_temp.v('o2')) = 'completed', 'com todos marcados, a aula fica realizada');
select teste.ok((select count(*) from public.package_balances) = 0, 'professor não vê pacotes nem saldos dos alunos');
reset role;
select teste.ok((select credits_left from public.package_balances where package_id = pg_temp.v('pkg2')) = 9, 'falta devolve o crédito quando a regra da escola é devolver');
select teste.como(pg_temp.v('prof'));
select teste.ok((select payout from public.teacher_earnings(pg_temp.v('escola'), pg_temp.v('t1'), (select hoje-7 from dias), (select hoje from dias))) = 60,
  'repasse: 40% de 1 aluno presente (pacote de R$ 1.500 ÷ 10 = R$ 150)');
select teste.recusa($$select * from public.teacher_earnings(pg_temp.v('escola'), pg_temp.v('t2'), (select hoje-7 from dias), (select hoje from dias))$$, 'professor não vê ganhos de outro', 'KWMT_NOT_ALLOWED');
select teste.recusa($$select public.mark_attendance(pg_temp.v('g1'), 'attended')$$, 'presença antes da aula começar é recusada', 'KWMT_LESSON_NOT_STARTED');

select teste.como(pg_temp.v('prof2'));
select public.mark_attendance(pg_temp.v('o1'), 'attended');
select teste.ok((select payout from public.teacher_earnings(pg_temp.v('escola'), pg_temp.v('t2'), (select hoje-7 from dias), (select hoje from dias))) = 50,
  'repasse padrão da escola: R$ 50 por aula');

-- Financeiro ---------------------------------------------------------------
select teste.como(pg_temp.v('dona'));
insert into ids values ('pg1', public.record_payment(pg_temp.v('escola'), 300, 'pix', null, null, pg_temp.v('pkg1')));
select teste.ok((select student_id from public.payments where id = pg_temp.v('pg1')) = pg_temp.v('s1'), 'pagamento de pacote fica ligado ao aluno do pacote');
select public.refund_payment(pg_temp.v('pg1'), 100, 'Desconto combinado');
select teste.recusa($$select public.refund_payment(pg_temp.v('pg1'), 250, 'Demais')$$, 'estorno maior que o recebido é recusado', 'KWMT_REFUND_TOO_HIGH');
select teste.recusa($$select public.record_payment(pg_temp.v('escola'), 50, 'pix', null, pg_temp.v('s2'), pg_temp.v('pkg1'))$$, 'pacote de outro aluno é recusado', 'KWMT_NOT_FOUND');
select public.save_expense(pg_temp.v('escola'), null, 'Parafina', 40, null, 'equipment');
select public.record_teacher_payout(pg_temp.v('escola'), pg_temp.v('t2'), (select hoje-7 from dias), (select hoje from dias), 20);
create temp table painel as select public.owner_dashboard(pg_temp.v('escola')) as j;
grant select on painel to authenticated;
select teste.ok((select (j->>'received')::numeric from painel) = 200, 'painel: recebido no mês = 300 − 100 de estorno');
select teste.ok((select (j->>'expenses')::numeric from painel) = 40, 'painel: despesas do mês');
select teste.ok((select (j->>'cash_balance')::numeric from painel) = 140, 'painel: saldo = 200 − 40 − 20 pagos ao professor');
select teste.ok((select (j->>'pending_requests')::int from painel) = 3, 'painel: 3 pedidos pendentes (remarcada + 2 da turma)');

-- Fechamento de período
select teste.recusa($$select public.close_period(pg_temp.v('escola'), (select hoje-30 from dias), (select hoje from dias))$$, 'não fecha período que ainda não terminou', 'KWMT_PERIOD_NOT_OVER');
insert into ids values ('fech', public.close_period(pg_temp.v('escola'), (select hoje-60 from dias), (select hoje-31 from dias)));
select teste.recusa($$select public.save_expense(pg_temp.v('escola'), null, 'Antiga', 10, (select hoje-40 from dias))$$, 'não lança despesa em período fechado', 'KWMT_PERIOD_CLOSED');
select teste.recusa($$select public.close_period(pg_temp.v('escola'), (select hoje-35 from dias), (select hoje-32 from dias))$$, 'não fecha de novo parte de um período fechado', 'KWMT_PERIOD_OVERLAP');
select public.reopen_period(pg_temp.v('fech'));
select public.save_expense(pg_temp.v('escola'), null, 'Antiga', 10, (select hoje-40 from dias));
select teste.ok(true, 'reaberto o período, o lançamento é aceito');
select teste.ok((select count(*) from public.change_log where table_name = 'period_closings' and action = 'DELETE') = 1, 'reabertura fica registrada no histórico');

-- Aluno vê os próprios pagamentos e a agenda
select teste.como(pg_temp.v('aluno'));
select teste.ok((select count(*) from public.payments) = 1 and (select count(*) from public.payment_refunds) = 1, 'aluno vê o próprio pagamento e estorno');
select teste.ok((select count(*) from public.expenses) = 0, 'aluno não vê despesas');
select teste.ok((select count(*) from public.student_agenda(pg_temp.v('escola'), pg_temp.em(-7, '00:00'), pg_temp.em(30, '00:00'))) >= 5, 'agenda do aluno lista as aulas dele');

rollback;
