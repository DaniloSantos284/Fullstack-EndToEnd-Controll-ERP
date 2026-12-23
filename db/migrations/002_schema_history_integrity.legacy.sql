-- This is the only state from which it is safe to stream the non-idempotent
-- 002 ALTER TABLE statement.  Any partial upgrade fails closed in migrate.sh.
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
       AND table_name = 'schema_migrations') = 2
    AND EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = DATABASE() AND table_name = 'schema_migrations'
          AND column_name = 'version' AND data_type = 'varchar'
          AND character_maximum_length = 64 AND is_nullable = 'NO'
    )
    AND EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = DATABASE() AND table_name = 'schema_migrations'
          AND column_name = 'applied_at' AND data_type = 'timestamp'
          AND datetime_precision = 3 AND is_nullable = 'NO'
          AND LOWER(column_default) = 'current_timestamp(3)'
    )
    AND (SELECT GROUP_CONCAT(column_name ORDER BY seq_in_index SEPARATOR ',')
         FROM information_schema.statistics
         WHERE table_schema = DATABASE() AND table_name = 'schema_migrations'
           AND index_name = 'PRIMARY') = 'version'
    AND (SELECT COUNT(*) FROM schema_migrations) = 1
    AND EXISTS (
        SELECT 1 FROM schema_migrations
        WHERE version = '001_harden_inventory'
    )
THEN 'legacy-compatible'
ELSE 'not-legacy-compatible'
END AS migration_002_legacy_state;
