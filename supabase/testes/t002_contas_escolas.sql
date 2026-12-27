-- Testes · 002_contas_escolas (roda numa transação desfeita no fim)
begin;
set client_min_messages = notice;
create temp table ids (k text primary key, v uuid);
grant all on ids to anon, authenticated;

-- Contas de teste (como se tivessem se cadastrado pelo site)
insert into ids values
  ('dona',  teste.conta('dona@exemplo.com', 'Dona Teste', '+5511987654321')),
  ('prof',  teste.conta('prof@exemplo.com', 'Prof Teste', 'telefone-errado')),
  ('aluno', teste.conta('aluno@exemplo.com', 'Aluno Teste')),
  ('outra', teste.conta('outra@exemplo.com', 'Outra Dona'));

select teste.ok((select count(*) from public.profiles) = 4, 'cadastro cria o perfil automaticamente');
select teste.ok((select phone from public.profiles where id = (select v from ids where k='dona')) = '+5511987654321', 'telefone válido é guardado');
select teste.ok((select phone from public.profiles where id = (select v from ids where k='prof')) is null, 'telefone inválido no cadastro não é guardado');

-- Visitante sem login
select teste.como(null);
select teste.recusa($$select public.create_school('Escola X')$$, 'visitante não cria escola', 'permission denied');
select teste.recusa($$select count(*) from public.profiles$$, 'visitante não lê nenhuma tabela', 'permission denied');

-- Dona cria a escola
select teste.como((select v from ids where k='dona'));
insert into ids values ('escola', public.create_school('Escola Exemplo'));
select teste.ok((select count(*) from public.get_my_contexts() where role = 'owner') = 1, 'quem cria a escola vira proprietária');
select teste.recusa($$select public.create_school('Escola Y', 'surf_school', 'Lugar/Inexistente')$$, 'fuso inexistente é recusado', 'KWMT_INVALID_TIMEZONE');
select teste.recusa($$select public.create_school('   ')$$, 'nome vazio é recusado', 'KWMT_NAME_REQUIRED');

insert into ids values ('t1', public.save_teacher((select v from ids where k='escola'), null, 'Prof Teste', 'PROF@exemplo.com', '+5511911112222'));
insert into ids values ('s1', public.save_student((select v from ids where k='escola'), null, 'Aluno Teste', 'aluno@exemplo.com', null));
select teste.ok((select email from public.teachers where id = (select v from ids where k='t1')) = 'prof@exemplo.com', 'e-mail do professor fica em minúsculas');
select teste.recusa($$select public.save_student((select v from ids where k='escola'), null, 'X', null, '11 9999')$$, 'telefone fora do padrão é recusado', 'KWMT_INVALID_PHONE');

-- Escrita direta nas tabelas é bloqueada
select teste.recusa($$insert into public.teachers (school_id, name) values ((select v from ids where k='escola'), 'Direto')$$, 'não grava direto na tabela de professores');
select teste.recusa($$update public.schools set name = 'Hack' where id = (select v from ids where k='escola')$$, 'proprietária não altera a escola direto na tabela', 'permission denied');
select teste.recusa($$delete from public.memberships$$, 'ninguém apaga vínculos direto na tabela', 'permission denied');
select teste.ok((select name from public.schools where id = (select v from ids where k='escola')) = 'Escola Exemplo', 'alteração direta na escola não tem efeito (RLS)');

-- Convites
create temp table conv as select * from public.create_invite((select v from ids where k='escola'), 'teacher', (select v from ids where k='t1'), 'prof@exemplo.com');
create temp table conv_a as select * from public.create_invite((select v from ids where k='escola'), 'student', (select v from ids where k='s1'), 'aluno@exemplo.com');
grant select on conv, conv_a to authenticated;
select teste.ok((select count(*) from public.get_my_contexts()) = 1, 'apagar vínculos direto não tem efeito (RLS)');
select teste.ok((select length(code) from conv) = 8, 'código de convite tem 8 caracteres');

-- Outra dona não enxerga nem mexe na escola
select teste.como((select v from ids where k='outra'));
select teste.ok((select count(*) from public.schools) = 0, 'outra conta não vê a escola');
select teste.ok((select count(*) from public.teachers) = 0, 'outra conta não vê professores');
select teste.recusa($$select public.save_teacher((select v from ids where k='escola'), null, 'Intruso', null, null)$$, 'outra conta não cadastra professor', 'KWMT_NOT_OWNER');
select teste.recusa($$select * from public.claim_invite((select code from conv))$$, 'convite com e-mail de outra pessoa é recusado', 'KWMT_INVITE_OTHER_EMAIL');

-- Professor usa o convite
select teste.como((select v from ids where k='prof'));
select teste.recusa($$select * from public.list_school_teachers((select v from ids where k='escola'))$$, 'sem vínculo não lista professores', 'KWMT_NOT_MEMBER');
select teste.ok((select role from public.claim_invite(lower((select code from conv)))) = 'teacher', 'professor usa o convite (aceita minúsculas)');
select teste.ok((select count(*) from public.get_my_contexts() where role = 'teacher' and teacher_id = (select v from ids where k='t1')) = 1, 'professor aparece ligado ao cadastro');
select teste.recusa($$select * from public.claim_invite((select code from conv))$$, 'convite não pode ser usado duas vezes', 'KWMT_INVITE_USED');
select teste.ok((select count(*) from public.teachers) = 1, 'professor vê só o próprio cadastro');
select teste.ok((select count(*) from public.students) = 0, 'professor não vê a lista de alunos (ainda sem aulas)');
select teste.ok((select count(*) from public.list_school_teachers((select v from ids where k='escola'))) = 1, 'professor vê nomes da equipe pela função');
select teste.ok((select count(*) from public.invites) = 0, 'professor não vê convites');

-- Aluno
select teste.como((select v from ids where k='aluno'));
select teste.ok((select role from public.claim_invite((select code from conv_a))) = 'student', 'aluno usa o convite');
select teste.ok((select count(*) from public.students) = 1, 'aluno vê só o próprio cadastro');
select teste.ok((select count(*) from public.change_log) = 0, 'aluno não vê o histórico');
select public.update_my_profile('Aluno Novo Nome', '+5521988887777', false);
select teste.ok((select full_name from public.profiles) = 'Aluno Novo Nome', 'aluno atualiza o próprio perfil');

-- Dona desativa o professor: ele perde o acesso
select teste.como((select v from ids where k='dona'));
select public.save_teacher((select v from ids where k='escola'), (select v from ids where k='t1'), 'Prof Teste', 'prof@exemplo.com', null, false);
select teste.ok((select count(*) from public.change_log where table_name = 'teachers') >= 3, 'histórico registra as alterações de professores');
select teste.como((select v from ids where k='prof'));
select teste.ok((select count(*) from public.get_my_contexts()) = 0, 'professor desativado perde o acesso');

-- Convite vencido
select teste.como((select v from ids where k='dona'));
insert into ids values ('s2', public.save_student((select v from ids where k='escola'), null, 'Aluno Dois', null, null));
create temp table conv_b as select * from public.create_invite((select v from ids where k='escola'), 'student', (select v from ids where k='s2'), 'outra@exemplo.com');
grant select on conv_b to authenticated;
reset role;
update public.invites set expires_at = now() - interval '1 minute' where code = (select code from conv_b);
select teste.como((select v from ids where k='outra'));
select teste.recusa($$select * from public.claim_invite((select code from conv_b))$$, 'convite vencido é recusado', 'KWMT_INVITE_EXPIRED');

rollback;
