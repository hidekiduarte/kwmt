-- KWMT · imitação MÍNIMA do Supabase para testes locais.
-- NUNCA rodar no Supabase de verdade: lá o schema auth e os papéis já existem.
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then create role anon nologin; end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then create role authenticated nologin; end if;
  if not exists (select 1 from pg_roles where rolname = 'service_role') then create role service_role nologin bypassrls; end if;
end $$;

create schema if not exists auth;
create table if not exists auth.users (
  id uuid primary key,
  email text,
  raw_user_meta_data jsonb not null default '{}'::jsonb,
  email_confirmed_at timestamptz,
  created_at timestamptz not null default now()
);
create or replace function auth.uid() returns uuid language sql stable as
$$ select nullif(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub', '')::uuid $$;
create or replace function auth.jwt() returns jsonb language sql stable as
$$ select coalesce(nullif(current_setting('request.jwt.claims', true), '')::jsonb, '{}'::jsonb) $$;
grant usage on schema auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated, service_role;
grant usage on schema public to anon, authenticated, service_role;
-- Como no Supabase: tabelas novas do public ficam acessíveis pela API; a RLS é que protege.
alter default privileges in schema public grant all on tables to anon, authenticated, service_role;
alter default privileges in schema public grant all on functions to anon, authenticated, service_role;
alter default privileges in schema public grant all on sequences to anon, authenticated, service_role;

-- Ajudantes de teste --------------------------------------------------------
create schema if not exists teste;
grant usage on schema teste to anon, authenticated, service_role;
-- Cria uma conta (como o cadastro do site) e devolve o id.
create or replace function teste.conta(p_email text, p_nome text default null, p_tel text default null)
returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users(id, email, raw_user_meta_data, email_confirmed_at)
  values (v, p_email, jsonb_strip_nulls(jsonb_build_object('full_name', p_nome, 'phone', p_tel)), now());
  return v;
end $$;
-- Passa a agir como a conta (ou como visitante, se null).
create or replace function teste.como(p_user uuid) returns void language plpgsql as $$
begin
  if p_user is null then
    perform set_config('request.jwt.claims', '', false);
    execute 'set role anon';
  else
    perform set_config('request.jwt.claims', jsonb_build_object('sub', p_user, 'role', 'authenticated')::text, false);
    execute 'set role authenticated';
  end if;
end $$;
create or replace function teste.ok(p_cond boolean, p_msg text) returns void language plpgsql as $$
begin
  if p_cond is distinct from true then raise exception 'FALHOU: %', p_msg; end if;
  raise notice 'ok - %', p_msg;
end $$;
-- Confere que um comando é RECUSADO (com a mensagem esperada, se informada).
create or replace function teste.recusa(p_sql text, p_msg text, p_trecho text default null) returns void language plpgsql as $$
begin
  begin
    execute p_sql;
  exception when others then
    if p_trecho is not null and position(lower(p_trecho) in lower(sqlerrm)) = 0 then
      raise exception 'FALHOU: % (recusou, mas com outra mensagem: %)', p_msg, sqlerrm;
    end if;
    raise notice 'ok - % (recusado: %)', p_msg, sqlerrm;
    return;
  end;
  raise exception 'FALHOU: % (deveria ter sido recusado)', p_msg;
end $$;
grant execute on all functions in schema teste to anon, authenticated, service_role;
