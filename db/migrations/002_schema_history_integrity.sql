-- Upgrade the original two-column migration marker table to an auditable,
-- checksummed history.  This file is intentionally non-idempotent: migrate.sh
-- verifies either this final state or the legacy-compatible state before it
-- streams this DDL, and writes the 002 marker only after verification.
ALTER TABLE schema_migrations
    MODIFY COLUMN version VARCHAR(128) NOT NULL,
    ADD COLUMN description VARCHAR(255) NULL AFTER version,
    ADD COLUMN checksum CHAR(64) NULL AFTER description,
    MODIFY COLUMN applied_at TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
    ADD COLUMN execution_ms INT UNSIGNED NULL AFTER applied_at;

-- The old runner already recorded the immutable full migration stem.  Preserve
-- that identity and backfill only the new audit metadata and execution time.
UPDATE schema_migrations
SET description = 'harden inventory',
    checksum = 'fdb74b83bf531be6ad0e49d15a31c39c7a0cf68e41dcbc48aae7ea4677a5e89f',
    execution_ms = 0
WHERE version = '001_harden_inventory';

ALTER TABLE schema_migrations
    MODIFY COLUMN description VARCHAR(255) NOT NULL,
    MODIFY COLUMN checksum CHAR(64) NOT NULL,
    MODIFY COLUMN execution_ms INT UNSIGNED NOT NULL;
