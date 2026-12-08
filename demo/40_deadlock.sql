-- ============================================================================
-- ЭТАП 40: DEADLOCK ПРИ ОБНОВЛЕНИИ ДВУХ ТОВАРОВ В РАЗНОМ ПОРЯДКЕ
-- Как запускать: две сессии psql, блоки [S], [A1], [B1], … по порядку.
-- Что показывает: A блокирует товар X и ждёт Y, B блокирует Y и ждёт X.
-- Через deadlock_timeout (по умолчанию 1 с) PostgreSQL находит цикл
-- ожидания и прерывает одну из транзакций. Решение — всегда блокировать
-- строки в одном порядке (ORDER BY product_id … FOR UPDATE), как это
-- сделано в proc_make_sale.
-- ============================================================================

-- [S] Подготовка: два демо-товара по 10 шт.
SET ROLE admin_bd;
INSERT INTO products (sku, name, category_id, cost_price, retail_price) VALUES
    ('DEMO-X', 'Демо: товар X', (SELECT min(category_id) FROM categories), 100, 200),
    ('DEMO-Y', 'Демо: товар Y', (SELECT min(category_id) FROM categories), 100, 200);
INSERT INTO inventory (product_id, quantity_on_hand)
SELECT product_id, 10 FROM products WHERE sku IN ('DEMO-X', 'DEMO-Y');

-- ---------- 1. Взаимная блокировка ----------

-- [A1] Сессия A: списывает X
SET ROLE admin_bd;
BEGIN;
UPDATE inventory SET quantity_on_hand = quantity_on_hand - 1
WHERE product_id = (SELECT product_id FROM products WHERE sku = 'DEMO-X');

-- [B1] Сессия B: списывает Y
SET ROLE admin_bd;
BEGIN;
UPDATE inventory SET quantity_on_hand = quantity_on_hand - 1
WHERE product_id = (SELECT product_id FROM products WHERE sku = 'DEMO-Y');

-- [A2] Сессия A: теперь хочет Y
UPDATE inventory SET quantity_on_hand = quantity_on_hand - 1
WHERE product_id = (SELECT product_id FROM products WHERE sku = 'DEMO-Y');
-- Результат: команда ЗАВИСАЕТ — Y заблокирован сессией B

-- [B2] Сессия B: теперь хочет X — цикл ожидания
UPDATE inventory SET quantity_on_hand = quantity_on_hand - 1
WHERE product_id = (SELECT product_id FROM products WHERE sku = 'DEMO-X');
-- Ошибку получает транзакция, чьё ожидание первым превысило deadlock_timeout
-- уже при наличии цикла. При пошаговом запуске это сессия B. Результат через ~1 с:
--   ERROR:  deadlock detected
--   DETAIL: Process … waits for ShareLock on transaction …; blocked by process …
-- Транзакция B прервана, её блокировки сняты, и ожидавший UPDATE в A выполнился
ROLLBACK;

-- [A3] Сессия A: завершает свою транзакцию
COMMIT;
-- Итог: X = 9, Y = 9 (прошли только списания A)

-- ---------- 2. Решение: единый порядок блокировок ----------

-- [A4] Сессия A: блокирует оба товара сразу, по возрастанию product_id
BEGIN;
SELECT product_id, quantity_on_hand FROM inventory
WHERE product_id IN (SELECT product_id FROM products WHERE sku IN ('DEMO-X', 'DEMO-Y'))
ORDER BY product_id
FOR UPDATE;

-- [B3] Сессия B: делает то же самое — просто ждёт, без взаимной блокировки
BEGIN;
SELECT product_id, quantity_on_hand FROM inventory
WHERE product_id IN (SELECT product_id FROM products WHERE sku IN ('DEMO-X', 'DEMO-Y'))
ORDER BY product_id
FOR UPDATE;
-- Результат: команда ЗАВИСАЕТ до завершения транзакции A (это обычное ожидание)

-- [A5] Сессия A: списывает Y, затем X и фиксирует
UPDATE inventory SET quantity_on_hand = quantity_on_hand - 1
WHERE product_id = (SELECT product_id FROM products WHERE sku = 'DEMO-Y');
UPDATE inventory SET quantity_on_hand = quantity_on_hand - 1
WHERE product_id = (SELECT product_id FROM products WHERE sku = 'DEMO-X');
COMMIT;

-- [B4] Сессия B: получила блокировки и видит X = 8, Y = 8
UPDATE inventory SET quantity_on_hand = quantity_on_hand - 1
WHERE product_id IN (SELECT product_id FROM products WHERE sku IN ('DEMO-X', 'DEMO-Y'));
COMMIT;

-- [S] Итог и очистка
SELECT p.sku, i.quantity_on_hand
FROM inventory i JOIN products p USING (product_id)
WHERE p.sku IN ('DEMO-X', 'DEMO-Y') ORDER BY p.sku;
-- Результат: DEMO-X = 7, DEMO-Y = 7
DELETE FROM inventory WHERE product_id IN (SELECT product_id FROM products WHERE sku IN ('DEMO-X', 'DEMO-Y'));
DELETE FROM products WHERE sku IN ('DEMO-X', 'DEMO-Y');
RESET ROLE;
