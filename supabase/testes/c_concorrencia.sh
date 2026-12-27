#!/usr/bin/env bash
# KWMT · teste de CONCORRÊNCIA: dois pedidos de verdade ao mesmo tempo, em
# conexões separadas. O primeiro segura a transação aberta por 1 segundo; o
# segundo chega no meio. Só um pode ganhar. Roda no Postgres LOCAL (kwmt_teste).
set -uo pipefail
SOCK="${1:-/var/lib/postgresql/kwmt-novo}"; PORT="${2:-5444}"
P=(psql -h "$SOCK" -p "$PORT" -U postgres -X -q -d kwmt_teste -v ON_ERROR_STOP=1)
falhas=0

"${P[@]}" >/dev/null <<'SQL'
set client_min_messages = warning;
drop table if exists teste.conc;
create table teste.conc (k text primary key, v uuid);
grant select, insert on teste.conc to authenticated;
create or replace function teste.c(p_k text) returns uuid language sql stable as $$ select v from teste.conc where k = p_k $$;
create or replace function teste.quando(p_dias int, p_hora text) returns timestamptz language sql stable as
$$ select (((now() at time zone 'America/Sao_Paulo')::date + p_dias) + p_hora::time) at time zone 'America/Sao_Paulo' $$;
grant execute on function teste.c(text), teste.quando(int, text) to authenticated;
insert into teste.conc values
  ('dona', teste.conta('c.dona@exemplo.com')), ('prof', teste.conta('c.prof@exemplo.com')),
  ('a1', teste.conta('c.a1@exemplo.com')), ('a2', teste.conta('c.a2@exemplo.com')), ('a3', teste.conta('c.a3@exemplo.com'));
select teste.como(teste.c('dona'));
insert into teste.conc values ('escola', public.create_school('Escola Concorrência'));
insert into teste.conc values ('t', public.save_teacher(teste.c('escola'), null, 'Prof', 'c.prof@exemplo.com', null));
insert into teste.conc values ('s1', public.save_student(teste.c('escola'), null, 'A1', 'c.a1@exemplo.com', null));
insert into teste.conc values ('s2', public.save_student(teste.c('escola'), null, 'A2', 'c.a2@exemplo.com', null));
insert into teste.conc values ('s3', public.save_student(teste.c('escola'), null, 'A3', 'c.a3@exemplo.com', null));
insert into teste.conc values ('part', public.save_lesson_type(teste.c('escola'), null, 'Particular', 'private', 60, 200));
insert into teste.conc values ('grupo', public.save_lesson_type(teste.c('escola'), null, 'Grupo', 'group', 60, 100, 2));
insert into teste.conc values ('oferta', public.save_package_offer(teste.c('escola'), null, 'Um crédito', null, 1, 200, 30));
insert into teste.conc values ('pkg', public.sell_package(teste.c('escola'), teste.c('s3'), teste.c('oferta')));
select public.save_school_settings(teste.c('escola'), true, null, null, null, null, null, null, null);
create temp table cv as select k, (select code from public.create_invite(teste.c('escola'), r, teste.c(k), e)) as code
  from (values ('t','teacher','c.prof@exemplo.com'), ('s1','student','c.a1@exemplo.com'),
               ('s2','student','c.a2@exemplo.com'), ('s3','student','c.a3@exemplo.com')) x(k, r, e);
grant select on cv to authenticated;
select teste.como(teste.c('prof')); select public.claim_invite((select code from cv where k='t'));
select public.save_weekly_slot(teste.c('t'), null, d, '06:00', '18:00', null) from generate_series(0, 6) d;
select teste.como(teste.c('a1')); select public.claim_invite((select code from cv where k='s1'));
select teste.como(teste.c('a2')); select public.claim_invite((select code from cv where k='s2'));
select teste.como(teste.c('a3')); select public.claim_invite((select code from cv where k='s3'));
SQL

# corrida <nome> <sql do primeiro> <sql do segundo> <trecho de erro esperado no perdedor>
corrida() {
  local nome="$1" a="$2" b="$3" esperado="$4" oa ob
  oa="$(mktemp)"; ob="$(mktemp)"
  "${P[@]}" -c "begin" -c "$a" -c "select pg_sleep(1)" -c "commit" >"$oa" 2>&1 &
  local pid=$!
  sleep 0.3
  "${P[@]}" -c "begin" -c "$b" -c "commit" >"$ob" 2>&1
  wait "$pid"
  if grep -q ERROR "$oa"; then echo "   FALHOU - $nome: o primeiro pedido devia ganhar"; cat "$oa"; falhas=1
  elif ! grep -q "$esperado" "$ob"; then echo "   FALHOU - $nome: o segundo devia ser recusado com $esperado"; cat "$ob"; falhas=1
  else echo "   ok - $nome (segundo recusado: $esperado)"; fi
  rm -f "$oa" "$ob"
}

corrida "dois alunos no mesmo horário particular, ao mesmo tempo" \
  "select teste.como(teste.c('a1')); select public.book_lesson(teste.c('escola'), teste.c('part'), teste.c('t'), teste.quando(3, '09:00'))" \
  "select teste.como(teste.c('a2')); select public.book_lesson(teste.c('escola'), teste.c('part'), teste.c('t'), teste.quando(3, '09:00'))" \
  "KWMT_TEACHER_BUSY"

corrida "último crédito usado em dois horários ao mesmo tempo" \
  "select teste.como(teste.c('a3')); select public.book_lesson(teste.c('escola'), teste.c('part'), teste.c('t'), teste.quando(4, '09:00'), null, teste.c('pkg'))" \
  "select teste.como(teste.c('a3')); select public.book_lesson(teste.c('escola'), teste.c('part'), teste.c('t'), teste.quando(4, '14:00'), null, teste.c('pkg'))" \
  "KWMT_NO_CREDITS"

"${P[@]}" -c "select teste.como(teste.c('a3')); select public.cancel_booking((select id from public.participations where student_id = teste.c('s3') and status = 'confirmed'))" >/dev/null
"${P[@]}" -c "select teste.como(teste.c('a3')); select public.book_lesson(teste.c('escola'), teste.c('grupo'), teste.c('t'), teste.quando(6, '08:00'), null, teste.c('pkg'))" >/dev/null

corrida "dois alunos disputando a última vaga da turma" \
  "select teste.como(teste.c('a1')); select public.book_lesson(teste.c('escola'), teste.c('grupo'), teste.c('t'), teste.quando(6, '08:00'))" \
  "select teste.como(teste.c('a2')); select public.book_lesson(teste.c('escola'), teste.c('grupo'), teste.c('t'), teste.quando(6, '08:00'))" \
  "KWMT_SESSION_FULL"

conta="$("${P[@]}" -At -c "select (select count(*) from public.participations p join public.sessions s on s.id = p.session_id where s.school_id = teste.c('escola') and s.starts_at = teste.quando(6, '08:00') and p.status in ('pending','confirmed'))::text || '/' || (select credits_left::text from public.package_balances where package_id = teste.c('pkg'))")"
if [ "$conta" = "2/0" ]; then echo "   ok - turma ficou com exatamente 2 alunos e o pacote com 0 créditos (nunca negativo)"
else echo "   FALHOU - esperado 2 alunos / 0 créditos, veio $conta"; falhas=1; fi

exit "$falhas"
