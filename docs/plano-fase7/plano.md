# Fase 7 — segurança e o que mais ajuda uma família (26/12/2026)

Análise pedida pelo dono: como melhorar a app ao máximo para as famílias e para quem as gere, e se está bem protegida.
Nada da parte 2 começa sem a sua escolha.

## 1. Segurança

Visto: dependências, segredos no histórico do Git, CI, contentores, entrada e sessões, recuperação, PIN, acessos por casa,
ficheiros, calendário subscrito, registos, app web e Android. Provado contra a API local em modo Production.

**Estava bem:** sem pacotes vulneráveis nem segredos no Git; sessões que se revogam; 2FA; PIN com bloqueio; códigos com limites
atómicos; dados de saúde (ficha), documentos e tokens cifrados; fotografias sem localização; Android sem cópias para a cloud.

**Corrigido agora:**

| Falha | Correção |
| --- | --- |
| Sem sessão, 4 pedidos com um email de 8 MB faziam a API guardar mais de 200 MB | 1 MB por pedido (os ficheiros têm o seu limite) e tamanhos máximos nos campos da entrada |
| `12345678` e `password` serviam | `PasswordRules`: comuns, seguidas, repetidas, o próprio nome ou email |
| Em IPv6, trocar de endereço contornava os limites | `ClientAddress`: conta-se a rede /64 |
| Uma conta podia fazer pedidos sem fim | 600 por minuto e por pessoa (`RateLimiting:TotalPerMinute`) |
| Saúde e referências de pagamento abriam até 15 min depois de terminar a sessão | pedem sessão ativa |
| Os títulos dos avisos ficavam nos registos sem o Firebase | já não ficam |
| A página web aceitava código de todo o jsdelivr | só o leitor de códigos, nessa versão |
| CI e contentor da API com permissões a mais | só leitura; sem privilégios |

O `HardeningTests` lê todos os endpoints do servidor: um novo que não peça sessão ou não confirme a casa falha sozinho.

**Por fazer:**

1. Decisões do dono: repositório público ou privado; ligar os alertas do Dependabot no GitHub.
2. Aviso de entrada num aparelho novo, e de palavra-passe ou 2FA mudadas na conta.
3. Bloqueio da app com impressão digital ou rosto (saúde, documentos e dinheiro).
4. Cifrar os nomes dos medicamentos na base, e não guardar a saúde e o dinheiro na cópia sem rede do navegador.
5. Antes de alojar: confirmar o email, consentimento de um adulto pelas crianças, avaliação de impacto (RGPD: há dados de saúde
   e de menores), cópias de segurança cifradas e fora do servidor, e um teste de intrusão por alguém de fora.

Em Portugal a criança consente sozinha a partir dos 13 anos (Lei 58/2019); há uma proposta para passar a 16.

## 2. O que mais ajuda

O que as fontes dizem: o que pesa é o trabalho invisível de planear e lembrar, e uma app que pede muito registo à mão só o
aumenta. Por isso a ordem dá prioridade a tirar trabalho a quem gere, e não a mais áreas.

| # | Ideia | Para quem | Tamanho | Depende de |
| --- | --- | --- | --- | --- |
| 1 | **Quem trata do quê** (feito a 26/12): cada assunto (escola, carro, comida, saúde…) tem um responsável por inteiro, com os avisos a irem para ele, e vê-se o equilíbrio | quem gere | médio | — |
| 2 | **Reunião da semana** (feito a 26/12): 5 minutos guiados ao domingo: o que ficou, a semana que vem, quem leva, refeições, contas | quem gere | médio | melhor com a 1 |
| 3 | **Fica com as crianças** (feito a 26/12): acesso para avós ou ama com fim marcado, e uma folha com contactos, alergias, medicamentos, rotinas e quem vai buscar | todos | médio | — |
| 4 | **Calendários de fora** (feito a 26/12): juntar o endereço do calendário da escola, do clube ou do trabalho, só para ver | todos | médio | — |
| 5 | **Procurar em tudo** (feito a 26/12): uma caixa para eventos, tarefas, contactos, documentos, receitas e despesas | todos | pequeno | — |
| 6 | **Escrever depressa** (feito a 26/12): "dentista Rita terça 15h" ou "tomate, cebola e arroz" percebidos sem IA | todos | pequeno | — |
| 7 | **Duas casas**: com quem estão as crianças em cada dia, trocas propostas e aceites, só o que é das crianças partilhado | pais separados | grande | desenho próprio |
| 8 | **Despensa e validades** (feito a 26/12): o que há em casa, o que acaba, refeições com o que está a passar do prazo | quem cozinha | médio | — |
| 9 | **Contadores** (feito a 26/12): leituras de água, luz e gás com lembrete da data e o gasto por mês | quem gere | pequeno | — |
| 10 | **Partilhar para o Kubico**: uma fotografia, um PDF ou um email da escola vira eventos e tarefas a confirmar | quem gere | médio | chave da API; email |

Ordem proposta: 5 e 6 (rápidas), 1 e 2 (as que mais distinguem o Kubico), 3, 4, e só depois 9, 8 e 7. A 10 quando houver
chave da API e fornecedor de email.

Fontes: [Mental load, mães 71 % e pais 45 %](https://www.bps.org.uk/research-digest/mothers-report-taking-brunt-household-mental-load),
[os limites das apps](https://thespinoff.co.nz/society/13-09-2026/can-you-actually-outsource-your-mental-load-i-desperately-tried-to),
[importar emails da escola](https://myskylight.com/lp/sidekick-magic-import-for-busy-families/),
[apps para pais separados](https://apps.apple.com/us/app/id497405393),
[consentimento das crianças](https://www.cgd.pt/Site/Saldo-Positivo/formacao-e-tecnologia/Pages/idade-minima-redes-sociais-portugal-criancas.aspx).
