# 05 — UX e design

Versão `6fc194d`. **Usei a app** no browser (compilação web de 04/11), com uma casa de teste na API local: 2 adultos e 1 criança. Vi-a a 390×844 e a 1280×800, com letra a 100 % e a 200 %, e li a árvore de acessibilidade do Calendário e do Hoje.
**[app]** = visto a correr; **[código]** = só lido. Não testei com um leitor de ecrã real, com pessoas, nem em Android ou iOS. Caminhos em `app/lib/src/ui/`.

## Veredicto

A base visual é boa: marca calma, componentes consistentes, entrada das crianças simples. O problema é de **arquitetura**. A app cresceu para sete áreas e três ficaram sem lugar próprio. O Hoje mostra a casa, mas não diz o que é comigo. Pagamentos e calendário pessoal agravam as duas coisas se entrarem sem arrumar a navegação primeiro.

## Achados

| # | O que acontece | Grav. | Esf. |
|---|---|---|---|
| U1 | **O mês é mudo para o leitor de ecrã.** [app] Cada dia é um botão que diz só "19": sem mês, sem eventos, sem feriado e sem indicar o dia escolhido. Os eventos são pontos de cor (`calendar_view.dart:638`). A Semana já diz a data completa, mas não quem participa (`calendar_week_grid.dart:516`). | P1 | P |
| U2 | **A 200 %, o dinheiro fica ilegível.** [app] Nos Saldos, "João Teste" parte-se em "Joã / o / Te / ste": o valor à direita não cede espaço (`expenses_view.dart:164`). "Despesas" e "Refeições" saem cortadas nos separadores. | P1 | P |
| U3 | **A 200 %, as datas partem-se.** [app] "17: / 00" no Hoje (`today_view.dart:215`, largura fixa de 52), "19/12/2 / 026" no editor (`calendar_event_editor.dart:458`), "Dezembr / o de 2026" e "Seman / a" no Calendário; "Recompens / as" na barra de baixo. O título "Agenda de hoje" corta-se numa linha (`design/components.dart:184`). Contraria a regra do projeto. | P1 | M |
| U4 | **O círculo do Hoje parece uma caixa de marcar, mas não marca.** [app+código] Abre a área Tarefas, sem ir à tarefa (`today_view.dart:270`). É a ação mais frequente da casa, no ecrã inicial. | P1 | P |
| U5 | **O Hoje não distingue o que é meu.** [app] O adulto vê a agenda e as tarefas de todos sob "Tarefas de hoje". "1 tarefa em atraso" não diz qual, nem a linha dela o assinala (`:262`). | P1 | M |
| U6 | **Áreas escondidas.** [app] Despesas é o 3.º separador das Compras. A casa e o Assistente estão no ⋮, entre "Modo painel de cozinha" e "Dispositivos": dez entradas que misturam uso diário, conta e saída. | P1 | M |
| U7 | **Quem só vê o calendário não abre um evento.** [código] Sem gerir, o toque não faz nada (`calendar_view.dart:575`), e as notas ("levar a touca") só existem no editor. Afeta crianças e convidados. | P2 | P |
| U8 | **Despesas sem período nem data.** [código] Não há total do mês, a data não se escolhe (`expenses_view.dart:252`) e só abre a despesa quem a pode mudar. | P2 | P |
| U9 | **Gestos: boa dica, mas só nas duas áreas.** [código] Compras e Tarefas explicam o deslizar. O arrastar para ordenar não é explicado, nem a Ajuda fala de gestos. | P2 | P |
| U10 | **Entrada da acessibilidade em inglês, na web.** [app] O leitor de ecrã encontra primeiro "Enable accessibility". É texto do Flutter. | P2 | P |
| U11 | **Pequenas incoerências.** [app] Em A casa, "Novo…" está no topo e coral; noutros ecrãs é um botão flutuante azul. O cartão Recados fica 4 px desalinhado. [código] Tarefas, histórico e mesada mostram a inicial em vez da foto ou do emoji (`chores_view.dart:516`). | P3 | P |

**Bem feito, a manter:** conflito escrito por extenso, duas colunas no ecrã largo, PIN grande, menu curto da criança, e textos curtos e diretos. "Sem eventos." no Calendário podia oferecer "Marcar".

Já descritos noutros relatórios, e confirmo: não há filtro de pessoas no telemóvel (03-C5) e não se apagam despesas (04-F6).

## Proposta 1 — Navegação final

Adulto, no telemóvel (barra lateral a partir de 840 px):

```
┌──────────────────────────────────────┐
│ Casa dos Pinheiros ▾     [casa] 🔔 (M)│
│                                      │
│               (ecrã)         [＋]    │
│                                      │
├──────┬──────────┬───────┬───────┬────┤
│ Hoje │Calendário│Tarefas│Compras│Dinheiro
└──────┴──────────┴───────┴───────┴────┘
```

| Lugar | Conteúdo |
|---|---|
| Hoje | O meu dia, a vencer, recados, pedidos por aprovar |
| Calendário | Eu, Casa, Pessoa |
| Tarefas | Tarefas · Recompensas e mesada |
| Compras | Listas · Refeições |
| Dinheiro | Pagamentos · Despesas |
| Ícone da casa | Recados, equipamentos, documentos, contactos, membros, histórico, casa inteligente, painel de cozinha |
| O meu avatar | Conta, aparência, avisos, dispositivos, ajuda, sair |
| ＋ no Hoje | Evento, tarefa, artigo, pagamento, despesa, e **"Escrever ou fotografar"** (o Assistente) |

- **O ⋮ desaparece.** Tudo passa a ter um de dois donos: a casa ou eu.
- **O Assistente é uma forma de juntar coisas**, não um destino.
- **"Dinheiro"**, não "Contas" (confunde-se com a conta) nem "Pagamentos" (exclui as despesas).
- **Criança:** Hoje, Calendário, Tarefas, Compras, Recompensas. Sem Dinheiro.
- **Convidado:** Dinheiro só com o que divide.

*Custo:* os adultos perdem um toque para as Recompensas. Os pedidos por aprovar no Hoje compensam.

## Proposta 2 — Pagamentos recorrentes

Uma frase responde às três perguntas, sem gráficos:

```
Dinheiro            [Pagamentos | Despesas]
┌──────────────────────────────────────┐
│ ⚠ 1 em atraso · 32,90 €              │ ← só se houver
│ Esta semana       3 · ≈ 104,89 €     │
│ Por mês, em média     1 284 € ≈      │
│   Ver por tipo ›                     │
└──────────────────────────────────────┘
EM ATRASO
 ⚠ Água                       32,90 €
   Venceu há 2 dias · trata a Marta
   [Marcar como pago]
ESTA SEMANA
 ○ Luz                      ≈ 61,00 €
   Segunda, 21 · Multibanco · João
   [Copiar referência] [Pago]
 ↻ Streaming                  13,99 €
   Quarta, 23 · débito direto
 ○ Ginásio  🔒                29,90 €
   Sexta, 25 · só tu vês
DEPOIS
   Renda · 2 de janeiro      750,00 €
                        [＋ Novo pagamento]
```

**Regras**

- Três cores chegam: atraso em **aviso** (nunca vermelho), o resto neutro, pago em sucesso. Há sempre texto e ícone.
- **"≈" mais "estimado"** por extenso no detalhe e no leitor de ecrã. O total diz "inclui estimativas".
- O débito direto não tem "Pago". Depois do dia, mostra "Deve ter saído" e **"Confirmar"**.
- "Pago" responde logo, com **Desfazer**. Se for dividido, diz "Criada a despesa: 30,50 € cada".
- A 200 %, o valor passa para baixo do nome (corrige também o U2).
- Leitor de ecrã, uma frase: "Luz, cerca de 61 euros, vence segunda, 21, trata o João".
- A média mensal é o compromisso. O gasto real do mês fica no topo das Despesas, para não somar a renda duas vezes.

**Criar:** modelos primeiro (Luz, Água, Renda, Internet, Streaming, Ginásio, Seguro, Outro), depois quatro campos:

```
Luz
Valor     [ 61,00 € ]  ( ) sempre igual  (•) varia
Próxima   [ 21 dez ]   Repete [ Todos os meses ▾ ]
Quem trata [ João ▾ ]
Quem vê    (•) Casa   ( ) 🔒 Só eu
  Mais opções ›  forma, referência, dividir, contrato, aviso
```

**No Hoje**, só se houver algo em 7 dias ou em atraso: no máximo três linhas e "Ver". Não mostra "0 €". No painel de cozinha **não aparecem** valores.

**Vazio:** "O que se paga todos os meses? Começa por um." com os modelos como botões.

## Proposta 3 — Eu, Casa, Pessoa

```
[ Eu | Casa | Pessoa ▾ ]     Mês ▾   Hoje
‹        Dezembro de 2026        ›
 seg  ter  qua  qui  sex  sáb  dom
  21   22   23   24   25   26   27
  ●●    ●    ●              ●
SEGUNDA, 21
 10:00  Dentista  🔒 só tu vês
 18:00  Natação da Rita · vais buscar
 DINHEIRO  Luz, ≈ 61 € · trata tu
 TAREFA    Levar o lixo
```

- **Eu** é o habitual dos adultos e das crianças; a escolha fica guardada no aparelho. O painel de cozinha usa sempre **Casa**.
- **Pessoa** abre a lista com avatar e nome. Escolhida, o botão diz "Rita" e o título "Calendário da Rita".
- Dia, Semana e Mês passam a menu no telemóvel: dois grupos de três botões não cabem a 200 %.
- No ecrã largo, o mesmo seletor, e em **Casa** os chips atuais para comparar pessoas.
- Em **Eu**, uma linha que se pode desligar: "Mostrar o que é da casa toda".
- Sem eventos: "Nada marcado para ti. **Ver a casa**", para ninguém pensar que os dados desapareceram.

**O Hoje** segue a mesma ordem: "O meu dia" (agenda, tarefas que se marcam ali, pagamentos que trato), e depois "O resto da casa", recolhido. A criança vê também "O João vai buscar-te".

## Proposta 4 — Marcar como privado

Logo a seguir às datas, sem escondê-lo em "mais opções":

```
Quem vê?
 (•) 👪 A casa
 ( ) ◐  Só que estou ocupado
 ( ) 🔒 Só eu

 Os outros veem:
 ┌───────────────────────────┐
 │ 10:00–11:00  Marta ocupada│
 └───────────────────────────┘
```

- A **pré-visualização** muda com a escolha. Em "Só eu", diz "Ninguém vê nada, nem o administrador".
- Com a escolha privada, "Quem participa" e as boleias escondem-se. Se já havia pessoas, pergunta antes: "A Rita deixa de ver este evento".
- O evento leva cadeado **e** texto: "só tu vês" ou "os outros veem ocupada".
- Para os outros, "Marta ocupada" é cinzento às riscas e não abre. Não diz "privado", que convida a perguntas.
- A criança não vê o seletor, e o ecrã dela diz "Os adultos da casa veem os teus eventos".
- O mesmo componente e cadeado servem nos pagamentos, mas só com "Casa" e "Só eu".
- **Não mostrar o botão antes de o servidor fechar todas as saídas** (03, fugas 1 a 26). Um cadeado que não protege é pior do que nenhum.

## Ordem

| Passo | O quê | Esf. |
|---|---|---|
| 1 | U1 a U4 e U7: correções que não dependem de nada | M |
| 2 | Navegação nova, com Despesas já em "Dinheiro" | M |
| 3 | "Eu, Casa, Pessoa" e "O meu dia" | M |
| 4 | Pagamentos | G |
| 5 | "Quem vê?", depois do servidor | M |

Cada ecrã novo leva teste a 360 px com letra a 200 % e teste das frases do leitor de ecrã.

**Testar com pessoas antes do passo 4**, com protótipo: uma criança, um adulto e um avô ou avó. Três tarefas: "o que pagas esta semana?", "mostra o dia da Rita", "marca uma consulta que ninguém veja".

## Decisões do dono

1. Recompensas dentro das Tarefas, para os adultos? Proposta: **sim**.
2. O Calendário abre em "Eu" ou "Casa"? Proposta: **Eu**, com a escolha lembrada.
3. Valores no Hoje? Proposta: **sim**, com opção de os esconder no aparelho.
