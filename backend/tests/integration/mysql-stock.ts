import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { createConnection, type RowDataPacket } from "mysql2/promise";
import { AddStockEntryUseCase } from "../../src/application/use-cases/AddStockEntryUseCase";
import { AddStockExitUseCase } from "../../src/application/use-cases/AddStockExitUseCase";
import { env } from "../../src/config/env";
import { Product } from "../../src/domain/entities/Product";
import { StockMovement } from "../../src/domain/entities/StockMovement";
import { ProductCategory } from "../../src/domain/enums/ProductCategory";
import { StockMovementType } from "../../src/domain/enums/StockMovementType";
import { db } from "../../src/infra/db/mysql/connection";
import { MySqlProductRepository } from "../../src/infra/db/mysql/repositories/MySqlProductRepository";
import { MySqlStockMovementRepository } from "../../src/infra/db/mysql/repositories/MySqlStockMovementRepository";

type QuantityRow = RowDataPacket & { quantity: number };
type CountRow = RowDataPacket & { total: number };
type SqlModeRow = RowDataPacket & { sql_mode: string };
type ProductNameRow = RowDataPacket & { id: string; name: string };

async function verifyPreparedValuesWithNoBackslashEscapes(productName: string): Promise<void> {
  // Never change a pooled session: this connection is closed even if an assertion fails.
  const connection = await createConnection({
    host: env.dbHost,
    user: env.dbUser,
    password: env.dbPassword,
    database: env.dbName,
    port: env.dbPort,
    decimalNumbers: false,
    charset: "utf8mb4",
    timezone: "Z",
  });
  let transactionStarted = false;

  try {
    const [initialModes] = await connection.execute<SqlModeRow[]>(
      "SELECT @@SESSION.sql_mode AS sql_mode",
    );
    assert.ok(initialModes[0]);
    const modes = new Set(initialModes[0].sql_mode.split(",").filter(Boolean));
    modes.add("NO_BACKSLASH_ESCAPES");
    await connection.execute("SET SESSION sql_mode = ?", [[...modes].join(",")]);
    const [activeModes] = await connection.execute<SqlModeRow[]>(
      "SELECT @@SESSION.sql_mode AS sql_mode",
    );
    assert.ok(activeModes[0]?.sql_mode.split(",").includes("NO_BACKSLASH_ESCAPES"));

    await connection.beginTransaction();
    transactionStarted = true;
    const fixtures = [
      { id: randomUUID(), name: productName },
      { id: randomUUID(), name: productName.replaceAll("\\", "") },
    ] as const;
    assert.notEqual(fixtures[0].name, fixtures[1].name);
    for (const fixture of fixtures) {
      // Match the application's execute/prepared-statement path, not text-query escaping.
      await connection.execute(
        "INSERT INTO products (id, name, quantity, price, category) VALUES (?, ?, ?, ?, ?)",
        [fixture.id, fixture.name, 0, "0.10", ProductCategory.OTHER],
      );
    }
    for (const fixture of fixtures) {
      const [rows] = await connection.execute<ProductNameRow[]>(
        "SELECT id, name FROM products WHERE id IN (?, ?) AND name = ?",
        [fixtures[0].id, fixtures[1].id, fixture.name],
      );
      assert.equal(rows.length, 1);
      assert.equal(rows[0]?.id, fixture.id);
      assert.equal(rows[0]?.name, fixture.name);
    }
  } finally {
    try {
      if (transactionStarted) {
        await connection.rollback();
      }
    } finally {
      await connection.end();
    }
  }
}

async function main(): Promise<void> {
  const productId = randomUUID();
  const productName = String.raw`Integration's "quoted" product \ warehouse\north`;
  const products = new MySqlProductRepository();
  const movements = new MySqlStockMovementRepository();
  const entry = new AddStockEntryUseCase(movements);
  const exit = new AddStockExitUseCase(movements);

  try {
    await products.save(new Product({
      id: productId,
      name: productName,
      price: 0.1,
      category: ProductCategory.OTHER,
    }));

    await entry.execute({ productId, quantity: 10 });
    const results = await Promise.allSettled([
      exit.execute({ productId, quantity: 7 }),
      exit.execute({ productId, quantity: 7 }),
    ]);
    assert.equal(results.filter((result) => result.status === "fulfilled").length, 1);
    assert.equal(results.filter((result) => result.status === "rejected").length, 1);
    const rejected = results.find((result) => result.status === "rejected");
    assert.equal(rejected?.status, "rejected");
    if (rejected?.status === "rejected") {
      assert.equal(rejected.reason.statusCode, 409);
    }

    const [balanceRows] = await db.execute<QuantityRow[]>(
      "SELECT quantity FROM products WHERE id = ?", [productId],
    );
    assert.equal(balanceRows[0]?.quantity, 3);

    const [countRows] = await db.execute<CountRow[]>(
      "SELECT COUNT(*) AS total FROM stock_movements WHERE product_id = ? AND type = 'out'",
      [productId],
    );
    assert.equal(countRows[0]?.total, 1);

    const page = await movements.findPageByProductId(productId, { page: 1, limit: 1 });
    assert.equal(page.length, 2); // limit + 1 proves the next page exists.

    const duplicateId = page[0]?.id;
    assert.ok(duplicateId);
    await assert.rejects(
      movements.applyMovement(new StockMovement({
        id: duplicateId,
        productId,
        type: StockMovementType.ENTRY,
        quantity: 1,
      })),
    );
    const [afterRollback] = await db.execute<QuantityRow[]>(
      "SELECT quantity FROM products WHERE id = ?", [productId],
    );
    assert.equal(afterRollback[0]?.quantity, 3);

    const saved = await products.findById(productId);
    assert.equal(saved?.id, productId);
    assert.equal(saved?.name, productName);
    assert.equal(saved?.priceCents, 10);
    const listed = await products.findPage({ page: 1, limit: 1 });
    assert.ok(listed.length >= 1 && listed.length <= 2);

    await verifyPreparedValuesWithNoBackslashEscapes(productName);

    process.stdout.write(
      "MySQL integration: concurrency, rollback, pagination, price and prepared string values (including NO_BACKSLASH_ESCAPES) passed.\n",
    );
  } finally {
    try {
      await db.execute("DELETE FROM products WHERE id = ?", [productId]);
    } finally {
      await db.end();
    }
  }
}

main().catch((error: unknown) => {
  process.stderr.write(`MySQL integration failed: ${error instanceof Error ? error.name : String(error)}\n`);
  process.exitCode = 1;
});
