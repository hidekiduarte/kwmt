-- =====================================================================
-- KWMT · 10 · INVENTÁRIO ANTES DA LIMPEZA TOTAL (SOMENTE LEITURA) · v3
-- Banco oficial: kwmt-sistema-staging (lttjqhnwaerwaqxuhgyh)
-- =====================================================================
-- Mostra, linha por linha, o que a limpeza (11_limpeza_total.sql) vai
-- APAGAR, o que será MANTIDO e o que precisa ser VERIFICADO antes.
-- Roda em modo "read only": se algo tentasse gravar, o Postgres recusaria.
-- Não contém comandos de gravação, alteração, exclusão ou permissão.
-- Não mostra e-mails, telefones, nomes de pessoas, senhas, tokens nem o
-- texto das tarefas agendadas (que pode conter segredos): só quantidades,
-- IDs e nomes de objetos do banco.
-- Tabelas que o usuário do SQL Editor não pode ler aparecem como
-- "sem permissão de leitura" (o inventário não falha por isso).
--
-- Como usar: SQL Editor > New query > colar TUDO > Run > (No limit)
--            > Export > Download CSV, e enviar o arquivo.
-- Depois da limpeza, rode este mesmo arquivo de novo para conferir.
--
-- Seções:
--   1 tabelas KWMT ........ cada tabela do public e quantas linhas tem
--   2 outros objetos KWMT . views, sequências, tipos próprios
--   3 funções KWMT ........ todas as funções do public
--   4 políticas/gatilhos .. por tabela, pelo nome
--   5 permissões .......... permissões explícitas de tabelas, views,
--                           sequências, funções e schemas (+ por coluna)
--   6 dependências ........ tudo FORA do KWMT que depende do KWMT
--   7 Supabase Auth ....... TODAS as tabelas do schema auth, descobertas
--                           automaticamente, com quantidades
--   8 schemas extras ...... schemas criados à mão
--   9 outros serviços ..... Storage, cron (tarefa por tarefa), Vault,
--                           Realtime, histórico da CLI
--  10 mantido ............. o que a limpeza não toca
-- =====================================================================
set transaction read only;
set local search_path = public, extensions;

with
-- Objetos que pertencem a extensões: identificados por (classid, objid)
ext_obj as (
  select classid, objid from pg_depend where deptype = 'e'
),
-- Objetos do KWMT no schema public (sem objetos de extensões)
rel as (
  select c.oid, c.relname::text as nome, c.relkind, c.relacl
  from pg_class c
  where c.relnamespace = 'public'::regnamespace
    and c.relkind in ('r','p','v','m','S','f')
    and not exists (select 1 from ext_obj e where e.classid = 'pg_class'::regclass and e.objid = c.oid)
),
fun as (
  select p.oid, p.proname::text as proname,
         p.proname||'('||pg_get_function_identity_arguments(p.oid)||')' as nome, p.proacl
  from pg_proc p
  where p.pronamespace = 'public'::regnamespace
    and not exists (select 1 from ext_obj e where e.classid = 'pg_proc'::regclass and e.objid = p.oid)
),
typ as (
  select t.oid, t.typname::text as nome
  from pg_type t
  where t.typnamespace = 'public'::regnamespace
    and (t.typtype in ('e','d','r')
         or (t.typtype = 'c' and exists (select 1 from pg_class c where c.oid = t.typrelid and c.relkind = 'c')))
    and not exists (select 1 from ext_obj e where e.classid = 'pg_type'::regclass and e.objid = t.oid)
),
-- Conjunto de todos os objetos do KWMT, no formato (classe, oid)
kwmt(classid, objid) as (
  select 'pg_class'::regclass, oid from rel
  union all select 'pg_proc'::regclass, oid from fun
  union all select 'pg_type'::regclass, oid from typ
  -- tipos de linha das tabelas/views do KWMT
  union all select 'pg_type'::regclass, c.reltype from pg_class c join rel r on r.oid = c.oid where c.reltype <> 0
),
-- Permissões explícitas em formato legível: "papel: PRIV1,PRIV2 · ..."
acl_txt(oid, kind, txt) as (
  select r.oid, 'rel',
         (select string_agg(g, ' · ' order by g) from (
            select case when a.grantee = 0 then 'PUBLIC' else a.grantee::regrole::text end
                   ||': '||string_agg(a.privilege_type, ',' order by a.privilege_type) as g
            from aclexplode(r.relacl) a group by a.grantee) z)
  from rel r where r.relacl is not null
  union all
  select f.oid, 'fun',
         (select string_agg(g, ' · ' order by g) from (
            select case when a.grantee = 0 then 'PUBLIC' else a.grantee::regrole::text end
                   ||': '||string_agg(a.privilege_type, ',' order by a.privilege_type) as g
            from aclexplode(f.proacl) a group by a.grantee) z)
  from fun f where f.proacl is not null
),
-- Tabelas do schema auth, descobertas automaticamente
auth_tab as (
  select c.oid, c.relname::text as nome,
         has_table_privilege(c.oid, 'SELECT') as pode_ler
  from pg_class c
  where c.relnamespace = 'auth'::regnamespace and c.relkind in ('r','p')
),
-- Cadeias de chaves estrangeiras até auth.users (para saber o que sai em cascata)
auth_fk(tab_oid, cascata, nivel) as (
  with recursive cadeia(tab_oid, cascata, nivel) as (
    select co.conrelid, co.confdeltype = 'c', 1
    from pg_constraint co
    where co.contype = 'f' and co.confrelid = 'auth.users'::regclass
    union all
    select co.conrelid, cadeia.cascata and co.confdeltype = 'c', cadeia.nivel + 1
    from pg_constraint co join cadeia on co.confrelid = cadeia.tab_oid
    where co.contype = 'f' and cadeia.nivel < 5
  )
  select tab_oid, bool_and(cascata), min(nivel) from cadeia group by tab_oid
),
auth_cnt as (
  select a.oid, a.nome, a.pode_ler,
         case when a.pode_ler then
           (xpath('/row/n/text()', query_to_xml(format('select count(*) as n from auth.%I', a.nome), false, true, '')))[1]::text::bigint
         end as n
  from auth_tab a
),
-- Dependências de objetos de FORA do KWMT em objetos do KWMT (rastreadas pelo Postgres)
dep_ext as (
  select distinct
         (pg_identify_object(d.classid, d.objid, d.objsubid)).type as tipo,
         (pg_identify_object(d.classid, d.objid, d.objsubid)).identity as dependente,
         (pg_identify_object(d.refclassid, d.refobjid, 0)).identity as depende_de,
         d.classid, d.objid
  from pg_depend d
  join kwmt k on k.classid = d.refclassid and k.objid = d.refobjid
  where d.deptype in ('n','a')
    -- o dependente não é do próprio KWMT
    and not exists (select 1 from kwmt k2 where k2.classid = d.classid and k2.objid = d.objid)
    -- regras de views, gatilhos, restrições, políticas, padrões e índices de tabelas do KWMT são do KWMT
    and not (d.classid = 'pg_rewrite'::regclass and exists (select 1 from pg_rewrite w join rel r on r.oid = w.ev_class where w.oid = d.objid))
    and not (d.classid = 'pg_trigger'::regclass and exists (select 1 from pg_trigger t join rel r on r.oid = t.tgrelid where t.oid = d.objid))
    and not (d.classid = 'pg_constraint'::regclass and exists (select 1 from pg_constraint co join rel r on r.oid = co.conrelid where co.oid = d.objid))
    and not (d.classid = 'pg_constraint'::regclass and exists (select 1 from pg_constraint co join typ t on t.oid = co.contypid where co.oid = d.objid))
    and not (d.classid = 'pg_policy'::regclass and exists (select 1 from pg_policy p join rel r on r.oid = p.polrelid where p.oid = d.objid))
    and not (d.classid = 'pg_attrdef'::regclass and exists (select 1 from pg_attrdef a join rel r on r.oid = a.adrelid where a.oid = d.objid))
    -- índices e sequências próprias das tabelas do KWMT
    and not (d.classid = 'pg_class'::regclass and exists (select 1 from pg_index i join rel r on r.oid = i.indrelid where i.indexrelid = d.objid))
    -- tipos de array criados automaticamente para os tipos do KWMT
    and not (d.classid = 'pg_type'::regclass and exists (select 1 from pg_type t where t.oid = d.objid and t.typnamespace = 'public'::regnamespace))
),
-- Funções de outros schemas cujo código cita objetos do KWMT
-- (o Postgres não rastreia o corpo de funções plpgsql; aqui é busca por texto)
fun_ext as (
  select p.oid, p.pronamespace::regnamespace::text||'.'||p.proname as nome,
         (select string_agg(distinct x.nome, ', ')
          from (select nome from rel union all select proname from fun) x
          where p.prosrc ~* ('public\s*\.\s*"?' || x.nome || '\M')
             or (x.nome in (select proname from fun) and length(x.nome) >= 12 and p.prosrc ~* ('\m' || x.nome || '\M'))
         ) as cita
  from pg_proc p
  where p.pronamespace not in ('public'::regnamespace, 'pg_catalog'::regnamespace, 'information_schema'::regnamespace)
    and not exists (select 1 from ext_obj e where e.classid = 'pg_proc'::regclass and e.objid = p.oid)
    and p.prolang <> (select oid from pg_language where lanname = 'internal')
),
-- Contagens de outros serviços (só se a tabela existir e puder ser lida)
svc(tab, existe, pode_ler, n) as (
  select x.tab, to_regclass(x.tab) is not null,
         to_regclass(x.tab) is not null and has_table_privilege(to_regclass(x.tab), 'SELECT'),
         case when to_regclass(x.tab) is not null and has_table_privilege(to_regclass(x.tab), 'SELECT') then
           (xpath('/row/n/text()', query_to_xml(format('select count(*) as n from %s', x.tab), false, true, '')))[1]::text::bigint end
  from (values ('storage.buckets'),('storage.objects'),('vault.secrets'),
               ('supabase_migrations.schema_migrations'),('cron.job')) x(tab)
),
saida(ordem, secao, item, acao, detalhe) as (
  -- 1 · Tabelas do KWMT (com dados)
  select 1, '1 tabelas KWMT', 'TOTAL', 'APAGAR',
         count(*)||' tabelas · '||coalesce(sum(
           (xpath('/row/n/text()', query_to_xml(format('select count(*) as n from public.%I', nome), false, true, '')))[1]::text::bigint),0)||' linhas no total'
  from rel where relkind in ('r','p')
  union all
  select 1, '1 tabelas KWMT', r.nome, 'APAGAR',
         (xpath('/row/n/text()', query_to_xml(format('select count(*) as n from public.%I', r.nome), false, true, '')))[1]::text || ' linhas'
  from rel r where r.relkind in ('r','p')

  -- 2 · Views, sequências, tabelas externas e tipos próprios
  union all
  select 2, '2 outros objetos KWMT',
         case r.relkind when 'v' then 'view ' when 'm' then 'view materializada ' when 'S' then 'sequência ' else 'tabela externa ' end || r.nome,
         'APAGAR', ''
  from rel r where r.relkind in ('v','m','S','f')
  union all
  select 2, '2 outros objetos KWMT', 'tipo '||t.nome, 'APAGAR', '' from typ t

  -- 3 · Funções do KWMT
  union all
  select 3, '3 funções KWMT', 'TOTAL', 'APAGAR', count(*)||' funções' from fun
  union all
  select 3, '3 funções KWMT', f.nome, 'APAGAR',
         case when p.prosecdef then 'SECURITY DEFINER' else 'SECURITY INVOKER' end
  from fun f join pg_proc p on p.oid = f.oid

  -- 4 · Políticas RLS e gatilhos, por tabela
  union all
  select 4, '4 políticas e gatilhos', 'TOTAL', 'APAGAR',
         (select count(*) from pg_policy p join rel r on r.oid = p.polrelid)||' políticas · '
         ||(select count(*) from pg_trigger t join rel r on r.oid = t.tgrelid where not t.tgisinternal)||' gatilhos (somem com as tabelas)'
  union all
  select 4, '4 políticas e gatilhos', 'políticas de '||r.nome, 'APAGAR',
         'RLS '||case when c.relrowsecurity then 'ligada' else 'DESLIGADA' end
         ||case when c.relforcerowsecurity then ' (forçada)' else '' end||' · '
         ||count(p.oid)||': '||coalesce(string_agg(p.polname, ' · ' order by p.polname), '')
  from rel r join pg_class c on c.oid = r.oid left join pg_policy p on p.polrelid = r.oid
  where r.relkind in ('r','p') group by r.nome, c.relrowsecurity, c.relforcerowsecurity
  union all
  select 4, '4 políticas e gatilhos', 'gatilhos de '||r.nome, 'APAGAR',
         count(*)||': '||string_agg(t.tgname||' → '||t.tgfoid::regproc::text, ' · ' order by t.tgname)
  from rel r join pg_trigger t on t.tgrelid = r.oid and not t.tgisinternal
  group by r.nome

  -- 5 · Permissões explícitas
  union all
  select 5, '5 permissões', 'TOTAL', 'APAGAR',
         (select count(*) from rel where relacl is not null)||' tabelas/views/sequências e '
         ||(select count(*) from fun where proacl is not null)||' funções com permissões explícitas (somem com os objetos)'
  union all
  select 5, '5 permissões',
         case r.relkind when 'v' then 'view ' when 'm' then 'view materializada ' when 'S' then 'sequência ' else 'tabela ' end||r.nome,
         'APAGAR', coalesce(a.txt, 'sem permissões explícitas (só o dono)')
  from rel r left join acl_txt a on a.oid = r.oid and a.kind = 'rel'
  union all
  select 5, '5 permissões', 'função '||f.nome, 'APAGAR',
         coalesce(a.txt, 'padrão do Postgres (PUBLIC pode executar)')
  from fun f left join acl_txt a on a.oid = f.oid and a.kind = 'fun'
  union all
  select 5, '5 permissões', 'colunas de '||r.nome, 'APAGAR',
         string_agg(att.attname||' → '||(select string_agg(case when x.grantee = 0 then 'PUBLIC' else x.grantee::regrole::text end||':'||x.privilege_type, ',')
                                         from aclexplode(att.attacl) x), ' · ' order by att.attname)
  from rel r join pg_attribute att on att.attrelid = r.oid and att.attnum > 0 and not att.attisdropped and att.attacl is not null
  group by r.nome
  union all
  select 5, '5 permissões', 'schema '||n.nspname, 'MANTER',
         coalesce((select string_agg(g, ' · ' order by g) from (
                     select case when a.grantee = 0 then 'PUBLIC' else a.grantee::regrole::text end
                            ||': '||string_agg(a.privilege_type, ',' order by a.privilege_type) as g
                     from aclexplode(n.nspacl) a group by a.grantee) z), 'padrão')
  from pg_namespace n
  where n.nspname in ('public','extensions','auth','storage')

  -- 6 · Dependências de FORA do KWMT
  union all
  select 6, '6 dependências externas', 'TOTAL',
         case when (select count(*) from dep_ext where not (tipo = 'trigger' and dependente like '% on auth.users'))
                   + (select count(*) from fun_ext where cita is not null) = 0 then 'OK' else 'VERIFICAR' end,
         (select count(*) from dep_ext)||' objeto(s) rastreados pelo Postgres · '
         ||(select count(*) from fun_ext where cita is not null)||' função(ões) de outros schemas citam o KWMT no código'
  union all
  select 6, '6 dependências externas', d.tipo||' '||d.dependente,
         case when d.tipo = 'trigger' and d.dependente like '% on auth.users' then 'APAGAR' else 'VERIFICAR' end,
         'depende de '||d.depende_de
         ||case when d.tipo = 'trigger' and d.dependente like '% on auth.users' then ' (a limpeza remove este gatilho)'
                else ' (a limpeza PARA se isto existir)' end
  from dep_ext d
  union all
  select 6, '6 dependências externas', 'função '||f.nome, 'VERIFICAR',
         'o código cita: '||f.cita||' (busca por texto; confirmar manualmente)'
  from fun_ext f where f.cita is not null

  -- 7 · Supabase Auth: todas as tabelas, descobertas automaticamente
  union all
  select 7, '7 Supabase Auth', 'TOTAL', 'INFO',
         count(*)||' tabelas no schema auth · '||count(*) filter (where not pode_ler)||' sem permissão de leitura'
  from auth_cnt
  union all
  select 7, '7 Supabase Auth', 'auth.'||a.nome,
         case when a.nome = 'users' then 'APAGAR'
              when a.nome = 'audit_log_entries' then 'OPCIONAL'
              when f.tab_oid is not null and f.cascata then 'APAGAR'
              when f.tab_oid is not null then 'VERIFICAR'
              else 'MANTER' end,
         case when not a.pode_ler then 'sem permissão de leitura · ' else coalesce(a.n::text, '?')||' registros · ' end
         ||case when a.nome = 'users' then 'todas as contas, inclusive a conta original'
                when a.nome = 'audit_log_entries' then 'histórico de login; só é apagado se você escolher'
                when f.tab_oid is not null and f.cascata then 'sai automaticamente junto com as contas (cascata)'
                when f.tab_oid is not null then 'ligada às contas SEM cascata: pode impedir a exclusão'
                else 'sem ligação com as contas; não é tocada' end
  from auth_cnt a left join auth_fk f on f.tab_oid = a.oid
  union all
  select 7, '7 Supabase Auth', 'conta '||u.id, 'APAGAR',
         'criada em '||u.created_at::date||' · confirmada='||(u.email_confirmed_at is not null)
         ||' · último acesso '||coalesce(u.last_sign_in_at::date::text,'nunca')
         ||case when u.id = '64bd8b52-63e2-4fca-a1f5-783ce6cd8b6c' then ' · CONTA ORIGINAL DO PROPRIETÁRIO' else '' end
  from auth.users u

  -- 8 · Schemas criados à mão (ex.: backups anteriores)
  union all
  select 8, '8 schemas extras', n.nspname::text,
         case when n.nspname like 'kwmt\_backup\_%' then 'APAGAR' else 'VERIFICAR' end,
         (select count(*) from pg_class c where c.relnamespace = n.oid)||' objetos'
         ||case when n.nspname like 'kwmt\_backup\_%' then ' (backup do KWMT)' else ' (não é do Supabase nem do KWMT: a limpeza não toca)' end
  from pg_namespace n
  where n.nspname not in ('public','auth','storage','realtime','extensions','graphql','graphql_public','vault',
                          'pgsodium','pgsodium_masks','supabase_functions','supabase_migrations','net','cron',
                          'pgbouncer','_realtime','_analytics','information_schema','pgtle','topology','tiger','tiger_data')
    and n.nspname not like 'pg\_%'
    and not exists (select 1 from ext_obj e where e.classid = 'pg_namespace'::regclass and e.objid = n.oid)

  -- 9 · Outros serviços
  union all
  select 9, '9 outros serviços', s.tab,
         case when s.tab in ('storage.objects','cron.job') and coalesce(s.n,0) > 0 then 'VERIFICAR'
              when s.existe and not s.pode_ler then 'VERIFICAR'
              else 'MANTER' end,
         case when not s.existe then 'não existe neste projeto'
              when not s.pode_ler then 'existe, mas sem permissão de leitura'
              when s.tab = 'storage.objects' then s.n||' arquivos (a limpeza PARA se houver arquivos)'
              when s.tab = 'storage.buckets' then s.n||' buckets (não são apagados)'
              when s.tab = 'cron.job' then s.n||' tarefas agendadas (a limpeza PARA se houver; detalhes abaixo)'
              when s.tab = 'vault.secrets' then s.n||' segredos do Vault (não são tocados)'
              else s.n||' registros (histórico de migrations da CLI; não é tocado)' end
  from svc s
  union all
  select 9, '9 outros serviços', 'cron: tarefa '||(x->>'jobid')||' · '||coalesce(x->>'jobname','(sem nome)'), 'VERIFICAR',
         'agenda '||(x->>'schedule')||' · ativa='||coalesce(x->>'active','?')||' · banco '||coalesce(x->>'database','?')
         ||' · usuário '||coalesce(x->>'username','?')
         ||' · cita objeto do KWMT='||(exists (select 1 from (select nome from rel union all select proname from fun) k
                                                where (x->>'command') ~* ('\m' || k.nome || '\M')))::text
         ||' (o texto do comando não é exibido)'
  from svc s
  cross join lateral unnest(
    case when s.tab = 'cron.job' and s.pode_ler then
      xpath('/row/j/text()', query_to_xml('select coalesce(json_agg(to_json(j)), ''[]'')::text as j from cron.job j', false, true, ''))
    end) as t(xj)
  cross join lateral json_array_elements(xj::text::json) as e(x)
  union all
  select 9, '9 outros serviços', 'Storage: buckets', 'MANTER',
         coalesce((select string_agg((b->>'id')||' (público='||coalesce(b->>'public','?')||')', ' · ')
                   from json_array_elements((xpath('/row/j/text()', query_to_xml('select coalesce(json_agg(json_build_object(''id'', id, ''public'', public)), ''[]'')::text as j from storage.buckets', false, true, '')))[1]::text::json) b),
                  'nenhum')
  where to_regclass('storage.buckets') is not null and has_table_privilege('storage.buckets', 'SELECT')
  union all
  select 9, '9 outros serviços', 'Realtime: tabelas publicadas do KWMT', 'APAGAR',
         (select count(*) from pg_publication_tables where schemaname = 'public')||' (saem da publicação junto com as tabelas)'

  -- 10 · O que é MANTIDO
  union all
  select 10, '10 mantido', 'projeto, URL, chaves de API (publishable/anon) e senha do banco', 'MANTER', 'não ficam nas tabelas; a limpeza não toca'
  union all
  select 10, '10 mantido', 'configurações do Auth (URLs, provedores, modelos de e-mail, SMTP)', 'MANTER', 'ficam no painel; a limpeza não toca'
  union all
  select 10, '10 mantido', 'schema public (vazio) e suas permissões', 'MANTER', 'ver seção 5 (schema public)'
  union all
  select 10, '10 mantido', 'permissão padrão: '||coalesce(d.defaclnamespace::regnamespace::text,'(todos os schemas)')
         ||' · criados por '||d.defaclrole::regrole::text||' · '
         ||case d.defaclobjtype when 'r' then 'tabelas' when 'f' then 'funções' when 'S' then 'sequências' when 'T' then 'tipos' when 'n' then 'schemas' else d.defaclobjtype::text end,
         'MANTER', d.defaclacl::text
  from pg_default_acl d
  union all
  select 10, '10 mantido', 'extensão '||x.extname, 'MANTER', 'versão '||x.extversion||' · schema '||x.extnamespace::regnamespace::text
  from pg_extension x
  union all
  select 10, '10 mantido', 'schemas internos do Supabase', 'MANTER', 'auth (estrutura), storage, realtime, extensions, graphql, vault etc.'
  union all
  select 10, '10 mantido', 'Postgres', 'MANTER', version()
)
select secao, item, acao, detalhe
from saida
order by ordem, (item = 'TOTAL') desc, acao <> 'VERIFICAR', item;
