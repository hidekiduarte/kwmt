# Plano — tirar os dados do painel do proprietário do navegador

**Situação:** proposta. Nada aqui foi executado. Nenhum SQL foi rodado.
**Quando fazer:** depois da limpeza do staging (`lttjqhnwaerwaqxuhgyh`) que a proprietária vai rodar.

## O problema, em palavras simples

Algumas partes do painel do proprietário (`index.html` + `app.js`) guardam as informações
**só no navegador do aparelho** (chave `kwmt_say_v1` do `localStorage`), e não no banco:

| O que aparece no painel | Onde fica hoje |
|---|---|
| Pacotes cadastrados na aba Escolinha (aluno, valor, pago ou não) | só no aparelho |
| Aulas da Escolinha registradas pelo formulário antigo | só no aparelho |
| Aulas particulares (adulto R$ 200, criança R$ 180, 30 min R$ 100 — valores fixos no código) | só no aparelho |
| Despesas | só no aparelho |
| Equipe e valor por hora do professor (`team`) | só no aparelho |
| Cartões "Receita do mês", "Saldo da Escolinha", "Professores a pagar", "Aulas realizadas" | calculados a partir dos dados acima |

Consequências:
- Trocar de celular, limpar o navegador ou abrir em outro aparelho → os números somem ou aparecem zerados.
- Professores e alunos não enxergam esses registros (eles só veem o que está no banco).
- Os cartões financeiros podem não bater com as aulas reais do banco.

## O que já existe no banco e pode ser aproveitado

- `student_packages` / `package_offers` — pacotes com quantidade e preço definidos pela escola.
- `lessons` — aulas com professor, aluno, local, modalidade e situação.
- `lesson_types` — modalidades com preço (substitui os valores fixos 200/180/100).
- `teachers` + `teacher_payout_rules` — remuneração por professor e modalidade.
- Relatório financeiro por local (migration 008).

## Proposta em etapas

1. **Pacotes e aulas da Escolinha → banco.** A aba Escolinha passa a usar só `student_packages`
   e `lessons` (o módulo `supabase-lessons.js` já faz parte disso). Remover o caminho antigo do `app.js`.
2. **Aulas particulares → `lessons`** com uma modalidade "Particular" em `lesson_types`
   (preço vem do banco, não do código).
3. **Despesas → nova tabela `school_expenses`** (escola, descrição, valor, data, quem lançou),
   com RLS: só o proprietário da escola lê e escreve.
4. **Cartões financeiros → calculados no banco** (uma função/visão só de leitura por escola e mês),
   para todos os aparelhos mostrarem o mesmo número.
5. **Equipe → `teachers` + `teacher_payout_rules`** (já existem); remover `team` do `app.js`.
6. **Migração dos dados antigos (opcional):** botão "Enviar dados deste aparelho para o sistema",
   que mostra o que vai ser enviado e pede confirmação antes. Só se houver dados reais guardados
   em algum aparelho.

### Onde cada etapa entra (alinhado ao `PLANO_RECOMECO_DO_ZERO.md`)

O recomeço do zero apaga o banco atual e cria uma série nova de migrations. Por isso **não** será
criada uma migration `011_` sobre o banco antigo: cada etapa acima entra na base nova.

| Etapa | Migration da base nova |
|---|---|
| 1. Pacotes e aulas da Escolinha | `005_agenda` + `006_pacotes_saldo` |
| 2. Aulas particulares com preço do banco | `003_catalogo_regras` (modalidade particular com preço) + `005_agenda` |
| 3. Despesas | `007_financeiro` |
| 4. Cartões financeiros calculados no banco | `008_funcoes_portais` (painel do proprietário) |
| 5. Equipe e remuneração | `002_contas_escolas` + `007_financeiro` (repasses) |
| 6. Migração dos dados antigos do aparelho | só se a resposta abaixo for "sim" |

O `app.js` (que grava no navegador) sai quando o painel for refeito sobre a base nova.
Até lá, ele continua como está: nada que esteja guardado em algum aparelho é apagado.

Tudo vem com testes locais e só é aplicado no staging com autorização expressa,
depois da limpeza (passos 7 e 8 do plano de recomeço).

## O que precisa da decisão da proprietária

- Existe algum aparelho com dados reais nesse painel que precisam ser preservados? (Define se a etapa 6 é necessária.)
- Os preços 200 / 180 / 100 das particulares ainda valem, ou cada escola define os seus?
