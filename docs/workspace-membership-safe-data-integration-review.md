# Revisão independente final da integração workspace/membership

## Veredito e procedência

**Integração aprovada localmente no escopo documentado, sem blockers.**
Conferência da evidência realizada em 23/12/2026.

A revisão independente final **foi realizada**, mas o parecer ficou fora do
repositório, em `/tmp/opencode/wm-sde-32e5101/independent-review.md`.
O revisor foi `oracle`, sessão `ses_d5f557073ffe7lpItWf4heHVc3`; o
coordenador registrou seu parecer favorável naquele arquivo após a
reconciliação final. Este documento torna o resultado localizável no
caminho solicitado; não apresenta a integração anterior como uma nova
execução de testes.

Não foi localizada uma revisão posterior distinta com nova bateria Docker.
O parecer existente é uma revisão estática e de evidências independente das
lanes de execução. Ele declara expressamente que o revisor **não executou
testes nem Docker**. Os testes reais listados abaixo foram executados na
integração e posteriormente examinados pelo revisor.

A independência é a de um **segundo agente do mesmo fluxo**, não uma
auditoria externa ou clean-room: a mesma sessão também participou das
aprovações de segurança do cleanup. A existência da sessão e das chamadas
de revisão foi corroborada em logs textuais do orquestrador; o Markdown
é um registro mediado pelo coordenador, não um documento assinado pelo
revisor. Nenhum banco de dados de sessões foi aberto para esta conferência.

## Identidade exata do estado revisado

- Branch: `feat/workspace-membership-core`.
- HEAD: `32e5101de65a7807d2ac752d2f2694d1c66e81b7`.
- Primeiro pai, membership: `dbd52b89a3ebd8039da357751f26d9ddc292388c`.
- Segundo pai, develop incorporado:
  `2511a70a1447b192a88a59258d8bc13cab0d8d6c`.
- Base comum: `36967462e1e6802b3ad246cde2f71cb2bb125f55`.
- Diff não commitado revisado: `/tmp/opencode/wm-sde-32e5101/final.diff`,
  SHA-256 `693cc459634b4c567e1696e348054474d4f20e5daaad24f2d83aa341c8f98984`.

O diff inclui quatro documentos rastreados modificados e o relatório de
integração então não rastreado. `git diff HEAD` sozinho não inclui esse
último arquivo. Hashes dos conteúdos revisados, revalidados nesta conferência:

| Arquivo | SHA-256 |
| --- | --- |
| `docs/README.md` | `05eceaa90d0d24a9b33965cc0607a09f97de1aa7c3d8f724bd9e5082ae325ba5` |
| `docs/adr-saas-tenancy-authz.md` | `0c684411c55a19a5063b96cf58634fbcee52001f9f63b0da1cd83ccfd4bd0346` |
| `docs/data/mysql.md` | `c9f8369c02f7952bd0ddaf3a47a474f7959a61987f386532f91240eab5b2ead3` |
| `docs/operations/schema-recovery.md` | `f8101b59645d74bfff6d12bc1ed48a4497bb2d482557a3bd10e1a051cd65a678` |
| `docs/workspace-membership-safe-data-integration-report.md` | `82bce56c0fed4f40cdfe97259d46e00c5ca81d4ed49ade20a21b2321ee15ca30` |

O estado encontrado no início desta conferência correspondeu exatamente a
esse HEAD mais esse diff, byte a byte. Foram reconferidos os 143 inputs
de imagem/banco/gateway entre HEAD, árvore atual e exportação Linux usada
no build. Não houve alteração de produto que invalidasse os testes.

**Delta desta entrega:** somente este relatório novo e uma linha adicional
no índice `docs/README.md`, preservando a linha anterior da integração.
Assim, a entrega atual contém seis documentos sobre o mesmo HEAD; não é
o diff histórico de cinco arquivos, nem um commit novo. A identidade
atual está em `final-files.sha256` e `final.diff` no diretório de
conferência indicado abaixo; os artefatos históricos não foram sobrescritos.

## Achados, correções e limites

| Origem | Achado | Tratamento |
| --- | --- | --- |
| Integração anterior | Espaços finais em três linhas da ADR impediam o gate da PR: `git diff --check 2511a70 HEAD`, exit 2. | Corrigidos na árvore, sem alterar decisões; gate com a árvore corrigida, exit 0. HEAD puro continua contendo o defeito até futuro versionamento. |
| Integração anterior | Volume antigo não recebe a nova conta migrator por apenas alterar variáveis Compose; initdb não roda novamente. | Documentada sequência backup → provisioning administrativo → rotação/recriação → migrate/API; upgrade sintético exato do pai aprovado. |
| Integração anterior | Ausência de persistência do core podia ser confundida com ausência de dados de inventário. | Documentação delimitada ao core; preservação e backup dos volumes existentes explicitados. |
| Revisão independente do cleanup | `docker rm -f` não eliminaria os volumes anônimos dos runners MySQL. | Cleanup antigo impedido; rotina exclusiva revisada, allowlist congelada por hash, preflight integral e remoção com `rm -f -v` apenas dos containers próprios. |
| Revisão independente do cleanup | Ordem variável de mounts, diagnóstico de ausência genérico e rede built-in `none` exigiam tratamento seguro. | Ordenação sem perder campos/duplicatas; ausência por tipo e identidade completos; logs por tentativa; `none` fora dos alvos. Guards falhos abortaram sem remoção. |
| Parecer independente final | Nenhuma perda dos pais, regressão de autorização, ampliação de privilégios ou mudança de SQL/dependências/gates identificada. | Favorável, sem correção funcional adicional necessária. |
| Conferência atual | Relatório inexistente no caminho solicitado; resposta anterior não distinguia suficientemente execução de testes e revisão de evidências. | Criados este documento e sua entrada no índice, com procedência explícita. |

A observação preexistente sobre leitura de campos mutáveis de comandos
após `await` permanece uma pendência de robustez, não uma regressão
demonstrada do merge. `DomainError` na proteção do Owner é compatível
com o contrato do core; não há endpoint de membership para uniformizar.
Permanecem seis vulnerabilidades moderadas de desenvolvimento registradas
no audit anterior, sem relaxar o threshold high; não houve novo audit online.

## Testes reais anteriores, examinados na revisão

Todos os caminhos desta seção são relativos a
`/tmp/opencode/wm-sde-32e5101/`. Os comandos completos, diretórios,
exits e logs estão em `final-validation/commands.json`/`commands.tsv`
(43 registros) e `runtime-validation/ALL-COMMANDS.json`/`ALL-COMMANDS.tsv`
(476 registros). Não representam 476 testes únicos nem 476 comandos bem-sucedidos.

### Backend e core

Executados na integração, **não repetidos pelo revisor nem nesta conferência**:

| Comando em `backend/` | Exit | Resultado/evidência em `final-validation/` |
| --- | --- | --- |
| `corepack pnpm install --frozen-lockfile` | 0 | `backend-install-frozen.log`; manifesto/lock preservados. |
| `corepack pnpm audit --audit-level=high` e `corepack pnpm audit --prod --audit-level=high` | 0 cada | `backend-audit-{all,prod}.log`; seis moderadas dev, nenhuma conhecida em produção à época. |
| `corepack pnpm lint`, `corepack pnpm build`, `corepack pnpm test:typecheck` | 0 cada | `backend-{lint,build,test-typecheck}.log`. |
| `corepack pnpm test:ci` com saídas de cobertura/cache/JSON fora do repo | 0 | `backend-test-ci.log` e `backend-test-ci-results.json`: 11 suítes/185 testes. |
| Jest com `jest.workspace-core.config.cjs`, `--ci --runInBand --coverage` | 0 | `core-jest-coverage.log` e `core-jest-coverage-results.json`: 2 suítes/99 testes, subconjunto dos 185. |
| `corepack pnpm exec tsc --project tsconfig.workspace-core.json` | 0 | `core-typecheck.log`. |

Sintaxe dos 13 scripts shell rastreados, cinco suítes sem banco e
`sh db/migrations/tests/check-immutable.sh 2511a70` também tiveram exit 0.
O teste do próprio gate de imutabilidade modificou somente uma fixture
Git descartável. Nenhuma migration histórica foi alterada.

### Docker, MySQL, recuperação e gateway

Executados na integração em projetos novos e exclusivos
`wm-fresh-2f794eab16e2` e `wm-upgrade-2f794eab16e2`, sem portas host.
Não houve acesso a bancos/volumes de desenvolvimento ou staging.

| Check real | Exit | Evidência em `runtime-validation/` |
| --- | --- | --- |
| `docker buildx bake -f docker-bake.hcl --load` e configuração Nginx | 0 cada | `candidate-bake-build.log`, `build-metadata.json`, `nginx-config-test.log`; um build das duas candidatas. |
| Fresh initdb, bootstrap sourced não executável, baseline 001/002 e runner no-op | 0 cada | `resume-2/fresh-db-start.log`, `fresh-bootstrap-mode.log`, `fresh-baseline-history.log`, `fresh-baseline-noop.log`. |
| Provisioning/bootstrap, grants, roles e rotação primária/secundária em `partial_revokes=0/1` | 0 cada | `resume-2/fresh-provision-mode-{0,1}.log`; recusas 1045/1142/1227 verificadas. |
| `db/recovery/tests/restore.sh` com opt-in destrutivo e fixture exclusiva | 0 | `resume-2/fresh-restore.log`, `fresh-restore-summary.log`; dump/restore, saldo 7, três movimentos após integração SQL e origem preservada. |
| Dois runners concorrentes sobre legado | 0 cada | `resume-2/fresh-migrate-concurrent-{1,2}.log`; markers únicos e saldo preservado. |
| `db/migrations/tests/migrate.sh`, matriz de 18 cenários | 0 | `resume-2/fresh-migration-matrix.log`; checksum, recovery, locks, DDL parcial e baseline final. |
| `pnpm test:integration` na candidata, após legado e após matriz | 0 cada | `resume-2/fresh-{legacy,baseline}-mysql-integration.log`; concorrência, rollback, paginação, preço e prepared strings. |
| API `/health/live` e `/health/ready` com banco real | 0 | `resume-2/fresh-{api,gateway-api}-http.log`; ambos HTTP 200. |
| Upgrade usando exatamente `dbd52b8:db/init.sql`, provisioning do HEAD e runner | 0 cada | `continuation/parent-provision-head.log`, `parent-migrate-head.log`, `parent-migrate-noop.log`; migrator inicialmente ausente, 001 preservada, 002 aplicada e rerun no-op. |
| API e integração MySQL após rotação/recriação no upgrade | 0 cada | `continuation/parent-api-new-runtime-http.log`, `parent-new-runtime-mysql-integration.log`; readiness 200 e integração aprovada. |
| HTTPS/JWKS: `compose up --no-build --no-deps --pull never --abort-on-container-exit --exit-code-from gateway-tests gateway-tests` | 0 | `continuation/gateway-remaining-e2e.log`: `Nginx gateway integration passed`. |

No upgrade, os snapshots sintéticos antes/depois/final têm SHA-256
`9b6c588c414125c080bff81304d1c6d99f9748cd2aa2e77ffb756023d2ea04e8`;
`continuation/gates.json` registra dados e history do rerun preservados.
Restore SQL não foi confundido com os três runs TypeScript de integração MySQL.

**Exits não zero e desconhecidos preservados:** senha antiga recusada
retornou 1 com erro MySQL 1045 esperado; inspeções de recursos ausentes
retornaram 1 com diagnóstico específico. Tentativas de setup e freezes
preliminares tiveram exit 1, corrigidos somente no harness. O wrapper
interrompido intencionalmente teve exit 137. O exit do filho
`gateway-start` não foi coletado: permanece **desconhecido**, embora o
estado running tenha sido conferido e o E2E posterior tenha retornado 0.
Não se interpreta ausência de exit como sucesso.

### IDs completos das candidatas testadas

| Tag | Image ID |
| --- | --- |
| `stock-api:wm-32e5101-989f3c42831a` | `sha256:c4a23f4fd01a288758e2fa44bb2d873d69cc1a53017761ba9ba849b62c3a608e` |
| `stock-gateway-tests:wm-32e5101-989f3c42831a` | `sha256:a549c8c3261c845ca06d51916091e679a166b9dda2bd73df95a1ea406aafcf8e` |

Fonte exportada com `git archive` do HEAD acima; sem `.env` ou overlay de
código local. Mesmas candidatas nos gates, sem rebuild. Node `22.23.5`,
mysql2 `3.25.0`; toolchain host Corepack `0.36.0`, pnpm `12.14.0`.
IDs são históricos do build testado, não uma reinspeção do daemon agora.

## Cleanup conferido

O revisor reconciliou **IDs/Names completos**, não apenas contagens,
contra `runtime-validation/cleanup-final/frozen-owned-resources.json`,
SHA-256 `44491e48288d1de29782b34b0d5ec4ee3409343cb2da54ea25252de41e0dfe8b`.
A execução aprovada de `cleanup-owned.py --execute-approved-sha256 <hash>`
teve exit 0 e stderr vazio:

- 17 containers registrados ausentes: 14 removidos e três já ausentes.
- Oito volumes ausentes: cinco anônimos removidos por `rm -v`, dois nomeados
  removidos sem força e um já ausente.
- Três redes próprias ausentes: duas removidas por ID e uma já ausente.
- Segredos efêmeros próprios removidos; candidatas/cache/evidências retidos.
- Sem `prune`, wildcard, remoção de rede built-in ou ampliação da allowlist.

Evidências: `runtime-validation/cleanup-final/execute-logs-1797994043025657535/`
contém `preflight-approved.json`, `commands.json`/`commands.tsv` e
`result.json`. O campo `pending` em `result.json`/`summary.json` é o
snapshot da lane anterior ao parecer; não é uma aprovação independente.
O parecer posterior em `independent-review.md` registra a reconciliação
concluída. Os snapshots foram preservados, não reescritos retrospectivamente.

Esta conferência não criou containers, volumes, redes ou credenciais e
não executou novo teardown nem nova consulta de ausência no daemon.
A prova de cleanup é a histórica reconciliada, não uma alegação sobre
possível recriação futura dos mesmos nomes.

## O que foi feito nesta conferência

Evidência nova: `/tmp/opencode/wm-sde-final-review-verification-20261223/`.

- `python3 .../verify-existing.py`, **exit 0**: HEAD, diff integral dos cinco
  documentos e 143 inputs HEAD/árvore/exportação idênticos. Comandos e
  resultados em `commands-before.json`, `identity-before.json` e
  `verify-existing.log`; hashes históricos em `existing-evidence.sha256`.
- Inspeção de relatórios, índices de comandos e logs de resultados;
  `reused-command-evidence.json` separa comandos anteriores desta conferência.
- Criação deste relatório e indexação, com validação documental final em
  `final-check.json`, `final-check.log`, `final-files.sha256` e `final.diff`.

**Novos testes Docker: zero. Novos testes backend/core: zero.**
A revisão independente existente foi localizada e o estado relevante foi
revalidado; não se alegam novas execuções. Isso atende ao caminho de
verificação de revisão já concluída, não ao de uma revisão runtime nova.

## Antes de publicação e CI remota

1. Revisar o diff completo, incluindo os dois relatórios não rastreados, e
   obter decisão do usuário para versionamento/publicação. Nenhum commit,
   push, merge, deploy ou dispatch foi executado.
2. Executar checkout limpo do futuro commit e CI completa no SHA efetivamente
   publicado/testado, incluindo merge SHA quando aplicável; preservar IDs
   e artefatos. A evidência local atual não substitui GitHub Actions.
3. Não liberar uso SaaS multi-tenant ou produção com base neste parecer.
   Persistência/constraints/transações de membership, integração HTTP,
   identidade local e isolamento do inventário por workspace continuam
   fora do incremento. Não existem testes MySQL de membership a certificar.

HTTPS usa certificado autossinado e confiança TLS desabilitada somente na
fixture E2E; restore usa dados sintéticos. Não certificam PKI, recuperação
de produção nem upgrade físico entre majors.

Referência complementar: [relatório da integração](workspace-membership-safe-data-integration-report.md)
e [contrato do core](domain/workspace-membership-core.md).
