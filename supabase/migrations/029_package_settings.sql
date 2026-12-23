-- KWMT · 029 — Página "Pacotes": configuração e ajustes do pacote de cada aluno.
-- 1) student_package_settings: professor, aula, local e horários fixos de cada aluno (só o dono).
-- 2) Leitura: list_package_students() e get_student_package_detail(aluno).
-- 3) Ações do dono, todas conferidas no banco:
--    save_student_package_settings, adjust_student_package (aulas, valor, validade),
--    record_package_payment / void_package_payment, cancel_student_package,
--    schedule_package_lessons (várias aulas de uma vez) e reschedule_lesson (remarcar).
-- Nada é apagado: pagamentos continuam imutáveis (estorno = evento novo), aulas canceladas ficam no histórico.

-- ================================================================ 1) configuração por aluno
create table if not exists public.student_package_settings (
  school_id uuid not null references public.schools(id) on delete cascade,
  student_id uuid not null,
  teacher_id uuid references public.teachers(id) on delete set null,
  lesson_type_id uuid references public.lesson_types(id) on delete set null,
  location_id uuid references public.school_locations(id) on delete set null,
  weekly_slots jsonb not null default '[]'::jsonb,
  notes text,
  updated_at timestamptz not null default now(),
  updated_by uuid default auth.uid(),
  primary key (school_id, student_id),
  foreign key (school_id, student_id) references public.students(school_id, id) on delete cascade,
  constraint student_package_settings_slots_array check (jsonb_typeof(weekly_slots) = 'array' and jsonb_array_length(weekly_slots) <= 14),
  constraint student_package_settings_notes_len check (notes is null or char_length(notes) <= 500)
);

alter table public.student_package_settings enable row level security;
drop policy if exists "owner reads student package settings" on public.student_package_settings;
create policy "owner reads student package settings" on public.student_package_settings
  for select to authenticated using (public.is_school_owner(school_id));
revoke all on public.student_package_settings from anon, authenticated;
grant select on public.student_package_settings to authenticated;

-- ================================================================ 2) ajuste de pacote pelo dono
-- O gatilho de ciclo de vida passa a aceitar o ajuste feito por adjust_student_package
-- (marcado por kwmt.package_edit = id do pacote): créditos usados e aluno nunca mudam por aqui.
create or replace function public.validate_student_package_lifecycle()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    if new.lessons_used <> 0 then
      raise exception 'A new package must start with zero lessons used';
    end if;
    if new.status <> 'active' then
      raise exception 'A new package must start active';
    end if;
    if new.expires_at is not null and new.expires_at <= now() then
      raise exception 'A new package cannot be created with an expired validity date';
    end if;
    return new;
  end if;

  if pg_catalog.current_setting('kwmt.undo_package_credit', true) = old.id::text then
    if new.lessons_used = old.lessons_used - 1
       and new.lessons_purchased = old.lessons_purchased
       and new.contracted_amount = old.contracted_amount
       and new.student_id = old.student_id
       and (new.status = old.status or (old.status = 'completed' and new.status = 'active')) then
      return new;
    end if;
    raise exception 'Devolução de crédito do pacote inválida.';
  end if;

  if pg_catalog.current_setting('kwmt.package_edit', true) = old.id::text then
    if new.lessons_used = old.lessons_used
       and new.student_id = old.student_id
       and new.lessons_purchased >= new.lessons_used
       and old.status <> 'cancelled'
       and (new.status = old.status
            or (old.status in ('completed', 'expired') and new.status = 'active' and new.lessons_used < new.lessons_purchased)
            or (new.status = 'completed' and new.lessons_used = new.lessons_purchased)) then
      return new;
    end if;
    raise exception 'Ajuste de pacote inválido.';
  end if;

  if old.status in ('completed','expired','cancelled')
     and new.status is distinct from old.status then
    raise exception 'A terminal package status cannot be reactivated or changed';
  end if;

  if new.status = 'completed'
     and new.lessons_used <> new.lessons_purchased then
    raise exception 'A package can only be completed after all lessons are consumed';
  end if;

  if new.lessons_used < old.lessons_used then
    raise exception 'Consumed package credits cannot be restored by editing the counter';
  end if;

  if new.lessons_used > new.lessons_purchased then
    raise exception 'Consumed lessons cannot exceed purchased lessons';
  end if;

  return new;
end;
$$;

-- ================================================================ auxiliares internas
-- Números de um pacote (usadas, agendadas, livres, pago, falta).
create or replace function public.package_numbers(p_school uuid, p_package uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'purchased', sp.lessons_purchased,
    'used', sp.lessons_used,
    'scheduled', (select count(*) from public.lessons l where l.school_id = sp.school_id and l.student_package_id = sp.id and l.status = 'scheduled'),
    'free', sp.lessons_purchased - sp.lessons_used
            - (select count(*) from public.lessons l where l.school_id = sp.school_id and l.student_package_id = sp.id and l.status = 'scheduled'),
    'contracted', sp.contracted_amount,
    'outstanding', public.package_outstanding_amount(sp.school_id, sp.id),
    'paid', sp.contracted_amount - public.package_outstanding_amount(sp.school_id, sp.id)
  )
  from public.student_packages sp
  where sp.school_id = p_school and sp.id = p_package;
$$;
revoke all on function public.package_numbers(uuid, uuid) from public, anon, authenticated;

-- Configuração de um aluno, já com nomes (para a tela).
create or replace function public.package_settings_json(p_school uuid, p_student uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce((
    select jsonb_build_object(
      'teacher_id', st.teacher_id, 'teacher', t.name, 'teacher_active', coalesce(t.active, false),
      'lesson_type_id', st.lesson_type_id,
      'lesson_type', case when lt.id is null then null else
        coalesce(public.lesson_kind_label(lt.kind, lt.audience), lt.name) || ' · ' || lt.duration_minutes || ' min' end,
      'duration_minutes', lt.duration_minutes, 'unit_price', lt.price,
      'location_id', st.location_id, 'location', loc.location_name,
      'weekly_slots', st.weekly_slots, 'notes', st.notes, 'updated_at', st.updated_at)
    from public.student_package_settings st
    left join public.teachers t on t.id = st.teacher_id and t.school_id = st.school_id
    left join public.lesson_types lt on lt.id = st.lesson_type_id and lt.school_id = st.school_id
    left join public.school_locations loc on loc.id = st.location_id and loc.school_id = st.school_id
    where st.school_id = p_school and st.student_id = p_student),
    jsonb_build_object('weekly_slots', '[]'::jsonb));
$$;
revoke all on function public.package_settings_json(uuid, uuid) from public, anon, authenticated;

-- ================================================================ 3) leitura
-- Um item por aluno que tem (ou já teve) pacote, com o pacote atual e a configuração.
create or replace function public.list_package_students()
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
    select jsonb_agg(x.item order by x.sort_active desc, x.name)
    from (
      select s.name, (cur.status = 'active') as sort_active,
        jsonb_build_object(
          'student_id', s.id, 'name', s.name, 'phone', s.phone, 'removed', s.removed_at is not null,
          'settings', public.package_settings_json(v_school, s.id),
          'packages_count', (select count(*) from public.student_packages p where p.school_id = v_school and p.student_id = s.id),
          'package', jsonb_build_object(
            'id', cur.id, 'status', cur.status, 'purchased_at', cur.purchased_at, 'expires_at', cur.expires_at)
            || public.package_numbers(v_school, cur.id),
          'next_lesson', (select min(l.starts_at) from public.lessons l
                          where l.school_id = v_school and l.student_id = s.id and l.student_package_id is not null
                            and l.status = 'scheduled' and l.starts_at >= now()),
          'last_lesson', (select max(l.starts_at) from public.lessons l
                          where l.school_id = v_school and l.student_id = s.id and l.student_package_id is not null and l.status = 'completed'),
          'to_confirm', (select count(*) from public.lessons l
                         where l.school_id = v_school and l.student_id = s.id and l.student_package_id is not null
                           and l.status = 'scheduled' and l.ends_at < now())
        ) as item
      from public.students s
      cross join lateral (
        -- pacote atual: o ativo mais recente; se não houver, o mais recente de todos
        select p.* from public.student_packages p
        where p.school_id = v_school and p.student_id = s.id
        order by (p.status = 'active') desc, p.purchased_at desc, p.created_at desc
        limit 1
      ) cur
      where s.school_id = v_school
    ) x
  ), '[]'::jsonb);
end;
$$;

-- Tudo de um aluno: configuração, opções para escolher, todos os pacotes com pagamentos e aulas.
create or replace function public.get_student_package_detail(p_student_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_student public.students%rowtype;
begin
  select * into v_student from public.students s where s.school_id = v_school and s.id = p_student_id;
  if not found then raise exception 'Aluno não encontrado nesta escola.'; end if;

  return jsonb_build_object(
    'student', jsonb_build_object('id', v_student.id, 'name', v_student.name, 'phone', v_student.phone, 'removed', v_student.removed_at is not null),
    'settings', public.package_settings_json(v_school, v_student.id),
    'options', jsonb_build_object(
      'teachers', coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name) order by t.name)
                            from public.teachers t where t.school_id = v_school and t.active), '[]'::jsonb),
      'lesson_types', coalesce((select jsonb_agg(jsonb_build_object(
                                  'id', lt.id, 'audience', lt.audience, 'duration_minutes', lt.duration_minutes, 'price', lt.price,
                                  'label', coalesce(public.lesson_kind_label(lt.kind, lt.audience), lt.name) || ' · ' || lt.duration_minutes || ' min')
                                order by lt.audience, lt.duration_minutes desc)
                                from public.lesson_types lt
                                where lt.school_id = v_school and lt.active and coalesce(lt.kind, 'pacote') = 'pacote'), '[]'::jsonb),
      'locations', coalesce((select jsonb_agg(jsonb_build_object('id', l.id, 'name', l.location_name, 'primary', l.is_primary) order by l.is_primary desc, l.location_name)
                             from public.school_locations l where l.school_id = v_school and l.active), '[]'::jsonb)),
    'packages', coalesce((
      select jsonb_agg(jsonb_build_object(
          'id', p.id, 'status', p.status, 'purchased_at', p.purchased_at, 'expires_at', p.expires_at,
          'receipts', coalesce((
            select jsonb_agg(jsonb_build_object(
                'id', r.id, 'amount', r.amount, 'method', r.payment_method, 'channel', r.payment_channel,
                'installments', r.installments, 'fee', r.fee_amount, 'received_at', r.received_at,
                'voided', v.id is not null, 'void_reason', v.reason,
                'refunded', coalesce((select sum(f.amount) from public.package_receipt_refunds f
                                      where f.school_id = r.school_id and f.package_receipt_id = r.id), 0))
              order by r.received_at desc)
            from public.package_receipts r
            left join public.package_receipt_voids v on v.school_id = r.school_id and v.package_receipt_id = r.id
            where r.school_id = p.school_id and r.student_package_id = p.id), '[]'::jsonb),
          'lessons', coalesce((
            select jsonb_agg(jsonb_build_object(
                'id', l.id, 'starts_at', l.starts_at, 'ends_at', l.ends_at, 'status', l.status,
                'teacher_id', l.teacher_id, 'teacher', t.name, 'location', loc.location_name,
                'lesson_type_id', l.lesson_type_id, 'minutes', round(extract(epoch from l.ends_at - l.starts_at) / 60)::integer)
              order by l.starts_at)
            from public.lessons l
            left join public.teachers t on t.id = l.teacher_id and t.school_id = l.school_id
            left join public.school_locations loc on loc.id = l.location_id and loc.school_id = l.school_id
            where l.school_id = p.school_id and l.student_package_id = p.id), '[]'::jsonb)
        ) || public.package_numbers(v_school, p.id)
        order by (p.status = 'active') desc, p.purchased_at desc, p.created_at desc)
      from public.student_packages p
      where p.school_id = v_school and p.student_id = v_student.id), '[]'::jsonb)
  );
end;
$$;

-- ================================================================ 4) ações
create or replace function public.save_student_package_settings(
  p_student_id uuid,
  p_teacher_id uuid default null,
  p_lesson_type_id uuid default null,
  p_location_id uuid default null,
  p_weekly_slots jsonb default '[]'::jsonb,
  p_notes text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_slots jsonb;
  v_bad integer;
begin
  if not exists (select 1 from public.students s where s.school_id = v_school and s.id = p_student_id and s.removed_at is null) then
    raise exception 'Aluno não encontrado nesta escola.';
  end if;
  if p_teacher_id is not null and not exists (select 1 from public.teachers t where t.school_id = v_school and t.id = p_teacher_id and t.active) then
    raise exception 'Escolha um professor ativo desta escola.';
  end if;
  if p_lesson_type_id is not null and not exists (
       select 1 from public.lesson_types lt where lt.school_id = v_school and lt.id = p_lesson_type_id and lt.active and coalesce(lt.kind, 'pacote') = 'pacote') then
    raise exception 'Escolha uma aula de pacote ativa (Ajustes → Preços das aulas).';
  end if;
  if p_location_id is not null and not exists (select 1 from public.school_locations l where l.school_id = v_school and l.id = p_location_id and l.active) then
    raise exception 'Escolha um local de atendimento ativo.';
  end if;

  p_weekly_slots := coalesce(p_weekly_slots, '[]'::jsonb);
  if jsonb_typeof(p_weekly_slots) <> 'array' or jsonb_array_length(p_weekly_slots) > 14 then
    raise exception 'Horários fixos inválidos (no máximo 14).';
  end if;
  select count(*) into v_bad from jsonb_array_elements(p_weekly_slots) e
  where jsonb_typeof(e) <> 'object'
     or coalesce(e->>'dow', '') !~ '^[0-6]$'
     or coalesce(e->>'time', '') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$';
  if v_bad > 0 then raise exception 'Cada horário fixo precisa de um dia da semana e uma hora (ex.: terça 09:00).'; end if;
  -- sem repetidos e em ordem (dia, hora)
  select coalesce(jsonb_agg(jsonb_build_object('dow', d, 'time', t) order by d, t), '[]'::jsonb) into v_slots
  from (select distinct (e->>'dow')::integer as d, e->>'time' as t from jsonb_array_elements(p_weekly_slots) e) x;

  insert into public.student_package_settings as st (school_id, student_id, teacher_id, lesson_type_id, location_id, weekly_slots, notes, updated_at, updated_by)
  values (v_school, p_student_id, p_teacher_id, p_lesson_type_id, p_location_id, v_slots, nullif(left(trim(coalesce(p_notes, '')), 500), ''), now(), auth.uid())
  on conflict (school_id, student_id) do update
    set teacher_id = excluded.teacher_id, lesson_type_id = excluded.lesson_type_id, location_id = excluded.location_id,
        weekly_slots = excluded.weekly_slots, notes = excluded.notes, updated_at = now(), updated_by = auth.uid();

  return public.package_settings_json(v_school, p_student_id);
end;
$$;

-- Ajusta quantidade de aulas, valor combinado e validade. Não deixa ficar abaixo do que já foi usado/agendado/pago.
create or replace function public.adjust_student_package(
  p_package_id uuid,
  p_lessons_purchased integer,
  p_contracted_amount numeric,
  p_expires_on date default null,
  p_no_expiry boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_pkg public.student_packages%rowtype;
  v_scheduled integer;
  v_paid numeric(10,2);
  v_expires timestamptz;
  v_status text;
  v_late integer;
begin
  select * into v_pkg from public.student_packages p where p.school_id = v_school and p.id = p_package_id for update;
  if not found then raise exception 'Pacote não encontrado nesta escola.'; end if;
  if v_pkg.status = 'cancelled' then raise exception 'Pacote cancelado não pode ser ajustado. Crie um pacote novo.'; end if;
  if p_lessons_purchased is null or p_lessons_purchased < 1 or p_lessons_purchased > 500 then
    raise exception 'A quantidade de aulas precisa ser entre 1 e 500.';
  end if;
  if p_contracted_amount is null or p_contracted_amount < 0 or p_contracted_amount > 1000000 then
    raise exception 'Informe um valor válido para o pacote.';
  end if;
  p_contracted_amount := round(p_contracted_amount, 2);

  select count(*)::integer into v_scheduled from public.lessons l
  where l.school_id = v_school and l.student_package_id = v_pkg.id and l.status = 'scheduled';
  if p_lessons_purchased < v_pkg.lessons_used + v_scheduled then
    raise exception 'Este pacote já tem % aula(s) feita(s) e % agendada(s). Para deixar com menos aulas, cancele aulas agendadas primeiro.',
      v_pkg.lessons_used, v_scheduled;
  end if;

  v_paid := v_pkg.contracted_amount - public.package_outstanding_amount(v_school, v_pkg.id);
  if p_contracted_amount < v_paid then
    raise exception 'Já foram recebidos R$ % neste pacote. Para baixar o valor abaixo disso, estorne um pagamento primeiro.',
      to_char(v_paid, 'FM999G999G990D00');
  end if;

  if p_no_expiry then
    v_expires := null;
  elsif p_expires_on is null then
    v_expires := v_pkg.expires_at;
  else
    -- vale até o fim do dia escolhido (horário de São Paulo)
    v_expires := (p_expires_on + 1)::timestamp at time zone 'America/Sao_Paulo' - interval '1 second';
    if v_expires <= now() then raise exception 'A validade precisa ser hoje ou uma data futura.'; end if;
    select count(*)::integer into v_late from public.lessons l
    where l.school_id = v_school and l.student_package_id = v_pkg.id and l.status = 'scheduled' and l.ends_at > v_expires;
    if v_late > 0 then
      raise exception '% aula(s) agendada(s) passam dessa validade. Escolha uma data depois delas ou remarque as aulas.', v_late;
    end if;
  end if;

  v_status := case
    when v_pkg.lessons_used = p_lessons_purchased then 'completed'
    when v_pkg.status in ('completed', 'expired') and (v_expires is null or v_expires > now()) then 'active'
    else v_pkg.status end;

  perform set_config('kwmt.package_edit', v_pkg.id::text, true);
  update public.student_packages
     set lessons_purchased = p_lessons_purchased, contracted_amount = p_contracted_amount,
         expires_at = v_expires, status = v_status
   where school_id = v_school and id = v_pkg.id;
  perform set_config('kwmt.package_edit', '', true);

  return jsonb_build_object('id', v_pkg.id, 'status', v_status, 'expires_at', v_expires) || public.package_numbers(v_school, v_pkg.id);
end;
$$;

-- Recebe um pagamento (total ou parcial) de um pacote, com a taxa do Mercado Pago quando houver.
create or replace function public.record_package_payment(
  p_package_id uuid,
  p_amount numeric,
  p_method text,
  p_channel text default 'direct',
  p_installments integer default 1,
  p_received_on date default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_pkg public.student_packages%rowtype;
  v_outstanding numeric(10,2);
  v_quote jsonb;
  v_at timestamptz;
  v_today date := (now() at time zone 'America/Sao_Paulo')::date;
  v_id uuid;
begin
  select * into v_pkg from public.student_packages p where p.school_id = v_school and p.id = p_package_id for update;
  if not found then raise exception 'Pacote não encontrado nesta escola.'; end if;
  if v_pkg.status = 'cancelled' then raise exception 'Este pacote foi cancelado.'; end if;
  if p_amount is null or p_amount <= 0 then raise exception 'Informe o valor recebido.'; end if;
  p_amount := round(p_amount, 2);
  if p_method is null or p_method not in ('cash','pix','credit_card','debit_card','bank_transfer','other') then
    raise exception 'Escolha a forma de pagamento.';
  end if;
  v_outstanding := public.package_outstanding_amount(v_school, v_pkg.id);
  if v_outstanding <= 0 then raise exception 'Este pacote já está pago.'; end if;
  if p_amount > v_outstanding then
    raise exception 'O valor passa do que falta pagar (R$ %).', to_char(v_outstanding, 'FM999G999G990D00');
  end if;
  if p_received_on is not null and p_received_on > v_today then raise exception 'A data do pagamento não pode ser no futuro.'; end if;
  v_at := case when p_received_on is null or p_received_on = v_today then now()
               else (p_received_on::timestamp + interval '12 hours') at time zone 'America/Sao_Paulo' end;

  v_quote := public.compute_payment_quote(p_amount,
    public.school_fee_rate(v_school, coalesce(p_channel, 'direct'), p_method, coalesce(p_installments, 1)));

  insert into public.package_receipts (
    school_id, student_package_id, amount, payment_method, received_at,
    payment_channel, installments, fee_rate, charged_amount, fee_amount
  ) values (
    v_school, v_pkg.id, p_amount, p_method, v_at,
    coalesce(p_channel, 'direct'), coalesce(p_installments, 1),
    (v_quote->>'rate')::numeric, (v_quote->>'charged')::numeric, (v_quote->>'fee')::numeric
  ) returning id into v_id;

  return jsonb_build_object('receipt_id', v_id, 'quote', v_quote) || public.package_numbers(v_school, v_pkg.id);
end;
$$;

-- Estorna um pagamento lançado errado (o pagamento fica no histórico, marcado como estornado).
create or replace function public.void_package_payment(p_receipt_id uuid, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_receipt public.package_receipts%rowtype;
begin
  select * into v_receipt from public.package_receipts r where r.school_id = v_school and r.id = p_receipt_id;
  if not found then raise exception 'Pagamento não encontrado nesta escola.'; end if;
  if char_length(trim(coalesce(p_reason, ''))) < 3 then raise exception 'Escreva o motivo do estorno.'; end if;
  if exists (select 1 from public.package_receipt_voids v where v.school_id = v_school and v.package_receipt_id = v_receipt.id) then
    raise exception 'Este pagamento já foi estornado.';
  end if;
  if exists (select 1 from public.package_receipt_refunds f where f.school_id = v_school and f.package_receipt_id = v_receipt.id) then
    raise exception 'Este pagamento já teve reembolso e não pode ser estornado.';
  end if;
  insert into public.package_receipt_voids (school_id, student_package_id, package_receipt_id, reason)
  values (v_school, v_receipt.student_package_id, v_receipt.id, left(trim(p_reason), 300));
  return public.package_numbers(v_school, v_receipt.student_package_id);
end;
$$;

-- Cancela o pacote. Com p_cancel_scheduled, cancela antes as aulas ainda agendadas dele.
create or replace function public.cancel_student_package(p_package_id uuid, p_cancel_scheduled boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_pkg public.student_packages%rowtype;
  v_scheduled integer;
  v_cancelled integer := 0;
begin
  select * into v_pkg from public.student_packages p where p.school_id = v_school and p.id = p_package_id for update;
  if not found then raise exception 'Pacote não encontrado nesta escola.'; end if;
  if v_pkg.status <> 'active' then raise exception 'Só pacotes ativos podem ser cancelados.'; end if;

  select count(*)::integer into v_scheduled from public.lessons l
  where l.school_id = v_school and l.student_package_id = v_pkg.id and l.status = 'scheduled';
  if v_scheduled > 0 and not coalesce(p_cancel_scheduled, false) then
    raise exception 'Este pacote tem % aula(s) agendada(s). Cancele as aulas junto ou remarque antes.', v_scheduled;
  end if;
  if v_scheduled > 0 then
    update public.lessons set status = 'cancelled'
    where school_id = v_school and student_package_id = v_pkg.id and status = 'scheduled';
    get diagnostics v_cancelled = row_count;
  end if;

  update public.student_packages set status = 'cancelled' where school_id = v_school and id = v_pkg.id;
  return jsonb_build_object('id', v_pkg.id, 'status', 'cancelled', 'lessons_cancelled', v_cancelled)
         || public.package_numbers(v_school, v_pkg.id);
end;
$$;

-- Agenda várias aulas do pacote de uma vez. Cada horário é tentado sozinho:
-- o que não der (professor ocupado, sem crédito, passa da validade) volta em "skipped" com o motivo.
create or replace function public.schedule_package_lessons(
  p_package_id uuid,
  p_starts jsonb,
  p_teacher_id uuid,
  p_lesson_type_id uuid,
  p_location_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_pkg public.student_packages%rowtype;
  v_minutes integer;
  v_start timestamptz;
  v_id uuid;
  v_created jsonb := '[]'::jsonb;
  v_skipped jsonb := '[]'::jsonb;
  v_item jsonb;
begin
  select * into v_pkg from public.student_packages p where p.school_id = v_school and p.id = p_package_id;
  if not found then raise exception 'Pacote não encontrado nesta escola.'; end if;
  if v_pkg.status <> 'active' then raise exception 'Este pacote não está ativo. Ajuste ou renove o pacote antes de agendar.'; end if;
  if p_starts is null or jsonb_typeof(p_starts) <> 'array' or jsonb_array_length(p_starts) = 0 then
    raise exception 'Escolha pelo menos um horário.';
  end if;
  if jsonb_array_length(p_starts) > 60 then raise exception 'Agende no máximo 60 aulas por vez.'; end if;
  if not exists (select 1 from public.teachers t where t.school_id = v_school and t.id = p_teacher_id and t.active) then
    raise exception 'Escolha um professor ativo desta escola.';
  end if;
  select lt.duration_minutes into v_minutes from public.lesson_types lt
  where lt.school_id = v_school and lt.id = p_lesson_type_id and lt.active and coalesce(lt.kind, 'pacote') = 'pacote';
  if not found then raise exception 'Escolha uma aula de pacote ativa (Ajustes → Preços das aulas).'; end if;
  if not exists (select 1 from public.school_locations l where l.school_id = v_school and l.id = p_location_id and l.active) then
    raise exception 'Escolha um local de atendimento ativo.';
  end if;

  for v_item in select e from jsonb_array_elements(p_starts) e loop
    begin
      v_start := (v_item #>> '{}')::timestamptz;
    exception when others then
      v_skipped := v_skipped || jsonb_build_array(jsonb_build_object('starts_at', v_item #>> '{}', 'reason', 'Data inválida.'));
      continue;
    end;
    begin
      insert into public.lessons (school_id, student_id, teacher_id, student_package_id, lesson_type_id, location_id, starts_at, ends_at, status)
      values (v_school, v_pkg.student_id, p_teacher_id, v_pkg.id, p_lesson_type_id, p_location_id,
              v_start, v_start + make_interval(mins => v_minutes), 'scheduled')
      returning id into v_id;
      v_created := v_created || jsonb_build_array(jsonb_build_object('id', v_id, 'starts_at', v_start));
    exception when others then
      v_skipped := v_skipped || jsonb_build_array(jsonb_build_object('starts_at', v_start, 'reason', sqlerrm));
    end;
  end loop;

  return jsonb_build_object('created', v_created, 'skipped', v_skipped) || public.package_numbers(v_school, v_pkg.id);
end;
$$;

-- Remarca uma aula agendada (outro dia/hora e, se quiser, outro professor). Mantém a duração.
create or replace function public.reschedule_lesson(p_lesson_id uuid, p_starts_at timestamptz, p_teacher_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_lesson public.lessons%rowtype;
  v_len interval;
begin
  select * into v_lesson from public.lessons l where l.school_id = v_school and l.id = p_lesson_id for update;
  if not found then raise exception 'Aula não encontrada nesta escola.'; end if;
  if v_lesson.status <> 'scheduled' then raise exception 'Só aulas agendadas podem ser remarcadas.'; end if;
  if p_starts_at is null then raise exception 'Escolha o novo dia e horário.'; end if;
  if p_teacher_id is not null and not exists (select 1 from public.teachers t where t.school_id = v_school and t.id = p_teacher_id and t.active) then
    raise exception 'Escolha um professor ativo desta escola.';
  end if;
  v_len := v_lesson.ends_at - v_lesson.starts_at;
  update public.lessons
     set starts_at = p_starts_at, ends_at = p_starts_at + v_len, teacher_id = coalesce(p_teacher_id, teacher_id)
   where school_id = v_school and id = v_lesson.id;
  return jsonb_build_object('id', v_lesson.id, 'starts_at', p_starts_at, 'ends_at', p_starts_at + v_len);
end;
$$;

-- ================================================================ permissões
revoke all on function public.list_package_students() from public, anon;
revoke all on function public.get_student_package_detail(uuid) from public, anon;
revoke all on function public.save_student_package_settings(uuid, uuid, uuid, uuid, jsonb, text) from public, anon;
revoke all on function public.adjust_student_package(uuid, integer, numeric, date, boolean) from public, anon;
revoke all on function public.record_package_payment(uuid, numeric, text, text, integer, date) from public, anon;
revoke all on function public.void_package_payment(uuid, text) from public, anon;
revoke all on function public.cancel_student_package(uuid, boolean) from public, anon;
revoke all on function public.schedule_package_lessons(uuid, jsonb, uuid, uuid, uuid) from public, anon;
revoke all on function public.reschedule_lesson(uuid, timestamptz, uuid) from public, anon;

grant execute on function public.list_package_students() to authenticated;
grant execute on function public.get_student_package_detail(uuid) to authenticated;
grant execute on function public.save_student_package_settings(uuid, uuid, uuid, uuid, jsonb, text) to authenticated;
grant execute on function public.adjust_student_package(uuid, integer, numeric, date, boolean) to authenticated;
grant execute on function public.record_package_payment(uuid, numeric, text, text, integer, date) to authenticated;
grant execute on function public.void_package_payment(uuid, text) to authenticated;
grant execute on function public.cancel_student_package(uuid, boolean) to authenticated;
grant execute on function public.schedule_package_lessons(uuid, jsonb, uuid, uuid, uuid) to authenticated;
grant execute on function public.reschedule_lesson(uuid, timestamptz, uuid) to authenticated;
