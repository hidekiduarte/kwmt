-- =====================================================================
-- KWMT · 026 · SAY (assistente com IA) — conversas, memória e limites
-- ---------------------------------------------------------------------
-- O cérebro da SAY roda na Edge Function `say-chat` (OpenAI Responses API).
-- Este arquivo guarda, no banco, só o que a SAY precisa lembrar e controlar:
--   * say_conversations / say_messages: histórico de cada pessoa, por escola
--     (memória da conversa). Cada um vê só as próprias conversas.
--   * say_usage: uma linha por pergunta (modelo, tokens, ferramentas,
--     duração, erro) — base dos limites e da estimativa de custo.
--   * say_limits: limites por escola (padrão: 60 perguntas por pessoa e
--     200 por escola ao dia, 8 por minuto). Só o administrador do sistema
--     muda (sem permissão de escrita para usuários).
-- Toda escrita passa por funções (security definer) que conferem quem é,
-- de qual escola e se ainda há cota. Nesta versão a SAY é do dono/sócio.
-- Retenção: conversas sem uso há 180 dias são apagadas automaticamente
-- quando a pessoa volta a usar a SAY. Nada de senha, token ou chave é salvo.
-- Sem DROP ... CASCADE. Não altera tabelas existentes.
-- =====================================================================

create table if not exists public.say_conversations (
  id uuid primary key default gen_random_uuid(),
  school_id uuid not null references public.schools(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  title text not null default 'Nova conversa' check (char_length(title) between 1 and 80),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists say_conversations_user_idx on public.say_conversations (user_id, school_id, updated_at desc);

create table if not exists public.say_messages (
  id bigint generated always as identity primary key,
  conversation_id uuid not null references public.say_conversations(id) on delete cascade,
  school_id uuid not null references public.schools(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  role text not null check (role in ('user', 'assistant')),
  content text not null check (char_length(content) between 1 and 12000),
  cards jsonb,
  tools text[],
  created_at timestamptz not null default now()
);
create index if not exists say_messages_conv_idx on public.say_messages (conversation_id, id);

create table if not exists public.say_usage (
  id bigint generated always as identity primary key,
  school_id uuid not null references public.schools(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  conversation_id uuid references public.say_conversations(id) on delete set null,
  status text not null default 'started' check (status in ('started', 'ok', 'error', 'stopped')),
  model text,
  input_tokens integer not null default 0 check (input_tokens >= 0),
  output_tokens integer not null default 0 check (output_tokens >= 0),
  tool_calls integer not null default 0 check (tool_calls >= 0),
  tools text[],
  duration_ms integer,
  error text,
  created_at timestamptz not null default now(),
  finished_at timestamptz
);
create index if not exists say_usage_user_day_idx on public.say_usage (user_id, created_at desc);
create index if not exists say_usage_school_day_idx on public.say_usage (school_id, created_at desc);

create table if not exists public.say_limits (
  school_id uuid primary key references public.schools(id) on delete cascade,
  enabled boolean not null default true,
  daily_per_user integer not null default 60 check (daily_per_user between 0 and 1000),
  daily_per_school integer not null default 200 check (daily_per_school between 0 and 5000),
  per_minute integer not null default 8 check (per_minute between 1 and 60),
  updated_at timestamptz not null default now()
);

alter table public.say_conversations enable row level security;
alter table public.say_messages enable row level security;
alter table public.say_usage enable row level security;
alter table public.say_limits enable row level security;

-- leitura: cada pessoa vê só as próprias conversas (e só da escola em que ainda está ativa)
drop policy if exists say_conversations_select_own on public.say_conversations;
create policy say_conversations_select_own on public.say_conversations
  for select to authenticated using (user_id = auth.uid() and public.is_school_member(school_id));
drop policy if exists say_messages_select_own on public.say_messages;
create policy say_messages_select_own on public.say_messages
  for select to authenticated using (user_id = auth.uid() and public.is_school_member(school_id));
-- uso: o dono vê o consumo da própria escola
drop policy if exists say_usage_select_owner on public.say_usage;
create policy say_usage_select_owner on public.say_usage
  for select to authenticated using (public.is_school_owner(school_id));
drop policy if exists say_limits_select_owner on public.say_limits;
create policy say_limits_select_owner on public.say_limits
  for select to authenticated using (public.is_school_owner(school_id));

revoke all on public.say_conversations, public.say_messages, public.say_usage, public.say_limits from anon;
revoke insert, update, delete, truncate on public.say_conversations, public.say_messages, public.say_usage, public.say_limits from authenticated;
grant select on public.say_conversations, public.say_messages, public.say_usage, public.say_limits to authenticated;

-- ------------------------------------------------------------ início de uma pergunta
-- Confere dono/escola, cota e conversa; grava a pergunta; devolve o contexto.
create or replace function public.say_begin_turn(p_conversation_id uuid, p_text text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_school uuid;
  v_text text := btrim(coalesce(p_text, ''));
  v_lim public.say_limits%rowtype;
  v_day timestamptz := (date_trunc('day', now() at time zone 'America/Sao_Paulo')) at time zone 'America/Sao_Paulo';
  v_user_today integer;
  v_school_today integer;
  v_last_minute integer;
  v_conv uuid := p_conversation_id;
  v_usage bigint;
  v_history jsonb;
  v_school_name text;
  v_user_name text;
begin
  if v_uid is null then raise exception 'Entre na sua conta para usar a SAY.'; end if;
  begin
    v_school := public.current_owner_school();
  exception when others then
    raise exception 'A SAY com inteligência artificial está disponível para o dono da escola nesta versão.';
  end;
  if char_length(v_text) = 0 then raise exception 'Escreva uma pergunta para a SAY.'; end if;
  if char_length(v_text) > 2000 then raise exception 'Mensagem longa demais para a SAY (máximo 2.000 caracteres).'; end if;

  delete from public.say_conversations c
  where c.user_id = v_uid and c.school_id = v_school and c.updated_at < now() - interval '180 days';

  select * into v_lim from public.say_limits l where l.school_id = v_school;
  if not found then
    v_lim.enabled := true; v_lim.daily_per_user := 60; v_lim.daily_per_school := 200; v_lim.per_minute := 8;
  end if;
  if not v_lim.enabled then raise exception 'A SAY está desligada para esta escola.'; end if;

  perform pg_advisory_xact_lock(hashtext('say:' || v_school::text));
  select count(*) filter (where u.user_id = v_uid), count(*),
         count(*) filter (where u.user_id = v_uid and u.created_at > now() - interval '1 minute')
    into v_user_today, v_school_today, v_last_minute
  from public.say_usage u
  where u.school_id = v_school and u.created_at >= v_day;
  if v_last_minute >= v_lim.per_minute then
    raise exception 'Muitas perguntas seguidas. Espere um minuto e tente de novo.';
  end if;
  if v_user_today >= v_lim.daily_per_user then
    raise exception 'Você chegou ao limite de % perguntas à SAY hoje. Amanhã libera de novo.', v_lim.daily_per_user;
  end if;
  if v_school_today >= v_lim.daily_per_school then
    raise exception 'A escola chegou ao limite de % perguntas à SAY hoje. Amanhã libera de novo.', v_lim.daily_per_school;
  end if;

  if v_conv is null then
    insert into public.say_conversations (school_id, user_id, title)
    values (v_school, v_uid, left(regexp_replace(v_text, '\s+', ' ', 'g'), 80))
    returning id into v_conv;
  elsif not exists (select 1 from public.say_conversations c where c.id = v_conv and c.user_id = v_uid and c.school_id = v_school) then
    raise exception 'Conversa não encontrada.';
  end if;

  insert into public.say_messages (conversation_id, school_id, user_id, role, content)
  values (v_conv, v_school, v_uid, 'user', v_text);
  update public.say_conversations set updated_at = now() where id = v_conv;
  insert into public.say_usage (school_id, user_id, conversation_id) values (v_school, v_uid, v_conv) returning id into v_usage;

  select coalesce(jsonb_agg(jsonb_build_object('role', m.role, 'content', m.content) order by m.id), '[]'::jsonb)
    into v_history
  from (select * from public.say_messages m where m.conversation_id = v_conv order by m.id desc limit 20) m;

  select coalesce(nullif(s.brand_name, ''), s.name) into v_school_name from public.schools s where s.id = v_school;
  select coalesce(nullif(u.raw_user_meta_data ->> 'name', ''), nullif(u.raw_user_meta_data ->> 'full_name', ''), split_part(u.email, '@', 1))
    into v_user_name from auth.users u where u.id = v_uid;

  return jsonb_build_object(
    'usage_id', v_usage, 'conversation_id', v_conv, 'school_id', v_school,
    'school_name', v_school_name, 'user_name', v_user_name, 'role', 'owner',
    'history', v_history,
    'remaining_today', greatest(v_lim.daily_per_user - v_user_today - 1, 0)
  );
end;
$$;

-- ------------------------------------------------------------ fim de uma pergunta
create or replace function public.say_finish_turn(
  p_usage_id bigint, p_reply text, p_cards jsonb, p_tools text[], p_model text,
  p_input_tokens integer, p_output_tokens integer, p_tool_calls integer, p_duration_ms integer,
  p_status text, p_error text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_usage public.say_usage%rowtype;
  v_reply text := nullif(btrim(coalesce(p_reply, '')), '');
  v_msg bigint;
begin
  if v_uid is null then raise exception 'Entre na sua conta para usar a SAY.'; end if;
  select * into v_usage from public.say_usage u where u.id = p_usage_id and u.user_id = v_uid for update;
  if not found then raise exception 'Pergunta não encontrada.'; end if;
  if v_usage.status <> 'started' then raise exception 'Esta pergunta já foi encerrada.'; end if;
  if p_status not in ('ok', 'error', 'stopped') then raise exception 'Situação inválida.'; end if;
  if p_cards is not null and (jsonb_typeof(p_cards) <> 'array' or pg_column_size(p_cards) > 60000) then
    raise exception 'Cartões inválidos.';
  end if;

  update public.say_usage set
    status = p_status, model = left(p_model, 60),
    input_tokens = greatest(coalesce(p_input_tokens, 0), 0), output_tokens = greatest(coalesce(p_output_tokens, 0), 0),
    tool_calls = greatest(coalesce(p_tool_calls, 0), 0), tools = p_tools[1:20],
    duration_ms = p_duration_ms, error = left(p_error, 500), finished_at = now()
  where id = p_usage_id;

  if v_reply is not null and v_usage.conversation_id is not null then
    insert into public.say_messages (conversation_id, school_id, user_id, role, content, cards, tools)
    values (v_usage.conversation_id, v_usage.school_id, v_uid, 'assistant', left(v_reply, 12000), p_cards, p_tools[1:20])
    returning id into v_msg;
    update public.say_conversations set updated_at = now() where id = v_usage.conversation_id;
  end if;
  return jsonb_build_object('ok', true, 'message_id', v_msg);
end;
$$;

-- ------------------------------------------------------------ histórico
create or replace function public.say_list_conversations()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(x order by x.updated_at desc), '[]'::jsonb) from (
    select c.id, c.title, c.updated_at,
           (select left(m.content, 120) from public.say_messages m where m.conversation_id = c.id order by m.id desc limit 1) as last
    from public.say_conversations c
    where c.user_id = auth.uid() and public.is_school_member(c.school_id)
    order by c.updated_at desc limit 40
  ) x
$$;

create or replace function public.say_get_conversation(p_conversation_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('id', c.id, 'title', c.title, 'messages',
    coalesce((select jsonb_agg(jsonb_build_object('role', m.role, 'content', m.content, 'cards', m.cards, 'tools', m.tools, 'at', m.created_at) order by m.id)
              from public.say_messages m where m.conversation_id = c.id), '[]'::jsonb))
  from public.say_conversations c
  where c.id = p_conversation_id and c.user_id = auth.uid() and public.is_school_member(c.school_id)
$$;

create or replace function public.say_delete_conversation(p_conversation_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then raise exception 'Entre na sua conta.'; end if;
  delete from public.say_conversations c where c.id = p_conversation_id and c.user_id = auth.uid();
  if not found then raise exception 'Conversa não encontrada.'; end if;
  return jsonb_build_object('ok', true);
end;
$$;

-- ------------------------------------------------------------ consumo (dono)
create or replace function public.say_usage_summary()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_day timestamptz := (date_trunc('day', now() at time zone 'America/Sao_Paulo')) at time zone 'America/Sao_Paulo';
  v_month timestamptz := (date_trunc('month', now() at time zone 'America/Sao_Paulo')) at time zone 'America/Sao_Paulo';
begin
  return (
    select jsonb_build_object(
      'today', count(*) filter (where u.created_at >= v_day),
      'today_mine', count(*) filter (where u.created_at >= v_day and u.user_id = auth.uid()),
      'month', count(*) filter (where u.created_at >= v_month),
      'month_input_tokens', coalesce(sum(u.input_tokens) filter (where u.created_at >= v_month), 0),
      'month_output_tokens', coalesce(sum(u.output_tokens) filter (where u.created_at >= v_month), 0),
      'month_errors', count(*) filter (where u.created_at >= v_month and u.status = 'error'),
      'limits', (select to_jsonb(l) - 'school_id' from public.say_limits l where l.school_id = v_school))
    from public.say_usage u where u.school_id = v_school and u.created_at >= v_month
  );
end;
$$;

revoke all on function public.say_begin_turn(uuid, text) from public, anon;
revoke all on function public.say_finish_turn(bigint, text, jsonb, text[], text, integer, integer, integer, integer, text, text) from public, anon;
revoke all on function public.say_list_conversations() from public, anon;
revoke all on function public.say_get_conversation(uuid) from public, anon;
revoke all on function public.say_delete_conversation(uuid) from public, anon;
revoke all on function public.say_usage_summary() from public, anon;
grant execute on function public.say_begin_turn(uuid, text) to authenticated;
grant execute on function public.say_finish_turn(bigint, text, jsonb, text[], text, integer, integer, integer, integer, text, text) to authenticated;
grant execute on function public.say_list_conversations() to authenticated;
grant execute on function public.say_get_conversation(uuid) to authenticated;
grant execute on function public.say_delete_conversation(uuid) to authenticated;
grant execute on function public.say_usage_summary() to authenticated;
