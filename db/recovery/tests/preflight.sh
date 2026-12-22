#!/bin/sh
# No database or Docker required. Every case must fail before invoking a client.
set -eu
script_dir=$(CDPATH= cd "$(dirname "$0")" && pwd)
umask 077
test_dir=$(mktemp -d "${TMPDIR:-/tmp}/sde-restore-preflight.XXXXXX")
cleanup() {
    status=$?
    trap - 0
    rm -rf "$test_dir"
    exit "$status"
}
trap cleanup 0
trap 'exit 129' 1
trap 'exit 130' 2
trap 'exit 143' 15
mkdir "$test_dir/bin" "$test_dir/migrations"
for client in mysql mysqldump; do
    printf '#!/bin/sh\nprintf called > "$MYSQL_PREFLIGHT_SENTINEL"\nexit 99\n' \
        > "$test_dir/bin/$client"
    chmod 700 "$test_dir/bin/$client"
done
PATH="$test_dir/bin:$PATH"
MYSQL_PREFLIGHT_SENTINEL="$test_dir/client-called"
export PATH MYSQL_PREFLIGHT_SENTINEL

expect_failure() {
    expected=$1
    shift
    if "$@" > "$test_dir/output" 2>&1; then
        printf 'FAIL: preflight unexpectedly succeeded.\n' >&2
        exit 1
    fi
    grep -F "$expected" "$test_dir/output" > /dev/null
    [ ! -e "$MYSQL_PREFLIGHT_SENTINEL" ]
}
expect_failure 'requires MYSQL_TEST_ALLOW_DESTRUCTIVE=1' \
    env MYSQL_TEST_ALLOW_DESTRUCTIVE= MYSQL_ROOT_PASSWORD= sh "$script_dir/restore.sh"
expect_failure 'requires MYSQL_TEST_ALLOW_DESTRUCTIVE=1' \
    env MYSQL_TEST_ALLOW_DESTRUCTIVE=yes MYSQL_ROOT_PASSWORD=not-a-real-secret sh "$script_dir/restore.sh"
expect_failure 'MYSQL_ROOT_PASSWORD must be supplied' \
    env MYSQL_TEST_ALLOW_DESTRUCTIVE=1 MYSQL_ROOT_PASSWORD= sh "$script_dir/restore.sh"
expect_failure 'required migration artifact missing: migrate.sh' \
    env MYSQL_TEST_ALLOW_DESTRUCTIVE=1 MYSQL_ROOT_PASSWORD=not-a-real-secret \
    MYSQL_TEST_MIGRATIONS_DIR="$test_dir/migrations" sh "$script_dir/restore.sh"
: > "$test_dir/migrations/migrate.sh"
expect_failure 'required migration artifact missing: fixtures/legacy-pre-001-harden-inventory.sql' \
    env MYSQL_TEST_ALLOW_DESTRUCTIVE=1 MYSQL_ROOT_PASSWORD=not-a-real-secret \
    MYSQL_TEST_MIGRATIONS_DIR="$test_dir/migrations" sh "$script_dir/restore.sh"
if grep -F 'not-a-real-secret' "$test_dir/output" > /dev/null; then
    printf 'FAIL: preflight disclosed a credential.\n' >&2
    exit 1
fi
printf 'PASS: db/recovery/tests/preflight.sh (five refusals, no database client invoked).\n'
