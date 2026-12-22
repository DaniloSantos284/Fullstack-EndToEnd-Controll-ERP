# Correção do Backend CI para `develop`

## Estado e causa

- Fonte: `feat/safe-data-evolution`, HEAD
  `1c967b43a3258d44a5a1548164d397d82df81db3`, inicialmente sem alterações.
- Base `develop`: `36967462e1e6802b3ad246cde2f71cb2bb125f55`.
  A feature ainda não foi integrada; a [PR #2](https://github.com/DaniloSantos284/Fullstack-EndToEnd-Controll-ERP/pull/2) está aberta.
- Toolchain efetiva: Node.js `22.23.5`, pnpm `12.14.0` via Corepack em `backend/`.
- O manifesto declarava `mysql2 ^3.9.7`, mas o lock instalava **3.24.4**,
  em um único caminho direto de produção. `why`/`list --depth Infinity`,
  inclusive produção, confirmaram isso; não foi inferido somente pela faixa.
- Reprodução: instalação congelada exit **0**; audits high all/prod exit **1**.
  All: um high e seis moderadas; produção: somente o high.
  Nenhum outro high/critical foi observado.

O [GHSA-f763-mv98-7rv9](https://github.com/advisories/GHSA-f763-mv98-7rv9)
ativo afeta `mysql2 <=3.24.6`; o primeiro release corrigido é **3.25.0**,
confirmado no advisory e no [registro npm](https://registry.npmjs.org/mysql2).
O caminho afetado é o protocolo textual `query`/escaping. A aplicação usa
`execute`/prepared statements: não se afirma exploração desse caminho na API.

## Correção mínima

- `backend/package.json`: piso atualizado para `^3.25.0`, preservando caret.
- `backend/pnpm-lock.yaml`: resolução exata **3.25.0**; somente transitivos
  necessários mudaram: `lru.min 1.1.4 → 1.1.5`,
  `sql-escaper 1.5.2 → 1.10.5`; removido `named-placeholders` não mais requerido.
- `backend/tests/integration/mysql-stock.ts`: round-trip pelo repositório real
  com aspas/barras e sessão dedicada sob `NO_BACKSLASH_ESCAPES`, com dados
  comuns parametrizados, rollback e fechamento em `finally`. Não altera modo
  global nem devolve sessão modificada ao pool.
- Nenhuma alteração de SQL histórico, checksums, acesso da aplicação ou YAML.
  Nenhum override novo, ignore de advisory, redução de threshold ou bypass de gate.

Comandos direcionados executados em `backend/`:

```sh
corepack pnpm add mysql2@3.25.0 --save-prefix='^'
corepack pnpm pkg set 'dependencies.mysql2=^3.25.0'
corepack pnpm install --lockfile-only
```

O primeiro comando resolveu 3.25.0, mas gravou versão literal; os dois seguintes
preservaram a convenção do manifesto, com lock gerado pelo pnpm. O alvo exato
evitou atualizar inadvertidamente para 3.27.0; 3.25.0 é publicado, compatível
com Node 22 e sem advisory high/critical ativo nos audits executados.
O frozen install conserva a resolução, apesar de o caret permitir minors futuros.

Lock corrigido SHA-256:
`e144a71b4fa2275c8403780e46556d9f651cbd3f17b9cabb13e054db6667dbdf`.

## CI e integração com a base

O [run 50952362015](https://github.com/DaniloSantos284/Fullstack-EndToEnd-Controll-ERP/actions/runs/50952362015)
observado é `pull_request`, conclusão **failure** na etapa `Audit all dependencies`.
Install/whitespace/contratos shell passaram; os gates posteriores ao audit foram
skipped. A API registra head `1c967b4…`, mas checkout/GITHUB_SHA e nome do
artefato identificam o merge sintético
`f6f191788e4b17966ad2ae06fa9de727c08f535d`, parents base `3696746…` e fonte
`1c967b4…`. Download de logs/artefatos exige acesso adicional (HTTP 403/401):
o diagnóstico literal remoto não foi lido; o advisory foi reproduzido localmente.

O workflow real é `.github/workflows/backend-ci.yml`, preservado:
push em main/develop, PR e dispatch; `contents: read`; checkout padrão de PR
no merge sintético, instalação frozen e ambos audits high obrigatórios.
Bases dos gates: SHA da base do evento PR; `before` no push (empty tree se
ausente/zero); merge-base com `origin/develop` no dispatch.
A branch padrão ainda tem somente push/PR; a definição de dispatch da feature
precisa existir na branch padrão para disponibilizar esse gatilho remotamente.

`git merge-tree --write-tree` em clone isolado confirmou merge sem conflitos
da base/fonte acima, tree `0855345ececee98b87d2c154e32a2aefa27c3cb9`,
igual à tree do merge sintético observado. Como develop é ancestral da fonte,
o overlay explícito dos três arquivos corrigidos representa a integração
local com essa base. Isso não cria commit nem substitui a futura CI da PR.

## Validação e evidências

| Gate | Estado |
| --- | --- |
| Frozen install; `why`/`list` all/prod após correção | PASS, exit 0; único mysql2 3.25.0 |
| Audit high all/prod após correção | PASS, exit 0; zero high/critical; produção sem vulnerabilidades |
| Seis moderadas de desenvolvimento | Permanecem em minimatch/glob/semver via Jest; não explicam falha no threshold high e não foram atualizadas fora do escopo |
| Lint, build, typecheck, Jest/coverage | PASS, exit 0; 9 suítes/86 testes na exportação corrigida |
| Whitespace, imutabilidade e contratos shell, incluindo fixture Git descartável | PASS, exit 0; 13 scripts e cinco suítes sem banco |
| Compose/Nginx, imagens corrigidas e versão instalada nas duas candidatas | NOT RUN — validação final em execução |
| MySQL, provisioning/roles/rotação, restore, concorrência/matriz e integração/gateway | NOT RUN — validação final em execução |
| CI remota da correção | NOT RUN — mudanças ainda não commitadas/publicadas; nenhum dispatch realizado |

Evidências sanitizadas persistentes:

- Dependência, antes/depois, comandos e exits:
  `/home/danilo_ubuntu/.local/state/opencode/backend-ci-develop-fix/20261222T022358Z-7e7c0c96/dependency/`.
- Estado/base, evidência oficial/remota e validação integrada:
  `/home/danilo_ubuntu/.local/state/opencode/backend-ci-develop-fix/20261221-66c0a4ae0c/`.

Esta correção é **HEAD mais o diff e hashes registrados**, não conteúdo do HEAD
inalterado. Sem stage, commit, push, merge, deploy ou execução remota.
A prontidão local aguarda os gates acima; merge depende também da CI verde
da correção publicada, no SHA efetivamente testado, possivelmente de merge.
