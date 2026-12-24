# 06 — Segurança e privacidade

Versão `6fc194d`. Só análise de código, mais `dotnet list package --vulnerable`. Caminhos sem prefixo: `backend/src/Kubico.Api/`. Salvo indicação, tudo foi **verificado** no código, mas não reproduzido.

O isolamento entre casas está certo nos endpoints revistos e não encontrei segredos no repositório. Os problemas estão nos dados do cofre, nas chamadas de saída do servidor e no custo do assistente.

## Achados

**S1 — Documentos ficam na casa depois de a pessoa sair (P0, P).** `Households/MembershipService.cs:29-91` não toca em `HomeDocuments` nem `HomeFiles`, e `OwnerUserId` não tem chave estrangeira para a pessoa (`KubicoDbContext.cs:243-249`). Ao sair, ou ao apagar a conta (`Auth/AccountEndpoints.cs:609-625`), o número e a digitalização continuam visíveis a quem gere a Casa. O mesmo com um perfil de criança retirado.
*Correção:* apagar documentos e ficheiros do dono no `RemoveAsync`; limpar os órfãos; testar sair, ser tirado e apagar a conta.

**S2 — Qualquer adulto lê os documentos de todos (P1, M; decisão de produto).** Os adultos gerem tudo por omissão (`ModulePermissions.cs:49`) e quem gere vê números e ficheiros (`Home/HomeEndpoints.cs:163-184, 545-549`). É intencional (`HomeTests.cs:55`), mas numa casa partilhada cada colega lê o passaporte dos outros.
*Correção:* só para o dono, com partilha explícita; os das crianças, para quem as gere.

**S3 — SSRF pela casa inteligente (P1 num servidor alojado, M).**
- O endereço só é validado em `Connect` (`Home/SmartHomeEndpoints.cs:90`). `Entities` (176) e o worker (418) voltam a resolver o DNS sem validar: um nome que passe a apontar para `127.0.0.1` ou `169.254.x.x` já não é travado.
- As redes privadas são aceites de propósito (`HomeAssistantClient.cs:94`). Na cloud, são a rede do servidor. Qualquer pessoa registada cria uma casa, fica administradora e aponta para lá.
- Os erros distinguem os casos (linhas 35, 65, 71, 77), o que permite mapear máquinas e portas.
- Faltam bloquear `fd00:ec2::254`, NAT64 e `168.63.129.16`.

Atenua: só GET, caminho fixo no fim, sem redirecionamentos (`Program.cs:120`).
*Correção:* validar o IP no `ConnectCallback` e ligar a esse mesmo IP; redes privadas só por configuração, desligadas em Production; erro único; bloqueio também na rede de saída.

**S4 — Um Home Assistant lento para todas as casas (P1, P).** O worker corre em série (`SmartHomeEndpoints.cs:389`). Com `ResponseHeadersRead` (`HomeAssistantClient.cs:61`), os 10 s não cobrem a leitura do corpo (linha 44), que também não tem tamanho máximo.
*Correção:* prazo total por casa, máximo de 5 MB, poucas casas em paralelo.

**S5 — O limite de custo do assistente contorna-se (P1, P–M).** Qualquer exceção devolve o pedido do dia (`Assistant/AssistantEndpoints.cs:216-221`). Uma resposta que chegue aos 8000 tokens (`ClaudeAssistant.cs:70`) fica com o JSON cortado, falha e é devolvida, embora já paga. O limite é por casa, e criar casas não tem máximo (`HouseholdEndpoints.cs:126-168`). Não há teto global nem máximo de páginas.
*Correção:* não devolver depois de processado; tratar `max_tokens`; limite por pessoa, teto global e máximo de páginas.

**S6 — "Nunca levam dados das crianças" não é verdade (P1, P).** Diz-se em `app/lib/src/ui/assistant_screen.dart:310`. O código não junta membros, mas envia o ficheiro, a frase, os nomes das listas e até 300 artigos (`AssistantEndpoints.cs:197-214`): um PDF da escola leva nome e turma. Só o administrador vê o aviso, e a função nasce ligada (`Household.cs:40`). O servidor não tira os metadados das imagens.
*Correção:* aviso correto a todos antes do primeiro envio; desligado por omissão; tirar metadados; rever subcontratação, retenção e transferência para fora da UE.

*Injeção de instruções:* bem contida, sem ferramentas e com ações e permissões revalidadas no servidor. Resta que as propostas vêm todas marcadas (`assistant_screen.dart:99-101`); com ficheiro, deviam vir desmarcadas.

**S7 — Dependências (P1, P).** `Microsoft.Bcl.Cryptography` 10.0.2, via `JwtBearer` 10.0.13, tem o aviso alto [GHSA-jhxf-6qff-p2jg](https://github.com/advisories/GHSA-jhxf-6qff-p2jg): negação de serviço com JSON ou CBOR manipulado. Abrange o runtime 10.0.0 a 10.0.15; esta máquina tem 10.0.13. **Suspeita:** que o Kubico chegue à função afetada.
*Correção:* runtime 10.0.16, pacotes e imagem Docker novos; verificação no CI. Os pacotes Dart não foram auditados.

**S8 — Números de documentos em claro no aparelho (P1, P).** A cópia sem rede aceita `/home` (`app/lib/src/offline/response_cache.dart:29-33`), que traz os números decifrados, e grava-os em `SharedPreferences` ou `localStorage`. `GET /home` também não exige sessão ativa, ao contrário dos ficheiros (`HomeEndpoints.cs:105, 120`).
*Correção:* número num endpoint próprio, com sessão ativa e fora da cópia.

**S9 — Exportação incompleta (P1, P).** `AccountEndpoints.cs:120-211` omite ficheiros do cofre, acertos, despesas em que a pessoa só tem uma parte (linha 164), ligação e regras da casa inteligente, e o detalhe e as participações nos eventos. Não há exportação de um perfil de criança por quem o gere.

**S10 — Regras contornam a permissão de Tarefas (P2, P).** Criar uma regra só pede gerir a Casa (`SmartHomeEndpoints.cs:223, 317-334`), e ela cria tarefas até 1000 pontos. *Correção:* pedir também gerir Tarefas.

**S11 — CSP larga (P2, P).** Em `app/web/index.html:29`, `script-src` aceita todo o `cdn.jsdelivr.net`, que serve qualquer pacote npm, e `connect-src` aceita qualquer `https:`. Uma CSP em `<meta>` não suporta `frame-ancestors`. *Correção:* leitor de códigos local, `connect-src` preenchido na compilação, CSP por cabeçalho. O PDF está bem tratado: tipo confirmado pelos bytes e `blob:` com tipo fixo.

**S12 — Ficheiros do cofre sem cifra (P2, M).** Só o número é cifrado; a digitalização não (`HomeEndpoints.cs:467-476`), nem as cópias em `./backups`. *Correção:* cifrar ambos; quota em bytes por casa.

**S13 — O token do Home Assistant sobrevive a quem o ligou (P2, P).** Quando essa pessoa sai, continua em uso. *Correção:* desligar e avisar a casa.

**S14 — Pormenores (P3, P).** PDF abertos no computador ficam na pasta temporária (`pdf_view_io.dart:26-28`). Um `.dump.tmp` interrompido escapa à limpeza de 14 dias; há um de 3/11. Quem só participa nas Despesas regista acertos entre outras duas pessoas (`ExpenseEndpoints.cs:219-230`).

## O que está bem

- Casa, despesas, casa inteligente e assistente filtram por `HouseholdId`; não-membros recebem 404.
- As crianças não veem despesas por omissão nem usam o assistente.
- Fotografia de perfil: recusada a crianças, sem metadados, só para quem partilha casa, exportada e apagada com a conta.
- No Git só há chaves públicas do Firebase e a chave de desenvolvimento, recusada em produção.

## Requisitos: pagamentos recorrentes

1. Guardar só nome, valor, periodicidade, vencimento, estado e um rótulo ("conta comum"). O Kubico lembra, não paga.
2. Recusar no servidor, em todos os campos de texto: cartão (Luhn), CVV, IBAN, PIN e credenciais. Não repetir o valor no erro nem nos logs.
3. Referências Multibanco só se indispensáveis: cifradas, fora de avisos e histórico, apagadas após o pagamento.
4. Visibilidade por pagamento: só eu (por omissão), pessoas escolhidas ou quem vê Despesas. O administrador não vê os privados, nem através dos totais.
5. Seguro de saúde, clínica ou sindicato revelam dados sensíveis: tratá-los como tal.
6. Crianças sem acesso, imposto no servidor, mesmo que a casa lhes abra as Despesas.
7. Avisos sem valor nem entidade no ecrã bloqueado, por omissão.
8. À saída, os privados apagam-se e os partilhados mudam de responsável ou param. Tudo na exportação.
9. Nada disto vai para o assistente; avisar que uma fatura pode ter IBAN, NIF e morada.

## Requisitos: calendário individual

1. Três níveis: casa, "só ocupado" e privado, aplicados no servidor por uma consulta única.
2. O administrador **não vê** eventos privados de adultos, e a interface di-lo.
3. Os outros veem, em "só ocupado", apenas início, fim e "Ocupado"; em "privado", nada. Um conflito com um privado só aparece ao dono, porque `ConflictUserIds` o denuncia.
4. Fechar todos os caminhos que hoje assumem a casa inteira: `GET /events`, Hoje, SignalR, histórico e desfazer, ICS (`CalendarFeedEndpoints.cs:120`), sincronização (`CalendarSyncService.cs:196`), lembretes, que sem participantes vão a todos (`ReminderService.cs:109`), resumos, painel de cozinha e cópia sem rede.
5. Passar a privado retira o evento dos outros aparelhos, contas externas e histórico.
6. Só o dono altera; quem não vê recebe 404.
7. Os adultos que gerem uma criança veem os eventos dela, e ela é avisada em linguagem simples. Um evento sobre a criança pode ficar escondido dela.
8. Importação externa privada por omissão.
9. Os privados apagam-se à saída e vão na exportação do dono.
10. Testes em matriz: papel × nível × caminho.

## Ordem sugerida

Primeiro S1, S7, S4 e S5. S3 antes de um alojamento público. S2, S8 e S9 antes de haver documentos reais. A consulta única de visibilidade vem antes das duas capacidades novas.
