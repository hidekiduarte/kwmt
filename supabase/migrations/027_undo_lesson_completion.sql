-- =====================================================================
-- KWMT · 027 · Desfazer uma aula marcada como realizada
-- ---------------------------------------------------------------------
-- undo_lesson_completion(p_lesson_id, p_target):
--   p_target = 'cancelled'  → a aula não aconteceu (ou foi cancelada)
--   p_target = 'scheduled'  → foi confirmada sem querer; volta a ficar agendada
-- O que acontece:
--   * o valor do professor por esta aula some do relatório (registro financeiro
--     da aula é apagado e refeito se ela for confirmada de novo);
--   * aula de pacote: o crédito volta para o pacote (se o pacote tinha
--     acabado por causa dela, ele volta a ficar ativo);
--   * presença confirmada é limpa.
-- Recusa, com mensagem clara, quando:
--   * o professor já recebeu por esta aula (desmarcar no Financeiro antes);
--   * para cancelar, o aluno já pagou (estornar antes; ou voltar para agendada);
--   * o pacote está vencido ou cancelado.
-- Só o dono/sócio da escola. Cada alteração entra no registro de auditoria
-- (gatilhos já existentes em lessons).
-- As travas que impediam reabrir aula concluída e devolver crédito de pacote
-- continuam valendo para qualquer outro caminho: só esta função passa por elas.
-- Sem CASCADE. Não apaga pagamentos.
-- =====================================================================

-- trava de presença: aula concluída só pode ser reaberta por undo_lesson_completion
create or replace function public.guard_lesson_attendance_fields()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_authorized_lesson text;
begin
  -- Uma aula concluída não pode ser reaberta nem ter seu status revertido,
  -- a não ser pela função autorizada undo_lesson_completion().
  if old.status = 'completed' and new.status is distinct from old.status then
    if pg_catalog.current_setting('kwmt.undo_lesson_completion', true) is distinct from old.id::text then
      raise exception 'Completed lessons cannot be reopened';
    end if;
    if new.status not in ('cancelled', 'scheduled') or new.attendance_confirmed_at is not null or new.attendance_confirmed_by is not null then
      raise exception 'Desfazer aula realizada: estado inválido.';
    end if;
    return new;
  end if;

  -- Cancelamentos administrativos continuam permitidos; concluir aula ou
  -- alterar os campos de presença exige a RPC autorizada.
  if (new.status = 'completed' and old.status is distinct from 'completed')
     or new.attendance_confirmed_at is distinct from old.attendance_confirmed_at
     or new.attendance_confirmed_by is distinct from old.attendance_confirmed_by then
    v_authorized_lesson := pg_catalog.current_setting('kwmt.confirm_lesson_attendance', true);

    if v_authorized_lesson is distinct from old.id::text then
      raise exception 'Lesson completion and attendance fields can only be changed through confirm_lesson_attendance()';
    end if;
  end if;

  return new;
end;
$$;

-- trava do pacote: crédito consumido só volta (um por vez) por undo_lesson_completion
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

create or replace function public.undo_lesson_completion(p_lesson_id uuid, p_target text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_lesson public.lessons%rowtype;
  v_pkg public.student_packages%rowtype;
  v_receipts integer;
  v_payout numeric(10,2);
  v_credit boolean := false;
begin
  if p_target is null or p_target not in ('cancelled', 'scheduled') then
    raise exception 'Escolha se a aula foi cancelada ou se deve voltar para agendada.';
  end if;

  select * into v_lesson from public.lessons l
  where l.id = p_lesson_id and l.school_id = v_school
  for update;
  if not found then raise exception 'Aula não encontrada nesta escola.'; end if;
  if v_lesson.status <> 'completed' then raise exception 'Só aulas marcadas como realizadas podem ser desfeitas.'; end if;

  if exists (select 1 from public.lesson_payouts p where p.school_id = v_school and p.lesson_id = p_lesson_id) then
    raise exception 'O professor já recebeu por esta aula. No Financeiro, desmarque o pagamento desta aula ao professor e tente de novo.';
  end if;

  select count(*) into v_receipts
  from public.lesson_receipts r
  where r.school_id = v_school and r.lesson_id = p_lesson_id
    and not exists (select 1 from public.lesson_receipt_voids v where v.school_id = r.school_id and v.lesson_receipt_id = r.id);
  if p_target = 'cancelled' and v_receipts > 0 then
    raise exception 'Esta aula tem % pagamento(s) de aluno registrado(s). Estorne no histórico antes de cancelar, ou escolha voltar para agendada.', v_receipts;
  end if;

  if v_lesson.student_package_id is not null then
    select * into v_pkg from public.student_packages sp
    where sp.school_id = v_school and sp.id = v_lesson.student_package_id
    for update;
    if not found then raise exception 'Pacote desta aula não encontrado.'; end if;
    if v_pkg.status in ('expired', 'cancelled') then
      raise exception 'O pacote desta aula está encerrado; não dá para devolver o crédito.';
    end if;
    if p_target = 'scheduled' and v_pkg.expires_at is not null and v_pkg.expires_at <= now() then
      raise exception 'O pacote desta aula já venceu. Escolha cancelar a aula.';
    end if;
    if v_pkg.lessons_used < 1 then raise exception 'O pacote não tem crédito usado para devolver.'; end if;
    perform pg_catalog.set_config('kwmt.undo_package_credit', v_pkg.id::text, true);
    update public.student_packages
      set lessons_used = lessons_used - 1,
          status = case when status = 'completed' then 'active' else status end
    where school_id = v_school and id = v_pkg.id;
    perform pg_catalog.set_config('kwmt.undo_package_credit', '', true);
    v_credit := true;
  end if;

  select f.teacher_payout_amount into v_payout
  from public.lesson_financial_records f where f.school_id = v_school and f.lesson_id = p_lesson_id;
  delete from public.lesson_financial_records where school_id = v_school and lesson_id = p_lesson_id;

  perform pg_catalog.set_config('kwmt.undo_lesson_completion', p_lesson_id::text, true);
  update public.lessons
    set status = p_target, attendance_confirmed_at = null, attendance_confirmed_by = null
  where id = p_lesson_id and school_id = v_school;
  perform pg_catalog.set_config('kwmt.undo_lesson_completion', '', true);

  return jsonb_build_object(
    'lesson_id', p_lesson_id, 'status', p_target,
    'teacher_payout_removed', coalesce(v_payout, 0),
    'package_credit_returned', v_credit,
    'student_payments_kept', case when p_target = 'scheduled' then v_receipts else 0 end
  );
end;
$$;

revoke all on function public.undo_lesson_completion(uuid, text) from public, anon;
grant execute on function public.undo_lesson_completion(uuid, text) to authenticated;
