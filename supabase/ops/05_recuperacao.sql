-- =====================================================================
-- KWMT · 05 · RECUPERAÇÃO A PARTIR DO BACKUP kwmt_backup_antes_010
-- Banco oficial: kwmt-sistema-staging (lttjqhnwaerwaqxuhgyh)
-- =====================================================================
-- USE SOMENTE SE UMA MIGRATION DER ERRADO, e com aprovação.
-- Este arquivo tem TRÊS PARTES independentes. No SQL Editor, SELECIONE
-- só o bloco da parte desejada e clique em Run (roda apenas o trecho
-- selecionado). Nunca rode o arquivo inteiro de uma vez.
--
--   PARTE A · DIAGNÓSTICO (somente leitura) — lista o que seria restaurado.
--   PARTE B · RESTAURAR ESTRUTURA — funções, políticas RLS, gatilhos,
--             RLS ligada/desligada e permissões, como estavam no backup.
--             Não mexe em dados.
--   PARTE C · RESTAURAR DADOS DE UMA TABELA, SOMENTE PELOS IDs INFORMADOS.
--
-- MODO SIMULAÇÃO (padrão nas partes B e C): tudo é executado de verdade
-- dentro de uma transação e DESFEITO no final; a mensagem de "erro" que
-- aparece é o RESUMO do que seria feito. Nada é gravado. Só depois de
-- revisar o resumo troque  v_aplicar boolean := false  por  true.
--
-- O que NÃO é feito aqui: remover tabelas, colunas ou funções NOVAS criadas
-- pela migration. Isso é feito pelo script de reversão próprio de cada
-- migration (ex.: 010_reverter.sql), entregue junto com ela para aprovação.
-- =====================================================================


-- =====================================================================
-- PARTE A · DIAGNÓSTICO (somente leitura)
-- =====================================================================
set transaction read only;
set local search_path = public, extensions;

with b as (select 'kwmt_backup_antes_010' as s),
fun_atual as (
  select p.proname::text as funcao, pg_get_function_identity_arguments(p.oid) as argumentos,
         pg_get_functiondef(p.oid) as definicao
  from pg_proc p where p.pronamespace = 'public'::regnamespace and p.prokind = 'f'
),
pol_atual as (select * from pg_policies where schemaname = 'public'),
tabs_backup as (select tabela from kwmt_backup_antes_010._manifesto),
gat_atual as (
  select t.tgrelid::regclass::text||'.'||t.tgname as nome, pg_get_triggerdef(t.oid) as definicao
  from pg_trigger t where not t.tgisinternal
    and (t.tgrelid::regclass::text in (select tabela from tabs_backup) or t.tgrelid = 'auth.users'::regclass)
),
gat_backup as (select nome, definicao from kwmt_backup_antes_010._estrutura where tipo = 'gatilho'),
acoes(ordem, tipo, item, acao) as (
  select 1, 'função', f.funcao||'('||f.argumentos||')',
         case when a.funcao is null then 'RECRIAR (sumiu)' else 'RESTAURAR (código mudou)' end
  from kwmt_backup_antes_010._funcoes f
  left join fun_atual a on a.funcao = f.funcao and a.argumentos = f.argumentos
  where a.definicao is distinct from f.definicao
  union all
  select 2, 'política', a.tablename||'.'||a.policyname, 'REMOVER (não existia no backup ou mudou)'
  from pol_atual a
  where a.tablename in (select tabela from tabs_backup)
    and not exists (select 1 from kwmt_backup_antes_010._politicas p
                    where p.tablename = a.tablename and p.policyname = a.policyname
                      and p.permissive = a.permissive and p.roles = a.roles and p.cmd = a.cmd
                      and p.qual is not distinct from a.qual and p.with_check is not distinct from a.with_check)
  union all
  select 2, 'política', p.tablename||'.'||p.policyname, 'RECRIAR como no backup'
  from kwmt_backup_antes_010._politicas p
  where not exists (select 1 from pol_atual a
                    where p.tablename = a.tablename and p.policyname = a.policyname
                      and p.permissive = a.permissive and p.roles = a.roles and p.cmd = a.cmd
                      and p.qual is not distinct from a.qual and p.with_check is not distinct from a.with_check)
  union all
  select 3, 'gatilho', a.nome, 'REMOVER (não existia no backup ou mudou)'
  from gat_atual a left join gat_backup g on g.nome = a.nome
  where g.definicao is distinct from a.definicao
  union all
  select 3, 'gatilho', g.nome, 'RECRIAR como no backup'
  from gat_backup g left join gat_atual a on a.nome = g.nome
  where a.definicao is distinct from g.definicao
  union all
  select 4, 'RLS', e.nome, 'AJUSTAR para: '||e.definicao
  from kwmt_backup_antes_010._estrutura e join pg_class c on c.relname = e.nome and c.relnamespace = 'public'::regnamespace
  where e.tipo = 'tabela' and e.definicao <> 'rls='||c.relrowsecurity||' force='||c.relforcerowsecurity
  union all
  select 5, 'permissão', p.tipo||' '||p.nome, 'RESTAURAR permissões do backup'
  from kwmt_backup_antes_010._permissoes p
  where (p.tipo = 'tabela' and exists (select 1 from pg_class c where c.relname = p.nome and c.relnamespace = 'public'::regnamespace
                                       and c.relacl::text is distinct from p.acl))
     or (p.tipo = 'função' and exists (select 1 from pg_proc f where f.pronamespace = 'public'::regnamespace
                                       and f.proname||'('||pg_get_function_identity_arguments(f.oid)||')' = p.nome
                                       and f.proacl::text is distinct from p.acl))
  union all
  select 6, 'dados', m.tabela,
         case when to_regclass('public.'||quote_ident(m.tabela)) is null then 'TABELA SUMIU — avaliar com cuidado'
              else 'tem MENOS linhas que no backup — usar PARTE C pelos IDs' end
  from kwmt_backup_antes_010._manifesto m
  where to_regclass('public.'||quote_ident(m.tabela)) is null
     or (xpath('/row/n/text()', query_to_xml(format('select count(*) as n from public.%I', m.tabela), false, true, '')))[1]::text::bigint < m.linhas
)
select tipo, item, acao from acoes order by ordem, item;


-- =====================================================================
-- PARTE B · RESTAURAR ESTRUTURA (funções, políticas, gatilhos, RLS, permissões)
-- Padrão: SIMULAÇÃO. Para aplicar de verdade: v_aplicar := true.
-- =====================================================================
begin;
set local search_path = public, extensions;

do $$
declare
  v_aplicar boolean := false;   -- << troque para true SOMENTE depois de revisar a simulação
  r record; g record;
  n_fun int := 0; n_pol_rm int := 0; n_pol_add int := 0; n_gat_rm int := 0; n_gat_add int := 0;
  n_rls int := 0; n_acl int := 0;
  v_alvo text; v_resumo text;
begin
  -- 1) Funções: recria com o código exato do backup.
  for r in
    select f.* from kwmt_backup_antes_010._funcoes f
    where f.definicao is distinct from (
      select pg_get_functiondef(p.oid) from pg_proc p
      where p.pronamespace = 'public'::regnamespace and p.proname = f.funcao
        and pg_get_function_identity_arguments(p.oid) = f.argumentos)
  loop
    execute r.definicao;
    n_fun := n_fun + 1;
  end loop;

  -- 2) Políticas: remove as que não existiam (ou mudaram) e recria as do backup.
  for r in
    select a.* from pg_policies a
    where a.schemaname = 'public'
      and a.tablename in (select tabela from kwmt_backup_antes_010._manifesto)
      and not exists (select 1 from kwmt_backup_antes_010._politicas p
                      where p.tablename = a.tablename and p.policyname = a.policyname
                        and p.permissive = a.permissive and p.roles = a.roles and p.cmd = a.cmd
                        and p.qual is not distinct from a.qual and p.with_check is not distinct from a.with_check)
  loop
    execute format('drop policy %I on public.%I', r.policyname, r.tablename);
    n_pol_rm := n_pol_rm + 1;
  end loop;
  for r in
    select p.* from kwmt_backup_antes_010._politicas p
    where not exists (select 1 from pg_policies a
                      where a.schemaname = 'public' and a.tablename = p.tablename and a.policyname = p.policyname)
  loop
    execute format('create policy %I on public.%I as %s for %s to %s%s%s',
      r.policyname, r.tablename, r.permissive, r.cmd,
      (select string_agg(case when x = 'public' then 'public' else quote_ident(x) end, ', ') from unnest(r.roles) x),
      case when r.qual is not null then ' using ('||r.qual||')' else '' end,
      case when r.with_check is not null then ' with check ('||r.with_check||')' else '' end);
    n_pol_add := n_pol_add + 1;
  end loop;

  -- 3) Gatilhos: remove os que não existiam (ou mudaram) e recria os do backup.
  for r in
    select t.tgname, t.tgrelid::regclass::text as tabela,
           t.tgrelid::regclass::text||'.'||t.tgname as nome, pg_get_triggerdef(t.oid) as definicao
    from pg_trigger t
    where not t.tgisinternal
      and (t.tgrelid::regclass::text in (select tabela from kwmt_backup_antes_010._manifesto)
           or t.tgrelid = 'auth.users'::regclass)
  loop
    if r.definicao is distinct from (select e.definicao from kwmt_backup_antes_010._estrutura e
                                     where e.tipo = 'gatilho' and e.nome = r.nome) then
      v_alvo := case when r.tabela like '%.%' then r.tabela else 'public.'||quote_ident(r.tabela) end;
      execute format('drop trigger %I on %s', r.tgname, v_alvo);
      n_gat_rm := n_gat_rm + 1;
    end if;
  end loop;
  for g in
    select e.nome, e.definicao from kwmt_backup_antes_010._estrutura e
    where e.tipo = 'gatilho'
      and not exists (select 1 from pg_trigger t where not t.tgisinternal
                      and t.tgrelid::regclass::text||'.'||t.tgname = e.nome)
  loop
    execute g.definicao;
    n_gat_add := n_gat_add + 1;
  end loop;

  -- 4) RLS ligada/forçada como no backup.
  for r in
    select c.relname, e.definicao from kwmt_backup_antes_010._estrutura e
    join pg_class c on c.relname = e.nome and c.relnamespace = 'public'::regnamespace
    where e.tipo = 'tabela' and e.definicao <> 'rls='||c.relrowsecurity||' force='||c.relforcerowsecurity
  loop
    execute format('alter table public.%I %s row level security', r.relname,
                   case when r.definicao like 'rls=true%' then 'enable' else 'disable' end);
    execute format('alter table public.%I %s row level security', r.relname,
                   case when r.definicao like '%force=true' then 'force' else 'no force' end);
    n_rls := n_rls + 1;
  end loop;

  -- 5) Permissões de tabelas e funções exatamente como no backup.
  for r in
    select p.tipo, p.nome, p.acl from kwmt_backup_antes_010._permissoes p
    where (p.tipo = 'tabela' and exists (select 1 from pg_class c where c.relname = p.nome
             and c.relnamespace = 'public'::regnamespace and c.relacl::text is distinct from p.acl))
       or (p.tipo = 'função' and exists (select 1 from pg_proc f where f.pronamespace = 'public'::regnamespace
             and f.proname||'('||pg_get_function_identity_arguments(f.oid)||')' = p.nome
             and f.proacl::text is distinct from p.acl))
  loop
    v_alvo := case when r.tipo = 'tabela' then 'table public.'||quote_ident(r.nome)
                   else 'function public.'||r.nome end;
    execute format('revoke all on %s from public, anon, authenticated, service_role', v_alvo);
    if r.acl is null then
      if r.tipo = 'função' then execute format('grant execute on %s to public', v_alvo); end if;
    else
      for g in select a.privilege_type, a.grantee from aclexplode(r.acl::aclitem[]) a loop
        execute format('grant %s on %s to %s', g.privilege_type, v_alvo,
                       case when g.grantee = 0 then 'public' else quote_ident(g.grantee::regrole::text) end);
      end loop;
    end if;
    n_acl := n_acl + 1;
  end loop;

  v_resumo := format('funções restauradas: %s · políticas removidas: %s · políticas recriadas: %s · '
                     'gatilhos removidos: %s · gatilhos recriados: %s · RLS ajustada: %s · permissões restauradas: %s',
                     n_fun, n_pol_rm, n_pol_add, n_gat_rm, n_gat_add, n_rls, n_acl);
  if not v_aplicar then
    raise exception 'SIMULAÇÃO — nada foi gravado. Resultado que seria aplicado: %', v_resumo;
  end if;
  raise notice 'APLICADO: %', v_resumo;
end $$;

commit;


-- =====================================================================
-- PARTE C · RESTAURAR DADOS DE UMA TABELA, SOMENTE PELOS IDs INFORMADOS
-- Padrão: SIMULAÇÃO. Preencha v_tabela e v_ids; depois v_aplicar := true.
-- Para cada ID: se a linha existe agora, volta aos valores do backup;
-- se sumiu, é recriada. Colunas novas (criadas depois do backup) são mantidas.
-- Nunca apaga linhas.
-- =====================================================================
begin;
set local search_path = public, extensions;

do $$
declare
  v_aplicar boolean := false;                         -- << true SOMENTE depois da simulação
  v_tabela  text    := 'NOME_DA_TABELA';              -- << ex.: 'lessons'
  v_ids     uuid[]  := array[]::uuid[];               -- << ex.: array['00000000-0000-0000-0000-000000000000']::uuid[]
  v_cols text; v_set text;
  n_backup int; n_atual int; n_falta int; n_feitas int;
begin
  if coalesce(cardinality(v_ids), 0) = 0 then
    raise exception 'Informe os IDs em v_ids. Nada foi feito.';
  end if;
  if to_regclass('kwmt_backup_antes_010.'||quote_ident(v_tabela)) is null then
    raise exception 'A tabela % não existe no backup. Nada foi feito.', v_tabela;
  end if;
  if to_regclass('public.'||quote_ident(v_tabela)) is null then
    raise exception 'A tabela public.% não existe mais. Recriá-la exige um plano próprio. Nada foi feito.', v_tabela;
  end if;

  select string_agg(quote_ident(b.column_name), ', ' order by b.ordinal_position),
         string_agg(format('%1$I = excluded.%1$I', b.column_name), ', ' order by b.ordinal_position)
           filter (where b.column_name <> 'id')
    into v_cols, v_set
  from information_schema.columns b
  join information_schema.columns a
    on a.table_schema = 'public' and a.table_name = b.table_name and a.column_name = b.column_name
  where b.table_schema = 'kwmt_backup_antes_010' and b.table_name = v_tabela;

  if not exists (select 1 from information_schema.columns
       where table_schema = 'kwmt_backup_antes_010' and table_name = v_tabela and column_name = 'id') then
    raise exception 'A tabela % não tem coluna id. Nada foi feito.', v_tabela;
  end if;

  execute format('select count(*) from kwmt_backup_antes_010.%I where id = any($1)', v_tabela) into n_backup using v_ids;
  execute format('select count(*) from public.%I where id = any($1)', v_tabela) into n_atual using v_ids;
  n_falta := cardinality(v_ids) - n_backup;

  execute format('insert into public.%1$I (%2$s) select %2$s from kwmt_backup_antes_010.%1$I where id = any($1) '
                 'on conflict (id) do update set %3$s', v_tabela, v_cols, v_set) using v_ids;
  get diagnostics n_feitas = row_count;

  if not v_aplicar then
    raise exception 'SIMULAÇÃO — nada foi gravado. Tabela %: % IDs pedidos · % estão no backup · % existem hoje · % não estão no backup (ignorados) · % linhas seriam restauradas.',
      v_tabela, cardinality(v_ids), n_backup, n_atual, n_falta, n_feitas;
  end if;
  raise notice 'APLICADO na tabela %: % linhas restauradas.', v_tabela, n_feitas;
end $$;

commit;
