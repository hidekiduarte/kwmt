-- Testes · 003_catalogo_regras e 004_disponibilidade
begin;
set client_min_messages = notice;
create temp table ids (k text primary key, v uuid);
grant all on ids to anon, authenticated;
insert into ids values
  ('dona',  teste.conta('dona@exemplo.com', 'Dona')),
  ('prof',  teste.conta('prof@exemplo.com', 'Prof')),
  ('aluno', teste.conta('aluno@exemplo.com', 'Aluno'));

select teste.como((select v from ids where k='dona'));
insert into ids values ('escola', public.create_school('Escola Exemplo'));
select teste.ok((select count(*) from public.school_settings) = 1, 'escola nova já vem com regras padrão');
select teste.ok((select auto_confirm = false and cancel_deadline_hours = 24 from public.school_settings), 'padrões: pedido espera aprovação, cancelamento até 24 h');

insert into ids values ('praia', public.save_location((select v from ids where k='escola'), null, 'Praia Exemplo', null, 'Cidade', 'sp'));
select teste.ok((select state from public.locations) = 'SP', 'UF fica em maiúsculas');
select teste.recusa($$select public.save_location((select v from ids where k='escola'), null, 'praia exemplo')$$, 'local com nome repetido é recusado', 'KWMT_DUPLICATE_NAME');

insert into ids values ('grupo', public.save_lesson_type((select v from ids where k='escola'), null, 'Aula em grupo', 'group', 90, 120.555, 8));
insert into ids values ('part',  public.save_lesson_type((select v from ids where k='escola'), null, 'Particular', 'private', 60, 200, 5));
select teste.ok((select price from public.lesson_types where id = (select v from ids where k='grupo')) = 120.56, 'preço arredondado em centavos');
select teste.ok((select default_capacity from public.lesson_types where id = (select v from ids where k='part')) = 1, 'particular sempre tem 1 vaga');
select teste.recusa($$select public.save_lesson_type((select v from ids where k='escola'), null, 'Grupo pequeno', 'group', 60, 100, 1)$$, 'grupo com 1 vaga é recusado', 'KWMT_INVALID_CAPACITY');
select teste.recusa($$select public.save_lesson_type((select v from ids where k='escola'), null, 'Negativa', 'private', 60, -1)$$, 'preço negativo é recusado', 'KWMT_INVALID_PRICE');
select teste.recusa($$select public.save_lesson_type((select v from ids where k='escola'), null, 'Curta', 'private', 5, 10)$$, 'duração fora do limite é recusada', 'KWMT_INVALID_LESSON_TYPE');

select public.save_school_settings((select v from ids where k='escola'), true, null, 60, null, 'refund', null, 'propose', null);
select teste.ok((select auto_confirm and min_advance_minutes = 60 and no_show_policy = 'refund' and owner_availability_control = 'propose' from public.school_settings), 'proprietária altera as regras');
select teste.recusa($$select public.save_school_settings((select v from ids where k='escola'), null, null, null, null, 'perdoa', null, null, null)$$, 'regra com valor inválido é recusada', 'KWMT_INVALID_SETTINGS');

-- Professor (com conta) e aluno
insert into ids values ('t1', public.save_teacher((select v from ids where k='escola'), null, 'Prof', 'prof@exemplo.com', null));
insert into ids values ('s1', public.save_student((select v from ids where k='escola'), null, 'Aluno', 'aluno@exemplo.com', null));
create temp table cv as select (select code from public.create_invite((select v from ids where k='escola'), 'teacher', (select v from ids where k='t1'), 'prof@exemplo.com')) c1,
                               (select code from public.create_invite((select v from ids where k='escola'), 'student', (select v from ids where k='s1'), 'aluno@exemplo.com')) c2;
grant select on cv to authenticated;
select teste.como((select v from ids where k='prof')); select public.claim_invite((select c1 from cv));
select teste.como((select v from ids where k='aluno')); select public.claim_invite((select c2 from cv));
select teste.ok((select count(*) from public.lesson_types) = 2, 'aluno vê as modalidades da escola');
select teste.ok((select count(*) from public.teacher_weekly_slots) = 0, 'aluno não vê a grade dos professores direto');
select teste.recusa($$select public.save_weekly_slot((select v from ids where k='t1'), null, 1, '08:00', '12:00')$$, 'aluno não mexe na grade', 'KWMT_NOT_ALLOWED');

-- Professor monta a própria grade
select teste.como((select v from ids where k='prof'));
insert into ids values ('seg', public.save_weekly_slot((select v from ids where k='t1'), null, 1, '08:00', '12:00', (select v from ids where k='praia')));
select teste.ok((select status from public.teacher_weekly_slots where id = (select v from ids where k='seg')) = 'active', 'horário do próprio professor vale na hora');
select teste.recusa($$select public.save_weekly_slot((select v from ids where k='t1'), null, 1, '11:00', '13:00')$$, 'horário sobreposto é recusado', 'KWMT_SLOT_OVERLAP');
select public.save_weekly_slot((select v from ids where k='t1'), null, 1, '12:00', '14:00');
select teste.ok((select count(*) from public.teacher_weekly_slots where weekday = 1) = 2, 'horário encostado (12h) é aceito');
select teste.recusa($$select public.save_weekly_slot((select v from ids where k='t1'), null, 2, '10:00', '09:00')$$, 'fim antes do início é recusado', 'KWMT_INVALID_TIME_RANGE');
insert into ids values ('folga', public.save_availability_exception((select v from ids where k='t1'), null, '2027-01-10 00:00-03', '2027-01-12 00:00-03', 'block', null, 'Viagem'));
select teste.recusa($$select public.save_availability_exception((select v from ids where k='t1'), null, '2027-01-01', '2027-06-01', 'block')$$, 'bloqueio maior que 62 dias é recusado', 'KWMT_INVALID_TIME_RANGE');

-- Proprietária no modo "propor"
select teste.como((select v from ids where k='dona'));
insert into ids values ('prop', public.save_weekly_slot((select v from ids where k='t1'), (select v from ids where k='seg'), 1, '07:00', '11:00'));
select teste.ok((select status from public.teacher_weekly_slots where id = (select v from ids where k='prop')) = 'proposed', 'mudança da proprietária vira proposta');
select teste.ok((select start_time from public.teacher_weekly_slots where id = (select v from ids where k='seg')) = '08:00', 'horário original continua valendo até o aceite');
select teste.recusa($$select public.delete_weekly_slot((select v from ids where k='seg'))$$, 'no modo propor a proprietária não apaga horário', 'KWMT_AVAILABILITY_PROPOSE_ONLY');
select teste.recusa($$select public.respond_availability_proposal('slot', (select v from ids where k='prop'), true)$$, 'proprietária não aceita a própria proposta', 'KWMT_NOT_ALLOWED');

select teste.como((select v from ids where k='prof'));
select public.respond_availability_proposal('slot', (select v from ids where k='prop'), true);
select teste.ok((select count(*) from public.teacher_weekly_slots where id = (select v from ids where k='seg')) = 0, 'ao aceitar, o horário antigo sai');
select teste.ok((select status from public.teacher_weekly_slots where id = (select v from ids where k='prop')) = 'active', 'ao aceitar, a proposta passa a valer');

-- Modo "só o professor"
select teste.como((select v from ids where k='dona'));
select public.save_school_settings((select v from ids where k='escola'), null, null, null, null, null, null, 'none', null);
select teste.recusa($$select public.save_weekly_slot((select v from ids where k='t1'), null, 3, '08:00', '09:00')$$, 'no modo "só o professor" a proprietária não mexe', 'KWMT_AVAILABILITY_TEACHER_ONLY');

-- Modo "direto" e modalidades do professor
select public.save_school_settings((select v from ids where k='escola'), null, null, null, null, null, null, 'direct', null);
insert into ids values ('qua', public.save_weekly_slot((select v from ids where k='t1'), null, 3, '08:00', '09:00'));
select teste.ok((select status from public.teacher_weekly_slots where id = (select v from ids where k='qua')) = 'active', 'no modo direto a mudança vale na hora');
reset role;
select teste.ok(public.kwmt_teacher_teaches((select v from ids where k='t1'), (select v from ids where k='grupo')), 'sem lista, professor dá todas as modalidades');
select teste.como((select v from ids where k='dona'));
select public.set_teacher_lesson_types((select v from ids where k='t1'), array[(select v from ids where k='part')]);
reset role;
select teste.ok(not public.kwmt_teacher_teaches((select v from ids where k='t1'), (select v from ids where k='grupo')), 'com lista, só as modalidades marcadas');
select teste.como((select v from ids where k='dona'));
select teste.recusa($$select public.kwmt_teacher_teaches(null, null)$$, 'funções internas não ficam expostas ao site', 'permission denied');
select teste.recusa($$select public.set_teacher_lesson_types((select v from ids where k='t1'), array[gen_random_uuid()])$$, 'modalidade de fora da escola é recusada', 'KWMT_NOT_FOUND');

rollback;
