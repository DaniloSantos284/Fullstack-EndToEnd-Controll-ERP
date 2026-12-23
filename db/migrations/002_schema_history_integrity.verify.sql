-- Emit verified only for the final schema-history layout and the backfilled 001
-- record.  migrate.sh separately validates every recorded migration checksum.
SELECT CASE WHEN
    EXISTS (
        SELECT 1 FROM information_schema.tables
        WHERE table_schema = DATABASE() AND table_name = 'schema_migrations'
          AND engine = 'InnoDB' AND table_collation = 'utf8mb4_0900_ai_ci'
    )
    AND
    (SELECT COUNT(*)
     FROM information_schema.columns
     WHERE table_schema = DATABASE()
       AND table_name = 'schema_migrations') = 5
    AND EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = DATABASE() AND table_name = 'schema_migrations'
          AND column_name = 'version' AND data_type = 'varchar'
          AND character_maximum_length = 128 AND is_nullable = 'NO'
    )
    AND EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = DATABASE() AND table_name = 'schema_migrations'
          AND column_name = 'description' AND data_type = 'varchar'
          AND character_maximum_length = 255 AND is_nullable = 'NO'
    )
    AND EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = DATABASE() AND table_name = 'schema_migrations'
          AND column_name = 'checksum' AND data_type = 'char'
          AND character_maximum_length = 64 AND is_nullable = 'NO'
    )
    AND EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = DATABASE() AND table_name = 'schema_migrations'
          AND column_name = 'applied_at' AND data_type = 'timestamp'
          AND datetime_precision = 3 AND is_nullable = 'NO'
          AND LOWER(column_default) = 'current_timestamp(3)'
    )
    AND EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = DATABASE() AND table_name = 'schema_migrations'
          AND column_name = 'execution_ms' AND data_type = 'int'
          AND column_type = 'int unsigned' AND is_nullable = 'NO'
    )
    AND (SELECT GROUP_CONCAT(column_name ORDER BY seq_in_index SEPARATOR ',')
         FROM information_schema.statistics
         WHERE table_schema = DATABASE() AND table_name = 'schema_migrations'
           AND index_name = 'PRIMARY') = 'version'
    AND EXISTS (
        SELECT 1 FROM schema_migrations
        WHERE version = '001_harden_inventory'
          AND description = 'harden inventory'
          AND checksum = 'fdb74b83bf531be6ad0e49d15a31c39c7a0cf68e41dcbc48aae7ea4677a5e89f'
          AND execution_ms = 0
    )
THEN 'verified'
ELSE 'not-verified'
END AS migration_002_verification;
