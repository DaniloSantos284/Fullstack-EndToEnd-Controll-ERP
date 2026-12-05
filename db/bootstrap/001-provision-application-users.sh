#!/bin/sh
# Runs only during first initialization through /docker-entrypoint-initdb.d.
# Account passwords are intentionally never printed.

set -eu
LC_ALL=C
export LC_ALL

: "${MYSQL_ROOT_PASSWORD:?MYSQL_ROOT_PASSWORD must be set}"
: "${MYSQL_DATABASE:?MYSQL_DATABASE must be set}"
: "${DB_USER:=stock_user}"
: "${DB_PASSWORD:?DB_PASSWORD must be set}"
: "${DB_MIGRATION_USER:=stock_migrator}"
: "${DB_MIGRATION_PASSWORD:?DB_MIGRATION_PASSWORD must be set}"

fail() {
    echo "Application-account bootstrap failed: $1" >&2
    exit 1
}

validate_database_name() {
    value=$1

    case "$value" in
        ''|[0-9]*|*[!A-Za-z0-9_\$]*)
            fail 'MYSQL_DATABASE must start with a letter or underscore and contain only letters, digits, underscores, or dollar signs.'
            ;;
        mysql|sys|information_schema|performance_schema)
            fail 'MYSQL_DATABASE must not name a system schema.'
            ;;
    esac

    if [ "${#value}" -gt 64 ]; then
        fail 'MYSQL_DATABASE must be at most 64 characters.'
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

sql_escape_literal() {
    printf '%s' "$1" | sed "s/'/''/g"
}

bootstrap_mysql() {
    MYSQL_PWD=$MYSQL_ROOT_PASSWORD mysql \
        --protocol=socket \
        --user=root \
        "$@"
}

validate_database_name "$MYSQL_DATABASE"
validate_account_name "$DB_USER" DB_USER
validate_account_name "$DB_MIGRATION_USER" DB_MIGRATION_USER
validate_password "$DB_PASSWORD" DB_PASSWORD
validate_password "$DB_MIGRATION_PASSWORD" DB_MIGRATION_PASSWORD

if [ "$DB_USER" = "$DB_MIGRATION_USER" ]; then
    fail 'DB_USER and DB_MIGRATION_USER must be different accounts.'
fi

runtime_password=$(sql_escape_literal "$DB_PASSWORD")
migration_password=$(sql_escape_literal "$DB_MIGRATION_PASSWORD")

# MYSQL_DATABASE is created by the official image before init scripts run.
# Use the socket while its temporary initialization server is running.
bootstrap_mysql <<SQL
CREATE USER IF NOT EXISTS '$DB_USER'@'%';
CREATE USER IF NOT EXISTS '$DB_MIGRATION_USER'@'%';
SQL

if ! role_edge_count=$(bootstrap_mysql \
    --batch \
    --skip-column-names \
    --execute "SELECT COUNT(*) FROM mysql.role_edges WHERE (TO_USER = '$DB_USER' AND TO_HOST = '%') OR (TO_USER = '$DB_MIGRATION_USER' AND TO_HOST = '%');"); then
    fail 'Unable to inspect mysql.role_edges. Resolve the root MySQL access issue before rerunning the bootstrap.'
fi
case "$role_edge_count" in
    0)
        ;;
    *[!0-9]*|'')
        fail 'Unable to interpret mysql.role_edges. Resolve the MySQL role metadata issue before rerunning the bootstrap.'
        ;;
    *)
        fail 'Roles are granted to an application account. Revoke every role from DB_USER and DB_MIGRATION_USER, then rerun the bootstrap.'
        ;;
esac

bootstrap_mysql --database="$MYSQL_DATABASE" <<SQL
ALTER USER '$DB_USER'@'%' IDENTIFIED BY '$runtime_password';
REVOKE ALL PRIVILEGES, GRANT OPTION FROM '$DB_USER'@'%';
GRANT SELECT, INSERT, UPDATE, DELETE ON \`$MYSQL_DATABASE\`.products TO '$DB_USER'@'%';
GRANT SELECT, INSERT, UPDATE, DELETE ON \`$MYSQL_DATABASE\`.stock_movements TO '$DB_USER'@'%';

ALTER USER '$DB_MIGRATION_USER'@'%' IDENTIFIED BY '$migration_password';
REVOKE ALL PRIVILEGES, GRANT OPTION FROM '$DB_MIGRATION_USER'@'%';
GRANT SELECT, INSERT, UPDATE, DELETE, CREATE, ALTER, DROP, INDEX, REFERENCES, CREATE ROUTINE, ALTER ROUTINE, EXECUTE ON \`$MYSQL_DATABASE\`.* TO '$DB_MIGRATION_USER'@'%';
SQL
