-- =====================================================================
-- KWMT · 021 · Sócios, aulas de durações diferentes e repasse por professor
-- ---------------------------------------------------------------------
-- 1) Sócio / administrador: o proprietário convida outra pessoa pelo
--    e-mail (link + WhatsApp). Ela cria a própria conta e entra na MESMA
--    escola como proprietária. Lista, cancela convite e remove sócio.
-- 2) Preços: o mesmo tipo de aula (ex.: avulsa adulto) pode ter mais de
--    uma duração, cada uma com seu preço (ex.: 60 min R$ 200 e
--    30 min R$ 100).
-- 3) Repasse por professor no mês: quantas aulas cada um deu, quanto
--    recebe, quanto já foi pago e quanto falta; botão para pagar o mês
--    de um professor de uma vez.
-- 4) Aula em grupo de 2 a 10 alunos (antes 2 ou 3).
-- 5) Corrigir o valor de uma aula concluída (estorna e relança, sem apagar).
-- Sem CASCADE. Não apaga dados.
-- =====================================================================

-- ------------------------------------------------------------ 1) sócios
create table if not exists public.owner_access_invites (
  id uuid primary key default gen_random_uuid(),
  token_hash text not null unique,
  school_id uuid not null references public.schools (id) on delete restrict,
  email text not null check (position('@' in email) > 1 and length(email) <= 160),
  name text check (name is null or length(name) <= 80),
  created_by uuid not null,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  claimed_at timestamptz,
  claimed_by uuid,
  revoked_at timestamptz
);
create index if not exists owner_access_invites_school_idx on public.owner_access_invites (school_id, email);
alter table public.owner_access_invites enable row level security;
revoke all on public.owner_access_invites from public, anon, authenticated;

create or replace function public.create_owner_access_invite(p_email text, p_name text default null)
returns text
language plpgsql security definer set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_email text := lower(trim(coalesce(p_email, '')));
  v_code text;
begin
  if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' or length(v_email) > 160 then raise exception 'Informe um e-mail válido.'; end if;
  if lower(coalesce(auth.jwt() ->> 'email', '')) = v_email then raise exception 'Esse é o seu próprio e-mail.'; end if;
  if exists (select 1 from public.school_members m join auth.users u on u.id = m.user_id
             where m.school_id = v_school and m.role = 'owner' and m.active and lower(u.email) = v_email) then
    raise exception 'Essa pessoa já é proprietária da escola.';
  end if;
  if (select count(*) from public.owner_access_invites i
      where i.school_id = v_school and i.claimed_at is null and i.revoked_at is null and i.expires_at > now()) >= 10 then
    raise exception 'Há convites demais em aberto. Cancele algum antes de criar outro.';
  end if;
  -- um convite válido por e-mail: o anterior deixa de valer
  update public.owner_access_invites set revoked_at = now()
  where school_id = v_school and email = v_email and claimed_at is null and revoked_at is null;

  v_code := upper(encode(extensions.gen_random_bytes(6), 'hex'));
  insert into public.owner_access_invites (token_hash, school_id, email, name, created_by, expires_at)
  values (encode(extensions.digest(v_code, 'sha256'), 'hex'), v_school, v_email,
          nullif(left(trim(coalesce(p_name, '')), 80), ''), auth.uid(), now() + interval '7 days');
  return v_code;
end;
$$;

create or replace function public.claim_owner_access(invite_code text)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_email text := lower(trim(coalesce(auth.jwt() ->> 'email', '')));
  v_invite public.owner_access_invites%rowtype;
begin
  if v_user is null then raise exception 'Entre na sua conta para usar o convite.'; end if;
  if nullif(trim(coalesce(invite_code, '')), '') is null then raise exception 'Informe o código do convite de sócio.'; end if;

  select * into v_invite from public.owner_access_invites i
  where i.token_hash = encode(extensions.digest(upper(regexp_replace(invite_code, '[^0-9A-Fa-f]', '', 'g')), 'sha256'), 'hex')
    and i.claimed_at is null and i.revoked_at is null and i.expires_at > now()
  for update;
  if not found then raise exception 'Convite inválido, expirado ou já usado. Peça um novo convite.'; end if;
  if v_invite.email <> v_email then raise exception 'Entre com o mesmo e-mail que recebeu o convite.'; end if;

  if exists (select 1 from public.school_members m
             where m.user_id = v_user and m.role = 'owner' and m.active and m.school_id <> v_invite.school_id) then
    raise exception 'Esta conta já é proprietária de outra escola. Use outro e-mail para entrar nesta escola.';
  end if;

  insert into public.school_members (school_id, user_id, role, active)
  values (v_invite.school_id, v_user, 'owner', true)
  on conflict (school_id, user_id) do update set role = 'owner', active = true;

  update public.owner_access_invites set claimed_at = now(), claimed_by = v_user where id = v_invite.id;
  return jsonb_build_object('school_id', v_invite.school_id);
end;
$$;

create or replace function public.list_school_owners()
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
begin
  return jsonb_build_object(
    'owners', coalesce((
      select jsonb_agg(jsonb_build_object('user_id', m.user_id, 'name', coalesce(nullif(p.full_name, ''), split_part(u.email, '@', 1)),
                                          'email', u.email, 'me', m.user_id = auth.uid(), 'since', m.created_at) order by m.created_at)
      from public.school_members m
      join auth.users u on u.id = m.user_id
      left join public.profiles p on p.id = m.user_id
      where m.school_id = v_school and m.role = 'owner' and m.active), '[]'::jsonb),
    'invites', coalesce((
      select jsonb_agg(jsonb_build_object('id', i.id, 'email', i.email, 'name', i.name, 'expires_at', i.expires_at) order by i.created_at desc)
      from public.owner_access_invites i
      where i.school_id = v_school and i.claimed_at is null and i.revoked_at is null and i.expires_at > now()), '[]'::jsonb));
end;
$$;

create or replace function public.revoke_owner_invite(p_invite_id uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
declare v_school uuid := public.current_owner_school();
begin
  update public.owner_access_invites set revoked_at = now()
  where id = p_invite_id and school_id = v_school and claimed_at is null and revoked_at is null;
  if not found then raise exception 'Convite não encontrado.'; end if;
end;
$$;

create or replace function public.remove_school_owner(p_user_id uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
declare v_school uuid := public.current_owner_school();
begin
  if p_user_id = auth.uid() then raise exception 'Você não pode remover a si mesmo. Peça para outro sócio fazer isso.'; end if;
  update public.school_members set active = false
  where school_id = v_school and user_id = p_user_id and role = 'owner' and active;
  if not found then raise exception 'Sócio não encontrado nesta escola.'; end if;
end;
$$;

-- ------------------------------------------------------------ 2) durações
drop index if exists public.lesson_types_school_kind_audience_key;
create unique index if not exists lesson_types_school_kind_audience_duration_key
  on public.lesson_types (school_id, kind, audience, duration_minutes) where kind is not null;

create or replace function public.get_lesson_prices()
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
begin
  return coalesce((
    select jsonb_agg(x.row order by x.k_ord, x.a_ord, x.duration)
    from (
      -- tipos cadastrados (todas as durações)
      select jsonb_build_object('kind', lt.kind, 'audience', lt.audience,
               'label', public.lesson_kind_label(lt.kind, lt.audience),
               'lesson_type_id', lt.id, 'price', lt.price, 'duration_minutes', lt.duration_minutes, 'active', lt.active) as row,
             k.ord as k_ord, a.ord as a_ord, lt.duration_minutes as duration
      from public.lesson_types lt
      join (values ('avulsa', 1), ('pacote', 2), ('grupo', 3)) k(kind, ord) on k.kind = lt.kind
      join (values ('adulto', 1), ('crianca', 2)) a(audience, ord) on a.audience = lt.audience
      where lt.school_id = v_school
      union all
      -- combinações ainda sem nenhum preço: uma linha vazia de 60 min
      select jsonb_build_object('kind', k.kind, 'audience', a.audience,
               'label', public.lesson_kind_label(k.kind, a.audience),
               'lesson_type_id', null, 'price', 0, 'duration_minutes', 60, 'active', false),
             k.ord, a.ord, 60
      from (values ('avulsa', 1), ('pacote', 2), ('grupo', 3)) k(kind, ord)
      cross join (values ('adulto', 1), ('crianca', 2)) a(audience, ord)
      where not exists (select 1 from public.lesson_types lt
                        where lt.school_id = v_school and lt.kind = k.kind and lt.audience = a.audience)
    ) x), '[]'::jsonb);
end;
$$;

create or replace function public.set_lesson_prices(p jsonb)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  r jsonb;
  v_id uuid;
  v_price numeric;
  v_duration integer;
  v_active boolean;
  v_name text;
begin
  if jsonb_typeof(p) is distinct from 'array' then raise exception 'Lista de preços inválida.'; end if;
  for r in select * from jsonb_array_elements(p) loop
    if r->>'kind' not in ('avulsa', 'pacote', 'grupo') or r->>'audience' not in ('adulto', 'crianca') then
      raise exception 'Tipo de aula inválido.';
    end if;
    v_id := nullif(r->>'lesson_type_id', '')::uuid;
    v_price := nullif(r->>'price', '')::numeric;
    v_duration := coalesce(nullif(r->>'duration_minutes', '')::int, 60);
    if v_price is not null and (v_price < 0 or v_price > 100000) then raise exception 'Preço inválido.'; end if;
    if v_duration < 15 or v_duration > 600 then raise exception 'Duração: de 15 a 600 minutos.'; end if;
    v_active := coalesce(v_price, 0) > 0;
    v_name := public.lesson_kind_label(r->>'kind', r->>'audience') || ' · ' || v_duration || ' min';

    -- compatibilidade com a tela antiga (sem lesson_type_id): usa a única
    -- linha existente daquele tipo, como antes
    if v_id is null and not (r ? 'lesson_type_id') then
      select lt.id into v_id from public.lesson_types lt
      where lt.school_id = v_school and lt.kind = r->>'kind' and lt.audience = r->>'audience'
        and (select count(*) from public.lesson_types x
             where x.school_id = v_school and x.kind = r->>'kind' and x.audience = r->>'audience') = 1;
    end if;

    -- linha nova vazia: não cria nada
    if v_id is null and not v_active then continue; end if;

    begin
      if v_id is not null then
        update public.lesson_types
        set price = coalesce(v_price, price), duration_minutes = v_duration, active = v_active, name = v_name,
            category = case r->>'kind' when 'grupo' then 'group' when 'avulsa' then 'private' else 'other' end
        where id = v_id and school_id = v_school and kind = r->>'kind' and audience = r->>'audience';
        if not found then raise exception 'Preço não encontrado. Recarregue a página.'; end if;
      else
        insert into public.lesson_types (school_id, name, category, duration_minutes, price, active, kind, audience)
        values (v_school, v_name, case r->>'kind' when 'grupo' then 'group' when 'avulsa' then 'private' else 'other' end,
                v_duration, v_price, true, r->>'kind', r->>'audience')
        on conflict (school_id, kind, audience, duration_minutes) where kind is not null
        do update set price = excluded.price, active = true, name = excluded.name;
      end if;
    exception when unique_violation then
      raise exception 'Já existe um preço de % min para % — use durações diferentes.', v_duration, public.lesson_kind_label(r->>'kind', r->>'audience');
    end;
  end loop;
  return public.get_lesson_prices();
end;
$$;

-- ------------------------------------------------------------ 3) repasse por professor
create or replace function public.get_teacher_payout_report(p_month date default null)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_month date := date_trunc('month', coalesce(p_month, (now() at time zone 'America/Sao_Paulo')::date))::date;
  v_start timestamptz := v_month::timestamp at time zone 'America/Sao_Paulo';
  v_end timestamptz := (v_month + interval '1 month')::timestamp at time zone 'America/Sao_Paulo';
begin
  return (
    with done as (
      select l.id, l.teacher_id, l.starts_at, l.student_id, f.teacher_payout_amount as amount,
             p.amount as paid_amount, p.paid_at, public.lesson_payout_kind(l.id) as kind,
             (l.starts_at >= v_start and l.starts_at < v_end) as in_month
      from public.lessons l
      join public.lesson_financial_records f on f.school_id = l.school_id and f.lesson_id = l.id
      left join public.lesson_payouts p on p.school_id = l.school_id and p.lesson_id = l.id
      where l.school_id = v_school and l.status = 'completed'
    ), per as (
      select t.id, t.name, t.active,
             (select count(*) from done d where d.teacher_id = t.id and d.in_month) as lessons,
             coalesce((select sum(d.amount) from done d where d.teacher_id = t.id and d.in_month), 0) as total,
             coalesce((select sum(d.paid_amount) from done d where d.teacher_id = t.id and d.in_month), 0) as paid,
             coalesce((select sum(d.amount) from done d where d.teacher_id = t.id and d.in_month and d.paid_amount is null), 0) as due,
             coalesce((select sum(d.amount) from done d where d.teacher_id = t.id and d.paid_amount is null), 0) as due_all,
             (select count(*) from public.lessons l where l.school_id = v_school and l.teacher_id = t.id and l.status = 'scheduled'
                and l.starts_at >= v_start and l.starts_at < v_end) as scheduled,
             coalesce((select jsonb_agg(jsonb_build_object('lesson_id', d.id, 'starts_at', d.starts_at, 'kind', d.kind,
                         'student', coalesce((select string_agg(s.name, ', ') from public.lesson_payers(d.id) lp
                                              join public.students s on s.id = lp.student_id), ''),
                         'amount', d.amount, 'paid', d.paid_amount is not null) order by d.starts_at)
                       from done d where d.teacher_id = t.id and d.in_month), '[]'::jsonb) as items
      from public.teachers t
      where t.school_id = v_school
    )
    select jsonb_build_object(
      'month', to_char(v_month, 'YYYY-MM'),
      'teachers', coalesce((select jsonb_agg(jsonb_build_object('teacher_id', id, 'name', name, 'lessons', lessons,
                    'total', total, 'paid', paid, 'due', due, 'due_all', due_all, 'scheduled', scheduled, 'items', items)
                    order by due desc, lower(name))
                  from per where active or lessons > 0 or due_all > 0), '[]'::jsonb),
      'total', coalesce((select sum(total) from per), 0),
      'due', coalesce((select sum(due) from per), 0),
      'paid', coalesce((select sum(paid) from per), 0)));
end;
$$;

create or replace function public.pay_teacher_month(p_teacher_id uuid, p_month date default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_month date := date_trunc('month', coalesce(p_month, (now() at time zone 'America/Sao_Paulo')::date))::date;
  v_start timestamptz := v_month::timestamp at time zone 'America/Sao_Paulo';
  v_end timestamptz := (v_month + interval '1 month')::timestamp at time zone 'America/Sao_Paulo';
  v_count integer;
  v_amount numeric;
begin
  if not exists (select 1 from public.teachers t where t.id = p_teacher_id and t.school_id = v_school) then
    raise exception 'Professor não encontrado nesta escola.';
  end if;
  with ins as (
    insert into public.lesson_payouts (school_id, lesson_id, teacher_id, amount, paid_at)
    select v_school, l.id, l.teacher_id, f.teacher_payout_amount, now()
    from public.lessons l
    join public.lesson_financial_records f on f.school_id = l.school_id and f.lesson_id = l.id
    where l.school_id = v_school and l.teacher_id = p_teacher_id and l.status = 'completed'
      and l.starts_at >= v_start and l.starts_at < v_end
      and not exists (select 1 from public.lesson_payouts p where p.school_id = l.school_id and p.lesson_id = l.id)
    on conflict (school_id, lesson_id) do nothing
    returning amount
  )
  select count(*), coalesce(sum(amount), 0) into v_count, v_amount from ins;
  if v_count = 0 then raise exception 'Não há repasse em aberto deste professor neste mês.'; end if;
  return jsonb_build_object('lessons', v_count, 'amount', v_amount);
end;
$$;


-- ------------------------------------------------------------ 4) turma de 2 a 10 alunos
-- Antes: 2 ou 3. Cada aluno continua pagando o preço "por aluno" da aula em
-- grupo (ex.: R$150 → 2 alunos R$300, 4 alunos R$600). Linhas antigas (1 a 3)
-- continuam válidas.
alter table public.lesson_group_students drop constraint if exists lesson_group_students_position_check;
alter table public.lesson_group_students add constraint lesson_group_students_position_check check (position between 1 and 10);

create or replace function public.create_private_lesson(p_student_id uuid, p_student_name text, p_teacher_id uuid, p_lesson_type_id uuid, p_location_id uuid, p_starts_at timestamp with time zone, p_paid boolean DEFAULT false, p_payment_method text DEFAULT NULL::text, p_student_phone text DEFAULT NULL::text, p_payment_channel text DEFAULT 'direct'::text, p_installments integer DEFAULT 1, p_group_students jsonb DEFAULT '[]'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_school uuid := public.current_owner_school();
  v_student uuid;
  v_type public.lesson_types%rowtype;
  v_lesson uuid;
  v_quote jsonb := null;
  v_extras jsonb := coalesce(p_group_students, '[]'::jsonb);
  v_group boolean;
  v_members uuid[] := '{}';
  v_extra jsonb;
  v_id uuid;
begin
  if p_starts_at is null then raise exception 'Informe a data e o horário da aula.'; end if;
  if jsonb_typeof(v_extras) <> 'array' then raise exception 'Lista de alunos da turma inválida.'; end if;

  select * into v_type from public.lesson_types lt
  where lt.id = p_lesson_type_id and lt.school_id = v_school and lt.active = true;
  if not found then raise exception 'Escolha o tipo de aula (adulto ou criança).'; end if;
  if v_type.price <= 0 then raise exception 'Este tipo de aula não tem preço definido.'; end if;
  v_group := v_type.kind = 'grupo';

  if v_group then
    if jsonb_array_length(v_extras) < 1 or jsonb_array_length(v_extras) > 9 then
      raise exception 'A aula em grupo é de 2 a 10 alunos.';
    end if;
    if p_paid then
      raise exception 'Na aula em grupo, cada aluno paga a sua parte: registre os pagamentos no histórico.';
    end if;
  elsif jsonb_array_length(v_extras) > 0 then
    raise exception 'Só a aula em grupo pode ter mais de um aluno.';
  end if;

  if not exists (select 1 from public.teachers t where t.id = p_teacher_id and t.school_id = v_school and t.active = true) then
    raise exception 'Escolha um professor ativo da escola.';
  end if;

  if p_paid then
    if p_payment_method is null or p_payment_method not in ('cash','pix','credit_card','debit_card','bank_transfer','other') then
      raise exception 'Informe a forma de pagamento.';
    end if;
    v_quote := public.compute_payment_quote(v_type.price,
      public.school_fee_rate(v_school, p_payment_channel, p_payment_method, p_installments));
  end if;

  v_student := public.resolve_owner_student(v_school, p_student_id, p_student_name, p_student_phone);
  v_members := array[v_student];

  for v_extra in select * from jsonb_array_elements(v_extras) loop
    if jsonb_typeof(v_extra) <> 'object' then raise exception 'Lista de alunos da turma inválida.'; end if;
    v_id := public.resolve_owner_student(v_school, nullif(v_extra->>'student_id', '')::uuid,
                                         v_extra->>'name', v_extra->>'phone');
    if v_id = any(v_members) then
      raise exception 'O mesmo aluno foi escolhido duas vezes na turma.';
    end if;
    v_members := v_members || v_id;
  end loop;

  insert into public.lessons (school_id, student_id, teacher_id, starts_at, ends_at, status,
                              lesson_type_id, location_id)
  values (v_school, v_student, p_teacher_id, p_starts_at,
          p_starts_at + make_interval(mins => v_type.duration_minutes), 'scheduled',
          v_type.id, p_location_id)
  returning id into v_lesson;

  if v_group then
    insert into public.lesson_group_students (school_id, lesson_id, student_id, position)
    select v_school, v_lesson, u.m, u.o from unnest(v_members) with ordinality u(m, o);
  end if;

  if p_paid then
    insert into public.lesson_receipts (school_id, lesson_id, student_id, amount, payment_method,
                                        payment_channel, installments, fee_rate, charged_amount, fee_amount)
    values (v_school, v_lesson, v_student, v_type.price, p_payment_method,
            coalesce(p_payment_channel, 'direct'), coalesce(p_installments, 1),
            (v_quote->>'rate')::numeric, (v_quote->>'charged')::numeric, (v_quote->>'fee')::numeric);
  end if;

  return jsonb_build_object('lesson_id', v_lesson, 'student_id', v_student, 'price', v_type.price,
                            'total', v_type.price * cardinality(v_members), 'group', v_group,
                            'quote', v_quote, 'student', public.student_summary(v_student),
                            'students', (select jsonb_agg(public.student_summary(m) order by o)
                                         from unnest(v_members) with ordinality u(m, o)));
end;
$function$;


-- ------------------------------------------------------------ 5) corrigir o valor de uma aula concluída
-- Ex.: turma de 2 lançada com R$300 POR ALUNO (R$600) quando o certo era
-- R$300 NO TOTAL. O dono informa o total da aula; o app divide por aluno,
-- estorna os pagamentos antigos (fica registrado o motivo, nada é apagado)
-- e lança de novo com o valor certo, na mesma forma de pagamento. O repasse
-- do professor em % acompanha; em R$ fica igual. Não vale se o repasse do
-- professor já foi pago (reabra antes) nem para aula de pacote.
create or replace function public.correct_lesson_price(p_lesson_id uuid, p_total numeric)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_lesson public.lessons%rowtype;
  v_kind text;
  v_count integer;
  v_old numeric(10,2);
  v_per numeric(10,2);
  v_payout numeric(10,2);
  v_rule_type text;
  v_rule_value numeric;
  v_fixed integer := 0;
  r record;
  v_quote jsonb;
begin
  if p_total is null or p_total <= 0 or p_total > 100000 then raise exception 'Informe o valor total da aula.'; end if;
  select * into v_lesson from public.lessons l where l.id = p_lesson_id and l.school_id = v_school for update;
  if not found then raise exception 'Aula não encontrada nesta escola.'; end if;
  if v_lesson.student_package_id is not null then raise exception 'Aula de pacote: o valor vem do pacote.'; end if;
  if v_lesson.status <> 'completed' then
    raise exception 'Só dá para corrigir aula concluída. Para as próximas, ajuste o preço em Ajustes → Preços das aulas.';
  end if;
  select f.gross_amount, f.teacher_payout_amount into v_old, v_payout
  from public.lesson_financial_records f where f.school_id = v_school and f.lesson_id = p_lesson_id for update;
  if not found then raise exception 'Esta aula ainda não tem valores calculados.'; end if;
  if exists (select 1 from public.lesson_payouts p where p.school_id = v_school and p.lesson_id = p_lesson_id) then
    raise exception 'O repasse do professor desta aula já foi pago. Reabra o repasse antes de corrigir o valor.';
  end if;

  select coalesce(lt.kind, case lt.category when 'group' then 'grupo' else 'avulsa' end) into v_kind
  from public.lesson_types lt where lt.id = v_lesson.lesson_type_id;
  v_count := case when v_kind = 'grupo' then greatest(public.lesson_student_count(p_lesson_id), 1) else 1 end;
  v_per := round(p_total / v_count, 2);
  p_total := round(p_total, 2);

  -- repasse em % acompanha o novo valor; em R$ não muda
  select k.payout_type, k.payout_value into v_rule_type, v_rule_value
  from public.teacher_kind_rates k where k.teacher_id = v_lesson.teacher_id and k.kind = v_kind;
  if not found then
    select pr.payout_type, pr.payout_value into v_rule_type, v_rule_value
    from public.teacher_payout_rules pr
    where pr.school_id = v_school and pr.teacher_id = v_lesson.teacher_id
      and (pr.lesson_type_id = v_lesson.lesson_type_id or pr.lesson_type_id is null)
    order by (pr.lesson_type_id is not null) desc limit 1;
  end if;
  if v_rule_type = 'percentage' then v_payout := round(p_total * v_rule_value / 100, 2); end if;

  update public.lesson_financial_records set gross_amount = p_total, teacher_payout_amount = v_payout
  where school_id = v_school and lesson_id = p_lesson_id;

  for r in
    select x.* from public.lesson_receipts x
    where x.school_id = v_school and x.lesson_id = p_lesson_id and x.amount <> v_per
      and not exists (select 1 from public.lesson_receipt_voids v where v.school_id = x.school_id and v.lesson_receipt_id = x.id)
    order by x.received_at
  loop
    insert into public.lesson_receipt_voids (school_id, lesson_receipt_id, reason)
    values (v_school, r.id, 'Valor da aula corrigido: ' || to_char(r.amount, 'FM999990.00') || ' → ' || to_char(v_per, 'FM999990.00') || ' por aluno');
    v_quote := public.compute_payment_quote(v_per,
      public.school_fee_rate(v_school, r.payment_channel, r.payment_method, r.installments));
    insert into public.lesson_receipts (school_id, lesson_id, student_id, amount, payment_method,
                                        payment_channel, installments, fee_rate, charged_amount, fee_amount)
    values (v_school, p_lesson_id, r.student_id, v_per, r.payment_method, r.payment_channel, r.installments,
            (v_quote->>'rate')::numeric, (v_quote->>'charged')::numeric, (v_quote->>'fee')::numeric);
    v_fixed := v_fixed + 1;
  end loop;

  return jsonb_build_object('old_total', v_old, 'total', p_total, 'per_student', v_per, 'students', v_count,
                            'payments_fixed', v_fixed, 'teacher_payout', v_payout);
end;
$$;
revoke all on function public.correct_lesson_price(uuid, numeric) from public, anon;
grant execute on function public.correct_lesson_price(uuid, numeric) to authenticated;

-- ------------------------------------------------------------ permissões
revoke all on function public.create_owner_access_invite(text, text) from public, anon;
revoke all on function public.claim_owner_access(text) from public, anon;
revoke all on function public.list_school_owners() from public, anon;
revoke all on function public.revoke_owner_invite(uuid) from public, anon;
revoke all on function public.remove_school_owner(uuid) from public, anon;
revoke all on function public.get_teacher_payout_report(date) from public, anon;
revoke all on function public.pay_teacher_month(uuid, date) from public, anon;
grant execute on function public.create_owner_access_invite(text, text) to authenticated;
grant execute on function public.claim_owner_access(text) to authenticated;
grant execute on function public.list_school_owners() to authenticated;
grant execute on function public.revoke_owner_invite(uuid) to authenticated;
grant execute on function public.remove_school_owner(uuid) to authenticated;
grant execute on function public.get_teacher_payout_report(date) to authenticated;
grant execute on function public.pay_teacher_month(uuid, date) to authenticated;
