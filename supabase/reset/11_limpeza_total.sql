-- =====================================================================
-- KWMT · 11 · LIMPEZA TOTAL DO BANCO (recomeço do zero)
-- Banco oficial: kwmt-sistema-staging (lttjqhnwaerwaqxuhgyh)
-- =====================================================================
-- ATENÇÃO: no modo APLICAR, isto apaga DEFINITIVAMENTE todos os dados do
-- KWMT e TODAS as contas de login (inclusive a conta original). O plano
-- gratuito do Supabase não tem backup automático para desfazer.
--
-- APAGA
--   · todas as tabelas, views, sequências, tipos e funções do KWMT no
--     schema public (com seus dados, políticas RLS e gatilhos);
--   · gatilhos de outros schemas que chamam funções do KWMT
--     (ex.: o que cria o perfil quando alguém se cadastra);
--   · todas as contas do Supabase Auth (e, em cascata, identidades,
--     sessões, tokens, fatores MFA e tokens de convite/recuperação);
--   · schemas de backup do KWMT (kwmt_backup_*), se existirem;
--   · OPCIONAL: o histórico de login do Auth (audit_log_entries).
-- MANTÉM
--   · o projeto, a URL, as chaves de API, a senha do banco;
--   · as configurações do Auth (URLs, provedores, e-mails, SMTP);
--   · o schema public (vazio), suas permissões e as permissões padrão
--     para objetos novos; as extensões; os schemas internos do Supabase;
--   · Storage, Vault, Realtime, tarefas agendadas e histórico da CLI.
--
-- SEGURANÇA
--   · PARA sem apagar nada se encontrar: arquivos no Storage, tarefas
--     agendadas (cron), chaves estrangeiras ou políticas de outros schemas
--     que dependam do KWMT, ou qualquer objeto que o Postgres diga que
--     ainda depende do que seria apagado (não usamos CASCADE no public).
--   · Tudo roda numa única transação.
--   · MODO SIMULAÇÃO (padrão): executa tudo de verdade e DESFAZ no final.
--     A mensagem de "erro" que aparece é o RESUMO do que seria apagado.
--     Nada é gravado.
--   · Para APLICAR: v_aplicar := true  E  v_confirmacao := 'APAGAR KWMT ANTIGO'.
--
-- Como usar: SQL Editor > New query > colar TUDO > Run.
-- Depois de aplicar: rode 10_inventario_limpeza.sql de novo para conferir.
-- IMPORTANTE: depois de aplicar, NÃO crie contas no site até a nova
-- estrutura (migrations novas) ser instalada.
-- =====================================================================
begin;
set local search_path = public, extensions;

do $$
declare
  v_aplicar           boolean := false;   -- << true SOMENTE depois de revisar a simulação
  v_confirmacao       text    := '';      -- << para aplicar, escreva exatamente: APAGAR KWMT ANTIGO
  v_limpar_log_auth   boolean := false;   -- << true para apagar também o histórico de login do Auth

  r record;
  v_lista text;
  n int;
  n_trg_ext int := 0; n_view int := 0; n_mview int := 0; n_tab int := 0; n_linhas bigint := 0;
  n_seq int := 0; n_tipo int := 0; n_fun int := 0; n_schema int := 0;
  n_contas int := 0; n_ident int := 0; n_log int := 0;
  v_acl_antes text; v_acl_depois text;
  n_defacl_antes int; n_defacl_depois int;
  v_ext_antes text; v_ext_depois text;
  v_resumo text;
begin
  if v_aplicar and v_confirmacao <> 'APAGAR KWMT ANTIGO' then
    raise exception 'Para aplicar, escreva exatamente APAGAR KWMT ANTIGO em v_confirmacao. Nada foi feito.';
  end if;

  -- 0) Travas: serviços que poderiam depender do KWMT
  if to_regclass('storage.objects') is not null then
    execute 'select count(*) from storage.objects' into n;
    if n > 0 then
      raise exception 'Há % arquivo(s) no Storage. A limpeza parou sem apagar nada. Avalie esses arquivos antes.', n;
    end if;
  end if;
  if to_regclass('cron.job') is not null then
    execute 'select count(*) from cron.job' into n;
    if n > 0 then
      raise exception 'Há % tarefa(s) agendada(s) no cron. A limpeza parou sem apagar nada. Avalie-as antes.', n;
    end if;
  end if;
  select count(*) into n
  from pg_constraint co
  join pg_class a on a.oid = co.confrelid
  join pg_class b on b.oid = co.conrelid
  where co.contype = 'f' and a.relnamespace = 'public'::regnamespace and b.relnamespace <> 'public'::regnamespace
    and b.relnamespace::regnamespace::text not like 'kwmt\_backup\_%';
  if n > 0 then
    raise exception 'Há % chave(s) estrangeira(s) de outros schemas apontando para o KWMT. A limpeza parou sem apagar nada.', n;
  end if;

  -- Foto do que deve ser MANTIDO, para conferir no final
  select coalesce(nspacl::text, '') into v_acl_antes from pg_namespace where nspname = 'public';
  select count(*) into n_defacl_antes from pg_default_acl;
  select string_agg(extname||' '||extversion||' '||extnamespace::regnamespace::text, ', ' order by extname)
    into v_ext_antes from pg_extension;

  -- 1) Gatilhos de outros schemas (ex.: auth.users) que chamam funções do KWMT
  for r in
    select t.tgname, t.tgrelid::regclass::text as tabela
    from pg_trigger t
    join pg_proc p on p.oid = t.tgfoid
    join pg_class c on c.oid = t.tgrelid
    where not t.tgisinternal
      and p.pronamespace = 'public'::regnamespace
      and c.relnamespace <> 'public'::regnamespace
  loop
    execute format('drop trigger %I on %s', r.tgname, r.tabela);
    n_trg_ext := n_trg_ext + 1;
  end loop;

  -- 2) Schemas de backup do KWMT (cópias antigas; não são usados pelo site)
  for r in select nspname from pg_namespace where nspname like 'kwmt\_backup\_%' loop
    execute format('drop schema %I cascade', r.nspname);
    n_schema := n_schema + 1;
  end loop;

  -- 3) Views e views materializadas do KWMT
  select string_agg(format('public.%I', c.relname), ', '), count(*) into v_lista, n_view
  from pg_class c
  where c.relnamespace = 'public'::regnamespace and c.relkind = 'v'
    and not exists (select 1 from pg_depend d where d.classid = 'pg_class'::regclass and d.objid = c.oid and d.deptype = 'e');
  if n_view > 0 then execute 'drop view ' || v_lista; end if;

  select string_agg(format('public.%I', c.relname), ', '), count(*) into v_lista, n_mview
  from pg_class c
  where c.relnamespace = 'public'::regnamespace and c.relkind = 'm'
    and not exists (select 1 from pg_depend d where d.classid = 'pg_class'::regclass and d.objid = c.oid and d.deptype = 'e');
  if n_mview > 0 then execute 'drop materialized view ' || v_lista; end if;

  -- 4) Tabelas do KWMT, todas num único comando e SEM cascade:
  --    se qualquer coisa fora delas depender delas, o Postgres recusa e nada é apagado.
  for r in
    select c.relname from pg_class c
    where c.relnamespace = 'public'::regnamespace and c.relkind in ('r','p')
      and not exists (select 1 from pg_depend d where d.classid = 'pg_class'::regclass and d.objid = c.oid and d.deptype = 'e')
  loop
    execute format('select count(*) from public.%I', r.relname) into n;
    n_linhas := n_linhas + n;
  end loop;
  select string_agg(format('public.%I', c.relname), ', '), count(*) into v_lista, n_tab
  from pg_class c
  where c.relnamespace = 'public'::regnamespace and c.relkind in ('r','p')
    and not exists (select 1 from pg_depend d where d.classid = 'pg_class'::regclass and d.objid = c.oid and d.deptype = 'e');
  if n_tab > 0 then execute 'drop table ' || v_lista; end if;

  -- 5) Sequências avulsas e tipos próprios do KWMT
  select string_agg(format('public.%I', c.relname), ', '), count(*) into v_lista, n_seq
  from pg_class c
  where c.relnamespace = 'public'::regnamespace and c.relkind = 'S'
    and not exists (select 1 from pg_depend d where d.classid = 'pg_class'::regclass and d.objid = c.oid and d.deptype = 'e');
  if n_seq > 0 then execute 'drop sequence ' || v_lista; end if;

  select string_agg(format('public.%I', t.typname), ', '), count(*) into v_lista, n_tipo
  from pg_type t
  where t.typnamespace = 'public'::regnamespace
    and (t.typtype in ('e','d','r')
         or (t.typtype = 'c' and exists (select 1 from pg_class c where c.oid = t.typrelid and c.relkind = 'c')))
    and not exists (select 1 from pg_depend d where d.classid = 'pg_type'::regclass and d.objid = t.oid and d.deptype = 'e');
  if n_tipo > 0 then execute 'drop type ' || v_lista; end if;

  -- 6) Funções do KWMT, num único comando e SEM cascade
  select string_agg(format('public.%I(%s)', p.proname, pg_get_function_identity_arguments(p.oid)), ', '), count(*)
    into v_lista, n_fun
  from pg_proc p
  where p.pronamespace = 'public'::regnamespace
    and not exists (select 1 from pg_depend d where d.classid = 'pg_proc'::regclass and d.objid = p.oid and d.deptype = 'e');
  if n_fun > 0 then execute 'drop routine ' || v_lista; end if;

  -- 7) Contas do Supabase Auth (identidades, sessões, tokens e MFA saem em cascata)
  if to_regclass('auth.identities') is not null then
    execute 'select count(*) from auth.identities' into n_ident;
  end if;
  delete from auth.users;
  get diagnostics n_contas = row_count;

  if v_limpar_log_auth and to_regclass('auth.audit_log_entries') is not null then
    execute 'delete from auth.audit_log_entries';
    get diagnostics n_log = row_count;
  end if;

  -- 8) Conferência: nada do KWMT sobrou e o que devia ser mantido continua igual
  select count(*) into n from pg_class c
  where c.relnamespace = 'public'::regnamespace and c.relkind in ('r','p','v','m','S','f')
    and not exists (select 1 from pg_depend d where d.classid = 'pg_class'::regclass and d.objid = c.oid and d.deptype = 'e');
  if n > 0 then raise exception 'Conferência falhou: ainda há % objeto(s) no public. Nada foi gravado.', n; end if;

  select count(*) into n from pg_proc p
  where p.pronamespace = 'public'::regnamespace
    and not exists (select 1 from pg_depend d where d.classid = 'pg_proc'::regclass and d.objid = p.oid and d.deptype = 'e');
  if n > 0 then raise exception 'Conferência falhou: ainda há % função(ões) no public. Nada foi gravado.', n; end if;

  select count(*) into n from auth.users;
  if n > 0 then raise exception 'Conferência falhou: ainda há % conta(s) no Auth. Nada foi gravado.', n; end if;

  select coalesce(nspacl::text, '') into v_acl_depois from pg_namespace where nspname = 'public';
  select count(*) into n_defacl_depois from pg_default_acl;
  select string_agg(extname||' '||extversion||' '||extnamespace::regnamespace::text, ', ' order by extname)
    into v_ext_depois from pg_extension;
  if v_acl_depois is distinct from v_acl_antes then
    raise exception 'Conferência falhou: as permissões do schema public mudariam. Nada foi gravado.';
  end if;
  if n_defacl_depois <> n_defacl_antes then
    raise exception 'Conferência falhou: as permissões padrão mudariam. Nada foi gravado.';
  end if;
  if v_ext_depois is distinct from v_ext_antes then
    raise exception 'Conferência falhou: as extensões mudariam. Nada foi gravado.';
  end if;

  v_resumo := format(
    'tabelas: %s (com %s linhas) · views: %s · views materializadas: %s · sequências: %s · tipos: %s · funções: %s · '
    'gatilhos externos: %s · schemas de backup: %s · contas do Auth: %s (identidades: %s) · histórico de login apagado: %s · '
    'MANTIDOS: schema public, permissões (%s regras padrão) e extensões (%s)',
    n_tab, n_linhas, n_view, n_mview, n_seq, n_tipo, n_fun, n_trg_ext, n_schema, n_contas, n_ident,
    case when v_limpar_log_auth then n_log::text else 'não (opcional desligado)' end,
    n_defacl_depois, coalesce(v_ext_depois, 'nenhuma'));

  if not v_aplicar then
    raise exception 'SIMULAÇÃO — nada foi apagado. Seria apagado: %', v_resumo;
  end if;
  raise notice 'LIMPEZA APLICADA: %', v_resumo;
end $$;

commit;
