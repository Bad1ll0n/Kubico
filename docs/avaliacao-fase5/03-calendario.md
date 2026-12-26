# 03 — Calendário individual de cada membro

Leitura de código em `6fc194d`; nada foi corrido. Tudo é **verificado** no código, salvo onde diz *suspeita*.
Caminhos: `Api` = `backend/src/Kubico.Api`, `Dom` = `backend/src/Kubico.Domain`, `ui` = `app/lib/src/ui`.

## Veredicto

O motor é bom: repetições, exceções, fusos, conflitos, ICS e sincronização. Falta o conceito de **dono e visibilidade**: um evento é sempre da casa inteira (`Dom/Calendar/CalendarEvent.cs:9-53`) e cada saída lê `db.CalendarEvents` diretamente. Só um campo "privado" deixaria fugas em todas as saídas abaixo: primeiro fecha-se a leitura num sítio, depois aparece o botão.

## Achados de hoje

| # | Grav. | Esf. | O que acontece |
|---|---|---|---|
| C1 | P1 | M | **O que se põe no calendário ligado vai para a casa toda.** O evento entra sem participantes e sem escolha (`Api/Calendar/Sync/CalendarSyncService.cs:277-289`), é anunciado à casa (`:663-669`) e copiado para as contas dos outros (`:196-198`, `:525-556`). Se a pessoa o marcou "privado" no Google, essa marca não é lida (`GoogleCalendarProvider.cs:198-249`). |
| C2 | P1 | P | **Apagar no telemóvel apaga na casa, sem histórico nem desfazer.** `ApplyRemoval` apaga o evento para todos (`CalendarSyncService.cs:383-392`, `:466`); o serviço não usa o `ActivityLog` (`:17-26`). |
| C3 | P1 | P | **Quem sai da casa deixa os seus eventos a todos.** `RemoveMember` tira o único participante (`CalendarEvent.cs:121`); sem participantes, o lembrete vai para toda a gente (`Api/Notifications/ReminderService.cs:109`) e entra no resumo de todos (`:216`). O "dentista da Ana" passa a ser da casa. |
| C4 | P2 | P | **O editor perde lembretes.** A API aceita 3, a app lê o primeiro e grava só esse (`ui/calendar_event_editor.dart:109`, `:228`). |
| C5 | P2 | P | **Não há "o meu" no telemóvel.** O filtro só existe a partir de 840 px (`ui/calendar_view.dart:343`), não fica guardado (`:150`) e ignora quem leva ou vai buscar (`:431`). O Hoje mostra a agenda da casa inteira (`ui/today_view.dart:187`). |
| C6 | P2 | P | **Crianças e convidados não criam nada**, nem o próprio teste: só há Ver ou Gerir (`Dom/Households/ModulePermissions.cs:56`; `CalendarEndpoints.cs:186`). |

O C1 tem um limite bom: o Kubico só lê o calendário que criou, nunca o principal (`CalendarConnection.cs:19-24`; no ecrã, `ui/calendar_sync_screen.dart:166-168`). Mas o ecrã não diz que o que lá se põe fica visível para todos.

## Por onde um evento privado fugia

Regra: **Ocupado** mostra aos outros só hora e pessoa; **Invisível** não deixa rasto nenhum.

| # | Sítio | Fuga | O que fazer |
|---|---|---|---|
| 1 | `Api/Calendar/CalendarEndpoints.cs:137-143`, `:167-168` (GET) | Título, notas, local | Filtrar e redigir antes do DTO |
| 2 | `CalendarEndpoints.cs:496-506` (PUT/DELETE, séries) | Quem gere muda ou apaga por id, e recebe o DTO | 404 a quem não vê |
| 3 | `CalendarEndpoints.cs:368-374`, `:405-413` | Exceções e "seguintes" nascem como evento novo, sem herdar | Copiar dono e visibilidade |
| 4 | `CalendarEndpoints.cs:156` e `:720`; `Dom/Calendar/CalendarConflicts.cs:51-64` | O conflito revela um invisível | Invisíveis só contam para o dono |
| 5 | `Api/Households/TodayEndpoints.cs:56` | O mesmo que 1 | Fica resolvido com 1 |
| 6 | `ui/kitchen_panel.dart:112`, `:430`, `:643` | O painel usa a sessão de um adulto: **os privados dele ficam na parede**, também à noite | `?audience=household`: redige até para o próprio |
| 7 | `Api/Realtime/HouseholdNotifier.cs:130-134` | O DTO inteiro vai para o grupo da área | DTO para `user:{id}`; aos outros, `CalendarChanged` sem dados |
| 8 | `HouseholdNotifier.cs:136-151` | Apagar revela o id | Só a quem o via |
| 9 | `Api/Calendar/CalendarFeedEndpoints.cs:120-131` | O feed de cada um leva tudo da casa | Nunca os dos outros; os próprios só por opção |
| 10 | `Api/Calendar/IcsWriter.cs:117`, `:125`, `:128-137` | Título, notas, nomes e alarme | Recebe a lista filtrada; `CLASS:PRIVATE` |
| 11 | `CalendarSyncService.cs:196-198`, `:525-556` | Copia para as contas Google, Outlook e iCloud dos outros | `run.Events` só com o que o dono da ligação vê |
| 12 | `CalendarSyncService.cs:578-591` | O dono pode ter partilhado o calendário "Kubico" | Enviar `visibility`/`sensitivity`/`CLASS` privados |
| 13 | `CalendarSyncService.cs:277-289`, `:359-370`, `:667` | Importa e anuncia à casa | Política por ligação; exceção herda |
| 14 | `CalendarEndpoints.cs:209`, `:260`, `:295`, `:352`, `:423`, `:476`, `:489` | O título fica no histórico | `privateTo` em todas |
| 15 | `Api/Activity/ActivityEndpoints.cs:106-107` | `privateTo` deixa ver **quem gere a área**: todos os adultos | Modo estrito, só o dono |
| 16 | `ActivityEndpoints.cs:148-173`, `:210` | Desfazer não verifica `PrivateToUserId`; o id é sequencial e a resposta traz o resumo | 404 a quem não vê |
| 17 | `ActivityEndpoints.cs:205`; `:292-297` | "desfez: …" perde o `privateTo`; o evento reposto vai para todos | Herdar; passar pelo notificador novo |
| 18 | `Api/Activity/ActivityLog.cs:63-66`, `:118-123` | Valores antigos na base 30 dias; desfazer pode tornar público | Só o dono desfaz |
| 19 | `CalendarEndpoints.cs:552-571` | Aviso com título aos participantes novos | Privado não tem outros participantes |
| 20 | `ReminderService.cs:56-61`, `:109` | Sem participantes, o lembrete vai para **todos** | Destinatário: o dono |
| 21 | `ReminderService.cs:208-222` | Resumo da manhã de todos com o título | Filtrar por pessoa |
| 22 | `Api/Notifications/NotificationDispatcher.cs:170`, `:179` | Título no ecrã bloqueado e no FCM | "Tens um compromisso às 15:00" por omissão |
| 23 | `Api/Households/MembershipService.cs:37-39`, `:80-83` | Ao sair, o evento vai para a casa | Apagar os privados de quem sai |
| 24 | `Api/Auth/AccountEndpoints.cs:115-118`, `:202` | Não foge (filtra por quem criou), mas falta o que é da pessoa e outro criou | Exportar por dono ou participante; nunca os alheios |
| 25 | `app/lib/src/offline/response_cache.dart:29-33` | A cópia sem rede guarda a versão antiga | `CalendarChanged` recarrega; aparelho desligado é risco residual |
| 26 | `Api/Calendar/Sync/ProviderSupport.cs:53-55`; `CalendarSyncService.cs:156`, `:561` | O registo leva até 300 caracteres da resposta do serviço. *Suspeita*: pode ecoar o título | Registar só o código |

**Assistente:** não foge hoje. Não envia eventos ao modelo, só propõe criar (`Api/Assistant/AssistantEndpoints.cs:279-301`). Manter assim e mostrar a visibilidade antes de confirmar.

**Partilhado → privado:** os outros têm de receber "apagado" e as cópias externas deles saem (o envio já o faz, `CalendarSyncService.cs:508-513`). Limpam-se os avisos e o histórico antigos desse evento, que guardam o título.

## Modelo proposto

Em `CalendarEvent`:

- `Visibility`: `Household` (por omissão), `Busy`, `Private`.
- `OwnerUserId`: obrigatório se não for `Household`; restrição na base.

**Da casa ou de uma pessoa** não precisa de campo novo: sem participantes é da casa; com participantes é deles, visível a todos. Um evento `Busy`/`Private` tem só o dono, sem boleias.

| | Dono | Outros adultos, incluindo o administrador | Crianças e convidados |
|---|---|---|---|
| Household | tudo | tudo | tudo |
| Busy | tudo | "Ocupado", hora e pessoa | igual |
| Private | tudo | nada | nada |

**Um só ponto de leitura:** `CalendarVisibility.For(viewer, audience)` devolve evento completo, redigido ou nada. Um teste falha se aparecer `db.CalendarEvents` fora dos ficheiros autorizados. O redigido omite notas, local, lembretes, série e data de alteração, e usa um id opaco.

**Crianças:** o dono é a criança; quem gere o Calendário vê e altera sempre, e a app di-lo à criança. `Participate` passa a existir no calendário: criar e mudar os seus. Passa a ser o habitual das crianças; as escolhas já feitas mantêm-se.

**Lembretes por pessoa:** `EventReminder(EventId, UserId, Minutes[])`; sem linha, vale o do evento; lista vazia é "não me lembres". Basta ver o evento para escolher os seus. O `SentReminder` já é por pessoa.

**O meu calendário:** `GET /households/{id}/agenda?person=me&from&to` junta:

1. eventos onde participo, levo ou vou buscar, mais os meus privados;
2. eventos da casa sem participantes, com interruptor;
3. tarefas atribuídas a mim, no dia do prazo;
4. pagamentos que me cabem, no dia do vencimento, com as permissões das Despesas;
5. as minhas ausências.

Tarefas e pagamentos são **projeções, não eventos**: marcam-se na área deles, não ocupam tempo nem se duplicam na sincronização. Na app: "Eu / Casa / pessoa", lembrado no aparelho; no Hoje, "O meu dia" primeiro; no editor, "Quem vê?" e um cadeado.

**Tempo livre comum:** `POST /calendar/free-slots` (pessoas, duração, intervalo, horas do dia) devolve até 5 sugestões, nunca os motivos. Contam eventos com hora, boleias e ausências. Os `Busy` contam; os `Private` não, porque perguntar por uma pessoa só revelaria a ocupação.

## Migração

1. Acrescentar colunas: tudo fica `Household`, sem dono. **Nada se esconde sozinho**: não se sabe o que veio de fora (`CreatedByUserId` é igual nos dois casos, `CalendarSyncService.cs:281`).
2. `Visibility` é opcional no PUT; ausente mantém a atual. O PUT substitui tudo (`CalendarEndpoints.cs:683-706`), e uma app antiga tornaria públicos os privados.
3. Nas ligações existentes, importar continua a ir para a casa até a pessoa escolher. Nas novas, perguntar; sugestão: "Só eu, os outros veem Ocupado". O que vier marcado privado lá entra sempre privado.
4. Ecrã único, opcional: "Estes eventos são só teus?", com os criados por mim onde sou o único participante ou não há nenhum.
5. `ReminderMinutes` fica como valor do evento; não se copia.

## Ordem de implementação

| Passo | Conteúdo | Esf. |
|---|---|---|
| 1 | C2, C3 e C4; aviso no ecrã das ligações (C1) | P–M |
| 2 | Vista "Eu" e Hoje pessoal só com os dados atuais (C5) | M |
| 3 | Colunas, ponto único de leitura e fugas 1–26, **sem botão na app** | G |
| 4 | Testes de fuga: um evento com título-sentinela, procurado em todas as saídas como outro adulto, administrador, criança e painel | M |
| 5 | "Quem vê?" no editor e política de importação | M |
| 6 | Lembretes por pessoa; crianças criam os seus (C6) | M |
| 7 | Agenda com tarefas e pagamentos (depende do módulo de pagamentos) | M |
| 8 | Tempo livre comum | M |

O passo 5 só sai com o 4 verde, em SQLite e PostgreSQL.

## Decisões do dono

1. O administrador vê privados de adultos? Proposta: **não**.
2. Importação nova: "Ocupado" ou "Casa"? Proposta: **Ocupado**.
3. Os pais veem tudo das crianças? Proposta: **sim, dito à criança**.
4. Ler a ocupação do calendário principal (trabalho)? Dá melhor tempo livre, mas pede mais acesso à conta. Proposta: **depois**.
5. Quem está em duas casas: o privado fica só na casa onde foi criado? Proposta: **sim, para já**.
