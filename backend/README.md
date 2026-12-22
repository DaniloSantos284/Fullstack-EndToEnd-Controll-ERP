# Backend

Serviço HTTP de estoque em Express e TypeScript. Ele é executado como processo Node ou pelo Compose da raiz do repositório.

## Pré-requisitos

- Node.js 22.23.5 LTS, dentro do intervalo `>=22.13.0 <23` (na raiz do repositório, `nvm use` lê `.nvmrc`; Dockerfile e CI fixam o mesmo patch por digest).
- Corepack habilitado para usar pnpm 12.14.0.
- MySQL 9.7.4 para execução fora do Docker, ou Docker Engine com Compose para subir o ambiente descartável. Os overlays 8.0/8.4 são destinados apenas à manutenção de cópias de volumes; consulte a documentação de operação antes de usá-los.
- Python 3 para gerar a configuração descartável; OpenSSL para o teste HTTPS.

Na primeira instalação:

```bash
corepack enable
corepack pnpm install --frozen-lockfile
```

O lockfile é a fonte de versões. Não use `npm install` nem gere `package-lock.json`.

## Configuração de ambiente

O módulo de configuração exige `DB_HOST`, `PORT_DB`, `DB_USER`, `DB_PASSWORD` e `DB_DATABASE`. Para desenvolvimento sem Docker, crie `backend/.env` (ignorado pelo Git):

```dotenv
NODE_ENV=development
PORT=3333
DB_HOST=127.0.0.1
PORT_DB=3307
DB_USER=stock_user
DB_PASSWORD=uma-senha-local
DB_DATABASE=stockdb
DB_CONNECTION_LIMIT=10
JSON_BODY_LIMIT_KB=64
RATE_LIMIT_WINDOW_MS=60000
RATE_LIMIT_MAX_REQUESTS=100
TRUST_PROXY_HOPS=0
SHUTDOWN_TIMEOUT_MS=10000
```

Variáveis de JWT são necessárias somente para o endpoint interno usado pelo gateway: `JWT_ISSUER`, `JWT_AUDIENCE` e `JWT_JWKS_URL` devem ser configuradas juntas. Em produção, a URL JWKS deve usar HTTPS. `JWT_READ_SCOPE` e `JWT_WRITE_SCOPE` têm os padrões `inventory:read` e `inventory:write`.

## Banco e migrações

Para um ambiente descartável, gere `SDE_TEST_ENV` conforme a
[configuração de testes](../docs/operations/runtime.md#configuração-de-testes-descartáveis).
Não há template de ambiente versionado:

```bash
cd ..
docker compose --env-file "$SDE_TEST_ENV" -p "$COMPOSE_PROJECT_NAME" -f docker-compose.yml -f docker-compose.db-port.yml up -d --build --wait
cd backend
```

Defina antes um `COMPOSE_PROJECT_NAME` novo e confira portas/volumes; nunca use
esse ambiente fora de testes. Para desenvolvimento persistente, siga abaixo.

Para subir o MySQL local e disponibilizá-lo para o processo Node:

```bash
cd ..
# Crie .env privado com DB_ROOT_PASSWORD, DB_PASSWORD e DB_MIGRATION_PASSWORD
# distintos, conforme docs/operations/runtime.md; chmod 600 .env.
docker compose -f docker-compose.yml -f docker-compose.db-port.yml up -d --build --wait
cd backend
```

Um volume novo recebe `db/init.sql` como `001-init.sql`, antes dos grants do bootstrap `002-provision-application-users.sh`, com o baseline checksummed de `001_harden_inventory` e `002_schema_history_integrity`. Em volume criado antes do hardening, o serviço `migrate` preserva o adapter seguro de 001 e então aplica 002 sem reaplicar 001. O executor descobre migrations `NNN_descricao.sql`, valida a sequência e os SHA-256 das primárias antes de DDL pendente. Companions `.verify.sql` e `.legacy.sql` são obrigatórios e imutáveis, mas não têm checksum persistido; revisão e gate Git protegem artefatos já existentes na base. Genéricas registradas não são reverificadas; a 001 é exceção explícita. Execuções concorrentes são serializadas por uma trava nomeada mantida na mesma sessão MySQL; checksum divergente, history incompleto ou DDL parcial falha fechado. Após queda antes do marker, a recuperação só ocorre se o verificador confirmar o estado final. O tempo máximo de espera é 120 segundos (`MYSQL_MIGRATION_LOCK_TIMEOUT`). Siga o [runbook de recuperação](../docs/operations/schema-recovery.md) antes de migrar volume relevante: DDL MySQL não é transacional e não há rollback automático.

Para executar somente a migração contra um banco já iniciado pelo Compose:

```bash
cd ..
docker compose -f docker-compose.yml -f docker-compose.db-port.yml up --no-deps --exit-code-from migrate migrate
```

`docker compose down` preserva o volume. Use `docker compose down --volumes` apenas em ambiente descartável.

## Execução

Desenvolvimento com MySQL acessível conforme o bloco anterior:

```bash
corepack pnpm dev
```

Build e execução de produção como processo Node:

```bash
corepack pnpm build
NODE_ENV=production corepack pnpm start
```

Para a implantação pública, use o gateway em vez de expor a API diretamente:

```bash
cd ..
docker compose -f docker-compose.yml -f docker-compose.gateway.yml up --build --wait
```

Esse comando requer `DB_ROOT_PASSWORD`, `DB_PASSWORD`, `DB_MIGRATION_PASSWORD`, `JWT_ISSUER`, `JWT_AUDIENCE`, `JWT_JWKS_URL`, `PUBLIC_HOSTNAME`, `TLS_CERT_PATH` e `TLS_KEY_PATH` no `.env`. O gateway expõe apenas `/api/`; liveness, readiness e `/internal/auth/verify` permanecem na rede privada. Não combine o overlay `docker-compose.local.yml` com o gateway público.

## Testes e validações

```bash
corepack pnpm lint
corepack pnpm test:ci
corepack pnpm test:typecheck
corepack pnpm build
corepack pnpm audit --audit-level=high
corepack pnpm audit --prod --audit-level=high
```

`test:ci` executa testes unitários e HTTP com Jest/Supertest e gera cobertura.
Eles usam pool MySQL simulado. `test:integration` exige um MySQL descartável
real já inicializado. Com projeto novo e `SDE_TEST_ENV` preparado, o exemplo
usa a rede interna e a candidata de testes já construída pelo Bake
(não usa templates locais). Execute **na raiz do repositório**:

```bash
set -euo pipefail
set +x
: "${SDE_TEST_ENV:?Gere a configuração privada conforme Operação}"
export COMPOSE_PROJECT_NAME="sde-check-$(date +%s)-$$"
export API_IMAGE="stock-api:$COMPOSE_PROJECT_NAME"
export GATEWAY_TESTS_IMAGE="stock-gateway-tests:$COMPOSE_PROJECT_NAME"
# Construa uma vez. O HCL explícito não carrega Compose/.env implicitamente.
docker buildx bake -f docker-bake.hcl --load
if docker volume inspect "${COMPOSE_PROJECT_NAME}_db_data" >/dev/null 2>&1 ||
   [ -n "$(docker ps -aq --filter "label=com.docker.compose.project=$COMPOSE_PROJECT_NAME")" ]; then
  echo 'Projeto já existe; escolha um novo nome antes dos testes.' >&2
  exit 1
fi
docker compose --env-file "$SDE_TEST_ENV" -p "$COMPOSE_PROJECT_NAME" \
  -f docker-compose.yml up -d --wait db
docker compose --env-file "$SDE_TEST_ENV" -p "$COMPOSE_PROJECT_NAME" \
  -f docker-compose.yml run --rm --no-deps migrate
# Encaminhe SOMENTE a credencial runtime; não passe o arquivo administrativo
# inteiro para o container de integração.
if ! DB_PASSWORD="$(python3 -c 'import os; from pathlib import Path; print(dict(line.split("=", 1) for line in Path(os.environ["SDE_TEST_ENV"]).read_text().splitlines())["DB_PASSWORD"])')" ||
   [ -z "$DB_PASSWORD" ]; then
  unset DB_PASSWORD
  echo 'Não foi possível ler a configuração runtime privada.' >&2
  exit 1
fi
export DB_PASSWORD
integration_status=0
docker run --rm --pull=never --network "${COMPOSE_PROJECT_NAME}_internal" \
  -e NODE_ENV=test -e DB_HOST=db -e PORT_DB=3306 \
  -e DB_USER=stock_user -e DB_PASSWORD -e DB_DATABASE=stockdb \
  "$GATEWAY_TESTS_IMAGE" pnpm test:integration || integration_status=$?
unset DB_PASSWORD
test "$integration_status" -eq 0
```

O teste de integração verifica concorrência de saída, rollback, paginação e preço contra o banco real. A CI está configurada para executá-lo dentro da candidata de testes construída pelo Bake, sem rebuild, com `DB_HOST=db` e porta interna 3306. Os gates incluem provisioning/rotação em contas exclusivas, negações por código de autorização, roles em ambas contas, restore com dados conhecidos, history inválido, artefatos inválidos, DDL realmente parcial, failpoint, timeout e concorrência. A suíte destrutiva de migrations exige `MYSQL_TEST_ALLOW_DESTRUCTIVE=1`, nunca um banco de trabalho. Consulte o [guia da branch](../docs/data/prompt-ia-feat-safe-data-evolution.md) para os resultados efetivamente executados.

O gateway tem E2E próprio no overlay `docker-compose.gateway-test.yml`.
Continue **na raiz e no mesmo shell/projeto descartável do bloco anterior**,
com as candidatas já construídas. Os valores JWT abaixo são placeholders de
interpolação obrigatória do overlay público; o overlay de teste os substitui
pelo JWKS efêmero interno. Não configuram um provedor de produção:

```bash
cert_dir="$(mktemp -d)"
trap 'rm -rf "$cert_dir"' EXIT
openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout "$cert_dir/server.key" -out "$cert_dir/server.crt" \
  -days 1 -subj '/CN=gateway.test' >/dev/null 2>&1
export TLS_CERT_PATH="$cert_dir/server.crt" TLS_KEY_PATH="$cert_dir/server.key"
export PUBLIC_HOSTNAME=gateway.test FRONTEND_ORIGIN=https://app.gateway.test
export JWT_ISSUER=https://gateway-test-issuer.invalid JWT_AUDIENCE=gateway-test-api
export JWT_JWKS_URL=https://gateway-test-issuer.invalid/jwks
# O overlay público usa "<GATEWAY_PORT>:443": loopback e porta efêmera no teste.
export GATEWAY_PORT=127.0.0.1:0
dc_gateway() {
  docker compose --env-file "$SDE_TEST_ENV" -p "$COMPOSE_PROJECT_NAME" \
    -f docker-compose.yml -f docker-compose.gateway.yml \
    -f docker-compose.gateway-test.yml "$@"
}
dc_gateway config --quiet
dc_gateway up -d --no-deps --no-build --pull never --force-recreate --wait api
dc_gateway up -d --no-deps --no-build --pull never --wait gateway
dc_gateway up --no-build --pull never --no-deps --abort-on-container-exit \
  --exit-code-from gateway-tests gateway-tests
```

O executor usa chave e JWKS efêmeros, testa `401`, `403`, `503`, assinatura inválida, encaminhamento `200` e confirma que o bearer público não chega à aplicação. Seu JWKS HTTP é restrito à rede descartável e `NODE_ENV=test`. Produção continua exigindo JWKS HTTPS.
Capture logs e o exit code antes da limpeza. Após conferir labels e volume do
projeto criado por você, `dc_gateway down --volumes --remove-orphans` remove
somente esse ambiente; remova também `SDE_TEST_ENV`. Não reutilize um projeto
de desenvolvimento nesses comandos.

Detalhes de HTTP, segurança, variáveis e operação estão em [`../docs/`](../docs/README.md). A documentação específica da suíte está em [`tests/README.md`](tests/README.md).
