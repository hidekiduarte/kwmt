# KWMT · Plano técnico: banco oficial `kwmt-sistema-staging`

**Banco oficial e definitivo:** `kwmt-sistema-staging` (`lttjqhnwaerwaqxuhgyh`).
**Projeto antigo** `kfcldvumrqxnypxuwlbl`: fica intacto e não recebe nada. O código não depende mais dele.
**Branch de trabalho:** `feature/plataforma-kwmt`. Ela existe só nesta sessão e ainda não foi enviada ao GitHub.

Nada deste plano é executado no banco sem a sua aprovação. Os scripts marcados como **somente leitura** podem ser rodados agora.

---

## 1. Auditoria completa do schema atual

**Script:** `supabase/ops/03_auditoria_completa.sql` (somente leitura).

O script compara cada item do banco com o que as migrations 001 a 009 deveriam ter criado. São 616 itens: tabelas, colunas, restrições, índices, políticas de segurança (RLS), funções, gatilhos e permissões. A comparação usa uma "impressão digital" (hash) de cada item, gerada a partir das próprias migrations.

| Seção | O que mostra |
|---|---|
| A ambiente | Versão do Postgres; extensões `pgcrypto` e `btree_gist` |
| B migrations | Cada migration de 001 a 009 como **APLICADA**, **PARCIAL** ou **PENDENTE**; também diz qual versão da 001 está em uso (main ou feature) |
| C divergências | Só os itens que não conferem: **AUSENTE**, **VERSÃO ANTIGA (00x)**, **DIFERENTE** (alterado à mão), **EXTRA** (fora das migrations) |
| D proprietário | Conta `64bd8b52…`, confirmação e vínculo de dono com a escola |
| E escolas | Cada escola marcada como REAL ou TESTE, com o volume de dados |
| F tabelas | Linhas por tabela |
| G contas | Total de contas e situação das contas de teste (confirmação, último acesso, data da última alteração) |
| H atenção | Aulas sobrepostas (por professor e por aluno), pacotes com mais aulas reservadas que compradas, solicitações pendentes, tipos de aula |

**Testes do script numa cópia local:**
- Banco completo: as 9 migrations deram APLICADA e os 618 itens deram OK.
- Banco parcial com a 001 da main e uma função alterada à mão: as migrations faltantes deram PENDENTE, a 001 deu PARCIAL, a função deu DIFERENTE e a tabela criada à mão deu EXTRA.

Se o Postgres do Supabase for de outra versão que a local, pode aparecer um falso "DIFERENTE": a definição pode estar só escrita de outro jeito. Cada divergência traz o texto atual, então eu confiro uma a uma antes de propor qualquer correção.

## 2. Inventário das migrations 001 a 009

O inventário é a seção B da auditoria. Com o resultado em mãos:
- **APLICADA:** nada a fazer.
- **PARCIAL** ou **VERSÃO ANTIGA:** entra na 010 só o trecho que falta, de forma idempotente (pode ser rodado de novo sem efeito).
- **PENDENTE:** a própria migration é revisada e aplicada antes da 010, com aprovação.
- **DIFERENTE** ou **EXTRA:** não mexo. Explico o que é e você decide.

## 3. Backup e plano de recuperação

Cada mudança é protegida em quatro camadas:

1. **Backup interno** (`01_backup_antes_010.sql`), rodado no mesmo dia da mudança. Ele cria um schema separado, `kwmt_backup_20261215`, que o site não consegue ler. Esse schema guarda:
   - cópia de todas as tabelas, com contagem de linhas (`_manifesto`);
   - texto integral de todas as funções, políticas, gatilhos, restrições, índices e permissões (`_estrutura`, `_funcoes`, `_politicas`, `_triggers`);
   - o vínculo original do proprietário (`_proprietario`).

   O script só roda uma vez. Se for rodado de novo, para com erro e não muda nada.
2. **Transação única:** a migration roda inteira ou não roda. Qualquer erro desfaz tudo automaticamente.
3. **Conferência pós-mudança** (`04_conferencia_pos_alteracao.sql`, somente leitura). Ela compara o banco com o backup:
   - nenhuma tabela com menos linhas;
   - o vínculo do proprietário igual;
   - só itens NOVO ou ALTERADO que estejam previstos no plano.

   Testei com a 010 atual numa cópia: 25 tabelas iguais, proprietário igual, 126 itens novos, 4 funções reescritas e 1 política substituída (a que estava prevista).
4. **Reversão:** cada migration terá um script `0xx_reverter.sql` testado localmente. Ele remove só o que a migration criou e restaura as funções e políticas antigas a partir do backup. Os dados que já existiam não são tocados, porque as migrations só acrescentam.
   - Restaurar linhas a partir do backup só acontece com a sua aprovação, tabela por tabela e filtrado por ID.

**Recomendação extra:** em Database > Backups, confira se o projeto tem cópias diárias automáticas. Elas só existem nos planos pagos. Sem elas, o backup interno acima é a cópia principal.

## 4. Preservação da conta original, da escola e dos vínculos

- Nenhuma migration altera ou recria usuários, escolas ou vínculos.
  - `auth.users` nunca é modificada.
  - Nenhuma linha de `schools` ou `school_members` é apagada.
- A 010 já corrige a falha C4, encontrada nos testes: um convite de professor não pode mais rebaixar o dono da escola.
- A auditoria (seção D) e a conferência pós-mudança (seção PROPRIETÁRIO) confirmam o vínculo antes e depois de cada mudança.
- A escola real é `5e2d7bca…`. Os testes acontecem só na escola `[TESTE-CLAUDE] Escola de Teste`, com contas `kwmt.teste.*@example.com`. Todos os IDs ficam registrados para uma exclusão seletiva no fim.

## 5. Correções identificadas nos testes anteriores

| # | Problema | Correção |
|---|---|---|
| 1 | Convite de professor rebaixava o dono (C4) | `claim_teacher_access` recusa o dono da escola e só reativa vínculos de professor |
| 2 | Pacote reservado além do comprado (achado no aluno B) | A aprovação e a reserva contam: comprado − usado − agendado − pendente; travas evitam duas reservas simultâneas |
| 3 | Aprovação de solicitação para horário passado | `review_student_booking_request` recusa horários que já passaram |
| 4 | O aluno via todas as ofertas de pacote ativas | Agora só vê as ofertas dos próprios pacotes |
| 5 | O professor não via os alunos que pediram aula com ele | Nova política com leitura restrita a esses alunos |
| 6 | O histórico de alterações não mostrava o que mudou | O log grava "antes → depois" de cada campo |
| 7 | O site publicado usava outro banco | Configuração única no banco oficial (`supabase-config.js`) |
| 8 | Conflito de horário mostrava erro técnico | Mensagem clara: "Este horário não está mais disponível" |

Todas as correções foram testadas localmente: 43 de 43 casos passaram, mais o teste de concorrência.

## 6. Arquitetura de disponibilidade e agendamento (particular e em grupo)

### 6.1 Aulas particulares e em grupo

Hoje cada linha de `lessons` é **um aluno numa aula**, e o financeiro, o pacote e a presença dependem disso. Para não quebrar nada:

- **Nova tabela `lesson_sessions`**: é o horário no calendário. Guarda o professor, a modalidade, o local, o início e o fim, o tipo (`private` ou `group`), a capacidade e o status.
- **`lessons` continua sendo a participação de cada aluno.** Ela ganha uma coluna opcional, `session_id`.
  - Aula particular: uma sessão com capacidade 1.
  - Aula em grupo: uma sessão com N alunos.
- **As aulas antigas não são alteradas.** Sem `session_id`, cada uma conta como aula particular.
- **Regras garantidas pelo banco:**
  - o professor não fica em duas sessões ao mesmo tempo;
  - o aluno não fica em duas aulas ao mesmo tempo;
  - a sessão não passa da capacidade, mesmo com reservas simultâneas.
- A modalidade (`lesson_types`, que já tem duração e preço) ganha o tipo padrão (particular ou grupo) e a capacidade padrão. A escola pode mudar a capacidade em cada sessão.
- A restrição atual que impede o professor de ter dois horários sobrepostos será trocada por uma versão que deixa vários alunos estarem na **mesma** sessão. A versão nova é menos restritiva, então os dados atuais continuam válidos.

### 6.2 Disponibilidade

- **`teacher_availability`:** a grade semanal de cada professor, por dia, horário e local, com vigência.
- **`availability_exceptions`:** bloqueios (folga, mar ruim, feriado da escola) e horários extras.
- **`teacher_lesson_types`:** as modalidades que cada professor dá.
- **Controle do proprietário** (configurável):
  - `nenhum`: só o dono edita;
  - `propor`: o professor sugere e o dono aprova;
  - `direto`: o professor edita sozinho.
- **Horários livres** (`get_available_slots`): grade − bloqueios − sessões cheias − solicitações pendentes − antecedência mínima. Sessões em grupo com vaga aparecem como "N vagas". Nenhum horário é inventado e nenhum dado de outro aluno aparece.

### 6.3 Reserva

- **`book_lesson`**: o aluno escolhe a modalidade, o local, o horário e um professor, ou "qualquer professor disponível". Nesse caso o sistema escolhe o professor livre com menos aulas no dia.
- **Confirmação automática:** a aula é confirmada na hora quando horário, capacidade, pacote e regras estão válidos (decisão sua). Se a escola preferir, pode exigir aprovação.
- **Aula avulsa:** a escola liga ou desliga. Quando ligada, o aluno sem pacote reserva pagando o preço da modalidade, registrado no financeiro como hoje.
- **Pacote obrigatório:** quando a aula avulsa está desligada, o sistema bloqueia a reserva sem saldo.
- **Cancelar e remarcar:** dentro do prazo da escola. Remarcar é uma única operação: ou cancela e reserva de novo, ou nada muda.

### 6.4 Falta (estado novo)

- `lessons.status` ganha o valor `no_show` (falta).
- A política é configurável pela escola:
  - a falta consome a aula do pacote (padrão: sim);
  - o cancelamento fora do prazo consome a aula (padrão: sim);
  - o professor recebe em caso de falta (padrão: sim).
- O professor ou o dono marca **presente** ou **faltou**, aluno por aluno, inclusive nas aulas em grupo.

### 6.5 Regras de acesso (RLS)

- O aluno só vê os próprios dados.
- O professor vê a própria agenda e só os alunos das aulas dele.
- Só o dono vê o financeiro e as configurações.
- Toda reserva passa por funções no banco que conferem o perfil. O site nunca grava aulas diretamente.

## 7. Integração dos três portais com o calendário central

- **Calendário escolhido: EventCalendar** (`@event-calendar/build` 5.23, licença MIT, gratuito).
  - Verifiquei no npm em 15/12/2026: atualizado em dezembro de 2026, sem dependências, 149 KB.
  - Tem visões de dia, semana, mês e lista, além de **colunas por professor**.
  - Ele fica guardado dentro do projeto, sem depender de link externo.

  | Opção | Licença | Agenda por professor | Observação |
  |---|---|---|---|
  | **EventCalendar** | MIT | ✅ grátis | Leve e ativo |
  | FullCalendar | MIT na versão básica | ❌ versão paga (licença comercial) | A mais conhecida |
  | TOAST UI Calendar | MIT | parcial | 2,6 MB, 6 dependências, menos atualizado |

- **Uma única fonte de dados:** os três portais leem o mesmo banco pelas funções novas, cada um com o que o seu perfil pode ver.
  - **Aluno:** horários livres, as próprias aulas, pacotes e saldo.
  - **Professor:** a própria agenda, alunos e disponibilidade.
  - **Dono:** a escola inteira, com filtros por professor, modalidade e local.
- **Cores por estado:**

  | Estado | Cor |
  |---|---|
  | Confirmada | Azul |
  | Pendente | Âmbar |
  | Realizada | Verde |
  | Falta | Vermelho |
  | Cancelada | Cinza riscado |
  | Livre | Contorno tracejado |

## 8. Dados que hoje ficam só no navegador

No painel antigo, `app.js` grava tudo na chave `kwmt_say_v1` do navegador do proprietário:

| Dado | Destino no banco |
|---|---|
| Pacotes (aluno por nome, valor, pago ou não, data) | `students` + `student_packages`, com pagamento em `package_receipts` |
| Aulas da escolinha (pacote, professor por nome, data, status, repasse pago) | `lessons` + `lesson_financial_records` + `lesson_payouts` |
| Aulas particulares (adulto R$ 200, criança R$ 180, 30 min R$ 100) | `lessons` avulsas nas modalidades correspondentes |
| Despesas (descrição e valor, **sem data**) | `school_expenses`, com a data da importação e a marca "importado" |
| Equipe (nome, valor da hora e da meia hora) | `teachers` + `teacher_payout_rules` |

**Como a importação vai funcionar (migration 011, separada):**

1. No painel novo, o dono abre **Importar dados deste navegador** ou envia o arquivo `backup-kwmt.json`.
2. O painel mostra uma prévia: quantos registros há de cada tipo e a ligação de cada nome a um aluno ou professor que já existe.
3. Só depois da confirmação, a função `import_browser_data` grava tudo numa única transação.
   - A tabela `legacy_imports` guarda o ID original de cada registro, então importar duas vezes não duplica nada.
4. Os dados do navegador **nunca são apagados**. Eles só recebem a marca "importado".

Esse passo cria registros financeiros reais, como recibos e repasses. Por isso ele só roda com a sua aprovação, depois da prévia.

## 9. Ordem de execução proposta

| Passo | Quem | O quê | Altera o banco? |
|---|---|---|---|
| 1 | Você | Rodar `03_auditoria_completa.sql` e enviar o resultado | Não |
| 2 | Eu | Analisar a auditoria e ajustar a 010 (grupos, falta, aula avulsa, controle de disponibilidade), com reversão e testes locais | Não |
| 3 | Você | Aprovar a 010 final | — |
| 4 | Você | Rodar `01_backup_antes_010.sql`, depois a 010, depois `04_conferencia_pos_alteracao.sql` | Sim (aditiva) |
| 5 | Eu | Portais e calendário ligados ao banco oficial, testados só com a escola de teste | Só dados de teste |
| 6 | Você | Aprovar a 011 (importação) e fazer a importação pela prévia | Sim |
| 7 | Você | Autorizar o envio da branch ao GitHub (gera uma prévia na Vercel) e, depois, a publicação | — |

## 10. O que preciso que você decida ou confira

1. **Contas de teste:** as 4 contas `kwmt.teste.*+t1213@example.com` não entram mais com as senhas usadas antes. A seção G da auditoria mostra quando foram alteradas. Você pode redefinir essas senhas no painel ou autorizar que eu peça novas contas de teste, claramente identificadas.
2. ~~Repasse em grupo~~ **Decidido:** valor fixo por aula como regra inicial. A configuração `group_payout_mode` (`per_session` | `per_present_student`) fica pronta por escola. Capacidade sempre configurável.
3. **Endereço definitivo da Vercel**, para eu marcar como oficial no site.
4. **URLs de login no Supabase:** em Authentication > URL Configuration, configure:
   - Site URL: `https://hidekiduarte.github.io/kwmt/login.html`;
   - Redirect URLs: o mesmo endereço e o da Vercel.
