-- ============================================================================
-- ЭТАП 39: ГРЯЗНОЕ, НЕПОВТОРЯЮЩЕЕСЯ И ФАНТОМНОЕ ЧТЕНИЕ
-- Как запускать: две сессии psql, блоки [S], [A1], [B1], … по порядку.
-- В PostgreSQL:
--   - грязного чтения нет ни на одном уровне: READ UNCOMMITTED работает
--     как READ COMMITTED;
--   - неповторяющееся и фантомное чтение возможны в READ COMMITTED;
--   - REPEATABLE READ видит снимок данных на начало транзакции, поэтому
--     исключает и неповторяющееся, и фантомное чтение (стандарт SQL
--     разрешает фантомы на этом уровне, PostgreSQL — нет).
-- ============================================================================

-- [S] Подготовка: два демо-товара
SET ROLE admin_bd;
INSERT INTO products (sku, name, category_id, cost_price, retail_price) VALUES
    ('DEMO-R1', 'Демо: чтение 1', (SELECT min(category_id) FROM categories), 100, 1000),
    ('DEMO-R2', 'Демо: чтение 2', (SELECT min(category_id) FROM categories), 100, 1000);

-- ---------- 1. Грязное чтение (dirty read) ----------

-- [A1] Сессия A: самый слабый уровень изоляции
SET ROLE admin_bd;
BEGIN ISOLATION LEVEL READ UNCOMMITTED;
SELECT retail_price FROM products WHERE sku = 'DEMO-R1';
-- Результат: 1000.00

-- [B1] Сессия B: меняет цену, но не фиксирует
SET ROLE admin_bd;
BEGIN;
UPDATE products SET retail_price = 1 WHERE sku = 'DEMO-R1';

-- [A2] Сессия A: читает ещё раз
SELECT retail_price FROM products WHERE sku = 'DEMO-R1';
-- Результат: 1000.00 — незафиксированное значение 1 не видно, грязного чтения нет

-- [B2] Сессия B: откатывает изменение
ROLLBACK;

-- [A3] Сессия A
COMMIT;

-- ---------- 2. Неповторяющееся чтение (non-repeatable read) ----------

-- [A4] Сессия A: READ COMMITTED (уровень по умолчанию)
BEGIN ISOLATION LEVEL READ COMMITTED;
SELECT retail_price FROM products WHERE sku = 'DEMO-R1';
-- Результат: 1000.00

-- [B3] Сессия B: меняет цену и фиксирует (автокоммит)
UPDATE products SET retail_price = 1200 WHERE sku = 'DEMO-R1';

-- [A5] Сессия A: тот же запрос в той же транзакции
SELECT retail_price FROM products WHERE sku = 'DEMO-R1';
-- Результат: 1200.00 — значение изменилось внутри транзакции
COMMIT;

-- [A6] Сессия A: то же в REPEATABLE READ
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT retail_price FROM products WHERE sku = 'DEMO-R1';
-- Результат: 1200.00

-- [B4] Сессия B
UPDATE products SET retail_price = 1500 WHERE sku = 'DEMO-R1';

-- [A7] Сессия A
SELECT retail_price FROM products WHERE sku = 'DEMO-R1';
-- Результат: 1200.00 — транзакция видит свой снимок, чтение повторяется
COMMIT;

-- ---------- 3. Фантомное чтение (phantom read) ----------

-- [A8] Сессия A: READ COMMITTED
BEGIN ISOLATION LEVEL READ COMMITTED;
SELECT count(*) FROM products WHERE sku LIKE 'DEMO-R%';
-- Результат: 2

-- [B5] Сессия B: добавляет строку, подходящую под условие
INSERT INTO products (sku, name, category_id, cost_price, retail_price)
VALUES ('DEMO-R3', 'Демо: фантом', (SELECT min(category_id) FROM categories), 100, 1000);

-- [A9] Сессия A
SELECT count(*) FROM products WHERE sku LIKE 'DEMO-R%';
-- Результат: 3 — появилась строка-фантом
COMMIT;

-- [A10] Сессия A: то же в REPEATABLE READ
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT count(*) FROM products WHERE sku LIKE 'DEMO-R%';
-- Результат: 3

-- [B6] Сессия B
INSERT INTO products (sku, name, category_id, cost_price, retail_price)
VALUES ('DEMO-R4', 'Демо: фантом 2', (SELECT min(category_id) FROM categories), 100, 1000);

-- [A11] Сессия A
SELECT count(*) FROM products WHERE sku LIKE 'DEMO-R%';
-- Результат: 3 — фантома нет
COMMIT;

-- [S] Очистка (изменения цен попали в product_price_audit — удаляются каскадно)
DELETE FROM products WHERE sku LIKE 'DEMO-R%';
RESET ROLE;
