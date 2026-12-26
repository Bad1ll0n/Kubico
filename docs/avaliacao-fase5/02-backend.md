# 02 — Backend

Nada foi compilado nem testado. "Verificado": seguido no código até ao efeito. Caminhos relativos a `backend/src/`.

## A. Revisão

### P1

**B1. Quem sai da casa deixa contas impossíveis de acertar** (verificado, M)
- `MembershipService.RemoveAsync` não toca em despesas nem acertos, e ninguém é avisado do saldo.
- O saldo do ex-membro continua em `Transfers`, mas `CreateSettlement` exige que os dois sejam membros (`ExpenseEndpoints.cs:227`). O botão "Acertar" dá sempre 400.
- Corrigir uma despesa em que ele participa também dá 400 (`:312-314`). Só resta apagá-la.
- Correção: aceitar quem já está envolvido na despesa ou tem saldo diferente de zero; mostrar o saldo antes de sair, tirar alguém ou apagar a conta.

**B2. Os documentos de quem sai ou apaga a conta ficam no cofre** (verificado, P)
- Nem `RemoveAsync` nem `DeleteAccount` mexem em `HomeDocuments` e `HomeFiles`. `OwnerUserId` não tem chave estrangeira.
- O número do cartão de cidadão e a digitalização continuam guardados e visíveis a quem gere a Casa, mesmo depois de apagar a conta. O mesmo ao tirar uma criança. Falha o RGPD.
- Correção: apagar os documentos com dono e os seus ficheiros em `RemoveAsync`, e limpar os órfãos na migração.

**B3. O IUC fica errado a 1 de janeiro de 2027** (código verificado; lei confirmada só na imprensa, P)
- `PortugalCalendar.NextIuc` (`Home.cs:120`) usa o mês da matrícula. O [Decreto-Lei 161/2026](https://diariodarepublica.pt/dr/detalhe/decreto-lei/161-2026-1154275218) acaba com isso, segundo a [CNN Portugal](https://cnnportugal.iol.pt/iuc/impostos/iuc-vai-mudar-saiba-quando-passa-a-pagar-e-em-quantas-prestacoes/20260804/6a71ca8ad34e511da0b3185c) e o [e-konomista](https://www.e-konomista.pt/iuc-novas-datas-pagamento/). Não consegui ler o diploma: confirmar.
- 2027: outubro até 500 €; acima, julho e outubro. Desde 2028: abril até 100 €; abril e outubro até 500 €; abril, julho e outubro acima.
- Um carro matriculado em janeiro recebe um aviso falso já no dia 1. Os escalões contam todos os veículos do contribuinte: é preciso o valor. O `HomeTests` fixa a regra antiga.

**B4. Duas manutenções com o mesmo nome bloqueiam o equipamento** (verificado, P)
- A validação aceita nomes repetidos. Na edição seguinte, `ToDictionary(m => m.Title)` (`HomeEndpoints.cs:251`) lança uma exceção: 500 em todas as edições.
- Correção: recusar repetidos com 400 e tolerar os que já existem.

**B5. Um arranque atrasado perde avisos de vez** (verificado, P)
- A janela é de 10 minutos (`ReminderService.cs:27`) e os avisos da Casa comparam datas por igualdade (`:363`, `:375`, `:380`, `:397`).
- Servidor em baixo das 8:55 às 9:15: perde-se o único aviso da garantia ou da inspeção.
- Correção: nos avisos diários, aceitar até ao fim do dia. O `SentReminder` já evita repetições. Fazer antes dos pagamentos, com o B6.

### P2

- **B6. Uma falha cala os restantes lembretes** (verificado, P). `RunAsync` corre seis blocos seguidos sem os isolar, e os artigos recorrentes vêm depois. Isolar cada um, com `DbContext` próprio.
- **B7. Reservar e criar não são atómicos** (verificado, P). `RecurringItemsService` (`ShoppingInsightsEndpoints.cs:254-284`) avança a data e só depois cria o artigo; `SmartHomeService` (`:441`, `:475`) faz o mesmo com a tarefa. Uma falha no meio perde-os: usar uma transação. E um erro numa casa deixa entidades pendentes que fazem falhar as casas seguintes: limpar o `ChangeTracker`.
- **B8. Reiniciar o Home Assistant pode criar tarefas falsas** (código verificado; a passagem por `unavailable` é suspeita). `off → unavailable → off` conta como mudança para `off` (`SmartHomeEndpoints.cs:440-447`). Ignorar `unavailable` e `unknown` sem os guardar. P.
- **B9. Avisos do mesmo carro engolem-se** (verificado, P). Garantia, IUC e inspeção partilham tipo, `a.Id` e 9h. No mesmo dia, só sai um. Juntar a razão à chave.
- **B10. Repetir o pedido duplica a despesa ou o acerto** (verificado, P). Os `POST` (`ExpenseEndpoints.cs:67`, `:70`) não aceitam um `Id` do cliente (os artigos de compras aceitam). Uma nova tentativa altera os saldos.
- **B11. Exportação RGPD incompleta** (verificado, P). Faltam os acertos e as partes que cabem à pessoa em despesas de outros (`AccountEndpoints.cs:163`).
- **B12. O assistente encurta eventos que passam a meia-noite** (verificado, P). Das 22:00 à 01:00 fica das 22:00 às 23:00 (`AssistantEndpoints.cs:290-293`).
- **B13. Trabalho que cresce sem limite** (verificado, M). `GetOverview` lê todas as despesas de sempre para mostrar 100. O `ReminderService` lê todas as casas duas vezes por minuto, e todos os eventos futuros com lembrete. Somar na base e filtrar por hora antes de ler.

**P3**: `MealEndpoints.ToList` envia uma mensagem por ingrediente, contra a convenção.

## B. Pagamentos recorrentes

### Decisões

1. **Fica em `HouseholdModule.Expenses`**. É o mesmo dinheiro e as crianças já não o veem.
2. **Há pagamentos da casa e pessoais.** Os pessoais só os vê o dono: administrador incluído, os outros recebem 404.
3. **Não são `CalendarEvent`.** Têm outras permissões e iriam para o Google. São uma projeção.
4. **O Kubico regista, não paga.** Não guarda IBAN nem cartões.

### Entidades

`RecurringPayment` (`IVersioned`)
- `HouseholdId`, `Name`, `Category`, `Notes`
- `OwnerUserId?` (preenchido = pessoal), `ResponsibleUserId?`, `CreatedByUserId`
- `AmountCents?` (estimativa, se variável), `IsVariable`
- `Unit` (Week, Month, Year), `Interval`, `FirstDue`, `DueDay?`, `EndDate?`
- `NextDue` (a primeira por resolver), `RemindDaysBefore`, `AutoDebit`
- `CancelBy?` (fim do período grátis ou da fidelização)
- `SplitWith` (JSON; pessoas, partes iguais), `PausedAt?`, `ArchivedAt?`, datas

`PaymentOccurrence` (`IVersioned`): só existe quando há algo a guardar.
- `HouseholdId`, `PaymentId`, `DueDate`, `Status` (Open, Paid, Skipped)
- `AmountCents?`, `PaidOn?`, `PaidByUserId?`, `RecordedByUserId`, `ExpenseId?`

Índices:
- único em `(PaymentId, DueDate)`: impede pagar duas vezes;
- `(HouseholdId, DueDate)` e `PaidByUserId`;
- `ExpenseId` único (nulos permitidos);
- em `RecurringPayment`: `(HouseholdId, NextDue)`, `NextDue` e `OwnerUserId`.

### Repetições

**O `RecurrenceRule` não serve.** Salta os meses sem o dia (`RecurrenceRule.cs:251`): uma renda a 31 falhava cinco meses por ano. No calendário está certo (RFC 5545).

Criar `PaymentSchedule` no domínio: cada data parte da âncora (`FirstDue` + k × intervalo), com o dia limitado ao fim do mês, como o `Chore.OnDay`. Assim 31 não passa a 28 para sempre.

Mudar as datas só vale para a frente: na mesma gravação, as vencidas por pagar ficam como `Open`.

### Marcar como pago

`POST .../occurrences/{dueDate}/pay`, com valor, dia, quem pagou e se cria despesa:

1. Confirma que a data pertence ao plano (só vencidas, ou a próxima).
2. `db.Touch(payment)`: serializa com mudanças e outros pagamentos.
3. Cria ou atualiza a ocorrência, cria a `Expense` e avança `NextDue`, **num só `SaveChanges`**.
4. Conflito de versão ou de índice único: volta a ler; se já está paga, 409 "Esse pagamento já está registado."

- **Valor variável**: a fatura chega, grava-se em `Open`; pagar confirma. Sem valor, pagar dá 400.
- **Débito direto**: não fica em atraso; mostra "débito previsto" até alguém confirmar. Não se marca pago sozinho: um débito pode falhar.
- **Desfazer**: endpoint próprio, que apaga a despesa ligada na mesma gravação.

### Ligação às despesas

- Só os pagamentos da casa criam `Expense`, com `ExpenseMath.SplitEqually`.
- O pagamento manda: mudar ou apagar essa despesa em `/expenses` dá 409 com `code: "linked-payment"`.
- Um pagamento pessoal nunca cria despesa, porque a casa toda a veria.
- **O B1 resolve-se antes.**

### Endpoints (`/api/households/{id}/payments`)

| Pedido | Acesso |
|---|---|
| `GET /` (atrasados, próximos 60 dias, total por mês) | View |
| `POST /` (com `Id` do cliente), `PUT /{id}`, `DELETE /{id}` | Participate nos seus; Manage nos da casa |
| `GET /{id}/history` (paginado) | View |
| `PUT /{id}/occurrences/{data}` (valor da fatura) | responsável ou Manage |
| `POST` e `DELETE .../{data}/pay`, `POST .../{data}/skip` | responsável ou Manage |
| `POST /{id}/pause` e `/resume` | como o `PUT` |

Nos pessoais, só o dono, com pelo menos Participate. `DELETE` com histórico arquiva. O total por mês converte anuais e semanais e diz o que é estimado.

### Lembretes

- Tipos novos `PaymentDue` e `PaymentOverdue`, às 9h da casa. Por omissão 3 dias antes e no próprio dia; em atraso, só ao 1.º e ao 7.º dia. `CancelBy` avisa 7 dias antes.
- Vão para o dono ou o responsável; sem responsável, para quem gere.
- O `SentReminder` serve, mas `EntityId` + `DueAt` não distingue duas ocorrências avisadas no mesmo dia (semanal, com 1 e 8 dias). Enviar um só aviso por pagamento e dia.

### Calendário e Hoje

- `CalendarDto.Payments`, como os `Holidays`: calculado no intervalo e nulo para quem não vê Despesas. Não entra nos conflitos, no ICS nem na sincronização.
- `TodayDto.Payments`: atrasados e próximos 7 dias, até 10. Também no resumo da manhã.
- O painel de cozinha usa a sessão de um adulto: pedir só os da casa, senão os pessoais ficam na parede.
- Evento `PaymentsChanged` sem dados: grupo de Despesas nos da casa, canal `user:{id}` nos pessoais.

### Saídas, histórico, exportação e migração

- **Sair ou apagar a conta**: apaga os pessoais com o histórico; nos da casa, tira a pessoa do responsável e da divisão. Sem ninguém na divisão, fica em pausa e avisa quem gere.
- **`ActivityLog`**: os da casa registam-se. **Os pessoais não**: `privateTo` também os mostra a quem gere a área.
- **Exportação**: os pessoais, os de que é responsável e os que pagou.
- **Migração**: só duas tabelas novas, sem converter dados.

### O que se reaproveita

| Serve | Não serve |
|---|---|
| `HouseholdAccess`, `IVersioned`, `Touch` | `RecurrenceRule` |
| `ExpenseMath`, `Allowance.Format` | `RecurringItem` (só intervalos em dias) |
| `SentReminder`, `NotificationService` | `CalendarEvent` e o desfazer do `ActivityLog` |
| O padrão do `AllowancePayment` (índice único, 409) | A entidade `Allowance` |

### Ordem e testes

1. B1, B2, B4, B5, B6 (M) e B3 (P, antes de 1 de janeiro).
2. Entidades, plano, pagar e desfazer, despesas (G).
3. Lembretes, Hoje, calendário, exportação (M).

Testes obrigatórios: dias 29 a 31; dois "pagar" em paralelo dão uma ocorrência e uma despesa (SQLite e PostgreSQL); pagar enquanto se muda o plano; o administrador não vê um pessoal em nenhum canal; sair da casa; lembrete com arranque às 11h.

### A decidir pelo dono

- Se os pagamentos pessoais ficam mesmo escondidos do administrador (proponho que sim).
- Se os convidados veem os pagamentos da casa por omissão (proponho que não; pede uma regra própria, porque hoje usam as Despesas).
