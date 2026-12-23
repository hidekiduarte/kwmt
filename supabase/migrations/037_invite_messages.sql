-- KWMT · 037 — Convites com mensagens claras.
-- Antes, todo erro de convite dizia "inválido, expirado ou já utilizado" e "use o mesmo e-mail".
-- Agora a pessoa fica sabendo o que aconteceu:
--   · convite já usado / passou da validade / cancelado pela escola;
--   · código de outro tipo (ex.: convite de professor digitado como aluno) → diz qual opção escolher;
--   · código não encontrado → pede para conferir;
--   · e-mail diferente → mostra para qual e-mail o convite foi feito, mascarado (eh•••@gmail.com).
-- Só quem tem o código recebe essas informações. A regra de quem pode entrar não muda.
-- O código passa a aceitar traços e espaços também nos convites de aluno e professor (como já era no de sócio).
-- Sem CASCADE. Não apaga dados.

create or replace function public.invite_mask_email(p_email text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when p_email is null or position('@' in p_email) = 0 then '•••'
    else left(split_part(p_email, '@', 1), 2) || '•••@' || split_part(p_email, '@', 2)
  end
$$;
revoke all on function public.invite_mask_email(text) from public, anon, authenticated;

-- Explica por que um código não serviu. p_kind = tipo que a pessoa escolheu: student | teacher | owner.
create or replace function public.invite_explain(p_hash text, p_kind text)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  r record;
begin
  -- convite do tipo escolhido, mas já usado, vencido ou cancelado
  if p_kind = 'student' then
    select i.claimed_at, i.expires_at, null::timestamptz as revoked_at into r
    from public.student_access_invites i where i.token_hash = p_hash;
  elsif p_kind = 'teacher' then
    select i.claimed_at, i.expires_at, null::timestamptz as revoked_at into r
    from public.teacher_access_invites i where i.token_hash = p_hash;
  else
    select i.claimed_at, i.expires_at, i.revoked_at into r
    from public.owner_access_invites i where i.token_hash = p_hash;
  end if;
  if found then
    if r.claimed_at is not null then
      return 'Este convite já foi usado. Se a conta já foi criada, é só entrar com o e-mail e a senha.';
    end if;
    if r.revoked_at is not null then
      return 'Este convite foi cancelado pela escola. Peça um convite novo.';
    end if;
    if r.expires_at <= now() then
      return 'Este convite passou da validade. Peça um convite novo à escola.';
    end if;
  end if;

  -- código de outro tipo de convite
  if p_kind <> 'student' and exists (select 1 from public.student_access_invites i where i.token_hash = p_hash) then
    return 'Este código é de um convite de ALUNO. No login, toque em "Aluno" e use o código de novo.';
  end if;
  if p_kind <> 'teacher' and exists (select 1 from public.teacher_access_invites i where i.token_hash = p_hash) then
    return 'Este código é de um convite de PROFESSOR. No login, toque em "Professor" e use o código de novo.';
  end if;
  if p_kind <> 'owner' and exists (select 1 from public.owner_access_invites i where i.token_hash = p_hash) then
    return 'Este código é de um convite de SÓCIO. Abra o link de sócio que a escola mandou.';
  end if;

  return 'Código não encontrado. Confira as letras e os números do convite (pode digitar com ou sem traços).';
end;
$$;
revoke all on function public.invite_explain(text, text) from public, anon, authenticated;

-- ================================================================ aluno
create or replace function public.claim_student_access(invite_code text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_email text := lower(trim(coalesce(auth.jwt() ->> 'email', '')));
  v_invite public.student_access_invites%rowtype;
  v_hash text;
begin
  if v_user_id is null then raise exception 'Entre na sua conta para usar o convite.'; end if;
  if nullif(trim(coalesce(invite_code, '')), '') is null then raise exception 'Informe o código do convite de aluno.'; end if;
  v_hash := encode(extensions.digest(upper(regexp_replace(invite_code, '[^0-9A-Fa-f]', '', 'g')), 'sha256'), 'hex');

  select * into v_invite
  from public.student_access_invites i
  where i.token_hash = v_hash and i.claimed_at is null and i.expires_at > now()
  for update;
  if not found then raise exception '%', public.invite_explain(v_hash, 'student'); end if;
  if v_invite.email <> v_email then
    raise exception 'Este convite foi feito para %. Entre (ou crie a conta) com esse e-mail.', public.invite_mask_email(v_invite.email);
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

-- ================================================================ professor
create or replace function public.claim_teacher_access(invite_code text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_email text := lower(trim(coalesce(auth.jwt() ->> 'email', '')));
  v_invite public.teacher_access_invites%rowtype;
  v_hash text;
begin
  if v_user_id is null then raise exception 'Entre na sua conta para usar o convite.'; end if;
  if nullif(trim(coalesce(invite_code, '')), '') is null then raise exception 'Informe o código do convite de professor.'; end if;
  v_hash := encode(extensions.digest(upper(regexp_replace(invite_code, '[^0-9A-Fa-f]', '', 'g')), 'sha256'), 'hex');

  select * into v_invite
  from public.teacher_access_invites i
  where i.token_hash = v_hash and i.claimed_at is null and i.expires_at > now()
  for update;
  if not found then raise exception '%', public.invite_explain(v_hash, 'teacher'); end if;
  if v_invite.email <> v_email then
    raise exception 'Este convite foi feito para %. Entre (ou crie a conta) com esse e-mail.', public.invite_mask_email(v_invite.email);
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

-- ================================================================ sócio
create or replace function public.claim_owner_access(invite_code text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_email text := lower(trim(coalesce(auth.jwt() ->> 'email', '')));
  v_invite public.owner_access_invites%rowtype;
  v_hash text;
begin
  if v_user is null then raise exception 'Entre na sua conta para usar o convite.'; end if;
  if nullif(trim(coalesce(invite_code, '')), '') is null then raise exception 'Informe o código do convite de sócio.'; end if;
  v_hash := encode(extensions.digest(upper(regexp_replace(invite_code, '[^0-9A-Fa-f]', '', 'g')), 'sha256'), 'hex');

  select * into v_invite from public.owner_access_invites i
  where i.token_hash = v_hash and i.claimed_at is null and i.revoked_at is null and i.expires_at > now()
  for update;
  if not found then raise exception '%', public.invite_explain(v_hash, 'owner'); end if;
  if v_invite.email <> v_email then
    raise exception 'Este convite foi feito para %. Entre (ou crie a conta) com esse e-mail.', public.invite_mask_email(v_invite.email);
  end if;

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
