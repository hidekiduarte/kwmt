-- KWMT migration 009: access profiles for teachers/students and student booking requests.
-- Apply only in STAGING after migrations 001 through 008 have been reviewed and applied.
-- Invite codes are one-time, email-bound, short-lived secrets. Never store the raw code.

create table if not exists public.student_accounts (
  user_id uuid primary key references auth.users(id) on delete cascade,
  school_id uuid not null references public.schools(id) on delete cascade,
  student_id uuid not null,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  unique (school_id, student_id),
  foreign key (school_id, student_id) references public.students(school_id, id) on delete cascade
);

create table if not exists public.student_access_invites (
  token_hash text primary key,
  school_id uuid not null references public.schools(id) on delete cascade,
  student_id uuid not null,
  email text not null,
  expires_at timestamptz not null,
  claimed_at timestamptz,
  created_by uuid not null references auth.users(id),
  created_at timestamptz not null default now(),
  foreign key (school_id, student_id) references public.students(school_id, id) on delete cascade
);

create table if not exists public.teacher_access_invites (
  token_hash text primary key,
  school_id uuid not null references public.schools(id) on delete cascade,
  teacher_id uuid not null,
  email text not null,
  expires_at timestamptz not null,
  claimed_at timestamptz,
  created_by uuid not null references auth.users(id),
  created_at timestamptz not null default now(),
  foreign key (school_id, teacher_id) references public.teachers(school_id, id) on delete cascade
);

create index if not exists idx_student_access_school_student
  on public.student_accounts(school_id, student_id, active);
create index if not exists idx_student_invites_student
  on public.student_access_invites(school_id, student_id, expires_at);
create index if not exists idx_teacher_invites_teacher
  on public.teacher_access_invites(school_id, teacher_id, expires_at);

alter table public.student_accounts enable row level security;
alter table public.student_access_invites enable row level security;
alter table public.teacher_access_invites enable row level security;

drop policy if exists "student reads own access link" on public.student_accounts;
create policy "student reads own access link" on public.student_accounts
  for select to authenticated using (user_id = auth.uid());
drop policy if exists "owner reads student access links" on public.student_accounts;
create policy "owner reads student access links" on public.student_accounts
  for select to authenticated using (public.is_school_owner(school_id));

revoke all on public.student_accounts, public.student_access_invites, public.teacher_access_invites from anon;
grant select on public.student_accounts to authenticated;

create or replace function public.is_linked_student(target_student uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.student_accounts a
    where a.student_id = target_student
      and a.user_id = auth.uid()
      and a.active = true
  );
$$;
revoke all on function public.is_linked_student(uuid) from public, anon;
grant execute on function public.is_linked_student(uuid) to authenticated;

create or replace function public.create_student_access_invite(target_student uuid, student_email text)
returns text
language plpgsql security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_school_id uuid;
  v_code text;
begin
  if v_user_id is null then raise exception 'Authentication required'; end if;
  if nullif(trim(student_email), '') is null or position('@' in student_email) < 2 then
    raise exception 'A valid student email is required';
  end if;

  select m.school_id into v_school_id
  from public.school_members m
  where m.user_id = v_user_id and m.role = 'owner' and m.active = true
  order by m.created_at limit 1;
  if v_school_id is null then raise exception 'Active school owner membership required'; end if;
  if (select count(*) from public.school_members m where m.user_id = v_user_id and m.role = 'owner' and m.active = true) <> 1 then
    raise exception 'Multiple owner schools are not supported by this operation';
  end if;
  if not exists (select 1 from public.students s where s.id = target_student and s.school_id = v_school_id) then
    raise exception 'Student not found for this school';
  end if;
  if exists (select 1 from public.student_accounts a where a.student_id = target_student and a.active = true) then
    raise exception 'This student already has an active app account';
  end if;

  v_code := upper(encode(extensions.gen_random_bytes(6), 'hex'));
  insert into public.student_access_invites(token_hash, school_id, student_id, email, expires_at, created_by)
  values (encode(extensions.digest(v_code, 'sha256'), 'hex'), v_school_id, target_student,
          lower(trim(student_email)), now() + interval '7 days', v_user_id);
  return v_code;
end;
$$;

create or replace function public.claim_student_access(invite_code text)
returns jsonb
language plpgsql security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_email text := lower(trim(coalesce(auth.jwt() ->> 'email', '')));
  v_invite public.student_access_invites%rowtype;
begin
  if v_user_id is null then raise exception 'Authentication required'; end if;
  if nullif(trim(invite_code), '') is null then raise exception 'Student invitation code is required'; end if;

  select * into v_invite
  from public.student_access_invites i
  where i.token_hash = encode(extensions.digest(upper(trim(invite_code)), 'sha256'), 'hex')
    and i.claimed_at is null and i.expires_at > now()
  for update;
  if not found then raise exception 'Invitation code is invalid, expired or already used'; end if;
  if v_invite.email <> v_email then raise exception 'Sign in with the same email address that received the invitation'; end if;
  if exists (select 1 from public.student_accounts a where a.user_id = v_user_id or a.student_id = v_invite.student_id) then
    raise exception 'This account or student already has an app link';
  end if;

  insert into public.student_accounts(user_id, school_id, student_id)
  values (v_user_id, v_invite.school_id, v_invite.student_id);
  update public.student_access_invites set claimed_at = now()
  where token_hash = v_invite.token_hash;

  return jsonb_build_object('school_id', v_invite.school_id, 'student_id', v_invite.student_id);
end;
$$;

create or replace function public.create_teacher_access_invite(target_teacher uuid, teacher_email text)
returns text
language plpgsql security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_school_id uuid;
  v_code text;
begin
  if v_user_id is null then raise exception 'Authentication required'; end if;
  if nullif(trim(teacher_email), '') is null or position('@' in teacher_email) < 2 then
    raise exception 'A valid teacher email is required';
  end if;
  select m.school_id into v_school_id
  from public.school_members m
  where m.user_id = v_user_id and m.role = 'owner' and m.active = true
  order by m.created_at limit 1;
  if v_school_id is null then raise exception 'Active school owner membership required'; end if;
  if (select count(*) from public.school_members m where m.user_id = v_user_id and m.role = 'owner' and m.active = true) <> 1 then
    raise exception 'Multiple owner schools are not supported by this operation';
  end if;
  if not exists (select 1 from public.teachers t where t.id = target_teacher and t.school_id = v_school_id and t.active = true) then
    raise exception 'Active teacher not found for this school';
  end if;
  if exists (select 1 from public.teachers t where t.id = target_teacher and t.user_id is not null) then
    raise exception 'This teacher already has a linked app account';
  end if;

  v_code := upper(encode(extensions.gen_random_bytes(6), 'hex'));
  insert into public.teacher_access_invites(token_hash, school_id, teacher_id, email, expires_at, created_by)
  values (encode(extensions.digest(v_code, 'sha256'), 'hex'), v_school_id, target_teacher,
          lower(trim(teacher_email)), now() + interval '7 days', v_user_id);
  return v_code;
end;
$$;

create or replace function public.claim_teacher_access(invite_code text)
returns jsonb
language plpgsql security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_email text := lower(trim(coalesce(auth.jwt() ->> 'email', '')));
  v_invite public.teacher_access_invites%rowtype;
begin
  if v_user_id is null then raise exception 'Authentication required'; end if;
  if nullif(trim(invite_code), '') is null then raise exception 'Teacher invitation code is required'; end if;
  select * into v_invite
  from public.teacher_access_invites i
  where i.token_hash = encode(extensions.digest(upper(trim(invite_code)), 'sha256'), 'hex')
    and i.claimed_at is null and i.expires_at > now()
  for update;
  if not found then raise exception 'Invitation code is invalid, expired or already used'; end if;
  if v_invite.email <> v_email then raise exception 'Sign in with the same email address that received the invitation'; end if;
  if exists (select 1 from public.teachers t where t.user_id = v_user_id) then
    raise exception 'This account is already linked to a teacher';
  end if;

  update public.teachers set user_id = v_user_id
  where id = v_invite.teacher_id and school_id = v_invite.school_id and user_id is null;
  if not found then raise exception 'Teacher profile is no longer available for this invitation'; end if;

  insert into public.school_members(school_id, user_id, role, active)
  values (v_invite.school_id, v_user_id, 'teacher', true)
  on conflict (school_id, user_id) do update set role = 'teacher', active = true;

  update public.teacher_access_invites set claimed_at = now()
  where token_hash = v_invite.token_hash;
  return jsonb_build_object('school_id', v_invite.school_id, 'teacher_id', v_invite.teacher_id);
end;
$$;

revoke all on function public.create_student_access_invite(uuid, text) from public, anon;
revoke all on function public.claim_student_access(text) from public, anon;
revoke all on function public.create_teacher_access_invite(uuid, text) from public, anon;
revoke all on function public.claim_teacher_access(text) from public, anon;
grant execute on function public.create_student_access_invite(uuid, text) to authenticated;
grant execute on function public.claim_student_access(text) to authenticated;
grant execute on function public.create_teacher_access_invite(uuid, text) to authenticated;
grant execute on function public.claim_teacher_access(text) to authenticated;

-- Add narrowly scoped read access for each profile. These policies are additive:
-- the school owner and assigned teacher policies remain in effect.
drop policy if exists "student reads own profile" on public.students;
create policy "student reads own profile" on public.students
  for select to authenticated using (public.is_linked_student(id));

drop policy if exists "student reads own packages" on public.student_packages;
create policy "student reads own packages" on public.student_packages
  for select to authenticated using (public.is_linked_student(student_id));

drop policy if exists "student reads own lessons" on public.lessons;
create policy "student reads own lessons" on public.lessons
  for select to authenticated using (public.is_linked_student(student_id));

drop policy if exists "student reads active teachers" on public.teachers;
create policy "student reads active teachers" on public.teachers
  for select to authenticated using (
    active = true and exists (
      select 1 from public.student_accounts a
      where a.school_id = teachers.school_id and a.user_id = auth.uid() and a.active = true
    )
  );

drop policy if exists "student reads active lesson types" on public.lesson_types;
create policy "student reads active lesson types" on public.lesson_types
  for select to authenticated using (
    active = true and exists (
      select 1 from public.student_accounts a
      where a.school_id = lesson_types.school_id and a.user_id = auth.uid() and a.active = true
    )
  );

drop policy if exists "student reads active locations" on public.school_locations;
create policy "student reads active locations" on public.school_locations
  for select to authenticated using (
    active = true and exists (
      select 1 from public.student_accounts a
      where a.school_id = school_locations.school_id and a.user_id = auth.uid() and a.active = true
    )
  );

drop policy if exists "student reads active package offers" on public.package_offers;
create policy "student reads active package offers" on public.package_offers
  for select to authenticated using (
    active = true and exists (
      select 1 from public.student_accounts a
      where a.school_id = package_offers.school_id and a.user_id = auth.uid() and a.active = true
    )
  );

create table if not exists public.booking_requests (
  id uuid primary key default gen_random_uuid(),
  school_id uuid not null references public.schools(id) on delete cascade,
  student_id uuid not null,
  teacher_id uuid not null,
  lesson_type_id uuid not null,
  location_id uuid not null,
  student_package_id uuid,
  starts_at timestamptz not null,
  ends_at timestamptz not null,
  note text,
  status text not null default 'pending'
    check (status in ('pending','approved','rejected','cancelled')),
  reviewed_by uuid references auth.users(id),
  reviewed_at timestamptz,
  review_note text,
  lesson_id uuid,
  created_at timestamptz not null default now(),
  check (ends_at > starts_at),
  unique (school_id, id),
  foreign key (school_id, student_id) references public.students(school_id, id),
  foreign key (school_id, teacher_id) references public.teachers(school_id, id),
  foreign key (school_id, lesson_type_id) references public.lesson_types(school_id, id),
  foreign key (school_id, location_id) references public.school_locations(school_id, id),
  foreign key (school_id, student_package_id) references public.student_packages(school_id, id),
  foreign key (school_id, lesson_id) references public.lessons(school_id, id)
);

create index if not exists idx_booking_requests_student
  on public.booking_requests(school_id, student_id, created_at desc);
create index if not exists idx_booking_requests_staff
  on public.booking_requests(school_id, teacher_id, status, starts_at);

alter table public.booking_requests enable row level security;
revoke all on public.booking_requests from anon;
grant select on public.booking_requests to authenticated;

drop policy if exists "students read own booking requests" on public.booking_requests;
create policy "students read own booking requests" on public.booking_requests
  for select to authenticated using (public.is_linked_student(student_id));
drop policy if exists "owners read school booking requests" on public.booking_requests;
create policy "owners read school booking requests" on public.booking_requests
  for select to authenticated using (public.is_school_owner(school_id));
drop policy if exists "assigned teachers read booking requests" on public.booking_requests;
create policy "assigned teachers read booking requests" on public.booking_requests
  for select to authenticated using (public.is_assigned_teacher(teacher_id));

create or replace function public.request_student_booking(
  p_teacher_id uuid,
  p_lesson_type_id uuid,
  p_location_id uuid,
  p_starts_at timestamptz,
  p_student_package_id uuid default null,
  p_note text default null
)
returns jsonb
language plpgsql security definer
set search_path = ''
as $$
declare
  v_account public.student_accounts%rowtype;
  v_duration integer;
  v_ends_at timestamptz;
  v_request_id uuid;
  v_package public.student_packages%rowtype;
begin
  select * into v_account from public.student_accounts a
  where a.user_id = auth.uid() and a.active = true;
  if not found then raise exception 'Active student app account required'; end if;
  if p_starts_at is null or p_starts_at <= now() then raise exception 'Choose a future date and time'; end if;

  if not exists (select 1 from public.teachers t where t.id = p_teacher_id and t.school_id = v_account.school_id and t.active = true and t.user_id is not null) then
    -- A school may allow unlinked teachers to receive bookings too; this version requires an active team member.
    if not exists (select 1 from public.teachers t where t.id = p_teacher_id and t.school_id = v_account.school_id and t.active = true) then
      raise exception 'Selected teacher is not active in this school';
    end if;
  end if;
  select lt.duration_minutes into v_duration
  from public.lesson_types lt
  where lt.id = p_lesson_type_id and lt.school_id = v_account.school_id and lt.active = true;
  if not found then raise exception 'Selected lesson type is not active'; end if;
  if not exists (select 1 from public.school_locations l where l.id = p_location_id and l.school_id = v_account.school_id and l.active = true) then
    raise exception 'Selected service location is not active';
  end if;

  v_ends_at := p_starts_at + make_interval(mins => v_duration);
  if p_student_package_id is not null then
    select * into v_package from public.student_packages sp
    where sp.id = p_student_package_id and sp.school_id = v_account.school_id and sp.student_id = v_account.student_id
    for update;
    if not found or v_package.status <> 'active'
       or (v_package.expires_at is not null and v_package.expires_at <= now())
       or v_package.lessons_used >= v_package.lessons_purchased then
      raise exception 'Selected package is unavailable or has no remaining lessons';
    end if;
    if v_package.expires_at is not null and v_ends_at > v_package.expires_at then
      raise exception 'Requested lesson ends after the package expiration date';
    end if;
  end if;

  insert into public.booking_requests(
    school_id, student_id, teacher_id, lesson_type_id, location_id, student_package_id,
    starts_at, ends_at, note
  ) values (
    v_account.school_id, v_account.student_id, p_teacher_id, p_lesson_type_id, p_location_id,
    p_student_package_id, p_starts_at, v_ends_at, nullif(trim(coalesce(p_note, '')), '')
  ) returning id into v_request_id;

  return jsonb_build_object('request_id', v_request_id, 'starts_at', p_starts_at, 'ends_at', v_ends_at, 'status', 'pending');
end;
$$;

create or replace function public.review_student_booking_request(
  p_request_id uuid,
  p_approve boolean,
  p_note text default null
)
returns jsonb
language plpgsql security definer
set search_path = ''
as $$
declare
  v_request public.booking_requests%rowtype;
  v_lesson_id uuid;
begin
  select * into v_request from public.booking_requests r
  where r.id = p_request_id
  for update;
  if not found then raise exception 'Booking request not found'; end if;
  if not public.is_school_owner(v_request.school_id)
     and not public.is_assigned_teacher(v_request.teacher_id) then
    raise exception 'Not authorized to review this booking request';
  end if;
  if v_request.status <> 'pending' then raise exception 'This booking request has already been reviewed'; end if;

  if p_approve then
    insert into public.lessons(
      school_id, student_id, teacher_id, starts_at, ends_at, status,
      lesson_type_id, student_package_id, location_id
    ) values (
      v_request.school_id, v_request.student_id, v_request.teacher_id,
      v_request.starts_at, v_request.ends_at, 'scheduled',
      v_request.lesson_type_id, v_request.student_package_id, v_request.location_id
    ) returning id into v_lesson_id;

    update public.booking_requests
    set status = 'approved', lesson_id = v_lesson_id,
        reviewed_by = auth.uid(), reviewed_at = now(),
        review_note = nullif(trim(coalesce(p_note, '')), '')
    where id = p_request_id;
  else
    update public.booking_requests
    set status = 'rejected', reviewed_by = auth.uid(), reviewed_at = now(),
        review_note = nullif(trim(coalesce(p_note, '')), '')
    where id = p_request_id;
  end if;

  return jsonb_build_object('request_id', p_request_id, 'status', case when p_approve then 'approved' else 'rejected' end, 'lesson_id', v_lesson_id);
end;
$$;

revoke all on function public.request_student_booking(uuid, uuid, uuid, timestamptz, uuid, text) from public, anon;
revoke all on function public.review_student_booking_request(uuid, boolean, text) from public, anon;
grant execute on function public.request_student_booking(uuid, uuid, uuid, timestamptz, uuid, text) to authenticated;
grant execute on function public.review_student_booking_request(uuid, boolean, text) to authenticated;


-- Teachers need read-only operational context for their own school portal.
drop policy if exists "active teachers read lesson types" on public.lesson_types;
create policy "active teachers read lesson types" on public.lesson_types
  for select to authenticated using (
    active = true and exists (
      select 1 from public.teachers t
      where t.school_id = lesson_types.school_id
        and t.user_id = auth.uid() and t.active = true
    )
  );

drop policy if exists "active teachers read service locations" on public.school_locations;
create policy "active teachers read service locations" on public.school_locations
  for select to authenticated using (
    active = true and exists (
      select 1 from public.school_members m
      where m.school_id = school_locations.school_id
        and m.user_id = auth.uid() and m.role = 'teacher' and m.active = true
    )
  );
