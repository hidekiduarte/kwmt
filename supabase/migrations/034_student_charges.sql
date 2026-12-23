-- KWMT · 034 — Cobrar os alunos: quem deve, quanto e de quê; registro de cobrança; receber várias aulas de uma vez.
-- 1) list_student_debts(): por aluno, as aulas avulsas/em grupo sem pagamento (dadas e marcadas)
--    e o saldo dos pacotes em aberto. Não entra: aula cancelada, aula de pacote (o pacote é cobrado inteiro)
--    e aula sem valor definido.
-- 2) student_charges + log_student_charge(): guarda quando o aluno foi cobrado (aparece "cobrado há 2 dias").
-- 3) record_student_payment(): registra o pagamento de várias aulas do aluno de uma vez
--    (usa o mesmo registro de sempre, aula por aula; pagamento em dobro continua bloqueado).
-- Só o dono da escola. Sem CASCADE em comandos. Não apaga dados.

create table if not exists public.student_charges (
  id uuid primary key default gen_random_uuid(),
  school_id uuid not null references public.schools(id) on delete cascade,
  student_id uuid not null,
  amount numeric(10,2) not null check (amount > 0 and amount <= 1000000),
  items integer not null default 0 check (items between 0 and 500),
  channel text not null default 'whatsapp' check (channel in ('whatsapp', 'copy')),
  created_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  foreign key (school_id, student_id) references public.students(school_id, id) on delete cascade
);
create index if not exists idx_student_charges_student on public.student_charges (school_id, student_id, created_at desc);
alter table public.student_charges enable row level security;
drop policy if exists "owner reads student charges" on public.student_charges;
create policy "owner reads student charges" on public.student_charges
  for select to authenticated using (public.is_school_owner(school_id));
revoke all on public.student_charges from anon, authenticated;
grant select on public.student_charges to authenticated;

-- ================================================================ quem deve
create or replace function public.list_student_debts()
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare v_school uuid := public.current_owner_school();
begin
  return coalesce((
    with owed as (
      select p.student_id, l.id as lesson_id, l.starts_at, l.status, lt.kind, lt.audience,
             public.lesson_amount_per_student(l.id) as amount, t.name as teacher,
             exists (select 1 from public.lesson_group_students g where g.lesson_id = l.id) as is_group
      from public.lessons l
      join public.lesson_types lt on lt.id = l.lesson_type_id
      left join public.teachers t on t.school_id = l.school_id and t.id = l.teacher_id
      cross join lateral (
        select g.student_id from public.lesson_group_students g where g.lesson_id = l.id
        union all
        select l.student_id where not exists (select 1 from public.lesson_group_students g where g.lesson_id = l.id)
      ) p
      where l.school_id = v_school and l.student_package_id is null and l.status in ('completed', 'scheduled')
        and not exists (
          select 1 from public.lesson_receipts r
          where r.school_id = l.school_id and r.lesson_id = l.id and coalesce(r.student_id, l.student_id) = p.student_id
            and not exists (select 1 from public.lesson_receipt_voids v where v.school_id = r.school_id and v.lesson_receipt_id = r.id))
    ), lessons_by_student as (
      select o.student_id,
             coalesce(sum(o.amount) filter (where o.status = 'completed'), 0) as done_total,
             coalesce(sum(o.amount) filter (where o.status = 'scheduled'), 0) as scheduled_total,
             jsonb_agg(jsonb_build_object('lesson_id', o.lesson_id, 'starts_at', o.starts_at, 'status', o.status,
                                          'kind', o.kind, 'audience', o.audience, 'amount', o.amount,
                                          'teacher', o.teacher, 'group', o.is_group) order by o.starts_at) as lessons
      from owed o where o.amount is not null and o.amount > 0
      group by o.student_id
    ), pk as (
      select sp.student_id, sum(x.outstanding) as package_total,
             jsonb_agg(jsonb_build_object('package_id', sp.id, 'lessons_purchased', sp.lessons_purchased,
                                          'contracted', sp.contracted_amount, 'outstanding', x.outstanding,
                                          'purchased_at', sp.purchased_at) order by sp.purchased_at) as packages
      from public.student_packages sp
      cross join lateral (select public.package_outstanding_amount(sp.school_id, sp.id) as outstanding) x
      where sp.school_id = v_school and sp.status <> 'cancelled' and x.outstanding > 0
      group by sp.student_id
    )
    select jsonb_agg(jsonb_build_object(
        'student_id', s.id, 'name', s.name, 'phone', s.phone, 'removed', s.removed_at is not null,
        'done_total', coalesce(lb.done_total, 0), 'scheduled_total', coalesce(lb.scheduled_total, 0),
        'package_total', coalesce(pk.package_total, 0),
        'total', coalesce(lb.done_total, 0) + coalesce(pk.package_total, 0),
        'lessons', coalesce(lb.lessons, '[]'::jsonb), 'packages', coalesce(pk.packages, '[]'::jsonb),
        'last_charge_at', (select max(c.created_at) from public.student_charges c where c.school_id = s.school_id and c.student_id = s.id),
        'charges', (select count(*) from public.student_charges c where c.school_id = s.school_id and c.student_id = s.id))
      order by coalesce(lb.done_total, 0) + coalesce(pk.package_total, 0) desc, coalesce(lb.scheduled_total, 0) desc, lower(s.name))
    from public.students s
    left join lessons_by_student lb on lb.student_id = s.id
    left join pk on pk.student_id = s.id
    where s.school_id = v_school and (lb.student_id is not null or pk.student_id is not null)
  ), '[]'::jsonb);
end;
$$;
revoke all on function public.list_student_debts() from public, anon;
grant execute on function public.list_student_debts() to authenticated;

-- ================================================================ registro da cobrança
create or replace function public.log_student_charge(p_student_id uuid, p_amount numeric, p_items integer default 0, p_channel text default 'whatsapp')
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_school uuid := public.current_owner_school(); v_id uuid;
begin
  if not exists (select 1 from public.students s where s.school_id = v_school and s.id = p_student_id) then
    raise exception 'Aluno não encontrado nesta escola.';
  end if;
  if p_amount is null or p_amount <= 0 or p_amount > 1000000 then raise exception 'Valor da cobrança inválido.'; end if;
  insert into public.student_charges (school_id, student_id, amount, items, channel)
  values (v_school, p_student_id, round(p_amount, 2), least(greatest(coalesce(p_items, 0), 0), 500),
          case when p_channel = 'copy' then 'copy' else 'whatsapp' end)
  returning id into v_id;
  return jsonb_build_object('charge_id', v_id, 'created_at', now());
end;
$$;
revoke all on function public.log_student_charge(uuid, numeric, integer, text) from public, anon;
grant execute on function public.log_student_charge(uuid, numeric, integer, text) to authenticated;

-- ================================================================ receber várias aulas de uma vez
create or replace function public.record_student_payment(p_student_id uuid, p_lesson_ids uuid[], p_method text,
                                                         p_channel text default 'direct', p_installments integer default 1)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_lesson uuid;
  v_r jsonb;
  v_n integer := 0;
  v_total numeric(10,2) := 0;
begin
  if not exists (select 1 from public.students s where s.school_id = v_school and s.id = p_student_id) then
    raise exception 'Aluno não encontrado nesta escola.';
  end if;
  if p_lesson_ids is null or cardinality(p_lesson_ids) = 0 then raise exception 'Escolha as aulas que o aluno pagou.'; end if;
  if cardinality(p_lesson_ids) > 100 then raise exception 'Escolha no máximo 100 aulas por vez.'; end if;
  for v_lesson in select distinct x from unnest(p_lesson_ids) x loop
    if not exists (select 1 from public.lessons l where l.school_id = v_school and l.id = v_lesson
                   and l.student_package_id is null and l.status <> 'cancelled') then
      raise exception 'Uma das aulas escolhidas não pode ser cobrada (cancelada, de pacote ou de outra escola).';
    end if;
    if not exists (select 1 from public.lesson_payers(v_lesson) p where p.student_id = p_student_id) then
      raise exception 'Uma das aulas escolhidas não é deste aluno.';
    end if;
    v_r := public.record_lesson_payment(v_lesson, p_method, coalesce(p_channel, 'direct'), coalesce(p_installments, 1), p_student_id);
    v_n := v_n + 1;
    v_total := v_total + coalesce((v_r ->> 'amount')::numeric, 0);
  end loop;
  return jsonb_build_object('lessons', v_n, 'amount', v_total);
end;
$$;
revoke all on function public.record_student_payment(uuid, uuid[], text, text, integer) from public, anon;
grant execute on function public.record_student_payment(uuid, uuid[], text, text, integer) to authenticated;
