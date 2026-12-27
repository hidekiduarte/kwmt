-- KWMT · base nova · 009_seguranca
-- Cada migration já liga a RLS e cria as regras de leitura da sua tabela.
-- Esta última etapa ENDURECE e CONFERE tudo:
--   1. ninguém do site grava direto nas tabelas (só pelas funções);
--   2. visitante sem login não executa nenhuma função;
--   3. funções internas (kwmt_*) não ficam expostas, exceto as usadas nas regras de leitura;
--   4. se alguma tabela do public estiver sem RLS, a migration PARA com erro.

-- 1. Sem escrita direta pela API ------------------------------------------------
do $$
declare r record;
begin
  for r in select c.oid::regclass as t from pg_class c join pg_namespace n on n.oid = c.relnamespace
            where n.nspname = 'public' and c.relkind in ('r', 'p') loop
    execute format('revoke insert, update, delete, truncate, references, trigger on %s from anon, authenticated', r.t);
    execute format('revoke all on %s from anon', r.t);
    execute format('grant select on %s to authenticated', r.t);
  end loop;
  for r in select c.oid::regclass as t from pg_class c join pg_namespace n on n.oid = c.relnamespace
            where n.nspname = 'public' and c.relkind = 'v' loop
    execute format('revoke all on %s from anon, authenticated', r.t);
    execute format('grant select on %s to authenticated', r.t);
  end loop;
end $$;
revoke all on all sequences in schema public from anon, authenticated;

-- Tabelas criadas no futuro também nascem sem escrita pela API.
alter default privileges in schema public revoke insert, update, delete, truncate, references, trigger on tables from anon, authenticated;
alter default privileges in schema public revoke all on tables from anon;

-- 2 e 3. Funções ---------------------------------------------------------------
do $$
declare r record;
begin
  for r in select p.oid::regprocedure as f, p.proname
             from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and p.prokind = 'f' loop
    execute format('revoke all on function %s from public, anon', r.f);
    if r.proname like 'kwmt\_%' and r.proname not in (
      -- usadas dentro das regras de leitura (RLS), que rodam como a conta logada
      'kwmt_has_role', 'kwmt_is_session_teacher', 'kwmt_is_session_student',
      'kwmt_is_my_student', 'kwmt_teacher_has_student', 'kwmt_is_my_teacher',
      'kwmt_participation_holds',
      -- usadas em validações das tabelas
      'kwmt_phone_ok', 'kwmt_clean'
    ) then
      execute format('revoke all on function %s from authenticated', r.f);
    elsif r.proname = 'handle_new_user' then
      execute format('revoke all on function %s from authenticated', r.f);
    else
      execute format('grant execute on function %s to authenticated', r.f);
    end if;
  end loop;
end $$;
alter default privileges in schema public revoke execute on functions from public, anon;

-- 4. Conferência final ---------------------------------------------------------
do $$
declare
  v_sem_rls text;
  v_escrita text;
  v_anon text;
begin
  select string_agg(c.relname, ', ') into v_sem_rls
    from pg_class c join pg_namespace n on n.oid = c.relnamespace
   where n.nspname = 'public' and c.relkind in ('r', 'p') and not c.relrowsecurity;
  if v_sem_rls is not null then
    raise exception 'KWMT_SEGURANCA: tabelas sem RLS: %', v_sem_rls;
  end if;

  select string_agg(distinct table_name, ', ') into v_escrita
    from information_schema.role_table_grants
   where table_schema = 'public' and grantee in ('anon', 'authenticated')
     and privilege_type in ('INSERT', 'UPDATE', 'DELETE', 'TRUNCATE');
  if v_escrita is not null then
    raise exception 'KWMT_SEGURANCA: escrita direta liberada em: %', v_escrita;
  end if;

  select string_agg(p.proname, ', ') into v_anon
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and has_function_privilege('anon', p.oid, 'execute');
  if v_anon is not null then
    raise exception 'KWMT_SEGURANCA: visitante pode executar: %', v_anon;
  end if;

  if exists (
    select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
     where n.nspname = 'public' and c.relkind = 'v'
       and not coalesce((select option_value::boolean from pg_options_to_table(c.reloptions) where option_name = 'security_invoker'), false)
  ) then
    raise exception 'KWMT_SEGURANCA: existe view sem security_invoker (ignoraria a RLS)';
  end if;
  raise notice 'KWMT_SEGURANCA: conferência ok';
end $$;
