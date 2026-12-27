-- KWMT · base nova · 001_base
-- Extensões, funções auxiliares e histórico de alterações (antes → depois).
-- Rodar no SQL Editor SOMENTE depois da limpeza do staging e com aprovação.
-- Pode ser aplicada mais de uma vez sem duplicar nada.
-- Nenhuma chave ou senha pertence a este arquivo.

create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;
create extension if not exists btree_gist with schema extensions;

-- Preenche updated_at automaticamente em toda alteração.
create or replace function public.kwmt_touch_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

-- Telefone no formato internacional E.164 (ex.: +5511987654321). Vazio é aceito.
create or replace function public.kwmt_phone_ok(p_phone text)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select p_phone is null or p_phone ~ '^\+[1-9][0-9]{7,14}$';
$$;

-- Texto obrigatório: sem espaços sobrando e não vazio.
create or replace function public.kwmt_clean(p_text text)
returns text
language sql
immutable
set search_path = ''
as $$
  select nullif(btrim(regexp_replace(coalesce(p_text, ''), '\s+', ' ', 'g')), '');
$$;

-- Erro padronizado: o site traduz o código (KWMT_xxx) em mensagem amigável.
create or replace function public.kwmt_fail(p_code text, p_detail text default null)
returns void
language plpgsql
set search_path = ''
as $$
begin
  raise exception using
    errcode = 'P0001',
    message = p_code,
    detail = coalesce(p_detail, '');
end;
$$;

-- Exige uma conta logada e devolve o id dela.
create or replace function public.kwmt_require_user()
returns uuid
language plpgsql
stable
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
begin
  if v_user is null then
    perform public.kwmt_fail('KWMT_NOT_AUTHENTICATED', 'Entre na sua conta para continuar.');
  end if;
  return v_user;
end;
$$;

-- Histórico de alterações: cada inclusão, alteração ou exclusão nas tabelas
-- importantes guarda como era antes e como ficou depois, quem fez e quando.
create table if not exists public.change_log (
  id bigint generated always as identity primary key,
  school_id uuid,
  table_name text not null,
  row_id text,
  action text not null check (action in ('INSERT', 'UPDATE', 'DELETE')),
  before_data jsonb,
  after_data jsonb,
  changed_by uuid default auth.uid(),
  changed_at timestamptz not null default now()
);

create index if not exists idx_change_log_school_time
  on public.change_log (school_id, changed_at desc);

alter table public.change_log enable row level security;

create or replace function public.kwmt_log_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old jsonb := case when tg_op in ('UPDATE', 'DELETE') then to_jsonb(old) end;
  v_new jsonb := case when tg_op in ('INSERT', 'UPDATE') then to_jsonb(new) end;
  v_row jsonb := coalesce(v_new, v_old);
begin
  if tg_op = 'UPDATE' and v_old = v_new then
    return new;
  end if;
  insert into public.change_log (school_id, table_name, row_id, action, before_data, after_data)
  values (
    case
      when tg_table_name = 'schools' then (v_row ->> 'id')::uuid
      else (v_row ->> 'school_id')::uuid
    end,
    tg_table_name,
    v_row ->> 'id',
    tg_op,
    v_old,
    v_new
  );
  return coalesce(new, old);
end;
$$;

-- Liga o histórico e o updated_at numa tabela (usado pelas próximas migrations).
create or replace function public.kwmt_attach_standard_triggers(p_table regclass, p_touch boolean default true)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_name text := (select relname from pg_class where oid = p_table);
begin
  execute format('drop trigger if exists trg_%s_log on %s', v_name, p_table);
  execute format(
    'create trigger trg_%s_log after insert or update or delete on %s
       for each row execute function public.kwmt_log_change()', v_name, p_table);
  if p_touch then
    execute format('drop trigger if exists trg_%s_touch on %s', v_name, p_table);
    execute format(
      'create trigger trg_%s_touch before update on %s
         for each row execute function public.kwmt_touch_updated_at()', v_name, p_table);
  end if;
end;
$$;

revoke all on function public.kwmt_attach_standard_triggers(regclass, boolean) from public, anon, authenticated;
revoke all on function public.kwmt_log_change() from public, anon, authenticated;
