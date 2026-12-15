-- KWMT · Inventário do banco oficial (SOMENTE LEITURA)
-- Rodar no SQL Editor do projeto kwmt-sistema-staging (lttjqhnwaerwaqxuhgyh).
-- Rode cada bloco separadamente (I1 a I4) e envie os resultados.

-- I1 · Conta original, UID e vínculo de proprietário (devem continuar intactos)
select u.id, u.email, u.email_confirmed_at is not null as confirmado,
       m.school_id, s.name as escola, m.role, m.active
from auth.users u
left join public.school_members m on m.user_id = u.id
left join public.schools s on s.id = m.school_id
where u.id = '64bd8b52-63e2-4fca-a1f5-783ce6cd8b6c';

-- I2 · Escolas existentes e volume de dados de cada uma
select s.id, s.name, s.created_at::date,
       (select count(*) from public.school_members x where x.school_id = s.id) as vinculos,
       (select count(*) from public.teachers x where x.school_id = s.id) as professores,
       (select count(*) from public.students x where x.school_id = s.id) as alunos,
       (select count(*) from public.lessons x where x.school_id = s.id) as aulas,
       (select count(*) from public.student_packages x where x.school_id = s.id) as pacotes
from public.schools s order by s.created_at;

-- I3 · Linhas por tabela (todas as tabelas do schema public)
select c.relname as tabela,
       (xpath('/row/n/text()', query_to_xml(format('select count(*) as n from public.%I', c.relname), false, true, '')))[1]::text::bigint as linhas
from pg_class c join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public' and c.relkind in ('r','p') order by 1;

-- I4 · Schema comparado com as migrations 001–009
with esperado(mig, tipo, nome, ok) as (
  values
  -- 001 (versão da branch feature, que inclui a proteção de presença)
  ('001','tabela','profiles',                 to_regclass('public.profiles') is not null),
  ('001','tabela','schools',                  to_regclass('public.schools') is not null),
  ('001','tabela','school_members',           to_regclass('public.school_members') is not null),
  ('001','tabela','school_locations',         to_regclass('public.school_locations') is not null),
  ('001','tabela','teachers',                 to_regclass('public.teachers') is not null),
  ('001','tabela','students',                 to_regclass('public.students') is not null),
  ('001','tabela','student_private_details',  to_regclass('public.student_private_details') is not null),
  ('001','tabela','lessons',                  to_regclass('public.lessons') is not null),
  ('001','tabela','equipment',                to_regclass('public.equipment') is not null),
  ('001','tabela','rentals',                  to_regclass('public.rentals') is not null),
  ('001','tabela','school_expenses',          to_regclass('public.school_expenses') is not null),
  ('001','tabela','lesson_payouts',           to_regclass('public.lesson_payouts') is not null),
  ('001','tabela','audit_logs',               to_regclass('public.audit_logs') is not null),
  ('001','view','public_school_locations',    to_regclass('public.public_school_locations') is not null),
  ('001','função','create_school',            exists(select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='create_school')),
  ('001','função','confirm_lesson_attendance',exists(select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='confirm_lesson_attendance')),
  ('001','função','is_school_owner',          exists(select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='is_school_owner')),
  ('001','função','write_kwmt_audit_log',     exists(select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='write_kwmt_audit_log')),
  ('001','trigger','auth.users.on_auth_user_created', exists(select 1 from pg_trigger where tgname='on_auth_user_created' and tgrelid='auth.users'::regclass)),
  ('001','versão nova','guard_lesson_attendance_fields (só na feature)', exists(select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='guard_lesson_attendance_fields')),
  ('001','versão nova','confirm_lesson_attendance com marcador (só na feature)', exists(select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='confirm_lesson_attendance' and p.prosrc like '%kwmt.confirm_lesson_attendance%')),
  -- 002
  ('002','tabela','lesson_types',             to_regclass('public.lesson_types') is not null),
  ('002','tabela','package_offers',           to_regclass('public.package_offers') is not null),
  ('002','tabela','student_packages',         to_regclass('public.student_packages') is not null),
  ('002','tabela','teacher_payout_rules',     to_regclass('public.teacher_payout_rules') is not null),
  ('002','tabela','lesson_financial_records', to_regclass('public.lesson_financial_records') is not null),
  -- 003
  ('003','coluna','lessons.lesson_type_id',      exists(select 1 from information_schema.columns where table_schema='public' and table_name='lessons' and column_name='lesson_type_id')),
  ('003','coluna','lessons.student_package_id',  exists(select 1 from information_schema.columns where table_schema='public' and table_name='lessons' and column_name='student_package_id')),
  ('003','coluna','student_packages.lessons_used',exists(select 1 from information_schema.columns where table_schema='public' and table_name='student_packages' and column_name='lessons_used')),
  ('003','função','record_lesson_financials',    exists(select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='record_lesson_financials')),
  ('003','função','validate_scheduled_lesson_package', exists(select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='validate_scheduled_lesson_package')),
  -- 004
  ('004','coluna','schools.package_debt_limit',  exists(select 1 from information_schema.columns where table_schema='public' and table_name='schools' and column_name='package_debt_limit')),
  ('004','tabela','package_receipts',            to_regclass('public.package_receipts') is not null),
  ('004','tabela','package_receipt_voids',       to_regclass('public.package_receipt_voids') is not null),
  ('004','tabela','package_receipt_refunds',     to_regclass('public.package_receipt_refunds') is not null),
  ('004','view','owner_student_package_balances',to_regclass('public.owner_student_package_balances') is not null),
  ('004','função','guard_package_debt_before_lesson_completion', exists(select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='guard_package_debt_before_lesson_completion')),
  -- 005
  ('005','função','create_student_package',      exists(select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='create_student_package')),
  -- 006
  ('006','coluna','teacher_payout_rules.payout_value', exists(select 1 from information_schema.columns where table_schema='public' and table_name='teacher_payout_rules' and column_name='payout_value')),
  ('006','coluna','teacher_payout_rules.payout_type',  exists(select 1 from information_schema.columns where table_schema='public' and table_name='teacher_payout_rules' and column_name='payout_type')),
  ('006','função','create_school_teacher',       exists(select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='create_school_teacher')),
  ('006','função','save_teacher_payout_rule',    exists(select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='save_teacher_payout_rule')),
  ('006','versão nova','record_lesson_financials usa payout_type', exists(select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='record_lesson_financials' and p.prosrc like '%payout_type%')),
  -- 007
  ('007','coluna','lessons.location_id',         exists(select 1 from information_schema.columns where table_schema='public' and table_name='lessons' and column_name='location_id')),
  ('007','função','validate_lesson_location',    exists(select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='validate_lesson_location')),
  -- 008
  ('008','função','get_school_location_financial_report', exists(select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='get_school_location_financial_report')),
  -- 009
  ('009','tabela','student_accounts',            to_regclass('public.student_accounts') is not null),
  ('009','tabela','student_access_invites',      to_regclass('public.student_access_invites') is not null),
  ('009','tabela','teacher_access_invites',      to_regclass('public.teacher_access_invites') is not null),
  ('009','tabela','booking_requests',            to_regclass('public.booking_requests') is not null),
  ('009','função','claim_teacher_access',        exists(select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='claim_teacher_access')),
  ('009','função','request_student_booking',     exists(select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='request_student_booking')),
  ('009','versão nova','convites usam extensions.gen_random_bytes', exists(select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname='create_teacher_access_invite' and p.prosrc like '%extensions.gen_random_bytes%'))
)
select mig as migration,
       count(*) filter (where ok) || ' de ' || count(*) as itens_encontrados,
       case when bool_and(ok) then 'APLICADA'
            when bool_or(ok)  then 'PARCIAL'
            else 'NÃO APLICADA' end as situacao,
       coalesce(string_agg(tipo || ': ' || nome, ' | ' order by tipo, nome) filter (where not ok), '—') as faltando
from esperado
group by mig
order by mig;
