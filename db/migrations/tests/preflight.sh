#!/bin/sh
# Database-free regressions. A fail-closed mysql stub is the only client on PATH.
set -eu
umask 077
tests_dir=$(CDPATH= cd "$(dirname "$0")" && pwd)
migrations_dir=$(CDPATH= cd "$tests_dir/.." && pwd)
. "$tests_dir/artifacts.sh"
test_tmp=$(mktemp -d "${TMPDIR:-/tmp}/migration-preflight.XXXXXX")
cleanup() {
    status=$?
    trap - 0
    rm -rf "$test_tmp"
    exit "$status"
}
trap cleanup 0
trap 'exit 130' 1 2 3 15
mkdir "$test_tmp/bin"
cat > "$test_tmp/bin/mysql" <<'SH'
#!/bin/sh
printf 'mysql invoked\n' >> "$MYSQL_STUB_CALLS"
# Consume the FIFO so even a mistaken runner invocation terminates, never hangs.
while IFS= read -r statement; do
    printf '%s\n' "$statement" >> "$MYSQL_STUB_CALLS"
    case "$statement" in
        "SELECT '__migration_lock_acquired__';")
            printf '0\n__migration_lock_acquired__\n'
            exit 97
            ;;
    esac
done
exit 97
SH
chmod 700 "$test_tmp/bin/mysql"
PATH="$test_tmp/bin:$PATH"
MYSQL_STUB_CALLS="$test_tmp/mysql.calls"
export PATH MYSQL_STUB_CALLS
# These are inert stub values, not credentials for any server.
export MYSQL_DATABASE=stub MYSQL_USER=stub MYSQL_PASSWORD=stub
export MYSQL_TEST_DATABASE=stub MYSQL_TEST_USER=stub MYSQL_TEST_PASSWORD=stub
export MYSQL_MIGRATION_TEST_MODE= MYSQL_MIGRATION_TEST_FAILPOINT=
export MYSQL_MIGRATION_TEST_HOLD_LOCK_SECONDS=0 MYSQL_MIGRATION_LOCK_TIMEOUT=120

refuse_without_client() {
    label=$1
    expected=$2
    shift 2
    : > "$MYSQL_STUB_CALLS"
    if "$@" > "$test_tmp/output.log" 2>&1; then
        echo "FAIL: $label unexpectedly succeeded" >&2
        exit 1
    fi
    grep -F "$expected" "$test_tmp/output.log" >/dev/null || {
        echo "FAIL: $label missing diagnostic: $expected" >&2
        exit 1
    }
    [ ! -s "$MYSQL_STUB_CALLS" ] || {
        echo "FAIL: $label invoked mysql (possibly destructive SQL)" >&2
        exit 1
    }
    echo "PASS: $label"
}

refuse_without_client no-opt-in MYSQL_TEST_ALLOW_DESTRUCTIVE \
    env MYSQL_TEST_ALLOW_DESTRUCTIVE= MYSQL_TEST_INIT_FILE="$migrations_dir/../init.sql" sh "$tests_dir/migrate.sh"
refuse_without_client wrong-opt-in MYSQL_TEST_ALLOW_DESTRUCTIVE \
    env MYSQL_TEST_ALLOW_DESTRUCTIVE=yes sh "$tests_dir/migrate.sh"
refuse_without_client missing-init 'initializer is not a readable regular file' \
    env MYSQL_TEST_ALLOW_DESTRUCTIVE=1 MYSQL_TEST_INIT_FILE="$test_tmp/absent.sql" sh "$tests_dir/migrate.sh"
refuse_without_client directory-init 'initializer is not a readable regular file' \
    env MYSQL_TEST_ALLOW_DESTRUCTIVE=1 MYSQL_TEST_INIT_FILE="$test_tmp" sh "$tests_dir/migrate.sh"

for discovery_case in $discovery_cases; do
    fixture_dir="$test_tmp/$discovery_case"
    copy_migrations "$migrations_dir" "$fixture_dir"
    prepare_probe_migration "$fixture_dir" 003_test_probe migration_sentinel_003
    mutate_discovery_case "$fixture_dir" "$discovery_case"
    refuse_without_client "$discovery_case" "$refusal_diagnostic" \
        env MYSQL_MIGRATIONS_DIR="$fixture_dir" sh "$migrations_dir/migrate.sh"
done
refuse_without_client failpoint-without-mode 'controls require MYSQL_MIGRATION_TEST_MODE=1' \
    env MYSQL_MIGRATION_TEST_MODE= MYSQL_MIGRATION_TEST_FAILPOINT=after_apply_before_marker sh "$migrations_dir/migrate.sh"
refuse_without_client invalid-timeout 'must be a positive integer' \
    env MYSQL_MIGRATION_LOCK_TIMEOUT=0 sh "$migrations_dir/migrate.sh"

# Reject an identity that would fail history INSERT only after primary DDL.
identity_dir="$test_tmp/identity-boundary"
copy_migrations "$migrations_dir" "$identity_dir"
identity_129="003_$(printf '%0125d' 0 | tr 0 a)"
prepare_probe_migration "$identity_dir" "$identity_129" migration_sentinel_003
refuse_without_client oversized-identity 'at most 128 characters' \
    env MYSQL_MIGRATIONS_DIR="$identity_dir" sh "$migrations_dir/migrate.sh"
for suffix in sql verify.sql legacy.sql; do
    mv "$identity_dir/$identity_129.$suffix" "$identity_dir/${identity_129%a}.$suffix"
done

# The 128-character boundary is accepted and reaches only the stub lock refusal.
: > "$MYSQL_STUB_CALLS"
if env MYSQL_MIGRATIONS_DIR="$identity_dir" MYSQL_MIGRATION_TEST_MODE= \
    MYSQL_MIGRATION_TEST_FAILPOINT= MYSQL_MIGRATION_TEST_HOLD_LOCK_SECONDS=0 \
    MYSQL_MIGRATION_LOCK_TIMEOUT=1 sh "$migrations_dir/migrate.sh" > "$test_tmp/valid.log" 2>&1; then
    echo 'FAIL: stub lock refusal unexpectedly succeeded' >&2
    exit 1
fi
grep -F 'mysql invoked' "$MYSQL_STUB_CALLS" >/dev/null
grep -F 'Could not acquire the inventory migration lock within 1s.' "$test_tmp/valid.log" >/dev/null
if grep -Ei 'DROP|CREATE|ALTER|INSERT|UPDATE|DELETE' "$MYSQL_STUB_CALLS" >/dev/null; then
    echo 'FAIL: discovery control sent destructive SQL' >&2
    exit 1
fi
echo 'PASS: valid discovery reaches only the stub lock refusal'
echo 'PASS: db/migrations/tests/preflight.sh (no database)'
