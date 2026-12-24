# Avaliação da fase 5 — resumo e plano

Versão `6fc194d`, 19/12/2026. Junta os relatórios 01 a 07. Os achados marcados com ✔ foram confirmados no código uma segunda vez, fora do relatório que os encontrou.

## Estado

- **5A feito** (A1 a A5), mais o B9 do relatório 02: dois avisos da Casa no mesmo dia já não se engolem.
- **5B feito** (A6 a A13, A26, B7 e B8). A versão do Flutter no CI ficou fixa: a mais recente trouxe avisos novos que o punham vermelho sem o código mudar.
- **5C feito** (A14 a A18, A20 a A25 e A27, com a peça comum `LiveLoader`). Ao repetir um pedido de criar, o servidor reconhece o id e não duplica; concluir uma tarefa no Hoje ou nas Tarefas passou a ter "Desfazer".
- 5D feito (navegação nova, "Eu · Casa · Pessoa" e o Hoje de cada um; E1 decidido: sim).
- 5E feito (pagamentos e subscrições, com avisos, Hoje, calendário e exportação). Enquanto o dono não decidir, vale a proposta do E3 (o E2 está decidido): nem o administrador vê os pagamentos só de uma pessoa, e os convidados só veem os que dividem ou de que tratam. Os pagamentos ainda não aparecem na grelha da Semana (fica no 5G) e não há pausa: salta-se uma vez ou termina-se.
- Tamanho da web: `main.dart.wasm` com 1 417 221 bytes comprimidos; o limite do CI subiu de 1 400 000 para 1 450 000 (o do JavaScript não mudou). Não há bibliotecas a mais, e reduzir a Nunito só compensa (62 KB) sem o cirílico, que faz falta nos nomes: ficou como está.
- 5F feito (eventos privados): "Quem vê?" no editor (toda a casa; os outros veem «Ocupado»; só eu), a escolha por conta ligada e no endereço subscrito, e testes que procuram um texto secreto em cada saída do servidor, com a sessão de cada pessoa (o administrador incluído). Esses testes encontraram uma fuga que a revisão não tinha: a exportação da conta levava o histórico com o título de um evento que outra pessoa tornara privado. Um evento privado fica só na casa onde foi criado.
- Tamanho da web depois do 5F: `main.dart.js` com 1 237 058 bytes comprimidos e `main.dart.wasm` com 1 421 573.
- 5G feito (lembretes por pessoa, as crianças marcam as suas coisas, tarefas, pagamentos e ausências no calendário, tempo livre comum). Os eventos privados dos outros não contam no tempo livre, e a app avisa disso. Web: `main.dart.js` com 1 235 226 bytes comprimidos e `main.dart.wasm` com 1 426 504.
- 5H por fazer (espera o D3).

## Veredicto

A base é sólida: 398 testes do backend passam em SQLite e em PostgreSQL, 201 da app passam, o isolamento entre casas está certo nos endpoints revistos e não há segredos no repositório.

Três coisas impedem de lhe confiar já as contas da família:

1. **Privacidade**: os documentos de quem sai ficam na casa, e não existe evento privado.
2. **Fiabilidade**: um aviso perde-se se o servidor estiver parado 10 minutos à hora certa.
3. **Arrumação**: Despesas, Casa e Assistente estão escondidos, e faltava-lhes lugar antes de entrarem pagamentos.

As duas capacidades pedidas são mesmo novas. O que existe ajuda (despesas, avisos, motor do calendário), mas não as cobre.

## O que está mal hoje

### P0

| Id | Problema | Origem | Esf. |
|---|---|---|---|
| A1 ✔ | Quem sai da casa ou apaga a conta deixa no cofre o número e a digitalização dos seus documentos. O mesmo com um perfil de criança retirado. | B2, S1 | P |

### P1 com data ou que bloqueia

| Id | Problema | Origem | Esf. |
|---|---|---|---|
| A2 ✔ | O próximo CI falha: `Microsoft.Bcl.Cryptography` 10.0.2 tem um aviso de segurança alto e o `-warnaserror` transforma-o em erro. | QO-01, S7 | P |
| A3 ✔ | O IUC fica errado a 1 de janeiro de 2027 (ver "IUC"). | B3 | P |
| A4 | Há testes que dependem do dia: 1 falha ao domingo, outro falha para sempre a partir de 2/2/2027. | QO-02 | P |
| A5 ✔ | Depois de uma paragem de mais de 14 dias, a primeira cópia de segurança nova apaga as antigas. Uma falha só se repete 24 h depois. | QO-04 | P |

### P1 de dados e privacidade

| Id | Problema | Origem | Esf. |
|---|---|---|---|
| A6 ✔ | Lembretes: janela de 10 minutos, e uma falha num tipo cala os seguintes. | B5, B6, QO-03 | M |
| A7 ✔ | Quem sai deixa saldos que não se conseguem acertar (400 sempre). | B1 | M |
| A8 ✔ | Quem sai deixa os seus eventos sem participantes: lembretes e resumos passam a ir a todos. | C3 | P |
| A9 ✔ | Apagar um evento no Google, Outlook ou iCloud apaga-o para toda a casa, sem histórico nem desfazer. | C2 | P |
| A10 ✔ | O que se põe no calendário ligado vai para a casa toda, mesmo que lá esteja "privado", e o ecrã não avisa. | C1 | P (aviso), M (política) |
| A11 ✔ | O número dos documentos, cifrado no servidor, fica em claro na cópia do aparelho. | S8, F4 | P |
| A12 | Quando a sessão acaba noutro aparelho, os ecrãs abertos por cima do inicial ficam visíveis. | F3 | P |
| A13 ✔ | A exportação dos dados pessoais não inclui ficheiros do cofre, acertos nem partes em despesas de outros. | S9, B11 | P |

### P1 do assistente e da casa inteligente

| Id | Problema | Origem | Esf. |
|---|---|---|---|
| A14 ✔ | A app desiste aos 20 s e o servidor espera até 90 s pelo Claude: talões lentos dão "sem ligação". | F1 | P |
| A15 ✔ | O limite diário contorna-se: uma resposta cortada por tamanho é paga e devolvida. Não há teto global. | S5 | P |
| A16 | "Nunca levam dados das crianças" não é verdade quando a pessoa envia um PDF da escola. | S6 | P |
| A17 | Repetir depois de uma falha pode duplicar um evento ou uma despesa, e o erro fica a vermelho. | F2, B10 | P |
| A18 ✔ | Casa inteligente: um Home Assistant lento atrasa todas as casas. | S4 | P |
| A19 | Casa inteligente: o endereço só é validado ao ligar, e num servidor alojado dá acesso à rede dele. **Obrigatório antes do alojamento.** | S3 | M |

### P1 da interface

| Id | Problema | Origem | Esf. |
|---|---|---|---|
| A20 | O leitor de ecrã lê só "19" em cada dia do mês. | U1 | P |
| A21 | Com letra a 200 %, nomes, valores e datas partem-se a meio. | U2, U3 | M |
| A22 | O círculo das tarefas no Hoje parece marcar, mas não marca. | U4 | P |
| A23 | Não há como juntar um PDF na Casa (só imagens), logo o visualizador não tem o que mostrar. | F5 | P |
| A24 ✔ | Na app não se apagam despesas, acertos, documentos nem contactos, e tirar um equipamento apaga as faturas sem perguntar. | F6 | P |
| A25 | Casa, Refeições e Despesas não recarregam quando a ligação volta; uma semana de refeições que falha parece vazia. | F7, F8 | P |
| A26 ✔ | Duas manutenções com o mesmo nome fazem todas as edições seguintes desse equipamento darem erro 500. | B4 | P |
| A27 | O último aviso dos seguros sai a 30 dias, o prazo mínimo habitual para denunciar. | 01 | P |

Os P2 e P3 estão nos relatórios e entram nos blocos onde se mexe no mesmo código.

### IUC (confirmado no texto oficial)

[Decreto-Lei 161/2026](https://diariodarepublica.pt/dr/detalhe/decreto-lei/161-2026-1154275218), em vigor com efeitos a 1 de janeiro de 2027. Os escalões contam o total da pessoa, não cada carro.

| Total da pessoa | 2027 (art. 6.º) | Desde 2028 (art. 17.º) |
|---|---|---|
| até 100 € | outubro | abril |
| mais de 100 € até 500 € | outubro | abril e outubro |
| mais de 500 € | julho e outubro (ou tudo em julho) | abril, julho e outubro (ou tudo em abril) |

Falhar uma prestação vence as restantes. No ano da matrícula, paga-se nos 30 dias a seguir ao prazo do registo. Corrige o relatório 01, que citava a DECO com outros limites para 2027.

## O que se vai construir

### Pagamentos e subscrições

- Registo à mão, com modelos (luz, água, renda, internet, streaming, ginásio, seguro). O Kubico lembra; não paga e não se liga ao banco.
- Um resumo responde a três perguntas: o que está em atraso, o que vence esta semana, quanto custa por mês.
- "Pago" num toque, sem duplicar; se for dividido, cria uma só despesa.
- Débito direto fica "deve ter saído", a confirmar.
- "Decide até 14/03": calculado com o fim do contrato e o aviso prévio. É o que mais o distingue dos alertas do banco.
- Da casa ou "só meu". Crianças não veem nada.
- Recusa IBAN, cartões e credenciais. Os avisos no telemóvel não mostram valores.

Técnica: tabelas `RecurringPayment` e `PaymentOccurrence`, dentro da área Despesas, com índice único por pagamento e vencimento. A repetição do calendário não serve, porque salta os meses sem dia 31.

### Calendário de cada um

- Um só calendário, com vistas **Eu · Casa · Pessoa**.
- "Eu" junta os meus eventos e boleias, as minhas tarefas com prazo e os pagamentos que trato.
- No editor, "Quem vê?": **A casa**, **Só que estou ocupado** ou **Só eu**.
- Há 26 sítios a tratar para um evento privado não aparecer a outros (relatório 03). O botão só aparece depois de todos fechados e testados. Um cadeado que não protege é pior do que nenhum.

### Navegação

Hoje · Calendário · Tarefas (com Recompensas) · Compras (com Refeições) · **Dinheiro** (Pagamentos e Despesas). A Casa passa a ícone no topo, o menu ⋮ dá lugar ao meu avatar, e o Assistente entra no botão ＋. As crianças mantêm Recompensas na barra e não têm Dinheiro.

## Plano

| Bloco | O quê | Esf. | Depende de |
|---|---|---|---|
| **5A. Urgente** | A1 a A5. Antes de 1 de janeiro. | M | — |
| **5B. Confiança** | A6 a A13 e A26; transações nos artigos recorrentes e na casa inteligente (B7, B8) | M | — |
| **5C. Assistente, Casa e interface** | A14 a A18, A20 a A25 e A27; peça comum de carregamento (`LiveLoader`) | M | — |
| **5D. Navegação e "o meu dia"** | Navegação nova; vista Eu · Casa · Pessoa e Hoje pessoal, com os dados atuais | M | E1 |
| **5E. Pagamentos** | Entidades, plano de datas, pagar e desfazer, ligação às despesas; depois avisos, Hoje, calendário e exportação | G | 5A, 5B, 5D |
| **5F. Eventos privados** | Servidor e 26 sítios sem botão; testes de fuga; só depois "Quem vê?" e a escolha por calendário ligado | G | 5B, E2 |
| **5G. Completar o calendário** | Lembretes por pessoa, crianças criam os seus eventos, pagamentos e tarefas na agenda, tempo livre comum | M | 5E, 5F |
| **5H. Antes de alojar** | A19, cópias fora do servidor, alertas quando algo pára, testes ponta a ponta | M | D3 |

**5H (parcial):** feitos o A19 (cada ligação ao Home Assistant confirma o endereço no momento; rede local só com `SmartHome:AllowPrivateNetworks`), os alertas (`/health/workers` dá 503 quando um trabalho de fundo pára, com `LogCritical`) e os testes ponta a ponta (job "Ponta a ponta" no CI com PostgreSQL e a app web aberta num Chromium). Falta: as cópias fora do servidor e o vigilante de fora que avisa o dono, que esperam o alojamento (D3).

**Regra dos pagamentos**: não entram antes de 5B. Sem avisos que recuperam atrasos, o Kubico falharia a conta que prometeu lembrar.

**Limite de tamanho da web**: restam cerca de 24 KB até ao limite do CI (1 400 000 bytes), e o WebAssembly não se divide como o JavaScript. Os ecrãs novos vão passá-lo. Proposta: cortar primeiro o que for possível (fontes, bibliotecas) e subir o limite com o número medido.

## Onde os relatórios divergem

| Tema | Posições | Proposta |
|---|---|---|
| Pagamento novo | Segurança: "só eu" por omissão. Produto e UX: "Casa". | **Casa**, com "Só eu" logo no formulário. É uma app de família. |
| Referência Multibanco | Produto: no MVP. Segurança: só se indispensável. | No MVP, cifrada, fora de avisos e histórico, apagada depois de pagar. |
| Documentos do cofre | Hoje qualquer adulto lê todos (intencional). Segurança: só o dono. | Decisão do dono (E4). |

## Decisões do dono

| # | Pergunta | Proposta |
|---|---|---|
| E1 | Recompensas passam para dentro das Tarefas, nos adultos, para dar lugar a "Dinheiro"? | **Decidido: sim** (feito no 5D) |
| E2 | O administrador vê os eventos e pagamentos privados dos outros adultos? | **Decidido: não** (feito no 5E e no 5F). Quem gere vê sempre os das crianças, e a app diz-lho. |
| E3 | Os convidados veem os pagamentos da casa? | Não; só o que dividem. |
| E4 | Os documentos do cofre passam a ser só do dono, com partilha por escolha? | Sim |

O resto segue as propostas dos relatórios, salvo indicação: o calendário abre em "Eu", os valores aparecem no Hoje com opção de esconder, um débito automático não se dá como pago sozinho, e os eventos de contas ligadas de novo entram como "Ocupado".

## O que não se verificou

- Leitor de ecrã real, Android, iOS e uso por pessoas de fora.
- Se a falha do `Microsoft.Bcl.Cryptography` é explorável no Kubico.
- Pacotes Dart sem auditoria de segurança.
- Claude e Home Assistant reais.
