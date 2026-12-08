-- Тестирование триггеров

-- 1. Автосоздание inventory при добавлении товара
INSERT INTO products (sku, name, category_id, cost_price, retail_price)
VALUES ('TEST-001', 'Тестовый товар', 1, 100.00, 200.00);

SELECT * FROM inventory WHERE product_id = (SELECT product_id FROM products WHERE sku = 'TEST-001');

-- 2. Проверка цен (должна упасть при неверной цене)
-- UPDATE products SET retail_price = 50 WHERE sku = 'TEST-001';

-- 3. Аудит цен
UPDATE products SET cost_price = 110.00, retail_price = 220.00 WHERE sku = 'TEST-001';
SELECT * FROM price_history ORDER BY history_id DESC LIMIT 1;

-- 4. Запрет отрицательных остатков
-- UPDATE inventory SET quantity_on_hand = -1 WHERE product_id = 1;

-- 5. Корректировка остатков и пересчет суммы (через прямую вставку в sale_items)
-- Предварительно увеличим остаток
UPDATE inventory SET quantity_on_hand = quantity_on_hand + 5 WHERE product_id = 1;

INSERT INTO sales (customer_id, employee_id, payment_method, total_amount)
VALUES (1, 1, 'cash', 0)
RETURNING sale_id;

-- Используйте полученный sale_id ниже (замените XXX)
-- INSERT INTO sale_items (sale_id, product_id, quantity, unit_price, discount)
-- VALUES (XXX, 1, 1, 7990.00, 0);

-- SELECT quantity_on_hand FROM inventory WHERE product_id = 1;
-- SELECT total_amount FROM sales WHERE sale_id = XXX;
-- SELECT loyalty_points FROM customers WHERE customer_id = 1;
