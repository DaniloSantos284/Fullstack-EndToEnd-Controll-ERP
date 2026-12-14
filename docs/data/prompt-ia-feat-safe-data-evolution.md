# Concluir `feat/safe-data-evolution` — guia para agentes de IA

> Análise inicial de 14/12/2026 sobre `0d5f71e40ece5cb3fe04c2c7c1c78f7f72be4c03`.
> Base de comparação: `develop` em `3696746`.
> **Não considerar a branch entregue:** os achados corrigidos e os gates locais
> estão abaixo; checkout limpo e CI ainda precisam certificar o commit final.

## Revisão independente pré-commit — 14/12/2026

Referência: `ff8a84a23b1618bed04b7490ef85f19a0889f294` mais a árvore
de trabalho; base local `origin/develop` em `3696746`. Os 26 hashes da
proposta anterior conferiam no início da revisão. A alteração adicional
em `.gitignore`, assim como `codemap.md` e arquivos locais do usuário,
permanece fora da proposta e é preservada. Os 26 arquivos são o **incremento
pendente sobre HEAD**, não a lista completa de arquivos do futuro diff da PR.
Dockerfile, Bake, `.nvmrc`, SQL002 e overlays já presentes no HEAD também
fazem parte da comparação com `develop`.

### Achados e correções

| Severidade | Evidência / impacto | Correção no escopo |
| --- | --- | --- |
| P1 — rotação incompleta | Reproduzido em MySQL 9.7.4: após `ALTER USER ... IDENTIFIED BY`, a senha secundária preexistente continuava autenticando nas duas contas, tanto por bootstrap quanto por provisioning. | `ALTER USER ... DISCARD OLD PASSWORD` separado após cada troca. Regressões autenticam primária/secundária antigas antes e exigem 1045 para ambas depois; senha nova e rerun sem secundária passaram nos dois modos de grants. |
| P2 — identidade maior que history | Um stem válido pela regex com 129 caracteres excedia `schema_migrations.version VARCHAR(128)`, podendo falhar somente no marker após DDL. | Discovery recusa identidade acima de 128 antes de conexão. Preflight prova 129 recusado sem cliente e 128 chegando somente à trava stub. |
| P2 — configuração/testes documentados | Receita gateway omitia variáveis exigidas antes do merge e reconstruía imagens; integração não ensinava o build e seu `unset` final mascarava falha. | Bake HCL explícito uma vez, tags consistentes, placeholders de teste completos, `--no-build --pull never`, loopback efêmero e preservação do exit code. Falha na leitura da credencial também aborta. |
| P3 — pré-requisito / referência | Python 3 não constava nos pré-requisitos; o summary de restore apontava para uma tentativa anterior; o regex de portas do README tinha escape duplicado. | Pré-requisitos e caminho final corrigidos; regex de portas usa limite explícito de campo. |

Reprodução de senhas secundárias e novos gates ficam em
`/tmp/opencode/sde-review-evidence-5f3113b00d/`; auditoria de manifests,
preservação e limite de identidade em `/tmp/opencode/sde-independent-review/`.
Não houve stage, commit, publicação ou CI remota. Resultados anteriores
de rotação não cobriam senha secundária e não substituem essa nova regressão.

### Resultado independente sobre os inputs finais

| Check | Resultado / evidência em `sde-review-evidence-5f3113b00d/` |
| --- | --- |
| Backend na exportação: `corepack pnpm install --frozen-lockfile`, `lint`, `test:typecheck`, `build`, `test:ci` | Todos exit 0, uma execução de cada; 9 suítes/86 testes. Logs `backend-*.log`. Audits anteriores continuam aplicáveis ao mesmo lock, sem nova execução nesta revisão. |
| Initdb com bootstrap corrigido sourced `0644`, baseline e no-op | Exit 0; `fix-fresh-initdb.log`, `fix-bootstrap-source-mode.log`, `fix-bootstrap-baseline.log`, `fix-baseline-no-op.log`. |
| Provisioning e bootstrap sourced com senhas primária/secundária, nos modos `partial_revokes=0/1` | Exit 0; `affected-retry-provision-partial-revokes-{off,on}.log`. Novas conexões antigas falham por 1045, negações de privilégios por 1142/1227, roles pelo diagnóstico estável. |
| Restore com dados conhecidos | Exit 0; `restore.log`. |
| Matriz de 18 cenários no runner com limite de identidade já sincronizado | Exit 0; `matrix-wait.log`, `matrix-output.log`, `matrix-runner-logs/`. Preflight 129/128 passou em `affected-retry-migration-preflight.log`. |
| API/readiness e integração MySQL na candidata existente | Exit 0; `api-readiness.log`, `candidate-mysql-integration.log`. |
| Receita gateway corrigida com placeholders, `--no-build --pull never`, HTTPS loopback efêmero | Exit 0; `documented-gateway-config.log`, `gateway-e2e.log`. |

Os comandos completos e códigos, inclusive falhas intermediárias, ficam em
`commands.jsonl` e `exits.jsonl`. As imagens existentes foram reutilizadas após
comparação independente de fontes, testes, lock, Dockerfile e `dist`; diferenças
de README são documentais. O comando Bake desta revisão foi **`--print`**, não
novo build; o build anterior identificado por IDs continua sendo a candidata
testada. Adaptações de tags/build constam em `documented-recipe-adaptations.txt`.
Os sete arquivos DB alterados nesta revisão possuem novas provas; o manifesto
antigo `sde-resume-db/source-final.sha256` não representa essas mudanças.

### Exportação Linux versus checkout limpo

A validação independente parte de clone local `--no-hardlinks`, checkout
detached do HEAD e overlay explícito dos 26 arquivos, incluindo os novos
scripts e documentos não rastreados. Exclui templates, `.env`, caches e
demais arquivos locais não propostos. **É uma exportação da candidata sobre
checkout do HEAD, não um checkout limpo do commit final.**

Modos propostos: arquivos regulares `100644`, scripts chamados com `sh`;
bootstrap deve continuar não executável para provar o caminho `source`.
Permissões físicas do código devem permitir leitura pelo usuário MySQL
(`0644`, diretórios `0755`), independentemente do bit executável no Git.
Uma tentativa do exportador com `umask 077` produziu arquivos `0600` e falhou
com permission denied no initdb; isso foi preservado e corrigido no
exportador, não nos SQLs ou nas permissões de credenciais. Arquivos privados
de configuração continuam `0600`.

O checkout limpo literal depende do commit que o usuário ainda vai criar.
**Depois** dessa revisão/commit, sem copiar nada da árvore de trabalho:

```bash
set -euo pipefail
: "${FINAL_SHA:?Defina o SHA completo do commit revisado, após criá-lo}"
source_repo="$(git rev-parse --show-toplevel)"
DEVELOP_SHA="$(git rev-parse origin/develop)"
validation_root="$(mktemp -d /tmp/opencode/sde-clean.XXXXXX)"
(
  umask 022
  git clone --no-hardlinks --no-checkout "$source_repo" "$validation_root/repo"
  git -C "$validation_root/repo" checkout --detach "$FINAL_SHA"
  git -C "$validation_root/repo" fetch --no-tags "$source_repo" "$DEVELOP_SHA"
)
cd "$validation_root/repo"
test "$(git rev-parse HEAD)" = "$FINAL_SHA"
test -z "$(git status --porcelain)"
git ls-files -s db/bootstrap/ db/migrations/ db/provisioning/ db/recovery/
sh db/bootstrap/tests/bootstrap.sh
sh db/provisioning/tests/preflight.sh
sh db/migrations/tests/preflight.sh
sh db/migrations/tests/check-immutable-test.sh
sh db/migrations/tests/check-immutable.sh "$DEVELOP_SHA"
sh db/recovery/tests/preflight.sh
(
  cd backend
  corepack pnpm install --frozen-lockfile
  corepack pnpm lint
  corepack pnpm test:typecheck
  corepack pnpm build
  corepack pnpm test:ci
)
```

Confirme Node/pnpm das versões documentadas antes desses comandos.
Em seguida, gere `SDE_TEST_ENV` conforme Operação, execute a matriz Docker
isolada abaixo, provisioning/restore conforme o workflow e as receitas
de integração/gateway do README do backend. Preserve logs e confira
propriedade antes do teardown. A CI da PR deve repetir o workflow completo
no SHA efetivamente testado, possivelmente o merge SHA; clone local não
substitui Actions nem autoriza merge/deploy.

### Limites de segurança explicitados

Os grants/roles são certificados na configuração descartável padrão da imagem
pinada. Instâncias com `@@GLOBAL.mandatory_roles` não vazio exigem análise
administrativa adicional: a recusa implementada consulta roles explicitamente
concedidas em `mysql.role_edges`, não certifica privilégios globais herdados
por configuração do servidor. O cliente em modo `--batch` desabilita reconnect
automático na fonte MySQL 9.7.4; não houve ensaio separado de `KILL CONNECTION`
ou de SQL/output arbitrariamente grandes.

## Retomada com Docker — histórico anterior à revisão independente

- HEAD revalidado: `ff8a84a23b1618bed04b7490ef85f19a0889f294`,
  branch `feat/safe-data-evolution`, com modificados e não rastreados.
  Evidência desta retomada refere-se à **árvore de trabalho**, não ao HEAD puro.
- Entre `0d5f71e` e esse HEAD, o único commit removeu do Git
  `.env.example` e `.env.mock`; ambos existem agora como não rastreados.
  **Decisão do usuário: manter a remoção.** São arquivos locais preservados,
  fora da entrega. Os comandos atuais usam configuração privada documentada
  em Operação; referências aos templates abaixo pertencem à análise histórica.
- Docker revalidado no mesmo repositório: CLI Linux `/usr/bin/docker`
  28.3.2, servidor Docker Desktop 4.44.3, contexto `default` em
  `unix:///var/run/docker.sock`, Compose 2.39.1; consultas exit 0.
  A indisponibilidade anterior é evidência histórica, não bloqueio atual.
- Evidências novas: `/tmp/opencode/sde-resume/`,
  `/tmp/opencode/sde-resume-db/` e `/tmp/opencode/sde-resume-app/`.
  O primeiro diretório guarda SHA, status e manifesto inicial da árvore.
- Banco e candidatas foram validados em projetos/volumes novos
  independentes, com conferência de propriedade antes de testes destrutivos.
  Resultados antigos só serão reutilizados após conferir as entradas relevantes.
- Sem stage, commit, push, PR, merge, deploy ou execução de CI remota.
  Os gates locais abaixo passaram; a definição de pronto completa continua
  pendente de CI remota no futuro SHA publicado.

### Evidência desta retomada

| Item | Implementação e validação atual | Aceite restante |
| --- | --- | --- |
| SDE-01 | **PASS local:** initdb healthy 9.7.4, SQL antes dos grants, bootstrap `source` em cópia privada Linux `0644`, baseline 001/002 e runner no-op. Probes de roles/grants nos modos `partial_revokes=0/1`. | Repetir em checkout limpo do futuro commit via CI; cópia Linux da árvore não é clone de commit publicado. |
| SDE-02 | **PASS local:** mount/preflight/probes e matriz completa de 18 cenários no runner final; baseline válido restaurado ao sucesso. | CI remota. |
| SDE-03 | **PASS local:** diagnóstico específico de role e retry após revogação para ambas contas nos dois modos de grants. | CI remota. |
| SDE-04 | **PASS local:** remoção dos templates mantida; configuração privada gerada documentada e executada, sem depender dos arquivos locais. Compose e serviços reais passaram. | Não incluir `.env.example`/`.env.mock` locais; CI usa ambiente próprio. |
| SDE-05 | **PASS local:** repetibilidade, remoção de excesso, rotação, identidade e negações reais em `partial_revokes=0/1`. Socket corrigido (`--host=localhost`, sem porta TCP, `--no-defaults`) com regressão stub. | CI remota. |
| SDE-06 | **PASS local:** guarda 001 reconhece timestamps nullable e FK `NO ACTION`/`RESTRICT`; adapter restrito à identidade 002 classifica history antes do pré-verificador. Convergência, recovery, DDL parcial, sentinelas, erros fatais e concorrência passaram. Revisão estática favorável. | CI remota; SQLs/fixture históricos permanecem intactos. |
| SDE-07 | **PASS local:** dump privado → restore → 001/002 → rerun → integração SQL, snapshots por SHA-256 (sem `cmp`), origem preservada. Integração TypeScript na candidata passou também após upgrade legado. | O exemplo manual de recuperação de dados reais não foi executado separadamente; não certifica upgrade entre majors nem recuperação de produção. |
| SDE-08 | **PASS local; CI pendente:** Bake, API, integração MySQL na candidata e HTTPS/JWKS passaram. Mesmas imagens usadas sem rebuild nem bind de código; metadados abaixo. | CI remota no futuro SHA publicado, após revisão/commit/PR com o usuário. |

Em `backend/`, instalação congelada, audits all/prod no limite high, lint,
typecheck, build e `test:ci` passaram, cada um com exit 0. Foram 9 suítes e
86 testes; cobertura statements/lines 94,45%, branches 86,96%, functions
98,52%. Restam cinco moderadas de desenvolvimento; produção sem vulnerabilidades.
Comandos exatos e status: `/tmp/opencode/sde-resume-app/exits.jsonl`.

`docker buildx bake --load --metadata-file ... --progress=plain` construiu
uma vez as candidatas locais `ff8a84a-dirty-7770dc7e`:

- `stock-api`: `sha256:aa9083b7cc3f722dd6851f38758db7a0a03d21ed6facaac793dc48081dd843a7`.
- `stock-gateway-tests`: `sha256:71c356921daca62fba4b4f89dc721da05de007c24c527475540829cb9eb7c63a`.
- `candidate-source-match.json` confirma fontes/testes/lock/Dockerfile iguais
  ao host e 164 arquivos `dist` idênticos entre runtime e candidata de testes.
  Isso identifica as imagens locais da árvore suja, não um SHA publicável.
- Integração: `docker run --rm --pull=never ... pnpm test:integration`, exit 0.
  `integration.log`: concorrência, rollback, paginação e preço passaram.
- Gateway: `compose up --no-build --no-deps --abort-on-container-exit
  --exit-code-from gateway-tests gateway-tests`, exit 0. `gateway-e2e.log`
  registra PASS com certificado/JWKS efêmeros. O teste desabilita confiança TLS
  para o certificado autossinado, não certifica PKI de produção.
- Projeto `sde-app-7770dc7e`, HTTPS só em `127.0.0.1:32768`; labels, mounts e
  IDs conferidos antes de teardown. Containers/volume/rede removidos;
  imagens e cache de build retidos. Logs e manifests ficam em
  `/tmp/opencode/sde-resume-app/`; nenhum dump/segredo é evidência pública.

Falhas intermediárias preservadas em `/tmp/opencode/sde-resume-db/`:
socket com host TCP (`ERROR 2047`), ausência de `cmp`, recusa do shape legado
real e erro 1054 do verificador 002 contra history de duas colunas.
Não são falhas de autenticação disfarçadas nem motivo para ampliar grants.

### Banco: comandos e resultados reconciliados

O harness local `sde-resume-db/harness.py` usa `dc` como
`docker compose --project-name sde-db-6da2123729 --env-file <arquivo privado>
-f <cópia Linux>/docker-compose.yml`. Conferiu ausência inicial de projeto/volume,
e depois IDs, labels, mounts read-only e nenhuma porta publicada antes de cada
operação destrutiva. Não acessou dados de desenvolvimento.

| Check efetivo | Resultado / log em `/tmp/opencode/sde-resume-db/` |
| --- | --- |
| `dc up -d --wait --wait-timeout 180 db`; inspeção do entrypoint e baseline | Exit 0; `up-fresh.log`, `entrypoint.log`, `bootstrap-history.log`, `initdb-current*.log`. |
| `dc exec -T db sh /tmp/sde-provisioning/tests/provision.sh` com opt-in, inicializador e admin socket | Exit 0 em ambos modos; `provision-off-attempt4.log`, `provision-on.log`; `bootstrap-probes.log` cobre também bootstrap/roles/esquema vizinho. |
| `dc exec -T -e MYSQL_TEST_ALLOW_DESTRUCTIVE=1 -e MYSQL_TEST_MIGRATIONS_DIR=/tmp/sde-restore-migrations ... db sh < db/recovery/tests/restore.sh` | Exit 0; `restore-attempt5.log`, `restore/sde-restore-evidence/restore-summary.txt`. Exercício completo em cerca de 2,84 s neste fixture pequeno; não é estimativa de recuperação de produção. |
| `dc run --no-deps --entrypoint /bin/sh ... migrate -ec 'MYSQL_TEST_PASSWORD="$MYSQL_PASSWORD" MYSQL_TEST_LOG_DIR=/tmp/sde-matrix-evidence sh /migrations/tests/migrate.sh'` com opt-in e alvo conferido | Exit 0, 18 cenários em cerca de 46 s; `matrix-attempt6.log`, logs internos sanitizados. Convergência estrutural/history de vazio, pré-001 e final-001; timestamps/durações conferidos semanticamente, não por igualdade. |
| Dois `dc run --rm --no-deps migrate` concorrentes sobre fixture legada privada | Ambos exit 0; `concurrent-{1,2}-attempt3.log`. Uma aplicação de cada SQL001/002; segundo runner relê history; saldo conhecido 7. Timeout de lock também passou dentro da matriz. |
| `docker run --rm --pull=never --network sde-db-6da2123729_internal ... stock-gateway-tests:ff8a84a-dirty-7770dc7e pnpm test:integration` | Exit 0; `final-candidate-integration.log`, `final-invariants.log`: zero saldos inválidos, dois markers e saldo conhecido preservado. Mesma candidata, sem rebuild. |

Comandos completos sem valores secretos em `commands.jsonl`; todos os exit
codes, inclusive falhas anteriores, em `exits.tsv`. O runner final da árvore
e da cópia Linux tem SHA-256
`14c3159563497786a0f2e2c9e3fdde6c011362bf2336459a5dd02882933fbbcb`.
A reconciliação usa o manifesto final, não hashes intermediários de revisão.
Os gates foram renovados nesse hash; `runner-hash-proof.json` registra também
que a diferença para o snapshot da revisão era somente indentação.
`source-final.sha256` identifica os 21 artefatos DB finais e confirma
igualdade entre raiz e cópia Linux. Teardown exclusivo exit 0, sem containers,
volumes (inclusive anônimos) ou redes próprios remanescentes; credenciais
temporárias removidas. Evidências em `exits.tsv` e registros de teardown.

Configuração gerada conforme Operação: exit 0 em base/local/db-port/gateway/
gateway-test, permissão `600` e três credenciais distintas; evidência
`/tmp/opencode/sde-resume/documented-config.log`. Não lê templates locais.
O manifesto final da entrega fica em `/tmp/opencode/sde-resume/final-files.sha256`.
`python3 /tmp/opencode/sde-resume/verify-final.py` valida diff/whitespace,
preservação dos arquivos locais, SQLs históricos, 45 links locais, 21 blocos
shell de documentos e YAML/27 blocos shell/Python embutido do workflow
(inspeção estática, não Actions). Resultado em `final-static.log`.

**Limites de entrega:** somente validação local Docker, não workflow remoto.
Não houve publicação de imagens, scan/SBOM para publicação externa, upgrade
físico 8.x→9.7, ensaio com dados reais ou checkout limpo do commit final ainda
inexistente. Revisão conjunta antes de commit/PR é o próximo gate; não liberar
deploy nem marcar a DoD completa antes de CI verde no SHA efetivamente testado.

## Execução anterior — histórico de 14/12/2026

Estado inicial revalidado: branch `feat/safe-data-evolution`, HEAD
`0d5f71e40ece5cb3fe04c2c7c1c78f7f72be4c03`. Comparação com
`origin/develop` **disponível localmente**, em
`36967462e1e6802b3ad246cde2f71cb2bb125f55`; `git ls-remote origin
refs/heads/develop` confirmou a mesma referência (exit 0). Nenhum fetch/push.
As referências por linha e os diagnósticos das seções originais abaixo
descrevem o commit analisado, não certificam a árvore em implementação.

- Todos os achados SDE-01 a SDE-08 se aplicavam ao estado inicial; a tabela
  abaixo registra a implementação atual. As seções originais preservam
  diagnóstico/aceite histórico, não uma nova lista de defeitos ainda presentes.
- `docker version` e `docker compose version`: exit 1, integração WSL ausente.
  `docker.exe version`: exit 1, daemon Docker Desktop Linux inacessível.
  MySQL local é cliente/servidor **MariaDB 10.11**, não substitui a imagem
  MySQL fixada e não será usado para testes destrutivos.
- Node `v22.23.5`; Corepack `0.36.0`; pnpm no diretório `backend/`
  `12.14.0` (a raiz resolve outra versão, portanto executar pelo backend).
  `gh` ausente; não há execução remota autorizada/disparada nesta sessão.
- Alterações iniciais em `codemap.md`, `docs/README.md` e Rota 1 foram
  preservadas; arquivos locais sem ponto, `.ignore.txt` e `AGENTS.md` não
  serão incluídos. Este guia não rastreado é editado por solicitação explícita.
  Snapshot sanitizado do estado inicial em `/tmp/opencode/sde-evidence/`.

### Situação por item na árvore de trabalho (sem commit)

| Item | Status e implementação | Aceite atendido / ainda pendente |
| --- | --- | --- |
| SDE-01 | **Implementado; validado com stub/inspeção.** `docker-compose.yml`, `db/bootstrap/001-provision-application-users.sh`, `db/bootstrap/tests/bootstrap.sh`. | Destinos `001-init.sql` antes de `002-provision-application-users.sh`; corpo inteiro em subshell, seguro mesmo source/mode Git `100644`. Stub sh/bash prova isolamento e grants gerados. **Bloqueado:** initdb completo, baseline/saúde/grants/migration na imagem real e checkout Linux limpo. |
| SDE-02 | **Implementado; preflight validado sem banco.** Compose monta `/init.sql:ro`; `db/migrations/tests/{migrate,preflight,artifacts}.sh`. | Opt-in `MYSQL_TEST_ALLOW_DESTRUCTIVE=1` e inicializador legível antes de conexão/DROP; override `MYSQL_TEST_INIT_FILE`; probes corretos em information_schema. Matriz ampliada mantém os nove cenários originais e restaura baseline válido ao sucesso. **Bloqueado:** PASS da matriz real no container. |
| SDE-03 | **Implementado; diagnóstico validado por stub.** Bootstrap, provisioning, testes e workflow. | `APPLICATION_ROLE_INHERITANCE_DENIED` estável; testes distinguem erro de consulta/autenticação de recusa de role. Trap limpa default role/edges/role. **Bloqueado:** concessão/recusa/remoção reais nas duas contas. |
| SDE-04 | **Implementado; configuração estática validada.** `.env.example`, `.env.mock`, Compose. | Entradas migrator oficiais; mock `mock-migration-only` distinto. Cinco combinações Compose passaram via `docker.exe config --quiet`; API sem root/migrator. **Pendente:** serviços reais; renderização não prova startup. |
| SDE-05 | **Implementado; preflight/stub validado.** `db/provisioning/provision-application-users.sh`, `db/provisioning/tests/{provision,preflight}.sh`, workflow/runbook. | Suíte usa contas/schemas exclusivos, excesso em ambas contas, provisão repetida, rotação com autenticação nova/recusa antiga 1045, DML e negações por códigos de autorização, roles em ambas. Protocolo administrativo socket opcional; GRANT migrator escapa `_` conforme `partial_revokes` para não alcançar schema vizinho. **Bloqueado:** execução MySQL, readiness/transações e rotação reais. |
| SDE-06 | **Implementado; discovery/gate Git validados sem banco.** `db/migrations/tests/`, Rota 1/MySQL/decisões. Runner e SQL históricos intactos. | Casos de lacuna, desconhecida/mais nova, descrição, 001 alterada, órfãos, duplicata, companions ausentes, DDL realmente parcial e revalidação. Sentinelas de DDL/markers; `check-immutable.sh BASE_REF` protege SQLs já existentes na base, inclusive companions; aceita commit/árvore. **Bloqueado:** recusas/recovery/lock reais. Checksum persistido continua **somente primária**; genéricas registradas não são reverificadas, 001 é exceção. |
| SDE-07 | **Implementado; preflight validado, exercício bloqueado.** `db/recovery/tests/{restore,preflight}.sh`, `docs/operations/schema-recovery.md`, runtime. | Runbook seguro e automação de dump privado → restore → 001/002 → integração SQL com saldos conhecidos, rerun e cleanup exclusivo. **Pendente:** executar/medir restore e integração candidata; não há prova runtime. Alvo é imagem MySQL 9.7.4 fixada; overlays 8.x são históricos, fora do suporte desta entrega. |
| SDE-08 | **Implementado na configuração; gate remoto bloqueado.** `.github/workflows/backend-ci.yml`, docs de operação/testes. | Integração usa candidata build do Bake sem rebuild; API/gateway usam runtime candidata. Projeto por run/attempt, logs de one-shots, cobertura/metadados/IDs/hashes enviados em sucesso/falha. PR/push main/develop/dispatch; dispatch compara merge-base com origin/develop. **Pendente:** commit final autorizado, PR/dispatch disponível, workflow verde com SHA/IDs reais. Nenhuma imagem foi construída nem CI remota disparada nesta sessão. |

Contrato adicional: mantenha `@@GLOBAL.partial_revokes` estável durante
bootstrap/provisioning. `0` exige escape de `_` só no GRANT database-level;
`1` usa nome literal. Grants runtime continuam table-level. Troca de senha
exige fechar/recriar pools e atualizar o ambiente do healthcheck em sequência;
não se promete rotação sem indisponibilidade.

Foi observado também um bloqueio real do audit da CI: `cross-spawn@7.0.6`
transitivo tinha duas vulnerabilidades high e uma critical. Atualização
dirigida no `backend/pnpm-lock.yaml` para `7.1.2`, sem dependências diretas
ou override novo. Audit após a correção: all/prod exit 0 no limite high;
restam cinco moderadas de desenvolvimento e nenhuma em produção.

### Evidência local final e limites

Evidência aplica-se à **árvore sem commit sobre `0d5f71e`**, não a um novo
SHA publicado. Nenhum stage, commit, push, PR ou dispatch foi feito. O manifesto
`/tmp/opencode/sde-evidence/final-files.sha256` identifica os arquivos entregues;
logs são locais à sessão, não artefatos de uma execução remota.

| Comando/check real | Resultado e evidência |
| --- | --- |
| Em `backend/`: `corepack pnpm install --frozen-lockfile` após correção dirigida do lock | Exit 0; `backend-cross-spawn-install-frozen.log`. |
| Em `backend/`: `corepack pnpm lint`, `corepack pnpm test:typecheck`, `corepack pnpm build`, `corepack pnpm test:ci` | Todos exit 0, **repetidos após o lock final**. `backend-final-*.log`, `backend-final-exits.tsv`; 9 suítes/86 testes. Cobertura: statements/lines 94,45%, branches 86,96%, functions 98,52%. |
| Em `backend/`: `corepack pnpm audit --audit-level=high`, `corepack pnpm audit --prod --audit-level=high` | Ambos exit 0 no lock final; `backend-cross-spawn-audit-{all,prod}.log`. O audit inicial exit 1 foi preservado em `backend-audit_--audit-level=high.log`; não foi ignorado. |
| `sh -n` nos 13 scripts `db/**/*.sh`; cinco suítes sem banco; `check-immutable.sh origin/develop` e `check-immutable.sh HEAD` | Todos exit 0; `final-shell.log`. Stubs/Git temporário apenas; nenhuma conexão a banco real. |
| `docker.exe compose --env-file .env.mock -f docker-compose.yml [overlays] config --quiet` | Exit 0 para base/local/db-port/gateway/gateway-test; `lane-a-static.log` e harness `lane-a-static.py`. Caminhos TLS fictícios explícitos; WSLENV encaminha mock ao cliente Windows. Não valida mounts/startup no Linux. |
| `docker.exe buildx bake --print` com variáveis mock encaminhadas | Exit 0; `bake-static.log`: targets runtime/build e tags conferidos, sem build. Primeira tentativa sem ambiente mock falhou por variável requerida; `bake-print.stderr` preserva esse diagnóstico. |
| Python/PyYAML, `bash -n` e compile do Python embutido no workflow | Exit 0; `final-workflow.log`: 27 blocos e assertions de gatilhos, projeto, integração na candidata e upload always. Não é actionlint nem execução Actions. |
| Python: links locais e sintaxe dos blocos shell de nove documentos; hashes dos seis SQLs históricos e constantes init/CI | Exit 0; `final-docs-config.log`: 25 links, 20 blocos; artefatos históricos byte a byte iguais ao HEAD inicial. Runner original também sem diff. |
| `git diff --check`; `python3 /tmp/opencode/sde-evidence/final-validate.py` | Exit 0; `final-shell.log` e `final-whitespace.log`. Para novos arquivos, `git diff --no-index --check` retorna 1 por diferença normal, sem diagnóstico de whitespace; o harness confere isso explicitamente. Arquivos locais preexistentes não foram incluídos. |
| Revisão de segurança/integração por segundo agente | Parecer estático condicional favorável; corrigidos e reinspecionados restore sobre destino com baseline residual e flag inválida `compose run --no-build`. Integração agora usa `docker run --pull=never`; `compose-run-no-build-rejected.log` preserva reprodução exit 1 da opção inválida, `docker run --help` exit 0. |
| Consulta read-only da API GitHub, workflow `backend-ci.yml`, `head_sha=0d5f71e...` | `total_count=0`, nenhum run desse HEAD; `ci-query.json`. Não prova ausência de runs de merge SHA de PR. Não há run possível da árvore final ainda não publicada. |

Todos os caminhos de logs na tabela são relativos a
`/tmp/opencode/sde-evidence/`, exceto quando explícito.

**Gates não executados:** build de imagens; initdb e checkout Linux limpo;
bootstrap/legado/final-001 e convergência reais; locks/recovery/DDL parcial;
provisioning/rotação/roles/negações por autorização na imagem pinada;
dump/restore/integração com dados conhecidos; API/readiness e gateway HTTPS
em containers; workflow remoto no candidato final. MariaDB local não foi
usado. Nenhum volume/banco existente foi acessado ou removido.

Para desbloquear: habilitar Docker Desktop → Settings → Resources →
WSL Integration para esta distro (e iniciar o engine), ou usar host Linux
com Docker/Compose; conferir `docker version` e `docker compose version`.
Executar os comandos isolados abaixo e o runbook, preservando logs inclusive
em falha de initdb. Depois de revisão/autorização, versionar **somente**
arquivos da entrega (este guia incluído explicitamente), publicar o commit e
abrir/atualizar PR. O novo `workflow_dispatch` só aparece na interface após
existir na branch padrão; PR é o caminho disponível antes disso. Associar o
run verde ao SHA efetivamente testado, IDs das imagens e artefato de evidência.
**A definição de pronto ainda não foi atendida.**

## 1. Missão e limites

Concluir a evolução segura do schema e a entrega reprodutível já iniciadas,
sem reescrever a API nem reconstruir funcionalidades existentes. Este documento
é o roteiro de execução; [Rota 1](evolucao-segura-e-entrega-reprodutivel.md)
preserva a intenção e os critérios originais.

Antes de editar:

1. Confira `git status --short --branch` e `git diff develop...HEAD`.
   Revalide as referências abaixo se o HEAD tiver mudado.
2. Leia `db/migrations/migrate.sh`, os scripts de provisioning e o workflow.
   `codemap.md` e os mapas locais ajudam na navegação, mas não provam comportamento.
3. Não inclua nem sobrescreva arquivos locais do usuário. Na análise inicial
   existiam `.ignore.txt`, `backend/.ignore.txt`, `env.example` e `env.mock`
   não rastreados. `.env.example`/`.env.mock` foram removidos no HEAD atual;
   preserve as cópias locais sem incluí-las. Gere configuração privada conforme
   [Operação](../operations/runtime.md#configuração-de-testes-descartáveis).
4. Não edite SQL histórico aplicado para “fazer o checksum passar”, não
   apague markers e não use root no processo HTTP ou no runner de migrations.
5. Nunca execute os testes de banco contra volume de desenvolvimento ou dados
   relevantes. A suíte apaga tabelas, inclusive `products` e `stock_movements`.

Não fazem parte desta conclusão: frontend, workspace/membership, novo provedor
OIDC, emissão de tokens, ORM, microserviços, mudança do contrato HTTP, rollback
automático de DDL ou publicação/CD sem ambiente e aprovação definidos.

## 2. Mapa histórico do commit analisado

Há um commit da branch sobre `develop`, com alterações em 26 arquivos.
O hardening HTTP/JWT, as regras de estoque, a paginação e as transações MySQL
já vieram de `develop`; não são pendências desta branch.

| Área | Entradas | O que já existe |
| --- | --- | --- |
| Schema novo | `db/init.sql:32-47` | History final e baseline 001+002 com descrição, SHA-256 e duração zero. |
| Runner | `db/migrations/migrate.sh:99-205,540-589,617-818` | Descoberta genérica, snapshot, ordem contínua, validação de history, sessão/FIFO, named lock, pós-verificação e recuperação sem marker. |
| Compatibilidade | `db/migrations/001*`, `002_schema_history_integrity*` | Adapter conservador da 001 e bridge explícita do history legado. |
| Contas | `db/bootstrap/001-provision-application-users.sh`, `db/provisioning/provision-application-users.sh` | Bootstrap e provisão/rotação administrativa, grants separados e recusa de roles concedidas às contas. |
| Orquestração | `docker-compose.yml:5-74` | Root no banco, migrator no serviço one-shot, runtime na API; API aguarda migration. |
| Imagens | `backend/Dockerfile`, `docker-compose*.yml`, `docker-bake.hcl` | Referências patch+digest; targets runtime/testes com tags por SHA na CI. |
| Testes | `db/migrations/tests/migrate.sh:169-308` | Nove cenários declarados: bootstrap, legado, shape inválido, recovery, bridge, migration genérica, checksum e lock timeout. |
| CI | `.github/workflows/backend-ci.yml` | Checks rápidos, build candidato, permissões, runners concorrentes, MySQL real, gateway HTTPS e artefatos em falha. |

**Implementado não significa validado.** A presença desses mecanismos não
comprova que bootstrap, suite e workflow passam.

Detalhes que agentes precisam preservar:

- Primárias seguem `NNN_palavras_minusculas.sql`, sem dígitos no slug, com
  prefixos contíguos desde 001. A identidade é o stem completo.
- Atualmente **toda** primária exige `.verify.sql` e `.legacy.sql`
  (`migrate.sh:183-190`), não apenas a 001.
- O SHA-256 persistido cobre somente a SQL primária (`migrate.sh:192`).
- Runtime recebe DML apenas em `products` e `stock_movements`, não DML
  irrestrito no schema e não acesso a `schema_migrations`.
- Verificadores decidem aplicação/recuperação de migrations pendentes.
  No fluxo final, migrations genéricas já registradas são puladas; a 001
  possui revalidação especial (`migrate.sh:791-815`). Não prometer detecção
  genérica de toda deriva de schema em reruns.
- As comparações de convergência não devem exigir timestamps ou durações
  idênticos entre bootstrap e upgrade. Compare identidade, descrição,
  checksum, schema e invariantes; valide a semântica dos campos temporais.

## 3. Backlog e critérios originais (consulte o status atual acima)

Prioridades: **P0** bloqueia o caminho feliz/CI; **P1** é necessário para fechar
o contrato de segurança e operação; **P2** é melhoria condicionada ao escopo.
As linhas abaixo são referências do SHA analisado.

### SDE-01 · P0 · Corrigir a inicialização de volume vazio

**Evidência:** o Compose monta `001-provision-application-users.sh` antes de
`init.sql` (`docker-compose.yml:16-17`). O bootstrap concede privilégios de
tabela em `products`/`stock_movements` (`bootstrap:118-119`), antes de o SQL
criar essas tabelas. O arquivo está versionado com modo `100644` e usa
`set -eu` (`bootstrap:5`).
Ordem e modo Git foram confirmados estaticamente; a falha exata de GRANT
e o efeito no entrypoint precisam de reprodução na imagem MySQL pinada.

**Problemas a resolver:**

1. Ordenação: criar o schema antes dos grants de tabela, sem conceder DDL
   temporário ao runtime como atalho.
2. Execução: scripts `.sh` não executáveis podem ser carregados com `source`
   pelo entrypoint oficial. Evitar vazar `set -u`/estado para o entrypoint.
   Conferir o entrypoint da imagem pinada e o comportamento no checkout Linux;
   permissões aparentes no DrvFs/WSL não substituem o modo do índice Git.

**Implementação esperada:** ordenar explicitamente os mounts de initdb,
atualizando referências documentais; garantir isolamento do shell do bootstrap
(modo executável versionado e/ou corpo isolado, conforme entrypoint).
Não basta renomear para `002-*` se o SQL continuar chamado `init.sql`:
ambos os scripts numéricos ainda ordenariam antes dele.

**Aceite:** um projeto Compose novo, sem volume anterior, fica healthy;
baseline 001+002 existe; runtime faz DML e não DDL/history; migrator aplica
migration de teste. Repetir em checkout Linux limpo. Preservar log completo
de initdb, inclusive qualquer falha anterior ao healthcheck.

### SDE-02 · P0 · Viabilizar a suíte no container e corrigir seus probes

**Primeiro bloqueio:** `db/migrations/tests/migrate.sh:19-20,121-123`
resolve o inicializador como `/init.sql` dentro do container. O serviço
`migrate` só monta `/migrations` (`docker-compose.yml:37-38`) e a chamada
da CI (`backend-ci.yml:249-258`) não acrescenta o SQL. A primeira execução
de `reset_bootstrap_schema` tenta ler um arquivo ausente.

**Implementação esperada:** montar `db/init.sql` read-only no caminho
esperado pela suíte, ou tornar o caminho configurável e fornecê-lo nas
chamadas. Validar sua existência **antes de apagar tabelas** e emitir
diagnóstico explícito se faltar. Alinhar CI e comandos documentados.

**Segundo bloqueio:** `prepare_generic_migrations` só executa `CREATE TABLE`
(`db/migrations/tests/migrate.sh:149-154`), mas as linhas **244 e 273**
exigem `SELECT COUNT(*) FROM <tabela>` igual a 1. Tabela recém-criada sem
insert contém **zero linhas**. A linha 302 conta o marker em
`schema_migrations` e está correta; preservá-la. Resolvido o mount, a
asserção 244 impede chegar aos demais cenários.

**Correção dos probes:** consultar `information_schema.tables` com
`table_schema = DATABASE()` e nome exato, ou adotar uma sentinela de dados
deliberada e coerente com o objetivo do teste. Preferir prova de existência
quando a mensagem afirma “table exists”. Não reduzir/remover o cenário.

**Aceite:** a chamada containerizada encontra o inicializador e os nove
cenários chegam a `PASS: db/migrations/tests/migrate.sh`;
os testes ainda provam rerun sem reaplicação, ausência de marker no failpoint,
recuperação verificada e aplicação única pelo detentor da trava.

### SDE-03 · P0 · Alinhar diagnóstico de roles com a asserção da CI

**Evidência:** `.github/workflows/backend-ci.yml:192` exige
`role.*inherit|inherit.*role`. A mensagem em
`db/provisioning/provision-application-users.sh:137` é
`Roles are granted to an application account...`, sem `inherit`.
O padrão não casa com a rejeição correta.

**Implementação esperada:** definir diagnóstico estável e alinhar script/teste.
Não aceitar simplesmente qualquer exit não zero: conexão, autenticação ou
falha de SQL não provam recusa de role.

**Aceite:** conceder role à conta provoca recusa pelo motivo correto; remover
a role permite provisioning. O trap limpa role/default role mesmo em falha.
Preservar o diagnóstico sanitizado como artefato quando o teste falhar.

### SDE-04 · P1 · Completar o caminho oficial de configuração

**Evidência:** `.env.example` e `.env.mock` não definem
`DB_MIGRATION_USER`/`DB_MIGRATION_PASSWORD`; o Compose exige a senha nas
linhas 13 e 35. Comandos documentados usando apenas `.env.mock` não têm
todas as entradas necessárias.

**Implementação esperada:** acrescentar usuário migrator e senha-placeholder
no exemplo; senha explicitamente fictícia e distinta no mock. Atualizar
instruções de cópia/configuração e usar somente templates com ponto.

**Aceite:** `docker compose --env-file .env.mock ... config --quiet` passa
para base, local, DB-port, gateway e gateway-test com as entradas de teste
necessárias. API continua sem root e sem credencial migrator. Nenhum segredo
real entra no diff, log, relatório ou shell history.

### SDE-05 · P1 · Exercitar provisioning e menor privilégio

**Evidência:** há script administrativo, mas o workflow o usa no cenário
negativo de role. Isso não prova criação/rotação bem-sucedida, repetibilidade
ou retirada de grants excessivos em banco existente.

**Implementação esperada:** adicionar teste real isolado que prepare contas
legadas com privilégios excessivos, execute provisioning duas vezes e rode
com senhas rotacionadas. Cobrir as duas contas e conferir o alvo efetivo
da conexão. Os grants são table-level: novas tabelas de negócio exigirão
provisão explícita; não ampliar para `DB_DATABASE.*` no runtime por conveniência.

**Aceite mínimo:**

- Runtime conecta, faz operações de estoque e readiness; `CREATE`, `ALTER`,
  `DROP` e escrita em `schema_migrations` são negados por autorização.
- Migrator aplica DDL/backfill/verificação no schema da aplicação, mas não
  altera outro schema nem administra usuários/grants.
- Provisioning repetido converge, remove permissões antigas indevidas e
  recusa role em qualquer uma das contas.
- Senhas novas autenticam em conexões novas; antigas são recusadas conforme
  a estratégia de rotação definida. Documentar recriação dos processos/pools;
  não prometer rotação sem indisponibilidade automaticamente. Sequenciar a
  rotação considerando que o healthcheck do banco usa `DB_PASSWORD`:
  trocar apenas o ambiente antes da senha no banco deixa o serviço unhealthy.
- Validar entradas inválidas e caracteres permitidos nas senhas sem imprimir
  valores. Não mascarar erro de conexão como negação de privilégio.

### SDE-06 · P1 · Fechar contratos e cobertura do runner

**Evidência:** o runner contém rejeições de gap, versão desconhecida/mais nova,
descrição/checksum divergente (`migrate.sh:540-589`), mas a suíte atual cobre
principalmente alteração da primária 002 e shape legado inesperado.

**Implementação esperada:**

1. Acrescentar casos de history com lacuna, versão mais nova/desconhecida,
   descrição divergente, checksum histórico 001 alterado, artefatos órfãos,
   prefixo duplicado e companion ausente.
2. Cobrir DDL realmente parcial, distinto do failpoint que ocorre **depois**
   de todo SQL: nem estado final nem legado deve autorizar reaplicação/marker.
3. Em cada recusa, verificar exit não zero, diagnóstico específico e ausência
   de DDL/marker posterior com sentinela. Fazer mutações só em cópias privadas.
4. Resolver a divergência entre “cada arquivo recebe SHA-256” na Rota 1 e o
   checksum apenas da primária. Documentar a decisão: manter contrato limitado
   à primária com proteção explícita de imutabilidade dos companions, ou
   versionar integridade do conjunto sem reescrever checksums históricos.
   Não introduzir uma migration 003 permanente apenas para servir de teste.
5. Explicitar a política de revalidação de migrations genéricas já registradas.
   Não executar indiscriminadamente verificadores antigos se migrations
   posteriores puderem legitimamente substituir seus invariantes.
6. Alinhar a Rota 1 ao contrato estrito atual de companions obrigatórios
   (opção de menor mudança), ou justificar e testar qualquer flexibilização.
   Um companion não deve devolver `verified`/`legacy-compatible` cegamente:
   ele autoriza recovery ou DDL não transacional.

**Aceite:** nova migration sintética funciona sem editar o runner; regressões
de integridade falham antes de DDL pendente; documentação e testes descrevem
exatamente as garantias adotadas, sem alegar checksum dos companions hoje.

### SDE-07 · P1 · Tornar recuperação operacional reproduzível

**Evidência:** `docs/operations/runtime.md:35-52` exige backup/restore, mas
não oferece um exercício completo; a Rota 1 exige runbook exercitado.
O procedimento atual inclui placeholders de senha em linha de comando,
embora instrua a não registrar segredos.

**Implementação esperada:** criar runbook com pré-condições, comandos seguros
de injeção de segredo, backup consistente, restauração em destino descartável,
conferência de dados/schema/history e critérios de liberação. Cobrir checksum
mismatch, timeout de lock e migration parcial. Registrar responsável,
incident ID quando aplicável, SHA/imagens, versões e backup utilizado.

O procedimento administrativo também precisa informar como alcançar o banco:
o Compose base não publica a porta, enquanto o script fora do container usa
`127.0.0.1:3306`. Preferir execução administrativa na rede Compose, com
`MYSQL_HOST=db`, ou explicitar o overlay de porta e `MYSQL_PORT=3307` no host.
Não copiar o exemplo de placeholders de segredo literalmente para o shell.

**Aceite:** exercício dump → restore → migration → integração com dados
conhecidos, evidência sanitizada e exit codes. Não “corrigir” history por
UPDATE/DELETE para liberar deploy. Sem rollback automático de DDL.

**Versões:** definir claramente quais versões/volumes são suportados.
Os overlays 8.0/8.4 só substituem `db.image`; sua existência não valida
upgrade. Se essas origens permanecerem suportadas, adicionar exercício
compatível em cópia descartável, seguindo a matriz oficial MySQL. Nunca
montar um volume 9.7 em uma imagem anterior. Se forem apenas ferramentas
históricas sem suporte, registrar isso e ajustar a matriz de aceite.

### SDE-08 · P1 · Fechar evidência de entrega no SHA final

**Implementação esperada:** reconciliar os trabalhos anteriores, executar
o workflow completo no artefato final e associar SHA, IDs das imagens,
relatórios e logs à execução. A CI dispara em PR e em push para
`main`/`develop`, não em todo push desta feature (`backend-ci.yml:3-6`).
Abrir/atualizar PR ou definir gatilho explícito; push isolado não prova gate.

**Aceite:** build por SHA reutilizado sem rebuild no E2E; migration,
integração e gateway passam; diagnósticos em falha são preservados.
Hoje `test:integration` roda no host (`backend-ci.yml:261-266`), enquanto
API/gateway usam imagens candidatas. Para cumprir a leitura estrita da
Rota 1, executar a integração na imagem de testes construída pelo Bake,
ou registrar a exceção com justificativa. A imagem runtime não tem
testes/tsx; não adicionar devDependencies à produção como atalho.
Publicar cobertura/metadados de sucesso se forem necessários para a
rastreabilidade exigida pela Rota 1 — hoje o upload é só em falha
(`backend-ci.yml:290-307`). Marcar os checkboxes da rota somente com evidência.

### Melhorias condicionadas · P2

- Avaliar `--skip-reconnect`/identidade da sessão do cliente MySQL e testar
  perda de conexão: lock não deve ser perdido silenciosamente. Confirmar o
  comportamento da versão pinada antes de classificar como bug reproduzido.
- Cache Buildx pode reduzir custo, mas ausência de cache não invalida pinning.
- Scan de imagem e SBOM são necessários antes de publicação externa conforme
  a Rota 1; não criar registry/CD apenas para fechar esta branch.
- Digest fixa uma entrada, não garante build byte a byte idêntico: a imagem
  runtime ainda faz instalação de dependências. Não prometer hermeticidade
  que o projeto não testa.

## 4. Divisão recomendada entre agentes

| Lane | Escopo de escrita | Dependências | Dono da validação |
| --- | --- | --- | --- |
| A — bootstrap/config | `db/bootstrap/`, `docker-compose.yml`, `.env.example`, `.env.mock` | SDE-01/04; primeiro estabilizar banco novo | A: initdb/grants/config em Linux limpo |
| B — runner/testes | `db/migrations/migrate.sh`, `db/migrations/tests/` | SDE-02/06; não editar SQL histórico | B: matriz isolada e sentinelas |
| C — provisioning/CI | `db/provisioning/`, `.github/workflows/backend-ci.yml` | SDE-03/05/08; aguarda A/B para gate completo | C: provisão, roles, rotação e workflow |
| D — documentação operacional | `docs/`, READMEs | SDE-07; usa decisões e comandos finais de A/B/C | D: links, comandos e exercício registrado |

Cada lane entrega diff, comandos exatos, exit codes, trechos relevantes de
logs e limitações. Coordenador decide antes qualquer alteração de arquivo
compartilhado, reconcilia todos os writers e executa o gate final uma vez.
Se um fix posterior mudar o comportamento testado, a evidência anterior
precisa ser renovada. Não solicitar suite inteira a todas as lanes.

## 5. Roteiro de validação

### Checks sem banco

Na raiz, com Node de `.nvmrc` e pnpm de `backend/package.json`:

```sh
git diff --check
sh -n db/bootstrap/001-provision-application-users.sh
sh -n db/provisioning/provision-application-users.sh
sh -n db/migrations/migrate.sh
sh -n db/migrations/tests/migrate.sh
git ls-files -s db/bootstrap/
corepack pnpm --dir backend install --frozen-lockfile
corepack pnpm --dir backend lint
corepack pnpm --dir backend test:typecheck
corepack pnpm --dir backend build
corepack pnpm --dir backend test:ci
corepack pnpm --dir backend audit --audit-level=high
corepack pnpm --dir backend audit --prod --audit-level=high
```

Atualizar o caminho do bootstrap nos comandos se SDE-01 o renomear.
O `npm test` da raiz é placeholder; não valida o backend.
Para garantir pnpm `12.14.0` do `packageManager`, execute Corepack a partir
de `backend/` (`corepack pnpm install ...`, sem `--dir backend`); fora desse
diretório o Corepack desta máquina seleciona outra versão.
Na raiz, rode também:

```sh
sh db/bootstrap/tests/bootstrap.sh
sh db/provisioning/tests/preflight.sh
sh db/migrations/tests/preflight.sh
sh db/migrations/tests/check-immutable-test.sh
sh db/migrations/tests/check-immutable.sh origin/develop
sh db/recovery/tests/preflight.sh
```

Esses checks usam stubs/repositório Git privado, não um banco real.

### Docker: isolamento obrigatório

Prepare `SDE_TEST_ENV` conforme [Operação](../operations/runtime.md#configuração-de-testes-descartáveis)
e use projeto único por execução. Exemplo Bash somente para a matriz de
migrations, não para o E2E completo:

```bash
set -euo pipefail
export COMPOSE_PROJECT_NAME="sde-audit-$(date +%s)-$$"
dc() {
  docker compose --env-file "$SDE_TEST_ENV" \
    -f docker-compose.yml "$@"
}
cleanup() {
  status=$?
  dc logs --no-color > "/tmp/opencode/${COMPOSE_PROJECT_NAME}.log" 2>&1 || true
  dc down --volumes --remove-orphans || true
  exit "$status"
}
trap cleanup EXIT
dc config --quiet
dc up -d --wait --wait-timeout 180 db
dc run --rm --no-deps --entrypoint /bin/sh \
  -e MYSQL_TEST_ALLOW_DESTRUCTIVE=1 \
  -e MYSQL_TEST_HOST=db -e MYSQL_TEST_PORT=3306 \
  migrate -ec '
    export MYSQL_TEST_USER="$MYSQL_USER" MYSQL_TEST_PASSWORD="$MYSQL_PASSWORD"
    export MYSQL_TEST_DATABASE="$MYSQL_DATABASE"
    exec sh /migrations/tests/migrate.sh
  '
```

O serviço encaminha apenas sua credencial de migrator; `/init.sql` já
está montado read-only. Este exemplo não publica porta MySQL.
Não reutilizar um `COMPOSE_PROJECT_NAME` de trabalho. Revisar o projeto/alvos
antes do teardown; `down --volumes` é destrutivo.

Para o gate completo, seguir os passos efetivos de
`.github/workflows/backend-ci.yml`: grants/provisioning, fixture legada,
runners concorrentes, matriz, integração, certificado/JWKS efêmeros e gateway.
Também isolar nomes, portas quando publicadas e logs. Executar configuração
dos overlays não substitui subir e testar seus serviços.

## 6. Evidência histórica da análise inicial e definição de pronto

Esta revisão é documental/estática; não apresenta resultados históricos de
`feat/api-hardening` como validação desta branch. Os checks executados e seus
limites devem ser mantidos abaixo ao atualizar este documento.

- Comparação `develop...HEAD`, modo Git do bootstrap e leitura de código.
- Inspeção somente dos nomes de variáveis dos templates oficiais: faltam
  ambas as entradas `DB_MIGRATION_*`.
- Comparação do regex da CI com o diagnóstico real: não corresponde.
- Asserções de probes confrontadas com o SQL gerado: não há INSERT.

| Verificação executada | Resultado |
| --- | --- |
| `git diff --check` | Exit 0. |
| `sh -n` nos quatro scripts de bootstrap/provisioning/runner/testes | Exit 0 em cada comando. |
| Python: links Markdown locais dos cinco documentos criados/alterados | 29 destinos existentes; exit 0. |
| `bash -n`/`sh -n` nos dois blocos shell deste guia | Exit 0 em ambos. |
| Python `hashlib.sha256`: primárias 001/002 contra constantes em `init.sql` e CI | Correspondem; exit 0. |
| `git ls-files -s db/bootstrap/001-provision-application-users.sh` | Exit 0; modo `100644`. |
| `docker version` | Exit 1: Docker indisponível nesta distro WSL; integração não ativada. |

Não foram executados instalação de dependências, suite do backend, build,
containers ou restore nesta revisão documental. Sintaxe, leitura e hashes
não comprovam comportamento de GRANT, entrypoint, lock, restore ou gateway.
Docker/MySQL/CI no SHA final continuam gates de execução, não resultados
presumidos por esta análise.

Checklist atual (resultados locais da retomada; não confundir com CI remota):

- [x] SDE-01/02/03 corrigidos, com regressões cobrindo cada falha.
- [x] Configuração privada documentada funciona sem templates locais.
- [x] Bootstrap e caminhos de schema suportados convergem na imagem pinada.
- [x] Runtime sem DDL/history; migrator restrito; provisão/rotação comprovadas.
- [x] Contratos de checksum/companions/revalidação documentados e testados.
- [x] History inválido ou estado parcial não executa DDL posterior.
- [x] Backup/restore e recuperação exercitados em ambiente descartável.
- [ ] Workflow completo verde no SHA final, com artefato candidato identificado.
- [ ] Checkout Linux limpo do commit final (a cópia da árvore validada não o substitui).
- [x] Rota 1, runbook, README e nomes de scripts refletem o código entregue.
- [x] Relatório final lista mudanças, evidências, pendências aceitas e riscos;
      “não executado” nunca é apresentado como “passou”.
