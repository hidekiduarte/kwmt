-- =====================================================================
-- KWMT · 10 · INVENTÁRIO ANTES DA LIMPEZA TOTAL (SOMENTE LEITURA)
-- Banco oficial: kwmt-sistema-staging (lttjqhnwaerwaqxuhgyh)
-- =====================================================================
-- Mostra, linha por linha, o que a limpeza (11_limpeza_total.sql) vai
-- APAGAR, o que será MANTIDO e o que precisa ser VERIFICADO antes.
-- Roda em modo "read only": se algo tentasse gravar, o Postgres recusaria.
-- Não mostra e-mails, telefones, nomes de pessoas, senhas nem tokens:
-- só quantidades, IDs e nomes de objetos do banco.
-- Como usar: SQL Editor > New query > colar TUDO > Run > (No limit)
--            > Export > Download CSV, e enviar o arquivo.
-- Depois da limpeza, rode este mesmo arquivo de novo: as linhas
-- "APAGAR" devem ter desaparecido ou mostrar 0.
-- =====================================================================
set transaction read only;
set local search_path = public, extensions;

with
ext_obj as (select objid from pg_depend where deptype = 'e'),
-- Objetos do KWMT no schema public (não inclui objetos de extensões)
rel as (
  select c.oid, c.relname::text as nome, c.relkind
  from pg_class c
  where c.relnamespace = 'public'::regnamespace
    and c.relkind in ('r','p','v','m','S','f')
    and not exists (select 1 from ext_obj e where e.objid = c.oid)
),
fun as (
  select p.oid, p.proname||'('||pg_get_function_identity_arguments(p.oid)||')' as nome
  from pg_proc p
  where p.pronamespace = 'public'::regnamespace
    and not exists (select 1 from ext_obj e where e.objid = p.oid)
),
typ as (
  select t.oid, t.typname::text as nome
  from pg_type t
  where t.typnamespace = 'public'::regnamespace
    and (t.typtype in ('e','d','r')
         or (t.typtype = 'c' and exists (select 1 from pg_class c where c.oid = t.typrelid and c.relkind = 'c')))
    and not exists (select 1 from ext_obj e where e.objid = t.oid)
),
-- Conta linhas de uma tabela sem depender de ela existir
cnt(tab, n) as (
  select x.tab,
         case when to_regclass(x.tab) is null then null
              else (xpath('/row/n/text()', query_to_xml(format('select count(*) as n from %s', x.tab), false, true, '')))[1]::text::bigint end
  from (values ('auth.users'),('auth.identities'),('auth.sessions'),('auth.refresh_tokens'),
               ('auth.mfa_factors'),('auth.mfa_challenges'),('auth.one_time_tokens'),('auth.flow_state'),
               ('auth.audit_log_entries'),('storage.buckets'),('storage.objects'),
               ('vault.secrets'),('supabase_migrations.schema_migrations'),('cron.job')) x(tab)
),
saida(ordem, secao, item, acao, detalhe) as (
  -- 1 · Tabelas do KWMT (com dados)
  select 1, '1 tabelas KWMT', r.nome, 'APAGAR',
         (xpath('/row/n/text()', query_to_xml(format('select count(*) as n from public.%I', r.nome), false, true, '')))[1]::text || ' linhas'
  from rel r where r.relkind in ('r','p')
  union all
  select 1, '1 tabelas KWMT', 'TOTAL', 'APAGAR', count(*)||' tabelas' from rel where relkind in ('r','p')
  -- 2 · Views, sequências e tipos próprios
  union all
  select 2, '2 outros objetos KWMT', case r.relkind when 'v' then 'view ' when 'm' then 'view materializada ' when 'S' then 'sequência ' else 'tabela externa ' end || r.nome,
         'APAGAR', ''
  from rel r where r.relkind in ('v','m','S','f')
  union all
  select 2, '2 outros objetos KWMT', 'tipo '||t.nome, 'APAGAR', '' from typ t
  -- 3 · Funções do KWMT (listadas juntas para não poluir)
  union all
  select 3, '3 funções KWMT', 'TOTAL', 'APAGAR',
         count(*)||' funções: '||coalesce(string_agg(nome, ' · ' order by nome), '')
  from fun
  -- 4 · Políticas RLS e gatilhos (somem junto com as tabelas) — listados por tabela
  union all
  select 4, '4 políticas e gatilhos', 'TOTAL', 'APAGAR',
         (select count(*) from pg_policy p join rel r on r.oid = p.polrelid)||' políticas · '
         ||(select count(*) from pg_trigger t join rel r on r.oid = t.tgrelid where not t.tgisinternal)||' gatilhos (somem com as tabelas)'
  union all
  select 4, '4 políticas e gatilhos', 'políticas de '||r.nome, 'APAGAR',
         'RLS '||case when c.relrowsecurity then 'ligada' else 'DESLIGADA' end||' · '
         ||count(p.oid)||': '||coalesce(string_agg(p.polname, ' · ' order by p.polname), '')
  from rel r join pg_class c on c.oid = r.oid left join pg_policy p on p.polrelid = r.oid
  where r.relkind in ('r','p') group by r.nome, c.relrowsecurity
  union all
  select 4, '4 políticas e gatilhos', 'gatilhos de '||r.nome, 'APAGAR',
         count(*)||': '||string_agg(t.tgname||' → '||t.tgfoid::regproc::text, ' · ' order by t.tgname)
  from rel r join pg_trigger t on t.tgrelid = r.oid and not t.tgisinternal
  group by r.nome
  -- 5 · Ligações de FORA do public para o KWMT (precisam ser desfeitas)
  union all
  select 5, '5 ligações externas', 'gatilho '||t.tgname||' em '||t.tgrelid::regclass::text, 'APAGAR',
         'chama a função public.'||p.proname||' (ex.: criação de perfil ao cadastrar conta)'
  from pg_trigger t join pg_proc p on p.oid = t.tgfoid join pg_class c on c.oid = t.tgrelid
  where not t.tgisinternal and p.pronamespace = 'public'::regnamespace and c.relnamespace <> 'public'::regnamespace
  union all
  select 5, '5 ligações externas', 'chave estrangeira '||co.conname||' em '||co.conrelid::regclass::text, 'VERIFICAR',
         'tabela de outro schema aponta para '||co.confrelid::regclass::text||' — a limpeza para se isso existir'
  from pg_constraint co
  where co.contype = 'f' and co.confrelid in (select oid from rel)
    and co.conrelid not in (select oid from rel)
  union all
  select 5, '5 ligações externas', 'política '||p.polname||' em '||p.polrelid::regclass::text, 'VERIFICAR',
         'política de outro schema usa objeto do KWMT — a limpeza para se isso existir'
  from pg_policy p
  where p.polrelid not in (select oid from rel)
    and exists (select 1 from pg_depend d where d.classid = 'pg_policy'::regclass and d.objid = p.oid
                and (d.refobjid in (select oid from rel) or d.refobjid in (select oid from fun)))
  -- 6 · Contas e dados do Supabase Auth
  union all
  select 6, '6 Supabase Auth', c.tab, case when c.tab = 'auth.audit_log_entries' then 'OPCIONAL' else 'APAGAR' end,
         case when c.n is null then 'tabela não existe neste projeto'
              when c.tab = 'auth.users' then c.n||' contas (todas, inclusive a conta original)'
              when c.tab = 'auth.audit_log_entries' then c.n||' registros do histórico de login (só são apagados se você escolher)'
              else c.n||' registros (apagados automaticamente junto com as contas)' end
  from cnt c where c.tab like 'auth.%'
  union all
  select 6, '6 Supabase Auth', 'conta '||u.id, 'APAGAR',
         'criada em '||u.created_at::date||' · confirmada='||(u.email_confirmed_at is not null)
         ||' · último acesso '||coalesce(u.last_sign_in_at::date::text,'nunca')
         ||case when u.id = '64bd8b52-63e2-4fca-a1f5-783ce6cd8b6c' then ' · CONTA ORIGINAL DO PROPRIETÁRIO' else '' end
  from auth.users u
  -- 7 · Schemas criados à mão (ex.: backups anteriores)
  union all
  select 7, '7 schemas extras', n.nspname::text,
         case when n.nspname like 'kwmt\_backup\_%' then 'APAGAR' else 'VERIFICAR' end,
         (select count(*) from pg_class c where c.relnamespace = n.oid)||' objetos'
  from pg_namespace n
  where n.nspname not in ('public','auth','storage','realtime','extensions','graphql','graphql_public','vault',
                          'pgsodium','pgsodium_masks','supabase_functions','supabase_migrations','net','cron',
                          'pgbouncer','_realtime','_analytics','information_schema','pgtle','topology','tiger','tiger_data')
    and n.nspname not like 'pg\_%'
  -- 8 · Outros serviços que podem depender do KWMT
  union all
  select 8, '8 outros serviços', c.tab,
         case when c.tab = 'storage.objects' and coalesce(c.n,0) > 0 then 'VERIFICAR'
              when c.tab = 'cron.job' and coalesce(c.n,0) > 0 then 'VERIFICAR'
              else 'MANTER' end,
         case when c.n is null then 'não existe neste projeto'
              when c.tab = 'storage.objects' then c.n||' arquivos (a limpeza para se houver arquivos)'
              when c.tab = 'storage.buckets' then c.n||' buckets (não são apagados)'
              when c.tab = 'cron.job' then c.n||' tarefas agendadas (a limpeza para se houver)'
              when c.tab = 'vault.secrets' then c.n||' segredos do Vault (não são tocados)'
              else c.n||' registros (histórico de migrations da CLI; não é tocado)' end
  from cnt c where c.tab not like 'auth.%'
  union all
  select 8, '8 outros serviços', 'Realtime: tabelas publicadas do public', 'APAGAR',
         (select count(*) from pg_publication_tables where schemaname = 'public')||' (saem da publicação junto com as tabelas)'
  -- 9 · O que é MANTIDO
  union all
  select 9, '9 mantido', 'projeto, URL, chaves de API (publishable/anon) e senha do banco', 'MANTER', 'nada disso fica no banco; a limpeza não toca'
  union all
  select 9, '9 mantido', 'configurações do Auth (URLs, provedores, modelos de e-mail, SMTP)', 'MANTER', 'ficam no painel; a limpeza não toca'
  union all
  select 9, '9 mantido', 'schema public (vazio) e suas permissões', 'MANTER', coalesce((select nspacl::text from pg_namespace where nspname = 'public'), 'padrão')
  union all
  select 9, '9 mantido', 'permissões padrão para objetos novos', 'MANTER',
         (select count(*) from pg_default_acl)||' regras (garantem acesso da API às tabelas novas)'
  union all
  select 9, '9 mantido', 'permissão padrão: '||coalesce(d.defaclnamespace::regnamespace::text,'(todos os schemas)')
         ||' · criados por '||d.defaclrole::regrole::text||' · '
         ||case d.defaclobjtype when 'r' then 'tabelas' when 'f' then 'funções' when 'S' then 'sequências' when 'T' then 'tipos' when 'n' then 'schemas' else d.defaclobjtype::text end,
         'MANTER', d.defaclacl::text
  from pg_default_acl d
  union all
  select 9, '9 mantido', 'extensões', 'MANTER',
         (select string_agg(extname||' '||extversion||' ('||extnamespace::regnamespace::text||')', ' · ' order by extname) from pg_extension)
  union all
  select 9, '9 mantido', 'schemas internos do Supabase', 'MANTER', 'auth, storage, realtime, extensions, graphql, vault etc. (só os dados de contas do auth saem)'
  union all
  select 9, '9 mantido', 'Postgres', 'MANTER', version()
)
select secao, item, acao, detalhe from saida order by ordem, (item = 'TOTAL') desc, item;
