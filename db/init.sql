CREATE TABLE IF NOT EXISTS products (
    id VARCHAR(36) PRIMARY KEY,
    name VARCHAR(255) NOT NULL,
    quantity INT NOT NULL DEFAULT 0,
    price DECIMAL(10, 2) NOT NULL,
    category ENUM('FOOD', 'ELECTRONICS', 'CLOTHING', 'CLEANING', 'OFFICE', 'OTHER') NOT NULL,
    image_url VARCHAR(500),
    bar_code VARCHAR(100),
    created_at TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
    updated_at TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3) ON UPDATE CURRENT_TIMESTAMP(3),

    CONSTRAINT chk_products_quantity_nonnegative CHECK (quantity >= 0),
    CONSTRAINT chk_products_price_nonnegative CHECK (price >= 0),
    CONSTRAINT chk_products_name_nonblank CHECK (CHAR_LENGTH(TRIM(name)) > 0)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE IF NOT EXISTS stock_movements (
    id VARCHAR(36) PRIMARY KEY,
    product_id VARCHAR(36) NOT NULL,
    type ENUM('in', 'out') NOT NULL,
    quantity INT NOT NULL,
    created_at TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),

    INDEX idx_stock_movements_product_created_id (product_id, created_at DESC, id DESC),
    CONSTRAINT fk_stock_movements_product
        FOREIGN KEY (product_id)
        REFERENCES products (id)
        ON DELETE CASCADE,
    CONSTRAINT chk_stock_movements_quantity_positive CHECK (quantity > 0)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

CREATE TABLE IF NOT EXISTS schema_migrations (
    version VARCHAR(128) NOT NULL,
    description VARCHAR(255) NOT NULL,
    checksum CHAR(64) NOT NULL,
    applied_at TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
    execution_ms INT UNSIGNED NOT NULL,
    PRIMARY KEY (version)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci;

-- The 002 checksum is calculated from db/migrations/002_schema_history_integrity.sql
-- when that artifact changes, and is the same value enforced by migrate.sh.
-- This initializer is for an empty volume only, so these rows are immutable.
INSERT INTO schema_migrations (version, description, checksum, applied_at, execution_ms)
VALUES
    ('001_harden_inventory', 'harden inventory', 'fdb74b83bf531be6ad0e49d15a31c39c7a0cf68e41dcbc48aae7ea4677a5e89f', CURRENT_TIMESTAMP(3), 0),
    ('002_schema_history_integrity', 'schema history integrity', '38c56418208f41c1db08b306188e2bb22c6aa099280a2d130f86f0ae8a6663c7', CURRENT_TIMESTAMP(3), 0);
