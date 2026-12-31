-- 046_invite_easy_entry.sql
-- KWMT · Convite mais fácil: quem abre o link do convite cria a senha e já entra, sem e-mail de confirmação.
--
-- Por quê: a pessoa criava a senha e precisava abrir um e-mail de confirmação (em inglês, que cai no spam,
-- tem limite de envio por hora e às vezes abre em outro navegador). Muita gente travava ali.
--
--  1) invite_preview(código): o link mostra de quem é o convite (escola, papel, nome da pessoa e o e-mail
--     com letras escondidas). Visitante sem conta pode chamar; não mostra o e-mail inteiro.
--  2) invite_signup_check(código, e-mail): SÓ a função do servidor `invite-signup` (chave de serviço) chama.
--     Confere se o convite vale e se o e-mail é o do convite, e diz se já existe conta com esse e-mail.
--     A função do servidor então cria a conta já confirmada (ou confirma a que ficou presa esperando e-mail).
-- O vínculo com a escola continua sendo feito pelas funções de sempre (claim_*_access), já com a pessoa logada.
-- Sem DROP, sem CASCADE, sem apagar dados.

begin;

create or replace function public.invite_find(p_code text)
returns jsonb
language plpgsql
stable security definer
set search_path to ''
as $function$
declare
  v_code text := upper(regexp_replace(coalesce(p_code, ''), '[^0-9A-Fa-f]', '', 'g'));
  v_hash text;
  r record;
begin
  if length(v_code) <> 12 then
    return jsonb_build_object('found', false, 'hash', null);
  end if;
  v_hash := encode(extensions.digest(v_code, 'sha256'), 'hex');

  select 'teacher'::text as kind, i.email, i.expires_at, i.claimed_at, null::timestamptz as revoked_at,
         s.name as school, t.name as person
    into r
  from public.teacher_access_invites i
  join public.schools s on s.id = i.school_id
  left join public.teachers t on t.id = i.teacher_id and t.school_id = i.school_id
  where i.token_hash = v_hash;
  if not found then
    select 'student'::text as kind, i.email, i.expires_at, i.claimed_at, null::timestamptz as revoked_at,
           s.name as school, st.name as person
      into r
    from public.student_access_invites i
    join public.schools s on s.id = i.school_id
    left join public.students st on st.id = i.student_id and st.school_id = i.school_id
    where i.token_hash = v_hash;
  end if;
  if not found then
    select 'owner'::text as kind, i.email, i.expires_at, i.claimed_at, i.revoked_at,
           s.name as school, i.name as person
      into r
    from public.owner_access_invites i
    join public.schools s on s.id = i.school_id
    where i.token_hash = v_hash;
  end if;
  if not found then
    return jsonb_build_object('found', false, 'hash', v_hash);
  end if;
  return jsonb_build_object('found', true, 'hash', v_hash, 'kind', r.kind, 'email', lower(r.email),
    'school', r.school, 'person', r.person, 'expires_at', r.expires_at,
    'valid', r.claimed_at is null and r.revoked_at is null and r.expires_at > now());
end;
$function$;
revoke all on function public.invite_find(text) from public, anon, authenticated;

create or replace function public.invite_preview(p_code text)
returns jsonb
language plpgsql
stable security definer
set search_path to ''
as $function$
declare
  f jsonb := public.invite_find(p_code);
begin
  if not (f->>'found')::boolean then
    return jsonb_build_object('ok', false, 'message',
      case when f->>'hash' is null then 'Confira o código do convite: ele tem 12 letras e números.'
           else 'Código não encontrado. Confira as letras e os números do convite.' end);
  end if;
  if not (f->>'valid')::boolean then
    return jsonb_build_object('ok', false, 'kind', f->>'kind', 'school', f->>'school',
      'message', public.invite_explain(f->>'hash', f->>'kind'));
  end if;
  return jsonb_build_object('ok', true, 'kind', f->>'kind', 'school', f->>'school',
    'person', nullif(btrim(coalesce(f->>'person', '')), ''),
    'email_hint', public.invite_mask_email(f->>'email'), 'expires_at', f->>'expires_at');
end;
$function$;
revoke all on function public.invite_preview(text) from public;
grant execute on function public.invite_preview(text) to anon, authenticated;

-- só a função do servidor (service_role) usa: confere o convite e diz se já existe conta com o e-mail
create or replace function public.invite_signup_check(p_code text, p_email text)
returns jsonb
language plpgsql
stable security definer
set search_path to ''
as $function$
declare
  f jsonb := public.invite_find(p_code);
  v_email text := lower(btrim(coalesce(p_email, '')));
  u record;
begin
  if not (f->>'found')::boolean then
    return jsonb_build_object('ok', false, 'message', 'Convite não encontrado. Confira o link ou o código que a escola mandou.');
  end if;
  if not (f->>'valid')::boolean then
    return jsonb_build_object('ok', false, 'message', public.invite_explain(f->>'hash', f->>'kind'));
  end if;
  if v_email = '' or v_email <> f->>'email' then
    return jsonb_build_object('ok', false, 'message',
      'Este convite foi feito para ' || public.invite_mask_email(f->>'email') || '. Use esse e-mail (o mesmo que a escola cadastrou).');
  end if;
  select au.id, au.email_confirmed_at into u from auth.users au where lower(au.email) = v_email limit 1;
  return jsonb_build_object('ok', true, 'kind', f->>'kind', 'email', v_email,
    'user_id', u.id, 'confirmed', u.email_confirmed_at is not null);
end;
$function$;
revoke all on function public.invite_signup_check(text, text) from public, anon, authenticated;
grant execute on function public.invite_signup_check(text, text) to service_role;

commit;
