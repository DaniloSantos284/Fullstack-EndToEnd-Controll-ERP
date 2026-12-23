# Integração do core de memberships com evolução segura dos dados

## Referência e limites

Análise iniciada em 22/12/2026 sobre a branch
`feat/workspace-membership-core`, HEAD
`32e5101de65a7807d2ac752d2f2694d1c66e81b7`.
A árvore estava limpa. Os resultados desta execução referem-se a **HEAD mais
o diff final registrado**, não a um commit contendo as correções.
Não foram feitos commit, push, rebase, novo merge ou deploy.

O merge está concluído: não há `MERGE_HEAD`, entradas não resolvidas ou
marcadores de conflito nos arquivos de código/configuração pesquisados.
Os pais são:

- Membership: `dbd52b89a3ebd8039da357751f26d9ddc292388c`.
- Develop incorporado: `2511a70a1447b192a88a59258d8bc13cab0d8d6c`.
- Base comum: `36967462e1e6802b3ad246cde2f71cb2bb125f55`.

`git ls-remote origin refs/heads/develop refs/heads/feat/safe-data-evolution
refs/heads/feat/safe-data-integration` confirmou develop em `2511a70`;
as duas refs feature não foram anunciadas. Não houve fetch.
O develop local continua em `3696746`; não foi usado como se representasse
o develop incorporado. A ref local `feat/safe-data-evolution` aponta para
`b33b300`, segundo pai do merge de develop. Não há evidência de que
`feat/safe-data-integration` identifique a mesma linha.

`git show --remerge-diff HEAD` não apresentou resoluções manuais.
Banco, Compose base, workflow, manifesto e lockfile do backend são iguais
ao develop incorporado. As adições do core permanecem iguais ao primeiro
pai. Merge limpo não é prova de integração funcional.

## Mapa de compatibilidade

| Contrato | Develop incorporado | Core de membership | Compatibilidade/ação |
| --- | --- | --- | --- |
| Toolchain/dependências | Node 22, pnpm 12.14.0, instalação frozen; mysql2 3.25.0 e cross-spawn 7.1.2 no lock | Usa dependências existentes | Manifesto/lock preservados; frozen e audits high desta árvore aprovados. |
| Bootstrap/history | `init.sql` cria estoque e baseline 001/002 antes dos grants | Não contém tabelas ou adapters de membership | Não adicionar baseline fictício nem migration de funcionalidade ainda inexistente. |
| Migrations | Prefixos contíguos, companions obrigatórios, lock de sessão, checksum da primária; gate Git protege históricos e companions | Nenhuma migration de membership | Preservar 001/002; imutabilidade comparada com `2511a70`, não com develop local antigo. |
| Provisioning | Contas runtime/migrator distintas; DML runtime por tabela de estoque | Papéis Administrator/Operator são de negócio, não contas MySQL | Sem novos grants necessários neste incremento; não ampliar para schema inteiro. |
| Backup/restore | Exercício descartável de estoque/history e upgrade | Não há dados persistidos do core | Restore da infraestrutura atual aprovado; não há backup de memberships a certificar. |
| Conexão/transação | Pool runtime; movimento de estoque atômico | Portas `save`/`saveWithOwner`, sem adapter real | Não há transação de membership para certificar; futura persistência deve cumprir o contrato. |
| Identidade | JWT/gateway por escopos; sujeito não mapeado para conta local | `TrustedAccountContext` é entrada interna, não autenticação | Não conectar diretamente a DTO/token nem remover proteção do gateway. |
| Autorização | Inventário existente global | Core resolve vínculo ativo e workspace, verifica papel e protege Owner | Testes unitários cobrem o core; inventário não se tornou multi-tenant. |
| Convites/ciclo de vida | Sem infraestrutura de convites | Ativação interna, alteração de papel e encerramento; Owner protegido | Não inventar aceite, transferência ou novos papéis. |
| HTTP/readiness | Rotas de estoque e readiness atuais | Sem rotas de membership | Validar API existente separadamente; cadeia HTTP → membership → transação ainda não implementada. |
| CI/imagens/fixtures | Gates shell, imutabilidade, backend, MySQL, candidata e gateway | Configuração isolada adicional e testes sob `tests/unit` | Duas suítes core executadas no gate geral; gates runtime passaram nas candidatas novas, sem reduzir cobertura. |

O [contrato do core](domain/workspace-membership-core.md) e a
[ADR proposta](adr-saas-tenancy-authz.md) delimitam este incremento.
Não existe migration de feature cujo histórico de aplicação precise ser
renumerado. A ausência de persistência/identidade/HTTP é um limite explícito,
não perda causada pelo merge.

## Achados e alterações

| Classificação | Achado confirmado | Correção/decisão |
| --- | --- | --- |
| Conflito Git | Nenhum conflito pendente ou resolução manual suspeita encontrada. | Nenhuma finalização de merge necessária. |
| Incompatibilidade de teste/fixture | O gate de whitespace de PR compara com develop: espaços finais Markdown em três linhas da ADR da feature fazem `git diff --check 2511a70 HEAD` retornar 2. `git diff --check` sem base, sobre árvore inicialmente limpa, não revelava esse problema. | Quebras baseadas em espaços finais substituídas por parágrafos Markdown; validar `git diff --check 2511a70` incluindo a correção não commitada. |
| Problema semântico de integração — operacional | Volume anterior ao merge pode conter somente `stock_user`, enquanto o novo Compose exige migrator separado. Initdb não roda em volume existente. | Documentado backup → provisioning administrativo → recriação conforme rotação → migrate/API; não executar procedimento em volumes reais nesta tarefa. |
| Divergência documental | A frase “não há dados reais persistentes a migrar nesta branch” podia ser interpretada como permissão para ignorar inventário existente. | Delimitada a ausência de persistência apenas ao novo core; preservação dos volumes explicitada. |
| Limite preexistente não relacionado | Não existe cadeia de identidade local, adapter de membership ou inventário workspace-scoped. | Mantido o limite documentado; não criar novo produto nem alegar isolamento SaaS a partir de mocks. |

Arquivos da entrega e motivos:

- `docs/adr-saas-tenancy-authz.md`: corrigir o bloqueio do gate whitespace
  sem alterar status, decisões ou regras da ADR.
- `docs/data/mysql.md`: explicitar atualização de volume antigo e distinguir
  ausência de persistência do core de ausência de dados de inventário.
- `docs/operations/schema-recovery.md`: incluir provisioning como
  pré-requisito antes de migrate/API no upgrade com contas separadas.
- `docs/README.md`: indexar este relatório.
- `docs/workspace-membership-safe-data-integration-report.md`: registrar
  comparação, decisões, evidências e limites desta integração.

Nenhum SQL histórico, fixture legada, checksum, runner, grant, código de
autorização, dependência ou gate CI foi alterado. Não existe migration nova
para marcar como aplicada, nem foi acessado history de ambiente compartilhado.
Se o próximo incremento adicionar persistência, deverá verificar aplicação
histórica das suas novas migrations antes de alterá-las, acrescentar primária
e companions e coordenar bootstrap, grants por tabela, restore e testes/CI.
O probe sintético 003 e as expectativas 001/002 atuais precisarão ser
adaptados nesse incremento, não antecipadamente nesta correção.

Uma revisão de arquitetura somente leitura confirmou que `DomainError`
nas invariantes de proteção do Owner é compatível com o contrato documentado;
não foi uniformizado para erro HTTP de uma rota inexistente. A leitura de
campos mutáveis do comando após `await` é uma pendência de robustez preexistente,
não uma perda do merge; a proteção atual de captura refere-se à identidade.
Nenhuma dessas observações justifica alterar políticas nesta integração.

## Validação

Evidências desta execução: `/tmp/opencode/wm-sde-32e5101/`.
Resultados antigos de develop não certificam esta branch.
Não foram lidos arquivos privados `.env`, nem acessados bancos/volumes
de desenvolvimento ou staging.

| Gate | Resultado |
| --- | --- |
| Estado Git, pais/base, ref remota e preservação da infraestrutura | PASS — comandos de inspeção; sem conflitos. |
| `corepack pnpm install --frozen-lockfile` em `backend/` | PASS, exit 0; manifesto/lock preservados. |
| `corepack pnpm audit --audit-level=high` e `audit --prod --audit-level=high` | PASS, ambos exit 0; seis moderadas de desenvolvimento, nenhuma vulnerabilidade conhecida em produção. |
| `corepack pnpm lint`, `build`, `test:typecheck` | PASS, cada comando exit 0. |
| `corepack pnpm test:ci` | PASS, exit 0; 11 suítes/185 testes, incluindo as duas suítes novas do core. |
| Jest isolado do core e `tsc --project tsconfig.workspace-core.json` | PASS, ambos exit 0; 2 suítes/99 testes. |
| Sintaxe shell dos 13 scripts rastreados; cinco suítes sem banco; imutabilidade contra `2511a70` | PASS, todos exit 0; operações Git de `check-immutable-test.sh` somente em fixture descartável. |
| Whitespace de PR incluindo árvore de trabalho: `git diff --check 2511a70` | PASS, exit 0. O HEAD sem correção reproduz FAIL, exit 2, em três linhas da ADR. |
| Docker/Compose/Buildx — probes | PASS, exit 0. Docker está disponível; o diagnóstico exploratório inicial de indisponibilidade WSL foi refutado por estes probes. |
| MySQL fresco/initdb, baseline 001/002 e rerun no-op | PASS, exit 0; bootstrap não executável carregado por source, artefatos montados conferidos por SHA-256. |
| Provisioning/grants/roles/rotação, `partial_revokes=0/1` | PASS, ambos exit 0; recusas específicas 1045/1142/1227, sem ampliar grants. |
| `db/recovery/tests/restore.sh` em fixture exclusiva | PASS, exit 0; dump/restore, saldos, history, rerun, commit/rollback e privilégios. |
| Dois runners concorrentes e matriz `db/migrations/tests/migrate.sh` | PASS; runners exit 0 e 18 cenários aprovados, incluindo locks, recovery, checksum, DDL parcial e baseline restaurado. |
| `pnpm test:integration` na candidata de testes, após upgrade legado e após matriz | PASS, exit 0; concorrência, rollback, paginação, preço e prepared strings/`NO_BACKSLASH_ESCAPES`. |
| API/readiness com banco real | PASS, exit 0; candidata runtime, sem credencial administrativa ou de migrator. |
| Upgrade exato do inicializador do pai `dbd52b8`, com provisioning novo | PASS, exit 0; 001 preservada, 002 executada, dados/timestamps preservados, rerun no-op e integração com runtime. |
| Build das duas candidatas atuais via Bake; configuração Nginx | PASS, exit 0; IDs abaixo. Nenhuma imagem antiga usada como prova. |
| Gateway HTTPS/JWKS E2E | PASS, exit 0; mesma candidata, sem build/pull ou portas host. Certificado/JWKS efêmeros, sem certificação de PKI de produção. |
| Teardown, inclusive volumes anônimos dos runners MySQL | PASS, exit 0; ausência exata de 17 containers, 8 volumes e 3 redes registrados, incluindo recursos já ausentes. Credenciais efêmeras removidas. |
| Constraints, operações e rollback MySQL de membership | NOT RUN — não implementados neste core; não há tabelas/adapters novos para testar. |
| CI remota | NOT RUN — sem publicação ou dispatch autorizado. |

Toolchain executada: Node `22.23.5`, Corepack `0.36.0` e pnpm `12.14.0`.
Comandos completos, diretório, exit codes e logs sanitizados:
`/tmp/opencode/wm-sde-32e5101/final-validation/commands.tsv` e `commands.json`.
As adaptações do Jest somente redirecionam cobertura/cache/JSON para a área
de evidência; scripts, testes e thresholds não foram alterados. O build
executou o script literal da CI.

Evidências decisivas em `final-validation/`:

- `whitespace-historical-head.log` e
  `whitespace-candidate-working-tree.log`: reprodução e correção.
- `backend-install-frozen.log`, `backend-audit-{all,prod}.log`,
  `backend-{lint,build,test-typecheck}.log`.
- `backend-test-ci-results.json`, `core-jest-coverage-results.json`,
  `test-summary.json` e relatórios de cobertura separados.
- `immutable-disposable-git.log`, `immutable-real-repo-readonly.log`,
  logs `shell-syntax-*` e os cinco preflights/stubs.
- `before-manifest-lock-sha256.log`/`after-manifest-lock-sha256.log`:
  lock SHA-256 `e144a71b4fa2275c8403780e46556d9f651cbd3f17b9cabb13e054db6667dbdf`.
- `docker-version.log`, `docker-compose-version.log` e
  `docker-buildx-version.log`: Engine 28.3.2/Desktop 4.44.3,
  Compose 2.39.1, Buildx 0.26.1.

Cobertura geral exibida pelo Jest: statements/lines 95,31%, branches 89,49%,
functions 98,88%.
Core isolado: statements/lines 97,92%, branches 95,74%, functions 100%.
Mocks de dotenv e conexão MySQL foram mantidos: esses números não provam
persistência, constraints ou isolamento real.

### Candidatas desta execução

Fontes exportadas de HEAD com `git archive` para Linux, sem `.env` ou arquivos
locais. As correções pendentes são documentais e não alteram os inputs das
imagens. Manifesto: `runtime-validation/source-head.sha256`.
Build explícito com `docker buildx bake -f docker-bake.hcl --load`, exit 0;
comando completo em `runtime-validation/commands.tsv` e metadados em
`runtime-validation/build-metadata.json`.

- `stock-api:wm-32e5101-989f3c42831a`:
  `sha256:c4a23f4fd01a288758e2fa44bb2d873d69cc1a53017761ba9ba849b62c3a608e`.
- `stock-gateway-tests:wm-32e5101-989f3c42831a`:
  `sha256:a549c8c3261c845ca06d51916091e679a166b9dda2bd73df95a1ea406aafcf8e`.

`runtime-validation/nginx-config-test.log` registra sintaxe, remoção do bearer
no proxy e captura do status de `auth_request`, exit 0.
Uma primeira configuração Compose do gateway falhou por um override privado
do harness declarar `gateway-tests` sem incluir seu overlay. Essa falha de
setup foi preservada, sem atribuí-la ao produto nem alterar a configuração
versionada; a retomada utiliza as mesmas candidatas.

### Evidência de banco já concluída

Projeto exclusivo: `wm-fresh-2f794eab16e2`, sem portas publicadas.
Comandos completos e códigos em `runtime-validation/resume-2/commands.tsv`
e `commands.json`; logs sanitizados no mesmo diretório:

- `fresh-db-start.log`, `fresh-bootstrap-mode.log`,
  `fresh-baseline-history.log` e `fresh-baseline-noop.log`.
- `fresh-provision-mode-{0,1}.log`: grants exatos, retirada de excessos,
  recusa de roles, rotação de senha principal/secundária e autenticação nova.
- `fresh-restore.log` e `fresh-restore-summary.log`: MySQL 9.7.4,
  dump consistente restaurado, markers 001/002 corretos, saldo 7,
  três movimentos após a integração SQL e origem preservada.
- `fresh-migration-matrix.log`: 18 cenários, incluindo convergência de
  pré-001/final-001 para bootstrap e recusa de erros SQL antes de DDL.
- `fresh-{legacy,baseline}-mysql-integration.log`: testes TypeScript reais
  nas candidatas atuais; não apenas a integração SQL do restore.

`runtime-validation/mysql2-probes/mysql2-{runtime,tests}.log` confirma
Node `22.23.5` e mysql2 `3.25.0` em ambas as candidatas, exit 0, sem rede.
Os manifests de ownership registram IDs, labels, mounts e rede antes dos
testes destrutivos. O remapeamento de caminhos pelo Docker Desktop exigiu
ajustar apenas o guard do harness: destino, bind read-only e SHA-256 dos
bytes montados substituem igualdade textual do caminho no host.
Nenhum teste foi dirigido a volume de trabalho.
`source-correspondence.json` confere 143 arquivos rastreados de imagem,
banco e gateway: bytes idênticos entre HEAD, árvore atual e exportação Linux.

### Upgrade da base anterior e gateway

Comandos e saídas finais em `runtime-validation/continuation/commands.tsv`,
`commands.json` e logs no mesmo diretório:

- `gateway-remaining-e2e.log`: `compose up --no-build --no-deps --pull never
  --abort-on-container-exit --exit-code-from gateway-tests`, exit 0;
  `Nginx gateway integration passed`. TLS autossinado é exclusivo do teste;
  a suíte desabilita a verificação da cadeia para essa fixture.
- Projeto `wm-upgrade-2f794eab16e2`: MySQL novo com `dbd52b8:db/init.sql`,
  conta runtime antiga e sem bootstrap novo. Confirmados history legado
  de duas colunas, marker 001 e ausência inicial de migrator.
- `parent-provision-head.log`: provisioning administrativo do HEAD cria
  migrator e restringe/rotaciona runtime; a conexão com senha antiga é
  recusada especificamente por 1045.
- `parent-migrate-head.log`: 001 já registrada é verificada e preservada;
  SQL002 é executada e registrada pelo runner, sem inserção artificial de
  history. `parent-history-001-002.log` confirma os dois markers.
- `parent-migrate-noop.log`: exit 0; `gates.json` confirma history idêntico
  antes/depois do rerun, inclusive metadados temporais.
- Dados sintéticos: saldo 7, dois movimentos e timestamps anteriores
  preservados. O snapshot antes/depois tem SHA-256 idêntico
  `9b6c588c414125c080bff81304d1c6d99f9748cd2aa2e77ffb756023d2ea04e8`.
- `parent-api-new-runtime-http.log` e
  `parent-new-runtime-mysql-integration.log`: readiness e integração real
  aprovadas após recriação do healthcheck/pool com as novas credenciais;
  snapshot conhecido permanece intacto após os testes.

As adaptações locais não alteram produto ou gates: projetos/labels únicos,
credenciais efêmeras, ausência de portas host, mounts RO conferidos por bytes
e runners mantidos vivos para inspeção antes da execução. O serviço de
migration executa o runner do HEAD na imagem MySQL pinada; a integração
TypeScript executa na candidata de testes construída nesta execução.

A revisão de cleanup identificou volumes anônimos dos runners MySQL que
`docker rm -f` não removeria. O harness foi pausado e seu processo encerrado
intencionalmente, sem executar o cleanup antigo; isso não é falha de migration.
Os gates restantes foram executados em continuação explícita, sem repetir
os gates aprovados. A limpeza independente fail-closed foi revisada e
autorizada por hash da allowlist; falhas preliminares de guards foram
preservadas como evidência de setup, não ocultadas como sucesso.
O exit do filho `gateway-start` não pôde ser coletado após o encerramento
intencional do harness: ficou registrado como desconhecido, não como zero.
Seu estado running foi conferido e o E2E posterior terminou com exit 0.

### Encerramento seguro e evidência final

Manifesto revisado: `runtime-validation/cleanup-final/frozen-owned-resources.json`,
SHA-256 `44491e48288d1de29782b34b0d5ec4ee3409343cb2da54ea25252de41e0dfe8b`.
O freeze é somente leitura; a execução exige explicitamente esse hash e
refaz todo o preflight antes da primeira remoção. Identidade, owner, mounts,
CreatedAt e consumidores — inclusive containers parados — foram conferidos.
Ausência exige mensagem específica do tipo e nome/ID consultado; erros
genéricos bloqueiam a limpeza. `none` é associação histórica não removível.

`cleanup-owned.py --execute-approved-sha256 <hash-acima>` retornou exit 0,
sem stderr. Evidências em
`runtime-validation/cleanup-final/execute-logs-1797994043025657535/`:
`preflight-approved.json`, `commands.tsv`, `commands.json` e `result.json`.
Resultado:

- 17 containers registrados ausentes: 14 removidos e três já ausentes.
- Oito volumes registrados ausentes: cinco anônimos removidos com os próprios
  containers via `rm -v`, dois nomeados removidos por nome exato sem força e
  um já ausente.
- Três redes próprias ausentes: duas removidas por ID e uma já ausente.
- Diretório privado de credenciais/certificados da fixture removido;
  imagens candidatas retidas. Não houve `prune`, remoção por wildcard
  ou acesso a volumes de desenvolvimento/staging.

Os índices preservam também os exits esperados de ausência/autorização,
falhas de setup e o encerramento intencional do harness; não se afirma que
todo comando registrado teve exit 0.
O consolidado `runtime-validation/ALL-COMMANDS.tsv`/`ALL-COMMANDS.json`
contém 476 registros; `HANDOFF.md` e `summary.json` resumem as etapas,
incluindo as tentativas interrompidas e suas limitações.

Diff completo desta entrega: `/tmp/opencode/wm-sde-32e5101/final.diff`.
Hashes dos cinco documentos: `final-files.sha256`; verificação de whitespace,
links locais e estado Git: `final-document-check.json` e `final-git-status.txt`.
Esses artefatos identificam **HEAD mais o diff**, não um commit novo.
O `.ignore` temporário usado somente para coordenação foi removido;
não faz parte da entrega.
Parecer independente final e reconciliação das evidências por identidade:
`/tmp/opencode/wm-sde-32e5101/independent-review.md`.

## Prontidão

**Localmente apta para continuar o desenvolvimento do core**, com os gates
backend, banco, recuperação e gateway aprovados nesta integração.
Não há correção de schema ou código de membership demonstrada como necessária
pelo merge; os ajustes mínimos foram documentais e do gate de whitespace.

Antes de uma futura PR/integração em develop:

1. Revisar/versionar somente o diff da entrega por decisão do usuário.
   O HEAD atual isolado ainda contém o whitespace que foi corrigido na árvore.
2. Repetir a CI completa no SHA efetivamente publicado/testado, inclusive seu
   merge sintético quando aplicável. Os gates locais usam árvore de trabalho
   e exportação Linux de HEAD; não são checkout limpo de um commit contendo
   os cinco documentos finais nem execução GitHub Actions.
3. Preservar os limites do incremento: persistência de membership, constraints,
   transações/rollback de membership, identidade local, convites completos e
   autorização do inventário por workspace continuam futuros. As negativas
   de acesso cruzado/inativo/Owner passaram nos mocks do core, não em uma API
   SaaS inexistente. Não liberar uso multi-tenant antes desses incrementos.

Permanecem seis vulnerabilidades moderadas de desenvolvimento, abaixo do
threshold high existente; nenhuma exceção ou gate foi enfraquecido.
Não houve commit, push, merge adicional, CI remota ou deploy.
