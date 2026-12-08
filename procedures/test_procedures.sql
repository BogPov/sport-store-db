-- Тестирование процедур

-- 1. restock_product
SELECT restock_product(1, 10);

-- 2. update_product_price
SELECT update_product_price(1, 4600.00, 8190.00);

-- 3. create_sale
SELECT create_sale(
    1,
    1,
    'card',
    ARRAY[1, 3],
    ARRAY[1, 2],
    ARRAY[8190.00, 1990.00],
    ARRAY[0, 0]
) AS new_sale_id;

-- 4. get_customer_history
SELECT * FROM get_customer_history(1) LIMIT 5;

-- 5. get_top_selling_products
SELECT * FROM get_top_selling_products('2025-10-01', '2025-12-31', 5);

-- 6. calculate_sales_by_period
SELECT * FROM calculate_sales_by_period('2025-10-01', '2025-12-31');
