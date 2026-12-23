-- KWMT · 036 — Agendamento pelo site: escolher o professor.
-- 1) public_booking_page(): passa a trazer os professores marcados para aparecer na página
--    (foto, idade, há quanto tempo surfa, função, modalidades, texto). Só idade, nunca a data de nascimento.
-- 2) public_booking_slots(): novo parâmetro opcional p_teacher_id: só os horários livres daquele professor.
-- 3) create_public_booking(): guarda o professor escolhido (teacher_id, coluna que já existe) e confere
--    se ele está livre. A escola continua confirmando o pagamento e pode trocar o professor.
-- 4) public_booking_status(): mostra o professor também enquanto aguarda o Pix.
-- Sem "qualquer professor" escolhido, tudo funciona como antes. Sem CASCADE. Não apaga dados.

create or replace function public.booking_teacher_listed(p_school uuid, p_teacher uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.teachers t
                 join public.teacher_profiles tp on tp.school_id = t.school_id and tp.teacher_id = t.id
                 where t.school_id = p_school and t.id = p_teacher and t.active and tp.show_on_site)
$$;
revoke all on function public.booking_teacher_listed(uuid, uuid) from public, anon, authenticated;

-- professor livre: sem aula marcada e sem reserva aguardando Pix com ele no mesmo horário
create or replace function public.booking_teacher_free(p_school uuid, p_teacher uuid, p_start timestamptz, p_end timestamptz, p_ignore_booking uuid default null)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.teachers t where t.school_id = p_school and t.id = p_teacher and t.active)
     and not exists (select 1 from public.lessons l
                     where l.teacher_id = p_teacher and l.status = 'scheduled'
                       and tstzrange(l.starts_at, l.ends_at, '[)') && tstzrange(p_start, p_end, '[)'))
     and not exists (select 1 from public.public_bookings b
                     where b.school_id = p_school and b.teacher_id = p_teacher
                       and b.status = 'awaiting_payment' and b.expires_at > now()
                       and b.id is distinct from p_ignore_booking
                       and tstzrange(b.starts_at, b.ends_at, '[)') && tstzrange(p_start, p_end, '[)'))
$$;
revoke all on function public.booking_teacher_free(uuid, uuid, timestamptz, timestamptz, uuid) from public, anon, authenticated;

-- horários: com professor escolhido, só os dele (a assinatura muda: a antiga de 3 parâmetros sai)
drop function if exists public.public_booking_slots(text, date, uuid);
create or replace function public.public_booking_slots(p_slug text, p_date date, p_lesson_type_id uuid, p_teacher_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  c public.school_booking_settings%rowtype := public.booking_school_by_slug(p_slug);
  v_duration integer;
begin
  select lt.duration_minutes into v_duration from public.lesson_types lt
  where lt.id = p_lesson_type_id and lt.school_id = c.school_id and lt.kind = 'avulsa' and lt.active = true;
  if v_duration is null then raise exception 'Escolha adulto ou criança.'; end if;
  if p_teacher_id is not null and not public.booking_teacher_listed(c.school_id, p_teacher_id) then
    raise exception 'Este professor não está disponível para agendamento. Escolha outro.';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('starts_at', s.starts_at,
                                        'label', to_char(s.starts_at at time zone 'America/Sao_Paulo', 'HH24:MI'))
                     order by s.starts_at)
    from public.booking_day_slots(c.school_id, p_date, v_duration) s
    where p_teacher_id is null or public.booking_teacher_free(c.school_id, p_teacher_id, s.starts_at, s.ends_at)), '[]'::jsonb);
end;
$$;
revoke all on function public.public_booking_slots(text, date, uuid, uuid) from public;
grant execute on function public.public_booking_slots(text, date, uuid, uuid) to anon, authenticated;

create or replace function public.public_booking_page(p_slug text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  c public.school_booking_settings%rowtype := public.booking_school_by_slug(p_slug);
  v_school public.schools%rowtype;
begin
  select * into v_school from public.schools s where s.id = c.school_id;
  return jsonb_build_object(
    'slug', c.slug,
    'school', coalesce(nullif(v_school.brand_name, ''), v_school.name),
    'logo_url', v_school.logo_url,
    'region', coalesce(c.region_label, nullif(concat_ws(' · ', v_school.city, v_school.state), '')),
    'open_time', to_char(c.open_time, 'HH24:MI'), 'close_time', to_char(c.close_time, 'HH24:MI'),
    'weekdays', to_jsonb(c.weekdays),
    'max_days_ahead', c.max_days_ahead, 'min_notice_hours', c.min_notice_hours, 'hold_hours', c.hold_hours,
    'has_whatsapp', c.whatsapp is not null,
    'policy', coalesce(c.policy_text, public.booking_default_policy()),
    'prices', coalesce((
      select jsonb_agg(jsonb_build_object('lesson_type_id', lt.id, 'audience', lt.audience,
                                          'price', lt.price, 'duration_minutes', lt.duration_minutes)
                       order by case lt.audience when 'adulto' then 1 else 2 end)
      from public.lesson_types lt
      where lt.school_id = c.school_id and lt.kind = 'avulsa' and lt.active = true and lt.price > 0), '[]'::jsonb),
    -- professores para escolher: só os ativos marcados para aparecer na página
    'teachers', coalesce((
      select jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
          'id', t.id, 'name', t.name, 'role', tp.role, 'photo', tp.photo,
          'age', case when tp.birth_date is not null then date_part('year', age((now() at time zone 'America/Sao_Paulo')::date, tp.birth_date))::integer end,
          'surf_years', case when tp.surfing_since is not null then greatest(0, date_part('year', now() at time zone 'America/Sao_Paulo')::integer - tp.surfing_since) end,
          'bio', tp.bio, 'specialties', tp.specialties, 'instagram', tp.instagram))
        order by tp.sort_order, lower(t.name))
      from public.teacher_profiles tp
      join public.teachers t on t.school_id = tp.school_id and t.id = tp.teacher_id
      where tp.school_id = c.school_id and tp.show_on_site and t.active), '[]'::jsonb));
end;
$function$;

create or replace function public.create_public_booking(p_slug text, p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
  v_teacher uuid := nullif(p ->> 'teacher_id', '')::uuid;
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

  if v_teacher is not null then
    if not public.booking_teacher_listed(c.school_id, v_teacher) then
      raise exception 'Este professor não está disponível para agendamento. Escolha outro.';
    end if;
    if not public.booking_teacher_free(c.school_id, v_teacher, v_start, v_end) then
      raise exception 'Esse horário não está mais disponível com este professor. Escolha outro.';
    end if;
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
                                      for_whom, student_name, contact_name, phone, email, profile, price, teacher_id)
  values (c.school_id, encode(extensions.digest(v_code, 'sha256'), 'hex'), v_type.id, v_start, v_end, v_expires,
          v_for, v_name, case when v_for = 'other' then v_contact end, v_phone, v_email,
          jsonb_build_object('level', v_level, 'weight_kg', v_weight, 'height_cm', v_height,
                             'has_board', v_board, 'audience', v_type.audience,
                             'privacy_consent_at', now(), 'policy_consent_at', now()),
          v_type.price, v_teacher)
  returning id into v_id;

  return jsonb_build_object('code', v_code) || public.public_booking_status(v_code);
end;
$function$;

create or replace function public.public_booking_status(p_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  b public.public_bookings%rowtype;
  c public.school_booking_settings%rowtype;
  v_school text;
  v_teacher text;
  v_state text;
begin
  select * into b from public.public_bookings x
  where x.token_hash = encode(extensions.digest(upper(regexp_replace(coalesce(p_code, ''), '[^0-9A-Fa-f]', '', 'g')), 'sha256'), 'hex');
  if not found then raise exception 'Agendamento não encontrado. Confira o link.'; end if;
  select * into c from public.school_booking_settings s where s.school_id = b.school_id;
  select coalesce(nullif(s.brand_name, ''), s.name) into v_school from public.schools s where s.id = b.school_id;
  select t.name into v_teacher from public.teachers t where t.id = b.teacher_id;
  v_state := public.public_booking_state(b.status, b.expires_at);
  return jsonb_build_object(
    'status', v_state, 'school', v_school, 'slug', c.slug,
    'starts_at', b.starts_at, 'ends_at', b.ends_at,
    'date_label', to_char(b.starts_at at time zone 'America/Sao_Paulo', 'DD/MM'),
    'time_label', to_char(b.starts_at at time zone 'America/Sao_Paulo', 'HH24:MI'),
    'student_name', b.student_name, 'audience', b.profile ->> 'audience', 'price', b.price,
    'expires_at', b.expires_at, 'teacher', case when v_state in ('confirmed', 'awaiting_payment') then v_teacher end,
    'pix', case when v_state = 'awaiting_payment' then public.booking_school_pix(b.school_id) end,
    'whatsapp', case when v_state in ('awaiting_payment', 'confirmed') then c.whatsapp end,
    'policy', coalesce(c.policy_text, public.booking_default_policy()));
end;
$function$;
