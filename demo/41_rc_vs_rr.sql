-- ============================================================================
-- ЭТАП 41: РАЗНИЦА READ COMMITTED И REPEATABLE READ
-- Как запускать: две сессии psql, блоки [S], [A1], [B1], … по порядку.
-- READ COMMITTED: каждый запрос видит данные, зафиксированные к его началу.
--   UPDATE строки, которую изменила и зафиксировала другая транзакция,
--   выполняется над новой версией строки.
-- REPEATABLE READ: вся транзакция видит один снимок. Попытка изменить
--   строку, которую уже изменила другая транзакция, даёт ошибку
--   сериализации: транзакцию нужно повторить целиком.
-- ============================================================================

-- [S] Подготовка: демо-товар с остатком 10 шт.
SET ROLE admin_bd;
INSERT INTO products (sku, name, category_id, cost_price, retail_price)
VALUES ('DEMO-ISO', 'Демо: изоляция', (SELECT min(category_id) FROM categories), 100, 200);
INSERT INTO inventory (product_id, quantity_on_hand)
VALUES ((SELECT product_id FROM products WHERE sku = 'DEMO-ISO'), 10);

-- ---------- 1. READ COMMITTED ----------

-- [A1] Сессия A
SET ROLE admin_bd;
BEGIN ISOLATION LEVEL READ COMMITTED;
SELECT quantity_on_hand FROM inventory
WHERE product_id = (SELECT product_id FROM products WHERE sku = 'DEMO-ISO');
-- Результат: 10

-- [B1] Сессия B: поступление +5, автокоммит
SET ROLE admin_bd;
UPDATE inventory SET quantity_on_hand = quantity_on_hand + 5
WHERE product_id = (SELECT product_id FROM products WHERE sku = 'DEMO-ISO');

-- [A2] Сессия A: видит новое значение и списывает от него
SELECT quantity_on_hand FROM inventory
WHERE product_id = (SELECT product_id FROM products WHERE sku = 'DEMO-ISO');
-- Результат: 15
UPDATE inventory SET quantity_on_hand = quantity_on_hand - 1
WHERE product_id = (SELECT product_id FROM products WHERE sku = 'DEMO-ISO');
COMMIT;
-- Результат: COMMIT, остаток 14

-- ---------- 2. REPEATABLE READ ----------

-- [A3] Сессия A
BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT quantity_on_hand FROM inventory
WHERE product_id = (SELECT product_id FROM products WHERE sku = 'DEMO-ISO');
-- Результат: 14 (снимок зафиксирован первым запросом)

-- [B2] Сессия B: поступление +5, автокоммит
UPDATE inventory SET quantity_on_hand = quantity_on_hand + 5
WHERE product_id = (SELECT product_id FROM products WHERE sku = 'DEMO-ISO');

-- [A4] Сессия A: по-прежнему видит снимок
SELECT quantity_on_hand FROM inventory
WHERE product_id = (SELECT product_id FROM products WHERE sku = 'DEMO-ISO');
-- Результат: 14, хотя в базе уже 19

-- [A5] Сессия A: пытается списать
UPDATE inventory SET quantity_on_hand = quantity_on_hand - 1
WHERE product_id = (SELECT product_id FROM products WHERE sku = 'DEMO-ISO');
-- Результат: ERROR: could not serialize access due to concurrent update
ROLLBACK;

-- [S] Итог и очистка
SELECT quantity_on_hand FROM inventory
WHERE product_id = (SELECT product_id FROM products WHERE sku = 'DEMO-ISO');
-- Результат: 19 (списание в REPEATABLE READ не прошло, его нужно повторить)
DELETE FROM inventory WHERE product_id = (SELECT product_id FROM products WHERE sku = 'DEMO-ISO');
DELETE FROM products WHERE sku = 'DEMO-ISO';
RESET ROLE;
