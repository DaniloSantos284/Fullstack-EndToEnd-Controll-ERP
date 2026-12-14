#!/bin/sh

# Real-MySQL integration test for the checksummed migration-history runner.
#
# Required: MYSQL_TEST_ALLOW_DESTRUCTIVE=1 and a disposable database,
# MYSQL_TEST_USER, MYSQL_TEST_PASSWORD, MYSQL_TEST_DATABASE.
# Optional: MYSQL_TEST_HOST (127.0.0.1), MYSQL_TEST_PORT (3306),
# MYSQL_TEST_INIT_FILE (../init.sql relative to migrations), MYSQL_TEST_LOG_DIR.
#
# This script never changes a source migration artifact.  Generic test
# migrations are created in a private copy and the test database is limited to
# products, stock_movements, schema_migrations, and migration_* test tables.
set -eu

# Refuse accidental execution before credentials, connection, or any DROP.
[ "${MYSQL_TEST_ALLOW_DESTRUCTIVE:-}" = 1 ] || {
    echo 'Refusing destructive migration tests: set MYSQL_TEST_ALLOW_DESTRUCTIVE=1 only for a disposable database.' >&2
    exit 1
}
migrations_dir=$(CDPATH= cd "$(dirname "$0")/.." && pwd)
init_file=${MYSQL_TEST_INIT_FILE:-$(CDPATH= cd "$migrations_dir/.." && pwd)/init.sql}
[ -f "$init_file" ] && [ -r "$init_file" ] || {
    echo "Migration test initializer is not a readable regular file: $init_file (MYSQL_TEST_INIT_FILE)." >&2
    exit 1
}

: "${MYSQL_TEST_HOST:=127.0.0.1}"
: "${MYSQL_TEST_PORT:=3306}"
: "${MYSQL_TEST_DATABASE:?MYSQL_TEST_DATABASE must be set}"
: "${MYSQL_TEST_USER:?MYSQL_TEST_USER must be set}"
: "${MYSQL_TEST_PASSWORD:?MYSQL_TEST_PASSWORD must be set}"

umask 077
test_tmp=$(mktemp -d "${TMPDIR:-/tmp}/migration-tests.XXXXXX")
test_log_dir="$test_tmp/logs"
if [ -n "${MYSQL_TEST_LOG_DIR:-}" ]; then
    mkdir -p "$MYSQL_TEST_LOG_DIR"
    test_log_dir=$(mktemp -d "$MYSQL_TEST_LOG_DIR/migrations.XXXXXX")
fi
mkdir -p "$test_log_dir"
chmod 700 "$test_log_dir"
. "$migrations_dir/tests/artifacts.sh"
original_001_sql=$(sha256sum "$migrations_dir/001_harden_inventory.sql")
original_001_verify=$(sha256sum "$migrations_dir/001_harden_inventory.verify.sql")
original_001_legacy=$(sha256sum "$migrations_dir/001_harden_inventory.legacy.sql")
checksum_001=fdb74b83bf531be6ad0e49d15a31c39c7a0cf68e41dcbc48aae7ea4677a5e89f
checksum_002=$(sha256sum "$migrations_dir/002_schema_history_integrity.sql")
checksum_002=${checksum_002%% *}

cleanup() {
    status=$?
    trap - 0 1 2 3 15
    if [ -n "${MYSQL_TEST_LOG_DIR:-}" ]; then
        echo "Migration runner logs (exit $status): $test_log_dir" >&2
    fi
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
    # An explicit log path lets the concurrent test observe lock acquisition
    # live, while ordinary callers receive the captured output after completion.
    migration_log=${6:-}
    if [ -z "$migration_log" ]; then
        migration_log=$(mktemp "$test_log_dir/runner.XXXXXX.log")
    fi
    if env \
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
        sh "$migrations_dir/migrate.sh" > "$migration_log" 2>&1; then
        migration_status=0
    else
        migration_status=$?
    fi
    cat "$migration_log"
    return "$migration_status"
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
        DROP TABLE IF EXISTS migration_partial_first;
        DROP TABLE IF EXISTS migration_partial_second;
        DROP TABLE IF EXISTS migration_sentinel_004;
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

reset_final_001_schema() {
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

# Compare structural metadata, not SHOW CREATE formatting or deployment clocks.
# History identity/description/checksum must converge; temporal fields must be
# valid, but upgrades need not have bootstrap's timestamps or zero duration.
snapshot_baseline() {
    destination=$1
    mysql_test --batch --skip-column-names --execute "
        SELECT table_name, table_type, engine, table_collation
        FROM information_schema.tables WHERE table_schema=DATABASE() ORDER BY table_name;
        SELECT table_name, column_name, ordinal_position, column_type, is_nullable,
            column_default, extra, character_set_name, collation_name
        FROM information_schema.columns WHERE table_schema=DATABASE()
        ORDER BY table_name, ordinal_position;
        SELECT table_name, constraint_name, constraint_type
        FROM information_schema.table_constraints WHERE constraint_schema=DATABASE()
        ORDER BY table_name, constraint_name;
        SELECT table_name, index_name, seq_in_index, column_name, collation, non_unique
        FROM information_schema.statistics WHERE table_schema=DATABASE()
        ORDER BY table_name, index_name, seq_in_index;
        SELECT table_name, constraint_name, column_name, ordinal_position,
            referenced_table_name, referenced_column_name
        FROM information_schema.key_column_usage WHERE constraint_schema=DATABASE()
        ORDER BY table_name, constraint_name, ordinal_position;
        SELECT table_name, constraint_name, referenced_table_name, update_rule, delete_rule
        FROM information_schema.referential_constraints WHERE constraint_schema=DATABASE()
        ORDER BY table_name, constraint_name;
        SELECT constraint_name, check_clause FROM information_schema.check_constraints
        WHERE constraint_schema=DATABASE() ORDER BY constraint_name;
        SELECT version, description, checksum FROM schema_migrations ORDER BY version;
    " > "$destination"
    assert_eq 0 "$(scalar 'SELECT COUNT(*) FROM schema_migrations WHERE applied_at IS NULL OR applied_at > CURRENT_TIMESTAMP(3) OR execution_ms IS NULL OR execution_ms < 0;')" \
        'history temporal metadata is semantically valid'
}

assert_baseline_convergence() {
    path_label=$1
    snapshot_baseline "$test_tmp/upgrade-baseline"
    bootstrap_hash=$(sha256sum "$test_tmp/bootstrap-baseline")
    upgrade_hash=$(sha256sum "$test_tmp/upgrade-baseline")
    assert_eq "${bootstrap_hash%% *}" "${upgrade_hash%% *}" \
        "$path_label converges to bootstrap schema and stable history"
    echo "PASS: $path_label converges to bootstrap schema/history; inventory and temporal invariants verified."
}

prepare_generic_migrations() {
    generic_dir=$1
    table_name=$2
    rm -rf "$generic_dir"
    copy_migrations "$migrations_dir" "$generic_dir"
    prepare_probe_migration "$generic_dir" 003_test_probe "$table_name"
}

table_count() {
    scalar "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name = '$1';"
}

assert_no_pending_effects() {
    assert_eq 0 "$(table_count migration_sentinel_003)" 'pending 003 sentinel DDL remains absent'
    assert_eq 0 "$(table_count migration_sentinel_004)" 'pending 004 sentinel DDL remains absent'
    assert_eq 0 "$(scalar "SELECT COUNT(*) FROM schema_migrations WHERE version >= '003' AND version < '005';")" \
        'pending migration markers remain absent'
}

expect_refusal() {
    refusal_log="$test_tmp/$1.log"
    if run_migrator_dir "$generic_dir" > "$refusal_log" 2>&1; then
        fail "$1 unexpectedly succeeded"
    fi
    assert_contains "$2" "$(cat "$refusal_log")" "$1 diagnostic"
}

echo '1 fresh init bootstrap has exact checksummed history and is a no-op'
reset_bootstrap_schema
fresh_output=$(run_migrator_dir "$migrations_dir")
assert_contains 'Schema migration history is current.' "$fresh_output" 'fresh bootstrap rerun result'
assert_history_001_002
assert_eq 0 "$(scalar "SELECT execution_ms FROM schema_migrations WHERE version = '002_schema_history_integrity';")" \
    'init bootstrap 002 execution time is zero'
snapshot_baseline "$test_tmp/bootstrap-baseline"

echo '2 legacy schema upgrades through 001 and the 002 history bridge'
reset_legacy_schema
assert_eq 3 "$(scalar "SELECT COUNT(*) FROM information_schema.columns WHERE table_schema=DATABASE() AND ((table_name='products' AND column_name IN ('created_at','updated_at')) OR (table_name='stock_movements' AND column_name='created_at')) AND data_type='timestamp' AND datetime_precision=0 AND is_nullable='YES';")" \
    'historical fixture emits three nullable zero-precision timestamps'
assert_eq 'NO ACTION' "$(scalar "SELECT update_rule FROM information_schema.referential_constraints WHERE constraint_schema=DATABASE() AND constraint_name='fk_stock_movements_product';")" \
    'pinned server reports omitted FK ON UPDATE as NO ACTION'
mysql_test --execute "UPDATE products SET created_at=NULL,updated_at=NULL WHERE id='history-product'; UPDATE stock_movements SET created_at=NULL WHERE id='movement-in';"
assert_eq 3 "$(scalar 'SELECT (SELECT COUNT(*) FROM products WHERE created_at IS NULL) + (SELECT COUNT(*) FROM products WHERE updated_at IS NULL) + (SELECT COUNT(*) FROM stock_movements WHERE created_at IS NULL);')" \
    'three legacy timestamp NULLs are present before 001'
legacy_output=$(run_migrator_dir "$migrations_dir")
assert_contains 'Applying migration 001_harden_inventory.' "$legacy_output" 'legacy 001 application'
assert_contains 'Applying migration 002_schema_history_integrity.' "$legacy_output" 'legacy 002 application'
assert_history_001_002
assert_inventory_reconciled
assert_eq 0 "$(scalar 'SELECT (SELECT COUNT(*) FROM products WHERE created_at IS NULL) + (SELECT COUNT(*) FROM products WHERE updated_at IS NULL) + (SELECT COUNT(*) FROM stock_movements WHERE created_at IS NULL);')" \
    '001 repaired all three legacy timestamp NULLs'
assert_eq 3 "$(scalar "SELECT COUNT(*) FROM information_schema.columns WHERE table_schema=DATABASE() AND ((table_name='products' AND column_name IN ('created_at','updated_at')) OR (table_name='stock_movements' AND column_name='created_at')) AND data_type='timestamp' AND datetime_precision=3 AND is_nullable='NO';")" \
    '001 finalized all three timestamps as precision-three NOT NULL'
echo 'PASS: three legacy timestamp NULLs existed before 001 and were repaired to final NOT NULL timestamps.'
assert_baseline_convergence legacy-pre-001
assert_eq 1 "$(scalar "SELECT COUNT(*) FROM schema_migrations WHERE version = '001_harden_inventory';")" \
    'legacy 001 identity was retained while metadata was backfilled'

echo '3 unsupported legacy shape is rejected before 001 SQL or marker'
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

echo '4 001 post-SQL/pre-marker failpoint recovers from verified state'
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

echo '5 old final-001 marker upgrades only through 002'
reset_final_001_schema
bridge_output=$(run_migrator_dir "$migrations_dir")
assert_contains 'Migration 001_harden_inventory is already recorded and verified; skipping.' "$bridge_output" 'recorded 001 skip'
assert_contains 'Applying migration 002_schema_history_integrity.' "$bridge_output" '002 bridge application'
assert_history_001_002
assert_inventory_reconciled
assert_baseline_convergence final-001

echo '6 generic 003 applies, verifies, and reruns without reapplying'
reset_bootstrap_schema
generic_dir="$test_tmp/generic"
prepare_generic_migrations "$generic_dir" migration_test_003
generic_output=$(run_migrator_dir "$generic_dir")
assert_contains 'Migration 003_test_probe applied and recorded.' "$generic_output" 'generic 003 application'
assert_eq 1 "$(table_count migration_test_003)" 'generic 003 table exists'
assert_eq 1 "$(scalar "SELECT COUNT(*) FROM schema_migrations WHERE version = '003_test_probe' AND description = 'test probe';")" \
    'generic 003 checksummed marker'
generic_rerun_output=$(run_migrator_dir "$generic_dir")
assert_contains 'Schema migration history is current.' "$generic_rerun_output" 'generic 003 rerun'
assert_eq 1 "$(scalar "SELECT COUNT(*) FROM schema_migrations WHERE version = '003_test_probe';")" 'generic 003 not reapplied'

echo '7 checksum mismatch fails before pending 003 sentinel DDL'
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
assert_no_pending_effects

echo '8 generic failpoint leaves an unmarked verified state and recovers'
reset_bootstrap_schema
prepare_generic_migrations "$generic_dir" migration_fail_003
set +e
run_migrator_dir "$generic_dir" 1 after_apply_before_marker:003_test_probe 0 > "$test_tmp/failpoint.log" 2>&1
failpoint_status=$?
set -e
assert_eq 86 "$failpoint_status" 'generic 003 failpoint exit status'
assert_eq 1 "$(table_count migration_fail_003)" 'generic DDL completed before failpoint'
assert_eq 0 "$(scalar "SELECT COUNT(*) FROM schema_migrations WHERE version = '003_test_probe';")" 'generic marker absent after failpoint'
recovery_output=$(run_migrator_dir "$generic_dir")
assert_contains 'Migration 003_test_probe was already applied without a marker; verified and recording recovery marker.' \
    "$recovery_output" 'generic recovery result'
assert_eq 0 "$(scalar "SELECT execution_ms FROM schema_migrations WHERE version = '003_test_probe';")" 'generic recovery execution time is zero'

echo '9 generic runner times out while another same-session runner holds the lock'
reset_bootstrap_schema
prepare_generic_migrations "$generic_dir" migration_lock_003
lock_live_log="$test_log_dir/runner-one-live.log"
run_migrator_dir "$generic_dir" 1 '' 5 120 "$lock_live_log" > "$test_tmp/runner-one.log" 2>&1 &
runner_one_pid=$!
attempt=0
while ! grep -F 'Acquired inventory migration lock.' "$lock_live_log" >/dev/null 2>&1; do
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

echo '10 corrupt history is refused before pending DDL or markers'
for history_case in gap unknown newer description; do
    reset_bootstrap_schema
    prepare_generic_migrations "$generic_dir" migration_sentinel_003
    prepare_probe_migration "$generic_dir" 004_after_probe migration_sentinel_004
    case "$history_case" in
        gap)
            mysql_test --execute "DELETE FROM schema_migrations WHERE version = '001_harden_inventory';"
            diagnostic='History gap: migration 001_harden_inventory is missing before recorded migration 002_schema_history_integrity.'
            ;;
        unknown|newer)
            if [ "$history_case" = unknown ]; then
                unknown_identity=002_unknown
                diagnostic='Unknown migration version 002_unknown is recorded in schema_migrations.'
            else
                unknown_identity=999_future
                diagnostic='Unknown newer migration version 999_future is recorded in schema_migrations.'
            fi
            mysql_test --execute "INSERT INTO schema_migrations (version, description, checksum, execution_ms) VALUES ('$unknown_identity', 'test corruption', REPEAT('0', 64), 0);"
            ;;
        description)
            mysql_test --execute "UPDATE schema_migrations SET description = 'wrong description' WHERE version = '002_schema_history_integrity';"
            diagnostic='Migration 002_schema_history_integrity description differs from discovered migration history.'
            ;;
    esac
    expect_refusal "history-$history_case" "$diagnostic"
    assert_no_pending_effects
done

echo '11 invalid private artifacts are refused before pending DDL or markers'
for discovery_case in $discovery_cases; do
    reset_bootstrap_schema
    prepare_generic_migrations "$generic_dir" migration_sentinel_003
    mutate_discovery_case "$generic_dir" "$discovery_case"
    expect_refusal "$discovery_case" "$refusal_diagnostic"
    assert_no_pending_effects
done

echo '12 actual partial DDL cannot be replayed or marked, nor allow later DDL'
reset_bootstrap_schema
prepare_generic_migrations "$generic_dir" migration_partial_first
prepare_probe_migration "$generic_dir" 004_after_probe migration_sentinel_004
cat > "$generic_dir/003_test_probe.sql" <<'SQL'
CREATE TABLE migration_partial_first (id INT NOT NULL PRIMARY KEY) ENGINE=InnoDB;
SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'synthetic partial DDL stop';
CREATE TABLE migration_partial_second (id INT NOT NULL PRIMARY KEY) ENGINE=InnoDB;
SQL
cat > "$generic_dir/003_test_probe.verify.sql" <<'SQL'
SELECT CASE WHEN (
    SELECT COUNT(*) FROM information_schema.tables
    WHERE table_schema = DATABASE()
      AND table_name IN ('migration_partial_first', 'migration_partial_second')
) = 2 THEN 'verified' ELSE 'not-verified' END;
SQL
cat > "$generic_dir/003_test_probe.legacy.sql" <<'SQL'
SELECT CASE WHEN (
    SELECT COUNT(*) FROM information_schema.tables
    WHERE table_schema = DATABASE()
      AND table_name IN ('migration_partial_first', 'migration_partial_second')
) = 0 THEN 'legacy-compatible' ELSE 'not-legacy-compatible' END;
SQL
expect_refusal partial-initial 'synthetic partial DDL stop'
assert_eq 1 "$(table_count migration_partial_first)" 'first DDL really committed'
assert_eq 0 "$(table_count migration_partial_second)" 'second DDL never ran'
assert_no_pending_effects
assert_eq not-verified "$(mysql_test --batch --skip-column-names < "$generic_dir/003_test_probe.verify.sql")" \
    'partial state is not complete'
assert_eq not-legacy-compatible "$(mysql_test --batch --skip-column-names < "$generic_dir/003_test_probe.legacy.sql")" \
    'partial state is not safe to replay'
expect_refusal partial-rerun 'Migration 003_test_probe is neither verified nor legacy-compatible; it may be partially applied.'
assert_eq 1 "$(table_count migration_partial_first)" 'rerun preserves first partial DDL'
assert_eq 0 "$(table_count migration_partial_second)" 'rerun refuses remaining DDL'
assert_no_pending_effects

echo '13 generic recorded migrations are not reverified; only primary bytes are checksummed'
reset_bootstrap_schema
prepare_generic_migrations "$generic_dir" migration_test_003
run_migrator_dir "$generic_dir"
primary_checksum=$(sha256sum "$generic_dir/003_test_probe.sql")
primary_checksum=${primary_checksum%% *}
assert_eq "$primary_checksum" "$(scalar "SELECT checksum FROM schema_migrations WHERE version = '003_test_probe';")" \
    'history checksum covers the primary only'
# Deliberate private policy probe, NOT permission to edit released companions.
# The immutable-artifact CI gate protects released companions outside the runner.
printf "SELECT 'not-verified';\n" > "$generic_dir/003_test_probe.verify.sql"
printf "SELECT 'not-legacy-compatible';\n" > "$generic_dir/003_test_probe.legacy.sql"
mysql_test --execute 'DROP TABLE migration_test_003;'
prepare_probe_migration "$generic_dir" 004_after_probe migration_sentinel_004
run_migrator_dir "$generic_dir"
assert_eq 0 "$(table_count migration_test_003)" 'recorded generic migration is neither replayed nor reverified'
assert_eq 1 "$(table_count migration_sentinel_004)" 'later generic migration can replace old invariants'
assert_eq 1 "$(scalar "SELECT COUNT(*) FROM schema_migrations WHERE version = '003_test_probe' AND checksum = '$primary_checksum';")" \
    'companion mutation does not change the primary history checksum'

echo '14 recorded 001 is specially reverified before pending DDL'
reset_bootstrap_schema
prepare_generic_migrations "$generic_dir" migration_sentinel_003
mysql_test --execute 'ALTER TABLE products ADD COLUMN unexpected_drift INT NULL;'
expect_refusal recorded-001-drift 'Migration 001_harden_inventory is recorded but its schema/data invariants do not hold; refusing to continue.'
assert_no_pending_effects

echo '15 exact legacy timestamp/FK shape accepts equivalent RESTRICT, refuses drift before DDL'
reset_legacy_schema
mysql_test --execute 'ALTER TABLE stock_movements DROP FOREIGN KEY fk_stock_movements_product; ALTER TABLE stock_movements ADD CONSTRAINT fk_stock_movements_product FOREIGN KEY (product_id) REFERENCES products(id) ON DELETE CASCADE ON UPDATE RESTRICT;'
assert_eq RESTRICT "$(scalar "SELECT update_rule FROM information_schema.referential_constraints WHERE constraint_schema=DATABASE() AND constraint_name='fk_stock_movements_product';")" \
    'explicit FK RESTRICT is stored before the positive upgrade'
restrict_output=$(run_migrator_dir "$migrations_dir")
assert_contains 'Applying migration 001_harden_inventory.' "$restrict_output" 'explicit equivalent FK RESTRICT accepted'
assert_history_001_002
assert_inventory_reconciled
assert_baseline_convergence legacy-explicit-restrict
for shape_case in products-created-nullability products-updated-nullability movement-created-nullability timestamp-precision timestamp-default timestamp-extra foreign-update-cascade foreign-delete-restrict; do
    reset_legacy_schema
    prepare_generic_migrations "$generic_dir" migration_sentinel_003
    prepare_probe_migration "$generic_dir" 004_after_probe migration_sentinel_004
    case "$shape_case" in
        products-created-nullability)
            mutation='ALTER TABLE products MODIFY created_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP;' ;;
        products-updated-nullability)
            mutation='ALTER TABLE products MODIFY updated_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP;' ;;
        movement-created-nullability)
            mutation='ALTER TABLE stock_movements MODIFY created_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP;' ;;
        timestamp-precision)
            mutation='ALTER TABLE products MODIFY created_at TIMESTAMP(3) NULL DEFAULT CURRENT_TIMESTAMP(3);' ;;
        timestamp-default)
            mutation='ALTER TABLE products MODIFY created_at TIMESTAMP NULL DEFAULT NULL;' ;;
        timestamp-extra)
            mutation='ALTER TABLE products MODIFY created_at TIMESTAMP NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP;' ;;
        foreign-update-cascade)
            mutation='ALTER TABLE stock_movements DROP FOREIGN KEY fk_stock_movements_product; ALTER TABLE stock_movements ADD CONSTRAINT fk_stock_movements_product FOREIGN KEY (product_id) REFERENCES products(id) ON DELETE CASCADE ON UPDATE CASCADE;' ;;
        foreign-delete-restrict)
            mutation='ALTER TABLE stock_movements DROP FOREIGN KEY fk_stock_movements_product; ALTER TABLE stock_movements ADD CONSTRAINT fk_stock_movements_product FOREIGN KEY (product_id) REFERENCES products(id) ON DELETE RESTRICT;' ;;
    esac
    mysql_test --execute "$mutation"
    expect_refusal "$shape_case" 'complete legacy table shape is unsupported; refusing to stream 001 primary SQL.'
    assert_no_pending_effects
    assert_eq 0 "$(scalar "SELECT COUNT(*) FROM schema_migrations;")" 'no 001/002 or pending markers after shape refusal'
    assert_eq 777 "$(scalar "SELECT quantity FROM products WHERE id='history-product';")" 'shape refusal prevents 001 backfill'
    assert_eq varchar "$(scalar "SELECT data_type FROM information_schema.columns WHERE table_schema=DATABASE() AND table_name='products' AND column_name='category';")" 'shape refusal prevents 001 column DDL'
    echo "PASS: $shape_case refused before 001/backfill or pending DDL/markers."
done

echo '16 final 002 post-DDL/pre-marker state recovers only after final verification'
reset_legacy_schema
prepare_generic_migrations "$generic_dir" migration_sentinel_003
prepare_probe_migration "$generic_dir" 004_after_probe migration_sentinel_004
set +e
run_migrator_dir "$generic_dir" 1 after_apply_before_marker:002_schema_history_integrity > "$test_tmp/002-failpoint.log" 2>&1
failpoint_002_status=$?
set -e
assert_eq 86 "$failpoint_002_status" '002 post-DDL failpoint exit status'
assert_eq 1 "$(scalar 'SELECT COUNT(*) FROM schema_migrations;')" 'only 001 marker exists after 002 failpoint'
assert_eq 0 "$(scalar "SELECT COUNT(*) FROM schema_migrations WHERE version='002_schema_history_integrity';")" '002 marker absent after failpoint'
assert_eq verified "$(mysql_test --batch --skip-column-names < "$migrations_dir/002_schema_history_integrity.verify.sql")" \
    '002 final state is genuinely verified before recovery'
assert_no_pending_effects
recovery_002_output=$(run_migrator_dir "$migrations_dir")
assert_contains 'Migration 002_schema_history_integrity was already applied without a marker; verified and recording recovery marker.' \
    "$recovery_002_output" '002 verified recovery result'
case "$recovery_002_output" in
    *'Applying migration '*) fail '002 final recovery unexpectedly reapplied primary SQL' ;;
esac
assert_eq 0 "$(scalar "SELECT execution_ms FROM schema_migrations WHERE version='002_schema_history_integrity';")" '002 recovery duration is zero'
assert_history_001_002
assert_inventory_reconciled
assert_no_pending_effects
assert_baseline_convergence final-002-recovery

echo '17 002 partial/invalid layouts and refusing companions cannot authorize DDL or markers'
for bridge_case in partial-columns invalid-layout legacy-companion-refusal final-verifier-refusal audit-duration post-ddl-verifier-refusal generic-identity-verifier; do
    reset_final_001_schema
    prepare_generic_migrations "$generic_dir" migration_sentinel_003
    prepare_probe_migration "$generic_dir" 004_after_probe migration_sentinel_004
    case "$bridge_case" in
        partial-columns)
            mysql_test --execute 'ALTER TABLE schema_migrations MODIFY version VARCHAR(128) NOT NULL, ADD description VARCHAR(255) NULL AFTER version, ADD checksum CHAR(64) NULL AFTER description, MODIFY applied_at TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3), ADD execution_ms INT UNSIGNED NULL AFTER applied_at;'
            diagnostic='schema_migrations has neither the supported legacy layout nor the final checksummed layout.'
            ;;
        invalid-layout)
            mysql_test --execute 'ALTER TABLE schema_migrations MODIFY applied_at TIMESTAMP(3) NULL DEFAULT CURRENT_TIMESTAMP(3);'
            diagnostic='schema_migrations has neither the supported legacy layout nor the final checksummed layout.'
            ;;
        legacy-companion-refusal)
            printf "SELECT 'not-legacy-compatible';\n" > "$generic_dir/002_schema_history_integrity.legacy.sql"
            diagnostic='Migration 002_schema_history_integrity is neither verified nor legacy-compatible; it may be partially applied.'
            ;;
        final-verifier-refusal)
            set +e
            run_migrator_dir "$generic_dir" 1 after_apply_before_marker:002_schema_history_integrity > "$test_tmp/002-final-refusal-setup.log" 2>&1
            bridge_setup_status=$?
            set -e
            assert_eq 86 "$bridge_setup_status" 'final 002 verifier refusal setup reached post-DDL failpoint'
            printf "SELECT 'not-verified';\n" > "$generic_dir/002_schema_history_integrity.verify.sql"
            diagnostic='Migration 002_schema_history_integrity is neither verified nor legacy-compatible; it may be partially applied.'
            ;;
        audit-duration)
            mysql_test < "$migrations_dir/002_schema_history_integrity.sql"
            mysql_test --execute "UPDATE schema_migrations SET execution_ms=1 WHERE version='001_harden_inventory';"
            assert_eq not-verified "$(mysql_test --batch --skip-column-names < "$migrations_dir/002_schema_history_integrity.verify.sql")" \
                'real 002 verifier refuses final history with invalid 001 audit duration'
            diagnostic='Migration 002_schema_history_integrity is neither verified nor legacy-compatible; it may be partially applied.'
            ;;
        post-ddl-verifier-refusal)
            printf "SELECT 'not-verified';\n" > "$generic_dir/002_schema_history_integrity.verify.sql"
            expect_refusal bridge-post-ddl-initial 'Migration 002_schema_history_integrity completed without satisfying its verification invariants; refusing to record it.'
            assert_eq 5 "$(scalar "SELECT COUNT(*) FROM information_schema.columns WHERE table_schema=DATABASE() AND table_name='schema_migrations';")" \
                '002 primary DDL committed before final verifier refusal'
            assert_eq 0 "$(scalar "SELECT COUNT(*) FROM schema_migrations WHERE version='002_schema_history_integrity';")" \
                'negative post-DDL verifier cannot authorize a 002 marker'
            assert_no_pending_effects
            diagnostic='Migration 002_schema_history_integrity is neither verified nor legacy-compatible; it may be partially applied.'
            ;;
        generic-identity-verifier)
            for suffix in sql verify.sql legacy.sql; do
                mv "$generic_dir/002_schema_history_integrity.$suffix" "$generic_dir/002_generic_bridge.$suffix"
            done
            printf "SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='synthetic generic bridge verifier reached';\n" > "$generic_dir/002_generic_bridge.verify.sql"
            diagnostic='synthetic generic bridge verifier reached'
            ;;
    esac
    history_columns_query="SELECT GROUP_CONCAT(CONCAT(column_name, ':', column_type, ':', is_nullable) ORDER BY ordinal_position) FROM information_schema.columns WHERE table_schema=DATABASE() AND table_name='schema_migrations';"
    history_columns_before=$(scalar "$history_columns_query")
    expect_refusal "bridge-$bridge_case" "$diagnostic"
    assert_eq "$history_columns_before" "$(scalar "$history_columns_query")" '002 refusal preserves history structure'
    assert_eq 1 "$(scalar 'SELECT COUNT(*) FROM schema_migrations;')" '002 refusal preserves only the original 001 marker'
    assert_eq 1 "$(scalar "SELECT COUNT(*) FROM schema_migrations WHERE version='001_harden_inventory';")" '002 refusal does not replace 001 identity'
    assert_no_pending_effects
    assert_inventory_reconciled
    echo "PASS: bridge-$bridge_case refusal preserves observed history and 001 marker; no 002/pending markers or later DDL."
done

echo '18 SQL errors in generic verifiers remain fatal before primary SQL or legacy fallback'
reset_bootstrap_schema
prepare_generic_migrations "$generic_dir" migration_sentinel_003
prepare_probe_migration "$generic_dir" 004_after_probe migration_sentinel_004
printf 'SELECT nonexistent_verifier_column FROM schema_migrations;\n' > "$generic_dir/003_test_probe.verify.sql"
expect_refusal generic-verifier-error 'ERROR 1054 (42S22)'
assert_no_pending_effects
assert_history_001_002
echo 'PASS: generic 003 verifier ERROR 1054 is fatal; no legacy fallback, DDL or marker.'

assert_eq "$original_001_sql" "$(sha256sum "$migrations_dir/001_harden_inventory.sql")" '001 SQL source artifact unchanged'
assert_eq "$original_001_verify" "$(sha256sum "$migrations_dir/001_harden_inventory.verify.sql")" '001 verifier source artifact unchanged'
assert_eq "$original_001_legacy" "$(sha256sum "$migrations_dir/001_harden_inventory.legacy.sql")" '001 legacy source artifact unchanged'

# Success-only handoff: CI integration shares this disposable database. Never
# put this reset in cleanup, where it would erase a failed scenario's evidence.
echo 'Restoring verified original bootstrap baseline for subsequent integration'
reset_bootstrap_schema
final_output=$(run_migrator_dir "$migrations_dir")
assert_contains 'Schema migration history is current.' "$final_output" 'final original migration rerun'
assert_history_001_002
assert_eq verified "$(mysql_test --batch --skip-column-names < "$migrations_dir/001_harden_inventory.verify.sql")" \
    'final bootstrap inventory schema and data are verified'
assert_eq 0 "$(scalar "SELECT COUNT(*) FROM information_schema.columns WHERE table_schema = DATABASE() AND table_name = 'products' AND column_name = 'unexpected_drift';")" \
    'final bootstrap removes deliberate schema drift'
assert_eq 0 "$(scalar "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = DATABASE() AND table_name IN ('migration_test_003', 'migration_sentinel_003', 'migration_fail_003', 'migration_lock_003', 'migration_partial_first', 'migration_partial_second', 'migration_sentinel_004');")" \
    'final bootstrap contains no synthetic migration tables'

echo 'PASS: db/migrations/tests/migrate.sh'
