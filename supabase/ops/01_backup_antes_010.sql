-- KWMT · Backup interno ANTES da migration 010
-- Banco oficial: kwmt-sistema-staging (lttjqhnwaerwaqxuhgyh)
--
-- O que faz: copia TODAS as tabelas do schema public, as definições das
-- funções e as políticas RLS para um schema separado, kwmt_backup_20261215.
-- O que NÃO faz: não apaga, não altera e não move nenhum dado existente.
-- Não copia auth.users (senhas ficam somente no Auth do Supabase).
-- O schema de backup não é acessível pelo site (sem permissão para anon/authenticated).
-- Pode ser rodado só uma vez: se o schema já existir, para com erro e nada muda.

begin;

create schema kwmt_backup_20261215;
revoke all on schema kwmt_backup_20261215 from public, anon, authenticated;

create table kwmt_backup_20261215._manifesto (
  tabela text primary key,
  linhas bigint not null,
  copiado_em timestamptz not null default now()
);

do $$
declare r record; n bigint;
begin
  for r in
    select c.relname from pg_class c join pg_namespace s on s.oid = c.relnamespace
    where s.nspname = 'public' and c.relkind in ('r','p') order by 1
  loop
    execute format('create table kwmt_backup_20261215.%I as table public.%I', r.relname, r.relname);
    execute format('select count(*) from kwmt_backup_20261215.%I', r.relname) into n;
    insert into kwmt_backup_20261215._manifesto(tabela, linhas) values (r.relname, n);
  end loop;
end $$;

create table kwmt_backup_20261215._funcoes as
select p.proname as funcao, pg_get_function_identity_arguments(p.oid) as argumentos,
       pg_get_functiondef(p.oid) as definicao
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' and p.prokind = 'f';

create table kwmt_backup_20261215._politicas as
select * from pg_policies where schemaname = 'public';

create table kwmt_backup_20261215._triggers as
select c.relname as tabela, t.tgname as trigger, pg_get_triggerdef(t.oid) as definicao
from pg_trigger t join pg_class c on c.oid = t.tgrelid join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public' and not t.tgisinternal;

revoke all on all tables in schema kwmt_backup_20261215 from public, anon, authenticated;

commit;

-- Conferência: as contagens do backup devem bater com as originais.
select m.tabela, m.linhas as no_backup,
       (xpath('/row/n/text()', query_to_xml(format('select count(*) as n from public.%I', m.tabela), false, true, '')))[1]::text::bigint as no_original
from kwmt_backup_20261215._manifesto m order by 1;
