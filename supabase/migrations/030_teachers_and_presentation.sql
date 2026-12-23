-- KWMT · 030 — Aba "Professores" (perfil de cada professor) e apresentação completa na vitrine.
-- 1) teacher_profiles: foto, função, nascimento, desde quando surfa, apresentação, especialidades,
--    conquistas, Instagram e se aparece na página pública da escola. Só o dono lê e muda (pelas funções).
-- 2) list_teacher_profiles() e save_teacher_profile(professor, dados).
-- 3) Vitrine: foto do "Quem somos", título/texto da equipe, "Como funciona o site" (site_steps)
--    e "Pranchas" (texto + marcas). A página pública passa a mostrar a equipe marcada.
-- Sem CASCADE em comandos. Não remove nada.

-- ================================================================ 1) perfil do professor
create table if not exists public.teacher_profiles (
  school_id uuid not null references public.schools(id) on delete cascade,
  teacher_id uuid not null,
  photo text,
  role text,
  birth_date date,
  surfing_since integer,
  bio text,
  specialties jsonb not null default '[]'::jsonb,
  achievements jsonb not null default '[]'::jsonb,
  instagram text,
  show_on_site boolean not null default false,
  sort_order integer not null default 100,
  updated_at timestamptz not null default now(),
  primary key (school_id, teacher_id),
  foreign key (school_id, teacher_id) references public.teachers(school_id, id) on delete cascade,
  constraint teacher_profiles_lists check (jsonb_typeof(specialties) = 'array' and jsonb_typeof(achievements) = 'array'
    and jsonb_array_length(specialties) <= 8 and jsonb_array_length(achievements) <= 10),
  constraint teacher_profiles_sizes check ((role is null or char_length(role) <= 80) and (bio is null or char_length(bio) <= 1500)
    and (instagram is null or instagram ~ '^[A-Za-z0-9._]{1,30}$')),
  constraint teacher_profiles_years check ((surfing_since is null or surfing_since between 1940 and 2100)
    and (birth_date is null or birth_date between date '1920-01-01' and date '2100-01-01'))
);

alter table public.teacher_profiles enable row level security;
drop policy if exists "owner reads teacher profiles" on public.teacher_profiles;
create policy "owner reads teacher profiles" on public.teacher_profiles
  for select to authenticated using (public.is_school_owner(school_id));
revoke all on public.teacher_profiles from anon, authenticated;
grant select on public.teacher_profiles to authenticated;

-- ================================================================ 2) leitura e gravação do perfil
create or replace function public.list_teacher_profiles()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_month timestamptz := date_trunc('month', now() at time zone 'America/Sao_Paulo') at time zone 'America/Sao_Paulo';
begin
  return coalesce((
    select jsonb_agg(jsonb_build_object(
        'teacher_id', t.id, 'name', t.name, 'has_app', t.user_id is not null,
        'invite_pending', t.user_id is null and exists (
          select 1 from public.teacher_access_invites i where i.teacher_id = t.id and i.claimed_at is null and i.expires_at > now()),
        'rates', coalesce((select jsonb_object_agg(r.kind, jsonb_build_object('payout_type', r.payout_type, 'payout_value', r.payout_value))
                           from public.teacher_kind_rates r where r.teacher_id = t.id), '{}'::jsonb),
        'photo', tp.photo, 'role', tp.role, 'birth_date', tp.birth_date, 'surfing_since', tp.surfing_since,
        'age', case when tp.birth_date is not null then date_part('year', age((now() at time zone 'America/Sao_Paulo')::date, tp.birth_date))::integer end,
        'surf_years', case when tp.surfing_since is not null then greatest(0, date_part('year', now() at time zone 'America/Sao_Paulo')::integer - tp.surfing_since) end,
        'bio', tp.bio, 'specialties', coalesce(tp.specialties, '[]'::jsonb), 'achievements', coalesce(tp.achievements, '[]'::jsonb),
        'instagram', tp.instagram, 'show_on_site', coalesce(tp.show_on_site, false), 'sort_order', coalesce(tp.sort_order, 100),
        'lessons_done', (select count(*) from public.lessons l where l.school_id = t.school_id and l.teacher_id = t.id and l.status = 'completed'),
        'lessons_month', (select count(*) from public.lessons l where l.school_id = t.school_id and l.teacher_id = t.id and l.status = 'completed' and l.starts_at >= v_month),
        'lessons_upcoming', (select count(*) from public.lessons l where l.school_id = t.school_id and l.teacher_id = t.id and l.status = 'scheduled' and l.starts_at >= now()))
      order by coalesce(tp.sort_order, 100), lower(t.name))
    from public.teachers t
    left join public.teacher_profiles tp on tp.school_id = t.school_id and tp.teacher_id = t.id
    where t.school_id = v_school and t.active
  ), '[]'::jsonb);
end;
$$;

create or replace function public.save_teacher_profile(p_teacher_id uuid, p jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_name text;
  v_birth date;
  v_since integer;
  v_insta text;
  v_spec jsonb := '[]'::jsonb;
  v_ach jsonb := '[]'::jsonb;
  v_order integer;
  e jsonb;
  v_year integer := date_part('year', now() at time zone 'America/Sao_Paulo')::integer;
begin
  if p is null or jsonb_typeof(p) <> 'object' then raise exception 'Dados do professor inválidos.'; end if;
  if not exists (select 1 from public.teachers t where t.school_id = v_school and t.id = p_teacher_id and t.active) then
    raise exception 'Professor não encontrado nesta escola.';
  end if;

  v_name := public.showcase_line(p ->> 'name', 80);
  if p ? 'name' then
    if v_name is null or char_length(v_name) < 2 then raise exception 'Escreva o nome do professor.'; end if;
    update public.teachers set name = v_name where school_id = v_school and id = p_teacher_id;
  end if;

  begin
    v_birth := nullif(trim(coalesce(p ->> 'birth_date', '')), '')::date;
  exception when others then raise exception 'Data de nascimento inválida.';
  end;
  if v_birth is not null and (v_birth > (now() at time zone 'America/Sao_Paulo')::date - interval '10 years' or v_birth < date '1920-01-01') then
    raise exception 'Confira a data de nascimento.';
  end if;

  if coalesce(trim(p ->> 'surfing_since'), '') <> '' then
    if trim(p ->> 'surfing_since') !~ '^[0-9]{4}$' then raise exception 'Em "surfa desde", escreva o ano (ex.: 2005).'; end if;
    v_since := (trim(p ->> 'surfing_since'))::integer;
    if v_since < 1940 or v_since > v_year then raise exception 'Em "surfa desde", escreva um ano entre 1940 e %.', v_year; end if;
    if v_birth is not null and v_since < date_part('year', v_birth)::integer then raise exception 'O ano em que começou a surfar é antes do nascimento.'; end if;
  end if;

  v_insta := nullif(regexp_replace(trim(coalesce(p ->> 'instagram', '')), '^@', ''), '');
  if v_insta is not null and v_insta !~ '^[A-Za-z0-9._]{1,30}$' then raise exception 'Instagram inválido: use só o nome, por exemplo gustavolucas.'; end if;

  for e in select x from jsonb_array_elements(case when jsonb_typeof(p -> 'specialties') = 'array' then p -> 'specialties' else '[]' end) x limit 8 loop
    if public.showcase_line(e #>> '{}', 30) is not null and not v_spec @> jsonb_build_array(public.showcase_line(e #>> '{}', 30)) then
      v_spec := v_spec || jsonb_build_array(public.showcase_line(e #>> '{}', 30));
    end if;
  end loop;
  for e in select x from jsonb_array_elements(case when jsonb_typeof(p -> 'achievements') = 'array' then p -> 'achievements' else '[]' end) x limit 10 loop
    if public.showcase_line(e #>> '{}', 140) is not null then v_ach := v_ach || jsonb_build_array(public.showcase_line(e #>> '{}', 140)); end if;
  end loop;

  v_order := case when coalesce(p ->> 'sort_order', '') ~ '^[0-9]{1,3}$' then (p ->> 'sort_order')::integer else 100 end;

  insert into public.teacher_profiles as tp (school_id, teacher_id, photo, role, birth_date, surfing_since, bio, specialties, achievements, instagram, show_on_site, sort_order, updated_at)
  values (v_school, p_teacher_id, public.showcase_photo(v_school, p ->> 'photo'), public.showcase_line(p ->> 'role', 80), v_birth, v_since,
          public.showcase_paragraph(p ->> 'bio', 1500), v_spec, v_ach, v_insta, coalesce((p ->> 'show_on_site')::boolean, false), v_order, now())
  on conflict (school_id, teacher_id) do update set
    photo = excluded.photo, role = excluded.role, birth_date = excluded.birth_date, surfing_since = excluded.surfing_since,
    bio = excluded.bio, specialties = excluded.specialties, achievements = excluded.achievements, instagram = excluded.instagram,
    show_on_site = excluded.show_on_site, sort_order = excluded.sort_order, updated_at = now();

  return (select x from jsonb_array_elements(public.list_teacher_profiles()) x where (x ->> 'teacher_id')::uuid = p_teacher_id);
end;
$$;

-- ================================================================ 3) vitrine: partes novas
create or replace function public.showcase_clean(p_school uuid, p jsonb)
returns jsonb
language plpgsql immutable set search_path = ''
as $$
declare
  c jsonb := coalesce(p, '{}'::jsonb);
  e jsonb;
  i jsonb;
  items jsonb;
  out jsonb := '{}'::jsonb;
  arr jsonb;
  v_insta text;
  v_date date;
  v_action text;
begin
  if jsonb_typeof(c) <> 'object' then raise exception 'Conteúdo da vitrine inválido.'; end if;

  out := jsonb_strip_nulls(jsonb_build_object(
    'headline', public.showcase_line(c ->> 'headline', 70),
    'intro', public.showcase_paragraph(c ->> 'intro', 320),
    'hero_photo', public.showcase_photo(p_school, c ->> 'hero_photo'),
    'logo', public.showcase_photo(p_school, c ->> 'logo'),
    'about_title', public.showcase_line(c ->> 'about_title', 60),
    'about_text', public.showcase_paragraph(c ->> 'about_text', 1500),
    'trips_text', public.showcase_paragraph(c ->> 'trips_text', 300),
    'about_photo', public.showcase_photo(p_school, c ->> 'about_photo'),
    'team_title', public.showcase_line(c ->> 'team_title', 60),
    'team_text', public.showcase_paragraph(c ->> 'team_text', 300),
    'site_title', public.showcase_line(c ->> 'site_title', 60)));

  v_insta := nullif(regexp_replace(trim(coalesce(c ->> 'instagram', '')), '^@', ''), '');
  if v_insta is not null then
    if v_insta !~ '^[A-Za-z0-9._]{1,30}$' then raise exception 'Instagram inválido: use só o nome, por exemplo escoladehd.'; end if;
    out := out || jsonb_build_object('instagram', v_insta);
  end if;

  arr := '[]'::jsonb;
  for e in select x from jsonb_array_elements(case when jsonb_typeof(c -> 'highlights') = 'array' then c -> 'highlights' else '[]' end) x limit 4 loop
    if public.showcase_line(e ->> 'value', 14) is not null then
      arr := arr || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('value', public.showcase_line(e ->> 'value', 14), 'label', public.showcase_line(e ->> 'label', 70))));
    end if;
  end loop;
  out := out || jsonb_build_object('highlights', arr);

  arr := '[]'::jsonb;
  for e in select x from jsonb_array_elements(case when jsonb_typeof(c -> 'photos') = 'array' then c -> 'photos' else '[]' end) x limit 12 loop
    if public.showcase_photo(p_school, e ->> 'path') is not null then
      arr := arr || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('path', public.showcase_photo(p_school, e ->> 'path'), 'caption', public.showcase_line(e ->> 'caption', 90))));
    end if;
  end loop;
  out := out || jsonb_build_object('photos', arr);

  arr := '[]'::jsonb;
  for e in select x from jsonb_array_elements(case when jsonb_typeof(c -> 'method') = 'array' then c -> 'method' else '[]' end) x limit 4 loop
    if public.showcase_line(e ->> 'title', 60) is not null then
      arr := arr || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('title', public.showcase_line(e ->> 'title', 60), 'text', public.showcase_paragraph(e ->> 'text', 220))));
    end if;
  end loop;
  out := out || jsonb_build_object('method', arr);

  arr := '[]'::jsonb;
  for e in select x from jsonb_array_elements(case when jsonb_typeof(c -> 'lesson_info') = 'array' then c -> 'lesson_info' else '[]' end) x limit 6 loop
    if public.showcase_line(e ->> 'title', 50) is not null then
      arr := arr || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('title', public.showcase_line(e ->> 'title', 50), 'text', public.showcase_paragraph(e ->> 'text', 240))));
    end if;
  end loop;
  out := out || jsonb_build_object('lesson_info', arr);

  arr := '[]'::jsonb;
  for e in select x from jsonb_array_elements(case when jsonb_typeof(c -> 'people') = 'array' then c -> 'people' else '[]' end) x limit 6 loop
    if public.showcase_line(e ->> 'name', 60) is not null then
      items := '[]'::jsonb;
      for i in select x from jsonb_array_elements(case when jsonb_typeof(e -> 'items') = 'array' then e -> 'items' else '[]' end) x limit 4 loop
        if public.showcase_line(i ->> 'title', 90) is not null then
          items := items || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('title', public.showcase_line(i ->> 'title', 90),
                     'detail', public.showcase_line(i ->> 'detail', 120), 'url', public.showcase_url(i ->> 'url'))));
        end if;
      end loop;
      v_insta := nullif(regexp_replace(trim(coalesce(e ->> 'instagram', '')), '^@', ''), '');
      if v_insta is not null and v_insta !~ '^[A-Za-z0-9._]{1,30}$' then raise exception 'Instagram inválido em "%".', e ->> 'name'; end if;
      arr := arr || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('name', public.showcase_line(e ->> 'name', 60),
               'role', public.showcase_line(e ->> 'role', 80), 'photo', public.showcase_photo(p_school, e ->> 'photo'),
               'instagram', v_insta, 'items', items)));
    end if;
  end loop;
  out := out || jsonb_build_object('people', arr);

  arr := '[]'::jsonb;
  for e in select x from jsonb_array_elements(case when jsonb_typeof(c -> 'trips') = 'array' then c -> 'trips' else '[]' end) x limit 12 loop
    if public.showcase_line(e ->> 'place', 50) is not null then
      begin
        v_date := nullif(e ->> 'date', '')::date;
      exception when others then raise exception 'Data inválida na viagem para "%".', e ->> 'place';
      end;
      arr := arr || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('date', v_date, 'place', public.showcase_line(e ->> 'place', 50),
               'note', public.showcase_line(e ->> 'note', 90))));
    end if;
  end loop;
  out := out || jsonb_build_object('trips', arr);

  arr := '[]'::jsonb;
  for e in select x from jsonb_array_elements(case when jsonb_typeof(c -> 'services') = 'array' then c -> 'services' else '[]' end) x limit 6 loop
    if public.showcase_line(e ->> 'title', 50) is not null then
      v_action := coalesce(e ->> 'action', 'agendar');
      if v_action not in ('agendar', 'whatsapp', 'nenhum') then v_action := 'nenhum'; end if;
      arr := arr || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('title', public.showcase_line(e ->> 'title', 50),
               'text', public.showcase_paragraph(e ->> 'text', 240), 'action', v_action)));
    end if;
  end loop;
  out := out || jsonb_build_object('services', arr);

  -- como funciona o site (passo a passo para quem chega na página)
  arr := '[]'::jsonb;
  for e in select x from jsonb_array_elements(case when jsonb_typeof(c -> 'site_steps') = 'array' then c -> 'site_steps' else '[]' end) x limit 5 loop
    if public.showcase_line(e ->> 'title', 50) is not null then
      arr := arr || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('title', public.showcase_line(e ->> 'title', 50),
               'text', public.showcase_paragraph(e ->> 'text', 220))));
    end if;
  end loop;
  out := out || jsonb_build_object('site_steps', arr);

  -- pranchas: texto e marcas
  arr := '[]'::jsonb;
  for e in select x from jsonb_array_elements(case when jsonb_typeof(c #> '{shop,brands}') = 'array' then c #> '{shop,brands}' else '[]' end) x limit 16 loop
    if public.showcase_line(coalesce(e ->> 'name', e #>> '{}'), 30) is not null then
      arr := arr || jsonb_build_array(jsonb_build_object('name', public.showcase_line(coalesce(e ->> 'name', e #>> '{}'), 30)));
    end if;
  end loop;
  out := out || jsonb_build_object('shop', jsonb_strip_nulls(jsonb_build_object(
    'title', public.showcase_line(c #>> '{shop,title}', 60),
    'text', public.showcase_paragraph(c #>> '{shop,text}', 600))) || jsonb_build_object('brands', arr));

  return out;
end;
$$;

create or replace function public.public_school_page(p_slug text)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  c public.school_booking_settings%rowtype;
  s public.school_showcase%rowtype;
  v_school public.schools%rowtype;
  v_content jsonb;
begin
  select * into c from public.school_booking_settings b where b.slug = lower(trim(coalesce(p_slug, '')));
  if found then select * into s from public.school_showcase x where x.school_id = c.school_id and x.enabled; end if;
  if c.school_id is null or s.school_id is null then raise exception 'Página da escola indisponível.'; end if;
  select * into v_school from public.schools x where x.id = c.school_id;
  -- viagens: só as próximas, em ordem de data
  v_content := s.content || jsonb_build_object('trips', coalesce((
    select jsonb_agg(t order by t ->> 'date') from jsonb_array_elements(coalesce(s.content -> 'trips', '[]'::jsonb)) t
    where t ->> 'date' is null or (t ->> 'date')::date >= (now() at time zone 'America/Sao_Paulo')::date), '[]'::jsonb));
  return jsonb_build_object(
    'slug', c.slug, 'school', coalesce(nullif(v_school.brand_name, ''), v_school.name),
    'region', coalesce(c.region_label, nullif(concat_ws(' · ', v_school.city, v_school.state), '')),
    'open_time', to_char(c.open_time, 'HH24:MI'), 'close_time', to_char(c.close_time, 'HH24:MI'),
    'weekdays', to_jsonb(c.weekdays), 'whatsapp', c.whatsapp,
    'booking_enabled', c.enabled,
    'policy', case when c.enabled then coalesce(c.policy_text, public.booking_default_policy()) end,
    'prices', case when c.enabled then coalesce((
      select jsonb_agg(jsonb_build_object('audience', lt.audience, 'price', lt.price, 'duration_minutes', lt.duration_minutes)
                       order by case lt.audience when 'adulto' then 1 else 2 end)
      from public.lesson_types lt
      where lt.school_id = c.school_id and lt.kind = 'avulsa' and lt.active and lt.price > 0), '[]'::jsonb) else '[]'::jsonb end,
    'content', v_content,
    -- equipe: só os professores ativos marcados para aparecer na página
    'teachers', coalesce((
      select jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
          'name', t.name, 'role', tp.role, 'photo', tp.photo,
          'age', case when tp.birth_date is not null then date_part('year', age((now() at time zone 'America/Sao_Paulo')::date, tp.birth_date))::integer end,
          'surf_years', case when tp.surfing_since is not null then greatest(0, date_part('year', now() at time zone 'America/Sao_Paulo')::integer - tp.surfing_since) end,
          'bio', tp.bio, 'specialties', tp.specialties, 'achievements', tp.achievements, 'instagram', tp.instagram))
        order by tp.sort_order, lower(t.name))
      from public.teacher_profiles tp
      join public.teachers t on t.school_id = tp.school_id and t.id = tp.teacher_id
      where tp.school_id = c.school_id and tp.show_on_site and t.active), '[]'::jsonb));
end;
$$;
revoke all on function public.public_school_page(text) from public;
grant execute on function public.public_school_page(text) to anon, authenticated;

revoke all on function public.list_teacher_profiles() from public, anon;
revoke all on function public.save_teacher_profile(uuid, jsonb) from public, anon;
grant execute on function public.list_teacher_profiles() to authenticated;
grant execute on function public.save_teacher_profile(uuid, jsonb) to authenticated;
