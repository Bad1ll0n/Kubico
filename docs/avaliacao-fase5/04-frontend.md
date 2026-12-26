# 04 — Frontend (Flutter)

Versão `6fc194d`. `flutter analyze`: sem problemas. Não corri testes nem a app: "verificado" quer dizer confirmado no código. Caminhos em `app/lib/src/`.

**Em resumo:** a base é boa, mas os ecrãs da fase 4 não seguiram os padrões que o calendário e as compras já tinham. Nenhum P0.

## Achados verificados

### P1

**F1. O assistente desiste aos 20 s; o servidor espera até 90 s.** Esforço P.
`askAssistant` usa `_send` sem `upload`, logo o `timeout` de 20 s (`api/api_client.dart:60`, `:447`, `:938`). O `ClaudeAssistant.cs:19` aceita 90 s. Um talão ou um PDF lento dá "Sem ligação ao servidor", mesmo com rede. Repetir pode gastar outro pedido do limite diário. Corrigir: tempo próprio (~100 s) e mensagem própria.

**F2. Assistente: depois de uma falha parcial, o erro nunca sai.** Esforço P.
`_failed` só se limpa com uma proposta nova (`ui/assistant_screen.dart:103`). Ao repetir, as feitas não se repetem (`:130`), mas a que falhou e agora resultou continua com o erro a vermelho (`failed ?? …`, `:341`), e o "Feito." final não aparece (`:180`). Mais dois casos:
- Um evento ou uma despesa cuja resposta se perdeu fica como falhado. Repetir cria um duplicado, porque não há id gerado na app (nos artigos há).
- Durante `_run`, "Pedir propostas" continua ativo (`:275`). Uma proposta nova deixa os índices de `_done` a apontar para outras ações.

Corrigir: `_failed.remove(i)` antes de cada tentativa, bloquear o pedido enquanto corre, e ids do cliente na criação.

**F3. A sessão acaba, mas os ecrãs abertos ficam.** Esforço P.
`onSessionEnded` limpa os dados (`main.dart:60`) e o `_Root` troca só a primeira rota (`ui/app.dart`). Ninguém fecha as rotas por cima: não há `popUntil` neste caminho. Sessão terminada noutro aparelho com "A casa" aberta: os documentos continuam no ecrã. Corrigir: `navigatorKey` e `popUntil(isFirst)` no fim da sessão e ao perder a casa.

**F4. O número dos documentos fica em claro no aparelho.** Esforço P.
O servidor cifra-o e devolve-o decifrado em `GET /home`. O `ResponseCache.isCacheable` aceita esse caminho (`offline/response_cache.dart:29`) e grava-o em `SharedPreferences` (na web, `localStorage`). Corrigir: não guardar o `number` na cópia, ou pedi-lo só ao abrir o documento.

**F5. Não se consegue juntar um PDF à Casa.** Esforço P.
"Juntar fatura ou manual" chama `pickChorePhoto` (`ui/home_area_screen.dart:220`), que só escolhe imagens e ainda diz "Esta tarefa pede uma foto do trabalho feito" (`ui/chore_history_screen.dart:29`). É o único envio de ficheiros: o visualizador de PDF não tem o que mostrar. Reaproveitar `pickAssistantFile`.

**F6. Faltam ações de apagar, e outra apaga sem perguntar.** Esforço P.
- Despesas e acertos: o servidor tem DELETE; o cliente não. Os acertos nem são lidos (`ExpensesOverview`, `api/models.dart:730`). Um acerto por engano não se desfaz.
- Documentos e contactos: `deleteDocument` e `deleteContact` existem (`api_client.dart:396`, `:401`), mas nenhum ecrã os usa.
- "Tirar" um equipamento apaga-o com as faturas, sem confirmação (`home_area_screen.dart:207`) e sem desfazer (`HomeEndpoints.cs`, `undoable: false`). "Desligar" a casa inteligente também não pergunta (`smart_home_view.dart:168`).

**F7. Refeições: uma semana que não carrega parece vazia.** Esforço P.
Com receitas já lidas, um erro em `_load` não se mostra (`ui/meals_view.dart:77`, `:175`). A semana nova aparece toda a "—", e sem cópia guardada nem a faixa "sem ligação" aparece. Além disso, `_week` não ignora respostas antigas (`:81`): dois toques rápidos podem deixar a semana errada em memória. O calendário resolve isto com `_request` (`calendar_view.dart:153`), mas também esconde o erro depois da primeira carga.

**F8. Casa, Refeições e Despesas não recarregam quando a ligação volta.** Esforço P.
Só ouvem `events` (`home_area_screen:47`, `meals_view:47`, `expenses_view:42`). Hoje, Tarefas, Calendário e Compras ouvem também `reconnected`. O que mudou durante a quebra não aparece, e em desktop não há botão para atualizar.

### P2

**F9. Com rede fraca, a lista de compras demora a abrir.** Esforço M. `items()` espera por `sync()` e depois pelo GET, e só então usa a cópia (`shopping/shopping_repository.dart:188`). Numa rede que liga mas não responde, são 20 s, ou 40 s ou mais com alterações na fila. Mostrar primeiro a cópia e atualizar a seguir.

**F10. Tempo real preso se a entrada na casa falhar.** Esforço P. Se `start()` resulta e `JoinHousehold` falha, agenda-se nova tentativa. Mas `_restart` sai logo, porque o estado não é `Disconnected` (`realtime/household_realtime.dart:314`). Fica ligado sem receber nada da casa.

**F11. A fila das tarefas não tem temporizador.** Esforço P. Só envia no arranque, ao voltar à app ou quando o SignalR volta a ligar (`main.dart:54–78`). A das compras tenta a cada 30 s.

**F12. Relógio adiantado esconde alterações dos outros.** Esforço P. O artigo novo leva a hora do telemóvel em `updatedAt`, e `_upsert` ignora versões "mais antigas" (`shopping_items_view.dart:172`). Com o relógio adiantado, ignora as do servidor até essa hora passar ou a lista se reler.

**F13. URL `blob:` nunca libertado.** Esforço P. Cada PDF aberto na web deixa até 10 MB em memória: não há `revokeObjectURL` (`ui/pdf_view/pdf_view_web.dart:14`, `:34`). `inlinePdf` também cria o URL dentro do `build` (`pdf_preview_screen.dart:93`). Criar no `initState` e libertar no `dispose`.

**F14. Abrir uma imagem da Casa sem tratar erros.** Esforço P. `home_area_screen.dart:370` não tem `try`. Sem rede, o toque não faz nada.

**F15. Avisos do telemóvel com outro ecrã aberto.** Esforço P. `_openNotification` muda a secção por baixo da rota aberta (`home_screen.dart`). O sino fecha-a antes; o push não.

**F16. Editar uma despesa com alguém que já saiu altera as partes.** Esforço P. O editor só conhece os membros atuais (`expenses_view.dart:253`), por isso mudar a descrição redistribui a parte de quem saiu. A data também não se pode escolher, e `parseEuros` aceita no máximo 4 algarismos (`models.dart:2090`).

### P3

- Arrastar com rato funciona, mas só carregando sem largar (`ReorderableDelayedDragStartListener`), sem nada que o indique. Em desktop e web, pôr uma pega com arranque imediato.
- "Hoje" usa o dia do telemóvel, não o da casa, em Refeições, Despesas e Calendário.

## Suspeitas (por confirmar)

- **Fila limpa durante um envio:** `clear()` esvazia `_pending` enquanto `_flush` espera; o `removeAt(0)` seguinte falha, ou tira a alteração de outra sessão (compras `:330`, tarefas `:130`).
- **Arranque preso:** `SessionController.restore` só apanha `ApiException`. Se o armazenamento seguro falhar, `status` fica em `loading` para sempre.
- **`localStorage` cheio:** a cópia de respostas (até 300) partilha o espaço com a fila das compras. Se `_savePending` falhar, `sync()` não corre (`:376`).

## Arquitetura

- **`models.dart` (2574 linhas, 82 tipos) e `api_client.dart` (1011).** Dividir por área à medida que se mexe (`api/models/<área>.dart` e extensões de `ApiClient`). Os módulos novos já devem nascer assim. Esforço M, sem urgência.
- **Estado.** Cada ecrã repete carregar, erro, eventos, religação e `CoalescedReload`. Daí F7 e F8. Criar um `LiveLoader<T>` pequeno (número do pedido, eventos, religação, erro com dados antigos) e usá-lo nos ecrãs novos.

## Peso da web

Medido na compilação local de 4/11 (gzip):

| Ficheiro | Comprimido |
|---|---|
| `main.dart.wasm` | 1 375 972 B (limite do CI: 1 400 000) |
| `main.dart.js` (reserva) | 1 200 054 B (limite: 1 250 000) |
| `skwasm.wasm` (motor) | ~1,54 MB |
| Fontes de texto | ~185 KB |

1. **Restam 24 KB no orçamento wasm.** Os ecrãs novos podem partir o CI.
2. **As bibliotecas diferidas não aliviam o wasm.** A compilação tem 16 partes `.part.js`, mas um único `.wasm`: quem usa wasm descarrega tudo. Ver se esta versão do Flutter permite dividi-lo.
3. **O motor pesa mais do que o código.** Brotli e cache no alojamento são o ganho mais barato.
4. A medir: Firebase, SignalR, ditado e partilha. Reduzir a Nunito (127 KB) aos caracteres usados.

## Os dois ecrãs novos

### Pagamentos recorrentes

- **Navegação:** Compras já tem três separadores. Proponho uma secção "Dinheiro" com Pagamentos e Despesas, e um cartão "A pagar" no Hoje. A barra do telemóvel passa a seis entradas: juntar Recompensas a Tarefas, ou pôr uma delas em "Mais".
- **Ecrã:** total do mês; grupos por prazo (como `ChoreGroup`); cada linha com valor, dia e quem paga. "Pago" pode criar a despesa dividida.
- **Reaproveitar:** `SectionHeader`, `StateView`, `MemberAvatar`, `formatEuros`, o modelo `Recurrence` e o editor de despesas. Alargar o `parseEuros` e tornar público o `_DateField`.
- **Sem rede:** a leitura vem do `ResponseCache` (sem referências bancárias, ver F4). Marcar como pago pede fila com id do cliente e período, para não pagar duas vezes. Generalizar a `ChoreQueue`.
- **Tempo real:** `PaymentsChanged` com recarga junta, mais `reconnected`. Acrescentar o destino em `NotificationTarget.of`.

### "O meu calendário"

- **Navegação:** não é um ecrã novo. É um seletor "Meu | Casa" na `CalendarView`, lembrado por aparelho.
- **Reaproveitar:** `_filtered`, `WeekTimeGrid`, `_MonthGrid` e `showCalendarEventEditor`. O filtro de membros só existe a partir de 840 px, e eventos sem participantes aparecem sempre: em "Meu" é preciso decidir se contam.
- **Conteúdo:** os meus eventos e boleias, tarefas com prazo e pagamentos a meu cargo, em camadas.
- **Privados:** a privacidade é do servidor. Os outros recebem só "Ocupado", e as alterações vão pelo canal pessoal. O painel de cozinha não os mostra.
- **Permissões:** hoje quem só vê o calendário não cria nada. Um calendário individual exige criar os próprios eventos, logo um nível novo.
- **Sem rede e tempo real:** a `CalendarView` já os tem (só leitura).

## Ordem sugerida

1. F1 a F8 (2 a 4 dias).
2. `LiveLoader`, F10, F11 e a decisão sobre o wasm, antes dos ecrãs novos.
3. "Meu | Casa" e depois Pagamentos, quando a API estiver definida.
