-- Testes · 005_agenda e 006_pacotes_saldo (travas do banco e extrato de créditos)
begin;
set client_min_messages = notice;
create temp table ids (k text primary key, v uuid);
grant all on ids to anon, authenticated;
insert into ids values
  ('dona', teste.conta('dona@exemplo.com')), ('prof', teste.conta('prof@exemplo.com')),
  ('aluno', teste.conta('aluno@exemplo.com')), ('aluno2', teste.conta('aluno2@exemplo.com'));

select teste.como((select v from ids where k='dona'));
insert into ids values ('escola', public.create_school('Escola Exemplo'));
insert into ids values ('t1', public.save_teacher((select v from ids where k='escola'), null, 'Prof', 'prof@exemplo.com', null));
insert into ids values ('t2', public.save_teacher((select v from ids where k='escola'), null, 'Prof Dois', null, null));
insert into ids values ('s1', public.save_student((select v from ids where k='escola'), null, 'Aluno', 'aluno@exemplo.com', null));
insert into ids values ('s2', public.save_student((select v from ids where k='escola'), null, 'Aluno Dois', 'aluno2@exemplo.com', null));
insert into ids values ('s3', public.save_student((select v from ids where k='escola'), null, 'Aluno Três', null, null));
insert into ids values ('grupo', public.save_lesson_type((select v from ids where k='escola'), null, 'Grupo', 'group', 60, 100, 2));
create temp table cv as select
  (select code from public.create_invite((select v from ids where k='escola'), 'teacher', (select v from ids where k='t1'), 'prof@exemplo.com')) c1,
  (select code from public.create_invite((select v from ids where k='escola'), 'student', (select v from ids where k='s1'), 'aluno@exemplo.com')) c2,
  (select code from public.create_invite((select v from ids where k='escola'), 'student', (select v from ids where k='s2'), 'aluno2@exemplo.com')) c3;
grant select on cv to authenticated;
select teste.como((select v from ids where k='prof'));   select public.claim_invite((select c1 from cv));
select teste.como((select v from ids where k='aluno'));  select public.claim_invite((select c2 from cv));
select teste.como((select v from ids where k='aluno2')); select public.claim_invite((select c3 from cv));

-- Dados de agenda criados direto (as funções de reserva estão na 008)
reset role;
with x as (insert into public.sessions (school_id, teacher_id, lesson_type_id, starts_at, ends_at, capacity)
  values ((select v from ids where k='escola'), (select v from ids where k='t1'), (select v from ids where k='grupo'), '2027-02-01 09:00-03', '2027-02-01 10:00-03', 2) returning id) insert into ids select 'ses1', id from x;
select teste.recusa($$insert into public.sessions (school_id, teacher_id, lesson_type_id, starts_at, ends_at, capacity)
  values ((select v from ids where k='escola'), (select v from ids where k='t1'), (select v from ids where k='grupo'), '2027-02-01 09:30-03', '2027-02-01 10:30-03', 2)$$,
  'professor não fica em duas sessões ao mesmo tempo', 'sessions_teacher_no_overlap');
with x as (insert into public.sessions (school_id, teacher_id, lesson_type_id, starts_at, ends_at, capacity)
  values ((select v from ids where k='escola'), (select v from ids where k='t2'), (select v from ids where k='grupo'), '2027-02-01 09:30-03', '2027-02-01 10:30-03', 2) returning id) insert into ids select 'ses2', id from x;

insert into public.participations (school_id, session_id, student_id, status)
values ((select v from ids where k='escola'), (select v from ids where k='ses1'), (select v from ids where k='s1'), 'confirmed'),
       ((select v from ids where k='escola'), (select v from ids where k='ses1'), (select v from ids where k='s2'), 'pending');
select teste.recusa($$insert into public.participations (school_id, session_id, student_id, status)
  values ((select v from ids where k='escola'), (select v from ids where k='ses1'), (select v from ids where k='s3'), 'confirmed')$$,
  'sessão lotada recusa mais um aluno (pendente também ocupa vaga)', 'KWMT_SESSION_FULL');
select teste.recusa($$insert into public.participations (school_id, session_id, student_id, status)
  values ((select v from ids where k='escola'), (select v from ids where k='ses2'), (select v from ids where k='s1'), 'confirmed')$$,
  'aluno não fica em duas aulas sobrepostas', 'KWMT_STUDENT_BUSY');
update public.participations set status = 'cancelled' where student_id = (select v from ids where k='s2');
insert into public.participations (school_id, session_id, student_id, status)
values ((select v from ids where k='escola'), (select v from ids where k='ses1'), (select v from ids where k='s3'), 'confirmed');
select teste.ok(true, 'vaga liberada pelo cancelamento pode ser usada');
select teste.recusa($$update public.sessions set capacity = 1 where id = (select v from ids where k='ses1')$$, 'não reduz vagas abaixo dos alunos marcados', 'KWMT_CAPACITY_BELOW_BOOKED');
with x as (insert into public.sessions (school_id, teacher_id, lesson_type_id, starts_at, ends_at, capacity)
  values ((select v from ids where k='escola'), (select v from ids where k='t2'), (select v from ids where k='grupo'), '2027-02-01 11:00-03', '2027-02-01 12:00-03', 2) returning id) insert into ids select 'ses3', id from x;
insert into public.participations (school_id, session_id, student_id, status)
values ((select v from ids where k='escola'), (select v from ids where k='ses3'), (select v from ids where k='s3'), 'confirmed');
select teste.recusa($$update public.sessions set starts_at = '2027-02-01 08:30-03', ends_at = '2027-02-01 09:30-03' where id = (select v from ids where k='ses3')$$,
  'mudar horário que deixaria aluno em dois lugares é recusado', 'KWMT_STUDENT_BUSY');

-- Quem vê o quê
select teste.como((select v from ids where k='prof'));
select teste.ok((select count(*) from public.sessions) = 1, 'professor vê só as próprias sessões');
select teste.ok((select count(*) from public.students) = 3, 'professor vê os alunos das próprias aulas');
select teste.como((select v from ids where k='aluno'));
select teste.ok((select count(*) from public.sessions) = 1 and (select count(*) from public.participations) = 1, 'aluno vê só as próprias aulas e a própria participação');
select teste.ok((select count(*) from public.students) = 1, 'aluno não vê os colegas de turma');

-- Pacotes e extrato
select teste.como((select v from ids where k='dona'));
insert into ids values ('oferta', public.save_package_offer((select v from ids where k='escola'), null, 'Pacote 2 aulas', null, 2, 180, 30));
insert into ids values ('pkg', public.sell_package((select v from ids where k='escola'), (select v from ids where k='s1'), (select v from ids where k='oferta')));
select teste.ok((select credits_left from public.package_balances where package_id = (select v from ids where k='pkg')) = 2, 'pacote vendido começa com os créditos da oferta');
select teste.ok((select expires_at::date from public.student_packages where id = (select v from ids where k='pkg')) = (now() + interval '30 days')::date, 'validade conta da data da compra');
select public.save_package_offer((select v from ids where k='escola'), (select v from ids where k='oferta'), 'Pacote 2 aulas', null, 2, 999, 30);
select teste.ok((select price from public.student_packages where id = (select v from ids where k='pkg')) = 180, 'mudar o preço da oferta não muda o pacote já vendido');
select public.adjust_package_credits((select v from ids where k='pkg'), -2, 'Teste de ajuste');
select teste.recusa($$select public.adjust_package_credits((select v from ids where k='pkg'), -1, 'Negativo')$$, 'saldo nunca fica negativo', 'KWMT_NO_CREDITS');
select teste.recusa($$select public.adjust_package_credits((select v from ids where k='pkg'), 1, '  ')$$, 'ajuste sem motivo é recusado', 'KWMT_REASON_REQUIRED');
reset role;
select teste.recusa($$delete from public.credit_ledger$$, 'extrato não pode ser apagado (nem pelo banco)', 'KWMT_LEDGER_APPEND_ONLY');
select teste.recusa($$update public.credit_ledger set delta = 50$$, 'extrato não pode ser alterado', 'KWMT_LEDGER_APPEND_ONLY');

select teste.como((select v from ids where k='aluno'));
select teste.ok((select count(*) from public.package_balances) = 1, 'aluno vê o próprio saldo');
select teste.ok((select count(*) from public.credit_ledger) = 2, 'aluno vê o próprio extrato');
select teste.como((select v from ids where k='aluno2'));
select teste.ok((select count(*) from public.package_balances) = 0, 'outro aluno não vê o pacote');
select teste.recusa($$select public.sell_package((select v from ids where k='escola'), (select v from ids where k='s2'), (select v from ids where k='oferta'))$$, 'aluno não vende pacote', 'KWMT_NOT_OWNER');

select teste.como((select v from ids where k='dona'));
select public.cancel_package((select v from ids where k='pkg'), 'Desistência');
select teste.ok((select status from public.student_packages where id = (select v from ids where k='pkg')) = 'cancelled', 'pacote cancelado');

rollback;
