#!/bin/sh

# A deliberately small POSIX-sh migration runner.  Discovery and snapshots are
# completed before the MySQL connection is opened; all database work then uses
# one FIFO-backed mysql client so the advisory lock cannot be lost between DDL
# and history writes.
set -eu

: "${MYSQL_HOST:=db}"
: "${MYSQL_PORT:=3306}"
: "${MYSQL_DATABASE:?MYSQL_DATABASE must be set}"
: "${MYSQL_USER:?MYSQL_USER must be set}"
: "${MYSQL_PASSWORD:?MYSQL_PASSWORD must be set}"
: "${MYSQL_MIGRATION_LOCK_TIMEOUT:=120}"
: "${MYSQL_MIGRATIONS_DIR:=/migrations}"
: "${MYSQL_MIGRATION_TEST_MODE:=}"
: "${MYSQL_MIGRATION_TEST_FAILPOINT:=}"
: "${MYSQL_MIGRATION_TEST_HOLD_LOCK_SECONDS:=0}"

LC_ALL=C
export LC_ALL

die() {
    echo "$*" >&2
    exit 1
}

case "$MYSQL_MIGRATION_LOCK_TIMEOUT" in
    ''|0|*[!0-9]*) die 'MYSQL_MIGRATION_LOCK_TIMEOUT must be a positive integer.' ;;
esac

case "$MYSQL_MIGRATION_TEST_MODE" in
    '')
        if [ -n "$MYSQL_MIGRATION_TEST_FAILPOINT" ] || [ "$MYSQL_MIGRATION_TEST_HOLD_LOCK_SECONDS" != 0 ]; then
            die 'MYSQL_MIGRATION_TEST_* controls require MYSQL_MIGRATION_TEST_MODE=1.'
        fi
        ;;
    1)
        case "$MYSQL_MIGRATION_TEST_FAILPOINT" in
            ''|after_apply_before_marker) ;;
            after_apply_before_marker:*)
                printf '%s\n' "$MYSQL_MIGRATION_TEST_FAILPOINT" | grep -Eq '^after_apply_before_marker:([0-9][0-9][0-9]|[0-9][0-9][0-9]_[a-z]+(_[a-z]+)*)$' \
                    || die "Unsupported MYSQL_MIGRATION_TEST_FAILPOINT: $MYSQL_MIGRATION_TEST_FAILPOINT"
                ;;
            *) die "Unsupported MYSQL_MIGRATION_TEST_FAILPOINT: $MYSQL_MIGRATION_TEST_FAILPOINT" ;;
        esac
        case "$MYSQL_MIGRATION_TEST_HOLD_LOCK_SECONDS" in
            ''|*[!0-9]*) die 'MYSQL_MIGRATION_TEST_HOLD_LOCK_SECONDS must be a non-negative integer.' ;;
        esac
        ;;
    *) die 'MYSQL_MIGRATION_TEST_MODE must be empty or 1.' ;;
esac

command -v sha256sum >/dev/null 2>&1 || die 'sha256sum is required to run migrations.'
[ -d "$MYSQL_MIGRATIONS_DIR" ] || die "Migration directory does not exist: $MYSQL_MIGRATIONS_DIR"

mysql_pid=''
work_dir=''
input_open=no
output_open=no

cleanup() {
    status=$?

    trap - 0
    trap '' 1 2 15

    if [ -n "$mysql_pid" ]; then
        kill "$mysql_pid" 2>/dev/null || :
        wait "$mysql_pid" 2>/dev/null || :
    fi
    if [ "$input_open" = yes ]; then
        exec 3>&-
    fi
    if [ "$output_open" = yes ]; then
        exec 4<&-
    fi
    if [ -n "$work_dir" ]; then
        rm -rf "$work_dir"
    fi
    exit "$status"
}

trap cleanup 0
trap 'exit 129' 1
trap 'exit 130' 2
trap 'exit 143' 15

# mktemp's directory is private on supported POSIX environments; chmod makes
# that intent explicit before migration artifacts are copied into it.
umask 077
work_dir=$(mktemp -d "${TMPDIR:-/tmp}/schema-migrations.XXXXXX")
chmod 700 "$work_dir"
snapshot_dir="$work_dir/snapshot"
mkdir "$snapshot_dir"
manifest="$work_dir/manifest"
: > "$manifest"

is_migration_stem() {
    # Names are intentionally narrow: NNN plus lowercase words joined only by
    # single underscores.  This keeps shell manifests and SQL literals safe.
    printf '%s\n' "$1" | grep -Eq '^[0-9][0-9][0-9]_[a-z]+(_[a-z]+)*$'
}

primary_stems=''
verify_stems=''
legacy_stems=''
found_artifact=no

# Only the migration directory itself is a migration lane.  Fixtures and any
# nested test directories are deliberately ignored.
for candidate in "$MYSQL_MIGRATIONS_DIR"/*.sql; do
    [ -e "$candidate" ] || continue
    found_artifact=yes
    [ -f "$candidate" ] || die "Migration artifact is not a regular file: $candidate"

    artifact_name=${candidate##*/}
    case "$artifact_name" in
        *.verify.sql)
            stem=${artifact_name%.verify.sql}
            is_migration_stem "$stem" || die "Invalid migration verifier filename: $artifact_name"
            case " $verify_stems " in
                *" $stem "*) die "Duplicate verifier for migration $stem." ;;
            esac
            verify_stems="$verify_stems $stem"
            ;;
        *.legacy.sql)
            stem=${artifact_name%.legacy.sql}
            is_migration_stem "$stem" || die "Invalid migration legacy-check filename: $artifact_name"
            case " $legacy_stems " in
                *" $stem "*) die "Duplicate legacy check for migration $stem." ;;
            esac
            legacy_stems="$legacy_stems $stem"
            ;;
        *)
            stem=${artifact_name%.sql}
            is_migration_stem "$stem" || die "Invalid primary migration filename: $artifact_name"
            version=${stem%%_*}
            case " $primary_stems " in
                *" $stem "*) die "Duplicate primary migration artifact: $stem" ;;
            esac
            # A second description for the same numeric prefix is also a
            # duplicate migration, even though it has a different filename.
            for known_stem in $primary_stems; do
                [ "${known_stem%%_*}" != "$version" ] || die "Duplicate primary migration version $version."
            done
            primary_stems="$primary_stems $stem"
            ;;
    esac

    [ "${#stem}" -le 128 ] \
        || die 'Migration identity must fit schema_migrations.version (at most 128 characters).'

    # Artifacts are copied now, before a database connection or advisory lock
    # is touched.  Every later read is from this private snapshot.
    cp "$candidate" "$snapshot_dir/$artifact_name"
    chmod 600 "$snapshot_dir/$artifact_name"
done

[ "$found_artifact" = yes ] || die "No migration artifacts found in $MYSQL_MIGRATIONS_DIR."
[ -n "$primary_stems" ] || die "No primary migration files found in $MYSQL_MIGRATIONS_DIR."

for stem in $verify_stems; do
    case " $primary_stems " in
        *" $stem "*) ;;
        *) die "Orphan verifier artifact for migration $stem." ;;
    esac
done
for stem in $legacy_stems; do
    case " $primary_stems " in
        *" $stem "*) ;;
        *) die "Orphan legacy-check artifact for migration $stem." ;;
    esac
done

expected_number=1
last_identity=''
for stem in $primary_stems; do
    version=${stem%%_*}
    slug=${stem#*_}
    expected_version=$(printf '%03d' "$expected_number")
    [ "$version" = "$expected_version" ] || die "Migration prefixes must be contiguous from 001: expected $expected_version, found $version."
    expected_number=$((expected_number + 1))
    last_identity=$stem

    case " $verify_stems " in
        *" $stem "*) ;;
        *) die "Migration $stem is missing required companion $stem.verify.sql." ;;
    esac
    case " $legacy_stems " in
        *" $stem "*) ;;
        *) die "Migration $stem is missing required companion $stem.legacy.sql." ;;
    esac

    checksum_line=$(sha256sum "$snapshot_dir/$stem.sql")
    checksum=${checksum_line%% *}
    printf '%s\n' "$checksum" | grep -Eq '^[0-9a-f]{64}$' || die "sha256sum returned an invalid checksum for migration $version."

    # 001 is the one historic, non-idempotent migration.  Its bytes are part
    # of the upgrade contract and must never silently acquire a new checksum.
    if [ "$version" = 001 ]; then
        [ "$stem" = 001_harden_inventory ] || die 'Migration 001 must be named 001_harden_inventory.sql.'
        [ "$checksum" = fdb74b83bf531be6ad0e49d15a31c39c7a0cf68e41dcbc48aae7ea4677a5e89f ] \
            || die 'Migration 001 checksum differs from its required historical checksum.'
    fi

    description=$(printf '%s\n' "$slug" | tr '_' ' ')
    printf '%s|%s|%s|%s\n' "$version" "$stem" "$description" "$checksum" >> "$manifest"
done

mysql_read_until() {
    marker=$1
    mysql_result=''
    while IFS= read -r line <&4; do
        if [ "$line" = "$marker" ]; then
            return 0
        fi
        mysql_result=$line
    done
    echo "MySQL session ended before receiving $marker." >&2
    return 1
}

mysql_drain() {
    while IFS= read -r _line <&4; do
        :
    done
}

mysql_send_sql() {
    for statement in "$@"; do
        printf '%s\n' "$statement" >&3
    done
}

mysql_send_file() {
    cat "$1" >&3
    # Always terminate streamed SQL explicitly.  A migration artifact is not
    # required to end in a newline, and its last token must not join our marker.
    printf '\n' >&3
}

mysql_scalar() {
    scalar_marker='__migration_scalar_complete__'
    mysql_send_sql "$1" "SELECT '$scalar_marker';"
    mysql_read_until "$scalar_marker"
    scalar_result=$mysql_result
}

selected_database=''

assert_application_database() {
    [ -n "$selected_database" ] || die 'MySQL session did not report a selected application database.'
    mysql_scalar "SELECT COALESCE(DATABASE(), '');"
    [ "$scalar_result" = "$selected_database" ] \
        || die "MySQL selected database changed from '$selected_database' to '$scalar_result'; refusing to verify or record migrations."
}

verify_migration_state() {
    verification_file=$1
    assert_application_database
    verification_marker='__migration_verification_complete__'
    mysql_send_file "$verification_file"
    mysql_send_sql "SELECT '$verification_marker';"
    mysql_read_until "$verification_marker"
    verification_state=$mysql_result
    assert_application_database
}

verify_legacy_compatible_state() {
    legacy_file=$1
    assert_application_database
    legacy_marker='__migration_legacy_check_complete__'
    mysql_send_file "$legacy_file"
    mysql_send_sql "SELECT '$legacy_marker';"
    mysql_read_until "$legacy_marker"
    legacy_state=$mysql_result
    assert_application_database
}

# 001 performs non-transactional inventory DDL.  Its historical companion
# deliberately permits a few repeatable data repairs, but it does not prove
# that the complete pre-001 table layout is safe to ALTER.  Keep this runner
# side guard read-only and exact enough to reject a drifted legacy schema
# before any 001 primary SQL is sent to MySQL.
verify_001_exact_legacy_shape() {
    assert_application_database
    mysql_scalar "SELECT CASE WHEN
        (SELECT COUNT(*) FROM information_schema.tables
         WHERE table_schema = DATABASE()
           AND table_name IN ('products', 'stock_movements')
           AND table_type = 'BASE TABLE' AND engine = 'InnoDB') = 2
        AND (SELECT COUNT(*) FROM information_schema.columns
             WHERE table_schema = DATABASE() AND table_name = 'products') = 9
        AND (SELECT COUNT(*) FROM information_schema.columns
             WHERE table_schema = DATABASE() AND table_name = 'stock_movements') = 5
        AND EXISTS (SELECT 1 FROM information_schema.columns
                    WHERE table_schema = DATABASE() AND table_name = 'products'
                      AND column_name = 'id' AND data_type = 'varchar'
                      AND character_maximum_length = 36 AND is_nullable = 'NO'
                      AND column_default IS NULL)
        AND EXISTS (SELECT 1 FROM information_schema.columns
                    WHERE table_schema = DATABASE() AND table_name = 'products'
                      AND column_name = 'name' AND data_type = 'varchar'
                      AND character_maximum_length = 255 AND is_nullable = 'NO'
                      AND column_default IS NULL)
        AND EXISTS (SELECT 1 FROM information_schema.columns
                    WHERE table_schema = DATABASE() AND table_name = 'products'
                      AND column_name = 'quantity' AND data_type = 'int'
                      AND is_nullable = 'NO' AND column_default IS NULL)
        AND EXISTS (SELECT 1 FROM information_schema.columns
                    WHERE table_schema = DATABASE() AND table_name = 'products'
                      AND column_name = 'price' AND data_type = 'decimal'
                      AND numeric_precision = 10 AND numeric_scale = 2
                      AND is_nullable = 'NO' AND column_default IS NULL)
        AND EXISTS (SELECT 1 FROM information_schema.columns
                    WHERE table_schema = DATABASE() AND table_name = 'products'
                      AND column_name = 'category' AND data_type = 'varchar'
                      AND character_maximum_length = 50 AND is_nullable = 'NO'
                      AND column_default IS NULL)
        AND EXISTS (SELECT 1 FROM information_schema.columns
                    WHERE table_schema = DATABASE() AND table_name = 'products'
                      AND column_name = 'image_url' AND data_type = 'varchar'
                      AND character_maximum_length = 500 AND is_nullable = 'YES'
                      AND column_default IS NULL)
        AND EXISTS (SELECT 1 FROM information_schema.columns
                    WHERE table_schema = DATABASE() AND table_name = 'products'
                      AND column_name = 'bar_code' AND data_type = 'varchar'
                      AND character_maximum_length = 100 AND is_nullable = 'YES'
                      AND column_default IS NULL)
        -- The original fixture's TIMESTAMP DEFAULT declarations omit NOT NULL.
        -- On the pinned server all three are nullable; 001 repairs NULL data.
        -- Other timestamp layouts are not this supported legacy schema.
        AND EXISTS (SELECT 1 FROM information_schema.columns
                    WHERE table_schema = DATABASE() AND table_name = 'products'
                      AND column_name = 'created_at' AND data_type = 'timestamp'
                      AND datetime_precision = 0 AND is_nullable = 'YES'
                      AND REPLACE(LOWER(column_default), '()', '') = 'current_timestamp'
                      AND LOCATE('on update', LOWER(extra)) = 0)
        AND EXISTS (SELECT 1 FROM information_schema.columns
                    WHERE table_schema = DATABASE() AND table_name = 'products'
                      AND column_name = 'updated_at' AND data_type = 'timestamp'
                      AND datetime_precision = 0 AND is_nullable = 'YES'
                      AND REPLACE(LOWER(column_default), '()', '') = 'current_timestamp'
                      AND LOCATE('on update current_timestamp', LOWER(extra)) > 0)
        AND EXISTS (SELECT 1 FROM information_schema.columns
                    WHERE table_schema = DATABASE() AND table_name = 'stock_movements'
                      AND column_name = 'id' AND data_type = 'varchar'
                      AND character_maximum_length = 36 AND is_nullable = 'NO'
                      AND column_default IS NULL)
        AND EXISTS (SELECT 1 FROM information_schema.columns
                    WHERE table_schema = DATABASE() AND table_name = 'stock_movements'
                      AND column_name = 'product_id' AND data_type = 'varchar'
                      AND character_maximum_length = 36 AND is_nullable = 'NO'
                      AND column_default IS NULL)
        AND EXISTS (SELECT 1 FROM information_schema.columns
                    WHERE table_schema = DATABASE() AND table_name = 'stock_movements'
                      AND column_name = 'type'
                      AND column_type = 'enum(''in'',''out'')' AND is_nullable = 'NO'
                      AND column_default IS NULL)
        AND EXISTS (SELECT 1 FROM information_schema.columns
                    WHERE table_schema = DATABASE() AND table_name = 'stock_movements'
                      AND column_name = 'quantity' AND data_type = 'int'
                      AND is_nullable = 'NO' AND column_default IS NULL)
        AND EXISTS (SELECT 1 FROM information_schema.columns
                    WHERE table_schema = DATABASE() AND table_name = 'stock_movements'
                      AND column_name = 'created_at' AND data_type = 'timestamp'
                      AND datetime_precision = 0 AND is_nullable = 'YES'
                      AND REPLACE(LOWER(column_default), '()', '') = 'current_timestamp'
                      AND LOCATE('on update', LOWER(extra)) = 0)
        AND (SELECT COUNT(DISTINCT index_name) FROM information_schema.statistics
             WHERE table_schema = DATABASE() AND table_name = 'products') = 1
        AND (SELECT COUNT(DISTINCT index_name) FROM information_schema.statistics
             WHERE table_schema = DATABASE() AND table_name = 'stock_movements') = 2
        AND (SELECT GROUP_CONCAT(column_name ORDER BY seq_in_index SEPARATOR ',')
             FROM information_schema.statistics
             WHERE table_schema = DATABASE() AND table_name = 'products'
               AND index_name = 'PRIMARY') = 'id'
        AND (SELECT GROUP_CONCAT(column_name ORDER BY seq_in_index SEPARATOR ',')
             FROM information_schema.statistics
             WHERE table_schema = DATABASE() AND table_name = 'stock_movements'
               AND index_name = 'PRIMARY') = 'id'
        AND (SELECT GROUP_CONCAT(CONCAT(column_name, ':', collation)
                                 ORDER BY seq_in_index SEPARATOR ',')
             FROM information_schema.statistics
             WHERE table_schema = DATABASE() AND table_name = 'stock_movements'
               AND index_name = 'idx_stock_movements_product_id') = 'product_id:A'
        AND (SELECT COUNT(*) FROM information_schema.referential_constraints
             WHERE constraint_schema = DATABASE()
               AND table_name IN ('products', 'stock_movements')) = 1
        AND EXISTS (
            SELECT 1
            FROM information_schema.referential_constraints AS rc
            JOIN information_schema.key_column_usage AS kcu
              ON kcu.constraint_schema = rc.constraint_schema
             AND kcu.table_name = rc.table_name
             AND kcu.constraint_name = rc.constraint_name
            WHERE rc.constraint_schema = DATABASE()
              AND rc.table_name = 'stock_movements'
              AND rc.constraint_name = 'fk_stock_movements_product'
              -- InnoDB treats omitted NO ACTION and explicit RESTRICT alike.
              AND rc.delete_rule = 'CASCADE' AND rc.update_rule IN ('NO ACTION', 'RESTRICT')
              AND kcu.column_name = 'product_id'
              AND kcu.referenced_table_name = 'products'
              AND kcu.referenced_column_name = 'id'
        )
        AND (SELECT COUNT(*) FROM information_schema.key_column_usage
             WHERE constraint_schema = DATABASE()
               AND referenced_table_name IN ('products', 'stock_movements')) = 1
        AND (SELECT COUNT(*) FROM information_schema.table_constraints
             WHERE constraint_schema = DATABASE()
               AND table_name IN ('products', 'stock_movements')
               AND constraint_type = 'CHECK') = 0
    THEN 'legacy-shape-compatible'
    ELSE 'not-legacy-shape-compatible'
    END;"
    legacy_shape_state=$scalar_result
    assert_application_database
}

test_hold_lock_if_requested() {
    if [ "$MYSQL_MIGRATION_TEST_MODE" = 1 ] && [ "$MYSQL_MIGRATION_TEST_HOLD_LOCK_SECONDS" -gt 0 ]; then
        echo "Test-only: holding migration lock for ${MYSQL_MIGRATION_TEST_HOLD_LOCK_SECONDS}s."
        sleep "$MYSQL_MIGRATION_TEST_HOLD_LOCK_SECONDS"
    fi
}

test_fail_if_requested() {
    applying_version=$1
    if [ "$MYSQL_MIGRATION_TEST_MODE" = 1 ]; then
        case "$MYSQL_MIGRATION_TEST_FAILPOINT" in
            after_apply_before_marker|after_apply_before_marker:"$applying_version"|after_apply_before_marker:"$migration_identity")
                echo "Test-only failpoint after_apply_before_marker triggered for migration $applying_version." >&2
                exit 86
                ;;
        esac
    fi
}

metadata_for_version() {
    wanted_version=$1
    migration_version=''
    migration_identity=''
    migration_description=''
    migration_checksum=''
    while IFS='|' read -r listed_version listed_identity listed_description listed_checksum; do
        if [ "$listed_version" = "$wanted_version" ]; then
            migration_version=$listed_version
            migration_identity=$listed_identity
            migration_description=$listed_description
            migration_checksum=$listed_checksum
            break
        fi
    done < "$manifest"
    [ -n "$migration_version" ] || die "Migration $wanted_version was not found in the discovery manifest."
    migration_file="$snapshot_dir/$migration_identity.sql"
    verification_file="$snapshot_dir/$migration_identity.verify.sql"
    legacy_file="$snapshot_dir/$migration_identity.legacy.sql"
}

history_shape() {
    assert_application_database
    mysql_scalar "SELECT CASE
        WHEN NOT EXISTS (
            SELECT 1 FROM information_schema.tables
            WHERE table_schema = DATABASE() AND table_name = 'schema_migrations'
        ) THEN 'absent'
        WHEN (SELECT COUNT(*) FROM information_schema.columns
              WHERE table_schema = DATABASE() AND table_name = 'schema_migrations') = 2
             AND EXISTS (SELECT 1 FROM information_schema.tables
                         WHERE table_schema = DATABASE() AND table_name = 'schema_migrations'
                           AND engine = 'InnoDB' AND table_collation = 'utf8mb4_0900_ai_ci')
             AND EXISTS (SELECT 1 FROM information_schema.columns
                         WHERE table_schema = DATABASE() AND table_name = 'schema_migrations'
                           AND column_name = 'version' AND data_type = 'varchar'
                           AND character_maximum_length = 64 AND is_nullable = 'NO')
             AND EXISTS (SELECT 1 FROM information_schema.columns
                          WHERE table_schema = DATABASE() AND table_name = 'schema_migrations'
                           AND column_name = 'applied_at' AND data_type = 'timestamp'
                            AND datetime_precision = 3 AND is_nullable = 'NO'
                            AND LOWER(column_default) = 'current_timestamp(3)')
             AND (SELECT GROUP_CONCAT(column_name ORDER BY seq_in_index SEPARATOR ',')
                  FROM information_schema.statistics
                  WHERE table_schema = DATABASE() AND table_name = 'schema_migrations'
                    AND index_name = 'PRIMARY') = 'version'
        THEN 'legacy'
        WHEN (SELECT COUNT(*) FROM information_schema.columns
              WHERE table_schema = DATABASE() AND table_name = 'schema_migrations') = 5
             AND EXISTS (SELECT 1 FROM information_schema.tables
                         WHERE table_schema = DATABASE() AND table_name = 'schema_migrations'
                           AND engine = 'InnoDB' AND table_collation = 'utf8mb4_0900_ai_ci')
             AND EXISTS (SELECT 1 FROM information_schema.columns
                         WHERE table_schema = DATABASE() AND table_name = 'schema_migrations'
                           AND column_name = 'version' AND data_type = 'varchar'
                           AND character_maximum_length = 128 AND is_nullable = 'NO')
             AND EXISTS (SELECT 1 FROM information_schema.columns
                         WHERE table_schema = DATABASE() AND table_name = 'schema_migrations'
                           AND column_name = 'description' AND data_type = 'varchar'
                           AND character_maximum_length = 255 AND is_nullable = 'NO')
             AND EXISTS (SELECT 1 FROM information_schema.columns
                         WHERE table_schema = DATABASE() AND table_name = 'schema_migrations'
                           AND column_name = 'checksum' AND data_type = 'char'
                           AND character_maximum_length = 64 AND is_nullable = 'NO')
             AND EXISTS (SELECT 1 FROM information_schema.columns
                          WHERE table_schema = DATABASE() AND table_name = 'schema_migrations'
                           AND column_name = 'applied_at' AND data_type = 'timestamp'
                            AND datetime_precision = 3 AND is_nullable = 'NO'
                            AND LOWER(column_default) = 'current_timestamp(3)')
             AND EXISTS (SELECT 1 FROM information_schema.columns
                         WHERE table_schema = DATABASE() AND table_name = 'schema_migrations'
                           AND column_name = 'execution_ms' AND data_type = 'int'
                           AND column_type = 'int unsigned' AND is_nullable = 'NO')
             AND (SELECT GROUP_CONCAT(column_name ORDER BY seq_in_index SEPARATOR ',')
                  FROM information_schema.statistics
                  WHERE table_schema = DATABASE() AND table_name = 'schema_migrations'
                    AND index_name = 'PRIMARY') = 'version'
        THEN 'final'
        ELSE 'invalid'
    END;"
    current_history_shape=$scalar_result
}

create_legacy_history() {
    bootstrap_marker='__migration_history_bootstrap_complete__'
    mysql_send_sql \
        "CREATE TABLE schema_migrations (version VARCHAR(64) NOT NULL, applied_at TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3), PRIMARY KEY (version)) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;" \
        "SELECT '$bootstrap_marker';"
    mysql_read_until "$bootstrap_marker"
    history_shape
    [ "$current_history_shape" = legacy ] || die 'Bootstrap did not create the expected legacy schema_migrations table.'
}

validate_legacy_history() {
    assert_application_database
    mysql_scalar "SELECT COUNT(*) FROM schema_migrations;"
    case "$scalar_result" in
        0) ;;
        1)
            mysql_scalar "SELECT COALESCE(MAX(version), '') FROM schema_migrations;"
            [ "$scalar_result" = 001_harden_inventory ] \
                || die "Unexpected legacy schema_migrations version '$scalar_result'; expected 001_harden_inventory."
            ;;
        *) die "Legacy schema_migrations has $scalar_result records; it can contain only 001_harden_inventory before the 002 bridge." ;;
    esac
}

validate_final_history() {
    assert_application_database
    known_versions_sql=''
    while IFS='|' read -r _listed_prefix listed_identity _listed_description _listed_checksum; do
        if [ -n "$known_versions_sql" ]; then
            known_versions_sql="$known_versions_sql,"
        fi
        known_versions_sql="$known_versions_sql'$listed_identity'"
    done < "$manifest"

    mysql_scalar "SELECT COALESCE(MIN(version), '') FROM schema_migrations WHERE version NOT IN ($known_versions_sql);"
    unknown_version=$scalar_result
    if [ -n "$unknown_version" ]; then
        mysql_scalar "SELECT COALESCE(MIN(version), '') FROM schema_migrations WHERE version NOT IN ($known_versions_sql) AND version > '$last_identity';"
        if [ -n "$scalar_result" ]; then
            die "Unknown newer migration version $scalar_result is recorded in schema_migrations."
        fi
        die "Unknown migration version $unknown_version is recorded in schema_migrations."
    fi

    pending_version=''
    while IFS='|' read -r _listed_prefix listed_identity listed_description listed_checksum; do
        mysql_scalar "SELECT CONCAT(COUNT(*), '|', COALESCE(MAX(description), ''), '|', COALESCE(MAX(checksum), '')) FROM schema_migrations WHERE version = '$listed_identity';"
        history_row=$scalar_result
        old_ifs=$IFS
        IFS='|'
        set -- $history_row
        IFS=$old_ifs
        history_count=${1:-}
        history_description=${2:-}
        history_checksum=${3:-}

        case "$history_count" in
            0)
                if [ -z "$pending_version" ]; then
                    pending_version=$listed_identity
                fi
                ;;
            1)
                [ -z "$pending_version" ] \
                    || die "History gap: migration $pending_version is missing before recorded migration $listed_identity."
                [ "$history_description" = "$listed_description" ] \
                    || die "Migration $listed_identity description differs from discovered migration history."
                [ "$history_checksum" = "$listed_checksum" ] \
                    || die "Migration $listed_identity checksum differs from its discovered SHA-256."
                ;;
            *) die "Migration $listed_identity has $history_count history records; expected exactly one." ;;
        esac
    done < "$manifest"
}

record_migration_legacy() {
    assert_application_database
    record_marker='__migration_record_complete__'
    mysql_send_sql \
        "INSERT INTO schema_migrations (version) VALUES ('001_harden_inventory');" \
        "SELECT version FROM schema_migrations WHERE version = '001_harden_inventory' LIMIT 1;" \
        "SELECT '$record_marker';"
    mysql_read_until "$record_marker"
    [ "$mysql_result" = 001_harden_inventory ] || die 'Migration 001_harden_inventory marker was not recorded.'
}

record_migration_final() {
    recording_identity=$1
    recording_description=$2
    recording_checksum=$3
    recording_duration=$4
    assert_application_database
    record_marker='__migration_record_complete__'
    mysql_send_sql \
        "INSERT INTO schema_migrations (version, description, checksum, applied_at, execution_ms) VALUES ('$recording_identity', '$recording_description', '$recording_checksum', CURRENT_TIMESTAMP(3), $recording_duration);" \
        "SELECT version FROM schema_migrations WHERE version = '$recording_identity' LIMIT 1;" \
        "SELECT '$record_marker';"
    mysql_read_until "$record_marker"
    [ "$mysql_result" = "$recording_identity" ] || die "Migration $recording_identity history record was not written."
}

apply_migration() {
    apply_version=$1
    was_recorded=$2
    record_layout=$3

    # The immutable 002 final verifier references columns absent from legacy
    # history. MySQL resolves those names before evaluating its CASE guard.
    # Only this explicit bridge adapter may defer the first final verification;
    # its legacy companion and mandatory post-DDL verification still run.
    if [ "$apply_version" = 002 ] && [ "$migration_identity" = 002_schema_history_integrity ]; then
        history_shape
        case "$current_history_shape" in
            legacy) verification_state=not-verified ;;
            final) verify_migration_state "$verification_file" ;;
            *) die 'Migration 002_schema_history_integrity requires the supported legacy or final history layout; refusing to continue.' ;;
        esac
    else
        verify_migration_state "$verification_file"
    fi
    if [ "$was_recorded" = yes ]; then
        if [ "$verification_state" != verified ]; then
            if [ "$apply_version" = 001 ]; then
                die 'Migration 001_harden_inventory is recorded but its schema/data invariants do not hold; refusing to continue.'
            fi
            die "Migration $migration_identity is recorded but its verification state is '$verification_state'; refusing to continue."
        fi
        if [ "$apply_version" = 001 ]; then
            echo 'Migration 001_harden_inventory is already recorded and verified; skipping.'
        else
            echo "Migration $migration_identity is already recorded and verified; skipping."
        fi
        return
    fi

    if [ "$verification_state" = verified ]; then
        apply_duration=0
        if [ "$apply_version" = 001 ]; then
            echo 'Migration 001_harden_inventory was already applied without a marker; verified and recording recovery marker.'
        else
            echo "Migration $migration_identity was already applied without a marker; verified and recording recovery marker."
        fi
    else
        verify_legacy_compatible_state "$legacy_file"
        if [ "$legacy_state" != legacy-compatible ]; then
            if [ "$apply_version" = 001 ]; then
                die 'Migration 001_harden_inventory is neither verified nor legacy-compatible; it may be partially applied. Restore or repair it manually before retrying.'
            fi
            die "Migration $migration_identity is neither verified nor legacy-compatible; it may be partially applied. Restore or repair it manually before retrying."
        fi

        if [ "$apply_version" = 001 ]; then
            verify_001_exact_legacy_shape
            [ "$legacy_shape_state" = legacy-shape-compatible ] \
                || die 'Migration 001_harden_inventory is legacy-compatible but its complete legacy table shape is unsupported; refusing to stream 001 primary SQL.'
        fi

        if [ "$apply_version" = 001 ]; then
            echo 'Applying migration 001_harden_inventory.'
        else
            echo "Applying migration $migration_identity."
        fi
        apply_marker='__migration_apply_complete__'
        mysql_send_sql 'SET @migration_started_at = NOW(3);'
        mysql_send_file "$migration_file"
        mysql_send_sql \
            'SELECT TIMESTAMPDIFF(MICROSECOND, @migration_started_at, NOW(3)) DIV 1000;' \
            "SELECT '$apply_marker';"
        mysql_read_until "$apply_marker"
        apply_duration=$mysql_result
        case "$apply_duration" in
            ''|*[!0-9]*) die "MySQL did not return a valid execution duration for migration $migration_identity." ;;
        esac

        verify_migration_state "$verification_file"
        if [ "$verification_state" != verified ]; then
            if [ "$apply_version" = 001 ]; then
                die 'Migration 001_harden_inventory completed without satisfying its schema/data invariants; refusing to record it.'
            fi
            die "Migration $migration_identity completed without satisfying its verification invariants; refusing to record it."
        fi
        test_fail_if_requested "$apply_version"
    fi

    if [ "$record_layout" = legacy ]; then
        record_migration_legacy
    else
        record_migration_final "$migration_identity" "$migration_description" "$migration_checksum" "$apply_duration"
    fi
    if [ "$apply_version" = 001 ]; then
        echo 'Migration 001_harden_inventory applied and recorded.'
    else
        echo "Migration $migration_identity applied and recorded."
    fi
}

release_lock_and_close_session() {
    release_marker='__migration_lock_released__'
    mysql_send_sql \
        "SELECT RELEASE_LOCK(@migration_lock_name);" \
        "SELECT '$release_marker';"
    mysql_read_until "$release_marker"
    [ "$mysql_result" = 1 ] || die 'Migration lock was not owned by the active MySQL session.'

    exec 3>&-
    input_open=no
    mysql_drain
    wait "$mysql_pid"
    mysql_pid=''
    exec 4<&-
    output_open=no
}

export MYSQL_PWD="$MYSQL_PASSWORD"
input_fifo="$work_dir/input"
output_fifo="$work_dir/output"
mkfifo "$input_fifo" "$output_fifo"

mysql \
    --protocol=TCP \
    --host="$MYSQL_HOST" \
    --port="$MYSQL_PORT" \
    --user="$MYSQL_USER" \
    --database="$MYSQL_DATABASE" \
    --batch \
    --skip-column-names \
    --unbuffered \
    < "$input_fifo" > "$output_fifo" &
mysql_pid=$!

exec 3> "$input_fifo"
input_open=yes
exec 4< "$output_fifo"
output_open=yes

lock_marker='__migration_lock_acquired__'
mysql_send_sql \
    "SET @migration_lock_name = SHA2(CONCAT('schema_migrations:', DATABASE()), 256);" \
    "SELECT GET_LOCK(@migration_lock_name, $MYSQL_MIGRATION_LOCK_TIMEOUT);" \
    "SELECT '$lock_marker';"
mysql_read_until "$lock_marker"
[ "$mysql_result" = 1 ] || die "Could not acquire the inventory migration lock within ${MYSQL_MIGRATION_LOCK_TIMEOUT}s."

echo 'Acquired inventory migration lock.'
mysql_scalar "SELECT COALESCE(DATABASE(), '');"
selected_database=$scalar_result
[ -n "$selected_database" ] || die 'MySQL session did not select the requested application database.'
test_hold_lock_if_requested

history_shape
case "$current_history_shape" in
    absent)
        # An absent history table is the one bootstrap state.  Its creation is
        # validated immediately; no user migration DDL has run yet.
        create_legacy_history
        validate_legacy_history
        metadata_for_version 001
        apply_migration 001 no legacy
        metadata_for_version 002
        apply_migration 002 no final
        history_shape
        [ "$current_history_shape" = final ] || die 'Migration 002 did not produce the final schema_migrations layout.'
        validate_final_history
        ;;
    legacy)
        validate_legacy_history
        metadata_for_version 001
        assert_application_database
        mysql_scalar "SELECT COUNT(*) FROM schema_migrations WHERE version = '001_harden_inventory';"
        case "$scalar_result" in
            0) migration_is_recorded=no ;;
            1) migration_is_recorded=yes ;;
            *) die 'Migration 001_harden_inventory has duplicate legacy history records.' ;;
        esac
        apply_migration 001 "$migration_is_recorded" legacy
        metadata_for_version 002
        apply_migration 002 no final
        history_shape
        [ "$current_history_shape" = final ] || die 'Migration 002 did not produce the final schema_migrations layout.'
        validate_final_history
        ;;
    final)
        # This validates all recorded history before any pending migration DDL.
        validate_final_history
        ;;
    *) die 'schema_migrations has neither the supported legacy layout nor the final checksummed layout.' ;;
esac

# A final history's 001 marker still carries the original strong schema/data
# promise.  Check it before executing any later pending DDL.
assert_application_database
mysql_scalar "SELECT COUNT(*) FROM schema_migrations WHERE version = '001_harden_inventory';"
if [ "$scalar_result" = 1 ]; then
    metadata_for_version 001
    verify_migration_state "$verification_file"
    [ "$verification_state" = verified ] \
        || die 'Migration 001_harden_inventory is recorded but its schema/data invariants do not hold; refusing to continue.'
fi

# validate_final_history leaves pending_version at the first unrecorded entry.
# Re-read each row so a rerun and an extended lane use the same generic path.
while IFS='|' read -r listed_version listed_identity _listed_description _listed_checksum; do
    assert_application_database
    mysql_scalar "SELECT COUNT(*) FROM schema_migrations WHERE version = '$listed_identity';"
    case "$scalar_result" in
        0)
            metadata_for_version "$listed_version"
            apply_migration "$listed_version" no final
            ;;
        1) ;;
        *) die "Migration $listed_identity has duplicate history records." ;;
    esac
done < "$manifest"

release_lock_and_close_session
echo 'Schema migration history is current.'
