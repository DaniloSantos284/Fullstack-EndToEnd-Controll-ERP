# Testes do backend

Jest 30.5.2 executa os testes TypeScript com `ts-jest`; Supertest exercita a aplicação Express sem abrir uma porta fixa. O projeto usa pnpm 12.14.0 e Node.js 22 LTS.

## Comandos

Execute no diretório `backend/` após `corepack pnpm install --frozen-lockfile`:

| Comando | Finalidade |
| --- | --- |
| `corepack pnpm test` | Executa as suítes unitárias e HTTP. |
| `corepack pnpm test:watch` | Executa Jest em modo watch. |
| `corepack pnpm test:coverage` | Gera cobertura V8 em `coverage/`. |
| `corepack pnpm test:ci` | Executa Jest sequencialmente, em modo CI, com cobertura. |
| `corepack pnpm test:typecheck` | Confere tipos de fontes e testes sem emitir arquivos. |
| `corepack pnpm test:integration` | Executa a verificação contra MySQL real; exige banco descartável configurado. |
| `corepack pnpm test:gateway` | Executor interno do E2E Nginx; deve ser chamado pelo serviço Compose `gateway-tests`, não diretamente no host. |

## Escopo coberto

As suítes em `tests/unit/` exercitam invariantes de domínio, regras de estoque, preço e o repositório transacional simulado. As suítes em `tests/http/` cobrem contratos de produto, paginação, erros, request ID, healthchecks, autenticação de gateway, rate limit, `Cache-Control: no-store` e media type JSON.

`tests/integration/mysql-stock.ts` não é carregado pelo Jest. Ele abre uma conexão MySQL real, verifica concorrência de saídas, rollback após falha de insert, paginação e preço; a CI também o executa depois de aplicar a migração em um schema legado.

[`../../db/migrations/tests/migrate.sh`](../../db/migrations/tests/migrate.sh) é a matriz real do runner e roda no container `migrate` com credencial de migrator. Exige banco/projeto descartáveis e `MYSQL_TEST_ALLOW_DESTRUCTIVE=1`; valida `/init.sql` antes de qualquer DROP (`MYSQL_TEST_INIT_FILE` permite override). Seus 18 cenários cobrem bootstrap/legado/bridge, 003 sintética, rerun, history/artifacts inválidos, checksum, DDL parcial, failpoint/recovery e lock, além de NULLs legados, deriva de timestamps/FK e recusa pré/pós-DDL da bridge 002. Compara schema/history entre bootstrap e upgrades sem exigir clocks/durações idênticos; ao sucesso restaura baseline válido para a integração seguinte. `MYSQL_TEST_LOG_DIR` permite preservar logs privados do runner.

Sem banco, execute na raiz `sh db/bootstrap/tests/bootstrap.sh`, `sh db/migrations/tests/preflight.sh`, `sh db/migrations/tests/check-immutable-test.sh` e `sh db/recovery/tests/preflight.sh`. São stubs/preflight, não evidência de MySQL real. O gate `sh db/migrations/tests/check-immutable.sh origin/develop` recusa alteração/remoção dos SQLs diretos já presentes nessa base, inclusive companions.

A CI está configurada para provisioning repetido/rotação, roles nas duas contas e negações por códigos MySQL, usando contas exclusivas separadas do healthcheck. O [exercício de recuperação](../../docs/operations/schema-recovery.md) valida dump/restore com dados conhecidos. Integração e gateway usam a imagem de testes candidata já construída pelo Bake; a imagem runtime continua sem devDependencies. Execuções reais e bloqueios ficam no [guia da branch](../../docs/data/prompt-ia-feat-safe-data-evolution.md).

`tests/integration/nginx-gateway.ts` também não é carregado pelo Jest. O overlay `docker-compose.gateway-test.yml` executa-o dentro da rede Docker: ele cria JWKS e tokens efêmeros, percorre HTTPS Nginx e `auth_request`, e valida `503` sem JWKS, `401` para tokens inválidos, `403` para escopo insuficiente e `200` com escopo de leitura. Não há chaves privadas estáticas ou provedor externo.

## Isolamento

`tests/setup-env.ts` define ambiente de teste e `tests/setup-jest.ts` substitui `src/infra/db/mysql/connection.ts` por `tests/helpers/database.ts` antes de importar `src/app.ts`. Assim, os testes unitários e HTTP não iniciam pool real nem leem `backend/.env`. Cada teste começa com mocks de consulta/transação sem resposta configurada, evitando sucesso simulado acidental.

Os testes com mocks não comprovam SQL, DDL ou locks do MySQL. Para essa evidência, use `test:integration` com o Compose descrito no [README do backend](../README.md).
