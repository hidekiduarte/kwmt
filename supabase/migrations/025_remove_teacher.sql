-- =====================================================================
-- KWMT · 025 · Excluir professor da escola
-- ---------------------------------------------------------------------
-- remove_school_teacher(p_teacher_id):
--  * só o dono/sócio da escola do professor;
--  * recusa se ele ainda tem aula marcada (ou sem presença confirmada),
--    pedido de aluno esperando resposta ou valor a receber em aberto —
--    a mensagem diz o que resolver antes;
--  * professor sem nenhum histórico: é apagado de vez (as regras de valor
--    e convites dele saem junto, pelas chaves já existentes);
--  * professor com histórico: sai da equipe (active = false), perde o
--    acesso ao app e os convites pendentes; aulas e pagamentos antigos
--    continuam guardados nos relatórios.
-- Se o professor também é dono da escola, o acesso de dono não muda.
-- Sem CASCADE. Não apaga aulas nem pagamentos.
-- =====================================================================

create or replace function public.remove_school_teacher(p_teacher_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_teacher public.teachers%rowtype;
  v_open integer;
  v_requests integer;
  v_due numeric(10,2);
begin
  select * into v_teacher from public.teachers t
  where t.id = p_teacher_id and t.school_id = v_school and t.active
  for update;
  if not found then raise exception 'Professor não encontrado nesta escola.'; end if;

  select count(*) into v_open from public.lessons l
  where l.school_id = v_school and l.teacher_id = p_teacher_id and l.status = 'scheduled';
  if v_open > 0 then
    raise exception '% tem % aula(s) marcada(s) ou sem presença confirmada. Passe para outro professor, confirme ou cancele antes de excluir.', v_teacher.name, v_open;
  end if;

  select count(*) into v_requests from public.booking_requests b
  where b.school_id = v_school and b.teacher_id = p_teacher_id and b.status = 'pending';
  if v_requests > 0 then
    raise exception '% tem % pedido(s) de aluno esperando resposta. Responda antes de excluir.', v_teacher.name, v_requests;
  end if;

  select coalesce(sum(f.teacher_payout_amount), 0) into v_due
  from public.lessons l
  join public.lesson_financial_records f on f.school_id = l.school_id and f.lesson_id = l.id
  where l.school_id = v_school and l.teacher_id = p_teacher_id and l.status = 'completed'
    and not exists (select 1 from public.lesson_payouts p where p.school_id = l.school_id and p.lesson_id = l.id);
  if v_due > 0 then
    raise exception 'Ainda falta pagar R$ % a %. Marque como pago no Financeiro antes de excluir.',
      replace(to_char(v_due, 'FM999999990.00'), '.', ','), v_teacher.name;
  end if;

  -- acesso ao app: só a ligação de professor; dono continua dono
  if v_teacher.user_id is not null then
    update public.school_members m set active = false
    where m.school_id = v_school and m.user_id = v_teacher.user_id and m.role = 'teacher' and m.active;
  end if;

  if not exists (select 1 from public.lessons l where l.school_id = v_school and l.teacher_id = p_teacher_id)
     and not exists (select 1 from public.lesson_payouts p where p.school_id = v_school and p.teacher_id = p_teacher_id)
     and not exists (select 1 from public.booking_requests b where b.school_id = v_school and b.teacher_id = p_teacher_id) then
    delete from public.teachers where id = p_teacher_id and school_id = v_school;
    return jsonb_build_object('action', 'deleted', 'name', v_teacher.name);
  end if;

  delete from public.teacher_access_invites where school_id = v_school and teacher_id = p_teacher_id and claimed_at is null;
  update public.teachers set active = false, user_id = null where id = p_teacher_id and school_id = v_school;
  return jsonb_build_object('action', 'removed', 'name', v_teacher.name);
end;
$$;

revoke all on function public.remove_school_teacher(uuid) from public, anon;
grant execute on function public.remove_school_teacher(uuid) to authenticated;
