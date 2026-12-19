-- =====================================================================
-- KWMT · 020 · Privacidade (LGPD) no agendamento online
-- ---------------------------------------------------------------------
-- * create_public_booking passa a exigir o aceite da política de
--   privacidade (o app manda privacy_ok) e guarda a data do aceite na
--   ficha da reserva.
-- * Dados mínimos: reservas canceladas ou que perderam o prazo têm os
--   dados pessoais apagados 30 dias depois do horário (nome, WhatsApp,
--   e-mail e ficha). Roda sozinho a cada nova reserva da escola e pode
--   ser chamado pelo dono.
-- * public_privacy_info(slug): nome e WhatsApp da escola para a página
--   de política de privacidade (sem login).
-- Não altera reservas confirmadas. Sem CASCADE.
-- =====================================================================

create or replace function public.purge_old_public_bookings(p_school uuid)
returns integer
language plpgsql security definer set search_path = ''
as $$
declare v_count integer;
begin
  update public.public_bookings b
  set student_name = 'Dados removidos', contact_name = null, phone = '550000000000', email = null,
      profile = jsonb_build_object('anonymized_at', now(), 'audience', b.profile ->> 'audience')
  where b.school_id = p_school
    and b.starts_at < now() - interval '30 days'
    and (b.status = 'cancelled' or (b.status = 'awaiting_payment' and b.expires_at <= now()))
    and not (b.profile ? 'anonymized_at');
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

create or replace function public.public_privacy_info(p_slug text)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  c public.school_booking_settings%rowtype;
  v_name text;
begin
  select * into c from public.school_booking_settings b where b.slug = lower(trim(coalesce(p_slug, '')));
  if not found then raise exception 'Escola não encontrada.'; end if;
  select coalesce(nullif(s.brand_name, ''), s.name) into v_name from public.schools s where s.id = c.school_id;
  return jsonb_build_object('school', v_name, 'whatsapp', c.whatsapp, 'slug', c.slug);
end;
$$;

create or replace function public.create_public_booking(p_slug text, p jsonb)
returns jsonb
language plpgsql volatile security definer set search_path = ''
as $$
declare
  c public.school_booking_settings%rowtype := public.booking_school_by_slug(p_slug);
  v_type public.lesson_types%rowtype;
  v_start timestamptz;
  v_end timestamptz;
  v_for text := coalesce(p ->> 'for_whom', 'self');
  v_name text := regexp_replace(trim(coalesce(p ->> 'student_name', '')), '\s+', ' ', 'g');
  v_contact text := nullif(regexp_replace(trim(coalesce(p ->> 'contact_name', '')), '\s+', ' ', 'g'), '');
  v_phone text;
  v_email text := nullif(lower(trim(coalesce(p ->> 'email', ''))), '');
  v_level text := p ->> 'level';
  v_weight numeric := nullif(p ->> 'weight_kg', '')::numeric;
  v_height numeric := nullif(p ->> 'height_cm', '')::numeric;
  v_board boolean := coalesce((p ->> 'has_board')::boolean, false);
  v_code text;
  v_id uuid;
  v_expires timestamptz;
begin
  if jsonb_typeof(p) <> 'object' then raise exception 'Dados do agendamento inválidos.'; end if;
  if coalesce((p ->> 'privacy_ok')::boolean, false) is not true then
    raise exception 'Para agendar, aceite a política de privacidade.';
  end if;
  -- uma reserva por vez por escola: evita dois alunos no mesmo último horário
  perform pg_advisory_xact_lock(hashtextextended('kwmt_booking:' || c.school_id::text, 0));

  select * into v_type from public.lesson_types lt
  where lt.id = nullif(p ->> 'lesson_type_id', '')::uuid and lt.school_id = c.school_id
    and lt.kind = 'avulsa' and lt.active = true and lt.price > 0;
  if not found then raise exception 'Escolha adulto ou criança.'; end if;

  if v_for not in ('self', 'other') then raise exception 'Diga para quem é a aula.'; end if;
  if length(v_name) < 2 or length(v_name) > 80 then raise exception 'Informe o nome de quem vai para a água.'; end if;
  if v_for = 'other' and (v_contact is null or length(v_contact) > 80) then raise exception 'Informe o seu nome (responsável pelo agendamento).'; end if;
  if v_level is null or v_level not in ('nunca', 'poucas', 'em_pe', 'sozinho') then raise exception 'Conte a experiência no surf.'; end if;
  if v_weight is null or v_weight < 10 or v_weight > 200 then raise exception 'Informe o peso em kg (entre 10 e 200).'; end if;
  if v_height is null or v_height < 80 or v_height > 230 then raise exception 'Informe a altura em cm (entre 80 e 230).'; end if;
  if v_email is not null and (length(v_email) > 120 or v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$') then raise exception 'E-mail inválido.'; end if;
  v_phone := public.normalize_student_phone(p ->> 'phone');
  if v_phone is null then raise exception 'Informe um WhatsApp para a escola falar com você.'; end if;

  begin
    v_start := (p ->> 'starts_at')::timestamptz;
  exception when others then raise exception 'Escolha um horário.';
  end;
  if v_start is null then raise exception 'Escolha um horário.'; end if;
  v_end := v_start + make_interval(mins => v_type.duration_minutes);
  if not exists (select 1 from public.booking_day_slots(c.school_id, (v_start at time zone 'America/Sao_Paulo')::date, v_type.duration_minutes) s
                 where s.starts_at = v_start) then
    raise exception 'Esse horário não está mais disponível. Escolha outro.';
  end if;

  if (select count(*) from public.public_bookings b
      where b.school_id = c.school_id and b.phone = v_phone
        and b.status = 'awaiting_payment' and b.expires_at > now()) >= 2 then
    raise exception 'Este WhatsApp já tem 2 agendamentos aguardando pagamento. Pague ou fale com a escola antes de marcar outro.';
  end if;
  if (select count(*) from public.public_bookings b
      where b.school_id = c.school_id and b.status = 'awaiting_payment' and b.expires_at > now()) >= 40 then
    raise exception 'A escola está com muitos agendamentos aguardando. Fale com a escola pelo WhatsApp.';
  end if;

  perform public.purge_old_public_bookings(c.school_id);

  v_code := upper(encode(extensions.gen_random_bytes(6), 'hex'));
  v_expires := least(now() + make_interval(hours => c.hold_hours), v_start);

  insert into public.public_bookings (school_id, token_hash, lesson_type_id, starts_at, ends_at, expires_at,
                                      for_whom, student_name, contact_name, phone, email, profile, price)
  values (c.school_id, encode(extensions.digest(v_code, 'sha256'), 'hex'), v_type.id, v_start, v_end, v_expires,
          v_for, v_name, case when v_for = 'other' then v_contact end, v_phone, v_email,
          jsonb_build_object('level', v_level, 'weight_kg', v_weight, 'height_cm', v_height,
                             'has_board', v_board, 'audience', v_type.audience,
                             'privacy_consent_at', now(), 'policy_consent_at', now()),
          v_type.price)
  returning id into v_id;

  return jsonb_build_object('code', v_code) || public.public_booking_status(v_code);
end;
$$;


revoke all on function public.purge_old_public_bookings(uuid) from public, anon, authenticated;
revoke all on function public.public_privacy_info(text) from public;
grant execute on function public.public_privacy_info(text) to anon, authenticated;
