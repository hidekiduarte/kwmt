#!/bin/bash
# Testes da migration 010 no Postgres local (banco t10 = 001–009 + dados de teste + 010)
N=/var/lib/postgresql/kwmtsim; DB=${DB:-t10}
OWN=5750db17-04b3-47bf-bcc6-975a470e8ce4; OWNE=kwmt.teste.dono+t1213@example.com
PROF=7b3e7b68-e27b-4ad2-b053-4bab36210a17; PROFE=kwmt.teste.prof.a+t1213@example.com
STA=04cb15e9-85ec-4395-ab78-2a7b28b3c8b8; STAE=kwmt.teste.aluno.a+t1213@example.com
STB=246a892a-1748-446a-adb8-08ba279dbe3b; STBE=kwmt.teste.aluno.b+t1213@example.com
ORIG=64bd8b52-63e2-4fca-a1f5-783ce6cd8b6c
SCH=1216c498-83ba-492d-b739-a66bd06bcd30; TA=446a63d5-a3ce-4606-a7b3-142f906a3197; TB=9cc385d6-8774-4754-94a1-b1d12884a257
LT=eac167ff-6255-4da8-be57-d7655920846a; LOC=6db0215d-e671-49d0-9920-e8d2c45e7e14
PKA2=cccccccc-0000-4000-8000-00000000000a; PKB2=cccccccc-0000-4000-8000-00000000000b
# slot de amanhã + 2 dias às 08:00 no horário de Brasília
D=$(TZ=America/Sao_Paulo date -d "+2 days" +%F)
S8="${D} 08:00-03"; S9="${D} 09:00-03"; S13="${D} 13:00-03"
as() { # uid email sql  -> roda como usuário autenticado numa transação confirmada
  psql -h $N -U postgres -d $DB -X -q -tA -v ON_ERROR_STOP=1 <<SQL 2>&1 | sed 's/^psql:[^E]*ERROR:  /ERRO: /'
begin;
set local role authenticated;
set local request.jwt.claims = '{"sub":"$1","email":"$2","role":"authenticated"}';
$3
commit;
SQL
}
t() { # nome esperado(ok|erro:trecho) uid email sql
  out=$(as "$3" "$4" "$5"); 
  if [[ $2 == ok ]]; then [[ $out != *ERRO* ]] && r=PASSOU || r=FALHOU; else [[ $out == *"${2#erro:}"* ]] && r=PASSOU || r=FALHOU; fi
  printf '%-7s %s\n        → %s\n' "$r" "$1" "$(echo "$out" | tr '\n' ' ' | cut -c1-170)"
}
