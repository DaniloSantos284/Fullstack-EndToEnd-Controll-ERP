#!/bin/sh

# Real-MySQL integration test for the checksummed migration-history runner.
#
# Required: MYSQL_TEST_USER, MYSQL_TEST_PASSWORD, MYSQL_TEST_DATABASE
# Optional: MYSQL_TEST_HOST (127.0.0.1), MYSQL_TEST_PORT (3306)
#
# This script never changes a source migration artifact.  Generic test
# migrations are created in a private copy and the test database is limited to
# products, stock_movements, schema_migrations, and migration_test_* tables.
set -eu

: "${MYSQL_TEST_HOST:=127.0.0.1}"
: "${MYSQL_TEST_PORT:=3306}"
: "${MYSQL_TEST_DATABASE:?MYSQL_TEST_DATABASE must be set}"
: "${MYSQL_TEST_USER:?MYSQL_TEST_USER must be set}"
: "${MYSQL_TEST_PASSWORD:?MYSQL_TEST_PASSWORD must be set}"

migrations_dir=$(CDPATH= cd "$(dirname "$0")/.." && pwd)
init_file=$(CDPATH= cd "$migrations_dir/.." && pwd)/init.sql
test_tmp=$(mktemp -d)
original_001_sql=$(sha256sum "$migrations_dir/001_harden_inventory.sql")
original_001_verify=$(sha256sum "$migrations_dir/001_harden_inventory.verify.sql")
original_001_legacy=$(sha256sum "$migrations_dir/001_harden_inventory.legacy.sql")
checksum_001=fdb74b83bf531be6ad0e49d15a31c39c7a0cf68e41dcbc48aae7ea4677a5e89f
checksum_002=$(sha256sum "$migrations_dir/002_schema_history_integrity.sql")
checksum_002=${checksum_002%% *}

cleanup() {
    status=$?
    rm -rf "$test_tmp"
    exit "$status"
}
trap cleanup 0 1 2 3 15

mysql_test() {
    MYSQL_PWD="$MYSQL_TEST_PASSWORD" mysql \
        --protocol=TCP \
        --host="$MYSQL_TEST_HOST" \
        --port="$MYSQL_TEST_PORT" \
        --user="$MYSQL_TEST_USER" \
        --database="$MYSQL_TEST_DATABASE" \
        "$@"
}

run_migrator_dir() {
    migration_dir=$1
    test_mode=${2:-}
    test_failpoint=${3:-}
    test_hold_seconds=${4:-0}
    test_lock_timeout=${5:-120}
    env \
        MYSQL_HOST="$MYSQL_TEST_HOST" \
        MYSQL_PORT="$MYSQL_TEST_PORT" \
        MYSQL_DATABASE="$MYSQL_TEST_DATABASE" \
        MYSQL_USER="$MYSQL_TEST_USER" \
        MYSQL_PASSWORD="$MYSQL_TEST_PASSWORD" \
        MYSQL_MIGRATIONS_DIR="$migration_dir" \
        MYSQL_MIGRATION_TEST_MODE="$test_mode" \
        MYSQL_MIGRATION_TEST_FAILPOINT="$test_failpoint" \
        MYSQL_MIGRATION_TEST_HOLD_LOCK_SECONDS="$test_hold_seconds" \
        MYSQL_MIGRATION_LOCK_TIMEOUT="$test_lock_timeout" \
        sh "$migrations_dir/migrate.sh"
}

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

assert_eq() {
    expected=$1
    actual=$2
    description=$3
    [ "$actual" = "$expected" ] || fail "$description (expected '$expected', got '$actual')"
}

assert_contains() {
    needle=$1
    haystack=$2
    description=$3
    case "$haystack" in
        *"$needle"*) ;;
        *) fail "$description (missing '$needle')" ;;
    esac
}

scalar() {
    mysql_test --batch --skip-column-names --execute "$1"
}

drop_test_schema() {
    mysql_test --execute '
        SET FOREIGN_KEY_CHECKS = 0;
        DROP TABLE IF EXISTS migration_test_003;
        DROP TABLE IF EXISTS migration_sentinel_003;
        DROP TABLE IF EXISTS migration_fail_003;
        DROP TABLE IF EXISTS migration_lock_003;
        DROP TABLE IF EXISTS schema_migrations;
        DROP TABLE IF EXISTS stock_movements;
        DROP TABLE IF EXISTS products;
        SET FOREIGN_KEY_CHECKS = 1;
    '
}

reset_legacy_schema() {
    drop_test_schema
    mysql_test < "$migrations_dir/fixtures/legacy-pre-001-harden-inventory.sql"
    mysql_test --execute "
        INSERT INTO products (id, name, quantity, price, category)
        VALUES
            ('history-product', 'History product', 777, 10.00, 'FOOD'),
            ('no-history-product', 'No history product', 444, 20.00, 'OFFICE');
        INSERT INTO stock_movements (id, product_id, type, quantity)
        VALUES
            ('movement-in', 'history-product', 'in', 12),
            ('movement-out', 'history-product', 'out', 3);
    "
}

reset_bootstrap_schema() {
    drop_test_schema
    mysql_test < "$init_file"
}

assert_history_001_002() {
    expected="001_harden_inventory:harden inventory:$checksum_001,002_schema_history_integrity:schema history integrity:$checksum_002"
    assert_eq "$expected" \
        "$(scalar "SELECT GROUP_CONCAT(CONCAT(version, ':', description, ':', checksum) ORDER BY version SEPARATOR ',') FROM schema_migrations;")" \
        'checksummed 001 and 002 history rows'
    assert_eq 0 "$(scalar "SELECT execution_ms FROM schema_migrations WHERE version = '001_harden_inventory';")" \
        'bridged 001 execution time is zero'
}

assert_inventory_reconciled() {
    assert_eq 'history-product:9,no-history-product:0' \
        "$(scalar "SELECT GROUP_CONCAT(CONCAT(id, ':', quantity) ORDER BY id SEPARATOR ',') FROM products;")" \
        'quantity reconciliation, including product without history'
}

prepare_generic_migrations() {
    generic_dir=$1
    table_name=$2
    rm -rf "$generic_dir"
    mkdir "$generic_dir"
    for artifact in "$migrations_dir"/*.sql; do
        cp "$artifact" "$generic_dir/"
    done
    cat > "$generic_dir/003_test_probe.sql" <<SQL
CREATE TABLE $table_name (
    id INT NOT NULL,
    PRIMARY KEY (id)
) ENGINE=InnoDB;
SQL
    cat > "$generic_dir/003_test_probe.verify.sql" <<SQL
SELECT CASE WHEN EXISTS (
    SELECT 1 FROM information_schema.tables
    WHERE table_schema = DATABASE() AND table_name = '$table_name'
) THEN 'verified' ELSE 'not-verified' END AS migration_003_verification;
SQL
    cat > "$generic_dir/003_test_probe.legacy.sql" <<SQL
SELECT CASE WHEN NOT EXISTS (
    SELECT 1 FROM information_schema.tables
    WHERE table_schema = DATABASE() AND table_name = '$table_name'
) THEN 'legacy-compatible' ELSE 'not-legacy-compatible' END AS migration_003_legacy_state;
SQL
}

echo '1/9 fresh init bootstrap has exact checksummed history and is a no-op'
reset_bootstrap_schema
fresh_output=$(run_migrator_dir "$migrations_dir")
assert_contains 'Schema migration history is current.' "$fresh_output" 'fresh bootstrap rerun result'
assert_history_001_002
assert_eq 0 "$(scalar "SELECT execution_ms FROM schema_migrations WHERE version = '002_schema_history_integrity';")" \
    'init bootstrap 002 execution time is zero'

echo '2/9 legacy schema upgrades through 001 and the 002 history bridge'
reset_legacy_schema
legacy_output=$(run_migrator_dir "$migrations_dir")
assert_contains 'Applying migration 001_harden_inventory.' "$legacy_output" 'legacy 001 application'
assert_contains 'Applying migration 002_schema_history_integrity.' "$legacy_output" 'legacy 002 application'
assert_history_001_002
assert_inventory_reconciled
assert_eq 1 "$(scalar "SELECT COUNT(*) FROM schema_migrations WHERE version = '001_harden_inventory';")" \
    'legacy 001 identity was retained while metadata was backfilled'

echo '3/9 unsupported legacy shape is rejected before 001 SQL or marker'
reset_legacy_schema
mysql_test --execute 'ALTER TABLE products ADD COLUMN unexpected_legacy_column INT NULL;'
set +e
run_migrator_dir "$migrations_dir" > "$test_tmp/legacy-shape-refusal.log" 2>&1
legacy_shape_status=$?
set -e
[ "$legacy_shape_status" -ne 0 ] || fail 'unsupported legacy shape unexpectedly ran 001'
assert_contains 'complete legacy table shape is unsupported; refusing to stream 001 primary SQL.' \
    "$(cat "$test_tmp/legacy-shape-refusal.log")" 'legacy shape refusal diagnostic'
assert_eq 0 "$(scalar "SELECT COUNT(*) FROM schema_migrations WHERE version = '001_harden_inventory';")" \
    '001 marker must remain absent after legacy shape refusal'
assert_eq 777 "$(scalar "SELECT quantity FROM products WHERE id = 'history-product';")" \
    '001 inventory reconciliation must not run after legacy shape refusal'
assert_eq varchar "$(scalar "SELECT data_type FROM information_schema.columns WHERE table_schema = DATABASE() AND table_name = 'products' AND column_name = 'category';")" \
    '001 product-column DDL must not run after legacy shape refusal'
assert_eq 0 "$(scalar "SELECT COUNT(*) FROM information_schema.table_constraints WHERE constraint_schema = DATABASE() AND table_name = 'products' AND constraint_type = 'CHECK';")" \
    '001 check-constraint DDL must not run after legacy shape refusal'

echo '4/9 001 post-SQL/pre-marker failpoint recovers from verified state'
reset_legacy_schema
set +e
run_migrator_dir "$migrations_dir" 1 after_apply_before_marker 0 > "$test_tmp/001-failpoint.log" 2>&1
failpoint_001_status=$?
set -e
assert_eq 86 "$failpoint_001_status" '001 failpoint exit status'
assert_eq 0 "$(scalar "SELECT COUNT(*) FROM schema_migrations WHERE version = '001_harden_inventory';")" \
    '001 marker is absent after the post-SQL failpoint'
recovery_001_output=$(run_migrator_dir "$migrations_dir")
assert_contains 'Migration 001_harden_inventory was already applied without a marker; verified and recording recovery marker.' \
    "$recovery_001_output" '001 verified recovery result'
assert_history_001_002
assert_inventory_reconciled

echo '5/9 old final-001 marker upgrades only through 002'
reset_legacy_schema
mysql_test --execute '
    CREATE TABLE schema_migrations (
        version VARCHAR(64) NOT NULL,
        applied_at TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
        PRIMARY KEY (version)
    ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;
'
mysql_test < "$migrations_dir/001_harden_inventory.sql"
mysql_test --execute "INSERT INTO schema_migrations (version) VALUES ('001_harden_inventory');"
bridge_output=$(run_migrator_dir "$migrations_dir")
assert_contains 'Migration 001_harden_inventory is already recorded and verified; skipping.' "$bridge_output" 'recorded 001 skip'
assert_contains 'Applying migration 002_schema_history_integrity.' "$bridge_output" '002 bridge application'
assert_history_001_002
assert_inventory_reconciled

echo '6/9 generic 003 applies, verifies, and reruns without reapplying'
reset_bootstrap_schema
generic_dir="$test_tmp/generic"
prepare_generic_migrations "$generic_dir" migration_test_003
generic_output=$(run_migrator_dir "$generic_dir")
assert_contains 'Migration 003_test_probe applied and recorded.' "$generic_output" 'generic 003 application'
assert_eq 1 "$(scalar "SELECT COUNT(*) FROM migration_test_003;")" 'generic 003 table exists'
assert_eq 1 "$(scalar "SELECT COUNT(*) FROM schema_migrations WHERE version = '003_test_probe' AND description = 'test probe';")" \
    'generic 003 checksummed marker'
generic_rerun_output=$(run_migrator_dir "$generic_dir")
assert_contains 'Schema migration history is current.' "$generic_rerun_output" 'generic 003 rerun'
assert_eq 1 "$(scalar "SELECT COUNT(*) FROM schema_migrations WHERE version = '003_test_probe';")" 'generic 003 not reapplied'

echo '7/9 checksum mismatch fails before pending 003 sentinel DDL'
reset_bootstrap_schema
prepare_generic_migrations "$generic_dir" migration_sentinel_003
printf '\n-- test-only checksum mutation\n' >> "$generic_dir/002_schema_history_integrity.sql"
set +e
run_migrator_dir "$generic_dir" > "$test_tmp/checksum-mismatch.log" 2>&1
checksum_status=$?
set -e
[ "$checksum_status" -ne 0 ] || fail 'mutated 002 unexpectedly ran pending 003'
assert_contains 'Migration 002_schema_history_integrity checksum differs from its discovered SHA-256.' \
    "$(cat "$test_tmp/checksum-mismatch.log")" 'checksum mismatch diagnostic'
assert_eq 0 "$(scalar "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name = 'migration_sentinel_003';")" \
    'sentinel DDL must not run after history validation failure'

echo '8/9 generic failpoint leaves an unmarked verified state and recovers'
reset_bootstrap_schema
prepare_generic_migrations "$generic_dir" migration_fail_003
set +e
run_migrator_dir "$generic_dir" 1 after_apply_before_marker:003_test_probe 0 > "$test_tmp/failpoint.log" 2>&1
failpoint_status=$?
set -e
assert_eq 86 "$failpoint_status" 'generic 003 failpoint exit status'
assert_eq 1 "$(scalar "SELECT COUNT(*) FROM migration_fail_003;")" 'generic DDL completed before failpoint'
assert_eq 0 "$(scalar "SELECT COUNT(*) FROM schema_migrations WHERE version = '003_test_probe';")" 'generic marker absent after failpoint'
recovery_output=$(run_migrator_dir "$generic_dir")
assert_contains 'Migration 003_test_probe was already applied without a marker; verified and recording recovery marker.' \
    "$recovery_output" 'generic recovery result'
assert_eq 0 "$(scalar "SELECT execution_ms FROM schema_migrations WHERE version = '003_test_probe';")" 'generic recovery execution time is zero'

echo '9/9 generic runner times out while another same-session runner holds the lock'
reset_bootstrap_schema
prepare_generic_migrations "$generic_dir" migration_lock_003
run_migrator_dir "$generic_dir" 1 '' 5 > "$test_tmp/runner-one.log" 2>&1 &
runner_one_pid=$!
attempt=0
while ! grep -F 'Acquired inventory migration lock.' "$test_tmp/runner-one.log" >/dev/null 2>&1; do
    attempt=$((attempt + 1))
    if [ "$attempt" -ge 10 ]; then
        wait "$runner_one_pid" || :
        fail 'first runner did not acquire the migration lock'
    fi
    sleep 1
done
set +e
run_migrator_dir "$generic_dir" '' '' 0 1 > "$test_tmp/runner-two.log" 2>&1
runner_two_status=$?
set -e
[ "$runner_two_status" -ne 0 ] || fail 'second runner unexpectedly acquired the migration lock'
assert_contains 'Could not acquire the inventory migration lock within 1s.' \
    "$(cat "$test_tmp/runner-two.log")" 'second runner lock timeout'
wait "$runner_one_pid"
assert_eq 1 "$(scalar "SELECT COUNT(*) FROM schema_migrations WHERE version = '003_test_probe';")" 'lock-holder applied generic 003 once'

assert_eq "$original_001_sql" "$(sha256sum "$migrations_dir/001_harden_inventory.sql")" '001 SQL source artifact unchanged'
assert_eq "$original_001_verify" "$(sha256sum "$migrations_dir/001_harden_inventory.verify.sql")" '001 verifier source artifact unchanged'
assert_eq "$original_001_legacy" "$(sha256sum "$migrations_dir/001_harden_inventory.legacy.sql")" '001 legacy source artifact unchanged'

echo 'PASS: db/migrations/tests/migrate.sh'
