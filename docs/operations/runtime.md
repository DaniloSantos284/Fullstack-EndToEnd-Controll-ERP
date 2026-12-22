# Operação

## Ambientes e comandos

Use Node 22.23.5 LTS (o backend aceita `>=22.13.0 <23`); `.nvmrc`, Dockerfile e CI selecionam o mesmo patch. Use pnpm 12.14.0 via Corepack. Em `backend/`, execute `corepack pnpm install --frozen-lockfile`, `corepack pnpm lint`, `corepack pnpm test:typecheck`, `corepack pnpm test:ci`, `corepack pnpm build`, `corepack pnpm audit --audit-level=high` e `corepack pnpm audit --prod --audit-level=high`. Jest exige globalmente 75% branches, 90% statements/lines e 95% functions. `corepack pnpm test:integration` precisa de um MySQL descartável com o schema inicializado e variáveis `DB_*`.

Na raiz, crie `.env` privado (modo `600`), sem depender de templates locais.
Defina `DB_ROOT_PASSWORD`, `DB_PASSWORD` e `DB_MIGRATION_PASSWORD` com
segredos distintos vindos do cofre. Os padrões são `DB_DATABASE=stockdb`,
`DB_USER=stock_user` e `DB_MIGRATION_USER=stock_migrator`.
Não versione esse arquivo nem imprima `compose config` completo. Depois:

```bash
docker compose -f docker-compose.yml -f docker-compose.local.yml up --build --wait
```

### Configuração de testes descartáveis

Os antigos `.env.example`/`.env.mock` foram removidos do Git deliberadamente.
Para os exemplos de testes/restore, gere um arquivo temporário privado a partir
da raiz do repositório, sem ler arquivos locais do usuário. Este procedimento exige
Python 3; HTTPS de teste exige também OpenSSL:

```bash
set -euo pipefail
set +x
umask 077
SDE_TEST_ENV="$(mktemp "${TMPDIR:-/tmp}/sde-test-env.XXXXXX")"
export SDE_TEST_ENV
python3 - <<'PY'
import os
import secrets
from pathlib import Path
values = {
    "DB_ROOT_PASSWORD": secrets.token_hex(24),
    "DB_PASSWORD": secrets.token_hex(24),
    "DB_MIGRATION_PASSWORD": secrets.token_hex(24),
    "DB_DATABASE": "stockdb",
    "DB_USER": "stock_user",
    "DB_MIGRATION_USER": "stock_migrator",
}
Path(os.environ["SDE_TEST_ENV"]).write_text(
    "".join(f"{key}={value}\n" for key, value in values.items())
)
PY
docker compose --env-file "$SDE_TEST_ENV" -f docker-compose.yml config --quiet
```

Execute em shell sem overrides `DB_*` exportados de outro ambiente, pois o
ambiente prevalece sobre `--env-file`. Use sempre projeto novo e confira
labels/volumes antes de testes destrutivos. O arquivo temporário não é backup
nem configuração de produção; remova-o com `rm -- "$SDE_TEST_ENV"` após o
teardown conferido. Gateway exige também as variáveis TLS/JWT descritas abaixo.

A API fica em `127.0.0.1:${PORT_APP:-4000}`. O banco não publica porta. Se precisar acessar MySQL no host, acrescente `-f docker-compose.db-port.yml`; a porta fica em `127.0.0.1:${DB_PUBLISHED_PORT:-3307}`. `docker compose down` preserva o volume; `down --volumes` apaga o banco e deve ser usado apenas em ambiente descartável.

Para executar `pnpm --dir backend dev` fora do container, use um MySQL acessível no host (por exemplo, o overlay `docker-compose.db-port.yml`) e configure `backend/.env` com `DB_HOST=127.0.0.1`, `PORT_DB=3307`, `DB_USER`, `DB_PASSWORD` e `DB_DATABASE`. Esse arquivo é ignorado pelo Git. O processo local usa a porta 3333 por padrão; se você a sobrescrever para 4000, não a use simultaneamente com o container `api`.

## Variáveis da API

| Nome | Uso / padrão |
| --- | --- |
| `NODE_ENV` | `development`, `test` ou `production`. |
| `PORT` | Porta HTTP interna; 3333 no processo local e 4000 na imagem/Compose. |
| `DB_HOST`, `PORT_DB`, `DB_USER`, `DB_PASSWORD`, `DB_DATABASE` | Conexão MySQL da API; no Compose, host `db` e porta interna `3306`. |
| `DB_MIGRATION_USER`, `DB_MIGRATION_PASSWORD` | Credencial exclusiva do serviço one-shot `migrate`; não é encaminhada à API. |
| `DB_CONNECTION_LIMIT` | Máximo de conexões do pool; padrão 10. |
| `JSON_BODY_LIMIT_KB` | Limite do corpo JSON; padrão 64 KiB. Com o overlay público, o mesmo valor é aplicado pelo Nginx. |
| `RATE_LIMIT_WINDOW_MS`, `RATE_LIMIT_MAX_REQUESTS` | Limite por IP na instância; padrão 60 s / 100. |
| `TRUST_PROXY_HOPS` | Quantos proxies Express confia; padrão 0, gateway Compose usa 1. |
| `SHUTDOWN_TIMEOUT_MS` | Prazo para fechar HTTP e pool; padrão 10 s. |
| `JWT_ISSUER`, `JWT_AUDIENCE`, `JWT_JWKS_URL` | Exigidos juntos para validar JWT no endpoint interno; URL JWKS deve ser HTTPS em produção. |
| `JWT_READ_SCOPE`, `JWT_WRITE_SCOPE` | Escopos esperados; padrões `inventory:read` e `inventory:write`. |

O Compose exige `DB_ROOT_PASSWORD`, `DB_PASSWORD` e `DB_MIGRATION_PASSWORD` não vazios. No volume novo, `db/bootstrap/001-provision-application-users.sh` cria `DB_USER` com DML apenas em `products` e `stock_movements`, e `DB_MIGRATION_USER` com DML/DDL somente em `DB_DATABASE`; a API não acessa `schema_migrations`. Root e a senha de migration não são fornecidos à API. Senhas de bootstrap devem ser ASCII imprimível sem barra invertida, para que o script possa citá-las de modo seguro sem registrá-las. Para banco existente ou rotação, execute `db/provisioning/provision-application-users.sh` com credenciais administrativas injetadas por um cofre; o procedimento é idempotente, não imprime segredos e falha se alguma conta tiver roles herdadas. `DB_PUBLISHED_PORT` só vale no overlay opcional e não altera `PORT_DB=3306` dentro da rede Docker.

Para banco existente, siga o [runbook de backup/restore e recuperação](schema-recovery.md). Injete as variáveis pelo cofre/ambiente privado; o exemplo Bash abaixo solicita somente a senha administrativa sem eco e pressupõe `DB_*` já exportadas pelo cofre (não use `set -x`):

```bash
read -r -p 'Conta administrativa: ' MYSQL_ADMIN_USER
read -r -s -p 'Senha administrativa: ' MYSQL_ADMIN_PASSWORD; printf '\n'
export MYSQL_ADMIN_USER MYSQL_ADMIN_PASSWORD
# Só necessário para execução no host: publicar loopback com db-port overlay.
export MYSQL_HOST=127.0.0.1 MYSQL_PORT=3307
provision_status=0
sh db/provisioning/provision-application-users.sh || provision_status=$?
unset MYSQL_ADMIN_PASSWORD
test "$provision_status" -eq 0
```

O administrador usado nesse passo pode criar/alterar usuários e grants no schema da aplicação e consultar `mysql.role_edges`; ele não é uma variável da API nem do serviço `migrate`. Remova manualmente quaisquer roles herdadas antes de repetir o procedimento.

O Compose base não publica a porta do banco: esse exemplo no host exige
`-f docker-compose.db-port.yml` e cliente MySQL compatível. Alternativamente
execute administrativamente dentro do container `db` por socket, sem abrir
root remoto, como os testes do workflow. O script aceita
`MYSQL_ADMIN_PROTOCOL=socket` (padrão `TCP`).
Nesse modo, o helper fixa `--host=localhost`, omite a porta TCP e usa
`--no-defaults`; `MYSQL_HOST=127.0.0.1` com socket é rejeitado pelo cliente
9.7. Para TCP, host e porta continuam sendo os configurados.

Na rotação, pare API/pools/jobs e mantenha as credenciais antigas no ambiente
do `db` até alterar as senhas no servidor. Execute provisioning com as novas
credenciais exportadas em sessão administrativa; depois atualize o cofre/`.env`
e recrie `db` (sem apagar volume), `migrate` e API com os novos valores.
Bootstrap/provisioning descartam explicitamente a senha secundária de ambas
as contas após a troca da principal; não mantêm uma janela de senha antiga.
O healthcheck usa `DB_PASSWORD`: pode ficar temporariamente unhealthy entre
ALTER USER e recriação do serviço. Confirme autenticação nova/recusa da antiga,
healthcheck e readiness antes de liberar tráfego. `restart` não atualiza
ambiente; sessões/pools existentes devem ser fechados. Não se promete rotação
sem indisponibilidade. Novas tabelas de negócio exigem grants explícitos.
Não altere `@@GLOBAL.partial_revokes` durante provisioning/bootstrap:
o script consulta o modo para gerar GRANT database-level exato, escapando `_`
somente quando o MySQL o interpreta como wildcard.
O guard de roles consulta concessões explícitas em `mysql.role_edges`.
Configuração não padrão com `@@GLOBAL.mandatory_roles` exige análise
administrativa adicional; não foi certificada por essa suíte.

O serviço `migrate` mantém uma trava nomeada do MySQL na mesma sessão durante leitura integral de history, checksum, migration, verificação e gravação do marker. Assim, dois runners contra o mesmo banco se serializam; o segundo relê o history após obter a trava. O timeout padrão é 120 segundos (`MYSQL_MIGRATION_LOCK_TIMEOUT`, inteiro positivo). Se o SQL tiver concluído antes de uma queda sem marker, o runner verifica os invariantes finais e registra a recuperação; checksum divergente, history incompleto ou estado parcialmente alterado falha fechado antes de DDL posterior e exige reparo/restauração manual. Isso não torna o DDL transacional: mantenha backup testado antes de executar a migration.

## Manutenção de versões MySQL

`docker-compose.mysql-8.0-maintenance.yml` e `docker-compose.mysql-8.4-upgrade.yml` apenas substituem a imagem do serviço `db`; eles não fazem backup, upgrade nem downgrade automaticamente. Não são parte do fluxo normal de desenvolvimento ou publicação.

Somente MySQL 9.7.4 na imagem fixada é alvo desta entrega; overlays 8.x ficam fora da matriz de suporte. Use o overlay 8.0 somente para manutenção de uma cópia de volume compatível com 8.0. Reintroduzir suporte a upgrade entre versões exige backup verificado, ensaio em cópia descartável conforme a matriz oficial MySQL, migration, healthchecks e integração. Nunca tente abrir um volume já atualizado por uma versão mais nova com uma imagem mais antiga.

## Gateway público com Nginx

O Compose base não publica a API. `docker-compose.gateway.yml` adiciona Nginx em HTTPS e exige `PUBLIC_HOSTNAME`, `TLS_CERT_PATH`, `TLS_KEY_PATH`, `JWT_ISSUER`, `JWT_AUDIENCE` e `JWT_JWKS_URL` não vazios. O provedor OIDC e seus valores ainda não foram definidos; escolha um provedor que forneça JWKS HTTPS e JWTs de acesso com `iss`, `aud`, `sub`, `exp` e os escopos de estoque antes de ligar o overlay público. Para um frontend web em outra origem, configure também `FRONTEND_ORIGIN` como origem HTTPS exata, sem barra final; o gateway libera apenas o preflight `OPTIONS` sem JWT.

```bash
docker compose -f docker-compose.yml -f docker-compose.gateway.yml up --build --wait
```

O frontend envia o JWT no header `Authorization: Bearer ...` ao Nginx. Para cada chamada `/api/`, `auth_request` chama `/internal/auth/verify` na rede privada. O verificador aceita `RS256` ou `ES256`, confere assinatura, emissor, audiência e expiração, e exige `inventory:read` em GET/HEAD ou `inventory:write` em POST. Falha local de token retorna `401`, escopo retorna `403` e falha do provedor JWKS retorna `503` genérico quando uma busca ou atualização é necessária; chaves já conhecidas em cache podem continuar validando tokens. Nginx não encaminha o bearer token à rota de negócio; o E2E em Compose confirma a ausência desse header no processo da API. O gateway aplica um limite adicional por IP; para várias réplicas ou quotas por usuário, configure um mecanismo compartilhado na borda.

Aplicação e gateway usam `Cache-Control: no-store`; o gateway HTTPS também envia HSTS e aplica `JSON_BODY_LIMIT_KB` (64 KiB por padrão). Chamadas POST da API exigem `Content-Type: application/json`; media type ausente ou não JSON retorna `415` e ainda consome a quota do limitador. O `429` da aplicação inclui `Retry-After`; o `limit_req` do Nginx não promete esse header.

Monte certificados TLS legíveis para o container do Nginx. Não acrescente `docker-compose.local.yml` ao comando público: esse overlay expõe a API em loopback e permite contornar `auth_request` a partir do host. Garanta que firewalls e orquestração não publiquem a porta interna 4000 ou `/internal/auth/verify`. O gateway publica somente `/api/`; liveness/readiness ficam na rede privada. A autenticação de usuários e a emissão de JWT são externas a este repositório.

## Saúde, logs e desligamento

`GET /health/live` responde quando o processo HTTP está ativo. `GET /health/ready` consulta MySQL e retorna `503` sem detalhes internos se o banco estiver indisponível ou se o processo estiver encerrando. O Compose usa readiness para o healthcheck da API. Ao receber SIGINT/SIGTERM, `server.ts` para de aceitar conexões e fecha o pool, com prazo configurável.

Logs são linhas JSON com evento, status, duração e ID de requisição. Não incluem body, query, Authorization, SQL ou mensagens de erros inesperados. Erros HTTP respondem `{code,message,requestId}`. O ID também sai em `X-Request-Id`.

## CI

O workflow `.github/workflows/backend-ci.yml` usa Node 22.23.5 e permissão de leitura; dispara em PR, push para **main/develop** e `workflow_dispatch`. Push isolado da feature não dispara o gate; o dispatch só fica disponível remotamente após o workflow estar na branch padrão. Publique o SHA autorizado e abra/atualize PR ou dispare o workflow disponível, depois confira o SHA efetivamente testado (PR pode usar merge SHA).

O Bake constrói uma vez `stock-api:$GITHUB_SHA` (runtime) e `stock-gateway-tests:$GITHUB_SHA` (build, com testes). A integração MySQL usa `docker run --pull=never` **na candidata de testes**, na rede Compose `<projeto>_internal`, com `DB_HOST=db`, `PORT_DB=3306` e credenciais runtime explicitamente encaminhadas. API/gateway usam a runtime candidata com `compose up --no-build`. `compose run` não aceita `--no-build`; não use essa combinação. Não há rebuild nem bind mount de código nesses gates. MySQL, Node e Nginx usam patch+digest; isso fixa entradas, não garante build byte a byte hermético.

A CI instala pelo lockfile, bloqueia `high`/`critical`, roda lint/build/tipos/Jest, valida shell/Nginx/Compose e agenda provisioning/rotação/roles/negações, restore, matriz de migrations e runners concorrentes em projeto exclusivo por run/attempt. Cobertura, metadados SHA/IDs das candidatas/hashes, logs de one-shots e serviços sanitizados são enviados em sucesso **e** falha como `backend-ci-<sha>-<run_id>-<attempt>`. Não publicar dumps, ambientes ou credenciais. SBOM/scan continuam necessários antes de publicação externa, não há registry/CD nesta entrega.

Depois, a CI sobe o mesmo gateway público com certificado temporário e `docker-compose.gateway-test.yml`. O serviço interno `gateway-tests` cria chave/JWKS e tokens efêmeros, passa pelo Nginx e verifica `401`, `403`, `503`, assinatura inválida, encaminhamento `200` e remoção real do bearer antes da API. Ele usa JWKS HTTP somente dentro da rede descartável e com `NODE_ENV=test`; produção exige JWKS HTTPS. Essa é a configuração do gate, não uma afirmação de execução verde: consulte o [guia de conclusão](../data/prompt-ia-feat-safe-data-evolution.md) para evidência e limitações do estado entregue.
