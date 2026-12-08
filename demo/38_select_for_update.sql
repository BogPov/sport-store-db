-- ============================================================================
-- ЭТАП 38: SELECT … FOR UPDATE ПРИ СПИСАНИИ ОСТАТКА
-- Как запускать: две сессии psql, блоки [S], [A1], [B1], … по порядку.
-- Что показывает: схема «прочитать — проверить — списать» безопасна, только
-- если строка заблокирована при чтении. Вторая сессия ждёт и получает
-- актуальный остаток. Варианты NOWAIT и SKIP LOCKED не ждут.
-- ============================================================================

-- [S] Подготовка: демо-товар с остатком 5 шт.
SET ROLE admin_bd;
INSERT INTO products (sku, name, category_id, cost_price, retail_price)
VALUES ('DEMO-FU', 'Демо: FOR UPDATE', (SELECT min(category_id) FROM categories), 100, 200);
INSERT INTO inventory (product_id, quantity_on_hand)
VALUES ((SELECT product_id FROM products WHERE sku = 'DEMO-FU'), 5);

-- [A1] Сессия A: блокирует строку остатка и списывает 3 шт.
SET ROLE admin_bd;
BEGIN;
SELECT quantity_on_hand FROM inventory
WHERE product_id = (SELECT product_id FROM products WHERE sku = 'DEMO-FU')
FOR UPDATE;
-- Результат: 5. Строка заблокирована до конца транзакции A
UPDATE inventory SET quantity_on_hand = quantity_on_hand - 3
WHERE product_id = (SELECT product_id FROM products WHERE sku = 'DEMO-FU');

-- [B1] Сессия B: без ожидания (NOWAIT)
SET ROLE admin_bd;
BEGIN;
SELECT quantity_on_hand FROM inventory
WHERE product_id = (SELECT product_id FROM products WHERE sku = 'DEMO-FU')
FOR UPDATE NOWAIT;
-- Результат: ERROR: could not obtain lock on row in relation "inventory"
ROLLBACK;

-- [B2] Сессия B: SKIP LOCKED — пропустить занятые строки
SELECT product_id, quantity_on_hand FROM inventory
WHERE product_id = (SELECT product_id FROM products WHERE sku = 'DEMO-FU')
FOR UPDATE SKIP LOCKED;
-- Результат: 0 строк (строка занята сессией A)

-- [B3] Сессия B: обычный FOR UPDATE — ждёт
BEGIN;
SELECT quantity_on_hand FROM inventory
WHERE product_id = (SELECT product_id FROM products WHERE sku = 'DEMO-FU')
FOR UPDATE;
-- Результат: команда ЗАВИСАЕТ до завершения транзакции A

-- [A2] Сессия A: фиксирует списание
COMMIT;

-- [B4] Сессия B: ожидавший SELECT вернул актуальный остаток
-- Результат ожидавшего SELECT в B: 2 (а не 5).
-- Хотим списать ещё 3, но 2 < 3, поэтому отказываемся от списания:
ROLLBACK;

-- [S] Итог и очистка
SELECT quantity_on_hand FROM inventory
WHERE product_id = (SELECT product_id FROM products WHERE sku = 'DEMO-FU');
-- Результат: 2
DELETE FROM inventory WHERE product_id = (SELECT product_id FROM products WHERE sku = 'DEMO-FU');
DELETE FROM products WHERE sku = 'DEMO-FU';
RESET ROLE;
