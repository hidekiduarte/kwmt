-- =====================================================================
-- KWMT · LIMPEZA CONTROLADA DO STAGING · v4 (arquivo único)
-- Banco: kwmt-sistema-staging (Supabase ref lttjqhnwaerwaqxuhgyh)
-- Substitui: kwmt_limpeza_controlada_staging_v3.sql e 11_limpeza_total.sql
-- =====================================================================
-- COPIE O ARQUIVO INTEIRO (da primeira à última linha, que é "commit;")
-- e cole no SQL Editor. O erro "unterminated dollar-quoted string" do v3
-- acontece quando o bloco DO chega cortado: este arquivo abre o bloco com
-- $kwmt_limpeza$ e fecha com $kwmt_limpeza$; logo antes de "commit;".
-- Se a última linha colada não for "commit;", o texto foi cortado.
--
-- O QUE APAGA (somente objetos da LISTA EXPLÍCITA do KWMT, abaixo)
--   · 25 tabelas do KWMT no schema public, com todos os dados, e junto com
--     elas: 45 políticas RLS, 22 gatilhos, índices, restrições, permissões
--     e a sequência audit_logs_id_seq;
--   · 2 views do KWMT;
--   · 33 funções do KWMT (todas as versões/assinaturas com esses nomes);
--   · o gatilho on_auth_user_created em auth.users, que chama a função
--     do KWMT public.handle_new_user (precisa sair junto com a função);
--   · a ÚNICA conta do Supabase Auth (a conta do proprietário, informada
--     em v_conta_id). Saem junto, automaticamente (cascata do próprio
--     Supabase): identidades, sessões, tokens, fatores MFA e tokens de
--     convite/recuperação DESSA conta;
--   · OPCIONAL (desligado): o histórico de login do Auth;
--   · OPCIONAL (desligado): schemas de backup kwmt_backup_* — só se
--     forem cópias criadas pelo KWMT (verificação na etapa 6).
--
-- O QUE NÃO TOCA
--   · projeto, URL, chaves de API, senha do banco, configurações do Auth;
--   · estrutura dos schemas internos (auth, storage, realtime, vault,
--     extensions, graphql etc.) — a etapa 9 confere isso;
--   · extensões, permissões do schema public e permissões padrão;
--   · qualquer objeto do public que NÃO esteja na lista do KWMT:
--     se existir, o script PARA e lista o objeto, sem apagar nada.
--
-- PROTEÇÕES
--   · Simulação por padrão: executa tudo e DESFAZ no final; a mensagem
--     de "erro" mostrada é o RESUMO do que seria feito. Nada é gravado.
--   · Para aplicar: v_aplicar := true E v_confirmacao := 'APAGAR KWMT ANTIGO'.
--   · Sem CASCADE em nada do public: se algo de fora depender do KWMT,
--     o Postgres recusa e tudo é desfeito. Antes disso, o próprio script
--     procura essas dependências e PARA com a lista (não contorna).
--   · Para se: houver arquivos no Storage, tarefas agendadas (cron),
--     contagens diferentes das esperadas, mais de uma conta no Auth, conta
--     com ID diferente, ou registros de outros schemas ligados à conta por
--     chave estrangeira SEM cascata (ex.: auth.scim_users com SET NULL —
--     apagar a conta alteraria essa tabela interna; o script sinaliza).
--   · Transação única: ou tudo, ou nada.
--
-- COMO USAR: SQL Editor do projeto kwmt-sistema-staging > New query >
-- colar TUDO > Run. Primeiro em simulação; enviar a mensagem de resumo.
-- DEPOIS DE APLICAR: rodar 10_inventario_limpeza.sql de novo e NÃO criar
-- contas no site até a nova estrutura (migrations novas) ser instalada.
-- =====================================================================
begin;
set local search_path = public, extensions;

do $kwmt_limpeza$
declare
  -- ===================== PARÂMETROS (revisar) =====================
  v_aplicar          boolean := false;   -- true SOMENTE depois de revisar a simulação
  v_confirmacao      text    := '';      -- para aplicar: APAGAR KWMT ANTIGO
  v_conta_id         uuid    := '64bd8b52-63e2-4fca-a1f5-783ce6cd8b6c';  -- a única conta do Auth (proprietário)
  v_limpar_log_auth  boolean := false;   -- true = apagar também auth.audit_log_entries
  v_apagar_backups   boolean := false;   -- true = apagar schemas kwmt_backup_* que passarem na verificação

  -- Quantidades esperadas (do inventário). Se o banco tiver outras, o script PARA.
  c_tabelas   constant int := 25;
  c_views     constant int := 2;
  c_funcoes   constant int := 33;   -- nomes distintos
  c_politicas constant int := 45;
  c_gatilhos  constant int := 22;

  -- ===================== LISTA EXPLÍCITA DO KWMT ===================
  k_tabelas constant text[] := array[
    'audit_logs','booking_requests','equipment','lesson_financial_records','lesson_payouts',
    'lesson_types','lessons','package_offers','package_receipt_refunds','package_receipt_voids',
    'package_receipts','profiles','rentals','school_expenses','school_locations','school_members',
    'schools','student_access_invites','student_accounts','student_packages',
    'student_private_details','students','teacher_access_invites','teacher_payout_rules','teachers'];
  k_views constant text[] := array['owner_student_package_balances','public_school_locations'];
  k_sequencias constant text[] := array['audit_logs_id_seq'];   -- pertence à tabela audit_logs
  k_funcoes constant text[] := array[
    'claim_student_access','claim_teacher_access','confirm_lesson_attendance','create_school',
    'create_school_teacher','create_student_access_invite','create_student_package',
    'create_teacher_access_invite','get_school_location_financial_report',
    'guard_lesson_attendance_fields','guard_package_debt_before_lesson_completion','handle_new_user',
    'is_assigned_teacher','is_linked_student','is_school_member','is_school_owner',
    'package_outstanding_amount','prevent_package_cancel_with_scheduled_lessons',
    'prevent_package_expiry_before_scheduled_lessons','record_lesson_financials',
    'reject_package_receipt_mutation','request_student_booking','review_student_booking_request',
    'save_teacher_payout_rule','set_package_cash_event_actor','validate_lesson_location',
    'validate_lesson_payout','validate_package_receipt_insert','validate_package_receipt_refund',
    'validate_package_receipt_void','validate_scheduled_lesson_package',
    'validate_student_package_lifecycle','write_kwmt_audit_log'];
  -- Único objeto do KWMT fora do public: gatilho em auth.users que chama handle_new_user
  k_gatilho_auth constant text := 'on_auth_user_created';

  -- ===================== variáveis de trabalho =====================
  r record;
  n int; n2 int;
  v_lista text;
  v_problemas text := '';
  n_tab int; n_view int; n_fun_nomes int; n_fun_assin int; n_pol int; n_trg int;
  n_linhas bigint := 0;
  n_trg_auth int := 0; n_contas int := 0; n_log int := 0; n_backup int := 0;
  v_cascata text := '';
  v_acl_antes text; v_acl_depois text;
  n_defacl_antes int; n_defacl_depois int;
  v_ext_antes text; v_ext_depois text;
  v_internos_antes text; v_internos_depois text;
  v_schemas_antes text; v_schemas_depois text;
  v_backups_mantidos text := '';
  v_resumo text;
begin
  -- -----------------------------------------------------------------
  -- ETAPA 0 · Confirmação
  -- -----------------------------------------------------------------
  if v_aplicar and v_confirmacao <> 'APAGAR KWMT ANTIGO' then
    raise exception 'Para aplicar, escreva exatamente APAGAR KWMT ANTIGO em v_confirmacao. Nada foi feito.';
  end if;

  -- -----------------------------------------------------------------
  -- ETAPA 1 · O public só pode conter objetos da lista do KWMT
  --           (objetos de extensões, ex.: btree_gist, são ignorados e mantidos)
  -- -----------------------------------------------------------------
  select string_agg(c.relname||' ('||c.relkind::text||')', ', ' order by c.relname) into v_lista
  from pg_class c
  where c.relnamespace = 'public'::regnamespace
    and c.relkind in ('r','p','v','m','S','f')
    and not exists (select 1 from pg_depend d where d.classid = 'pg_class'::regclass and d.objid = c.oid and d.deptype = 'e')
    and not (c.relkind in ('r','p') and c.relname = any(k_tabelas))
    and not (c.relkind = 'v' and c.relname = any(k_views))
    and not (c.relkind = 'S' and c.relname = any(k_sequencias));
  if v_lista is not null then
    v_problemas := v_problemas || ' | Objetos no public FORA da lista do KWMT (não serão apagados; revisar): ' || v_lista;
  end if;

  select string_agg(distinct p.proname, ', ') into v_lista
  from pg_proc p
  where p.pronamespace = 'public'::regnamespace
    and not exists (select 1 from pg_depend d where d.classid = 'pg_proc'::regclass and d.objid = p.oid and d.deptype = 'e')
    and not (p.proname = any(k_funcoes));
  if v_lista is not null then
    v_problemas := v_problemas || ' | Funções no public FORA da lista do KWMT: ' || v_lista;
  end if;

  select string_agg(t.typname, ', ') into v_lista
  from pg_type t
  where t.typnamespace = 'public'::regnamespace
    and (t.typtype in ('e','d','r')
         or (t.typtype = 'c' and exists (select 1 from pg_class c where c.oid = t.typrelid and c.relkind = 'c')))
    and not exists (select 1 from pg_depend d where d.classid = 'pg_type'::regclass and d.objid = t.oid and d.deptype = 'e');
  if v_lista is not null then
    v_problemas := v_problemas || ' | Tipos próprios no public (não previstos): ' || v_lista;
  end if;

  -- -----------------------------------------------------------------
  -- ETAPA 2 · As quantidades precisam bater com o inventário
  -- -----------------------------------------------------------------
  select count(*) into n_tab  from pg_class where relnamespace = 'public'::regnamespace and relkind = 'r' and relname = any(k_tabelas);
  select count(*) into n_view from pg_class where relnamespace = 'public'::regnamespace and relkind = 'v' and relname = any(k_views);
  select count(distinct proname), count(*) into n_fun_nomes, n_fun_assin
    from pg_proc where pronamespace = 'public'::regnamespace and proname = any(k_funcoes);
  select count(*) into n_pol from pg_policy p join pg_class c on c.oid = p.polrelid
    where c.relnamespace = 'public'::regnamespace and c.relname = any(k_tabelas);
  select count(*) into n_trg from pg_trigger t join pg_class c on c.oid = t.tgrelid
    where c.relnamespace = 'public'::regnamespace and c.relname = any(k_tabelas) and not t.tgisinternal;

  if n_tab <> c_tabelas or n_view <> c_views or n_fun_nomes <> c_funcoes or n_pol <> c_politicas or n_trg <> c_gatilhos then
    v_problemas := v_problemas || format(
      ' | Quantidades diferentes do inventário: tabelas %s/%s · views %s/%s · funções %s/%s · políticas %s/%s · gatilhos %s/%s',
      n_tab, c_tabelas, n_view, c_views, n_fun_nomes, c_funcoes, n_pol, c_politicas, n_trg, c_gatilhos);
  end if;

  -- -----------------------------------------------------------------
  -- ETAPA 3 · Dependências de FORA do KWMT em objetos do KWMT
  --   3a) rastreadas pelo Postgres (views, FKs, políticas, gatilhos, padrões,
  --       tipos de outros schemas). Único permitido: o gatilho on_auth_user_created.
  -- -----------------------------------------------------------------
  with kw(classid, objid) as (
    select 'pg_class'::regclass, c.oid from pg_class c
      where c.relnamespace = 'public'::regnamespace
        and ((c.relkind = 'r' and c.relname = any(k_tabelas)) or (c.relkind = 'v' and c.relname = any(k_views))
             or (c.relkind = 'S' and c.relname = any(k_sequencias)))
    union all select 'pg_type'::regclass, c.reltype from pg_class c
      where c.relnamespace = 'public'::regnamespace and c.reltype <> 0
        and ((c.relkind = 'r' and c.relname = any(k_tabelas)) or (c.relkind = 'v' and c.relname = any(k_views)))
    union all select 'pg_proc'::regclass, p.oid from pg_proc p
      where p.pronamespace = 'public'::regnamespace and p.proname = any(k_funcoes)
  ),
  kwrel as (select objid as oid from kw where classid = 'pg_class'::regclass)
  select string_agg(distinct (pg_identify_object(d.classid, d.objid, d.objsubid)).type || ' '
                  || (pg_identify_object(d.classid, d.objid, d.objsubid)).identity, '; ')
    into v_lista
  from pg_depend d
  join kw on kw.classid = d.refclassid and kw.objid = d.refobjid
  where d.deptype in ('n','a')
    and not exists (select 1 from kw k2 where k2.classid = d.classid and k2.objid = d.objid)
    and not (d.classid = 'pg_rewrite'::regclass    and exists (select 1 from pg_rewrite w   join kwrel kr on kr.oid = w.ev_class  where w.oid = d.objid))
    and not (d.classid = 'pg_trigger'::regclass    and exists (select 1 from pg_trigger t   join kwrel kr on kr.oid = t.tgrelid   where t.oid = d.objid))
    and not (d.classid = 'pg_constraint'::regclass and exists (select 1 from pg_constraint o join kwrel kr on kr.oid = o.conrelid  where o.oid = d.objid))
    and not (d.classid = 'pg_policy'::regclass     and exists (select 1 from pg_policy p    join kwrel kr on kr.oid = p.polrelid  where p.oid = d.objid))
    and not (d.classid = 'pg_attrdef'::regclass    and exists (select 1 from pg_attrdef a   join kwrel kr on kr.oid = a.adrelid   where a.oid = d.objid))
    and not (d.classid = 'pg_class'::regclass      and exists (select 1 from pg_index i     join kwrel kr on kr.oid = i.indrelid  where i.indexrelid = d.objid))
    and not (d.classid = 'pg_type'::regclass       and exists (select 1 from pg_type t where t.oid = d.objid and t.typnamespace = 'public'::regnamespace))
    -- o gatilho do KWMT em auth.users é tratado na etapa 7
    and not (d.classid = 'pg_trigger'::regclass    and exists (select 1 from pg_trigger t where t.oid = d.objid
                                                               and t.tgrelid = 'auth.users'::regclass and t.tgname = k_gatilho_auth));
  if v_lista is not null then
    v_problemas := v_problemas || ' | Objetos de fora do KWMT que dependem dele (não serão contornados): ' || v_lista;
  end if;

  --   3b) gatilhos de outros schemas que chamam funções do KWMT (além do previsto)
  select string_agg(t.tgname||' em '||t.tgrelid::regclass::text, ', ') into v_lista
  from pg_trigger t join pg_proc p on p.oid = t.tgfoid join pg_class c on c.oid = t.tgrelid
  where not t.tgisinternal and p.pronamespace = 'public'::regnamespace and p.proname = any(k_funcoes)
    and c.relnamespace <> 'public'::regnamespace
    and not (t.tgrelid = 'auth.users'::regclass and t.tgname = k_gatilho_auth);
  if v_lista is not null then
    v_problemas := v_problemas || ' | Gatilhos de outros schemas que chamam funções do KWMT: ' || v_lista;
  end if;

  --   3c) funções de outros schemas que citam o KWMT no código (o Postgres não rastreia isso)
  select string_agg(distinct p.pronamespace::regnamespace::text||'.'||p.proname, ', ') into v_lista
  from pg_proc p
  where p.pronamespace not in ('public'::regnamespace, 'pg_catalog'::regnamespace, 'information_schema'::regnamespace)
    and not exists (select 1 from pg_depend d where d.classid = 'pg_proc'::regclass and d.objid = p.oid and d.deptype = 'e')
    and p.prolang <> (select oid from pg_language where lanname = 'internal')
    and exists (select 1 from unnest(k_tabelas || k_views || k_funcoes) x(nome)
                where p.prosrc ~* ('public\s*\.\s*"?' || x.nome || '\M'));
  if v_lista is not null then
    v_problemas := v_problemas || ' | Funções de outros schemas que citam o KWMT (ficariam quebradas): ' || v_lista;
  end if;

  -- -----------------------------------------------------------------
  -- ETAPA 4 · Serviços que poderiam depender do KWMT
  --           (se não for possível ler, também PARA: melhor não arriscar)
  -- -----------------------------------------------------------------
  if to_regclass('storage.objects') is not null then
    if not has_table_privilege('storage.objects', 'SELECT') then
      v_problemas := v_problemas || ' | Não foi possível verificar storage.objects (sem permissão de leitura)';
    else
      execute 'select count(*) from storage.objects' into n;
      if n > 0 then v_problemas := v_problemas || format(' | Há %s arquivo(s) no Storage', n); end if;
    end if;
  end if;
  if to_regclass('cron.job') is not null then
    if not has_table_privilege('cron.job', 'SELECT') then
      v_problemas := v_problemas || ' | Não foi possível verificar cron.job (sem permissão de leitura)';
    else
      execute 'select count(*) from cron.job' into n;
      if n > 0 then v_problemas := v_problemas || format(' | Há %s tarefa(s) agendada(s) no cron', n); end if;
    end if;
  end if;

  -- -----------------------------------------------------------------
  -- ETAPA 5 · Conta do Auth: precisa ser exatamente UMA, com o ID informado
  --           e sem registros de outros schemas ligados a ela SEM cascata
  -- -----------------------------------------------------------------
  select count(*) into n from auth.users;
  select count(*) into n2 from auth.users where id = v_conta_id;
  if n <> 1 or n2 <> 1 then
    v_problemas := v_problemas || format(' | Auth deveria ter exatamente 1 conta com o ID %s; encontrado: %s conta(s), %s com esse ID', v_conta_id, n, n2);
  end if;

  -- Chaves estrangeiras de fora do KWMT que apontam para auth.users.
  -- (As das tabelas do KWMT somem antes, junto com as tabelas.)
  for r in
    select co.conname, co.conrelid::regclass::text as tabela, co.confdeltype,
           (select a.attname from pg_attribute a where a.attrelid = co.conrelid and a.attnum = co.conkey[1]) as coluna,
           array_length(co.conkey, 1) as ncol
    from pg_constraint co join pg_class c on c.oid = co.conrelid
    where co.contype = 'f' and co.confrelid = 'auth.users'::regclass
      and not (c.relnamespace = 'public'::regnamespace and c.relname = any(k_tabelas))
  loop
    if r.ncol <> 1 then
      v_problemas := v_problemas || format(' | Chave %s em %s tem várias colunas; verificar manualmente', r.conname, r.tabela);
      continue;
    end if;
    if not has_table_privilege(r.tabela, 'SELECT') then
      v_problemas := v_problemas || format(' | Não foi possível ler %s para verificar a chave %s', r.tabela, r.conname);
      continue;
    end if;
    execute format('select count(*) from %s where %I = $1', r.tabela, r.coluna) into n using v_conta_id;
    if r.confdeltype = 'c' then
      v_cascata := v_cascata || format('%s: %s · ', r.tabela, n);          -- sai junto com a conta (normal)
    elsif n > 0 then
      v_problemas := v_problemas || format(
        ' | %s registro(s) em %s ligados à conta pela chave %s com ação %s (apagar a conta alteraria ou seria bloqueado por essa tabela)',
        n, r.tabela, r.conname,
        case r.confdeltype when 'n' then 'SET NULL' when 'd' then 'SET DEFAULT' when 'r' then 'RESTRICT' else 'NO ACTION' end);
    end if;
  end loop;

  -- -----------------------------------------------------------------
  -- ETAPA 6 · Schemas kwmt_backup_*: verificação cuidadosa
  --   Só é considerado backup do KWMT se: o nome começa com kwmt_backup_,
  --   tem a tabela _manifesto, e contém SOMENTE tabelas (sem funções,
  --   views ou outros objetos). Mesmo assim, só é apagado com v_apagar_backups.
  -- -----------------------------------------------------------------
  for r in select ns.oid, ns.nspname from pg_namespace ns where ns.nspname like 'kwmt\_backup\_%' loop
    select count(*) into n  from pg_class c where c.relnamespace = r.oid and c.relkind not in ('r','i','t','S');
    select count(*) into n2 from pg_proc p where p.pronamespace = r.oid;
    if to_regclass(quote_ident(r.nspname)||'._manifesto') is null or n > 0 or n2 > 0 then
      v_problemas := v_problemas || format(' | Schema %s não tem o formato de backup do KWMT (sem _manifesto ou com objetos além de tabelas); verificar manualmente', r.nspname);
    elsif v_apagar_backups then
      -- apaga as tabelas uma a uma (sem cascade) e depois o schema vazio
      for v_lista in select format('%I.%I', r.nspname, c.relname) from pg_class c where c.relnamespace = r.oid and c.relkind = 'r' loop
        execute 'drop table ' || v_lista;
      end loop;
      execute format('drop schema %I', r.nspname);
      n_backup := n_backup + 1;
    else
      v_backups_mantidos := v_backups_mantidos || r.nspname || ' ';
    end if;
  end loop;

  -- Qualquer problema encontrado até aqui: PARA sem apagar nada.
  if v_problemas <> '' then
    raise exception 'LIMPEZA INTERROMPIDA — nada foi apagado. Pontos a resolver:%', v_problemas;
  end if;

  -- Foto do que deve permanecer igual, para conferir na etapa 9
  select coalesce(nspacl::text, '') into v_acl_antes from pg_namespace where nspname = 'public';
  select count(*) into n_defacl_antes from pg_default_acl;
  select string_agg(extname||' '||extversion||' '||extnamespace::regnamespace::text, ', ' order by extname) into v_ext_antes from pg_extension;
  select string_agg(nspname, ',' order by nspname) into v_schemas_antes from pg_namespace where nspname not like 'kwmt\_backup\_%';
  select string_agg(s||'='||(select count(*) from pg_class c where c.relnamespace = to_regnamespace(s))
                     ||'/'||(select count(*) from pg_proc p where p.pronamespace = to_regnamespace(s)), ' ' order by s)
    into v_internos_antes
  from unnest(array['auth','storage','realtime','vault','extensions','graphql','graphql_public','supabase_functions','supabase_migrations','cron','net','pgsodium']) s
  where to_regnamespace(s) is not null;

  -- Linhas que serão apagadas (para o resumo)
  for r in select c.relname from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind = 'r' and c.relname = any(k_tabelas) loop
    execute format('select count(*) from public.%I', r.relname) into n;
    n_linhas := n_linhas + n;
  end loop;

  -- -----------------------------------------------------------------
  -- ETAPA 7 · Apagar o KWMT (sem CASCADE)
  -- -----------------------------------------------------------------
  -- 7a) Gatilho do KWMT em auth.users (só este, e só se chamar public.handle_new_user)
  for r in
    select t.tgname from pg_trigger t join pg_proc p on p.oid = t.tgfoid
    where t.tgrelid = 'auth.users'::regclass and t.tgname = k_gatilho_auth
      and p.pronamespace = 'public'::regnamespace and p.proname = 'handle_new_user'
  loop
    begin
      execute format('drop trigger %I on auth.users', r.tgname);
    exception when insufficient_privilege then
      raise exception 'LIMPEZA INTERROMPIDA — nada foi apagado. O usuário do SQL Editor não tem permissão para remover o gatilho % em auth.users (%). Não será contornado: avise para definirmos o caminho.', r.tgname, sqlerrm;
    end;
    n_trg_auth := n_trg_auth + 1;
  end loop;

  -- 7b) Views (dependem das tabelas)
  select string_agg(format('public.%I', relname), ', ') into v_lista
  from pg_class where relnamespace = 'public'::regnamespace and relkind = 'v' and relname = any(k_views);
  if v_lista is not null then execute 'drop view ' || v_lista; end if;

  -- 7c) Tabelas, num único comando (resolve as chaves entre elas). Políticas,
  --     gatilhos, índices, restrições, permissões e a sequência saem junto.
  select string_agg(format('public.%I', relname), ', ') into v_lista
  from pg_class where relnamespace = 'public'::regnamespace and relkind = 'r' and relname = any(k_tabelas);
  if v_lista is not null then execute 'drop table ' || v_lista; end if;

  -- 7d) Sequência avulsa, se ainda existir (normalmente já saiu com audit_logs)
  select string_agg(format('public.%I', relname), ', ') into v_lista
  from pg_class where relnamespace = 'public'::regnamespace and relkind = 'S' and relname = any(k_sequencias);
  if v_lista is not null then execute 'drop sequence ' || v_lista; end if;

  -- 7e) Funções do KWMT (todas as assinaturas desses nomes), num único comando
  select string_agg(format('public.%I(%s)', p.proname, pg_get_function_identity_arguments(p.oid)), ', ') into v_lista
  from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname = any(k_funcoes);
  if v_lista is not null then execute 'drop routine ' || v_lista; end if;

  -- -----------------------------------------------------------------
  -- ETAPA 8 · Apagar a conta do Auth (somente pelo ID verificado na etapa 5)
  -- -----------------------------------------------------------------
  begin
    delete from auth.users where id = v_conta_id;
    get diagnostics n_contas = row_count;
  exception when insufficient_privilege then
    raise exception 'LIMPEZA INTERROMPIDA — nada foi apagado. Sem permissão para apagar a conta em auth.users (%). Não será contornado: avise para definirmos o caminho.', sqlerrm;
  end;
  if n_contas <> 1 then
    raise exception 'Esperava apagar 1 conta e apagaria %. Nada foi gravado.', n_contas;
  end if;

  if v_limpar_log_auth and to_regclass('auth.audit_log_entries') is not null then
    execute 'delete from auth.audit_log_entries';
    get diagnostics n_log = row_count;
  end if;

  -- -----------------------------------------------------------------
  -- ETAPA 9 · Conferência final (antes de gravar)
  -- -----------------------------------------------------------------
  select count(*) into n from pg_class
  where relnamespace = 'public'::regnamespace and relname = any(k_tabelas || k_views || k_sequencias);
  if n > 0 then raise exception 'Conferência falhou: % objeto(s) do KWMT ainda existem. Nada foi gravado.', n; end if;

  select count(*) into n from pg_proc where pronamespace = 'public'::regnamespace and proname = any(k_funcoes);
  if n > 0 then raise exception 'Conferência falhou: % função(ões) do KWMT ainda existem. Nada foi gravado.', n; end if;

  select count(*) into n from auth.users;
  if n <> 0 then raise exception 'Conferência falhou: ainda há % conta(s) no Auth. Nada foi gravado.', n; end if;

  select coalesce(nspacl::text, '') into v_acl_depois from pg_namespace where nspname = 'public';
  select count(*) into n_defacl_depois from pg_default_acl;
  select string_agg(extname||' '||extversion||' '||extnamespace::regnamespace::text, ', ' order by extname) into v_ext_depois from pg_extension;
  select string_agg(nspname, ',' order by nspname) into v_schemas_depois from pg_namespace where nspname not like 'kwmt\_backup\_%';
  select string_agg(s||'='||(select count(*) from pg_class c where c.relnamespace = to_regnamespace(s))
                     ||'/'||(select count(*) from pg_proc p where p.pronamespace = to_regnamespace(s)), ' ' order by s)
    into v_internos_depois
  from unnest(array['auth','storage','realtime','vault','extensions','graphql','graphql_public','supabase_functions','supabase_migrations','cron','net','pgsodium']) s
  where to_regnamespace(s) is not null;

  if v_acl_depois is distinct from v_acl_antes then raise exception 'Conferência falhou: permissões do schema public mudariam. Nada foi gravado.'; end if;
  if n_defacl_depois <> n_defacl_antes then raise exception 'Conferência falhou: permissões padrão mudariam. Nada foi gravado.'; end if;
  if v_ext_depois is distinct from v_ext_antes then raise exception 'Conferência falhou: extensões mudariam. Nada foi gravado.'; end if;
  if v_schemas_depois is distinct from v_schemas_antes then raise exception 'Conferência falhou: a lista de schemas mudaria. Nada foi gravado.'; end if;
  if v_internos_depois is distinct from v_internos_antes then
    raise exception 'Conferência falhou: a estrutura de schemas internos mudaria (antes: % · depois: %). Nada foi gravado.', v_internos_antes, v_internos_depois;
  end if;

  v_resumo := format(
    'APAGADO: %s tabelas (%s linhas), %s políticas, %s gatilhos, %s views, %s funções (%s assinaturas), '
    '%s gatilho em auth.users, %s conta do Auth (cascata: %s), histórico de login: %s, backups apagados: %s. '
    'MANTIDO: schema public e permissões, %s regras de permissão padrão, extensões (%s), estrutura dos schemas internos (%s)%s',
    n_tab, n_linhas, n_pol, n_trg, n_view, n_fun_nomes, n_fun_assin, n_trg_auth, n_contas,
    coalesce(nullif(v_cascata, ''), 'nenhum registro'),
    case when v_limpar_log_auth then n_log||' registros' else 'mantido' end, n_backup,
    n_defacl_depois, coalesce(v_ext_depois, 'nenhuma'), v_internos_depois,
    case when v_backups_mantidos <> '' then ', backups mantidos: '||v_backups_mantidos else '' end);

  if not v_aplicar then
    raise exception 'SIMULAÇÃO — nada foi gravado. Resultado: %', v_resumo;
  end if;
  raise notice 'LIMPEZA APLICADA. %', v_resumo;
end
$kwmt_limpeza$;

commit;
