-- KWMT · 033 — Professor por conta própria + acompanhamento dos avisos pelo dono.
-- 1) Aviso de teste: o professor manda um aviso para si mesmo e vê se chega no celular (tipo 'test').
-- 2) Horário do lembrete das aulas de amanhã escolhido pelo professor (ou desligado). Padrão: 20h.
--    O pg_cron passa a rodar de hora em hora e cada professor recebe no horário dele.
-- 3) O professor edita a própria foto, apresentação e Instagram (o resto do perfil continua com o dono).
--    Foto: o professor só envia para a pasta da escola, com nome "tself-<id do professor>-…".
-- 4) O dono vê, por professor, se ele tem conta no app e em quantos celulares os avisos estão ligados.
-- Sem CASCADE em comandos. Não apaga dados.

-- ================================================================ 1) aviso de teste
alter table public.teacher_notifications drop constraint if exists teacher_notifications_kind_check;
alter table public.teacher_notifications add constraint teacher_notifications_kind_check
  check (kind in ('lesson_new','lesson_moved','lesson_cancelled','lesson_removed','payment','request','reminder','test'));

create or replace function public.send_my_test_notification()
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v public.teachers%rowtype := public.current_teacher_row();
begin
  if exists (select 1 from public.teacher_notifications n where n.teacher_id = v.id and n.kind = 'test' and n.created_at > now() - interval '20 seconds') then
    raise exception 'Espere alguns segundos para mandar outro teste.';
  end if;
  insert into public.teacher_notifications (school_id, teacher_id, kind, title, body, data)
  values (v.school_id, v.id, 'test', 'Aviso de teste',
          'Se este aviso apareceu no seu celular, está tudo certo: você vai receber as aulas marcadas e os pagamentos.', '{}'::jsonb);
  return jsonb_build_object('ok', true,
    'devices', (select count(*) from public.push_subscriptions s where s.user_id = auth.uid()));
end;
$$;
revoke all on function public.send_my_test_notification() from public, anon;
grant execute on function public.send_my_test_notification() to authenticated;

-- ================================================================ 2) horário do lembrete
create table if not exists public.teacher_prefs (
  school_id uuid not null references public.schools(id) on delete cascade,
  teacher_id uuid not null,
  reminder_hour smallint check (reminder_hour is null or reminder_hour between 6 and 23),  -- null = lembrete desligado
  updated_at timestamptz not null default now(),
  primary key (school_id, teacher_id),
  foreign key (school_id, teacher_id) references public.teachers(school_id, id) on delete cascade
);
alter table public.teacher_prefs enable row level security;
drop policy if exists "teacher reads own prefs" on public.teacher_prefs;
create policy "teacher reads own prefs" on public.teacher_prefs
  for select to authenticated using (public.is_assigned_teacher(teacher_id));
revoke all on public.teacher_prefs from anon, authenticated;
grant select on public.teacher_prefs to authenticated;

create or replace function public.set_my_reminder_hour(p_hour integer)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v public.teachers%rowtype := public.current_teacher_row();
begin
  if p_hour is not null and (p_hour < 6 or p_hour > 23) then raise exception 'Escolha um horário entre 6h e 23h.'; end if;
  insert into public.teacher_prefs (school_id, teacher_id, reminder_hour, updated_at)
  values (v.school_id, v.id, p_hour, now())
  on conflict (school_id, teacher_id) do update set reminder_hour = excluded.reminder_hour, updated_at = now();
  return jsonb_build_object('reminder_hour', p_hour);
end;
$$;
revoke all on function public.set_my_reminder_hour(integer) from public, anon;
grant execute on function public.set_my_reminder_hour(integer) to authenticated;

-- Lembrete para quem escolheu esta hora (sem preferência = 20h). Um por professor e por dia.
create or replace function public.enqueue_teacher_reminders_at(p_hour integer)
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
    left join public.teacher_prefs pr on pr.school_id = t.school_id and pr.teacher_id = t.id
    join public.lessons l on l.school_id = t.school_id and l.teacher_id = t.id and l.status = 'scheduled'
                         and l.starts_at >= v_start and l.starts_at < v_end
    left join public.students s on s.school_id = l.school_id and s.id = l.student_id
    where t.active and t.user_id is not null
      and (case when pr.teacher_id is null then 20 else pr.reminder_hour end) = p_hour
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
revoke all on function public.enqueue_teacher_reminders_at(integer) from public, anon, authenticated;

-- Mesma assinatura de antes (o pg_cron chama esta): usa a hora atual de São Paulo.
create or replace function public.enqueue_teacher_reminders()
returns integer
language sql security definer set search_path = ''
as $$
  select public.enqueue_teacher_reminders_at(date_part('hour', now() at time zone 'America/Sao_Paulo')::integer);
$$;
revoke all on function public.enqueue_teacher_reminders() from public, anon, authenticated;

-- ================================================================ 3) perfil pelo próprio professor
create or replace function public.get_my_teacher_profile()
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v public.teachers%rowtype := public.current_teacher_row();
begin
  return (
    select jsonb_build_object(
      'teacher_id', v.id, 'school_id', v.school_id, 'name', v.name,
      'photo', tp.photo, 'bio', tp.bio, 'instagram', tp.instagram, 'show_on_site', coalesce(tp.show_on_site, false),
      'reminder_hour', case when pr.teacher_id is null then 20 else pr.reminder_hour end,
      'push_devices', (select count(*) from public.push_subscriptions s where s.user_id = auth.uid()))
    from (select 1) one
    left join public.teacher_profiles tp on tp.school_id = v.school_id and tp.teacher_id = v.id
    left join public.teacher_prefs pr on pr.school_id = v.school_id and pr.teacher_id = v.id);
end;
$$;
revoke all on function public.get_my_teacher_profile() from public, anon;
grant execute on function public.get_my_teacher_profile() to authenticated;

create or replace function public.save_my_teacher_profile(p jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v public.teachers%rowtype := public.current_teacher_row();
  v_old text;
  v_photo text;
  v_insta text;
begin
  if p is null or jsonb_typeof(p) <> 'object' then raise exception 'Dados do perfil inválidos.'; end if;
  select tp.photo into v_old from public.teacher_profiles tp where tp.school_id = v.school_id and tp.teacher_id = v.id;
  v_photo := public.showcase_photo(v.school_id, p ->> 'photo');
  -- só aceita a foto que já era dele ou uma enviada por ele mesmo
  if v_photo is not null and v_photo is distinct from v_old
     and split_part(v_photo, '/', 2) not like 'tself-' || v.id::text || '-%' then
    raise exception 'Foto inválida. Envie a foto pelo app.';
  end if;
  v_insta := nullif(regexp_replace(trim(coalesce(p ->> 'instagram', '')), '^@', ''), '');
  if v_insta is not null and v_insta !~ '^[A-Za-z0-9._]{1,30}$' then raise exception 'Instagram inválido: use só o nome, por exemplo gustavolucas.'; end if;

  insert into public.teacher_profiles as tp (school_id, teacher_id, photo, bio, instagram, updated_at)
  values (v.school_id, v.id, v_photo, public.showcase_paragraph(p ->> 'bio', 4000), v_insta, now())
  on conflict (school_id, teacher_id) do update set
    photo = excluded.photo, bio = excluded.bio, instagram = excluded.instagram, updated_at = now();
  return public.get_my_teacher_profile();
end;
$$;
revoke all on function public.save_my_teacher_profile(jsonb) from public, anon;
grant execute on function public.save_my_teacher_profile(jsonb) to authenticated;

-- O professor pode ENVIAR foto (não apagar nem trocar arquivos) só com o próprio nome na pasta da escola.
create or replace function public.can_teacher_upload_media(p_name text)
returns boolean
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_folder text := split_part(coalesce(p_name, ''), '/', 1);
  v_file text := split_part(coalesce(p_name, ''), '/', 2);
begin
  if auth.uid() is null then return false; end if;
  if coalesce(p_name, '') !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/tself-[0-9a-f-]{36}-[a-z0-9]{4,16}\.(jpg|png|webp)$' then return false; end if;
  return exists (select 1 from public.teachers t
                 where t.school_id = v_folder::uuid and t.user_id = auth.uid() and t.active
                   and v_file like 'tself-' || t.id::text || '-%'
                   and public.is_assigned_teacher(t.id));
end;
$$;
revoke all on function public.can_teacher_upload_media(text) from public, anon;
grant execute on function public.can_teacher_upload_media(text) to authenticated;

do $kwmt$
begin
  if to_regclass('storage.objects') is not null then
    drop policy if exists "kwmt school media teacher insert" on storage.objects;
    create policy "kwmt school media teacher insert" on storage.objects for insert to authenticated
      with check (bucket_id = 'school-media' and public.can_teacher_upload_media(name));
  end if;
end;
$kwmt$;

-- ================================================================ 4) dono acompanha o app e os avisos de cada professor
create or replace function public.list_teacher_app_status()
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_school uuid := public.current_owner_school();
begin
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'teacher_id', t.id,
      'has_app', t.user_id is not null,
      'push_devices', (select count(*) from public.push_subscriptions s where s.user_id = t.user_id),
      'push_last_ok', (select max(s.last_ok_at) from public.push_subscriptions s where s.user_id = t.user_id),
      'reminder_hour', case when pr.teacher_id is null then 20 else pr.reminder_hour end,
      'last_notice', (select max(n.created_at) from public.teacher_notifications n where n.teacher_id = t.id)))
    from public.teachers t
    left join public.teacher_prefs pr on pr.school_id = t.school_id and pr.teacher_id = t.id
    where t.school_id = v_school and t.active), '[]'::jsonb);
end;
$$;
revoke all on function public.list_teacher_app_status() from public, anon;
grant execute on function public.list_teacher_app_status() to authenticated;

-- ================================================================ agendamento: lembrete de hora em hora
do $kwmt$
begin
  if exists (select 1 from pg_catalog.pg_extension where extname = 'pg_cron') then
    -- mesmo nome: o pg_cron atualiza o agendamento existente
    execute $c$select cron.schedule('kwmt-teacher-reminders', '0 * * * *', 'select public.enqueue_teacher_reminders()')$c$;
  end if;
end;
$kwmt$;
