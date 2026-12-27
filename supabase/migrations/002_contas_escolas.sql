-- KWMT · base nova · 002_contas_escolas
-- Perfis, escolas, vínculos por papel, professores, alunos e convites.
-- Regra geral: o site só LÊ o que cada perfil pode ver (RLS) e GRAVA por funções
-- que conferem quem está pedindo. Nada é gravado direto nas tabelas.

-- ---------------------------------------------------------------- perfis
create table if not exists public.profiles (
  id uuid primary key references auth.users (id) on delete cascade,
  full_name text,
  email text,
  phone text check (public.kwmt_phone_ok(phone)),
  whatsapp boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.profiles enable row level security;

-- Cria o perfil no cadastro, com nome e telefone informados no site.
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_phone text := public.kwmt_clean(new.raw_user_meta_data ->> 'phone');
begin
  insert into public.profiles (id, full_name, email, phone)
  values (
    new.id,
    public.kwmt_clean(new.raw_user_meta_data ->> 'full_name'),
    lower(new.email),
    case when public.kwmt_phone_ok(v_phone) then v_phone end
  )
  on conflict (id) do nothing;
  return new;
end;
$$;
revoke all on function public.handle_new_user() from public, anon, authenticated;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
after insert on auth.users
for each row execute function public.handle_new_user();

-- ---------------------------------------------------------------- escolas
create table if not exists public.schools (
  id uuid primary key default gen_random_uuid(),
  name text not null check (public.kwmt_clean(name) = name and length(name) <= 120),
  operation_kind text not null default 'surf_school'
    check (operation_kind in ('surf_school', 'independent_instructor')),
  timezone text not null default 'America/Sao_Paulo',
  contact_phone text check (public.kwmt_phone_ok(contact_phone)),
  created_by uuid not null references auth.users (id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.schools enable row level security;

-- O fuso precisa existir (ex.: America/Sao_Paulo, America/Fortaleza).
create or replace function public.kwmt_check_school_timezone()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if not exists (select 1 from pg_catalog.pg_timezone_names where name = new.timezone) then
    perform public.kwmt_fail('KWMT_INVALID_TIMEZONE', new.timezone);
  end if;
  return new;
end;
$$;
drop trigger if exists trg_schools_timezone on public.schools;
create trigger trg_schools_timezone
before insert or update of timezone on public.schools
for each row execute function public.kwmt_check_school_timezone();

-- ---------------------------------------------------------------- vínculos
-- Uma conta pode ter vários papéis (ex.: dona e professora na mesma escola),
-- mas no máximo UM vínculo por papel em cada escola.
create table if not exists public.memberships (
  id uuid primary key default gen_random_uuid(),
  school_id uuid not null references public.schools (id) on delete cascade,
  user_id uuid not null references auth.users (id) on delete cascade,
  role text not null check (role in ('owner', 'teacher', 'student')),
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (school_id, user_id, role)
);
create index if not exists idx_memberships_user on public.memberships (user_id) where active;
alter table public.memberships enable row level security;

-- A conta logada tem algum destes papéis (ativos) nesta escola?
create or replace function public.kwmt_has_role(p_school uuid, p_roles text[])
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.memberships m
    where m.school_id = p_school
      and m.user_id = auth.uid()
      and m.active
      and m.role = any (p_roles)
  );
$$;

create or replace function public.kwmt_require_owner(p_school uuid)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := public.kwmt_require_user();
begin
  if not public.kwmt_has_role(p_school, array['owner']) then
    perform public.kwmt_fail('KWMT_NOT_OWNER', 'Somente o proprietário da escola pode fazer isso.');
  end if;
  return v_user;
end;
$$;

-- ---------------------------------------------------------------- professores
-- O professor existe na escola mesmo antes de ter conta; o convite liga a conta.
create table if not exists public.teachers (
  id uuid primary key default gen_random_uuid(),
  school_id uuid not null references public.schools (id) on delete cascade,
  user_id uuid references auth.users (id) on delete set null,
  name text not null check (public.kwmt_clean(name) = name and length(name) <= 120),
  email text check (email is null or email = lower(email)),
  phone text check (public.kwmt_phone_ok(phone)),
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (school_id, id)
);
create unique index if not exists uq_teachers_school_user
  on public.teachers (school_id, user_id) where user_id is not null;
alter table public.teachers enable row level security;

-- ---------------------------------------------------------------- alunos
create table if not exists public.students (
  id uuid primary key default gen_random_uuid(),
  school_id uuid not null references public.schools (id) on delete cascade,
  user_id uuid references auth.users (id) on delete set null,
  name text not null check (public.kwmt_clean(name) = name and length(name) <= 120),
  email text check (email is null or email = lower(email)),
  phone text check (public.kwmt_phone_ok(phone)),
  birth_date date check (birth_date is null or birth_date between date '1900-01-01' and current_date),
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (school_id, id)
);
create unique index if not exists uq_students_school_user
  on public.students (school_id, user_id) where user_id is not null;
alter table public.students enable row level security;

-- ---------------------------------------------------------------- convites
-- Um código único, com validade, que liga uma conta a um professor ou aluno.
create table if not exists public.invites (
  id uuid primary key default gen_random_uuid(),
  school_id uuid not null references public.schools (id) on delete cascade,
  role text not null check (role in ('teacher', 'student')),
  teacher_id uuid,
  student_id uuid,
  email text not null check (email = lower(email)),
  code text not null unique,
  expires_at timestamptz not null,
  used_at timestamptz,
  used_by uuid references auth.users (id) on delete set null,
  revoked_at timestamptz,
  created_by uuid not null references auth.users (id),
  created_at timestamptz not null default now(),
  foreign key (school_id, teacher_id) references public.teachers (school_id, id) on delete cascade,
  foreign key (school_id, student_id) references public.students (school_id, id) on delete cascade,
  check (
    (role = 'teacher' and teacher_id is not null and student_id is null)
    or (role = 'student' and student_id is not null and teacher_id is null)
  )
);
alter table public.invites enable row level security;

-- ---------------------------------------------------------------- leitura (RLS)
drop policy if exists profiles_select_own on public.profiles;
create policy profiles_select_own on public.profiles
  for select to authenticated using (id = auth.uid());

drop policy if exists schools_select_member on public.schools;
create policy schools_select_member on public.schools
  for select to authenticated
  using (public.kwmt_has_role(id, array['owner', 'teacher', 'student']));

drop policy if exists memberships_select on public.memberships;
create policy memberships_select on public.memberships
  for select to authenticated
  using (user_id = auth.uid() or public.kwmt_has_role(school_id, array['owner']));

drop policy if exists teachers_select on public.teachers;
create policy teachers_select on public.teachers
  for select to authenticated
  using (user_id = auth.uid() or public.kwmt_has_role(school_id, array['owner']));

drop policy if exists students_select on public.students;
create policy students_select on public.students
  for select to authenticated
  using (user_id = auth.uid() or public.kwmt_has_role(school_id, array['owner']));

drop policy if exists invites_select_owner on public.invites;
create policy invites_select_owner on public.invites
  for select to authenticated
  using (public.kwmt_has_role(school_id, array['owner']));

drop policy if exists change_log_select_owner on public.change_log;
create policy change_log_select_owner on public.change_log
  for select to authenticated
  using (school_id is not null and public.kwmt_has_role(school_id, array['owner']));

-- ---------------------------------------------------------------- funções
-- Atualiza o próprio perfil.
create or replace function public.update_my_profile(p_full_name text, p_phone text, p_whatsapp boolean default true)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := public.kwmt_require_user();
  v_name text := public.kwmt_clean(p_full_name);
  v_phone text := public.kwmt_clean(p_phone);
begin
  if v_name is null then perform public.kwmt_fail('KWMT_NAME_REQUIRED'); end if;
  if not public.kwmt_phone_ok(v_phone) then perform public.kwmt_fail('KWMT_INVALID_PHONE', v_phone); end if;
  update public.profiles
     set full_name = v_name, phone = v_phone, whatsapp = coalesce(p_whatsapp, true)
   where id = v_user;
end;
$$;

-- Cria uma escola; quem cria vira proprietário.
create or replace function public.create_school(
  p_name text,
  p_operation_kind text default 'surf_school',
  p_timezone text default 'America/Sao_Paulo'
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := public.kwmt_require_user();
  v_name text := public.kwmt_clean(p_name);
  v_school uuid;
begin
  if v_name is null then perform public.kwmt_fail('KWMT_NAME_REQUIRED'); end if;
  insert into public.schools (name, operation_kind, timezone, created_by)
  values (v_name, coalesce(p_operation_kind, 'surf_school'), coalesce(p_timezone, 'America/Sao_Paulo'), v_user)
  returning id into v_school;
  insert into public.memberships (school_id, user_id, role) values (v_school, v_user, 'owner');
  return v_school;
end;
$$;

create or replace function public.update_school(p_school uuid, p_name text, p_timezone text, p_contact_phone text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_name text := public.kwmt_clean(p_name);
  v_phone text := public.kwmt_clean(p_contact_phone);
begin
  perform public.kwmt_require_owner(p_school);
  if v_name is null then perform public.kwmt_fail('KWMT_NAME_REQUIRED'); end if;
  if not public.kwmt_phone_ok(v_phone) then perform public.kwmt_fail('KWMT_INVALID_PHONE', v_phone); end if;
  update public.schools
     set name = v_name, timezone = coalesce(p_timezone, timezone), contact_phone = v_phone
   where id = p_school;
end;
$$;

-- Cadastra ou altera um professor (p_id nulo = novo).
create or replace function public.save_teacher(
  p_school uuid, p_id uuid, p_name text, p_email text, p_phone text, p_active boolean default true
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_name text := public.kwmt_clean(p_name);
  v_email text := lower(public.kwmt_clean(p_email));
  v_phone text := public.kwmt_clean(p_phone);
  v_id uuid;
begin
  perform public.kwmt_require_owner(p_school);
  if v_name is null then perform public.kwmt_fail('KWMT_NAME_REQUIRED'); end if;
  if not public.kwmt_phone_ok(v_phone) then perform public.kwmt_fail('KWMT_INVALID_PHONE', v_phone); end if;
  if p_id is null then
    insert into public.teachers (school_id, name, email, phone, active)
    values (p_school, v_name, v_email, v_phone, coalesce(p_active, true))
    returning id into v_id;
  else
    update public.teachers
       set name = v_name, email = v_email, phone = v_phone, active = coalesce(p_active, active)
     where id = p_id and school_id = p_school
    returning id into v_id;
    if v_id is null then perform public.kwmt_fail('KWMT_NOT_FOUND', 'professor'); end if;
    -- Professor desativado perde o acesso ao portal.
    update public.memberships m
       set active = coalesce(p_active, true)
      from public.teachers t
     where t.id = v_id and m.school_id = p_school and m.user_id = t.user_id and m.role = 'teacher';
  end if;
  return v_id;
end;
$$;

-- Cadastra ou altera um aluno (p_id nulo = novo).
create or replace function public.save_student(
  p_school uuid, p_id uuid, p_name text, p_email text, p_phone text,
  p_birth_date date default null, p_active boolean default true
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_name text := public.kwmt_clean(p_name);
  v_email text := lower(public.kwmt_clean(p_email));
  v_phone text := public.kwmt_clean(p_phone);
  v_id uuid;
begin
  perform public.kwmt_require_owner(p_school);
  if v_name is null then perform public.kwmt_fail('KWMT_NAME_REQUIRED'); end if;
  if not public.kwmt_phone_ok(v_phone) then perform public.kwmt_fail('KWMT_INVALID_PHONE', v_phone); end if;
  if p_id is null then
    insert into public.students (school_id, name, email, phone, birth_date, active)
    values (p_school, v_name, v_email, v_phone, p_birth_date, coalesce(p_active, true))
    returning id into v_id;
  else
    update public.students
       set name = v_name, email = v_email, phone = v_phone, birth_date = p_birth_date,
           active = coalesce(p_active, active)
     where id = p_id and school_id = p_school
    returning id into v_id;
    if v_id is null then perform public.kwmt_fail('KWMT_NOT_FOUND', 'aluno'); end if;
    update public.memberships m
       set active = coalesce(p_active, true)
      from public.students s
     where s.id = v_id and m.school_id = p_school and m.user_id = s.user_id and m.role = 'student';
  end if;
  return v_id;
end;
$$;

-- Código de convite: 8 caracteres fáceis de ditar (sem 0/O, 1/I/L).
create or replace function public.kwmt_new_invite_code()
returns text
language plpgsql
volatile
set search_path = ''
as $$
declare
  v_alphabet constant text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  v_bytes bytea;
  v_code text;
begin
  loop
    v_bytes := extensions.gen_random_bytes(8);
    v_code := '';
    for i in 0..7 loop
      v_code := v_code || substr(v_alphabet, (get_byte(v_bytes, i) % length(v_alphabet)) + 1, 1);
    end loop;
    exit when not exists (select 1 from public.invites where code = v_code);
  end loop;
  return v_code;
end;
$$;

-- Gera um convite para um professor ou aluno já cadastrado. Convites anteriores
-- ainda abertos para a mesma pessoa são cancelados.
create or replace function public.create_invite(p_school uuid, p_role text, p_target uuid, p_email text, p_valid_days int default 14)
returns table (code text, expires_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid := public.kwmt_require_owner(p_school);
  v_email text := lower(public.kwmt_clean(p_email));
  v_linked uuid;
  v_code text;
  v_exp timestamptz := now() + make_interval(days => least(greatest(coalesce(p_valid_days, 14), 1), 60));
begin
  if v_email is null or v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    perform public.kwmt_fail('KWMT_INVALID_EMAIL', p_email);
  end if;
  if p_role = 'teacher' then
    select t.user_id into v_linked from public.teachers t where t.id = p_target and t.school_id = p_school and t.active;
    if not found then perform public.kwmt_fail('KWMT_NOT_FOUND', 'professor'); end if;
  elsif p_role = 'student' then
    select s.user_id into v_linked from public.students s where s.id = p_target and s.school_id = p_school and s.active;
    if not found then perform public.kwmt_fail('KWMT_NOT_FOUND', 'aluno'); end if;
  else
    perform public.kwmt_fail('KWMT_INVALID_ROLE', p_role);
  end if;
  if v_linked is not null then perform public.kwmt_fail('KWMT_ALREADY_LINKED'); end if;

  update public.invites i
     set revoked_at = now()
   where i.school_id = p_school and i.used_at is null and i.revoked_at is null
     and (i.teacher_id = p_target or i.student_id = p_target);

  v_code := public.kwmt_new_invite_code();
  insert into public.invites (school_id, role, teacher_id, student_id, email, code, expires_at, created_by)
  values (
    p_school, p_role,
    case when p_role = 'teacher' then p_target end,
    case when p_role = 'student' then p_target end,
    v_email, v_code, v_exp, v_user
  );
  return query select v_code, v_exp;
end;
$$;

create or replace function public.revoke_invite(p_invite uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid;
begin
  select school_id into v_school from public.invites where id = p_invite;
  if v_school is null then perform public.kwmt_fail('KWMT_NOT_FOUND', 'convite'); end if;
  perform public.kwmt_require_owner(v_school);
  update public.invites set revoked_at = now() where id = p_invite and used_at is null and revoked_at is null;
end;
$$;

-- A pessoa convidada, já logada com o MESMO e-mail do convite, usa o código.
create or replace function public.claim_invite(p_code text)
returns table (school_id uuid, role text)
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_user uuid := public.kwmt_require_user();
  v_email text;
  v_inv public.invites%rowtype;
begin
  select lower(u.email) into v_email from auth.users u where u.id = v_user;
  select * into v_inv from public.invites i where i.code = upper(btrim(coalesce(p_code, ''))) for update;
  if not found or v_inv.revoked_at is not null then
    perform public.kwmt_fail('KWMT_INVITE_INVALID');
  end if;
  if v_inv.used_at is not null then perform public.kwmt_fail('KWMT_INVITE_USED'); end if;
  if v_inv.expires_at < now() then perform public.kwmt_fail('KWMT_INVITE_EXPIRED'); end if;
  if v_inv.email is distinct from v_email then perform public.kwmt_fail('KWMT_INVITE_OTHER_EMAIL'); end if;

  if v_inv.role = 'teacher' then
    if exists (select 1 from public.teachers t where t.school_id = v_inv.school_id and t.user_id = v_user) then
      perform public.kwmt_fail('KWMT_ALREADY_LINKED');
    end if;
    update public.teachers t set user_id = v_user
     where t.id = v_inv.teacher_id and t.user_id is null and t.active;
  else
    if exists (select 1 from public.students s where s.school_id = v_inv.school_id and s.user_id = v_user) then
      perform public.kwmt_fail('KWMT_ALREADY_LINKED');
    end if;
    update public.students s set user_id = v_user
     where s.id = v_inv.student_id and s.user_id is null and s.active;
  end if;
  if not found then perform public.kwmt_fail('KWMT_INVITE_INVALID', 'cadastro inativo ou já ligado'); end if;

  insert into public.memberships (school_id, user_id, role)
  values (v_inv.school_id, v_user, v_inv.role)
  on conflict on constraint memberships_school_id_user_id_role_key do update set active = true;

  update public.invites set used_at = now(), used_by = v_user where id = v_inv.id;
  return query select v_inv.school_id, v_inv.role;
end;
$$;

-- Escolas e papéis da conta logada (o site usa para escolher o portal).
create or replace function public.get_my_contexts()
returns table (school_id uuid, school_name text, role text, teacher_id uuid, student_id uuid, timezone text)
language sql
stable
security definer
set search_path = ''
as $$
  select m.school_id, s.name, m.role,
         (select t.id from public.teachers t where t.school_id = m.school_id and t.user_id = m.user_id and m.role = 'teacher'),
         (select st.id from public.students st where st.school_id = m.school_id and st.user_id = m.user_id and m.role = 'student'),
         s.timezone
    from public.memberships m
    join public.schools s on s.id = m.school_id
   where m.user_id = auth.uid() and m.active
   order by s.name, m.role;
$$;

-- Lista de professores ativos (só id e nome) para qualquer pessoa da escola.
create or replace function public.list_school_teachers(p_school uuid)
returns table (id uuid, name text)
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not public.kwmt_has_role(p_school, array['owner', 'teacher', 'student']) then
    perform public.kwmt_fail('KWMT_NOT_MEMBER');
  end if;
  return query select t.id, t.name from public.teachers t where t.school_id = p_school and t.active order by t.name;
end;
$$;

-- ---------------------------------------------------------------- histórico
select public.kwmt_attach_standard_triggers('public.profiles');
select public.kwmt_attach_standard_triggers('public.schools');
select public.kwmt_attach_standard_triggers('public.memberships');
select public.kwmt_attach_standard_triggers('public.teachers');
select public.kwmt_attach_standard_triggers('public.students');
select public.kwmt_attach_standard_triggers('public.invites', false);

revoke all on function public.kwmt_new_invite_code() from public, anon, authenticated;
