-- 043 — Aula de 30 minutos só pelo proprietário (trava no banco)
--
-- O que faz:
--   Recusa pedidos de aula de 30 minutos (ou menos) que venham do agendamento público
--   (tabela public_bookings) ou do pedido do aluno na área do aluno (tabela booking_requests).
--   O proprietário continua marcando aulas de 30 minutos normalmente, porque ele cria a aula
--   direto na agenda (tabela lessons), que esta trava não toca.
--
-- O que NÃO faz:
--   Não apaga nem muda nenhum dado. Não muda preços, tipos de aula, aulas marcadas nem pedidos antigos.
--   Só passa a valer para pedidos NOVOS.
--
-- Como desfazer (se precisar):
--   drop trigger if exists trava_aula_30min on public.public_bookings;
--   drop trigger if exists trava_aula_30min on public.booking_requests;
--   drop function if exists public.trava_aula_30min();

create or replace function public.trava_aula_30min()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_minutes integer;
begin
  if new.lesson_type_id is null then
    return new;
  end if;
  select lt.duration_minutes into v_minutes
  from public.lesson_types lt
  where lt.id = new.lesson_type_id;
  if v_minutes is not null and v_minutes <= 30 then
    raise exception 'Aula de 30 minutos só pode ser marcada pela escola. Escolha a aula de 1 hora ou fale com a escola.'
      using errcode = 'P0001';
  end if;
  return new;
end;
$$;

revoke all on function public.trava_aula_30min() from public, anon, authenticated;

drop trigger if exists trava_aula_30min on public.public_bookings;
create trigger trava_aula_30min
  before insert on public.public_bookings
  for each row execute function public.trava_aula_30min();

drop trigger if exists trava_aula_30min on public.booking_requests;
create trigger trava_aula_30min
  before insert on public.booking_requests
  for each row execute function public.trava_aula_30min();
