# Avaliação da fase 5 — contexto comum

Versão avaliada: `6fc194d` (ramo `mvp-continuacao`), em 19/12/2026. O `CLAUDE.md` na raiz descreve a arquitetura e as convenções.

## O que o dono pediu (palavras dele)

> Quero que esta aplicação sirva também para ir controlando subscrições e pagamentos que têm de ser pagos frequentemente e tem de organizar o calendário individual de cada um.

Daqui saem duas capacidades novas, que são o centro desta avaliação:

1. **Subscrições e pagamentos frequentes**: streaming, ginásio, telecomunicações, água, luz, renda, seguros, condomínio, créditos, propinas. Hoje existem `Expenses` (despesas já feitas e divididas), `RecurringItem` (só artigos de compras), `Allowance` (mesada) e o IUC em `Home`. Não há pagamento com vencimento e repetição.
2. **Calendário individual de cada um**: hoje há um só calendário por casa, com participantes e filtro de membros. Não há eventos privados nem uma vista "o meu calendário".

## O que já se sabe (não repetir como achado)

- À espera de decisões do dono: fornecedor de email, alojamento, conta Apple (bloco 4K, 3B e 3C).
- Android por compilar e testar, por escolha do dono.
- Assistente por testar com o Claude real (falta a chave) e casa inteligente por testar com um Home Assistant real.
- Uma só instância da API (P18).
- A web está em ~1,2 MB comprimida; a meta do plano era 800 KB.

## Regras dos relatórios

- Só leitura do código: não mudar ficheiros além do próprio relatório, não fazer commits, não mudar de ramo.
- Cada achado traz prova: `ficheiro:linha` e o que acontece em concreto. Separar o que foi **verificado** do que é **suspeita**.
- Gravidade: **P0** (perde dados, expõe dados ou bloqueia), **P1** (errado ou muito incómodo), **P2** (melhoria), **P3** (pormenor). Esforço: P (até meio dia), M (1–3 dias), G (mais).
- Poucos achados bons valem mais do que muitos fracos. Não inflacionar.
- Português de Portugal, frases curtas. No máximo 1500 palavras.
