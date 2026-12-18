-- 012 · Alunos avulsos e celular do aluno
--
-- O que muda:
--   * students ganha "phone" (celular só com dígitos, com 55 na frente), único por escola.
--   * O celular só é lido/gravado pelo proprietário, via RPCs. Professores e alunos
--     continuam lendo apenas id, escola, nome e data de criação.
--   * Aluno "avulso" = sem pacote e sem conta no app. Vira "fixo" sozinho quando
--     ganha um pacote ou aceita um convite (não existe coluna de tipo: é calculado).
--   * create_private_lesson e create_student_package aceitam aluno já cadastrado e
--     celular; um celular que já existe reaproveita o cadastro (não duplica).
--     Antes, create_student_package sempre criava um aluno novo.
--
-- Idempotente: pode ser reaplicada.

-- ---------------------------------------------------------------- coluna e regras
alter table public.students add column if not exists phone text;

alter table public.students drop constraint if exists students_phone_digits;
alter table public.students add constraint students_phone_digits
  check (phone is null or phone ~ '^[0-9]{10,15}$');

create unique index if not exists students_school_phone_key
  on public.students (school_id, phone) where phone is not null;

-- Celular fora do alcance de professores e alunos (privilégio por coluna).
revoke select, insert, update on public.students from authenticated;
grant select (id, school_id, name, created_at) on public.students to authenticated;
grant insert (school_id, name) on public.students to authenticated;
grant update (name) on public.students to authenticated;

-- ---------------------------------------------------------------- celular normalizado
-- Aceita "(48) 99999-1234", "48999991234", "+55 48 99999-1234".
-- Devolve só dígitos com 55 na frente, ou null se vazio. Formato inválido gera erro.
create or replace function public.normalize_student_phone(p_phone text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  d text := regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g');
begin
  if d = '' then return null; end if;
  if length(d) in (10, 11) then d := '55' || d; end if;
  if d !~ '^55[0-9]{10,11}$' then
    raise exception 'Celular inválido. Use DDD + número, por exemplo (48) 99999-1234.';
  end if;
  return d;
end;
$$;

-- ---------------------------------------------------------------- resumo de um aluno
create or replace function public.student_summary(p_student_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', s.id,
    'name', s.name,
    'phone', s.phone,
    'kind', case when exists (select 1 from public.student_packages p where p.student_id = s.id)
                   or exists (select 1 from public.student_accounts a where a.student_id = s.id and a.active)
                 then 'fixo' else 'avulso' end,
    'lessons_done', (select count(*) from public.lessons l
                     where l.student_id = s.id and l.status <> 'cancelled' and l.starts_at <= now()),
    'lessons_upcoming', (select count(*) from public.lessons l
                         where l.student_id = s.id and l.status = 'scheduled' and l.starts_at > now()),
    'last_lesson_at', (select max(l.starts_at) from public.lessons l
                       where l.student_id = s.id and l.status <> 'cancelled' and l.starts_at <= now()),
    'has_app', exists (select 1 from public.student_accounts a where a.student_id = s.id and a.active),
    'active_packages', (select count(*) from public.student_packages p
                        where p.student_id = s.id and p.status = 'active')
  )
  from public.students s
  where s.id = p_student_id;
$$;
revoke all on function public.student_summary(uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------- RPCs do proprietário
-- Lista todos os alunos da escola com tipo (fixo/avulso), celular e aulas.
create or replace function public.list_school_students()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
begin
  return coalesce((
    select jsonb_agg(public.student_summary(s.id) order by lower(s.name))
    from public.students s where s.school_id = v_school
  ), '[]'::jsonb);
end;
$$;

-- Procura um aluno pelo celular (para avisar "esse número é do João").
create or replace function public.find_student_by_phone(p_phone text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_phone text := public.normalize_student_phone(p_phone);
  v_id uuid;
begin
  if v_phone is null then return null; end if;
  select s.id into v_id from public.students s where s.school_id = v_school and s.phone = v_phone;
  if v_id is null then return null; end if;
  return public.student_summary(v_id);
end;
$$;

-- Grava ou apaga (vazio) o celular de um aluno.
create or replace function public.set_student_phone(p_student_id uuid, p_phone text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_phone text := public.normalize_student_phone(p_phone);
  v_other text;
begin
  if not exists (select 1 from public.students s where s.id = p_student_id and s.school_id = v_school) then
    raise exception 'Aluno não encontrado nesta escola.';
  end if;
  if v_phone is not null then
    select s.name into v_other from public.students s
    where s.school_id = v_school and s.phone = v_phone and s.id <> p_student_id;
    if v_other is not null then
      raise exception 'Esse celular já é de outro aluno: %.', v_other;
    end if;
  end if;
  update public.students set phone = v_phone where id = p_student_id;
  return public.student_summary(p_student_id);
end;
$$;

-- Usado pelas duas RPCs abaixo: aluno escolhido, ou achado pelo celular, ou criado.
create or replace function public.resolve_owner_student(
  p_school uuid, p_student_id uuid, p_student_name text, p_student_phone text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_phone text := public.normalize_student_phone(p_student_phone);
  v_student uuid;
  v_current_phone text;
  v_other text;
begin
  if p_student_id is not null then
    select s.id, s.phone into v_student, v_current_phone
    from public.students s where s.id = p_student_id and s.school_id = p_school;
    if v_student is null then raise exception 'Aluno não encontrado nesta escola.'; end if;
    -- completa o celular de quem ainda não tinha
    if v_phone is not null and v_current_phone is null then
      select s.name into v_other from public.students s
      where s.school_id = p_school and s.phone = v_phone and s.id <> v_student;
      if v_other is not null then raise exception 'Esse celular já é de outro aluno: %.', v_other; end if;
      update public.students set phone = v_phone where id = v_student;
    end if;
    return v_student;
  end if;

  if v_phone is not null then
    select s.id into v_student from public.students s where s.school_id = p_school and s.phone = v_phone;
    if v_student is not null then return v_student; end if;   -- quem voltou: mesmo cadastro
  end if;

  if nullif(trim(coalesce(p_student_name, '')), '') is null then
    raise exception 'Escolha um aluno ou informe o nome de um novo aluno.';
  end if;
  insert into public.students (school_id, name, phone)
  values (p_school, regexp_replace(trim(p_student_name), '\s+', ' ', 'g'), v_phone)
  returning id into v_student;
  return v_student;
end;
$$;
revoke all on function public.resolve_owner_student(uuid, uuid, text, text) from public, anon, authenticated;

-- ---------------------------------------------------------------- aula particular / avulsa
drop function if exists public.create_private_lesson(uuid, text, uuid, uuid, uuid, timestamptz, boolean, text);

create or replace function public.create_private_lesson(
  p_student_id uuid,
  p_student_name text,
  p_teacher_id uuid,
  p_lesson_type_id uuid,
  p_location_id uuid,
  p_starts_at timestamptz,
  p_paid boolean default false,
  p_payment_method text default null,
  p_student_phone text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_student uuid;
  v_type public.lesson_types%rowtype;
  v_lesson uuid;
begin
  if p_starts_at is null then raise exception 'Informe a data e o horário da aula.'; end if;

  select * into v_type from public.lesson_types lt
  where lt.id = p_lesson_type_id and lt.school_id = v_school and lt.active = true;
  if not found then raise exception 'Escolha uma modalidade ativa.'; end if;
  if v_type.price <= 0 then raise exception 'A modalidade escolhida não tem preço definido.'; end if;

  if not exists (select 1 from public.teachers t where t.id = p_teacher_id and t.school_id = v_school and t.active = true) then
    raise exception 'Escolha um professor ativo da escola.';
  end if;

  if p_paid and (p_payment_method is null or p_payment_method not in ('cash','pix','credit_card','debit_card','bank_transfer','other')) then
    raise exception 'Informe a forma de pagamento.';
  end if;

  v_student := public.resolve_owner_student(v_school, p_student_id, p_student_name, p_student_phone);

  insert into public.lessons (school_id, student_id, teacher_id, starts_at, ends_at, status,
                              lesson_type_id, location_id)
  values (v_school, v_student, p_teacher_id, p_starts_at,
          p_starts_at + make_interval(mins => v_type.duration_minutes), 'scheduled',
          v_type.id, p_location_id)
  returning id into v_lesson;

  if p_paid then
    insert into public.lesson_receipts (school_id, lesson_id, amount, payment_method)
    values (v_school, v_lesson, v_type.price, p_payment_method);
  end if;

  return jsonb_build_object('lesson_id', v_lesson, 'student_id', v_student, 'price', v_type.price,
                            'student', public.student_summary(v_student));
end;
$$;

-- ---------------------------------------------------------------- pacote
drop function if exists public.create_student_package(text, numeric, integer, boolean, text, date);

create or replace function public.create_student_package(
  student_name text,
  unit_price numeric,
  lesson_count integer,
  is_paid boolean default false,
  payment_method text default null,
  purchase_date date default current_date,
  target_student uuid default null,
  student_phone text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school_id uuid := public.current_owner_school();
  v_student_id uuid;
  v_student_name text;
  v_offer_id uuid;
  v_package_id uuid;
  v_total numeric(10,2);
  v_purchased_at timestamptz;
begin
  if unit_price is null or unit_price <= 0 then
    raise exception 'Unit price must be greater than zero';
  end if;
  if lesson_count is null or lesson_count <= 0 then
    raise exception 'Lesson count must be a positive integer';
  end if;
  if purchase_date is null then
    raise exception 'Purchase date is required';
  end if;
  if is_paid and payment_method not in ('cash','pix','credit_card','debit_card','bank_transfer','other') then
    raise exception 'A valid payment method is required for a paid package';
  end if;
  if not is_paid and payment_method is not null then
    raise exception 'Payment method must be empty for an unpaid package';
  end if;

  v_student_id := public.resolve_owner_student(v_school_id, target_student, student_name, student_phone);
  select s.name into v_student_name from public.students s where s.id = v_student_id;

  v_total := round(unit_price * lesson_count, 2);
  v_purchased_at := purchase_date::timestamp at time zone 'America/Sao_Paulo';

  insert into public.package_offers (school_id, name, lesson_count, price, validity_days, active)
  values (v_school_id, 'Pacote de ' || lesson_count::text || ' aulas', lesson_count, v_total, null, true)
  returning id into v_offer_id;

  insert into public.student_packages (
    school_id, student_id, package_offer_id, lessons_purchased,
    contracted_amount, purchased_at, expires_at, status
  ) values (
    v_school_id, v_student_id, v_offer_id, lesson_count,
    v_total, v_purchased_at, null, 'active'
  ) returning id into v_package_id;

  if is_paid then
    insert into public.package_receipts (
      school_id, student_package_id, amount, payment_method, received_at
    ) values (
      v_school_id, v_package_id, v_total, payment_method, v_purchased_at
    );
  end if;

  return jsonb_build_object(
    'student_id', v_student_id,
    'student_name', v_student_name,
    'student_package_id', v_package_id,
    'package_offer_id', v_offer_id,
    'lessons_purchased', lesson_count,
    'contracted_amount', v_total,
    'is_paid', is_paid,
    'purchased_at', v_purchased_at
  );
end;
$$;

-- ---------------------------------------------------------------- permissões
revoke all on function public.normalize_student_phone(text) from public, anon;
grant execute on function public.normalize_student_phone(text) to authenticated;

revoke all on function public.list_school_students() from public, anon;
revoke all on function public.find_student_by_phone(text) from public, anon;
revoke all on function public.set_student_phone(uuid, text) from public, anon;
revoke all on function public.create_private_lesson(uuid, text, uuid, uuid, uuid, timestamptz, boolean, text, text) from public, anon;
revoke all on function public.create_student_package(text, numeric, integer, boolean, text, date, uuid, text) from public, anon;

grant execute on function public.list_school_students() to authenticated;
grant execute on function public.find_student_by_phone(text) to authenticated;
grant execute on function public.set_student_phone(uuid, text) to authenticated;
grant execute on function public.create_private_lesson(uuid, text, uuid, uuid, uuid, timestamptz, boolean, text, text) to authenticated;
grant execute on function public.create_student_package(text, numeric, integer, boolean, text, date, uuid, text) to authenticated;
