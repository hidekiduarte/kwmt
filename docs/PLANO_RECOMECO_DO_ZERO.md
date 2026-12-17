# KWMT · Plano de recomeço do zero

**Banco oficial e definitivo:** `kwmt-sistema-staging` (`lttjqhnwaerwaqxuhgyh`). O projeto **não** será excluído.
**Decisão (17/12/2026):** descartar todos os dados antigos e reconstruir o KWMT com uma arquitetura limpa.

Nada aqui foi executado no Supabase. A limpeza só roda depois da sua aprovação, e é você quem a executa no SQL Editor.

---

## 1. O que será apagado e o que será mantido

O inventário exato, com contagens, sai do script `10_inventario_limpeza.sql` (somente leitura). Pelo que já foi visto nos testes anteriores:

| Será APAGADO | Detalhe |
|---|---|
| Todas as tabelas do KWMT no `public` | Escolas, vínculos, perfis, professores, alunos, aulas, solicitações, pacotes, ofertas, recibos, estornos, despesas, repasses, equipamentos, aluguéis, convites, histórico (cerca de 25 tabelas) |
| Views, sequências e funções do KWMT | Cerca de 3 views e 33 funções, com suas políticas RLS e gatilhos |
| Gatilho `on_auth_user_created` em `auth.users` | É ele que cria o perfil no cadastro; volta reescrito na nova base |
| **Todas** as contas do Supabase Auth | Inclusive a conta original `64bd8b52…` e as 4 contas de teste |
| Dados ligados às contas | Identidades, sessões, tokens, MFA, tokens de convite/recuperação (saem automaticamente com as contas) |
| Schemas de backup `kwmt_backup_*` | Só se existirem; até hoje nenhum foi criado |
| *Opcional:* histórico de login do Auth | Desligado por padrão; você escolhe |

| Será MANTIDO | Detalhe |
|---|---|
| O projeto, a URL e as chaves de API | O site continua apontando para o mesmo endereço |
| A senha do banco | Não fica no banco; não é tocada |
| Configurações do Auth | URLs de login, provedores, modelos de e-mail e SMTP ficam no painel |
| Schema `public` (vazio) e permissões | Inclusive as **permissões padrão**, que dão acesso da API às tabelas novas |
| Extensões | `pgcrypto`, `btree_gist` etc. |
| Schemas internos do Supabase | `auth` (só a estrutura), `storage`, `realtime`, `vault`, `graphql`, `extensions` |
| Storage, Vault, tarefas agendadas e histórico da CLI | Não são tocados. Se existirem arquivos no Storage ou tarefas agendadas, a limpeza **para** antes |

O projeto antigo `kfcldvumrqxnypxuwlbl` e o site publicado (que hoje ainda usa o projeto antigo) também não são tocados.

## 2. Procedimento

| Passo | Quem | O quê | Altera o banco? |
|---|---|---|---|
| 1 | Você | Rodar `10_inventario_limpeza.sql` e enviar o CSV | Não |
| 2 | Eu | Conferir o inventário linha por linha; apontar qualquer item "VERIFICAR" | Não |
| 3 | Você | Aprovar a limpeza | — |
| 4 | Você | Rodar `11_limpeza_total.sql` **em simulação** e enviar a mensagem-resumo | Não (tudo é desfeito) |
| 5 | Você | Se o resumo bater com o inventário: preencher `v_aplicar = true` e `v_confirmacao = 'APAGAR KWMT ANTIGO'` e rodar | **Sim, definitivo** |
| 6 | Você | Rodar `10_inventario_limpeza.sql` de novo e enviar | Não |
| 7 | Eu | Entregar as migrations novas para revisão (com testes locais) | Não |
| 8 | Você | Aprovar e rodar as migrations novas | Sim (cria a base nova) |
| 9 | Você | Criar a nova conta de proprietário pelo site e a escola | Sim |

⚠️ Entre os passos 5 e 8, **ninguém deve se cadastrar no site**, porque a criação de perfil ainda não existirá.

⚠️ Esta é a única exceção à regra "não excluir sem filtro por ID": aqui a exclusão é total, por decisão sua.

## 3. Como o script de limpeza se protege

- **Simulação por padrão:** executa tudo de verdade e desfaz no final. O resumo mostra exatamente o que seria apagado. Como a simulação roda no próprio banco oficial, ela já prova que a limpeza funciona lá.
- **Confirmação por texto:** só aplica com `v_aplicar = true` **e** a frase `APAGAR KWMT ANTIGO`.
- **Sem CASCADE no `public`:** tabelas e funções são apagadas num único comando cada. Se algo fora do KWMT depender delas, o Postgres recusa e **nada** é apagado.
- **Travas antes de começar:** para se houver arquivos no Storage, tarefas agendadas ou chaves estrangeiras de outros schemas apontando para o KWMT.
- **Conferência no fim, antes de gravar:** nenhum objeto do KWMT sobrou, zero contas, permissões do `public`, permissões padrão e extensões **iguais** às de antes. Se algo não bater, tudo é desfeito.
- **Transação única:** ou tudo, ou nada.

**Testes numa cópia local** (só mostram que o script funciona, não o estado do banco oficial):
- a simulação não mudou nada;
- a aplicação sem a frase foi recusada;
- com um arquivo no Storage, a limpeza parou;
- aplicada de verdade, apagou 25 tabelas, 3 views, 33 funções, 1 gatilho externo, 1 schema de backup e 6 contas;
- as permissões e as extensões ficaram iguais;
- uma tabela criada depois recebeu as permissões da API automaticamente, e a migration 001 aplicou sem erro na base limpa.

## 4. Depois da limpeza: nova arquitetura

As migrations antigas (001 a 010) vão para `supabase/migrations_legado/`, só como referência, e uma série nova começa do 001. Os scripts de preservação (`ops/01` a `ops/05`) ficam arquivados, porque não se aplicam mais.

| Nova migration | Conteúdo |
|---|---|
| `001_base` | Extensões, fuso por escola, funções auxiliares, histórico de alterações (antes → depois) |
| `002_contas_escolas` | Perfis (nome, e-mail, telefone E.164, WhatsApp), escolas, vínculos únicos por papel (proprietário, professor, aluno), criação de perfil no cadastro, convites unificados com código e validade |
| `003_catalogo_regras` | Locais; modalidades (duração, preço, particular ou grupo, capacidade padrão); regras da escola (confirmação automática, aula avulsa, antecedência, prazo de cancelamento, política de falta, repasse do grupo: por aula ou por aluno presente) |
| `004_disponibilidade` | Grade semanal por professor, bloqueios e extras, modalidades por professor, controle do proprietário (nenhum, propor, direto) |
| `005_agenda` | **Sessões** (o horário no calendário, com capacidade) e **participações** (um aluno numa sessão: confirmada, pendente, cancelada, realizada, falta); travas contra conflito de professor, de aluno e de capacidade |
| `006_pacotes_saldo` | Ofertas, pacotes do aluno e **extrato de créditos** (cada aula reservada, devolvida ou consumida vira um lançamento; o saldo é a soma, sem contas soltas) |
| `007_financeiro` | Recebimentos, estornos, despesas, repasses aos professores, fechamento por período |
| `008_funcoes_portais` | Horários livres, reservar, cancelar, remarcar, presença e falta, aprovar solicitações, agenda do professor, painel do proprietário |
| `009_seguranca` | RLS em todas as tabelas; o site só lê o permitido e grava apenas por funções que conferem o perfil |

Cada migration terá testes automáticos locais (regras, concorrência e acesso por perfil) antes de ir para sua aprovação. O site (login, três portais e calendário EventCalendar) é refeito sobre essa base, e o código antigo que guardava dados no navegador sai.

## 5. Decisões para a nova base

1. **Login por telefone:** entrar com telefone e código por SMS ou WhatsApp exige um provedor pago de mensagens (Twilio ou similar) configurado no Supabase. Recomendação inicial: login por **e-mail e senha**, com o telefone/WhatsApp obrigatório e validado no cadastro (formato e DDD) e usado para contato. O login por SMS pode ser ligado depois sem mudar o banco.
2. **Confirmação de e-mail no cadastro:** recomendo manter ligada (Authentication → Providers → Email → *Confirm email*).
3. **Histórico de login do Auth:** apagar junto ou manter? Recomendo apagar, para começar realmente limpo.
