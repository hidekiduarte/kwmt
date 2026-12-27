-- KWMT · base nova · 005_agenda
-- SESSÕES: o horário no calendário (professor, modalidade, local, vagas).
-- PARTICIPAÇÕES: um aluno numa sessão (pendente, confirmada, cancelada, recusada,
-- presente ou falta). As travas ficam no banco, então nem dois cliques ao mesmo
-- tempo conseguem marcar o professor ou o aluno em dois lugares, ou lotar a aula.
-- As ações (reservar, cancelar, remarcar, presença) ficam na 008.

-- ---------------------------------------------------------------- sessões
create table if not exists public.sessions (
  id uuid primary key default gen_random_uuid(),
  school_id uuid not null references public.schools (id) on delete cascade,
  teacher_id uuid not null,
  lesson_type_id uuid not null,
  location_id uuid,
  starts_at timestamptz not null,
  ends_at timestamptz not null,
  capacity int not null check (capacity between 1 and 100),
  status text not null default 'scheduled' check (status in ('scheduled', 'cancelled', 'completed')),
  cancel_reason text check (cancel_reason is null or length(cancel_reason) <= 200),
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (school_id, id),
  foreign key (school_id, teacher_id) references public.teachers (school_id, id),
  foreign key (school_id, lesson_type_id) references public.lesson_types (school_id, id),
  foreign key (school_id, location_id) references public.locations (school_id, id),
  check (ends_at > starts_at and ends_at - starts_at <= interval '8 hours')
);
-- Trava 1: o mesmo professor não pode ter duas sessões no mesmo horário.
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'sessions_teacher_no_overlap') then
    alter table public.sessions add constraint sessions_teacher_no_overlap
      exclude using gist (teacher_id with =, tstzrange(starts_at, ends_at) with &&)
      where (status <> 'cancelled');
  end if;
end $$;
create index if not exists idx_sessions_school_time on public.sessions (school_id, starts_at);
alter table public.sessions enable row level security;

-- ---------------------------------------------------------------- participações
create table if not exists public.participations (
  id uuid primary key default gen_random_uuid(),
  school_id uuid not null,
  session_id uuid not null,
  student_id uuid not null,
  status text not null check (status in ('pending', 'confirmed', 'cancelled', 'rejected', 'attended', 'no_show')),
  -- Pacote usado (nulo = aula avulsa). A ligação com a tabela de pacotes vem na 006.
  package_id uuid,
  -- Valor da aula avulsa guardado na hora da reserva (0 quando usa pacote).
  price numeric(10, 2) not null default 0 check (price >= 0),
  note text check (note is null or length(note) <= 500),
  review_note text check (review_note is null or length(review_note) <= 500),
  requested_by uuid default auth.uid(),
  decided_by uuid,
  decided_at timestamptz,
  cancelled_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (school_id, id),
  foreign key (school_id, session_id) references public.sessions (school_id, id) on delete cascade,
  foreign key (school_id, student_id) references public.students (school_id, id)
);
-- O aluno aparece no máximo uma vez (ativa) em cada sessão.
create unique index if not exists uq_participations_active
  on public.participations (session_id, student_id)
  where status in ('pending', 'confirmed', 'attended', 'no_show');
create index if not exists idx_participations_student on public.participations (student_id, status);
alter table public.participations enable row level security;

-- Status que ocupam vaga e horário.
create or replace function public.kwmt_participation_holds(p_status text)
returns boolean
language sql
immutable
set search_path = ''
as $$ select p_status in ('pending', 'confirmed', 'attended', 'no_show'); $$;

-- Trava 2 e 3: aluno sem dois horários sobrepostos e sessão sem passar da lotação.
create or replace function public.kwmt_check_participation()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_session public.sessions%rowtype;
  v_taken int;
begin
  if not public.kwmt_participation_holds(new.status) then
    return new;
  end if;
  if tg_op = 'UPDATE' and public.kwmt_participation_holds(old.status) and old.session_id = new.session_id then
    return new;  -- já ocupava este lugar; só mudou entre pendente/confirmada/presença
  end if;

  -- Fila única por aluno e por sessão: pedidos simultâneos esperam um ao outro.
  perform pg_advisory_xact_lock(hashtextextended('kwmt-student-' || new.student_id::text, 0));
  select * into v_session from public.sessions where id = new.session_id for update;
  if v_session.status <> 'scheduled' then
    perform public.kwmt_fail('KWMT_SESSION_NOT_OPEN');
  end if;

  select count(*) into v_taken
    from public.participations p
   where p.session_id = new.session_id and p.id <> new.id and public.kwmt_participation_holds(p.status);
  if v_taken >= v_session.capacity then
    perform public.kwmt_fail('KWMT_SESSION_FULL', 'Não há mais vagas nesta aula.');
  end if;

  if exists (
    select 1
      from public.participations p
      join public.sessions s on s.id = p.session_id
     where p.student_id = new.student_id
       and p.id <> new.id
       and public.kwmt_participation_holds(p.status)
       and s.status <> 'cancelled'
       and tstzrange(s.starts_at, s.ends_at) && tstzrange(v_session.starts_at, v_session.ends_at)
  ) then
    perform public.kwmt_fail('KWMT_STUDENT_BUSY', 'O aluno já tem outra aula nesse horário.');
  end if;
  return new;
end;
$$;
revoke all on function public.kwmt_check_participation() from public, anon, authenticated;

drop trigger if exists trg_participations_check on public.participations;
create trigger trg_participations_check
before insert or update of status, session_id, student_id on public.participations
for each row execute function public.kwmt_check_participation();

-- Uma sessão não pode encolher para menos vagas do que alunos já marcados,
-- nem mudar de horário se isso deixar algum aluno em dois lugares.
create or replace function public.kwmt_check_session_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.status = 'cancelled' then
    return new;
  end if;
  if new.capacity < (select count(*) from public.participations p
                      where p.session_id = new.id and public.kwmt_participation_holds(p.status)) then
    perform public.kwmt_fail('KWMT_CAPACITY_BELOW_BOOKED', 'Há mais alunos marcados do que vagas.');
  end if;
  if (new.starts_at, new.ends_at) is distinct from (old.starts_at, old.ends_at) and exists (
    select 1
      from public.participations mine
      join public.participations other on other.student_id = mine.student_id and other.session_id <> mine.session_id
      join public.sessions s on s.id = other.session_id
     where mine.session_id = new.id
       and public.kwmt_participation_holds(mine.status)
       and public.kwmt_participation_holds(other.status)
       and s.status <> 'cancelled'
       and tstzrange(s.starts_at, s.ends_at) && tstzrange(new.starts_at, new.ends_at)
  ) then
    perform public.kwmt_fail('KWMT_STUDENT_BUSY', 'Algum aluno desta aula já tem outra aula no novo horário.');
  end if;
  return new;
end;
$$;
revoke all on function public.kwmt_check_session_change() from public, anon, authenticated;

drop trigger if exists trg_sessions_check on public.sessions;
create trigger trg_sessions_check
before update of capacity, starts_at, ends_at, status on public.sessions
for each row execute function public.kwmt_check_session_change();

-- ---------------------------------------------------------------- leitura (RLS)
-- A conta logada é o professor desta sessão? / é aluno participante?
create or replace function public.kwmt_is_session_teacher(p_session uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.sessions s join public.teachers t on t.id = s.teacher_id
     where s.id = p_session and t.user_id = auth.uid() and t.active
  );
$$;

create or replace function public.kwmt_is_session_student(p_session uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.participations p join public.students st on st.id = p.student_id
     where p.session_id = p_session and st.user_id = auth.uid() and st.active
  );
$$;

-- Ajudantes sem RLS (evitam regras de leitura consultando umas às outras em círculo).
create or replace function public.kwmt_is_my_student(p_student uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.students st where st.id = p_student and st.user_id = auth.uid() and st.active);
$$;

create or replace function public.kwmt_teacher_has_student(p_student uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
      from public.participations p
      join public.sessions s on s.id = p.session_id
      join public.teachers t on t.id = s.teacher_id
     where p.student_id = p_student and t.user_id = auth.uid() and t.active
  );
$$;

drop policy if exists sessions_select on public.sessions;
create policy sessions_select on public.sessions
  for select to authenticated
  using (
    public.kwmt_has_role(school_id, array['owner'])
    or public.kwmt_is_session_teacher(id)
    or public.kwmt_is_session_student(id)
  );

drop policy if exists participations_select on public.participations;
create policy participations_select on public.participations
  for select to authenticated
  using (
    public.kwmt_has_role(school_id, array['owner'])
    or public.kwmt_is_session_teacher(session_id)
    or public.kwmt_is_my_student(student_id)
  );

-- O professor passa a ver os alunos das próprias aulas (nome e contato para avisos).
drop policy if exists students_select_by_teacher on public.students;
create policy students_select_by_teacher on public.students
  for select to authenticated
  using (public.kwmt_teacher_has_student(id));

select public.kwmt_attach_standard_triggers('public.sessions');
select public.kwmt_attach_standard_triggers('public.participations');
