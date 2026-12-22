#!/bin/sh

# Run ONLY in db of a NEW disposable Compose project (the caller owns teardown):
#   dc cp db/migrations db:/tmp/sde-restore-migrations
#   dc exec -T -e MYSQL_TEST_ALLOW_DESTRUCTIVE=1 \
#     -e MYSQL_TEST_MIGRATIONS_DIR=/tmp/sde-restore-migrations db sh \
#     < db/recovery/tests/restore.sh
# Uses root via the local socket, never the application's database or accounts.
# MYSQL_TEST_EVIDENCE_DIR optionally receives ONLY a sanitized summary, not SQL,
# credentials, mysql diagnostics, runner logs, or the private temporary dump.
# The script can be piped to sh; it does not resolve files relative to $0.
set -eu
set +x

fail() {
    printf 'FAIL: restore exercise: %s\n' "$1" >&2
    exit 1
}

[ "${MYSQL_TEST_ALLOW_DESTRUCTIVE:-}" = 1 ] \
    || fail 'requires MYSQL_TEST_ALLOW_DESTRUCTIVE=1 and a new disposable Compose project.'
[ -n "${MYSQL_ROOT_PASSWORD:-}" ] || fail 'MYSQL_ROOT_PASSWORD must be supplied by the db container.'
: "${MYSQL_TEST_MIGRATIONS_DIR:=/migrations}"
: "${MYSQL_TEST_EVIDENCE_DIR:=}"

for tool in mysql mysqldump sha256sum mktemp od tr cp chmod mkdir rm grep sh date; do
    command -v "$tool" >/dev/null 2>&1 || fail "required command missing: $tool"
done
for artifact in migrate.sh fixtures/legacy-pre-001-harden-inventory.sql \
    001_harden_inventory.sql 001_harden_inventory.verify.sql 001_harden_inventory.legacy.sql \
    002_schema_history_integrity.sql 002_schema_history_integrity.verify.sql \
    002_schema_history_integrity.legacy.sql; do
    [ -r "$MYSQL_TEST_MIGRATIONS_DIR/$artifact" ] \
        || fail "required migration artifact missing: $artifact (set MYSQL_TEST_MIGRATIONS_DIR)."
done
# The expected history below deliberately covers this exercise's 001/002 lane.
for artifact in "$MYSQL_TEST_MIGRATIONS_DIR"/*.sql; do
    case "${artifact##*/}" in
        001_harden_inventory.*|002_schema_history_integrity.*) ;;
        *) fail 'exercise must be reviewed when the migration lane changes.' ;;
    esac
done

LC_ALL=C
export LC_ALL
umask 077
work_dir=$(mktemp -d "${TMPDIR:-/tmp}/sde-restore.XXXXXX")
chmod 700 "$work_dir"
source_created=no
target_created=no
migrator_created=no
runtime_created=no
stage=preflight
summary="$work_dir/summary.txt"
: > "$summary"

admin() {
    MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysql --no-defaults --protocol=SOCKET \
        --user=root --batch --skip-column-names "$@" 2>> "$work_dir/private.log"
}

note() {
    printf '%s\n' "$1"
    printf '%s\n' "$1" >> "$summary"
}

# The pinned server image has coreutils sha256sum, but no diffutils/cmp.
# Compare private snapshots without printing their data or installing tools.
same_file() {
    left_checksum=$(sha256sum "$1") || return 1
    right_checksum=$(sha256sum "$2") || return 1
    [ "${left_checksum%% *}" = "${right_checksum%% *}" ]
}

cleanup() {
    status=$?
    trap - 0
    trap '' 1 2 15
    cleanup_failed=no
    # Only objects successfully created by THIS invocation may be removed.
    if [ "$runtime_created" = yes ]; then
        admin --execute="DROP USER '$runtime'@'%';" >/dev/null || cleanup_failed=yes
    fi
    if [ "$migrator_created" = yes ]; then
        admin --execute="DROP USER '$migrator'@'%';" >/dev/null || cleanup_failed=yes
    fi
    if [ "$target_created" = yes ]; then
        admin --execute="DROP DATABASE \`$target_db\`;" >/dev/null || cleanup_failed=yes
    fi
    if [ "$source_created" = yes ]; then
        admin --execute="DROP DATABASE \`$source_db\`;" >/dev/null || cleanup_failed=yes
    fi
    if [ "$cleanup_failed" = yes ]; then
        note 'FAIL: private object cleanup; destroy the disposable Compose project.'
        status=1
    fi
    note "restore_exercise_exit_code=$status stage=$stage"
    if [ -n "$MYSQL_TEST_EVIDENCE_DIR" ]; then
        if ! mkdir -p "$MYSQL_TEST_EVIDENCE_DIR" \
            || ! cp "$summary" "$MYSQL_TEST_EVIDENCE_DIR/restore-summary.txt"; then
            printf 'FAIL: could not export sanitized restore evidence.\n' >&2
            status=1
        fi
    fi
    # Dump, raw diagnostics, canonical row snapshots and credentials never leave
    # this private directory and are removed on success, failure and signals.
    rm -rf "$work_dir"
    exit "$status"
}
trap cleanup 0
trap 'exit 129' 1
trap 'exit 130' 2
trap 'exit 143' 15

random_hex() {
    od -An -N8 -tx1 /dev/urandom | tr -d ' \n'
}
token=$(random_hex)
case "$token" in ''|*[!0-9a-f]*) fail 'could not generate private object identifiers.' ;; esac
[ "${#token}" = 16 ] || fail 'private object identifier has an invalid length.'
source_db="sde_restore_${token}_source"
target_db="sde_restore_${token}_target"
migrator="sde_rm_$token"
runtime="sde_rt_$token"
migrator_password="restore-M-$(random_hex)"
runtime_password="restore-R-$(random_hex)"
# In MySQL's default database-grant mode, underscores are wildcards. Escape
# every underscore so the migrator grant cannot match another schema.
target_grant="sde\\_restore\\_${token}\\_target"

version=$(admin --execute='SELECT VERSION();') || fail 'local administrative connection failed.'
case "$version" in
    9.7.*) ;;
    *) fail 'requires the pinned MySQL 9.7 container, not MariaDB or a different server line.' ;;
esac
[ "$(admin --execute='SELECT @@GLOBAL.partial_revokes;')" = 0 ] \
    || fail 'requires default partial_revokes=OFF for exact escaped database grants.'
note "mysql_version=$version"
note "started_at_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"

stage=create-private-objects
admin --execute="CREATE DATABASE \`$source_db\` CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;" \
    || fail 'could not create exclusive source schema.'
source_created=yes
admin --execute="CREATE DATABASE \`$target_db\` CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;" \
    || fail 'could not create exclusive target schema.'
target_created=yes
admin --execute="CREATE USER '$migrator'@'%' IDENTIFIED BY '$migrator_password';" \
    || fail 'could not create exclusive migrator account.'
migrator_created=yes
admin --execute="CREATE USER '$runtime'@'%' IDENTIFIED BY '$runtime_password';" \
    || fail 'could not create exclusive runtime account.'
runtime_created=yes
admin --execute="GRANT SELECT, INSERT, UPDATE, DELETE, CREATE, ALTER, DROP, INDEX, REFERENCES,
    CREATE ROUTINE, ALTER ROUTINE, EXECUTE ON \`$target_grant\`.* TO '$migrator'@'%';" \
    || fail 'could not grant target-only migration privileges.'

stage=seed-source
admin --database="$source_db" < "$MYSQL_TEST_MIGRATIONS_DIR/fixtures/legacy-pre-001-harden-inventory.sql" \
    || fail 'legacy source initialization failed.'
admin --database="$source_db" --execute="
    INSERT INTO products (id, name, quantity, price, category, image_url, bar_code, created_at, updated_at)
    VALUES ('restore-product', 'Restore fixture', 777, 10.25, 'FOOD', NULL, 'restore-barcode',
        '2026-01-02 03:04:05', '2026-01-02 03:04:05'),
        ('restore-empty', 'No movements', 444, 2.50, 'OFFICE', NULL, NULL,
        '2026-01-02 03:04:05', '2026-01-02 03:04:05');
    INSERT INTO stock_movements (id, product_id, type, quantity, created_at)
    VALUES ('restore-in', 'restore-product', 'in', 12, '2026-01-02 03:04:05'),
        ('restore-out', 'restore-product', 'out', 3, '2026-01-02 03:05:05');" \
    || fail 'known source fixture insertion failed.'

snapshot() {
    database=$1
    destination=$2
    admin --database="$database" --execute="
        SELECT id, name, quantity, price, category, image_url, bar_code, created_at, updated_at
        FROM products ORDER BY id;
        SELECT id, product_id, type, quantity, created_at FROM stock_movements ORDER BY id;" \
        > "$destination.data" || fail 'private data snapshot failed.'
    admin --database="$database" --execute="
        SELECT table_name, column_name, ordinal_position, column_type, is_nullable, column_default,
            extra, character_set_name, collation_name
        FROM information_schema.columns WHERE table_schema=DATABASE() ORDER BY table_name, ordinal_position;
        SELECT table_name, constraint_name, constraint_type FROM information_schema.table_constraints
        WHERE constraint_schema=DATABASE() ORDER BY table_name, constraint_name;
        SELECT table_name, index_name, seq_in_index, column_name, collation, non_unique
        FROM information_schema.statistics WHERE table_schema=DATABASE()
        ORDER BY table_name, index_name, seq_in_index;" \
        > "$destination.schema" || fail 'private schema snapshot failed.'
}
snapshot "$source_db" "$work_dir/source"

stage=dump
# No --databases: the dump must not select/create a source database on restore.
# No concurrent writers exist; all fixture tables are InnoDB.
MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysqldump --no-defaults --protocol=SOCKET --user=root \
    --single-transaction --no-tablespaces --set-gtid-purged=OFF \
    --skip-add-locks --skip-comments "$source_db" > "$work_dir/backup.sql" 2>> "$work_dir/private.log" \
    || fail 'consistent private dump failed.'
[ -s "$work_dir/backup.sql" ] || fail 'dump is empty.'
dump_checksum=$(sha256sum "$work_dir/backup.sql")
note "backup_sha256=${dump_checksum%% *}"

stage=restore
admin --database="$target_db" < "$work_dir/backup.sql" || fail 'private target restore failed.'
snapshot "$target_db" "$work_dir/restored"
same_file "$work_dir/source.data" "$work_dir/restored.data" || fail 'restored rows differ from source.'
same_file "$work_dir/source.schema" "$work_dir/restored.schema" || fail 'restored schema differs from source.'
note 'PASS: consistent dump restored with exact known rows and schema.'

target_admin_scalar() {
    admin --database="$target_db" --execute="$1"
}
run_migrator() {
    MYSQL_HOST=127.0.0.1 MYSQL_PORT=3306 MYSQL_DATABASE="$target_db" \
        MYSQL_USER="$migrator" MYSQL_PASSWORD="$migrator_password" \
        MYSQL_MIGRATIONS_DIR="$MYSQL_TEST_MIGRATIONS_DIR" MYSQL_MIGRATION_LOCK_TIMEOUT=10 \
        MYSQL_MIGRATION_TEST_MODE= MYSQL_MIGRATION_TEST_FAILPOINT= \
        MYSQL_MIGRATION_TEST_HOLD_LOCK_SECONDS=0 \
        sh "$MYSQL_TEST_MIGRATIONS_DIR/migrate.sh" > "$work_dir/runner.log" 2>&1
}
assert_eq() {
    [ "$1" = "$2" ] || fail "$3"
}

stage=migrate
run_migrator || fail 'limited migrator failed on restored legacy target.'
for stem in 001_harden_inventory 002_schema_history_integrity; do
    primary_checksum=$(sha256sum "$MYSQL_TEST_MIGRATIONS_DIR/$stem.sql")
    primary_checksum=${primary_checksum%% *}
    description=$(printf '%s' "${stem#*_}" | tr '_' ' ')
    assert_eq 1 "$(target_admin_scalar "SELECT COUNT(*) FROM schema_migrations
        WHERE version='$stem' AND description='$description' AND checksum='$primary_checksum'
        AND applied_at IS NOT NULL AND applied_at <= CURRENT_TIMESTAMP(3) AND execution_ms >= 0;")" \
        'restored target has incorrect checksummed history metadata.'
    assert_eq verified "$(admin --database="$target_db" \
        < "$MYSQL_TEST_MIGRATIONS_DIR/$stem.verify.sql")" 'final migration schema verifier failed.'
    note "history=$stem checksum=$primary_checksum"
done
assert_eq 2 "$(target_admin_scalar 'SELECT COUNT(*) FROM schema_migrations;')" 'unexpected history row count.'
assert_eq 'restore-empty:0,restore-product:9' "$(target_admin_scalar \
    "SELECT GROUP_CONCAT(CONCAT(id, ':', quantity) ORDER BY id) FROM products;")" \
    'restored inventory did not reconcile to the known balances.'
assert_eq 2 "$(target_admin_scalar 'SELECT COUNT(*) FROM stock_movements;')" 'migration changed movement count.'
assert_eq 'restore-empty:No movements:2.50:OFFICE,restore-product:Restore fixture:10.25:FOOD' \
    "$(target_admin_scalar "SELECT GROUP_CONCAT(CONCAT(id, ':', name, ':', price, ':', category)
        ORDER BY id) FROM products;")" 'migration changed known product attributes.'
assert_eq 'restore-in:restore-product:in:12,restore-out:restore-product:out:3' \
    "$(target_admin_scalar "SELECT GROUP_CONCAT(CONCAT(id, ':', product_id, ':', type, ':', quantity)
        ORDER BY id) FROM stock_movements;")" 'migration changed known movement attributes.'
snapshot "$target_db" "$work_dir/migrated"
target_admin_scalar 'SELECT * FROM schema_migrations ORDER BY version;' > "$work_dir/history.before"
run_migrator || fail 'migration rerun failed.'
snapshot "$target_db" "$work_dir/rerun"
target_admin_scalar 'SELECT * FROM schema_migrations ORDER BY version;' > "$work_dir/history.after"
same_file "$work_dir/migrated.data" "$work_dir/rerun.data" || fail 'migration rerun changed data.'
same_file "$work_dir/migrated.schema" "$work_dir/rerun.schema" || fail 'migration rerun changed schema.'
same_file "$work_dir/history.before" "$work_dir/history.after" || fail 'migration rerun changed history.'
note 'PASS: limited migrator applied 001/002; schema, balances, history and no-op rerun verified.'

stage=runtime-integration
admin --execute="GRANT SELECT, INSERT, UPDATE, DELETE ON \`$target_db\`.products TO '$runtime'@'%';
    GRANT SELECT, INSERT, UPDATE, DELETE ON \`$target_db\`.stock_movements TO '$runtime'@'%';" \
    || fail 'could not grant table-only runtime access.'
runtime_sql() {
    MYSQL_PWD="$runtime_password" mysql --no-defaults --protocol=TCP --host=127.0.0.1 \
        --port=3306 --user="$runtime" --database="$target_db" --batch --skip-column-names \
        "$@" 2> "$work_dir/runtime.log"
}
assert_eq 1 "$(runtime_sql --execute='SELECT 1;')" 'runtime readiness query failed.'
runtime_sql --execute="
    START TRANSACTION;
    SELECT quantity FROM products WHERE id='restore-product' FOR UPDATE;
    UPDATE products SET quantity=quantity-2 WHERE id='restore-product' AND quantity>=2;
    INSERT INTO stock_movements (id, product_id, type, quantity)
        VALUES ('restore-runtime-out', 'restore-product', 'out', 2);
    COMMIT;
    START TRANSACTION;
    SELECT quantity FROM products WHERE id='restore-product' FOR UPDATE;
    UPDATE products SET quantity=quantity-1 WHERE id='restore-product';
    INSERT INTO stock_movements (id, product_id, type, quantity)
        VALUES ('restore-rolled-back', 'restore-product', 'out', 1);
    ROLLBACK;" > "$work_dir/runtime.results" || fail 'runtime inventory transaction failed.'
assert_eq '7:7:3' "$(runtime_sql --execute="SELECT CONCAT(p.quantity, ':',
    SUM(CASE sm.type WHEN 'in' THEN sm.quantity ELSE -sm.quantity END), ':', COUNT(*))
    FROM products p JOIN stock_movements sm ON sm.product_id=p.id
    WHERE p.id='restore-product' GROUP BY p.id, p.quantity;")" \
    'runtime commit/rollback did not preserve known balance and movement history.'
for denied_sql in "CREATE TABLE restore_forbidden (id INT);" \
    "UPDATE schema_migrations SET execution_ms=execution_ms;"; do
    if runtime_sql --execute="$denied_sql" > /dev/null; then
        fail 'runtime unexpectedly obtained DDL or migration-history privileges.'
    fi
    grep -Eq 'ERROR 1142 \(42000\)' "$work_dir/runtime.log" \
        || fail 'runtime negative probe failed for a reason other than authorization.'
done
# Source must remain untouched even after migration and runtime integration.
snapshot "$source_db" "$work_dir/source.after"
same_file "$work_dir/source.data" "$work_dir/source.after.data" || fail 'source rows changed.'
same_file "$work_dir/source.schema" "$work_dir/source.after.schema" || fail 'source schema changed.'
note 'PASS: runtime readiness, inventory commit/rollback, balance 7, three movements and authorization.'
stage=complete
note 'PASS: db/recovery/tests/restore.sh (SQL integration, not the TypeScript/API suite).'
