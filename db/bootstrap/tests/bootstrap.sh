#!/bin/sh
# No database required: mysql is always replaced with a private stub.
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
bootstrap=$(CDPATH= cd -- "$script_dir/.." && pwd)/001-provision-application-users.sh
test_dir=$(mktemp -d "${TMPDIR:-/tmp}/bootstrap-test.XXXXXX")
trap 'rm -rf -- "$test_dir"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir "$test_dir/bin"

cat > "$test_dir/bin/mysql" <<'STUB'
#!/bin/sh
set -eu
printf 'call\n' >> "$STUB_CALLS"
case "$*" in
    *@@GLOBAL.partial_revokes*)
        if [ "$STUB_PARTIAL_REVOKES" = query-error ]; then
            echo 'Stub grant mode query failed.' >&2
            exit 1
        fi
        printf '%s\n' "$STUB_PARTIAL_REVOKES"
        ;;
    *mysql.role_edges*)
        if [ "${STUB_ROLE_RESULT:-0}" = query-error ]; then
            echo 'Stub role metadata query failed.' >&2
            exit 1
        fi
        printf '%s\n' "${STUB_ROLE_RESULT:-0}"
        ;;
    *--execute*)
        echo 'Unexpected stub query.' >&2
        exit 1
        ;;
    *)
        cat >> "$STUB_SQL"
        ;;
esac
STUB
chmod +x "$test_dir/bin/mysql"

fail_test() {
    echo "FAIL: $1" >&2
    exit 1
}

# Start each invocation without inherited DB settings or credentials. Every
# password below is a deliberately fictitious fixture, never a real secret.
invoke() {
    env -i PATH="$test_dir/bin:$PATH" \
        MYSQL_ROOT_PASSWORD=stub-root-only MYSQL_DATABASE="$database_name" \
        DB_PASSWORD=stub-runtime-only DB_MIGRATION_PASSWORD=stub-migration-only \
        STUB_CALLS="$test_dir/calls" STUB_SQL="$test_dir/sql" \
        STUB_ROLE_RESULT="$role_result" STUB_PARTIAL_REVOKES="$partial_revokes_result" "$@"
}

reset_stub() {
    : > "$test_dir/calls"
    : > "$test_dir/sql"
}

assert_calls() {
    count=$(wc -l < "$test_dir/calls" | tr -d ' ')
    [ "$count" = "$1" ] || fail_test "Expected $1 stub calls, received $count."
}

assert_secondary_passwords_discarded() {
    for account in stock_user stock_migrator; do
        grep -Fxq "ALTER USER '$account'@'%' DISCARD OLD PASSWORD;" "$test_dir/sql" ||
            fail_test 'Bootstrap must discard both accounts secondary passwords.'
    done
    [ "$(grep -c ' DISCARD OLD PASSWORD;' "$test_dir/sql")" = 2 ] ||
        fail_test 'Unexpected secondary password discard count.'
}

role_result=0
partial_revokes_result=0
database_name=stockdb
reset_stub
invoke sh "$bootstrap" > "$test_dir/output" 2>&1 || fail_test 'Executed bootstrap failed.'
assert_calls 4
assert_secondary_passwords_discarded
grep -Fq 'GRANT SELECT, INSERT, UPDATE, DELETE ON `stockdb`.products TO' "$test_dir/sql" ||
    fail_test 'Missing products table grant.'
grep -Fq 'GRANT SELECT, INSERT, UPDATE, DELETE ON `stockdb`.stock_movements TO' "$test_dir/sql" ||
    fail_test 'Missing stock_movements table grant.'
[ "$(grep -c '^GRANT ' "$test_dir/sql")" = 3 ] || fail_test 'Unexpected grant count.'
if grep -E '^GRANT .* ON `stockdb`\.\* TO .stock_user.' "$test_dir/sql" >/dev/null; then
    fail_test 'Runtime received schema-wide grants.'
fi
echo 'PASS: executed bootstrap uses four stub calls and preserves scoped grants.'

assert_underscore_grants() {
    case "$partial_revokes_result" in
        0) expected_grant_database='stock\_db' ;;
        1) expected_grant_database=stock_db ;;
        *) fail_test 'Unexpected test grant mode.' ;;
    esac
    grep -Fxq "GRANT SELECT, INSERT, UPDATE, DELETE, CREATE, ALTER, DROP, INDEX, REFERENCES, CREATE ROUTINE, ALTER ROUTINE, EXECUTE ON \`$expected_grant_database\`.* TO 'stock_migrator'@'%';" "$test_dir/sql" ||
        fail_test 'Migrator database grant is not literal under the selected mode.'
    grep -Fxq "GRANT SELECT, INSERT, UPDATE, DELETE ON \`stock_db\`.products TO 'stock_user'@'%';" "$test_dir/sql" ||
        fail_test 'Runtime products grant must remain literal.'
    grep -Fxq "GRANT SELECT, INSERT, UPDATE, DELETE ON \`stock_db\`.stock_movements TO 'stock_user'@'%';" "$test_dir/sql" ||
        fail_test 'Runtime stock_movements grant must remain literal.'
    [ "$(grep -c '^GRANT ' "$test_dir/sql")" = 3 ] || fail_test 'Unexpected grant count.'
}

database_name=stock_db
for partial_revokes_result in 0 1; do
    reset_stub
    invoke sh "$bootstrap" > "$test_dir/output" 2>&1 || fail_test 'Underscore-schema bootstrap failed.'
    assert_calls 4
    assert_secondary_passwords_discarded
    assert_underscore_grants
done
echo 'PASS: underscore-schema migrator grants escape only with partial_revokes=0; runtime grants remain literal.'

# This child deliberately has errexit/nounset disabled, as well as colliding
# names. A sourced bootstrap must preserve all caller state even on failure.
cat > "$test_dir/source-probe.sh" <<'PROBE'
set +eu
bootstrap=$1
expected_status=$2
locale_mode=$3
if [ "$locale_mode" = unset ]; then
    unset LC_ALL
else
    LC_ALL=POSIX
    export LC_ALL
fi
fail() { printf 'caller-fail'; }
bootstrap_mysql() { printf 'caller-mysql'; }
validate_database_name() { printf 'caller-database'; }
validate_account_name() { printf 'caller-account'; }
validate_password() { printf 'caller-password'; }
sql_escape_literal() { printf 'caller-escape'; }
value=caller-value
label=caller-label
runtime_password=caller-runtime
migration_password=caller-migration
role_edge_count=caller-role-count
partial_revokes=caller-grant-mode
migration_grant_database=caller-grant-database
before_options=$-
. "$bootstrap"
actual_status=$?
[ "$actual_status" = "$expected_status" ] || exit 11
[ "$-" = "$before_options" ] || exit 12
if [ "$locale_mode" = unset ]; then
    [ "${LC_ALL+x}" != x ] || exit 13
else
    [ "$LC_ALL" = POSIX ] || exit 14
fi
[ "${DB_USER+x}" != x ] && [ "${DB_MIGRATION_USER+x}" != x ] || exit 15
[ "$value" = caller-value ] && [ "$label" = caller-label ] || exit 16
[ "$runtime_password" = caller-runtime ] && [ "$migration_password" = caller-migration ] || exit 17
[ "$role_edge_count" = caller-role-count ] || exit 18
[ "$partial_revokes" = caller-grant-mode ] && [ "$migration_grant_database" = caller-grant-database ] || exit 25
[ "$(fail)" = caller-fail ] && [ "$(bootstrap_mysql)" = caller-mysql ] || exit 19
[ "$(validate_database_name)" = caller-database ] || exit 20
[ "$(validate_account_name)" = caller-account ] || exit 21
[ "$(validate_password)" = caller-password ] || exit 22
[ "$(sql_escape_literal)" = caller-escape ] || exit 23
# This expansion also demonstrates nounset remains disabled.
[ -z "$CALLER_UNSET_VARIABLE" ] || exit 24
exit 0
PROBE

for caller_shell in sh bash; do
    if ! command -v "$caller_shell" >/dev/null 2>&1; then
        echo "SKIP: source isolation under $caller_shell (not installed)."
        continue
    fi
    for partial_revokes_result in 0 1; do
        for locale_mode in unset set; do
            for role_result in 0 1; do
                reset_stub
                expected_status=$role_result
                invoke "$caller_shell" "$test_dir/source-probe.sh" \
                    "$bootstrap" "$expected_status" "$locale_mode" > "$test_dir/output" 2>&1 ||
                    fail_test "Source isolation: $caller_shell, mode=$partial_revokes_result, locale=$locale_mode, roles=$role_result."
                if [ "$role_result" = 0 ]; then
                    assert_calls 4
                    assert_secondary_passwords_discarded
                    assert_underscore_grants
                else
                    assert_calls 3
                    grep -Fq APPLICATION_ROLE_INHERITANCE_DENIED "$test_dir/output" ||
                        fail_test 'Missing stable role refusal diagnostic.'
                    if grep -Eq '^(ALTER|GRANT|REVOKE) ' "$test_dir/sql"; then
                        fail_test 'Role refusal performed credential or privilege changes.'
                    fi
                fi
            done
        done
    done
    echo "PASS: $caller_shell source preserves options, locale, defaults, variables and functions on success/refusal in both grant modes."
done

partial_revokes_result=0
for role_result in query-error invalid; do
    reset_stub
    if invoke sh "$bootstrap" > "$test_dir/output" 2>&1; then
        fail_test 'Invalid role metadata unexpectedly succeeded.'
    fi
    assert_calls 3
    grep -Fq 'mysql.role_edges' "$test_dir/output" || fail_test 'Missing role metadata diagnostic.'
    if grep -Fq APPLICATION_ROLE_INHERITANCE_DENIED "$test_dir/output"; then
        fail_test 'Metadata failure was misclassified as role inheritance.'
    fi
done
echo 'PASS: role metadata errors are not misclassified as inheritance refusal.'
role_result=0
for partial_revokes_result in query-error invalid 2 ''; do
    reset_stub
    if invoke sh "$bootstrap" > "$test_dir/output" 2>&1; then
        fail_test 'Invalid grant mode unexpectedly succeeded.'
    fi
    assert_calls 1
    [ ! -s "$test_dir/sql" ] || fail_test 'Invalid grant mode modified application accounts.'
    grep -Fq '@@GLOBAL.partial_revokes' "$test_dir/output" ||
        fail_test 'Missing grant mode diagnostic.'
    if grep -Fq APPLICATION_ROLE_INHERITANCE_DENIED "$test_dir/output"; then
        fail_test 'Grant mode failure was misclassified as role inheritance.'
    fi
done
echo 'PASS: unavailable or invalid grant modes fail before account changes.'
echo 'PASS: db/bootstrap/tests/bootstrap.sh (stub only; no database connection).'
