# SAY — assistente com IA do KWMT

Versão 1 (dez/2026): **conversa real, memória da conversa e consultas somente leitura**, só para o dono/sócio da escola.
Ainda não executa ações (marcar aula, lançar despesa, confirmar/cancelar, enviar mensagem) nem rotinas automáticas — esses são os próximos passos.

## 1. Como funciona

```
App (say.js)  ──POST + token da sessão──►  Edge Function say-chat (Supabase)
                                             │ 1. confere o token (verify_jwt + getUser)
                                             │ 2. say_begin_turn: dono? escola? cota? grava a pergunta e devolve a memória
                                             │ 3. OpenAI Responses API (modelo + ferramentas)
                                             │      └─ ferramentas de leitura → banco COM O TOKEN DA PESSOA (RLS)
                                             │ 4. say_finish_turn: grava resposta, tokens, ferramentas, erro
App  ◄── resposta + cartões ────────────────┘
```

- **A chave da IA só existe no servidor** (segredo `GEMINI_API_KEY` ou `OPENAI_API_KEY` da Edge Function). O app nunca vê a chave nem usa `service_role`.
- **A IA não acessa o banco diretamente.** Ela só pode pedir as ferramentas abaixo, e cada uma roda com o token de quem perguntou — as mesmas regras (RLS e funções) do app. Toda consulta ainda filtra pela escola da pessoa.
- **Separação entre escolas:** a escola vem do banco (`current_owner_school`), nunca do que a IA ou o app mandam.
- **Privacidade:** `store: false` — a OpenAI não guarda as conversas. Telefones e e-mails não são enviados ao modelo.

### Ferramentas (somente leitura)

| Ferramenta | De onde vem |
|---|---|
| `get_daily_schedule` | tabela `lessons` (agenda de 1 a 7 dias) |
| `get_financial_summary` | `get_owner_dashboard` + `get_payment_fee_summary` |
| `get_teacher_payments` | `get_teacher_payout_report` |
| `get_package_alerts` | `get_owner_dashboard.package_alerts` |
| `get_expiring_packages` | tabela `student_packages` |
| `get_available_slots` | `get_booking_settings` + `public_booking_slots` (precisa do agendamento online ligado) |
| `get_student_history` | `students`, `lessons`, `student_packages` |
| `get_school_performance` | `get_owner_dashboard` mês a mês + `lessons` (2 a 6 meses) |
| `get_pending_bookings` | `booking_requests` pendentes + `list_public_bookings` aguardando pagamento |
| `get_rentals` | `list_rentals` |
| `create_report` | só monta o cartão/gráfico na tela com números já consultados |

### Memória
- Conversas e mensagens ficam em `say_conversations` / `say_messages`, separadas por pessoa e escola. Cada um só vê as suas.
- A cada pergunta vão para o modelo as **últimas 20 mensagens** da conversa.
- Conversas paradas há **180 dias** são apagadas automaticamente. O dono pode apagar qualquer conversa no ☰.
- Nada de senha, token ou chave é salvo.
- Ainda não há memória de preferências/regras entre conversas diferentes (próxima etapa).

### Limites (contra custo e abuso)
| Limite | Padrão | Onde |
|---|---|---|
| Perguntas por pessoa por dia | 60 | `say_limits.daily_per_user` |
| Perguntas por escola por dia | 200 | `say_limits.daily_per_school` |
| Perguntas por minuto | 8 | `say_limits.per_minute` |
| Tamanho da pergunta | 2.000 caracteres | `say_begin_turn` |
| Ferramentas por pergunta | 8 | `config.ts` |
| Idas e voltas com o modelo | 5 (a última é obrigada a responder) | `config.ts` |
| Tempo total | 50 s (30 s por chamada ao modelo, 12 s por consulta) | `config.ts` |
| Resposta máxima | 1.500 tokens | `config.ts` |

Os limites por escola só mudam pelo SQL (o dono não consegue aumentar o próprio limite). Exemplo:
`insert into public.say_limits (school_id, daily_per_user) values ('<id da escola>', 100) on conflict (school_id) do update set daily_per_user = excluded.daily_per_user;`

### Registro de uso
- `say_usage`: uma linha por pergunta (situação, modelo, tokens de entrada/saída, ferramentas, duração, erro). O dono consulta pelo `say_usage_summary()`.
- Logs da função (Supabase → Edge Functions → say-chat → Logs): uma linha JSON por pergunta com usuário, escola, ferramentas, tokens, custo estimado em US$ e erro — **sem o texto da conversa**.

### Voz e jeito de conversar (dez/2026)
- A SAY conversa sobre qualquer assunto, com jeito natural e feminino. Os dados da escola continuam vindo só das ferramentas.
- Quando "Ler respostas em voz alta" está ligado, o app avisa o servidor (`voice: true`) e a SAY responde como quem fala: frases curtas, sem listas, valores arredondados.
- A voz usada é a melhor voz **feminina em português** que o aparelho tem. A preferência vai para as vozes "naturais", como Francisca (Microsoft), Luciana (Apple) ou Google português do Brasil. Dinheiro, datas e horas são lidos do jeito falado ("1.500 reais", "21 de dezembro", "9 e 30").
- Voz de IA da OpenAI: o endpoint de texto-para-fala (`tts-1`, `gpt-4o-mini-tts`) foi descontinuado e desliga em 06/01/2027. O caminho indicado é a Realtime API (`gpt-realtime-2.1-mini`), que serve para uma conversa por voz em tempo real. Essa é a próxima etapa e precisa da chave da OpenAI ligada.

## 2. Como ligar (passo a passo)

A SAY funciona com **Gemini (Google)** ou **OpenAI**. Ela usa a chave que existir no servidor; se houver as duas, usa o Gemini (ou o que estiver em `SAY_PROVIDER`).

**Gemini (tem nível grátis, sem cartão)**
1. Entre em https://aistudio.google.com/apikey com a conta Google e clique em **Criar chave de API**.
2. No Supabase **do ambiente de teste** (`kwmt-sistema-staging`): Edge Functions → **Secrets** → adicione `GEMINI_API_KEY` com a chave. **Não mande a chave em conversa.**
3. Atenção: no nível grátis o Google pode usar o conteúdo das conversas para melhorar os produtos dele. Para dados reais de alunos, o ideal é ligar o faturamento no AI Studio (nível pago não usa os dados).
4. Modelo padrão `gemini-3.5-flash` (troque com o segredo `GEMINI_MODEL`); se não existir, a SAY tenta `gemini-flash-latest` e `gemini-2.5-flash`.

**OpenAI (paga por uso)**
1. Crie uma chave em https://platform.openai.com → API keys (de preferência num projeto só do KWMT, com limite de gasto mensal).
2. Adicione o segredo `OPENAI_API_KEY` no mesmo lugar.

Pronto: ao abrir a aba SAY, o app pergunta ao servidor se a IA está ligada. Sem chave, a SAY continua no **modo básico** (respostas simples, como antes).

Opcionais (mesmo lugar, sem novo deploy):
- `SAY_MODEL` — padrão `gpt-6.1-terra`. Mais barato: `gpt-6-luna`. Mais forte: `gpt-6.2-sol`.
- `SAY_REASONING` — `low` (padrão), `medium` ou `none`.
- `SAY_MAX_OUTPUT_TOKENS`, `SAY_TIMEOUT_MS`, `SAY_PRICE_INPUT`, `SAY_PRICE_OUTPUT` (só para o custo estimado nos logs).

Produção: quando aprovado, aplicar a migration `026_say_assistant.sql`, publicar a função `say-chat` e criar o segredo (`GEMINI_API_KEY` ou `OPENAI_API_KEY`) no projeto de produção.

## 3. Estimativa de custo

Modelo padrão `gpt-6.1-terra`: **US$ 1,00 por 1 milhão de tokens de entrada e US$ 5,00 por 1 milhão de saída** (tabela da OpenAI de dez/2026; entrada repetida em cache sai bem mais barata, US$ 0,05/1M).

| Tipo de pergunta | Tokens (aprox.) | Custo aprox. |
|---|---|---|
| Conversa simples, sem consulta | 3.500 entrada / 150 saída | US$ 0,004 |
| Pergunta com 1–2 consultas (agenda, financeiro) | 8.000 / 400 | US$ 0,010 |
| Comparação de meses com relatório | 20.000 / 1.000 | US$ 0,025 |

Uso típico de uma escola: **30 perguntas por dia ≈ 900 por mês ≈ US$ 9 por mês** (com câmbio de ~R$ 5,50, uns R$ 50). No limite máximo (200/dia todos os dias, perguntas pesadas), o teto fica perto de US$ 150/mês. Por isso vale definir um limite de gasto no painel da OpenAI.
Valores reais por pergunta aparecem nos logs (`usd`) e os tokens do mês em `say_usage_summary()`.

## 4. Testes

- **Cérebro (sem rede, modelo e banco falsos):** `deno test --allow-env supabase/functions/say-chat/test/` — 17 testes: conversa simples, pergunta financeira com ferramenta, memória, dados inválidos, ferramenta inexistente, laço infinito, limite de ferramentas, falha do modelo, falha do Supabase, permissão negada, tempo esgotado, interromper, isolamento por escola, agenda no fuso de São Paulo, cartões/gráfico, busca de aluno sem telefone, corte de resultado grande.
- **Banco:** `supabase/tests/026_say_assistant_test.sql` — 19 casos (memória entre perguntas, duas escolas separadas, professor e visitante barrados, limites por minuto e por dia, dono não aumenta limite, apagar conversa). Roda num bloco que desfaz tudo no final.
- **Tela:** teste do painel (jsdom) com a função falsa: chat, sugestões, formatação segura (sem injeção de HTML), cartões com gráfico, memória, limite, parar, histórico, apagar, modo básico.

## 5. Próximos passos
1. Ações com confirmação explícita: `create_lesson`, `create_expense`, `approve_booking`, `cancel_booking`, `draft_whatsapp_message` (a SAY mostra o resumo e só executa depois do "Confirmar").
2. Memória de preferências e regras da escola entre conversas.
3. Rotinas: resumo da manhã, novos pedidos, pacotes acabando, pagamentos pendentes, resumo semanal — disparadas por regras (sem chamar a IA à toa), com horários escolhidos pela escola.
4. Respostas em streaming (texto aparecendo aos poucos).
5. SAY para professor e aluno, com ferramentas próprias de cada papel.
