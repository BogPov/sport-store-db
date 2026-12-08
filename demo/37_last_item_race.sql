-- ============================================================================
-- ЭТАП 37: ДВЕ ПАРАЛЛЕЛЬНЫЕ ПРОДАЖИ ПОСЛЕДНЕГО ЭКЗЕМПЛЯРА
-- Как запускать: открыть два окна psql (сессии A и B) и выполнять блоки
-- по порядку: [S] — подготовка (в любой сессии), [A1], [B1], [A2], …
-- Что показывает: на складе 1 шт. товара DEMO-LAST, обе сессии пытаются
-- его продать. trg_check_stock блокирует строку остатка (SELECT … FOR UPDATE),
-- поэтому сессия B ждёт, пока A не завершит транзакцию, а затем видит уже
-- обновлённый остаток 0 и получает ошибку. Продажа «в минус» невозможна.
-- ============================================================================

-- [S] Подготовка: демо-товар с остатком 1 шт.
SET ROLE admin_bd;
INSERT INTO products (sku, name, category_id, cost_price, retail_price)
VALUES ('DEMO-LAST', 'Демо: последний экземпляр', (SELECT min(category_id) FROM categories), 500, 1000);
INSERT INTO inventory (product_id, quantity_on_hand)
VALUES ((SELECT product_id FROM products WHERE sku = 'DEMO-LAST'), 1);

-- [A1] Сессия A: начинает продажу и пробивает последний экземпляр
SET ROLE admin_bd;
BEGIN;
INSERT INTO sales (employee_id, payment_method) VALUES (1, 'cash');
INSERT INTO sale_items (sale_id, product_id, quantity, unit_price)
VALUES (currval('sales_sale_id_seq'),
        (SELECT product_id FROM products WHERE sku = 'DEMO-LAST'), 1, 1000);
SELECT quantity_on_hand FROM inventory
WHERE product_id = (SELECT product_id FROM products WHERE sku = 'DEMO-LAST');
-- Результат: 0 (внутри транзакции A товар уже списан)

-- [B1] Сессия B: пытается продать тот же товар
SET ROLE admin_bd;
BEGIN;
INSERT INTO sales (employee_id, payment_method) VALUES (2, 'card');
INSERT INTO sale_items (sale_id, product_id, quantity, unit_price)
VALUES (currval('sales_sale_id_seq'),
        (SELECT product_id FROM products WHERE sku = 'DEMO-LAST'), 1, 1000);
-- Результат: команда ЗАВИСАЕТ — trg_check_stock ждёт блокировку строки
-- inventory, которую держит сессия A

-- [A2] Сессия A: подтверждает продажу
COMMIT;
-- Результат: COMMIT. В этот момент сессия B «просыпается»

-- [B2] Сессия B: смотрит результат ожидавшей команды и откатывается
-- Результат ожидавшего INSERT в B:
--   ERROR: Недостаточно товара (product_id = …): на складе 0, требуется 1
--   HINT:  Уменьшите количество или пополните склад (proc_restock).
-- В режиме READ COMMITTED SELECT … FOR UPDATE после ожидания перечитывает
-- новую версию строки, поэтому B видит 0, а не 1.
ROLLBACK;

-- [A3] Итог (любая сессия): остаток 0, продажа одна
SELECT i.quantity_on_hand,
       (SELECT count(*) FROM sale_items si WHERE si.product_id = i.product_id) AS sold_lines
FROM inventory i
WHERE i.product_id = (SELECT product_id FROM products WHERE sku = 'DEMO-LAST');
-- Результат: quantity_on_hand = 0, sold_lines = 1
-- Без FOR UPDATE обе сессии прочитали бы остаток 1 и прошли бы проверку.
-- Тогда списание в минус остановил бы только CHECK (quantity_on_hand >= 0).

-- [S] Очистка: удаление чека возвращает товар на склад (trg_decrement_stock)
DELETE FROM sales WHERE sale_id IN (SELECT sale_id FROM sale_items
    WHERE product_id = (SELECT product_id FROM products WHERE sku = 'DEMO-LAST'));
DELETE FROM inventory WHERE product_id = (SELECT product_id FROM products WHERE sku = 'DEMO-LAST');
DELETE FROM products WHERE sku = 'DEMO-LAST';
RESET ROLE;
