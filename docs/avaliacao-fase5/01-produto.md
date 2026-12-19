# 01 — Produto

Versão `6fc194d`. Só leitura do código; a app não foi usada com pessoas. Fontes da web no fim.

## Achados no que já existe (verificados no código)

| # | Achado | Grav. | Esf. |
|---|---|---|---|
| 1 | **O IUC fica errado em janeiro.** `NextIuc` (`Home.cs:120`) usa sempre o mês da matrícula (aviso em `ReminderService.cs:375`). Em 2027 paga-se até ao fim de outubro (total até 100 €) ou em julho e outubro (100 a 500 €); em 2028, a partir de abril. Conta o total do contribuinte, não cada carro [1]. **Corrigido depois, com o diploma: em 2027 o limite é 500 €, não 100 € (ver 08).** | P1 | P |
| 2 | **O último aviso dos seguros chega tarde.** Avisa a 60 e 30 dias (`ReminderService.cs:397`), mas a maioria denuncia-se com pelo menos 30 [2]. | P1 | P |
| 3 | **No telemóvel não há filtro de pessoas**: só a partir de 840 px (`calendar_view.dart:343`), e não fica guardado (linha 150). | P1 | P |
| 4 | **Todos os eventos são de todos**: na lista (`CalendarEndpoints.cs:137`), no endereço subscrito (`CalendarFeedEndpoints.cs:120`) e na sincronização (`CalendarSyncService.cs:196`). | P1 | G |
| 5 | **Despesas escondidas**: 3.º separador das Compras (`home_screen.dart:336`), fora do Hoje. | P2 | M |
| 6 | **Casa escondida** no menu ⋮ (`home_screen.dart:449`), com seguros, carro e documentos. | P2 | P |

## 1. Subscrições e pagamentos

O Kubico sabe quem pagou, mas não o que vai sair. Para largar a folha de cálculo e os alertas do banco, tem de responder a quatro perguntas: o que sai esta semana e quem trata; já está pago; quanto custa a casa por mês; até quando posso cancelar.

**Particularidades portuguesas**

- **Débito direto**: não se paga, confere-se. Há reembolso até 8 semanas [3]. Pede o estado "deve ter saído".
- **Referência Multibanco**: pode mudar a cada fatura, por isso pertence à ocorrência.
- **MB WAY**: parar um Pagamento Autorizado não termina o contrato [4].
- **Telecomunicações**: fidelizações de 6, 12 ou 24 meses, com encargos para sair antes [5]. Guardar a data, não calcular a multa.
- **Renda**: sem outro acordo, vence no 1.º dia útil do mês anterior [6].

Nas apps comparáveis repetem-se o registo à mão, o aviso configurável e o aviso antes do fim da experiência grátis [7].

### Histórias e critérios

**P1. Registar a luz em 30 segundos.**
- Obrigatórios: nome, valor (certo ou estimado), próxima data e repetição.
- Semanal, de 1, 2, 3 ou 6 em 6 meses, ou anual; dia fixo, último dia ou 1.º dia útil. O dia 31 volta a 31 depois de fevereiro.

**P2. Ver os próximos 30 dias.**
- Em atraso, esta semana, depois; com valor, forma e responsável.
- O total separa certos de estimados. O Hoje mostra só 7 dias e atrasos.

**P3. Ser avisado a tempo.**
- Por omissão, 3 dias antes e no dia; nos débitos diretos, só 3 dias antes.
- Vai ao responsável, nunca em duplicado, e para quando está pago.
- O aviso no telemóvel não mostra valor nem referência.

**P4. Dar como pago com um toque.**
- Pode mudar-se o valor, a data e quem pagou.
- Se for dividido, cria uma só despesa, mesmo com dois toques ao mesmo tempo. Desfazer retira os dois.
- Automáticos: "deve ter saído", com "Confirmar" (um ou todos) e "Não saiu".

**P5. Pagar por referência.**
- Copiar entidade, referência e valor. A referência antiga sai no período seguinte.
- O Kubico não paga nem abre ligações de pagamento.

**P6. Não renovar sem querer.**
- Guarda o fim do contrato e os dias de aviso prévio; mostra "decide até 14/03".
- Avisa 30 e 7 dias antes **dessa** data, e 3 dias antes de acabar uma experiência grátis.
- Cancelar para os avisos e guarda o histórico.

**P7. Saber quanto custa.**
- Total por mês e por ano, por tipo, com os anuais divididos por 12.
- Se o valor subir, mostra a diferença.

**P8. Esconder o que é só meu.**
- "Da casa" ou "só meu". O "só meu" não aparece a ninguém, nem ao administrador, ao histórico ou aos totais dos outros.
- Crianças não veem nada. Convidados só veem o que dividem: hoje têm "usar" nas Despesas (`ModulePermissions.cs:52`) e herdariam a renda e os créditos.

### Âmbito

| MVP | Mais tarde |
|---|---|
| P1 a P8, à mão, com modelos (luz, água, renda, telecomunicações, streaming, ginásio, seguro) | Ler faturas com o assistente |
| Vencimentos no calendário, para quem os pode ver | Importar extrato em CSV |
| Ligação ao documento da Casa | Orçamentos, gráficos, ligação ao banco |

Despesa (passado), pagamento (compromisso) e mesada ficam separados na base e juntam-se no ecrã.

## 2. "O calendário individual de cada um"

São três necessidades: **ver o meu dia** sem ruído, **guardar o que é só meu**, e **a casa saber que estou ocupado** sem saber porquê. Não é um segundo calendário: é o mesmo, com vistas e visibilidade. O bloco "ocupado" já é conhecido do Google [8].

### Histórias e critérios

**C1. Abrir e ver o meu dia.**
- "Eu · Casa · Pessoa" em todos os ecrãs; a escolha fica guardada.
- "Eu" junta onde participo, as minhas boleias, os eventos sem participantes e os meus privados. O Hoje põe primeiro o que é meu.

**C2. Marcar uma consulta sem explicar.**
- "A casa vê" (por omissão), "Só que estou ocupado" ou "Só eu".
- "Ocupado" mostra horas e pessoa, nunca título, local ou notas. O administrador vê o mesmo que os outros.
- O servidor aplica-o em todas as saídas: lista, tempo real, endereço subscrito, sincronização, avisos, histórico e painel de cozinha.
- Um privado só tem o próprio. Os eventos atuais ficam como estão.

**C3. Conflitos sem denunciar.**
- "Ocupado" conta e diz só "a Ana está ocupada". Um "Só eu" avisa apenas o dono.

**C4. Levar só o meu para o telemóvel.**
- Na subscrição e na sincronização: "só o meu" ou "a casa toda". As ligações atuais ficam com a casa toda, sem os privados dos outros.

**C5. Ver a semana da Rita.**
- Um toque na pessoa mostra a semana dela e quem a leva. As crianças veem o seu e não têm privados.

### Âmbito

**MVP**: C1 a C5. C1 sai primeiro: é barato e útil logo. C2 só sai com todas as saídas cobertas; um privado que escape é P0.

**Mais tarde**: ler a ocupação da agenda pessoal do Google ou Outlook (hoje só se lê o calendário que o Kubico lá cria, e a pessoa tem de escrever tudo outra vez); hora livre para todos; adolescentes a criar eventos.

## 3. A mais, duplicado ou escondido

**Navegação proposta**, com cinco destinos:

| Destino | Conteúdo |
|---|---|
| Hoje | O meu dia, pagamentos da semana, recados |
| Calendário | Eu, Casa, Pessoa |
| Tarefas | Tarefas e Recompensas |
| Compras | Listas e Refeições |
| Dinheiro | Pagamentos, Despesas, Contratos |

- **Casa** passa a ícone visível no topo.
- **Crianças** mantêm Recompensas como destino próprio; não têm Dinheiro.
- "Dinheiro" e não "Contas", que se confunde com "A minha conta".

**Duplicações a evitar**

- *Seguro*: documento e pagamento ligam-se, e só o pagamento avisa da renovação.
- *IUC*: o carro sugere o pagamento; aceite, substitui o aviso da Casa.
- *Vencimentos*: mostram-se no calendário, não se copiam para eventos nem tarefas.

**A mais, por agora** (opinião, sem dados de uso): casa inteligente e painel de cozinha servem poucas casas. Passar para "Definições da casa", sem apagar.

## 4. Decisões do dono

| # | Decisão | Recomendação |
|---|---|---|
| E1 | O administrador vê os privados dos outros adultos? | **Não.** Senão ninguém os usa. |
| E2 | Um débito automático dá-se como pago sozinho? | **Não.** "Deve ter saído", com confirmação em grupo. |
| E3 | Recompensas dentro das Tarefas, para dar lugar ao Dinheiro? | **Sim**, para adultos. |
| E4 | Ligar ao banco? | **Não agora.** |

**Como saber se resultou**: 3 a 5 famílias, dois meses. Metas propostas: 8 pagamentos por casa, 80 % tratados a tempo, uma renovação decidida dentro do prazo, e "ainda abres a folha de cálculo?".

## Fontes

1. [DECO, IUC (04/08/2026)](https://www.deco.proteste.pt/dinheiro/impostos/noticias/pagamento-iuc). Outras notícias divergem nos limites.
2. [Todos Contam, contrato de seguro](https://www.todoscontam.pt/sites/default/files/2021-07/brochura_informativa_-_contrato_de_seguro.pdf)
3. [ActivoBank, débitos diretos](https://www.activobank.pt/pt/contas/Documents/simples/Debitos_Diretos.pdf)
4. [4gnews, MB WAY (06/10/2026)](https://4gnews.pt/o-mb-way-tem-uma-forma-genial-e-gratuita-de-gerir-ou-cancelar-subscricoes/)
5. [DGC, Lei das Comunicações Eletrónicas](https://www.cascais.pt/sites/default/files/anexos/gerais/new/dgc_destaques_da_nova_lei_das_comunicacoes_eletronicas.pdf)
6. Código Civil, art. 1075.º, n.º 2, por [acórdão](https://vlex.pt/vid/acordao-n-2731-06-1044260606) visto só no resumo da pesquisa; confirmar.
7. Resumos de lojas de apps ([exemplo](https://apps.apple.com/app/id1259029889)); indício, não estudo.
8. [Google Calendar, visibilidade](https://support.google.com/calendar/answer/34580?hl=en-GB)
