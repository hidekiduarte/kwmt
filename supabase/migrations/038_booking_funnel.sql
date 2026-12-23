-- KWMT · 038 — Caminho do aluno até o pagamento (funil do agendamento online).
-- Conta, por dia, quantas visitas passam por cada etapa: viu a página da escola, clicou em "Agendar aula",
-- abriu o agendamento, começou, chegou na escolha do horário e chegou nos dados.
-- Reservas feitas e pagas vêm da própria tabela de reservas (public_bookings).
-- Privacidade: nada pessoal. A visita é um número sorteado no navegador (dura só enquanto a aba está aberta);
-- sem nome, telefone, e-mail ou IP. Eventos com mais de 400 dias são apagados.
-- Proteção contra abuso: etapa e número de visita validados, uma linha por visita/etapa/dia,
-- e no máximo 5.000 registros por escola por dia.
-- Sem CASCADE em comandos. Não apaga dados existentes.

create table if not exists public.booking_funnel_events (
  school_id uuid not null references public.schools(id) on delete cascade,
  day date not null,
  step text not null check (step in ('landing_view', 'landing_book_click', 'booking_view', 'booking_start', 'booking_time', 'booking_details')),
  visit text not null check (visit ~ '^[a-z0-9]{8,40}$'),
  created_at timestamptz not null default now(),
  primary key (school_id, day, step, visit)
);
alter table public.booking_funnel_events enable row level security;
revoke all on public.booking_funnel_events from anon, authenticated;

-- Registrar uma etapa. Nunca dá erro para o visitante: dado inválido é só ignorado.
create or replace function public.track_booking_event(p_slug text, p_step text, p_visit text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid;
  v_day date := (now() at time zone 'America/Sao_Paulo')::date;
  v_visit text := lower(coalesce(p_visit, ''));
begin
  if p_step is null or p_step not in ('landing_view', 'landing_book_click', 'booking_view', 'booking_start', 'booking_time', 'booking_details') then return; end if;
  if v_visit !~ '^[a-z0-9]{8,40}$' then return; end if;
  select s.school_id into v_school from public.school_booking_settings s
  where s.slug = lower(trim(coalesce(p_slug, ''))) and s.enabled;
  if v_school is null then return; end if;
  if (select count(*) from public.booking_funnel_events e where e.school_id = v_school and e.day = v_day) >= 5000 then return; end if;

  insert into public.booking_funnel_events (school_id, day, step, visit)
  values (v_school, v_day, p_step, v_visit)
  on conflict do nothing;

  -- limpeza de vez em quando: guarda só os últimos 400 dias
  if random() < 0.01 then
    delete from public.booking_funnel_events e where e.school_id = v_school and e.day < v_day - 400;
  end if;
end;
$$;
revoke all on function public.track_booking_event(text, text, text) from public;
grant execute on function public.track_booking_event(text, text, text) to anon, authenticated;

-- Painel do dono: etapas dos últimos N dias (7 a 365).
create or replace function public.get_booking_funnel(p_days integer default 30)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_days integer := least(greatest(coalesce(p_days, 30), 7), 365);
  v_today date := (now() at time zone 'America/Sao_Paulo')::date;
  v_from date := v_today - (least(greatest(coalesce(p_days, 30), 7), 365) - 1);
  v_from_ts timestamptz := (v_from::timestamp at time zone 'America/Sao_Paulo');
begin
  return jsonb_build_object(
    'days', v_days, 'from', v_from, 'to', v_today,
    'booking_enabled', exists (select 1 from public.school_booking_settings s where s.school_id = v_school and s.enabled),
    'slug', (select s.slug from public.school_booking_settings s where s.school_id = v_school),
    'steps', jsonb_build_object(
      'landing_view', (select count(distinct visit) from public.booking_funnel_events e where e.school_id = v_school and e.day >= v_from and e.step = 'landing_view'),
      'landing_book_click', (select count(distinct visit) from public.booking_funnel_events e where e.school_id = v_school and e.day >= v_from and e.step = 'landing_book_click'),
      'booking_view', (select count(distinct visit) from public.booking_funnel_events e where e.school_id = v_school and e.day >= v_from and e.step = 'booking_view'),
      'booking_start', (select count(distinct visit) from public.booking_funnel_events e where e.school_id = v_school and e.day >= v_from and e.step = 'booking_start'),
      'booking_time', (select count(distinct visit) from public.booking_funnel_events e where e.school_id = v_school and e.day >= v_from and e.step = 'booking_time'),
      'booking_details', (select count(distinct visit) from public.booking_funnel_events e where e.school_id = v_school and e.day >= v_from and e.step = 'booking_details'),
      'created', (select count(*) from public.public_bookings b where b.school_id = v_school and b.created_at >= v_from_ts),
      'paid', (select count(*) from public.public_bookings b where b.school_id = v_school and b.created_at >= v_from_ts and b.status = 'confirmed')),
    'revenue', (select coalesce(sum(b.price), 0) from public.public_bookings b where b.school_id = v_school and b.created_at >= v_from_ts and b.status = 'confirmed'));
end;
$$;
revoke all on function public.get_booking_funnel(integer) from public, anon;
grant execute on function public.get_booking_funnel(integer) to authenticated;
