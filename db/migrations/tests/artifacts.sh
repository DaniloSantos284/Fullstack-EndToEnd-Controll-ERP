#!/bin/sh
# Shared fixture builders; all callers supply private destination directories.

copy_migrations() {
    mkdir -p "$2"
    for source_artifact in "$1"/*.sql; do
        cp "$source_artifact" "$2/"
    done
}

prepare_probe_migration() {
    probe_dir=$1
    probe_stem=$2
    probe_table=$3
    printf 'CREATE TABLE %s (id INT NOT NULL PRIMARY KEY) ENGINE=InnoDB;\n' "$probe_table" > "$probe_dir/$probe_stem.sql"
    cat > "$probe_dir/$probe_stem.verify.sql" <<SQL
SELECT CASE WHEN EXISTS (
    SELECT 1 FROM information_schema.tables
    WHERE table_schema = DATABASE() AND table_name = '$probe_table'
) THEN 'verified' ELSE 'not-verified' END;
SQL
    cat > "$probe_dir/$probe_stem.legacy.sql" <<SQL
SELECT CASE WHEN NOT EXISTS (
    SELECT 1 FROM information_schema.tables
    WHERE table_schema = DATABASE() AND table_name = '$probe_table'
) THEN 'legacy-compatible' ELSE 'not-legacy-compatible' END;
SQL
}

discovery_cases='historical-checksum orphan-verify orphan-legacy duplicate-prefix missing-verify missing-legacy prefix-gap'

mutate_discovery_case() {
    mutation_dir=$1
    case "$2" in
        historical-checksum)
            printf '\n-- private test mutation\n' >> "$mutation_dir/001_harden_inventory.sql"
            refusal_diagnostic='Migration 001 checksum differs from its required historical checksum.'
            ;;
        orphan-verify)
            cp "$mutation_dir/003_test_probe.verify.sql" "$mutation_dir/004_orphan.verify.sql"
            refusal_diagnostic='Orphan verifier artifact for migration 004_orphan.'
            ;;
        orphan-legacy)
            cp "$mutation_dir/003_test_probe.legacy.sql" "$mutation_dir/004_orphan.legacy.sql"
            refusal_diagnostic='Orphan legacy-check artifact for migration 004_orphan.'
            ;;
        duplicate-prefix)
            cp "$mutation_dir/003_test_probe.sql" "$mutation_dir/003_duplicate.sql"
            refusal_diagnostic='Duplicate primary migration version 003.'
            ;;
        missing-verify)
            rm "$mutation_dir/003_test_probe.verify.sql"
            refusal_diagnostic='Migration 003_test_probe is missing required companion 003_test_probe.verify.sql.'
            ;;
        missing-legacy)
            rm "$mutation_dir/003_test_probe.legacy.sql"
            refusal_diagnostic='Migration 003_test_probe is missing required companion 003_test_probe.legacy.sql.'
            ;;
        prefix-gap)
            for suffix in sql verify.sql legacy.sql; do
                mv "$mutation_dir/003_test_probe.$suffix" "$mutation_dir/004_test_probe.$suffix"
            done
            refusal_diagnostic='Migration prefixes must be contiguous from 001: expected 003, found 004.'
            ;;
        *) echo "Unknown discovery fixture: $2" >&2; return 1 ;;
    esac
}
