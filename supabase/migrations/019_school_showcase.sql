-- =====================================================================
-- KWMT · 019 · Vitrine da escola (página pública de apresentação)
-- ---------------------------------------------------------------------
-- * school_showcase: conteúdo da vitrine por escola (frase de destaque,
--   apresentação, destaques, fotos, quem somos, método, conquistas,
--   como é a aula, viagens e serviços). Tudo validado no servidor:
--   tamanho de textos, quantidade de itens, links só https e fotos só
--   da pasta da própria escola.
-- * Usa o mesmo endereço (slug) do agendamento online.
-- * Fotos: bucket público "school-media" (até 5 MB, jpg/png/webp).
--   Qualquer pessoa vê; só o dono envia, troca ou apaga, e só na pasta
--   da própria escola.
-- * public_school_page(slug): o que a página pública mostra (sem login).
-- Sem CASCADE. Não remove nada.
-- =====================================================================

create table if not exists public.school_showcase (
  school_id uuid primary key references public.schools (id) on delete restrict,
  enabled boolean not null default false,
  content jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now(),
  constraint school_showcase_size check (pg_column_size(content) < 60000)
);
alter table public.school_showcase enable row level security;
revoke all on public.school_showcase from public, anon, authenticated;

-- ------------------------------------------------------------ limpeza de conteúdo
create or replace function public.showcase_line(p_value text, p_max integer)
returns text
language sql immutable set search_path = ''
as $$ select nullif(left(trim(regexp_replace(coalesce(p_value, ''), '\s+', ' ', 'g')), p_max), '') $$;

create or replace function public.showcase_paragraph(p_value text, p_max integer)
returns text
language sql immutable set search_path = ''
as $$
  select nullif(left(trim(regexp_replace(regexp_replace(replace(coalesce(p_value, ''), E'\r', ''), '[ \t]+', ' ', 'g'), E'\n{3,}', E'\n\n', 'g')), p_max), '')
$$;

create or replace function public.showcase_url(p_value text)
returns text
language plpgsql immutable set search_path = ''
as $$
declare v text := trim(coalesce(p_value, ''));
begin
  if v = '' then return null; end if;
  if v !~ '^https://[^\s<>"]+$' or length(v) > 300 then raise exception 'Use links completos que começam com https:// (até 300 letras).'; end if;
  return v;
end;
$$;

create or replace function public.showcase_photo(p_school uuid, p_value text)
returns text
language plpgsql immutable set search_path = ''
as $$
declare v text := trim(coalesce(p_value, ''));
begin
  if v = '' then return null; end if;
  if v !~ '^[0-9a-f-]{36}/[A-Za-z0-9._-]{1,80}$' or split_part(v, '/', 1) <> p_school::text then
    raise exception 'Foto inválida. Envie a foto pelo app.';
  end if;
  return v;
end;
$$;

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
    'trips_text', public.showcase_paragraph(c ->> 'trips_text', 300)));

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

  return out;
end;
$$;

create or replace function public.showcase_defaults(p_school_name text)
returns jsonb
language sql immutable set search_path = ''
as $$
  select jsonb_build_object(
    'headline', 'Aula de surf para todas as idades',
    'intro', 'Aprenda com instrutores experientes, com prancha e lycra inclusas e acompanhamento dentro d’água do começo ao fim.',
    'about_title', 'Quem somos',
    'about_text', coalesce(p_school_name, 'A escola') || ' ensina surf com calma, segurança e atenção a cada aluno, da primeira onda às manobras.',
    'highlights', '[]'::jsonb, 'photos', '[]'::jsonb, 'people', '[]'::jsonb, 'trips', '[]'::jsonb,
    'method', jsonb_build_array(
      jsonb_build_object('title', 'Segurança em primeiro lugar', 'text', 'O instrutor fica junto o tempo todo, na areia e no mar.'),
      jsonb_build_object('title', 'A prancha certa para você', 'text', 'O equipamento é escolhido pelo seu peso, altura e experiência.'),
      jsonb_build_object('title', 'Evolução acompanhada', 'text', 'Correções a cada onda para você evoluir sem vícios.')),
    'lesson_info', jsonb_build_array(
      jsonb_build_object('title', 'Aula completa', 'text', 'Explicação rápida na areia e prática no mar.'),
      jsonb_build_object('title', 'Equipamento incluso', 'text', 'A escola fornece a prancha e a lycra.'),
      jsonb_build_object('title', 'Segurança', 'text', 'Instrutor com você dentro d’água o tempo todo.'),
      jsonb_build_object('title', 'O que vestir', 'text', 'Roupa confortável para entrar no mar, como bermuda ou roupa de treino.')),
    'services', jsonb_build_array(
      jsonb_build_object('title', 'Aula de surf', 'text', 'Do primeiro contato com a prancha às primeiras manobras. Crianças com responsável.', 'action', 'agendar')))
$$;

-- ------------------------------------------------------------ fotos (Storage)
create or replace function public.can_manage_school_media(p_name text)
returns boolean
language plpgsql stable security definer set search_path = ''
as $$
declare v_folder text := split_part(coalesce(p_name, ''), '/', 1);
begin
  if v_folder !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then return false; end if;
  if coalesce(p_name, '') !~ '^[0-9a-f-]{36}/[A-Za-z0-9._-]{1,80}$' then return false; end if;
  return public.is_school_owner(v_folder::uuid);
end;
$$;

do $$
begin
  if to_regclass('storage.buckets') is not null then
    insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
    values ('school-media', 'school-media', true, 5242880, array['image/jpeg', 'image/png', 'image/webp'])
    on conflict (id) do update set public = true, file_size_limit = 5242880,
      allowed_mime_types = array['image/jpeg', 'image/png', 'image/webp'];

    drop policy if exists "kwmt school media owner read" on storage.objects;
    drop policy if exists "kwmt school media owner insert" on storage.objects;
    drop policy if exists "kwmt school media owner update" on storage.objects;
    drop policy if exists "kwmt school media owner delete" on storage.objects;
    create policy "kwmt school media owner read" on storage.objects for select to authenticated
      using (bucket_id = 'school-media' and public.can_manage_school_media(name));
    create policy "kwmt school media owner insert" on storage.objects for insert to authenticated
      with check (bucket_id = 'school-media' and public.can_manage_school_media(name));
    create policy "kwmt school media owner update" on storage.objects for update to authenticated
      using (bucket_id = 'school-media' and public.can_manage_school_media(name))
      with check (bucket_id = 'school-media' and public.can_manage_school_media(name));
    create policy "kwmt school media owner delete" on storage.objects for delete to authenticated
      using (bucket_id = 'school-media' and public.can_manage_school_media(name));
  end if;
end $$;

-- ------------------------------------------------------------ dono
create or replace function public.get_showcase()
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_name text;
  v_slug text;
  v_booking boolean;
  s public.school_showcase%rowtype;
begin
  select coalesce(nullif(x.brand_name, ''), x.name) into v_name from public.schools x where x.id = v_school;
  select b.slug, b.enabled into v_slug, v_booking from public.school_booking_settings b where b.school_id = v_school;
  select * into s from public.school_showcase x where x.school_id = v_school;
  return jsonb_build_object(
    'school_id', v_school, 'school', v_name,
    'slug', coalesce(v_slug, public.booking_slug_suggestion(v_name)), 'has_slug', v_slug is not null,
    'booking_enabled', coalesce(v_booking, false),
    'enabled', coalesce(s.enabled, false), 'exists', s.school_id is not null,
    'content', case when s.school_id is null then public.showcase_defaults(v_name) else s.content end);
end;
$$;

create or replace function public.save_showcase(p jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_slug text := lower(trim(coalesce(p ->> 'slug', '')));
  v_enabled boolean := coalesce((p ->> 'enabled')::boolean, false);
  v_content jsonb;
begin
  if jsonb_typeof(p) <> 'object' then raise exception 'Dados da vitrine inválidos.'; end if;
  if v_slug !~ '^[a-z0-9]+(-[a-z0-9]+)*$' or length(v_slug) < 3 or length(v_slug) > 40 then
    raise exception 'O endereço da página usa só letras minúsculas, números e hífen (3 a 40).';
  end if;
  if exists (select 1 from public.school_booking_settings s where s.slug = v_slug and s.school_id <> v_school) then
    raise exception 'Esse endereço já está em uso por outra escola. Escolha outro.';
  end if;
  v_content := public.showcase_clean(v_school, p -> 'content');
  if v_enabled and v_content ->> 'headline' is null then raise exception 'Escreva a frase de destaque antes de ligar a vitrine.'; end if;

  insert into public.school_booking_settings (school_id, slug) values (v_school, v_slug)
  on conflict (school_id) do update set slug = excluded.slug, updated_at = now();

  insert into public.school_showcase (school_id, enabled, content, updated_at)
  values (v_school, v_enabled, v_content, now())
  on conflict (school_id) do update set enabled = excluded.enabled, content = excluded.content, updated_at = now();
  return public.get_showcase();
end;
$$;

-- ------------------------------------------------------------ público (sem login)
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
    'content', v_content);
end;
$$;

-- ------------------------------------------------------------ permissões
revoke all on function public.showcase_line(text, integer) from public, anon, authenticated;
revoke all on function public.showcase_paragraph(text, integer) from public, anon, authenticated;
revoke all on function public.showcase_url(text) from public, anon, authenticated;
revoke all on function public.showcase_photo(uuid, text) from public, anon, authenticated;
revoke all on function public.showcase_clean(uuid, jsonb) from public, anon, authenticated;
revoke all on function public.showcase_defaults(text) from public, anon, authenticated;
revoke all on function public.can_manage_school_media(text) from public, anon;
grant execute on function public.can_manage_school_media(text) to authenticated;
revoke all on function public.get_showcase() from public, anon;
revoke all on function public.save_showcase(jsonb) from public, anon;
grant execute on function public.get_showcase() to authenticated;
grant execute on function public.save_showcase(jsonb) to authenticated;
revoke all on function public.public_school_page(text) from public;
grant execute on function public.public_school_page(text) to anon, authenticated;
