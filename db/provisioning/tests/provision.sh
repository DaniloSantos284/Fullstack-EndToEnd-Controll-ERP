#!/bin/sh
# Real MySQL only; opt in on a disposable server. Never mutates DB_USER or
# DB_DATABASE: every destructive operation targets exclusively owned probes.
# Exportable evidence contains labels, exit codes and MySQL codes, never SQL,
# credentials, raw client errors, SHOW GRANTS, environment or configuration.
set -eu
set +x
LC_ALL=C
export LC_ALL
umask 077

if [ "${MYSQL_TEST_ALLOW_DESTRUCTIVE:-}" != 1 ]; then
    echo 'PROVISION_TEST_DESTRUCTIVE_OPT_IN_REQUIRED: set MYSQL_TEST_ALLOW_DESTRUCTIVE=1 on a disposable server.' >&2
    exit 1
fi
: "${MYSQL_ADMIN_USER:?MYSQL_ADMIN_USER must be set}"
: "${MYSQL_ADMIN_PASSWORD:?MYSQL_ADMIN_PASSWORD must be set}"
: "${MYSQL_HOST:=127.0.0.1}"
: "${MYSQL_PORT:=3306}"
: "${MYSQL_ADMIN_PROTOCOL:=socket}"
: "${MYSQL_TEST_INIT_FILE:=/init.sql}"
case "$MYSQL_ADMIN_PROTOCOL" in TCP|socket) ;; *) echo 'Invalid admin protocol.' >&2; exit 1 ;; esac
case "$MYSQL_HOST" in *[!A-Za-z0-9_.:-]*|'') echo 'Invalid test host.' >&2; exit 1 ;; esac
case "$MYSQL_PORT" in *[!0-9]*|'') echo 'Invalid test port.' >&2; exit 1 ;; esac
script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
provision_script=$script_dir/../provision-application-users.sh
bootstrap_script=${MYSQL_TEST_BOOTSTRAP_FILE:-/docker-entrypoint-initdb.d/002-provision-application-users.sh}
test -f "$MYSQL_TEST_INIT_FILE" && test -r "$MYSQL_TEST_INIT_FILE" \
    && test -f "$provision_script" && test -r "$provision_script" \
    && test -f "$bootstrap_script" && test -r "$bootstrap_script" || {
    echo 'PROVISION_TEST_INPUT_MISSING: initializer, provisioning and bootstrap scripts must be readable.' >&2
    exit 1
}
work=$(mktemp -d)
: "${MYSQL_TEST_EVIDENCE_DIR:=$work/evidence}"
mkdir -p "$MYSQL_TEST_EVIDENCE_DIR"
report=$MYSQL_TEST_EVIDENCE_DIR/provisioning.log
: > "$report"
raw=$work/private.log
tag=sdep_$(date +%s)_$$
schema=$tag
# Same length and matches the unescaped schema grant's underscores. This must
# remain inaccessible to both probes, not just an unrelated suffix schema.
other=$(printf '%s' "$tag" | tr '_' x)
runtime=${tag}_app
migrator=${tag}_mig
role=${tag}_role
spare=${tag}_spare
# Probe-only, deliberately fictitious. Apostrophes/spaces must survive SQL
# escaping and both password rotations, in fresh client connections.
old_runtime="probe old app's password"
old_migrator="probe old migrator's password"
secondary_runtime="probe secondary app's password"
secondary_migrator="probe secondary migrator's password"
new_runtime="probe new app's password"
new_migrator="probe new migrator's password"
schema_owned=0
other_owned=0
accounts_owned=0
role_owned=0

log() { printf '%s\n' "$*" | tee -a "$report"; }
codes() { grep -Eo 'ERROR [0-9]+ \([A-Z0-9]+\)' "$raw" | sort -u || true; }
fail() { log "FAIL: $1"; exit 1; }
admin() {
    case "$MYSQL_ADMIN_PROTOCOL" in
        TCP) set -- --host="$MYSQL_HOST" --port="$MYSQL_PORT" "$@" ;;
        socket) set -- --host=localhost "$@" ;;
    esac
    MYSQL_PWD=$MYSQL_ADMIN_PASSWORD mysql --no-defaults --protocol="$MYSQL_ADMIN_PROTOCOL" \
        --user="$MYSQL_ADMIN_USER" \
        --batch --skip-column-names "$@"
}
client() {
    account=$1
    password=$2
    shift 2
    MYSQL_PWD=$password mysql --no-defaults --protocol=TCP --host="$MYSQL_HOST" \
        --port="$MYSQL_PORT" --user="$account" --database="$schema" \
        --batch --skip-column-names "$@"
}
ok() {
    label=$1
    shift
    status=0
    "$@" > "$raw" 2>&1 || status=$?
    log "$label exit=$status $(codes)"
    [ "$status" -eq 0 ] || fail "$label"
}
scalar() {
    label=$1
    expected=$2
    shift 2
    ok "$label" "$@"
    [ "$(cat "$raw")" = "$expected" ] || fail "$label unexpected result (values withheld)"
}
denied() {
    label=$1
    expected=$2
    shift 2
    status=0
    "$@" > "$raw" 2>&1 || status=$?
    log "$label exit=$status $(codes)"
    [ "$status" -ne 0 ] || fail "$label unexpectedly allowed"
    grep -Eq "^ERROR ($expected) \(" "$raw" || fail "$label wrong denial code"
}
provision() {
    env MYSQL_ADMIN_PROTOCOL="$MYSQL_ADMIN_PROTOCOL" \
        DB_DATABASE="$schema" DB_USER="$runtime" DB_PASSWORD="$new_runtime" \
        DB_MIGRATION_USER="$migrator" DB_MIGRATION_PASSWORD="$new_migrator" \
        "$@" sh "$provision_script"
}
bootstrap() {
    # Exercise the official entrypoint's source path without changing the test
    # caller's schema, credentials, options, or functions.
    (
        # The provisioning test exports its TCP probe endpoint, but initdb
        # does not: mysql 9.7 rejects a TCP MYSQL_HOST with --protocol=socket.
        unset MYSQL_HOST
        MYSQL_DATABASE=$schema
        DB_USER=$runtime DB_PASSWORD=$new_runtime
        DB_MIGRATION_USER=$migrator DB_MIGRATION_PASSWORD=$new_migrator
        MYSQL_ROOT_PASSWORD=$MYSQL_ADMIN_PASSWORD
        . "$bootstrap_script"
    )
}
prepare_dual_passwords() {
    # A second password survives ordinary ALTER ... IDENTIFIED BY. Prepare
    # both old credentials and prove each authenticates before every path.
    ok 'prepare secondary passwords' provision "DB_PASSWORD=$secondary_runtime" "DB_MIGRATION_PASSWORD=$secondary_migrator"
    for account in "$runtime" "$migrator"; do
        case "$account" in
            "$runtime") primary=$old_runtime; secondary=$secondary_runtime ;;
            *) primary=$old_migrator; secondary=$secondary_migrator ;;
        esac
        escaped=$(printf '%s' "$primary" | sed "s/'/''/g")
        ok 'retain old secondary password' admin --execute "ALTER USER '$account'@'%' IDENTIFIED BY '$escaped' RETAIN CURRENT PASSWORD;"
        scalar 'old primary initially authenticates' "$schema|$account@%" client "$account" "$primary" --execute "SELECT CONCAT(DATABASE(), '|', CURRENT_USER());"
        scalar 'old secondary initially authenticates' "$schema|$account@%" client "$account" "$secondary" --execute "SELECT CONCAT(DATABASE(), '|', CURRENT_USER());"
    done
}
assert_rotated_passwords() {
    for account in "$runtime" "$migrator"; do
        case "$account" in
            "$runtime") password=$new_runtime; old=$old_runtime; secondary=$secondary_runtime ;;
            *) password=$new_migrator; old=$old_migrator; secondary=$secondary_migrator ;;
        esac
        scalar 'new connection effective schema and identity' "$schema|$account@%" client "$account" "$password" --execute "SELECT CONCAT(DATABASE(), '|', CURRENT_USER());"
        denied 'old primary fresh connection rejected' 1045 client "$account" "$old" --execute 'SELECT 1;'
        denied 'old secondary fresh connection rejected' 1045 client "$account" "$secondary" --execute 'SELECT 1;'
    done
}
rejected_input() {
    label=$1
    diagnostic=$2
    shift 2
    status=0
    provision "$@" > "$raw" 2>&1 || status=$?
    log "$label exit=$status"
    [ "$status" -ne 0 ] || fail "$label unexpectedly accepted"
    grep -Fq "$diagnostic" "$raw" || fail "$label wrong diagnostic"
}
cleanup() {
    status=$?
    trap - EXIT HUP INT TERM
    cleanup_status=0
    # Each flag is set only after successful exclusive creation. Do not drop
    # anything if a generated name happened to collide with an existing object.
    if [ "$role_owned" -eq 1 ]; then
        admin --execute "SET DEFAULT ROLE NONE TO '$runtime'@'%', '$migrator'@'%';" > "$raw" 2>&1 || cleanup_status=1
        for account in "$runtime" "$migrator"; do
            # A role is granted to only one account at a time.
            edges=$(admin --execute "SELECT COUNT(*) FROM mysql.role_edges WHERE FROM_USER='$role' AND TO_USER='$account' AND TO_HOST='%';" 2> "$raw") || { cleanup_status=1; edges=0; }
            if [ "$edges" = 1 ]; then
                admin --execute "REVOKE '$role' FROM '$account'@'%';" > "$raw" 2>&1 || cleanup_status=1
            fi
        done
        admin --execute "DROP ROLE '$role';" > "$raw" 2>&1 || cleanup_status=1
    fi
    if [ "$accounts_owned" -eq 1 ]; then
        admin --execute "DROP USER IF EXISTS '$runtime'@'%', '$migrator'@'%', '$spare'@'%';" > "$raw" 2>&1 || cleanup_status=1
    fi
    if [ "$schema_owned" -eq 1 ]; then
        admin --execute "DROP DATABASE \`$schema\`;" > "$raw" 2>&1 || cleanup_status=1
    fi
    if [ "$other_owned" -eq 1 ]; then
        admin --execute "DROP DATABASE \`$other\`;" > "$raw" 2>&1 || cleanup_status=1
    fi
    log "cleanup exit=$cleanup_status; suite exit=$status"
    rm -rf "$work"
    [ "$status" -ne 0 ] || status=$cleanup_status
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' HUP TERM
export MYSQL_HOST MYSQL_PORT MYSQL_ADMIN_USER MYSQL_ADMIN_PASSWORD MYSQL_ADMIN_PROTOCOL

log 'Provisioning isolated suite: sanitized evidence; no credential or SQL values.'
ok 'pinned MySQL server version' admin --execute 'SELECT VERSION();'
case "$(cat "$raw")" in
    9.7.4|9.7.4-*) ;;
    *) fail 'requires the pinned MySQL 9.7.4 server, not MariaDB or another server line' ;;
esac
scalar 'admin target authenticated' "$MYSQL_ADMIN_USER@localhost" admin --execute 'SELECT CURRENT_USER();'
ok 'exclusive application schema' admin --execute "CREATE DATABASE \`$schema\`;"
schema_owned=1
ok 'exclusive foreign schema' admin --execute "CREATE DATABASE \`$other\`;"
other_owned=1
ok 'load real initializer' admin --database="$schema" < "$MYSQL_TEST_INIT_FILE"
ok 'foreign schema sentinel' admin --execute "CREATE TABLE \`$other\`.sentinel (id INT PRIMARY KEY);"
scalar 'account names unused' 0 admin --execute "SELECT COUNT(*) FROM mysql.user WHERE User IN ('$runtime','$migrator','$spare','$role');"
# Atomic CREATE USER without IF NOT EXISTS. A collision never authorizes cleanup.
ok 'exclusive probe accounts' admin --execute "CREATE USER '$runtime'@'%', '$migrator'@'%';"
accounts_owned=1
# Prepare both old credentials, then reintroduce excess grants.
prepare_dual_passwords
for account in "$runtime" "$migrator"; do
    ok 'prepare excess privileges on probe account' admin --execute "GRANT ALL PRIVILEGES ON *.* TO '$account'@'%' WITH GRANT OPTION;"
    case "$account" in "$runtime") password=$old_runtime ;; *) password=$old_migrator ;; esac
    scalar 'old password initially authenticates' "$schema|$account@%" client "$account" "$password" --execute "SELECT CONCAT(DATABASE(), '|', CURRENT_USER());"
done
ok 'provision rotation first pass' provision
assert_rotated_passwords
ok 'provision convergent second pass' provision
assert_rotated_passwords
for account in "$runtime" "$migrator"; do
    scalar 'excess global schema and grant privileges removed' 0 admin --execute "SELECT (SELECT COUNT(*) FROM information_schema.user_privileges WHERE grantee=CONCAT(CHAR(39),'$account',CHAR(39),'@',CHAR(39),'%',CHAR(39)) AND privilege_type <> 'USAGE') + (SELECT COUNT(*) FROM information_schema.schema_privileges WHERE grantee=CONCAT(CHAR(39),'$account',CHAR(39),'@',CHAR(39),'%',CHAR(39)) AND (REPLACE(table_schema,CHAR(92),'') <> '$schema' OR is_grantable='YES'));"
done
scalar 'runtime exact table DML grants' 8 admin --execute "SELECT COUNT(*) FROM information_schema.table_privileges WHERE grantee=CONCAT(CHAR(39),'$runtime',CHAR(39),'@',CHAR(39),'%',CHAR(39)) AND table_schema='$schema' AND table_name IN ('products','stock_movements') AND privilege_type IN ('SELECT','INSERT','UPDATE','DELETE') AND is_grantable='NO';"
scalar 'migrator exact schema grants' 12 admin --execute "SELECT COUNT(*) FROM information_schema.schema_privileges WHERE grantee=CONCAT(CHAR(39),'$migrator',CHAR(39),'@',CHAR(39),'%',CHAR(39)) AND REPLACE(table_schema,CHAR(92),'')='$schema' AND privilege_type IN ('SELECT','INSERT','UPDATE','DELETE','CREATE','ALTER','DROP','INDEX','REFERENCES','CREATE ROUTINE','ALTER ROUTINE','EXECUTE') AND is_grantable='NO';"
scalar 'runtime readiness SELECT 1' 1 client "$runtime" "$new_runtime" --execute 'SELECT 1;'
ok 'runtime stock DML' client "$runtime" "$new_runtime" --execute "
START TRANSACTION;
INSERT INTO products (id,name,quantity,price,category) VALUES ('sde-probe-product','Provision probe',2,1.00,'OTHER');
INSERT INTO stock_movements (id,product_id,type,quantity) VALUES ('sde-probe-movement','sde-probe-product','in',2);
UPDATE products SET quantity=3 WHERE id='sde-probe-product';
UPDATE stock_movements SET quantity=3 WHERE id='sde-probe-movement';
COMMIT;"
scalar 'runtime reads product and movement' '3|3' client "$runtime" "$new_runtime" --execute "SELECT CONCAT(p.quantity,'|',s.quantity) FROM products p JOIN stock_movements s ON s.product_id=p.id WHERE p.id='sde-probe-product';"
ok 'runtime deletes own data' client "$runtime" "$new_runtime" --execute "DELETE FROM stock_movements WHERE id='sde-probe-movement'; DELETE FROM products WHERE id='sde-probe-product';"
denied 'runtime CREATE denied' 1142 client "$runtime" "$new_runtime" --execute 'CREATE TABLE runtime_forbidden (id INT);'
denied 'runtime ALTER denied' 1142 client "$runtime" "$new_runtime" --execute 'ALTER TABLE products ADD forbidden INT;'
denied 'runtime DROP denied' 1142 client "$runtime" "$new_runtime" --execute 'DROP TABLE products;'
denied 'runtime history SELECT denied' 1142 client "$runtime" "$new_runtime" --execute 'SELECT * FROM schema_migrations;'
denied 'runtime history INSERT denied' 1142 client "$runtime" "$new_runtime" --execute "INSERT INTO schema_migrations (version,description,checksum,execution_ms) VALUES ('probe','probe',REPEAT('0',64),0);"
# No applied history UPDATE/DELETE, even as probes: all history is immutable.
scalar 'baseline history unchanged' 2 admin --database="$schema" --execute 'SELECT COUNT(*) FROM schema_migrations;'
ok 'migrator DDL and backfill' client "$migrator" "$new_migrator" --execute 'CREATE TABLE migration_probe (id INT PRIMARY KEY, value INT); INSERT INTO migration_probe VALUES (1,2); ALTER TABLE migration_probe ADD verified INT DEFAULT 0; UPDATE migration_probe SET verified=value+1;'
scalar 'migrator verification' 3 client "$migrator" "$new_migrator" --execute 'SELECT verified FROM migration_probe WHERE id=1;'
ok 'migrator DROP permitted' client "$migrator" "$new_migrator" --execute 'DROP TABLE migration_probe;'
for account in "$runtime" "$migrator"; do
    case "$account" in "$runtime") password=$new_runtime ;; *) password=$new_migrator ;; esac
    denied 'foreign schema SELECT denied' 1142 client "$account" "$password" --execute "SELECT * FROM \`$other\`.sentinel;"
    denied 'foreign schema DDL denied' 1142 client "$account" "$password" --execute "CREATE TABLE \`$other\`.forbidden (id INT);"
    denied 'user administration denied' 1227 client "$account" "$password" --execute "CREATE USER '$spare'@'%';"
    denied 'grant administration denied' 1142 client "$account" "$password" --execute "GRANT SELECT ON \`$schema\`.products TO '$runtime'@'%';"
done
ok 'exclusive role' admin --execute "CREATE ROLE '$role';"
role_owned=1
for account in "$runtime" "$migrator"; do
    ok 'grant default role to probe' admin --execute "GRANT CREATE ON \`$schema\`.* TO '$role'; GRANT '$role' TO '$account'@'%'; SET DEFAULT ROLE '$role' TO '$account'@'%';"
    rejected_input 'role inheritance refused specifically' 'APPLICATION_ROLE_INHERITANCE_DENIED:'
    ok 'clear default and revoke role' admin --execute "SET DEFAULT ROLE NONE TO '$account'@'%'; REVOKE '$role' FROM '$account'@'%';"
    ok 'provision allowed after role removal' provision
done

prepare_dual_passwords
ok 'sourced bootstrap rotation first pass' bootstrap
assert_rotated_passwords
ok 'sourced bootstrap convergent second pass without secondary' bootstrap
assert_rotated_passwords

rejected_input 'invalid schema identifier' 'DB_DATABASE must start' 'DB_DATABASE=invalid-name'
rejected_input 'system schema refused' 'DB_DATABASE must not name a system schema.' 'DB_DATABASE=mysql'
rejected_input 'oversized schema' 'DB_DATABASE must be at most 64' "DB_DATABASE=$(printf '%065d' 0 | tr 0 a)"
rejected_input 'invalid runtime identifier' 'DB_USER must start' 'DB_USER=invalid-name'
rejected_input 'runtime root forbidden' 'DB_USER must start' 'DB_USER=root'
rejected_input 'invalid migrator identifier' 'DB_MIGRATION_USER must start' 'DB_MIGRATION_USER=invalid-name'
rejected_input 'migrator root forbidden' 'DB_MIGRATION_USER must start' 'DB_MIGRATION_USER=root'
rejected_input 'oversized runtime identifier' 'DB_USER must be at most 32' "DB_USER=$(printf '%033d' 0 | tr 0 a)"
rejected_input 'oversized migrator identifier' 'DB_MIGRATION_USER must be at most 32' "DB_MIGRATION_USER=$(printf '%033d' 0 | tr 0 a)"
rejected_input 'identical accounts refused' 'DB_USER and DB_MIGRATION_USER must be different accounts.' "DB_MIGRATION_USER=$runtime"
for field in DB_PASSWORD DB_MIGRATION_PASSWORD; do
    rejected_input 'empty password refused' "$field must be set" "$field="
    rejected_input 'backslash password refused' "$field must be nonempty printable ASCII" "$field=invalid\\password"
    rejected_input 'newline password refused' "$field must be nonempty printable ASCII" "$field=$(printf 'invalid\npassword')"
    rejected_input 'non-ASCII password refused' "$field must be nonempty printable ASCII" "$field=$(printf '\303\251')"
done
rejected_input 'invalid port refused' 'MYSQL_PORT must be a positive integer.' 'MYSQL_PORT=not-a-port'
rejected_input 'invalid admin protocol refused' 'MYSQL_ADMIN_PROTOCOL must be TCP or socket.' 'MYSQL_ADMIN_PROTOCOL=invalid'
log 'PASS: db/provisioning/tests/provision.sh'
