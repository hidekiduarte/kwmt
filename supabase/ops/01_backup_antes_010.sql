-- =====================================================================
-- KWMT · 01 · BACKUP INTERNO ANTES DA MIGRATION 010
-- Banco oficial: kwmt-sistema-staging (lttjqhnwaerwaqxuhgyh)
-- =====================================================================
-- O QUE FAZ
--   Cria o schema separado kwmt_backup_antes_010 com:
--     · cópia integral de TODAS as tabelas do schema public (dados);
--     · _manifesto ........ linhas de cada tabela no momento da cópia;
--     · _info ............. data/hora, versão do Postgres, quem executou;
--     · _estrutura ........ colunas, restrições, relacionamentos, índices, views,
--                           RLS, políticas, gatilhos, funções e permissões (texto);
--     · _funcoes .......... código completo de cada função (recriável);
--     · _politicas ........ políticas RLS no formato do pg_policies;
--     · _triggers ......... gatilhos das tabelas do public;
--     · _permissoes ....... permissões brutas (tabelas, funções, schemas, padrão);
--     · _extensoes ........ extensões instaladas;
--     · _configuracoes .... parâmetros do banco por função de acesso e Realtime;
--     · _proprietario ..... vínculos da conta original do proprietário;
--     · _contas_referencia  só ID e datas das contas do Auth (sem e-mail, telefone,
--                           senha, metadados ou tokens).
-- O QUE NÃO FAZ
--   Não apaga, não altera e não move nenhum dado do public nem do auth.
--   O site não consegue ler este schema (sem permissão para anon/authenticated).
-- SEM DUPLICAÇÃO
--   Existe UM backup por etapa (este é o "antes da 010").
--   · Se o schema já existir, o script PARA com erro e nada muda.
--   · Para ATUALIZAR este backup (ex.: a 010 foi adiada e os dados mudaram),
--     troque  v_substituir boolean := false  por  true  na linha indicada.
--     A substituição só é aceita se a 010 AINDA NÃO foi aplicada; depois dela,
--     o backup "antes da 010" fica protegido e não pode ser sobrescrito.
--   Tudo roda numa única transação: se algo falhar, nada fica pela metade.
-- =====================================================================
set search_path = public, extensions;

begin;

do $$
declare
  v_substituir boolean := false;   -- << troque para true SOMENTE para atualizar o backup
begin
  if exists (select 1 from pg_namespace where nspname = 'kwmt_backup_antes_010') then
    if not v_substituir then
      raise exception 'O backup kwmt_backup_antes_010 já existe. Nada foi alterado. Para atualizá-lo, use v_substituir = true.';
    end if;
    if to_regclass('public.lesson_sessions') is not null
       or to_regclass('public.school_booking_settings') is not null then
      raise exception 'A migration 010 já foi aplicada: o backup anterior a ela está protegido e não será substituído.';
    end if;
    execute 'drop schema kwmt_backup_antes_010 cascade';   -- remove SOMENTE o backup antigo desta etapa
  end if;
  execute 'create schema kwmt_backup_antes_010';
end $$;

revoke all on schema kwmt_backup_antes_010 from public, anon, authenticated;

create table kwmt_backup_antes_010._info as
select now() as copiado_em, current_user as executado_por, version() as postgres,
       current_database() as banco;

create table kwmt_backup_antes_010._manifesto (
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
    execute format('create table kwmt_backup_antes_010.%I as table public.%I', r.relname, r.relname);
    execute format('select count(*) from kwmt_backup_antes_010.%I', r.relname) into n;
    insert into kwmt_backup_antes_010._manifesto(tabela, linhas) values (r.relname, n);
  end loop;
end $$;

create table kwmt_backup_antes_010._funcoes as
select p.proname as funcao, pg_get_function_identity_arguments(p.oid) as argumentos,
       pg_get_functiondef(p.oid) as definicao
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' and p.prokind = 'f'
  and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e');

create table kwmt_backup_antes_010._politicas as
select * from pg_policies where schemaname = 'public';

create table kwmt_backup_antes_010._triggers as
select c.relname as tabela, t.tgname as trigger, pg_get_triggerdef(t.oid) as definicao
from pg_trigger t join pg_class c on c.oid = t.tgrelid join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public' and not t.tgisinternal;

-- Foto completa da estrutura: colunas, restrições, índices, políticas, gatilhos,
-- views, funções e permissões (texto integral), para comparar e reconstruir.
create table kwmt_backup_antes_010._estrutura as
with ext as (select objid, classid from pg_depend where deptype='e'),
pub as (select oid from pg_namespace where nspname='public'),
rels as (select c.* from pg_class c where c.relnamespace=(select oid from pub) and c.relkind in ('r','p','v','m')
         and not exists(select 1 from ext where ext.objid=c.oid)),
fp(tipo, nome, def) as (
  select (case when relkind in ('v','m') then 'view' else 'tabela' end)::text, relname::text,
         case when relkind in ('v','m') then pg_get_viewdef(oid)
              else 'rls='||relrowsecurity||' force='||relforcerowsecurity end
  from rels
  union all
  select 'permissão tabela', r.relname,
         (select string_agg(ro||':'||array_to_string(array(select p from unnest(array['SELECT','INSERT','UPDATE','DELETE']) p
                 where has_table_privilege(ro, r.oid, p)),','),' ' order by ro) from unnest(array['anon','authenticated']) ro)
  from rels r
  union all
  select 'coluna', r.relname||'.'||a.attname,
         format_type(a.atttypid,a.atttypmod)||' notnull='||a.attnotnull||' default='||coalesce(pg_get_expr(d.adbin,d.adrelid),'')
           ||coalesce(' acl='||(select string_agg(x::text,',' order by x::text) from unnest(a.attacl) x),'')
  from rels r join pg_attribute a on a.attrelid=r.oid and a.attnum>0 and not a.attisdropped
  left join pg_attrdef d on d.adrelid=r.oid and d.adnum=a.attnum
  where r.relkind in ('r','p')
  union all
  select 'restrição', r.relname||'.'||co.conname, pg_get_constraintdef(co.oid)
  from rels r join pg_constraint co on co.conrelid=r.oid
  union all
  select 'índice', i.relname, pg_get_indexdef(i.oid)
  from rels r join pg_index x on x.indrelid=r.oid join pg_class i on i.oid=x.indexrelid
  union all
  select 'política', r.relname||'.'||p.polname,
         'cmd='||p.polcmd::text||' perm='||p.polpermissive||' roles='||
         coalesce((select string_agg(case when ro=0 then 'public' else ro::regrole::text end,',' order by 1) from unnest(p.polroles) ro),'')
         ||' using='||coalesce(pg_get_expr(p.polqual,p.polrelid),'')||' check='||coalesce(pg_get_expr(p.polwithcheck,p.polrelid),'')
  from rels r join pg_policy p on p.polrelid=r.oid
  union all
  select 'gatilho', t.tgrelid::regclass::text||'.'||t.tgname, pg_get_triggerdef(t.oid)
  from pg_trigger t where not t.tgisinternal
    and (t.tgrelid in (select oid from rels) or t.tgrelid='auth.users'::regclass)
  union all
  select 'função', p.proname||'('||pg_get_function_identity_arguments(p.oid)||')',
         'src='||md5(p.prosrc)||' secdef='||p.prosecdef||' vol='||p.provolatile::text||' lang='||l.lanname
         ||' ret='||pg_get_function_result(p.oid)||' cfg='||coalesce(array_to_string(p.proconfig,','),'')
  from pg_proc p join pg_language l on l.oid=p.prolang
  where p.pronamespace=(select oid from pub) and not exists(select 1 from ext where ext.objid=p.oid)
  union all
  select 'permissão função', p.proname||'('||pg_get_function_identity_arguments(p.oid)||')',
         'anon='||has_function_privilege('anon',p.oid,'EXECUTE')||' authenticated='||has_function_privilege('authenticated',p.oid,'EXECUTE')
  from pg_proc p
  where p.pronamespace=(select oid from pub) and not exists(select 1 from ext where ext.objid=p.oid)
)
select tipo, nome, def as definicao from fp;

-- Permissões em formato bruto (todas as funções de acesso, inclusive service_role),
-- permissões dos schemas e permissões padrão para objetos futuros.
create table kwmt_backup_antes_010._permissoes as
select 'tabela' as tipo, c.relname::text as nome, c.relacl::text as acl
  from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind in ('r','p','v','m','S')
union all
select 'função', p.proname||'('||pg_get_function_identity_arguments(p.oid)||')', p.proacl::text
  from pg_proc p where p.pronamespace = 'public'::regnamespace
union all
select 'schema', n.nspname::text, n.nspacl::text from pg_namespace n where n.nspname in ('public','extensions')
union all
select 'padrão', coalesce(d.defaclnamespace::regnamespace::text,'(todos)')||' · '||d.defaclrole::regrole::text||' · '||d.defaclobjtype::text, d.defaclacl::text
  from pg_default_acl d;

create table kwmt_backup_antes_010._extensoes as
select extname::text as extensao, extversion as versao, extnamespace::regnamespace::text as schema from pg_extension;

create table kwmt_backup_antes_010._configuracoes as
select 'parâmetro' as tipo, coalesce(r.rolname::text,'(todas)') as alvo, array_to_string(s.setconfig, ' · ') as valor
  from pg_db_role_setting s left join pg_roles r on r.oid = s.setrole
 where s.setdatabase in (0, (select oid from pg_database where datname = current_database()))
union all
select 'realtime', pubname::text, schemaname||'.'||tablename from pg_publication_tables;

create table kwmt_backup_antes_010._proprietario as
select m.*, s.name as escola from public.school_members m join public.schools s on s.id = m.school_id
where m.user_id = '64bd8b52-63e2-4fca-a1f5-783ce6cd8b6c';

create table kwmt_backup_antes_010._contas_referencia as
select id, created_at, email_confirmed_at is not null as confirmada, last_sign_in_at
from auth.users;

revoke all on all tables in schema kwmt_backup_antes_010 from public, anon, authenticated;

commit;

-- Conferência: as contagens do backup devem bater com as originais (coluna confere = true).
select m.tabela, m.linhas as no_backup,
       (xpath('/row/n/text()', query_to_xml(format('select count(*) as n from public.%I', m.tabela), false, true, '')))[1]::text::bigint as no_original,
       m.linhas = (xpath('/row/n/text()', query_to_xml(format('select count(*) as n from public.%I', m.tabela), false, true, '')))[1]::text::bigint as confere
from kwmt_backup_antes_010._manifesto m order by 1;
