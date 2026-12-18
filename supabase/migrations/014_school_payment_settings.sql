-- 014 · Formas de pagamento escolhidas pelo proprietário + Pix próprio da escola
--
--   * school_payment_settings (uma linha por escola, só o dono altera, via RPC):
--       - enabled_methods: quais formas a escola aceita ("método|canal");
--       - max_installments: parcelas máximas no crédito (padrão 2x);
--       - Pix da escola: tipo e chave, nome de quem recebe e link de Pix (opcional).
--   * school_fee_rate passa a recusar forma desativada ou parcelas acima do máximo,
--     então aula particular, pagamento depois e pacote respeitam a escolha do dono.
--   * get_school_pix(): aluno ativo (ou dono) vê o Pix da própria escola para pagar.
--
-- Formas ("método|canal"):
--   pix|direct (Pix da escola), cash|direct, bank_transfer|direct, other|direct,
--   credit_card|mp_tap, debit_card|mp_tap (celular), credit_card|mp_link, pix|mp_link (link).
--
-- Idempotente: pode ser reaplicada.

create table if not exists public.school_payment_settings (
  school_id uuid primary key references public.schools(id) on delete cascade,
  enabled_methods text[] not null,
  max_installments integer not null default 2 check (max_installments between 1 and 12),
  pix_key_type text check (pix_key_type in ('cpf', 'cnpj', 'email', 'phone', 'random')),
  pix_key text,
  pix_holder text,
  pix_link text check (pix_link is null or pix_link ~ '^https://[^\s]+$'),
  updated_at timestamptz not null default now(),
  check ((pix_key is null) = (pix_key_type is null))
);
alter table public.school_payment_settings enable row level security;
revoke all on public.school_payment_settings from public, anon, authenticated;

create or replace function public.payment_method_keys()
returns text[]
language sql
immutable
set search_path = ''
as $$
  select array['pix|direct', 'cash|direct', 'bank_transfer|direct', 'other|direct',
               'credit_card|mp_tap', 'debit_card|mp_tap', 'credit_card|mp_link', 'pix|mp_link']
$$;

-- Padrão: tudo ligado, menos o Pix pelo link do Mercado Pago (a escola usa o Pix próprio).
create or replace function public.payment_settings_defaults()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select jsonb_build_object(
    'enabled_methods', to_jsonb(array['pix|direct', 'cash|direct', 'bank_transfer|direct', 'other|direct',
                                      'credit_card|mp_tap', 'debit_card|mp_tap', 'credit_card|mp_link']),
    'max_installments', 2,
    'pix_key_type', null, 'pix_key', null, 'pix_holder', null, 'pix_link', null)
$$;

create or replace function public.school_payment_settings_json(p_school uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (select jsonb_build_object(
       'enabled_methods', to_jsonb(s.enabled_methods), 'max_installments', s.max_installments,
       'pix_key_type', s.pix_key_type, 'pix_key', s.pix_key, 'pix_holder', s.pix_holder, 'pix_link', s.pix_link)
     from public.school_payment_settings s where s.school_id = p_school),
    public.payment_settings_defaults())
$$;
revoke all on function public.school_payment_settings_json(uuid) from public, anon, authenticated;

create or replace function public.get_payment_settings()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  return public.school_payment_settings_json(public.current_owner_school());
end;
$$;

-- Salva a escolha do dono. p = {enabled_methods:[...], max_installments, pix_key_type, pix_key, pix_holder, pix_link}
create or replace function public.save_payment_settings(p jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_school uuid := public.current_owner_school();
  v_methods text[];
  v_max integer;
  v_type text := nullif(trim(coalesce(p->>'pix_key_type', '')), '');
  v_key text := nullif(trim(coalesce(p->>'pix_key', '')), '');
  v_holder text := nullif(regexp_replace(trim(coalesce(p->>'pix_holder', '')), '\s+', ' ', 'g'), '');
  v_link text := nullif(trim(coalesce(p->>'pix_link', '')), '');
  d text;
begin
  if jsonb_typeof(p->'enabled_methods') is distinct from 'array' then
    raise exception 'Escolha as formas de pagamento.';
  end if;
  select coalesce(array_agg(distinct m), '{}') into v_methods from jsonb_array_elements_text(p->'enabled_methods') m;
  if cardinality(v_methods) = 0 then raise exception 'Deixe pelo menos uma forma de pagamento ligada.'; end if;
  if not v_methods <@ public.payment_method_keys() then raise exception 'Forma de pagamento desconhecida.'; end if;

  v_max := coalesce((p->>'max_installments')::int, 2);
  if v_max < 1 or v_max > 12 then raise exception 'Parcelas: escolha de 1 a 12.'; end if;

  -- chave Pix
  if v_key is not null and v_type is null then raise exception 'Escolha o tipo da chave Pix.'; end if;
  if v_key is null then v_type := null; end if;
  if v_type in ('cpf', 'cnpj', 'phone') then
    d := regexp_replace(v_key, '[^0-9]', '', 'g');
    if v_type = 'cpf' and length(d) <> 11 then raise exception 'CPF da chave Pix precisa ter 11 números.'; end if;
    if v_type = 'cnpj' and length(d) <> 14 then raise exception 'CNPJ da chave Pix precisa ter 14 números.'; end if;
    if v_type = 'phone' then
      if length(d) in (10, 11) then d := '55' || d; end if;
      if d !~ '^55[0-9]{10,11}$' then raise exception 'Celular da chave Pix inválido. Use DDD + número.'; end if;
      d := '+' || d;
    end if;
    v_key := d;
  elsif v_type = 'email' then
    v_key := lower(v_key);
    if v_key !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'E-mail da chave Pix inválido.'; end if;
  elsif v_type = 'random' then
    if length(v_key) < 32 or length(v_key) > 36 then raise exception 'Chave aleatória do Pix inválida (32 a 36 caracteres).'; end if;
  end if;

  if v_link is not null and v_link !~ '^https://[^\s]+$' then
    raise exception 'O link do Pix precisa começar com https://';
  end if;

  insert into public.school_payment_settings (school_id, enabled_methods, max_installments,
                                              pix_key_type, pix_key, pix_holder, pix_link, updated_at)
  values (v_school, v_methods, v_max, v_type, v_key, v_holder, v_link, now())
  on conflict (school_id) do update set
    enabled_methods = excluded.enabled_methods, max_installments = excluded.max_installments,
    pix_key_type = excluded.pix_key_type, pix_key = excluded.pix_key, pix_holder = excluded.pix_holder,
    pix_link = excluded.pix_link, updated_at = now();
  return public.school_payment_settings_json(v_school);
end;
$$;

-- Pix da escola para o aluno (ou o dono) pagar. Professor não precisa.
create or replace function public.get_school_pix()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_school uuid;
  s public.school_payment_settings%rowtype;
begin
  select a.school_id into v_school from public.student_accounts a
  where a.user_id = auth.uid() and a.active limit 1;
  if v_school is null then
    select m.school_id into v_school from public.school_members m
    where m.user_id = auth.uid() and m.role = 'owner' and m.active limit 1;
  end if;
  if v_school is null then raise exception 'Conta sem escola.'; end if;
  select * into s from public.school_payment_settings x where x.school_id = v_school;
  if not found or not ('pix|direct' = any(s.enabled_methods)) or (s.pix_key is null and s.pix_link is null) then
    return null;
  end if;
  return jsonb_build_object('pix_key_type', s.pix_key_type, 'pix_key', s.pix_key,
                            'pix_holder', s.pix_holder, 'pix_link', s.pix_link);
end;
$$;

-- Taxa + regras da escola (forma ligada e limite de parcelas).
create or replace function public.school_fee_rate(p_school uuid, p_channel text, p_method text, p_installments integer)
returns numeric
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_rate numeric;
  v_settings jsonb := public.school_payment_settings_json(p_school);
  v_max integer := (v_settings->>'max_installments')::int;
begin
  p_channel := coalesce(p_channel, 'direct');
  p_installments := coalesce(p_installments, 1);
  -- 1) a combinação existe?
  if p_channel = 'direct' then
    if p_method not in ('cash', 'pix', 'bank_transfer', 'other') then
      raise exception 'Para cartão, escolha Mercado Pago (celular ou link).';
    end if;
  elsif not exists (select 1 from public.payment_fee_defaults() d
                    where d.channel = p_channel and d.method = p_method and d.installments = 1) then
    raise exception 'Forma de pagamento do Mercado Pago inválida (%, %).', p_channel, p_method;
  end if;
  if p_installments < 1 or (p_installments > 1 and not (p_channel = 'mp_tap' and p_method = 'credit_card')) then
    raise exception 'Parcelamento só existe no crédito pelo celular.';
  end if;
  -- 2) a escola aceita?
  if not (v_settings->'enabled_methods') ? (p_method || '|' || p_channel) then
    raise exception 'Essa forma de pagamento está desativada em Ajustes.';
  end if;
  if p_installments > v_max then
    raise exception 'A escola aceita no máximo %x no crédito.', v_max;
  end if;
  if p_channel = 'direct' then return 0; end if;
  -- 3) taxa (ajustada pela escola ou padrão)
  select f.rate into v_rate from public.school_payment_fees f
  where f.school_id = p_school and f.channel = p_channel and f.method = p_method and f.installments = p_installments;
  if v_rate is null then
    select d.rate into v_rate from public.payment_fee_defaults() d
    where d.channel = p_channel and d.method = p_method and d.installments = p_installments;
  end if;
  return v_rate;
end;
$$;
revoke all on function public.school_fee_rate(uuid, text, text, integer) from public, anon, authenticated;

revoke all on function public.payment_method_keys() from public, anon;
revoke all on function public.payment_settings_defaults() from public, anon;
revoke all on function public.get_payment_settings() from public, anon;
revoke all on function public.save_payment_settings(jsonb) from public, anon;
revoke all on function public.get_school_pix() from public, anon;
grant execute on function public.payment_method_keys() to authenticated;
grant execute on function public.payment_settings_defaults() to authenticated;
grant execute on function public.get_payment_settings() to authenticated;
grant execute on function public.save_payment_settings(jsonb) to authenticated;
grant execute on function public.get_school_pix() to authenticated;
