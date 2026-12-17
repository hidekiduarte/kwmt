-- KWMT migration 010: correções da revisão técnica (P1–P5) e endurecimento de privilégios.
-- Aplicar somente no STAGING, depois das migrations 001 a 009, num banco reconstruído do zero.
-- Mensagens voltadas ao usuário ficam em português; o frontend as exibe como vieram.
--
-- Resumo:
--   P1  Remove hourly_rate/half_hour_rate de teachers (colunas legadas, sem uso no frontend)
--       e fixa privilégios por coluna; aluno e professor só enxergam id/nome/status.
--   P2  Resgatar convite de professor não rebaixa o proprietário; a escola nunca fica sem
--       proprietário ativo; proprietário que também dá aula é reconhecido como professor.
--   P3  Professor lê o nome do aluno que lhe enviou solicitação, mesmo sem aula marcada.
--   P4  Créditos: agendar/aprovar não ultrapassa o saldo do pacote (usadas + agendadas);
--       a solicitação também reserva crédito enquanto está pendente.
--   P5  Conflito de horário devolve mensagem clara em português, em todos os caminhos.
--   +   Revoga privilégios padrão do Supabase que as migrations anteriores não removiam
--       (UPDATE/DELETE/TRUNCATE para authenticated, acesso de anon, EXECUTE de anon).

-- ---------------------------------------------------------------------------
-- P1: valores de remuneração fora da tabela teachers
-- ---------------------------------------------------------------------------
-- Repasses são configurados em teacher_payout_rules (somente proprietário).
-- As colunas antigas não têm uso no frontend e o banco é reconstruído vazio.
alter table public.teachers drop column if exists hourly_rate;
alter table public.teachers drop column if exists half_hour_rate;

revoke all on public.teachers from anon, authenticated;
grant select (id, school_id, user_id, name, active, created_at) on public.teachers to authenticated;
grant update (name, active) on public.teachers to authenticated;
grant delete on public.teachers to authenticated;
-- Inserção de professores somente pela RPC create_school_teacher (SECURITY DEFINER).

-- ---------------------------------------------------------------------------
-- P2: proteção do papel de proprietário
-- ---------------------------------------------------------------------------
-- Um proprietário que também dá aulas mantém role = 'owner' e é aceito como professor.
create or replace function public.is_assigned_teacher(target_teacher uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.teachers t
    join public.school_members m
      on m.school_id = t.school_id and m.user_id = t.user_id
    where t.id = target_teacher
      and t.user_id = auth.uid()
      and t.active = true
      and m.role in ('teacher', 'owner')
      and m.active = true
  );
$$;

-- A escola nunca pode ficar sem proprietário ativo (rebaixar, desativar ou remover o último).
create or replace function public.guard_last_school_owner()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if old.role <> 'owner' or old.active is not true then
    return case when tg_op = 'DELETE' then old else new end;
  end if;

  if tg_op = 'UPDATE' and new.role = 'owner' and new.active = true
     and new.school_id = old.school_id and new.user_id = old.user_id then
    return new;
  end if;

  -- Exclusão em cascata da própria escola continua permitida.
  if tg_op = 'DELETE' and not exists (select 1 from public.schools s where s.id = old.school_id) then
    return old;
  end if;

  if not exists (
    select 1 from public.school_members m
    where m.school_id = old.school_id
      and m.id <> old.id
      and m.role = 'owner'
      and m.active = true
  ) then
    raise exception 'A escola precisa ter pelo menos um proprietário ativo. Adicione outro proprietário antes de alterar este acesso.'
      using errcode = 'P0001';
  end if;

  return case when tg_op = 'DELETE' then old else new end;
end;
$$;

revoke all on function public.guard_last_school_owner() from public, anon, authenticated;
drop trigger if exists trg_guard_last_school_owner on public.school_members;
create trigger trg_guard_last_school_owner
before update or delete on public.school_members
for each row execute function public.guard_last_school_owner();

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
  if v_user_id is null then raise exception 'Entre na sua conta para usar o convite.'; end if;
  if nullif(trim(invite_code), '') is null then raise exception 'Informe o código do convite de professor.'; end if;

  select * into v_invite
  from public.teacher_access_invites i
  where i.token_hash = encode(extensions.digest(upper(trim(invite_code)), 'sha256'), 'hex')
    and i.claimed_at is null and i.expires_at > now()
  for update;
  if not found then raise exception 'Código de convite inválido, expirado ou já utilizado.'; end if;
  if v_invite.email <> v_email then
    raise exception 'Entre com o mesmo e-mail que recebeu o convite.';
  end if;
  if exists (select 1 from public.teachers t where t.user_id = v_user_id and t.school_id = v_invite.school_id) then
    raise exception 'Esta conta já está vinculada a um professor desta escola.';
  end if;

  update public.teachers set user_id = v_user_id
  where id = v_invite.teacher_id and school_id = v_invite.school_id and user_id is null;
  if not found then raise exception 'Este cadastro de professor não está mais disponível para o convite.'; end if;

  -- Nunca rebaixa um proprietário: o papel 'owner' é preservado.
  insert into public.school_members(school_id, user_id, role, active)
  values (v_invite.school_id, v_user_id, 'teacher', true)
  on conflict (school_id, user_id) do update
    set role = case when public.school_members.role = 'owner' then 'owner' else 'teacher' end,
        active = true;

  update public.teacher_access_invites set claimed_at = now()
  where token_hash = v_invite.token_hash;

  return jsonb_build_object('school_id', v_invite.school_id, 'teacher_id', v_invite.teacher_id);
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
  if v_user_id is null then raise exception 'Entre na sua conta para usar o convite.'; end if;
  if nullif(trim(invite_code), '') is null then raise exception 'Informe o código do convite de aluno.'; end if;

  select * into v_invite
  from public.student_access_invites i
  where i.token_hash = encode(extensions.digest(upper(trim(invite_code)), 'sha256'), 'hex')
    and i.claimed_at is null and i.expires_at > now()
  for update;
  if not found then raise exception 'Código de convite inválido, expirado ou já utilizado.'; end if;
  if v_invite.email <> v_email then
    raise exception 'Entre com o mesmo e-mail que recebeu o convite.';
  end if;
  if exists (select 1 from public.student_accounts a where a.user_id = v_user_id or a.student_id = v_invite.student_id) then
    raise exception 'Esta conta ou este aluno já possui acesso ao aplicativo.';
  end if;

  insert into public.student_accounts(user_id, school_id, student_id)
  values (v_user_id, v_invite.school_id, v_invite.student_id);
  update public.student_access_invites set claimed_at = now()
  where token_hash = v_invite.token_hash;

  return jsonb_build_object('school_id', v_invite.school_id, 'student_id', v_invite.student_id);
end;
$$;

-- ---------------------------------------------------------------------------
-- P3: professor lê o aluno que lhe enviou solicitação
-- ---------------------------------------------------------------------------
drop policy if exists "assigned teachers read requesting students" on public.students;
create policy "assigned teachers read requesting students" on public.students
  for select to authenticated using (
    exists (
      select 1 from public.booking_requests r
      where r.school_id = students.school_id
        and r.student_id = students.id
        and public.is_assigned_teacher(r.teacher_id)
    )
  );

-- ---------------------------------------------------------------------------
-- P5: disponibilidade do professor com mensagem clara (todos os caminhos de escrita)
-- ---------------------------------------------------------------------------
-- A constraint lessons_teacher_no_overlap continua sendo a garantia final contra
-- corridas; este gatilho só antecipa o erro com uma mensagem compreensível.
create or replace function public.validate_lesson_teacher_availability()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.status <> 'scheduled' then
    return new;
  end if;

  if exists (
    select 1 from public.lessons l
    where l.teacher_id = new.teacher_id
      and l.status = 'scheduled'
      and l.id <> new.id
      and tstzrange(l.starts_at, l.ends_at, '[)') && tstzrange(new.starts_at, new.ends_at, '[)')
  ) then
    raise exception 'Este professor já tem uma aula nesse horário. Escolha outro horário.'
      using errcode = '23P01';
  end if;

  return new;
end;
$$;

revoke all on function public.validate_lesson_teacher_availability() from public, anon, authenticated;
drop trigger if exists trg_validate_lesson_teacher_availability on public.lessons;
create trigger trg_validate_lesson_teacher_availability
before insert or update of teacher_id, status, starts_at, ends_at on public.lessons
for each row execute function public.validate_lesson_teacher_availability();

-- ---------------------------------------------------------------------------
-- P4: créditos do pacote no momento de agendar (não só na conclusão)
-- ---------------------------------------------------------------------------
-- Regra: aulas já usadas + aulas agendadas do pacote nunca passam do total comprado.
-- O lock da linha do pacote serializa agendamentos concorrentes.
create or replace function public.validate_scheduled_lesson_package()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_package public.student_packages%rowtype;
  v_other_scheduled integer;
begin
  if new.status <> 'scheduled' or new.student_package_id is null then
    return new;
  end if;

  select * into v_package
  from public.student_packages sp
  where sp.school_id = new.school_id
    and sp.id = new.student_package_id
  for update;

  if not found then
    raise exception 'Pacote do aluno não encontrado nesta escola.';
  end if;

  if v_package.student_id is distinct from new.student_id then
    raise exception 'O pacote selecionado não pertence a este aluno.';
  end if;

  if v_package.status is distinct from 'active' then
    raise exception 'Este pacote não está ativo para novos agendamentos.';
  end if;

  if v_package.expires_at is not null and v_package.expires_at <= now() then
    raise exception 'Este pacote está vencido. Selecione outro pacote válido.';
  end if;

  if v_package.expires_at is not null and new.ends_at > v_package.expires_at then
    raise exception 'A aula termina depois da validade do pacote.';
  end if;

  select count(*)::integer into v_other_scheduled
  from public.lessons l
  where l.school_id = new.school_id
    and l.student_package_id = new.student_package_id
    and l.status = 'scheduled'
    and l.id <> new.id;

  if v_package.lessons_used + v_other_scheduled + 1 > v_package.lessons_purchased then
    raise exception 'Este pacote não tem créditos disponíveis: % usada(s) e % agendada(s) de % aula(s).',
      v_package.lessons_used, v_other_scheduled, v_package.lessons_purchased;
  end if;

  return new;
end;
$$;

revoke all on function public.validate_scheduled_lesson_package() from public, anon, authenticated;
-- O gatilho trg_validate_scheduled_lesson_package (migration 003) continua apontando para esta função.

-- Solicitação do aluno: reserva crédito enquanto está pendente e antecipa conflito de horário.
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
  v_scheduled integer;
  v_pending integer;
begin
  select * into v_account from public.student_accounts a
  where a.user_id = auth.uid() and a.active = true;
  if not found then raise exception 'É preciso ter uma conta de aluno ativa para solicitar aulas.'; end if;
  if p_starts_at is null or p_starts_at <= now() then
    raise exception 'Escolha uma data e um horário futuros.';
  end if;

  if not exists (
    select 1 from public.teachers t
    where t.id = p_teacher_id and t.school_id = v_account.school_id and t.active = true
  ) then
    raise exception 'O professor escolhido não está ativo nesta escola.';
  end if;

  select lt.duration_minutes into v_duration
  from public.lesson_types lt
  where lt.id = p_lesson_type_id and lt.school_id = v_account.school_id and lt.active = true;
  if not found then raise exception 'A modalidade escolhida não está ativa.'; end if;

  if not exists (
    select 1 from public.school_locations l
    where l.id = p_location_id and l.school_id = v_account.school_id and l.active = true
  ) then
    raise exception 'O local escolhido não está ativo.';
  end if;

  v_ends_at := p_starts_at + make_interval(mins => v_duration);

  if exists (
    select 1 from public.lessons l
    where l.teacher_id = p_teacher_id
      and l.status = 'scheduled'
      and tstzrange(l.starts_at, l.ends_at, '[)') && tstzrange(p_starts_at, v_ends_at, '[)')
  ) then
    raise exception 'Este horário não está disponível para o professor escolhido. Escolha outro horário.';
  end if;

  if p_student_package_id is not null then
    select * into v_package from public.student_packages sp
    where sp.id = p_student_package_id
      and sp.school_id = v_account.school_id
      and sp.student_id = v_account.student_id
    for update;

    if not found or v_package.status <> 'active'
       or (v_package.expires_at is not null and v_package.expires_at <= now()) then
      raise exception 'O pacote escolhido não está disponível.';
    end if;

    if v_package.expires_at is not null and v_ends_at > v_package.expires_at then
      raise exception 'A aula solicitada termina depois da validade do pacote.';
    end if;

    select count(*)::integer into v_scheduled
    from public.lessons l
    where l.school_id = v_account.school_id
      and l.student_package_id = p_student_package_id
      and l.status = 'scheduled';

    select count(*)::integer into v_pending
    from public.booking_requests r
    where r.school_id = v_account.school_id
      and r.student_package_id = p_student_package_id
      and r.status = 'pending';

    if v_package.lessons_used + v_scheduled + v_pending + 1 > v_package.lessons_purchased then
      raise exception 'Este pacote não tem créditos disponíveis: % usada(s), % agendada(s) e % pendente(s) de % aula(s).',
        v_package.lessons_used, v_scheduled, v_pending, v_package.lessons_purchased;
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
  if auth.uid() is null then raise exception 'Entre na sua conta para responder solicitações.'; end if;
  if p_approve is null then raise exception 'Informe se a solicitação será aceita ou recusada.'; end if;

  select * into v_request from public.booking_requests r
  where r.id = p_request_id
  for update;
  if not found then raise exception 'Solicitação não encontrada.'; end if;

  if not public.is_school_owner(v_request.school_id)
     and not public.is_assigned_teacher(v_request.teacher_id) then
    raise exception 'Sua conta não pode responder esta solicitação.';
  end if;
  if v_request.status <> 'pending' then
    raise exception 'Esta solicitação já foi respondida.';
  end if;

  if p_approve then
    if v_request.starts_at <= now() then
      raise exception 'O horário desta solicitação já passou. Recuse-a e peça ao aluno um novo horário.';
    end if;

    begin
      insert into public.lessons(
        school_id, student_id, teacher_id, starts_at, ends_at, status,
        lesson_type_id, student_package_id, location_id
      ) values (
        v_request.school_id, v_request.student_id, v_request.teacher_id,
        v_request.starts_at, v_request.ends_at, 'scheduled',
        v_request.lesson_type_id, v_request.student_package_id, v_request.location_id
      ) returning id into v_lesson_id;
    exception when exclusion_violation then
      raise exception 'Este professor já tem uma aula nesse horário. Recuse a solicitação ou combine outro horário.'
        using errcode = '23P01';
    end;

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

  return jsonb_build_object(
    'request_id', p_request_id,
    'status', case when p_approve then 'approved' else 'rejected' end,
    'lesson_id', v_lesson_id);
end;
$$;

-- Mensagens em português na confirmação de presença (mesma lógica da migration 001).
create or replace function public.confirm_lesson_attendance(target_lesson uuid)
returns void
language plpgsql security definer
set search_path = ''
as $$
declare
  lesson_school uuid;
  lesson_teacher uuid;
  lesson_end timestamptz;
  lesson_status text;
begin
  select school_id, teacher_id, ends_at, status
    into lesson_school, lesson_teacher, lesson_end, lesson_status
  from public.lessons
  where id = target_lesson
  for update;

  if lesson_school is null then
    raise exception 'Aula não encontrada.';
  end if;

  if not public.is_school_owner(lesson_school)
     and not public.is_assigned_teacher(lesson_teacher) then
    raise exception 'Sua conta não pode confirmar presença nesta aula.';
  end if;

  if lesson_status <> 'scheduled' then
    raise exception 'Somente aulas agendadas podem ter presença confirmada.';
  end if;

  if lesson_end > now() then
    raise exception 'A presença só pode ser confirmada depois do horário de término da aula.';
  end if;

  perform pg_catalog.set_config('kwmt.confirm_lesson_attendance', target_lesson::text, true);

  update public.lessons
  set status = 'completed',
      attendance_confirmed_at = now(),
      attendance_confirmed_by = auth.uid()
  where id = target_lesson;

  insert into public.audit_logs(school_id, actor_id, action, entity_table, entity_id)
  values (lesson_school, auth.uid(), 'attendance_confirmed', 'lessons', target_lesson::text);
end;
$$;

-- Mensagem em português para dívida do pacote (mesma lógica da migration 004).
create or replace function public.guard_package_debt_before_lesson_completion()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school_limit numeric(10,2);
  v_outstanding numeric(10,2);
begin
  if old.status = 'completed' or new.status <> 'completed'
     or new.student_package_id is null then
    return new;
  end if;

  if old.status = 'cancelled' then
    raise exception 'Aulas canceladas não podem ser concluídas.';
  end if;

  perform 1
  from public.student_packages sp
  where sp.school_id = new.school_id
    and sp.id = new.student_package_id
  for update;

  if not found then
    raise exception 'Pacote do aluno não encontrado para esta aula.';
  end if;

  select s.package_debt_limit
    into v_school_limit
  from public.schools s
  where s.id = new.school_id;

  v_outstanding := public.package_outstanding_amount(new.school_id, new.student_package_id);

  if v_outstanding > v_school_limit then
    raise exception 'O pacote tem saldo devedor acima do limite da escola (devido: %, permitido: %). Registre o pagamento antes de concluir a aula.',
      v_outstanding, v_school_limit;
  end if;

  return new;
end;
$$;

revoke all on function public.guard_package_debt_before_lesson_completion() from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Privilégios: remove o que o padrão do Supabase concede e as migrations não queriam
-- ---------------------------------------------------------------------------
-- Pacotes vendidos: o proprietário só altera status e validade; créditos usados e valores
-- mudam apenas pelos gatilhos; pacotes não são apagados (cancelamento por status).
revoke update, delete on public.student_packages from authenticated;
grant update (status, expires_at) on public.student_packages to authenticated;

-- Tabelas escritas apenas por funções SECURITY DEFINER.
revoke insert, update, delete on public.lesson_financial_records,
  public.student_accounts, public.booking_requests,
  public.student_access_invites, public.teacher_access_invites from authenticated;

-- Nenhuma tabela KWMT é acessível por anon; TRUNCATE/REFERENCES/TRIGGER nunca para clientes.
do $kwmt_010$
declare
  v_table text;
begin
  foreach v_table in array array[
    'audit_logs','booking_requests','equipment','lesson_financial_records',
    'lesson_payouts','lesson_types','lessons','package_offers',
    'package_receipt_refunds','package_receipt_voids','package_receipts',
    'profiles','rentals','school_expenses','school_locations','school_members',
    'schools','student_access_invites','student_accounts','student_packages',
    'student_private_details','students','teacher_access_invites',
    'teacher_payout_rules','teachers']
  loop
    execute format('revoke all on public.%I from anon', v_table);
    execute format('revoke truncate, references, trigger on public.%I from authenticated', v_table);
  end loop;
end;
$kwmt_010$;

-- O diretório público foi definido na migration 001 como restrito a usuários autenticados.
revoke all on public.public_school_locations from anon;
revoke all on public.owner_student_package_balances from anon;

-- Nenhuma rotina KWMT é executável por anon.
do $kwmt_010$
declare
  r record;
begin
  for r in
    select p.oid::regprocedure as sig
    from pg_catalog.pg_proc p
    join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and not exists (
        select 1 from pg_catalog.pg_depend d
        where d.classid = 'pg_catalog.pg_proc'::regclass and d.objid = p.oid and d.deptype = 'e')
      and p.proname in (
        'claim_student_access','claim_teacher_access','confirm_lesson_attendance','create_school',
        'create_school_teacher','create_student_access_invite','create_student_package',
        'create_teacher_access_invite','get_school_location_financial_report',
        'guard_last_school_owner','guard_lesson_attendance_fields',
        'guard_package_debt_before_lesson_completion','handle_new_user','is_assigned_teacher',
        'is_linked_student','is_school_member','is_school_owner','package_outstanding_amount',
        'prevent_package_cancel_with_scheduled_lessons','prevent_package_expiry_before_scheduled_lessons',
        'record_lesson_financials','reject_package_receipt_mutation','request_student_booking',
        'review_student_booking_request','save_teacher_payout_rule','set_package_cash_event_actor',
        'validate_lesson_location','validate_lesson_payout','validate_lesson_teacher_availability',
        'validate_package_receipt_insert','validate_package_receipt_refund',
        'validate_package_receipt_void','validate_scheduled_lesson_package',
        'validate_student_package_lifecycle','write_kwmt_audit_log')
  loop
    execute format('revoke execute on function %s from public, anon', r.sig);
  end loop;
end;
$kwmt_010$;

-- RPCs chamadas pelo app (reafirmadas para authenticated).
grant execute on function public.claim_student_access(text) to authenticated;
grant execute on function public.claim_teacher_access(text) to authenticated;
grant execute on function public.confirm_lesson_attendance(uuid) to authenticated;
grant execute on function public.request_student_booking(uuid, uuid, uuid, timestamptz, uuid, text) to authenticated;
grant execute on function public.review_student_booking_request(uuid, boolean, text) to authenticated;
grant execute on function public.is_assigned_teacher(uuid) to authenticated;
