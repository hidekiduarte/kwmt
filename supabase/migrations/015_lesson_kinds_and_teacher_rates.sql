-- 015 · Tipos de aula fixos (avulsa, pacote, grupo × adulto, criança) e
--       quanto cada professor recebe por tipo de aula
--
--   * lesson_types ganha kind (avulsa | pacote | grupo) e audience (adulto | crianca).
--     A escola tem até 6 tipos fixos, criados/atualizados por set_lesson_prices.
--     "Modalidade" deixa de existir na tela: é surf, o que muda é o público e o tipo.
--       - avulsa: preço da aula particular;
--       - pacote: preço sugerido por aula ao vender um pacote;
--       - grupo: preço por aluno numa turma de 2 a 3 pessoas.
--   * teacher_kind_rates: para cada professor, quanto recebe em aula avulsa, de pacote
--     e em grupo (grupo = por aluno). Valor fixo (R$) ou porcentagem, por professor.
--   * record_lesson_financials usa essa regra primeiro; as regras antigas continuam
--     como reserva. No grupo, valor fixo × número de alunos (contagem chega na etapa 2;
--     até lá, 1 aluno por aula).
--
-- Idempotente: pode ser reaplicada.

alter table public.lesson_types add column if not exists kind text;
alter table public.lesson_types add column if not exists audience text;
alter table public.lesson_types drop constraint if exists lesson_types_kind_audience_check;
alter table public.lesson_types add constraint lesson_types_kind_audience_check check (
  (kind is null and audience is null)
  or (kind in ('avulsa', 'pacote', 'grupo') and audience in ('adulto', 'crianca')));
create unique index if not exists lesson_types_school_kind_audience_key
  on public.lesson_types (school_id, kind, audience) where kind is not null;

-- ---------------------------------------------------------------- preços
create or replace function public.lesson_kind_label(p_kind text, p_audience text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case p_kind when 'avulsa' then 'Aula avulsa' when 'pacote' then 'Aula de pacote' when 'grupo' then 'Aula em grupo' end
      || ' · ' || case p_audience when 'adulto' then 'Adulto' else 'Criança' end
$$;

-- Os 6 tipos com preço/duração (ou vazios, se ainda não definidos).
create or replace function public.get_lesson_prices()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
begin
  return (
    select jsonb_agg(jsonb_build_object(
      'kind', k.kind, 'audience', a.audience, 'label', public.lesson_kind_label(k.kind, a.audience),
      'lesson_type_id', lt.id, 'price', lt.price, 'duration_minutes', coalesce(lt.duration_minutes, 60),
      'active', coalesce(lt.active, false))
      order by k.ord, a.ord)
    from (values ('avulsa', 1), ('pacote', 2), ('grupo', 3)) k(kind, ord)
    cross join (values ('adulto', 1), ('crianca', 2)) a(audience, ord)
    left join public.lesson_types lt on lt.school_id = v_school and lt.kind = k.kind and lt.audience = a.audience
  );
end;
$$;

-- p = [{kind, audience, price, duration_minutes}]; preço vazio ou 0 = não oferece.
create or replace function public.set_lesson_prices(p jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  r jsonb;
  v_price numeric;
  v_duration integer;
begin
  if jsonb_typeof(p) is distinct from 'array' then raise exception 'Lista de preços inválida.'; end if;
  for r in select * from jsonb_array_elements(p) loop
    if r->>'kind' not in ('avulsa', 'pacote', 'grupo') or r->>'audience' not in ('adulto', 'crianca') then
      raise exception 'Tipo de aula inválido.';
    end if;
    v_price := nullif(r->>'price', '')::numeric;
    v_duration := coalesce(nullif(r->>'duration_minutes', '')::int, 60);
    if v_price is not null and (v_price < 0 or v_price > 100000) then raise exception 'Preço inválido.'; end if;
    if v_duration < 15 or v_duration > 600 then raise exception 'Duração: de 15 a 600 minutos.'; end if;
    insert into public.lesson_types (school_id, name, category, duration_minutes, price, active, kind, audience)
    values (v_school, public.lesson_kind_label(r->>'kind', r->>'audience'),
            case r->>'kind' when 'grupo' then 'group' when 'avulsa' then 'private' else 'other' end,
            v_duration, coalesce(v_price, 0), coalesce(v_price, 0) > 0, r->>'kind', r->>'audience')
    on conflict (school_id, kind, audience) where kind is not null
    do update set price = excluded.price, duration_minutes = excluded.duration_minutes,
                  active = excluded.active, name = excluded.name, category = excluded.category;
  end loop;
  return public.get_lesson_prices();
end;
$$;

-- ---------------------------------------------------------------- quanto o professor recebe
create table if not exists public.teacher_kind_rates (
  school_id uuid not null references public.schools(id) on delete cascade,
  teacher_id uuid not null references public.teachers(id) on delete cascade,
  kind text not null check (kind in ('avulsa', 'pacote', 'grupo')),
  payout_type text not null check (payout_type in ('fixed_amount', 'percentage')),
  payout_value numeric(10,2) not null check (payout_value >= 0),
  updated_at timestamptz not null default now(),
  primary key (teacher_id, kind),
  check (payout_type <> 'percentage' or payout_value <= 100)
);
alter table public.teacher_kind_rates enable row level security;
revoke all on public.teacher_kind_rates from public, anon, authenticated;

-- Professores da escola com as 3 regras (avulsa, pacote, grupo por aluno).
create or replace function public.get_teacher_rates()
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
    select jsonb_agg(jsonb_build_object(
      'teacher_id', t.id, 'name', t.name, 'active', t.active, 'has_app', t.user_id is not null,
      'rates', coalesce((select jsonb_object_agg(r.kind, jsonb_build_object('payout_type', r.payout_type, 'payout_value', r.payout_value))
                         from public.teacher_kind_rates r where r.teacher_id = t.id), '{}'::jsonb))
      order by lower(t.name))
    from public.teachers t where t.school_id = v_school
  ), '[]'::jsonb);
end;
$$;

-- p = [{kind, payout_type, payout_value}]; valor vazio apaga a regra daquele tipo.
create or replace function public.set_teacher_rates(p_teacher_id uuid, p jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  r jsonb;
  v_value numeric;
begin
  if not exists (select 1 from public.teachers t where t.id = p_teacher_id and t.school_id = v_school) then
    raise exception 'Professor não encontrado nesta escola.';
  end if;
  if jsonb_typeof(p) is distinct from 'array' then raise exception 'Lista de valores inválida.'; end if;
  for r in select * from jsonb_array_elements(p) loop
    if r->>'kind' not in ('avulsa', 'pacote', 'grupo') then raise exception 'Tipo de aula inválido.'; end if;
    if r->>'payout_type' not in ('fixed_amount', 'percentage') then raise exception 'Escolha R$ ou %%.'; end if;
    v_value := nullif(r->>'payout_value', '')::numeric;
    if v_value is null then
      delete from public.teacher_kind_rates x where x.teacher_id = p_teacher_id and x.kind = r->>'kind';
      continue;
    end if;
    if v_value < 0 then raise exception 'Valor do professor não pode ser negativo.'; end if;
    if r->>'payout_type' = 'percentage' and v_value > 100 then raise exception 'Porcentagem do professor vai até 100%%.'; end if;
    insert into public.teacher_kind_rates (school_id, teacher_id, kind, payout_type, payout_value, updated_at)
    values (v_school, p_teacher_id, r->>'kind', r->>'payout_type', v_value, now())
    on conflict (teacher_id, kind) do update set payout_type = excluded.payout_type,
      payout_value = excluded.payout_value, updated_at = now();
  end loop;
  return public.get_teacher_rates();
end;
$$;

-- Quantos alunos a aula tem (etapa 2 substitui por participantes do grupo).
create or replace function public.lesson_student_count(p_lesson_id uuid)
returns integer
language sql
stable
security definer
set search_path = ''
as $$ select 1 $$;
revoke all on function public.lesson_student_count(uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------- repasse na conclusão da aula
create or replace function public.record_lesson_financials()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_gross numeric(10,2);
  v_payout numeric(10,2);
  v_rule_value numeric(10,2);
  v_rule_type text;
  v_package_price numeric(10,2);
  v_lessons_purchased integer;
  v_lessons_used integer;
  v_package_status text;
  v_package_expires_at timestamptz;
  v_package_student_id uuid;
  v_lesson_price numeric(10,2);
  v_kind text;
  v_count integer := 1;
begin
  if new.status <> 'completed' or old.status = 'completed' then return new; end if;
  if old.status = 'cancelled' then raise exception 'Cancelled lessons cannot be completed'; end if;
  if new.attendance_confirmed_at is null or new.attendance_confirmed_by is null then
    raise exception 'Lesson completion requires confirmed attendance';
  end if;
  if exists (select 1 from public.lesson_financial_records r where r.school_id = new.school_id and r.lesson_id = new.id) then
    return new;
  end if;

  if new.student_package_id is not null then
    v_kind := 'pacote';
    select sp.contracted_amount, sp.lessons_purchased, sp.lessons_used,
           sp.status, sp.expires_at, sp.student_id
      into v_package_price, v_lessons_purchased, v_lessons_used,
           v_package_status, v_package_expires_at, v_package_student_id
    from public.student_packages sp
    where sp.school_id = new.school_id and sp.id = new.student_package_id
    for update;
    if not found then raise exception 'Student package not found for this school'; end if;
    if v_package_student_id <> new.student_id then raise exception 'Student package does not belong to the lesson student'; end if;
    if v_package_status <> 'active' or (v_package_expires_at is not null and v_package_expires_at <= now()) then
      raise exception 'Student package is not active or has expired';
    end if;
    if v_package_expires_at is not null and new.ends_at > v_package_expires_at then
      raise exception 'Lesson must end on or before the student package expiration date';
    end if;
    if v_lessons_used >= v_lessons_purchased then raise exception 'Student package has no remaining lessons'; end if;
    v_gross := round(v_package_price / v_lessons_purchased, 2);
    if v_lessons_used + 1 = v_lessons_purchased then
      v_gross := v_package_price - (round(v_package_price / v_lessons_purchased, 2) * (v_lessons_purchased - 1));
    end if;
    update public.student_packages
      set lessons_used = lessons_used + 1,
          status = case when lessons_used + 1 >= lessons_purchased then 'completed' else status end
    where school_id = new.school_id and id = new.student_package_id;
  else
    if new.lesson_type_id is null then raise exception 'A lesson type is required for a non-package lesson'; end if;
    select lt.price, coalesce(lt.kind, case lt.category when 'group' then 'grupo' else 'avulsa' end)
      into v_lesson_price, v_kind
    from public.lesson_types lt
    where lt.school_id = new.school_id and lt.id = new.lesson_type_id and lt.active = true;
    if not found then raise exception 'Active lesson type not found for this school'; end if;
    v_count := case when v_kind = 'grupo' then greatest(public.lesson_student_count(new.id), 1) else 1 end;
    v_gross := v_lesson_price * v_count;
  end if;

  -- 1) regra do professor por tipo de aula (avulsa / pacote / grupo por aluno)
  select r.payout_type, r.payout_value into v_rule_type, v_rule_value
  from public.teacher_kind_rates r
  where r.teacher_id = new.teacher_id and r.kind = v_kind;

  if found then
    if v_rule_type = 'percentage' then
      v_payout := round(v_gross * v_rule_value / 100, 2);
    else
      v_payout := v_rule_value * case when v_kind = 'grupo' then v_count else 1 end;
    end if;
  else
    -- 2) regras antigas: por modalidade, depois a geral
    select pr.payout_type, pr.payout_value
      into v_rule_type, v_rule_value
    from public.teacher_payout_rules pr
    where pr.school_id = new.school_id
      and pr.teacher_id = new.teacher_id
      and (pr.lesson_type_id = new.lesson_type_id or pr.lesson_type_id is null)
    order by (pr.lesson_type_id is not null) desc
    limit 1;
    if not found then
      raise exception 'Defina quanto este professor recebe por aula (Ajustes > Equipe) antes de confirmar a presença.';
    end if;
    if v_rule_type = 'percentage' then
      v_payout := round(v_gross * v_rule_value / 100, 2);
    else
      v_payout := v_rule_value;
    end if;
  end if;

  insert into public.lesson_financial_records (
    school_id, lesson_id, lesson_type_id, student_package_id,
    gross_amount, teacher_payout_amount
  ) values (
    new.school_id, new.id, new.lesson_type_id, new.student_package_id,
    v_gross, v_payout
  ) on conflict (school_id, lesson_id) do nothing;
  return new;
end;
$$;

revoke all on function public.lesson_kind_label(text, text) from public, anon;
revoke all on function public.get_lesson_prices() from public, anon;
revoke all on function public.set_lesson_prices(jsonb) from public, anon;
revoke all on function public.get_teacher_rates() from public, anon;
revoke all on function public.set_teacher_rates(uuid, jsonb) from public, anon;
grant execute on function public.lesson_kind_label(text, text) to authenticated;
grant execute on function public.get_lesson_prices() to authenticated;
grant execute on function public.set_lesson_prices(jsonb) to authenticated;
grant execute on function public.get_teacher_rates() to authenticated;
grant execute on function public.set_teacher_rates(uuid, jsonb) to authenticated;
