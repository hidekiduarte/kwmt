# KWMT — Roteiro para levar à produção

> Preparado para revisão. **Nada aqui foi executado na produção.** Cada passo marcado com 🔒 só acontece com autorização explícita do Hideki.

## Onde estamos

| Ambiente | Banco (Supabase) | Site (Vercel) | Situação |
|---|---|---|---|
| Testes | `kwmt-sistema-staging` (`lttjqhnwaerwaqxuhgyh`) | preview da branch `feature/integracao-supabase` | Migrations 001–020 aplicadas e testadas (021 preparada, aguardando sua confirmação para aplicar) |
| Produção | `kfcldvumrqxnypxuwlbl` | branch `main` (`kwmt.vercel.app`) | Intocada |

## Antes de começar (sem mexer em nada)

1. Ler o estado do banco de produção (só consulta): quais migrations já existem, quantas escolas, alunos e aulas reais há.
2. Fazer **backup** do banco de produção pelo painel do Supabase (Database → Backups) e anotar o horário.
3. Combinar um horário com pouco uso.

## Passo a passo 🔒

1. **Banco de produção:** aplicar, na ordem, as migrations que faltarem (as do repositório vão de 001 até 021). Nenhuma apaga tabela nem dado real (a 021 troca um índice e um limite por versões mais largas). Depois de cada uma, conferir que as funções ficaram idênticas às do Staging.
2. **Fotos:** a 019 cria o espaço de fotos `school-media` (público, até 5 MB, jpg/png/webp) e as regras de envio. Conferir no painel do Storage.
3. **Configuração do site para produção** (num commit separado, revisado antes):
   - `supabase-config.js`: trocar para a URL e a chave **publishable** da produção (nunca a service_role).
   - `auth.js`: trocar `AUTH_REDIRECT_URL` para o endereço de produção (`https://kwmt.vercel.app/login.html` ou o domínio próprio).
   - No Supabase de produção → Authentication → URL Configuration: incluir o endereço de produção nas URLs de redirecionamento.
4. **Site:** abrir um pull request de `feature/integracao-supabase` para `main`, revisar e juntar. A Vercel publica sozinha.
5. **Teste completo na produção, com dados de teste que depois são apagados:**
   - entrar como dono, cadastrar preço e professor;
   - ligar o agendamento e a vitrine, fazer uma reserva pelo celular, confirmar o Pix;
   - convidar um professor e um aluno de teste;
   - conferir a prévia do link `/e/<escola>` no WhatsApp.

## Se algo der errado

- **Site:** a Vercel volta para a versão anterior com um clique (Instant Rollback).
- **Banco:** as migrations só acrescentam; se preciso, restaurar o backup do passo inicial.

## Depende do Hideki

- **Domínio próprio** (ex.: `escoladehd.com.br`): comprar o domínio e apontar para a Vercel.
- **Pix confirmado sozinho pelo Mercado Pago:** criar as credenciais no Mercado Pago e colocar a chave de acesso como segredo no Supabase (o Hideki coloca; ninguém cola a chave em conversa). Depois disso dá para ligar a confirmação automática.
- **Aviso com o app fechado** (notificação no celular ou e-mail quando chega reserva): precisa de um serviço de envio. Hoje o aviso aparece com o app aberto, e o aluno manda o comprovante pelo WhatsApp da escola.
