#!/bin/sh
# Idempotently creates or rotates the application accounts on an existing DB.
# Required: MYSQL_ADMIN_USER, MYSQL_ADMIN_PASSWORD, DB_DATABASE, DB_PASSWORD,
# and DB_MIGRATION_PASSWORD. The admin must be able to CREATE/ALTER USER,
# REVOKE/GRANT privileges, administer grants on DB_DATABASE, and SELECT from
# mysql.role_edges. The database must already exist. No credential is
# hard-coded or printed. MYSQL_ADMIN_PROTOCOL defaults to TCP; use socket
# only when running inside db with its local administrative account.

set -eu
set +x
LC_ALL=C
export LC_ALL

: "${MYSQL_HOST:=127.0.0.1}"
: "${MYSQL_PORT:=3306}"
: "${MYSQL_ADMIN_PROTOCOL:=TCP}"
: "${MYSQL_ADMIN_USER:?MYSQL_ADMIN_USER must be set}"
: "${MYSQL_ADMIN_PASSWORD:?MYSQL_ADMIN_PASSWORD must be set}"
: "${DB_DATABASE:?DB_DATABASE must be set}"
: "${DB_USER:=stock_user}"
: "${DB_PASSWORD:?DB_PASSWORD must be set}"
: "${DB_MIGRATION_USER:=stock_migrator}"
: "${DB_MIGRATION_PASSWORD:?DB_MIGRATION_PASSWORD must be set}"

fail() {
    echo "Application-account provisioning failed: $1" >&2
    exit 1
}

validate_database_name() {
    value=$1

    case "$value" in
        ''|[0-9]*|*[!A-Za-z0-9_\$]*)
            fail 'DB_DATABASE must start with a letter or underscore and contain only letters, digits, underscores, or dollar signs.'
            ;;
        mysql|sys|information_schema|performance_schema)
            fail 'DB_DATABASE must not name a system schema.'
            ;;
    esac

    if [ "${#value}" -gt 64 ]; then
        fail 'DB_DATABASE must be at most 64 characters.'
    fi
}

validate_account_name() {
    value=$1
    label=$2

    case "$value" in
        ''|[0-9]*|*[!A-Za-z0-9_]*|root)
            fail "$label must start with a letter or underscore, contain only letters, digits, or underscores, and not be root."
            ;;
    esac

    if [ "${#value}" -gt 32 ]; then
        fail "$label must be at most 32 characters."
    fi
}

validate_password() {
    value=$1
    label=$2

    # SQL string literals below safely double apostrophes. Backslashes and
    # non-printable/non-ASCII bytes are rejected so this remains safe under
    # differing server SQL modes without ever printing a password.
    case "$value" in
        ''|*[!\ -~]*|*\\*)
            fail "$label must be nonempty printable ASCII and must not contain a backslash."
            ;;
    esac
}

validate_port() {
    value=$1

    case "$value" in
        ''|0|*[!0-9]*)
            fail 'MYSQL_PORT must be a positive integer.'
            ;;
    esac
}

sql_escape_literal() {
    printf '%s' "$1" | sed "s/'/''/g"
}

admin_mysql() {
    # MySQL 9.7 rejects socket + a non-localhost --host with ERROR 2047.
    # MYSQL_HOST/MYSQL_PORT describe TCP only; socket uses the local endpoint.
    case "$MYSQL_ADMIN_PROTOCOL" in
        TCP) set -- --host="$MYSQL_HOST" --port="$MYSQL_PORT" "$@" ;;
        socket) set -- --host=localhost "$@" ;;
    esac
    MYSQL_PWD=$MYSQL_ADMIN_PASSWORD mysql --no-defaults \
        --protocol="$MYSQL_ADMIN_PROTOCOL" \
        --user="$MYSQL_ADMIN_USER" \
        "$@"
}

validate_database_name "$DB_DATABASE"
validate_account_name "$DB_USER" DB_USER
validate_account_name "$DB_MIGRATION_USER" DB_MIGRATION_USER
validate_password "$DB_PASSWORD" DB_PASSWORD
validate_password "$DB_MIGRATION_PASSWORD" DB_MIGRATION_PASSWORD
validate_port "$MYSQL_PORT"
case "$MYSQL_ADMIN_PROTOCOL" in
    TCP|socket) ;;
    *) fail 'MYSQL_ADMIN_PROTOCOL must be TCP or socket.' ;;
esac

if [ "$DB_USER" = "$DB_MIGRATION_USER" ]; then
    fail 'DB_USER and DB_MIGRATION_USER must be different accounts.'
fi

database_exists=$(admin_mysql \
    --batch \
    --skip-column-names \
    --execute "SELECT 1 FROM information_schema.schemata WHERE schema_name = '$DB_DATABASE' LIMIT 1;")
if [ "$database_exists" != 1 ]; then
    fail 'DB_DATABASE does not exist; create the application database before provisioning accounts.'
fi

# With partial_revokes=OFF, schema-level GRANT interprets underscores as
# wildcards even inside backticks. Table-level grants below are already literal.
# With partial_revokes=ON, backslashes would become part of the literal name.
if ! partial_revokes=$(admin_mysql --batch --skip-column-names \
    --execute 'SELECT @@GLOBAL.partial_revokes;'); then
    fail 'Unable to inspect @@GLOBAL.partial_revokes before granting schema privileges.'
fi
case "$partial_revokes" in
    0) database_grant=$(printf '%s' "$DB_DATABASE" | sed 's/_/\\_/g') ;;
    1) database_grant=$DB_DATABASE ;;
    *) fail 'Unable to interpret @@GLOBAL.partial_revokes before granting schema privileges.' ;;
esac

runtime_password=$(sql_escape_literal "$DB_PASSWORD")
migration_password=$(sql_escape_literal "$DB_MIGRATION_PASSWORD")

admin_mysql <<SQL
CREATE USER IF NOT EXISTS '$DB_USER'@'%';
CREATE USER IF NOT EXISTS '$DB_MIGRATION_USER'@'%';
SQL

if ! role_edge_count=$(admin_mysql \
    --batch \
    --skip-column-names \
    --execute "SELECT COUNT(*) FROM mysql.role_edges WHERE (TO_USER = '$DB_USER' AND TO_HOST = '%') OR (TO_USER = '$DB_MIGRATION_USER' AND TO_HOST = '%');"); then
    fail 'Unable to inspect mysql.role_edges. Use an admin with SELECT access to mysql.role_edges, then rerun provisioning.'
fi
case "$role_edge_count" in
    0)
        ;;
    *[!0-9]*|'')
        fail 'Unable to interpret mysql.role_edges. Resolve the MySQL role metadata issue before rerunning provisioning.'
        ;;
    *)
        fail 'APPLICATION_ROLE_INHERITANCE_DENIED: Revoke every role from DB_USER and DB_MIGRATION_USER, then rerun provisioning.'
        ;;
esac

admin_mysql <<SQL
ALTER USER '$DB_USER'@'%' IDENTIFIED BY '$runtime_password';
ALTER USER '$DB_USER'@'%' DISCARD OLD PASSWORD;
REVOKE ALL PRIVILEGES, GRANT OPTION FROM '$DB_USER'@'%';
GRANT SELECT, INSERT, UPDATE, DELETE ON \`$DB_DATABASE\`.products TO '$DB_USER'@'%';
GRANT SELECT, INSERT, UPDATE, DELETE ON \`$DB_DATABASE\`.stock_movements TO '$DB_USER'@'%';

ALTER USER '$DB_MIGRATION_USER'@'%' IDENTIFIED BY '$migration_password';
ALTER USER '$DB_MIGRATION_USER'@'%' DISCARD OLD PASSWORD;
REVOKE ALL PRIVILEGES, GRANT OPTION FROM '$DB_MIGRATION_USER'@'%';
GRANT SELECT, INSERT, UPDATE, DELETE, CREATE, ALTER, DROP, INDEX, REFERENCES, CREATE ROUTINE, ALTER ROUTINE, EXECUTE ON \`$database_grant\`.* TO '$DB_MIGRATION_USER'@'%';
SQL
