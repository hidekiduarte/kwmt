-- 041_remove_student_clears_past_lessons.sql
-- KWMT · Ao remover um aluno, as aulas dele que já passaram e continuavam "agendadas" são canceladas.
--
-- Por quê: o aluno removido ficava preso em "Aulas que já passaram" (o pacote dele é encerrado na remoção,
-- então a aula não podia mais virar realizada nem pelo automático). A 040 passou a BLOQUEAR a remoção nesse
-- caso; o dono pediu o contrário: remover e a aula sumir da lista.
--
-- Regras:
--  * aulas futuras continuam bloqueando a remoção (como antes);
--  * aulas que já começaram, ainda "agendadas" e só desse aluno (particular/pacote) viram "cancelada";
--  * aulas de turma não são canceladas (os outros alunos continuam);
--  * aulas já realizadas e pagamentos não mudam; nada é apagado.
-- Sem DROP, sem CASCADE.

begin;

create or replace function public.remove_student(p_student_id uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_school uuid := public.current_owner_school();
  v_summary jsonb;
  v_future integer;
  v_cleared integer := 0;
begin
  if not exists (select 1 from public.students s
                 where s.id = p_student_id and s.school_id = v_school and s.removed_at is null) then
    raise exception 'Aluno não encontrado nesta escola.';
  end if;

  select count(*) into v_future from public.lessons l
  where l.school_id = v_school and l.status = 'scheduled' and l.starts_at > now()
    and l.id in (select public.student_lesson_ids(p_student_id));
  if v_future > 0 then
    raise exception 'Este aluno tem % aula(s) marcada(s). Cancele essas aulas antes de remover.', v_future;
  end if;

  -- 041: aulas que já passaram e não foram marcadas como realizadas saem da lista (viram canceladas)
  update public.lessons l set status = 'cancelled'
  where l.school_id = v_school and l.student_id = p_student_id
    and l.status = 'scheduled' and l.starts_at <= now();
  get diagnostics v_cleared = row_count;

  v_summary := public.student_summary(p_student_id);

  if (v_summary->>'can_delete')::boolean then
    delete from public.student_access_invites where student_id = p_student_id;
    delete from public.student_private_details where student_id = p_student_id;
    delete from public.students where id = p_student_id;
    return jsonb_build_object('action', 'deleted', 'lessons_cancelled', v_cleared);
  end if;

  delete from public.student_access_invites where student_id = p_student_id and claimed_at is null;
  delete from public.student_private_details where student_id = p_student_id;
  update public.student_accounts set active = false where student_id = p_student_id and active;
  update public.booking_requests set status = 'rejected' where student_id = p_student_id and status = 'pending';
  update public.student_packages set status = 'cancelled' where student_id = p_student_id and status = 'active';
  update public.students set name = 'Aluno removido', phone = null, removed_at = now() where id = p_student_id;
  return jsonb_build_object('action', 'removed', 'lessons_cancelled', v_cleared);
end;
$function$;

commit;
