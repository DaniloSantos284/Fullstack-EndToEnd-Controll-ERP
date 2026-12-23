# Backup e recuperação de schema

Procedimento forward-only para a imagem MySQL 9.7.4 fixada no Compose.
**Automação disponível não é evidência de restore executado.** O
[guia da branch](../data/prompt-ia-feat-safe-data-evolution.md) registra os
resultados e gates pendentes.

## Antes da janela

- Nomeie responsável e, em incidente, registre incident ID. Anote SHA,
  projeto/volume/schema, versão do servidor, IDs/digests das imagens,
  backup escolhido, checks executados e exit codes (sem credenciais/dados).
- Suspenda escritas e deploys concorrentes; confira espaço e uma janela
  compatível com DDL. `--single-transaction` exige tabelas InnoDB e ausência
  de DDL concorrente para consistência do dump.
- Confirme `SELECT DATABASE(), CURRENT_USER(), VERSION()` pela conexão
  administrativa e inspecione `docker compose ... ps`/volumes do projeto.
  Não execute a matriz destrutiva de migrations neste banco.
- Injete credenciais pelo cofre/ambiente privado, sem `set -x`, sem `-pSENHA`,
  sem `compose config` completo em logs. Dump contém dados: diretório
  privado, criptografia/retenção conforme política, nunca artefato público.
- Só restaure em **projeto e volume novos**. Não conecte uma imagem anterior
  a volume 9.7. Overlays 8.x não certificam upgrade entre majors.
- Em upgrade de volume anterior à separação runtime/migrator, faça o backup
  antes do [provisioning administrativo](runtime.md#variáveis-da-api).
  Initdb não roda novamente: o ambiente novo não cria a conta migrator em
  volume existente. Provisione as contas antes de iniciar `migrate`/API,
  seguindo a sequência de rotação, healthcheck e recriação de pools do runbook.

## Backup de um projeto existente

Exemplo Bash na raiz; substitua somente o nome do projeto após conferi-lo.
A função de origem não tem nenhum comando destrutivo. `.env` já deve existir,
com permissão `600`; não copie o mock para um ambiente relevante.

```bash
set -euo pipefail
umask 077
SOURCE_PROJECT='nome-conferido-do-projeto'
dc_source() {
  docker compose --project-name "$SOURCE_PROJECT" --env-file .env \
    -f docker-compose.yml "$@"
}
dc_source ps
dc_source exec -T db sh -ec '
  MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysql --protocol=socket -uroot \
    --database="$MYSQL_DATABASE" \
    --execute="SELECT DATABASE(), CURRENT_USER(), VERSION();"
'
backup_dir="$(mktemp -d "${TMPDIR:-/tmp}/sde-backup.XXXXXX")"
backup="$backup_dir/schema.sql"
if ! dc_source exec -T db sh -ec '
  MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysqldump --protocol=socket -uroot \
    --single-transaction --quick --routines --events --triggers \
    --no-tablespaces --set-gtid-purged=OFF "$MYSQL_DATABASE"
' > "$backup"; then
  rm -f "$backup"
  echo 'Backup falhou; não liberar migration.' >&2
  exit 1
fi
test -s "$backup"
sha256sum "$backup" > "$backup.sha256"
```

Esse hash prova integridade do arquivo, não restaurabilidade. Registre tamanho,
hash, versão, horário e política de armazenamento. Não remova o backup antes
da validação/retencão acordada. O uso de root aqui é administrativo por socket,
nunca na API nem no runner.

## Restaurar uma cópia e validar antes de liberar

Continue no mesmo shell, com o backup acima. Gere `SDE_TEST_ENV` conforme
[configuração de testes](runtime.md#configuração-de-testes-descartáveis);
o destino usa credenciais temporárias, sem templates locais. Não use esse
exemplo com dados sensíveis em máquina ou storage não autorizados.

```bash
RESTORE_PROJECT="sde-restore-$(date +%s)-$$"
dc_restore() {
  docker compose --project-name "$RESTORE_PROJECT" --env-file "$SDE_TEST_ENV" \
    -f docker-compose.yml "$@"
}
dc_restore config --quiet
if docker volume inspect "${RESTORE_PROJECT}_db_data" >/dev/null 2>&1; then
  echo 'Destino já existe; escolha outro projeto, sem reutilizar o volume.' >&2
  exit 1
fi
dc_restore up -d --wait --wait-timeout 180 db
dc_restore ps
# Confira que volume/projeto são NOVOS antes de carregar o dump.
sha256sum --check "$backup.sha256"
# O initdb do Compose criou baseline no destino; esvazie SOMENTE esse schema
# descartável. Sem isso, um dump pré-001 sem history herdaria markers incorretos.
# stockdb é o nome fixo da configuração temporária usada por dc_restore.
dc_restore exec -T db sh -ec '
  test "$MYSQL_DATABASE" = stockdb
  MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysql --protocol=socket -uroot \
    --execute="DROP DATABASE \`stockdb\`; CREATE DATABASE \`stockdb\`
      CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;"
'
dc_restore exec -T db sh -ec '
  MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysql --protocol=socket -uroot \
    --database="$MYSQL_DATABASE"
' < "$backup"
dc_restore run --rm --no-deps migrate
dc_restore exec -T db sh -ec '
  MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysql --protocol=socket -uroot \
    --database="$MYSQL_DATABASE" --execute="
      SELECT version, description, checksum, execution_ms
      FROM schema_migrations ORDER BY version;
      SELECT COUNT(*) AS products FROM products;
      SELECT COUNT(*) AS movements FROM stock_movements;
      SELECT COUNT(*) AS invalid_balances FROM products p
      WHERE p.quantity <> COALESCE((
        SELECT SUM(CASE WHEN m.type = '\''in'\'' THEN m.quantity ELSE -m.quantity END)
        FROM stock_movements m WHERE m.product_id = p.id
      ), 0);"
'
```

Compare schema, checksums/identidades e dados com a origem ou invariantes
conhecidos. Timestamps e duração não precisam ser idênticos entre bootstrap
e upgrade. Exija também integração na imagem candidata, readiness da API,
negações de privilégios por autorização e gateway conforme o workflow.
Não monte código do host sobre a candidata nem a reconstrua entre gates.

Capture logs/exit codes antes de qualquer limpeza. Após conferência explícita
do nome/volume, **somente** `dc_restore down --volumes --remove-orphans`
remove o destino descartável. Nunca execute esse comando na origem.
Não há trap automático de teardown no exemplo para permitir inspeção em falha.

## Exercício automatizado com dados conhecidos

Não precisa de dados reais. Na raiz, em checkout Linux e daemon disponível,
prepare `SDE_TEST_ENV` conforme o link acima antes deste bloco:

```bash
set -euo pipefail
umask 077
export COMPOSE_PROJECT_NAME="sde-drill-$(date +%s)-$$"
evidence="$(mktemp -d "${TMPDIR:-/tmp}/sde-drill-evidence.XXXXXX")"
dc() { docker compose --env-file "$SDE_TEST_ENV" -f docker-compose.yml "$@"; }
dc config --quiet
dc up -d --wait --wait-timeout 180 db
dc ps
dc cp db/migrations db:/tmp/sde-restore-migrations
status=0
dc exec -T -e MYSQL_TEST_ALLOW_DESTRUCTIVE=1 \
  -e MYSQL_TEST_MIGRATIONS_DIR=/tmp/sde-restore-migrations \
  -e MYSQL_TEST_EVIDENCE_DIR=/tmp/sde-restore-evidence \
  db sh < db/recovery/tests/restore.sh > "$evidence/restore.log" 2>&1 || status=$?
printf 'restore exit=%s\n' "$status" > "$evidence/exit.txt"
dc cp db:/tmp/sde-restore-evidence "$evidence/" || true
dc logs --no-color > "$evidence/initdb.log" 2>&1 || true
# Confira COMPOSE_PROJECT_NAME e volume antes da limpeza destrutiva.
dc down --volumes --remove-orphans
test "$status" -eq 0
```

O script exige opt-in, cria schemas/contas exclusivos e restaura dados de
fixture legada antes de migrar como conta limitada. Confere history,
reconciliação e transação de estoque; igualdade de snapshots privados é
conferida por SHA-256, sem depender de `cmp`, ausente na imagem fixada.
O dump fica privado e é removido, não
exportado. A CI executa ainda a integração TypeScript na candidata. Preserve
os logs de initdb mesmo se `up --wait` falhar; nesse caso colete `dc logs`
antes do teardown manual. Executar o script contra banco/projeto de trabalho
continua proibido, mesmo com nomes internos exclusivos.

## Decisões em falha

| Diagnóstico | Ação segura |
| --- | --- |
| Checksum/descrição divergente, history desconhecido ou lacuna | Pare o deploy; compare artefato/SHA com o aplicado. Restaure o artefato imutável correto ou investigue corrupção. Não edite SQL histórico, nem faça UPDATE/DELETE de markers para liberar execução. |
| Timeout de named lock | Identifique o deploy detentor e sua sessão; aguarde ou aborte o job conflitante de forma controlada. Não remova a proteção nem aumente timeout sem entender a operação. Retry relê history após obter a trava. |
| SQL completo sem marker | Retry só pode registrar recuperação após o verificador provar estado final. A duração da recuperação é zero. |
| DDL parcial, nem final nem legado | Mantenha API/escritas paradas; preserve diagnóstico e cópia. Escolha restore comprovado ou reparo revisado e migration corretiva forward-only. Nunca reexecute DDL cegamente nem invente marker. |

Libere somente após restore e gates do **mesmo** SHA/artefatos, privilégios
corretos, saldo/history conferidos e aprovação do responsável. Registre os
checks não executados como bloqueios; não há rollback automático de DDL.
