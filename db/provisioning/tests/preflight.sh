#!/bin/sh
# Database-free input/SQL-generation regressions. The only client is a stub.
set -eu
set +x
umask 077
tests_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/provision-preflight.XXXXXX")
cleanup() {
    status=$?
    trap - 0
    rm -rf "$work"
    exit "$status"
}
trap cleanup 0
trap 'exit 130' 1 2 15
mkdir "$work/bin"
cat > "$work/bin/mysql" <<'SH'
#!/bin/sh
printf '%s\n' "$@" >> "$MYSQL_STUB_OPTIONS"
while [ "$#" -gt 0 ]; do
    if [ "$1" = --execute ]; then
        shift
        case "$1" in
            *information_schema.schemata*) printf '1\n' ;;
            *@@GLOBAL.partial_revokes*) printf '%s\n' "${MYSQL_STUB_PARTIAL_REVOKES:-0}" ;;
            *mysql.role_edges*) printf '%s\n' "${MYSQL_STUB_ROLE_COUNT:-0}" ;;
            *) exit 97 ;;
        esac
        exit 0
    fi
    shift
done
cat >> "$MYSQL_STUB_SQL"
SH
chmod 700 "$work/bin/mysql"
PATH="$work/bin:$PATH"
MYSQL_STUB_OPTIONS=$work/options
MYSQL_STUB_SQL=$work/sql
export PATH MYSQL_STUB_OPTIONS MYSQL_STUB_SQL
export MYSQL_ADMIN_USER=root MYSQL_ADMIN_PASSWORD=stub-only
export MYSQL_HOST=127.0.0.1 MYSQL_PORT=3306 MYSQL_ADMIN_PROTOCOL=TCP
export DB_DATABASE=probe_schema DB_USER=probe_app DB_MIGRATION_USER=probe_migrator
export DB_PASSWORD="probe app's password" DB_MIGRATION_PASSWORD="probe migrator's password"
export MYSQL_STUB_PARTIAL_REVOKES=0 MYSQL_STUB_ROLE_COUNT=0
provision=$tests_dir/../provision-application-users.sh

reject_without_client() {
    label=$1
    diagnostic=$2
    shift 2
    : > "$MYSQL_STUB_OPTIONS"
    if "$@" > "$work/output" 2>&1; then
        echo "FAIL: $label accepted" >&2
        exit 1
    fi
    grep -Fq "$diagnostic" "$work/output" || { echo "FAIL: $label diagnostic" >&2; exit 1; }
    [ ! -s "$MYSQL_STUB_OPTIONS" ] || { echo "FAIL: $label reached client" >&2; exit 1; }
    echo "PASS: $label (no client)"
}
reject_without_client destructive-opt-in PROVISION_TEST_DESTRUCTIVE_OPT_IN_REQUIRED \
    env MYSQL_TEST_ALLOW_DESTRUCTIVE= sh "$tests_dir/provision.sh"
reject_without_client missing-initializer PROVISION_TEST_INPUT_MISSING \
    env MYSQL_TEST_ALLOW_DESTRUCTIVE=1 MYSQL_TEST_INIT_FILE="$work/absent.sql" sh "$tests_dir/provision.sh"
reject_without_client invalid-schema 'DB_DATABASE must start' \
    env DB_DATABASE=invalid-name sh "$provision"
reject_without_client system-schema 'DB_DATABASE must not name a system schema.' \
    env DB_DATABASE=mysql sh "$provision"
reject_without_client runtime-root 'DB_USER must start' env DB_USER=root sh "$provision"
reject_without_client migrator-root 'DB_MIGRATION_USER must start' env DB_MIGRATION_USER=root sh "$provision"
reject_without_client identical-accounts 'must be different accounts' env DB_MIGRATION_USER=probe_app sh "$provision"
reject_without_client invalid-port 'MYSQL_PORT must be a positive integer.' env MYSQL_PORT=invalid sh "$provision"
reject_without_client invalid-protocol 'MYSQL_ADMIN_PROTOCOL must be TCP or socket.' env MYSQL_ADMIN_PROTOCOL=invalid sh "$provision"
for field in DB_PASSWORD DB_MIGRATION_PASSWORD; do
    reject_without_client empty-password "$field must be set" env "$field=" sh "$provision"
    reject_without_client backslash-password "$field must be nonempty printable ASCII" env "$field=invalid\\password" sh "$provision"
    reject_without_client newline-password "$field must be nonempty printable ASCII" env "$field=$(printf 'invalid\npassword')" sh "$provision"
    reject_without_client non-ASCII-password "$field must be nonempty printable ASCII" env "$field=$(printf '\303\251')" sh "$provision"
done
for mode in 0 1; do
    : > "$MYSQL_STUB_SQL"
    : > "$MYSQL_STUB_OPTIONS"
    env MYSQL_STUB_PARTIAL_REVOKES="$mode" sh "$provision" > "$work/output" 2>&1 || {
        echo 'FAIL: permitted ASCII password or SQL generation' >&2
        exit 1
    }
    grep -Fq "'probe app''s password'" "$MYSQL_STUB_SQL"
    grep -Fq "'probe migrator''s password'" "$MYSQL_STUB_SQL"
    for account in probe_app probe_migrator; do
        grep -Fxq "ALTER USER '$account'@'%' DISCARD OLD PASSWORD;" "$MYSQL_STUB_SQL"
    done
    [ "$(grep -c ' DISCARD OLD PASSWORD;' "$MYSQL_STUB_SQL")" = 2 ]
    grep -Fq 'ON `probe_schema`.products' "$MYSQL_STUB_SQL"
    if [ "$mode" = 0 ]; then
        grep -Fq 'ON `probe\_schema`.*' "$MYSQL_STUB_SQL"
    else
        grep -Fq 'ON `probe_schema`.*' "$MYSQL_STUB_SQL"
        if grep -Fq 'ON `probe\_schema`.*' "$MYSQL_STUB_SQL"; then
            echo 'FAIL: partial_revokes=ON grant must be literal' >&2
            exit 1
        fi
    fi
    echo "PASS: permitted ASCII and exact schema grant partial_revokes=$mode (stub only)"
done
: > "$MYSQL_STUB_SQL"
if env MYSQL_STUB_ROLE_COUNT=1 sh "$provision" > "$work/output" 2>&1; then
    echo 'FAIL: role accepted' >&2
    exit 1
fi
grep -Fq 'APPLICATION_ROLE_INHERITANCE_DENIED:' "$work/output"
if grep -Fq 'ALTER USER' "$MYSQL_STUB_SQL"; then
    echo 'FAIL: role rejection changed credentials' >&2
    exit 1
fi
: > "$MYSQL_STUB_OPTIONS"
env MYSQL_ADMIN_PROTOCOL=socket sh "$provision" > "$work/output" 2>&1
grep -Fq -- '--protocol=socket' "$MYSQL_STUB_OPTIONS"
grep -Fxq -- '--host=localhost' "$MYSQL_STUB_OPTIONS"
if grep -Eq -- '^--port=|^--host=127\.0\.0\.1$' "$MYSQL_STUB_OPTIONS"; then
    echo 'FAIL: socket must not receive TCP endpoint options' >&2
    exit 1
fi
: > "$MYSQL_STUB_OPTIONS"
env MYSQL_ADMIN_PROTOCOL=TCP sh "$provision" > "$work/output" 2>&1
grep -Fxq -- '--host=127.0.0.1' "$MYSQL_STUB_OPTIONS"
grep -Fxq -- '--port=3306' "$MYSQL_STUB_OPTIONS"
echo 'PASS: specific role rejection and local socket option (stub only)'
echo 'PASS: db/provisioning/tests/preflight.sh (no database)'
