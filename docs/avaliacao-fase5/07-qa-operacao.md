# 07 — Qualidade e operação (prefixo QO)

Versão `6fc194d`, 19/12/2026 (sábado). As experiências correram em cópias temporárias, fora do repositório.

## Linha de base (números reais)

| Verificação | Resultado |
|---|---|
| `dotnet build -warnaserror` (nesta máquina, restauro antigo) | passa, 0 erros |
| O mesmo com restauro limpo, como no CI | **falha**: 2 erros NU1903 (QO-01) |
| `dotnet test` (SQLite) | 398 passam, 0 falham, 0 saltados |
| `dotnet test` (PostgreSQL 17) | 398 passam, 0 falham |
| `flutter analyze` (3.47.8) | 0 problemas |
| `flutter test` | 201 passam, 2 saltados (`live_api_test`), 0 falham |
| `live_api_test` contra uma API e PostgreSQL temporários | 2 passam |
| Cobertura do backend (coverlet, sem migrações nem código gerado) | 87,8 % linhas, 75,8 % ramos |

Não corri: `flutter test` nos fusos do CI, `dart format`, `flutter build web --wasm`.

## Achados

### QO-01 — O próximo CI vai falhar (P1, P) — verificado
O `Microsoft.Bcl.Cryptography` 10.0.2 chega através do `JwtBearer` 10.0.13 (`Kubico.Api.csproj`) e tem um aviso de segurança alto (GHSA-jhxf-6qff-p2jg, 10/12/2026: JSON ou CBOR malicioso gasta CPU). O `-warnaserror` do `ci.yml` transforma o aviso em erro. O último CI verde é de 4/11.
- **Correção**: fixar o pacote em ≥ 10.0.16 e reconstruir a imagem com `--pull` (o contentor local tem o runtime 10.0.14, também afetado). Não confirmei se a API é explorável.

### QO-02 — Os testes dependem do dia em que correm (P1, P) — verificado
`KubicoApiFactory.cs:24` parte da meia-noite UTC de hoje. Corri a suite completa, numa cópia com o relógio noutras datas:

| Data | Falhas | Teste e causa |
|---|---|---|
| 20/12/2026 (amanhã) | 1 | `AllowanceTests.cs:149`: ao domingo, "+8 dias" acaba duas semanas, não uma |
| 03/02/2027 | 1 | `HomeTests.cs:129`: fixa 1/2/2027 e o relógio falso não anda para trás. Falha **para sempre** a partir de 2/2 |
| 28/03/2027 (domingo, muda a hora) | 4 | os dois acima e `ReminderTests.cs:20` e `:95`, que erram a hora de Lisboa |
| 11/07/2027 (domingo) | 3 | os dois primeiros e `ReminderTests.cs:20`, que compara a hora UTC com a de Lisboa |

O erro está nos testes, não na app. É o QA-07 da fase 3, por resolver.
- **Correção**: data fixa no factory, JWT validado com o relógio falso e uma `[Theory]` com as datas críticas.

### QO-03 — Um lembrete perde-se se a API estiver parada à hora certa (P1, M) — lido no código
`ReminderService.cs:27` e `:51` só enviam o que venceu nos últimos 10 minutos. O aviso do IUC sai às 9h de um único dia (`:347` e seguintes). Com o servidor desligado das 8h55 às 9h15, nunca sai.
- `RunAsync` (`:38`) corre seis passos sem isolamento: uma exceção nos eventos impede os restantes nesse minuto.
- A reserva grava-se antes do aviso (`SendAsync`). Uma falha entre os dois perde-o.
- **Para pagamentos isto não serve.** O aviso deve sair enquanto a ocorrência estiver por pagar e ainda não tiver sido avisada, mesmo com horas de atraso. Reserva e aviso vão na mesma transação.

### QO-04 — As cópias de segurança são frágeis (P1, M) — verificado
**A reposição funciona**: repus `kubico-2026-12-19.dump` numa base vazia em 1,7 s, sem erros (44 tabelas, migrações até `SmartHome`). Não testei a leitura dos segredos cifrados com a chave-mestra. Os problemas:
- **Uma falha espera 24 horas** (`docker-compose.yml:89-92`). O registo tem três falhas a 3/11 ("Connection refused") e um `.tmp` vazio desse dia. Ninguém é avisado.
- **A retenção é por idade** (`:91`, `-mtime +14`). Depois de uma paragem de mais de 14 dias, a primeira cópia nova apaga todas as antigas. Hoje só existe uma cópia.
- Ficam no mesmo disco que a base.
- **Correção**: repetir ao fim de minutos, guardar sempre as últimas N, cópia cifrada fora do servidor, aviso se a última tiver mais de 26 h e reposição automática mensal de teste.

### QO-05 — Faltam testes nas áreas que os pagamentos vão copiar (P2, M) — verificado pela cobertura

| Área | Linhas | O que nunca corre nos testes |
|---|---|---|
| `HomeAssistantClient` | 37 % | os pedidos HTTP |
| `SmartHomeEndpoints` | 68 % | mudar e apagar regras |
| `ExpenseEndpoints` | 70 % | **editar uma despesa** e apagar um acerto |
| `HomeEndpoints` | 70 % | manutenção feita, apagar equipamento, documento, ficheiro e contacto |
| `ReminderService` | 76 % | **mesada por pagar** e resumo da semana (`:257-339`) |

Refeições (81 %), assistente (92 % nos endpoints) e fotografia (93 %) estão bem. Reordenar não tem teste com duas pessoas ao mesmo tempo. `Expense` não é `IVersioned`: em duas edições simultâneas, a última apaga a outra sem aviso (lido no código).

### QO-06 — Não há testes ponta a ponta (P2, M) — verificado
Não existe `integration_test/`. O `live_api_test` passa, mas o CI salta-o. Nada abre a web compilada num browser (CSP, WebAssembly, sessão).
- **Correção**: `live_api_test` no CI e cinco percursos em browser: entrar, compras a dois, tarefa, evento e pagar uma conta.

### QO-07 — Migrações: avançar é seguro, recuar só em parte (P2, M) — verificado
- Com os dados repostos, recuei até antes da fase 4 e voltei a avançar sem erros. As tabelas novas perdem o conteúdo.
- Recuar até antes dos perfis de criança **falha** (23505 em `IX_Users_Email`): `AddChildProfiles.Down` põe `""` em todos os emails nulos.
- O compose migra no arranque sem cópia prévia, e o CI só migra bases vazias.
- **Correção**: recuar passa a ser repor a cópia; `pg_dump` antes de migrar; testar no CI uma base com dados.

### QO-08 — Ninguém sabe quando algo pára (P2, M) — verificado
Não há métricas nem alertas. O `/health/ready` só vê a base (`Program.cs:274-276`). Se os lembretes falharem sempre, a saúde continua boa.
- **Correção**: expor a última volta boa de cada worker e da cópia, e vigiar de fora com aviso ao dono.

### QO-09 — Higiene do CI e do repositório (P2, P) — verificado
- O Flutter usa `channel: stable` sem versão fixa.
- Faltam a construção da imagem Docker, `has-pending-model-changes`, a cobertura, o Dependabot e o `concurrency`.
- O `main` ainda está no início: os PR 2 a 6 estão abertos. O `6fc194d` não foi enviado, por isso nunca passou no CI.
- Dependências: `Anthropic` 13.4 → 13.23; Firebase 5.0 → 5.3.

## O que falta para usar todos os dias com confiança

Um servidor sempre ligado, com HTTPS; cópias fora dele, com a chave-mestra à parte; lembretes que recuperam atrasos; um alerta quando algo pára; e uma semana de uso real por duas pessoas antes de lhe confiar contas.

## Estratégia: pagamentos recorrentes

**Regras a fixar antes dos testes:**
- O vencimento é `DateOnly`, calculado sempre a partir do dia escolhido, nunca do vencimento anterior.
- Num mês curto usa-se o último dia, como nas tarefas. A `RecurrenceRule` do calendário **salta** esses meses (`RecurrenceRule.cs:261`): não serve para contas.
- Cada ocorrência tem índice único (pagamento, vencimento) e guarda o valor que tinha.

| Caso | Resultado esperado |
|---|---|
| Dia 31, mensal, desde 31/01/2027 | 28/02, 31/03, 30/04, 31/05 |
| Dia 30 e dia 29 | 28/02 e depois voltam a 30 e a 29 |
| Anual a 29/02/2028 | 28/02 em 2029 a 2031, 29/02/2032 |
| Trimestral a 30/11 | 28/02 (29/02 em 2028), 30/05 |
| Aviso às 9h em 28/03 e 31/10/2027 | sai uma vez, às 9h de Lisboa (08:00Z e 09:00Z) |
| Aviso à 01:30 (não existe em março, repete-se em outubro) | sai exatamente uma vez |
| Servidor parado dois dias | um só aviso atrasado, nenhum perdido |
| Pagar duas vezes em paralelo (20 pedidos) | um 200, os outros 409; um registo e uma despesa |
| Repetir o pedido por falha de rede | a mesma resposta, sem segundo pagamento |
| Mudar o valor a meio | os pagos não mudam; os vencidos por pagar mantêm o valor antigo; os futuros usam o novo |
| Mudar o dia ou a periodicidade | não duplica nem salta o período atual |
| Quem paga sai da casa | o pagamento fica sem responsável e os gestores são avisados |

**Níveis:** domínio (tabela de datas e 10 000 regras aleatórias com semente fixa); API (permissões, isolamento e paralelismo, em SQLite e PostgreSQL); app (pagar sem rede); ponta a ponta (criar, receber o aviso, pagar).

## Estratégia: eventos privados (matriz de fugas)

Um evento privado da Ana com o título `SEGREDO-7f3a`, local e notas próprias. Lê-se tudo como Ana, outro adulto, **administrador**, criança, convidado e alguém de outra casa. O texto só pode aparecer à Ana. Com a opção "Ocupado", os outros veem só as horas.

| Porta de saída | O que provar |
|---|---|
| `GET /events` e `/today` | filtrado na consulta, também para o administrador |
| Conflitos | no máximo "Ocupado", sem título nem id |
| Editar ou apagar pelo id | 404, não 403 |
| Ocorrências alteradas de uma série | herdam a privacidade |
| SignalR (`CalendarEventUpserted`) | hoje vai à área toda; tem de ir só ao canal pessoal |
| Passar de partilhado a privado | os outros recebem "apagado" e a cópia sem rede limpa-se |
| Histórico e desfazer | o `privateTo` **não chega**: quem gere a área ainda vê (`ActivityEndpoints.cs:106`) |
| Feed ICS | só no da Ana; o ETag dos outros não muda |
| Google, Outlook e iCloud | hoje copia todos os eventos da casa (`CalendarSyncService.cs:196`); só na ligação da Ana |
| Lembretes | sem participantes, hoje vão a toda a gente (`ReminderService.cs`, `EventRecipientsAsync`) |
| Resumo da manhã | um evento sem participantes entra no de todos (`:208`) |
| Painel de cozinha | usa a sessão de um adulto: nunca mostra privados |
| Assistente | nenhum evento privado no pedido ao modelo |
| Exportação RGPD | só na da Ana |
| Sair da casa ou apagar a conta | os privados apagam-se, não passam a partilhados |

Um só teste percorre as portas com todos os papéis e procura `SEGREDO-7f3a` em todas as respostas, mensagens e ficheiros. Outro falha se surgir um uso novo de `db.CalendarEvents` fora de uma lista aprovada: hoje há 23 na API, e basta um esquecido.
