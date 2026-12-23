-- KWMT · 031 — Mais espaço para escrever no perfil dos professores.
-- Função na escola: 80 → 200 letras · Apresentação: 1.500 → 4.000 · Conquistas: 10 → 20 linhas de até 300 letras
-- Especialidades: 8 → 12, de até 40 letras. Só troca as regras de tamanho; não mexe em nenhum dado.

alter table public.teacher_profiles drop constraint if exists teacher_profiles_lists;
alter table public.teacher_profiles add constraint teacher_profiles_lists check (jsonb_typeof(specialties) = 'array' and jsonb_typeof(achievements) = 'array'
  and jsonb_array_length(specialties) <= 12 and jsonb_array_length(achievements) <= 20);
alter table public.teacher_profiles drop constraint if exists teacher_profiles_sizes;
alter table public.teacher_profiles add constraint teacher_profiles_sizes check ((role is null or char_length(role) <= 200) and (bio is null or char_length(bio) <= 4000)
  and (instagram is null or instagram ~ '^[A-Za-z0-9._]{1,30}$'));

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

  for e in select x from jsonb_array_elements(case when jsonb_typeof(p -> 'specialties') = 'array' then p -> 'specialties' else '[]' end) x limit 12 loop
    if public.showcase_line(e #>> '{}', 40) is not null and not v_spec @> jsonb_build_array(public.showcase_line(e #>> '{}', 40)) then
      v_spec := v_spec || jsonb_build_array(public.showcase_line(e #>> '{}', 40));
    end if;
  end loop;
  for e in select x from jsonb_array_elements(case when jsonb_typeof(p -> 'achievements') = 'array' then p -> 'achievements' else '[]' end) x limit 20 loop
    if public.showcase_line(e #>> '{}', 300) is not null then v_ach := v_ach || jsonb_build_array(public.showcase_line(e #>> '{}', 300)); end if;
  end loop;

  v_order := case when coalesce(p ->> 'sort_order', '') ~ '^[0-9]{1,3}$' then (p ->> 'sort_order')::integer else 100 end;

  insert into public.teacher_profiles as tp (school_id, teacher_id, photo, role, birth_date, surfing_since, bio, specialties, achievements, instagram, show_on_site, sort_order, updated_at)
  values (v_school, p_teacher_id, public.showcase_photo(v_school, p ->> 'photo'), public.showcase_line(p ->> 'role', 200), v_birth, v_since,
          public.showcase_paragraph(p ->> 'bio', 4000), v_spec, v_ach, v_insta, coalesce((p ->> 'show_on_site')::boolean, false), v_order, now())
  on conflict (school_id, teacher_id) do update set
    photo = excluded.photo, role = excluded.role, birth_date = excluded.birth_date, surfing_since = excluded.surfing_since,
    bio = excluded.bio, specialties = excluded.specialties, achievements = excluded.achievements, instagram = excluded.instagram,
    show_on_site = excluded.show_on_site, sort_order = excluded.sort_order, updated_at = now();

  return (select x from jsonb_array_elements(public.list_teacher_profiles()) x where (x ->> 'teacher_id')::uuid = p_teacher_id);
end;
$$;
