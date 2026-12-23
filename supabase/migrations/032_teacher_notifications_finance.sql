-- KWMT · 032 — App do professor: avisos (no app e no celular), financeiro e meta.
-- 1) teacher_notifications: aula marcada/remarcada/cancelada, pagamento recebido, pedido de aluno, lembrete do dia seguinte.
--    Criados por gatilhos do banco (ninguém escreve direto). O professor só lê os dele.
-- 2) push_subscriptions: os celulares onde o professor ligou as notificações.
--    push_vapid: chaves do envio, geradas e guardadas só no servidor (nenhum usuário lê).
--    kwmt_config: endereço da função que envia (sem segredo).
-- 3) Financeiro do professor: get_teacher_finance(ano), meta mensal (teacher_goals / set_my_goal).
-- 4) Envio: cada aviso novo chama a função teacher-push pelo pg_net (se instalado); lembrete às 20h pelo pg_cron.
-- Sem CASCADE em comandos. Não remove nada.

-- ================================================================ tabelas
create table if not exists public.teacher_notifications (
  id uuid primary key default gen_random_uuid(),
  school_id uuid not null references public.schools(id) on delete cascade,
  teacher_id uuid not null,
  kind text not null check (kind in ('lesson_new','lesson_moved','lesson_cancelled','lesson_removed','payment','request','reminder')),
  title text not null check (char_length(title) <= 120),
  body text check (body is null or char_length(body) <= 600),
  data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  read_at timestamptz,
  push_sent_at timestamptz,
  foreign key (school_id, teacher_id) references public.teachers(school_id, id) on delete cascade
);
create index if not exists idx_teacher_notifications_teacher on public.teacher_notifications (teacher_id, created_at desc);
create index if not exists idx_teacher_notifications_push on public.teacher_notifications (created_at) where push_sent_at is null;
alter table public.teacher_notifications enable row level security;
drop policy if exists "teacher reads own notifications" on public.teacher_notifications;
create policy "teacher reads own notifications" on public.teacher_notifications
  for select to authenticated using (public.is_assigned_teacher(teacher_id));
revoke all on public.teacher_notifications from anon, authenticated;
grant select on public.teacher_notifications to authenticated;

create table if not exists public.push_subscriptions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  endpoint text not null unique check (endpoint ~ '^https://' and char_length(endpoint) <= 1000),
  p256dh text not null check (char_length(p256dh) between 20 and 200),
  auth_key text not null check (char_length(auth_key) between 8 and 100),
  user_agent text check (user_agent is null or char_length(user_agent) <= 300),
  created_at timestamptz not null default now(),
  last_ok_at timestamptz
);
create index if not exists idx_push_subscriptions_user on public.push_subscriptions (user_id);
alter table public.push_subscriptions enable row level security;
drop policy if exists "user reads own push subscriptions" on public.push_subscriptions;
create policy "user reads own push subscriptions" on public.push_subscriptions
  for select to authenticated using (user_id = auth.uid());
revoke all on public.push_subscriptions from anon, authenticated;
grant select on public.push_subscriptions to authenticated;

create table if not exists public.push_vapid (
  id integer primary key default 1 check (id = 1),
  public_key text not null,
  private_jwk jsonb not null,
  created_at timestamptz not null default now()
);
alter table public.push_vapid enable row level security;
revoke all on public.push_vapid from public, anon, authenticated;

create table if not exists public.kwmt_config (
  key text primary key,
  value text,
  updated_at timestamptz not null default now()
);
alter table public.kwmt_config enable row level security;
revoke all on public.kwmt_config from public, anon, authenticated;

create table if not exists public.teacher_goals (
  school_id uuid not null references public.schools(id) on delete cascade,
  teacher_id uuid not null,
  monthly_goal numeric(10,2) check (monthly_goal is null or (monthly_goal > 0 and monthly_goal <= 1000000)),
  updated_at timestamptz not null default now(),
  primary key (school_id, teacher_id),
  foreign key (school_id, teacher_id) references public.teachers(school_id, id) on delete cascade
);
alter table public.teacher_goals enable row level security;
drop policy if exists "teacher reads own goal" on public.teacher_goals;
create policy "teacher reads own goal" on public.teacher_goals
  for select to authenticated using (public.is_assigned_teacher(teacher_id));
revoke all on public.teacher_goals from anon, authenticated;
grant select on public.teacher_goals to authenticated;

-- ================================================================ auxiliares internas
-- O professor logado (ou erro amigável).
create or replace function public.current_teacher_row()
returns public.teachers
language plpgsql stable security definer set search_path = ''
as $$
declare v public.teachers%rowtype;
begin
  if auth.uid() is null then raise exception 'Entre na sua conta.'; end if;
  select t.* into v from public.teachers t
  where t.user_id = auth.uid() and t.active and public.is_assigned_teacher(t.id)
  order by t.created_at limit 1;
  if not found then raise exception 'Esta conta ainda não está ligada a um professor da escola. Fale com a escola.'; end if;
  return v;
end;
$$;
revoke all on function public.current_teacher_row() from public, anon, authenticated;

-- "ter, 24/12 às 09:00 · Ana e mais 1 · Praia"
create or replace function public.lesson_brief(p_lesson uuid, p_at timestamptz default null)
returns text
language sql stable security definer set search_path = ''
as $$
  select (array['Dom','Seg','Ter','Qua','Qui','Sex','Sáb'])[extract(dow from coalesce(p_at, l.starts_at) at time zone 'America/Sao_Paulo')::integer + 1] || ', ' ||
         to_char(coalesce(p_at, l.starts_at) at time zone 'America/Sao_Paulo', 'DD/MM "às" HH24:MI') ||
         coalesce(' · ' || s.name, '') ||
         case when g.n > 1 then ' e mais ' || (g.n - 1) else '' end ||
         coalesce(' · ' || loc.location_name, '')
  from public.lessons l
  left join public.students s on s.school_id = l.school_id and s.id = l.student_id
  left join public.school_locations loc on loc.school_id = l.school_id and loc.id = l.location_id
  left join lateral (select count(*) as n from public.lesson_group_students x where x.lesson_id = l.id) g on true
  where l.id = p_lesson;
$$;
revoke all on function public.lesson_brief(uuid, timestamptz) from public, anon, authenticated;

-- Cria um aviso para o professor (só se ele usa o app e não foi ele mesmo quem fez a ação).
create or replace function public.notify_teacher(p_school uuid, p_teacher uuid, p_kind text, p_title text, p_body text, p_data jsonb default '{}'::jsonb)
returns void
language plpgsql security definer set search_path = ''
as $$
declare v_user uuid;
begin
  select t.user_id into v_user from public.teachers t where t.school_id = p_school and t.id = p_teacher and t.active;
  if v_user is null or v_user = auth.uid() then return; end if;
  insert into public.teacher_notifications (school_id, teacher_id, kind, title, body, data)
  values (p_school, p_teacher, p_kind, left(p_title, 120), left(p_body, 600), coalesce(p_data, '{}'::jsonb));
end;
$$;
revoke all on function public.notify_teacher(uuid, uuid, text, text, text, jsonb) from public, anon, authenticated;

-- ================================================================ gatilhos que criam avisos
create or replace function public.trg_lesson_notify()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  v_data jsonb := jsonb_build_object('lesson_id', new.id, 'starts_at', new.starts_at);
begin
  if tg_op = 'INSERT' then
    if new.status = 'scheduled' and new.starts_at > now() - interval '1 hour' then
      perform public.notify_teacher(new.school_id, new.teacher_id, 'lesson_new', 'Aula marcada', public.lesson_brief(new.id), v_data);
    end if;
    return null;
  end if;

  -- cancelada (agendada ou desfeita)
  if new.status = 'cancelled' and old.status is distinct from 'cancelled' then
    perform public.notify_teacher(new.school_id, old.teacher_id, 'lesson_cancelled', 'Aula cancelada', public.lesson_brief(new.id), v_data);
    return null;
  end if;
  if new.status <> 'scheduled' then return null; end if;

  -- trocou de professor
  if new.teacher_id is distinct from old.teacher_id then
    if old.status = 'scheduled' then
      perform public.notify_teacher(new.school_id, old.teacher_id, 'lesson_removed', 'Aula saiu da sua agenda', public.lesson_brief(new.id, old.starts_at), v_data);
    end if;
    perform public.notify_teacher(new.school_id, new.teacher_id, 'lesson_new', 'Aula marcada', public.lesson_brief(new.id), v_data);
    return null;
  end if;

  -- mudou de horário
  if old.status = 'scheduled' and new.starts_at is distinct from old.starts_at then
    perform public.notify_teacher(new.school_id, new.teacher_id, 'lesson_moved', 'Aula remarcada',
      'De ' || to_char(old.starts_at at time zone 'America/Sao_Paulo', 'DD/MM HH24:MI') || ' para ' || public.lesson_brief(new.id), v_data);
  end if;
  return null;
end;
$$;
revoke all on function public.trg_lesson_notify() from public, anon, authenticated;
drop trigger if exists trg_lesson_notify on public.lessons;
create trigger trg_lesson_notify after insert or update of status, starts_at, teacher_id on public.lessons
for each row execute function public.trg_lesson_notify();

-- Pagamento: um aviso por professor e por pagamento (o "pagar o mês" grava várias aulas de uma vez).
create or replace function public.trg_payout_notify()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare r record;
begin
  for r in
    select n.school_id, n.teacher_id, n.paid_at, sum(n.amount) as total, count(*) as lessons
    from new_payouts n where n.paid_at is not null
    group by n.school_id, n.teacher_id, n.paid_at
  loop
    perform public.notify_teacher(r.school_id, r.teacher_id, 'payment', 'Pagamento recebido',
      'A escola registrou ' || 'R$ ' || replace(replace(replace(to_char(r.total, 'FM999G999G990D00'), ',', '#'), '.', ','), '#', '.') ||
      ' por ' || r.lessons || case when r.lessons = 1 then ' aula.' else ' aulas.' end,
      jsonb_build_object('amount', r.total, 'lessons', r.lessons, 'paid_at', r.paid_at));
  end loop;
  return null;
end;
$$;
revoke all on function public.trg_payout_notify() from public, anon, authenticated;
drop trigger if exists trg_payout_notify on public.lesson_payouts;
create trigger trg_payout_notify after insert on public.lesson_payouts
referencing new table as new_payouts for each statement execute function public.trg_payout_notify();

create or replace function public.trg_booking_request_notify()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  if new.status = 'pending' and new.teacher_id is not null then
    perform public.notify_teacher(new.school_id, new.teacher_id, 'request', 'Pedido de aula',
      coalesce((select s.name from public.students s where s.school_id = new.school_id and s.id = new.student_id), 'Um aluno') ||
      ' pediu aula ' || (array['dom','seg','ter','qua','qui','sex','sáb'])[extract(dow from new.starts_at at time zone 'America/Sao_Paulo')::integer + 1] || ', ' ||
      to_char(new.starts_at at time zone 'America/Sao_Paulo', 'DD/MM "às" HH24:MI') || '. Abra o app para responder.',
      jsonb_build_object('request_id', new.id, 'starts_at', new.starts_at));
  end if;
  return null;
end;
$$;
revoke all on function public.trg_booking_request_notify() from public, anon, authenticated;
drop trigger if exists trg_booking_request_notify on public.booking_requests;
create trigger trg_booking_request_notify after insert on public.booking_requests
for each row execute function public.trg_booking_request_notify();

-- Lembrete das aulas de amanhã (rodado às 20h pelo pg_cron). Um por professor e por dia.
create or replace function public.enqueue_teacher_reminders()
returns integer
language plpgsql security definer set search_path = ''
as $$
declare
  v_tomorrow date := (now() at time zone 'America/Sao_Paulo')::date + 1;
  v_start timestamptz := v_tomorrow::timestamp at time zone 'America/Sao_Paulo';
  v_end timestamptz := (v_tomorrow + 1)::timestamp at time zone 'America/Sao_Paulo';
  v_count integer := 0;
  r record;
begin
  for r in
    select t.school_id, t.id as teacher_id, count(*) as n,
           string_agg(to_char(l.starts_at at time zone 'America/Sao_Paulo', 'HH24:MI') || coalesce(' ' || s.name, ''), ', ' order by l.starts_at) as list
    from public.teachers t
    join public.lessons l on l.school_id = t.school_id and l.teacher_id = t.id and l.status = 'scheduled'
                         and l.starts_at >= v_start and l.starts_at < v_end
    left join public.students s on s.school_id = l.school_id and s.id = l.student_id
    where t.active and t.user_id is not null
      and not exists (select 1 from public.teacher_notifications x where x.teacher_id = t.id and x.kind = 'reminder' and x.data ->> 'date' = v_tomorrow::text)
    group by t.school_id, t.id
  loop
    insert into public.teacher_notifications (school_id, teacher_id, kind, title, body, data)
    values (r.school_id, r.teacher_id, 'reminder',
            'Amanhã: ' || r.n || case when r.n = 1 then ' aula' else ' aulas' end,
            left(r.list, 600), jsonb_build_object('date', v_tomorrow));
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke all on function public.enqueue_teacher_reminders() from public, anon, authenticated;

-- Chama a função que envia para o celular (sem esperar resposta). Sem pg_net ou sem endereço, só não envia.
create or replace function public.kick_teacher_push()
returns void
language plpgsql security definer set search_path = ''
as $$
declare v_url text;
begin
  select c.value into v_url from public.kwmt_config c where c.key = 'push_function_url';
  if v_url is null or v_url !~ '^https://' then return; end if;
  if not exists (select 1 from pg_catalog.pg_extension where extname = 'pg_net') then return; end if;
  execute 'select net.http_post(url := $1, body := ''{}''::jsonb, headers := ''{"Content-Type":"application/json"}''::jsonb)' using v_url;
exception when others then
  raise warning 'kwmt: não foi possível chamar o envio de notificações: %', sqlerrm;
end;
$$;
revoke all on function public.kick_teacher_push() from public, anon, authenticated;

create or replace function public.trg_teacher_notification_push()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  perform public.kick_teacher_push();
  return null;
end;
$$;
revoke all on function public.trg_teacher_notification_push() from public, anon, authenticated;
drop trigger if exists trg_teacher_notification_push on public.teacher_notifications;
create trigger trg_teacher_notification_push after insert on public.teacher_notifications
for each statement execute function public.trg_teacher_notification_push();

-- ================================================================ funções do professor
create or replace function public.list_my_notifications(p_limit integer default 60)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v public.teachers%rowtype := public.current_teacher_row();
begin
  return jsonb_build_object(
    'unread', (select count(*) from public.teacher_notifications n where n.teacher_id = v.id and n.read_at is null),
    'items', coalesce((select jsonb_agg(jsonb_build_object('id', n.id, 'kind', n.kind, 'title', n.title, 'body', n.body, 'data', n.data,
                                                          'created_at', n.created_at, 'read', n.read_at is not null) order by n.created_at desc)
                       from (select * from public.teacher_notifications n where n.teacher_id = v.id
                             order by n.created_at desc limit least(greatest(coalesce(p_limit, 60), 1), 200)) n), '[]'::jsonb));
end;
$$;

create or replace function public.mark_my_notifications_read(p_ids uuid[] default null)
returns integer
language plpgsql security definer set search_path = ''
as $$
declare v public.teachers%rowtype := public.current_teacher_row(); n integer;
begin
  update public.teacher_notifications set read_at = now()
  where teacher_id = v.id and read_at is null and (p_ids is null or id = any(p_ids));
  get diagnostics n = row_count;
  return n;
end;
$$;

create or replace function public.save_push_subscription(p_endpoint text, p_p256dh text, p_auth text, p_user_agent text default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  if auth.uid() is null then raise exception 'Entre na sua conta.'; end if;
  if coalesce(p_endpoint, '') !~ '^https://' or char_length(p_endpoint) > 1000 then raise exception 'Inscrição de notificação inválida.'; end if;
  if char_length(coalesce(p_p256dh, '')) not between 20 and 200 or char_length(coalesce(p_auth, '')) not between 8 and 100 then
    raise exception 'Inscrição de notificação inválida.';
  end if;
  insert into public.push_subscriptions (user_id, endpoint, p256dh, auth_key, user_agent)
  values (auth.uid(), p_endpoint, p_p256dh, p_auth, left(p_user_agent, 300))
  on conflict (endpoint) do update set user_id = auth.uid(), p256dh = excluded.p256dh, auth_key = excluded.auth_key,
    user_agent = excluded.user_agent, created_at = now();
  return jsonb_build_object('ok', true, 'devices', (select count(*) from public.push_subscriptions s where s.user_id = auth.uid()));
end;
$$;

create or replace function public.delete_push_subscription(p_endpoint text)
returns boolean
language plpgsql security definer set search_path = ''
as $$
begin
  if auth.uid() is null then raise exception 'Entre na sua conta.'; end if;
  delete from public.push_subscriptions where user_id = auth.uid() and endpoint = p_endpoint;
  return found;
end;
$$;

create or replace function public.set_my_goal(p_amount numeric)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v public.teachers%rowtype := public.current_teacher_row();
begin
  if p_amount is not null and (p_amount <= 0 or p_amount > 1000000) then raise exception 'Escreva uma meta entre R$ 1 e R$ 1.000.000.'; end if;
  insert into public.teacher_goals (school_id, teacher_id, monthly_goal, updated_at)
  values (v.school_id, v.id, round(p_amount, 2), now())
  on conflict (school_id, teacher_id) do update set monthly_goal = excluded.monthly_goal, updated_at = now();
  return jsonb_build_object('monthly_goal', round(p_amount, 2));
end;
$$;

-- Financeiro do professor no ano: ganhos e recebimentos mês a mês, extrato e meta.
create or replace function public.get_teacher_finance(p_year integer default null)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v public.teachers%rowtype := public.current_teacher_row();
  v_now date := (now() at time zone 'America/Sao_Paulo')::date;
  v_year integer := coalesce(p_year, date_part('year', v_now)::integer);
  v_start timestamptz := make_date(v_year, 1, 1)::timestamp at time zone 'America/Sao_Paulo';
  v_end timestamptz := make_date(v_year + 1, 1, 1)::timestamp at time zone 'America/Sao_Paulo';
  v_months jsonb;
begin
  if v_year < 2000 or v_year > 2100 then raise exception 'Ano inválido.'; end if;

  select jsonb_agg(jsonb_build_object(
      'month', m,
      'earned', coalesce((select sum(f.teacher_payout_amount) from public.lessons l
                          join public.lesson_financial_records f on f.school_id = l.school_id and f.lesson_id = l.id
                          where l.school_id = v.school_id and l.teacher_id = v.id and l.status = 'completed'
                            and date_part('month', l.starts_at at time zone 'America/Sao_Paulo') = m
                            and l.starts_at >= v_start and l.starts_at < v_end), 0),
      'lessons', (select count(*) from public.lessons l
                  where l.school_id = v.school_id and l.teacher_id = v.id and l.status = 'completed'
                    and date_part('month', l.starts_at at time zone 'America/Sao_Paulo') = m
                    and l.starts_at >= v_start and l.starts_at < v_end),
      'paid', coalesce((select sum(p.amount) from public.lesson_payouts p
                        where p.school_id = v.school_id and p.teacher_id = v.id and p.paid_at is not null
                          and date_part('month', p.paid_at at time zone 'America/Sao_Paulo') = m
                          and p.paid_at >= v_start and p.paid_at < v_end), 0),
      'expected', coalesce((select sum(coalesce(public.teacher_lesson_payout_estimate(l.id), 0)) from public.lessons l
                            where l.school_id = v.school_id and l.teacher_id = v.id and l.status = 'scheduled'
                              and date_part('month', l.starts_at at time zone 'America/Sao_Paulo') = m
                              and l.starts_at >= v_start and l.starts_at < v_end), 0))
    order by m) into v_months
  from generate_series(1, 12) m;

  return jsonb_build_object(
    'teacher', jsonb_build_object('id', v.id, 'name', v.name),
    'year', v_year,
    'current_month', case when date_part('year', v_now) = v_year then date_part('month', v_now)::integer end,
    'months', v_months,
    'to_receive', coalesce((select sum(f.teacher_payout_amount) from public.lessons l
                            join public.lesson_financial_records f on f.school_id = l.school_id and f.lesson_id = l.id
                            where l.school_id = v.school_id and l.teacher_id = v.id and l.status = 'completed'
                              and not exists (select 1 from public.lesson_payouts p where p.school_id = l.school_id and p.lesson_id = l.id)), 0),
    'goal', (select g.monthly_goal from public.teacher_goals g where g.school_id = v.school_id and g.teacher_id = v.id),
    'avg_per_lesson', (select round(avg(f.teacher_payout_amount), 2) from public.lessons l
                       join public.lesson_financial_records f on f.school_id = l.school_id and f.lesson_id = l.id
                       where l.school_id = v.school_id and l.teacher_id = v.id and l.status = 'completed'
                         and l.starts_at >= now() - interval '120 days'),
    'years', coalesce((select jsonb_agg(y order by y desc) from (
                select distinct date_part('year', l.starts_at at time zone 'America/Sao_Paulo')::integer as y
                from public.lessons l where l.school_id = v.school_id and l.teacher_id = v.id
                union select date_part('year', v_now)::integer) yy), '[]'::jsonb),
    'payments', coalesce((
      select jsonb_agg(jsonb_build_object('paid_at', x.paid_at, 'amount', x.total, 'lessons', x.n, 'items', x.items) order by x.paid_at desc)
      from (
        select p.paid_at, sum(p.amount) as total, count(*) as n,
               jsonb_agg(jsonb_build_object('starts_at', l.starts_at, 'amount', p.amount,
                         'student', (select s.name from public.students s where s.school_id = l.school_id and s.id = l.student_id))
                         order by l.starts_at) as items
        from public.lesson_payouts p
        join public.lessons l on l.school_id = p.school_id and l.id = p.lesson_id
        where p.school_id = v.school_id and p.teacher_id = v.id and p.paid_at is not null
          and p.paid_at >= v_start and p.paid_at < v_end
        group by p.paid_at) x), '[]'::jsonb)
  );
end;
$$;

revoke all on function public.list_my_notifications(integer) from public, anon;
revoke all on function public.mark_my_notifications_read(uuid[]) from public, anon;
revoke all on function public.save_push_subscription(text, text, text, text) from public, anon;
revoke all on function public.delete_push_subscription(text) from public, anon;
revoke all on function public.set_my_goal(numeric) from public, anon;
revoke all on function public.get_teacher_finance(integer) from public, anon;
grant execute on function public.list_my_notifications(integer) to authenticated;
grant execute on function public.mark_my_notifications_read(uuid[]) to authenticated;
grant execute on function public.save_push_subscription(text, text, text, text) to authenticated;
grant execute on function public.delete_push_subscription(text) to authenticated;
grant execute on function public.set_my_goal(numeric) to authenticated;
grant execute on function public.get_teacher_finance(integer) to authenticated;

-- ================================================================ funções usadas só pela função de envio (service_role)
-- Pega os avisos ainda não enviados e já marca como enviados (dois envios ao mesmo tempo não repetem).
create or replace function public.push_take_pending(p_limit integer default 200)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v jsonb;
begin
  with picked as (
    select n.id from public.teacher_notifications n
    where n.push_sent_at is null and n.created_at > now() - interval '1 day'
    order by n.created_at
    limit least(greatest(coalesce(p_limit, 200), 1), 500)
    for update skip locked
  ), upd as (
    update public.teacher_notifications n set push_sent_at = now()
    from picked where n.id = picked.id
    returning n.id, n.teacher_id, n.school_id, n.kind, n.title, n.body, n.data, n.created_at
  )
  select coalesce(jsonb_agg(jsonb_build_object('id', u.id, 'user_id', t.user_id, 'kind', u.kind, 'title', u.title, 'body', u.body,
                                               'data', u.data, 'created_at', u.created_at) order by u.created_at), '[]'::jsonb)
    into v
  from upd u join public.teachers t on t.school_id = u.school_id and t.id = u.teacher_id
  where t.user_id is not null;
  return v;
end;
$$;

create or replace function public.push_targets(p_user_ids uuid[])
returns jsonb
language sql stable security definer set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('user_id', s.user_id, 'endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth_key)), '[]'::jsonb)
  from public.push_subscriptions s where s.user_id = any(p_user_ids);
$$;

create or replace function public.push_result(p_ok text[], p_gone text[])
returns void
language sql security definer set search_path = ''
as $$
  update public.push_subscriptions set last_ok_at = now() where endpoint = any(coalesce(p_ok, '{}'));
  delete from public.push_subscriptions where endpoint = any(coalesce(p_gone, '{}'));
$$;

-- Chaves do envio: guardadas uma vez; se duas chamadas tentarem criar ao mesmo tempo, vale a primeira.
create or replace function public.push_vapid_keys(p_public text default null, p_private jsonb default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
begin
  if p_public is not null and p_private is not null then
    insert into public.push_vapid (id, public_key, private_jwk) values (1, p_public, p_private) on conflict (id) do nothing;
  end if;
  return (select jsonb_build_object('public_key', v.public_key, 'private_jwk', v.private_jwk) from public.push_vapid v where v.id = 1);
end;
$$;

revoke all on function public.push_take_pending(integer) from public, anon, authenticated;
revoke all on function public.push_targets(uuid[]) from public, anon, authenticated;
revoke all on function public.push_result(text[], text[]) from public, anon, authenticated;
revoke all on function public.push_vapid_keys(text, jsonb) from public, anon, authenticated;
grant execute on function public.push_take_pending(integer) to service_role;
grant execute on function public.push_targets(uuid[]) to service_role;
grant execute on function public.push_result(text[], text[]) to service_role;
grant execute on function public.push_vapid_keys(text, jsonb) to service_role;

-- ================================================================ envio automático (só onde as extensões existem)
do $kwmt$
begin
  begin
    create extension if not exists pg_net;
  exception when others then raise notice 'pg_net indisponível: %', sqlerrm;
  end;
  begin
    create extension if not exists pg_cron;
  exception when others then raise notice 'pg_cron indisponível: %', sqlerrm;
  end;
  if exists (select 1 from pg_catalog.pg_extension where extname = 'pg_cron') then
    -- 23:00 UTC = 20:00 em São Paulo
    execute $c$select cron.schedule('kwmt-teacher-reminders', '0 23 * * *', 'select public.enqueue_teacher_reminders()')$c$;
    -- de 10 em 10 minutos, tenta de novo o que não foi enviado
    execute $c$select cron.schedule('kwmt-teacher-push-retry', '*/10 * * * *',
      'select public.kick_teacher_push() where exists (select 1 from public.teacher_notifications where push_sent_at is null and created_at > now() - interval ''1 day'')')$c$;
  end if;
end;
$kwmt$;
