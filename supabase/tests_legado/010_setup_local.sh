N=/var/lib/postgresql/kwmtsim; P="psql -h $N -U postgres"
$P -q -c "drop database if exists t10" -c "create database t10 template sim_base" 2>/dev/null
$P -d t10 -q -c "grant usage on schema auth to authenticated" -c "alter table auth.users add column if not exists email_confirmed_at timestamptz"
$P -d t10 -q -v ON_ERROR_STOP=1 -f "$(dirname "$0")/../migrations_legado/"010_agenda_disponibilidade_reservas.sql 2>&1 | grep -v NOTICE
# pacotes novos SÓ para este teste local
$P -d t10 -q -v ON_ERROR_STOP=1 -c "insert into student_packages(id,school_id,student_id,package_offer_id,lessons_purchased,contracted_amount) values
 ('cccccccc-0000-4000-8000-00000000000a','1216c498-83ba-492d-b739-a66bd06bcd30','1dd25320-3b43-4c21-89d8-c7ecf9b4daa7','f79ebf48-a7c5-4e6c-83dd-a1d3ac9ac3be',1,0),
 ('cccccccc-0000-4000-8000-00000000000b','1216c498-83ba-492d-b739-a66bd06bcd30','b31d4d67-1d33-47d6-a997-42ac3b087825','32a427d1-2010-4170-9d86-73330f317bc6',2,0)"
