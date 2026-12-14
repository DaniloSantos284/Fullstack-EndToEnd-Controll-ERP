# API de controle de estoque

API REST de produtos e movimentações de estoque, escrita em Node.js, Express, TypeScript e MySQL. O foco atual do repositório é o backend: não há frontend web ou aplicativo mobile versionado aqui.

## Estado atual

- Contrato HTTP com validação estrita, paginação e erros `{ code, message, requestId }`.
- Saldo materializado e movimentos protegidos por transação MySQL com `SELECT ... FOR UPDATE`.
- Liveness, readiness, desligamento gracioso, Helmet, limites de corpo/requisições, `Cache-Control: no-store` e logs redigidos.
- Gateway Nginx opcional com TLS, CORS explícito, limite na borda e JWT/OIDC via JWKS.
- Testes Jest/Supertest e integração MySQL; a CI valida migração de um schema legado, build, tipos, testes, Nginx e Compose.

## Início rápido com Docker

Pré-requisitos: Docker Engine com o plugin Compose v2, OpenSSL e Python 3 para a configuração descartável documentada. Em WSL2, habilite a integração da distribuição no Docker Desktop (Settings → Resources → WSL Integration) ou instale o Docker Engine na própria distribuição; confirme com `docker version` e `docker compose version`. Clone o repositório no filesystem Linux (por exemplo, `~/projetos`), não em `/mnt/c`, para evitar problemas de bind mount e permissões.

```bash
# Crie .env privado (modo 600) com DB_ROOT_PASSWORD, DB_PASSWORD e
# DB_MIGRATION_PASSWORD distintos; não há template de ambiente versionado.
docker compose -f docker-compose.yml -f docker-compose.local.yml up --build --wait
```

O overlay `docker-compose.local.yml` expõe a API apenas em `127.0.0.1:${PORT_APP:-4000}`. O Compose base não publica portas. Para publicar MySQL localmente em `127.0.0.1:${DB_PUBLISHED_PORT:-3307}`, acrescente `-f docker-compose.db-port.yml`.

Antes de iniciar, confira conflitos nas portas 4000, 3307 e 443: `ss -ltnp | grep -E ':(4000|3307|443)([[:space:]]|$)'`. Após criar o arquivo de ambiente, restrinja suas permissões com `chmod 600 .env`. Os scripts de migração exigem final de linha LF, já aplicado por `.gitattributes`.

Consulte a [configuração de ambiente](docs/operations/runtime.md) e o [guia do backend](backend/README.md) para configuração sem Docker, migrações, testes e produção.

## Documentação

- [Contrato HTTP](docs/api/http-api.md)
- [Arquitetura](docs/architecture/overview.md) e [ciclo de requisição](docs/architecture/request-lifecycle.md)
- [Persistência e migração MySQL](docs/data/mysql.md)
- [Operação e gateway](docs/operations/runtime.md)
- [Backup e recuperação de schema](docs/operations/schema-recovery.md)
- [Conclusão e evidências de safe-data-evolution](docs/data/prompt-ia-feat-safe-data-evolution.md)
- [Estado de `feat/api-hardening`](docs/feat-api-hardening-finalizacao.md)
- [Roadmap do ERP](docs/roadmap.md)

O gateway exige um emissor OIDC externo, JWKS HTTPS e certificados TLS reais. Não publique diretamente a porta interna da API em uma implantação pública.
