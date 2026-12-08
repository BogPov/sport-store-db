-- ============================================================================
-- Тестовый прогон
-- Запуск (суперпользователем, после всех файлов init/ на чистой базе):
--   psql -U postgres -d sport_store -f tests/run_tests.sql
-- Тест меняет данные: добавляет продажи, поступления, заказы и премии.
-- Ожидаемые ошибки перехватываются и выводятся как NOTICE «Ожидаемая ошибка».
-- Единственная строка ERROR в выводе намеренная: пример с явными SAVEPOINT.
-- Результат эталонного прогона на PostgreSQL 16 — tests/test_output.txt.
-- ============================================================================
\set ON_ERROR_STOP on
\pset footer off
SET ROLE admin_bd;


-- ============================================================================
-- Проверка объектов БД: разделы идут в том же порядке, что и файлы init/
-- ============================================================================
\echo '==================== Представления (init/03_views.sql) ===================='

\echo '--- v_active_products_stock (сначала товары к дозаказу)'
SELECT product_id, sku, product_name, quantity_on_hand, reorder_level, need_reorder
FROM v_active_products_stock
ORDER BY need_reorder DESC, quantity_on_hand, product_id
LIMIT 8;

\echo '--- v_sale_full (первые 5 чеков)'
SELECT sale_id, sale_date, customer_name, employee_name, payment_method_ru,
       lines_count, units, gross_amount, discount_amount, total_amount
FROM v_sale_full
ORDER BY sale_id
LIMIT 5;

\echo '--- v_revenue_margin_products'
SELECT sku, product_name, units_sold, revenue, cost_amount, margin, margin_pct
FROM v_revenue_margin_products
ORDER BY revenue DESC;

\echo '--- v_employee_kpi'
SELECT employee_id, full_name, checks_count, revenue, avg_check
FROM v_employee_kpi
ORDER BY revenue DESC;

\echo '--- v_low_stock'
SELECT product_id, sku, product_name, supplier_name, quantity_on_hand, reorder_level, deficit
FROM v_low_stock
ORDER BY product_id;

\echo '==================== Отчётные функции (init/04_report_functions.sql) ===================='

\echo '--- fn_revenue_by_category(01.09.2026, 30.11.2026)'
SELECT * FROM fn_revenue_by_category('2026-09-01', '2026-11-30');

\echo '--- fn_employee_sales(2, 01.10.2026, 31.10.2026)'
SELECT * FROM fn_employee_sales(2, '2026-10-01', '2026-10-31');

\echo '--- fn_customer_history(3)'
SELECT sale_id, sale_date, product_name, quantity, unit_price, discount, line_total, payment_method
FROM fn_customer_history(3);

\echo '--- fn_low_stock()'
SELECT * FROM fn_low_stock();

\echo '--- fn_top_products(01.09.2026, 30.11.2026, 5)'
SELECT * FROM fn_top_products('2026-09-01', '2026-11-30', 5);

\echo '--- fn_payment_summary(01.09.2026, 30.11.2026)'
SELECT * FROM fn_payment_summary('2026-09-01', '2026-11-30');

\echo '==================== Продажи: триггеры и процедуры оформления (init/05_sales.sql) ===================='

\echo '--- Состояние до продажи: остатки товаров 2 и 4, баллы клиента 1'
SELECT product_id, quantity_on_hand FROM inventory WHERE product_id IN (2, 4) ORDER BY product_id;
SELECT customer_id, loyalty_points FROM customers WHERE customer_id = 1;

\echo '--- proc_make_sale: 2 x товар 2 (6490) + 1 x товар 4 (1199) со скидкой 100'
\echo '    ожидаемая сумма 2*6490 + 1199 - 100 = 14079, бонус +140'
CALL proc_make_sale(1, 3, 'card',
     '[{"product_id": 2, "quantity": 2}, {"product_id": 4, "quantity": 1, "discount": 100}]', NULL) \gset
\echo 'Новый чек:' :new_sale_id

\echo '--- trg_recalc_sale_total, trg_decrement_stock, trg_bonus_after_payment после INSERT'
SELECT sale_id, total_amount FROM sales WHERE sale_id = :new_sale_id;
SELECT product_id, quantity_on_hand FROM inventory WHERE product_id IN (2, 4) ORDER BY product_id;
SELECT c.customer_id, c.loyalty_points, bl.points AS points_for_this_sale
FROM customers c JOIN bonus_ledger bl ON bl.customer_id = c.customer_id AND bl.sale_id = :new_sale_id;

\echo '--- UPDATE позиции: товар 2, количество 2 -> 3. Ожидаем сумму 20569, остаток товара 2 меньше ещё на 1, бонус 205'
UPDATE sale_items SET quantity = 3 WHERE sale_id = :new_sale_id AND product_id = 2;
SELECT s.sale_id, s.total_amount, bl.points FROM sales s JOIN bonus_ledger bl USING (sale_id) WHERE s.sale_id = :new_sale_id;
SELECT product_id, quantity_on_hand FROM inventory WHERE product_id = 2;

\echo '--- DELETE позиции с товаром 4. Ожидаем сумму 19470, товар 4 вернулся на склад, бонус 194'
DELETE FROM sale_items WHERE sale_id = :new_sale_id AND product_id = 4;
SELECT s.sale_id, s.total_amount, bl.points FROM sales s JOIN bonus_ledger bl USING (sale_id) WHERE s.sale_id = :new_sale_id;
SELECT product_id, quantity_on_hand FROM inventory WHERE product_id = 4;
SELECT customer_id, loyalty_points FROM customers WHERE customer_id = 1;

\echo '--- Контроль: чеки, у которых total_amount не равен сумме позиций (ожидаем 0)'
SELECT count(*) AS mismatched_totals
FROM sales s
WHERE s.total_amount <> (SELECT COALESCE(sum(si.quantity * si.unit_price - si.discount), 0)
                         FROM sale_items si WHERE si.sale_id = s.sale_id);

\echo '--- trg_check_stock: продажа 999 шт. товара 2'
DO $$
BEGIN
    -- позиция добавляется прямо в последний чек, чтобы сработал именно триггер
    INSERT INTO sale_items (sale_id, product_id, quantity, unit_price)
    VALUES ((SELECT max(sale_id) FROM sales), 2, 999, 6490);
EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'Ожидаемая ошибка: %', SQLERRM;
END $$;

\echo '--- trg_block_inactive: продажа снятого с продажи товара 16'
DO $$
BEGIN
    -- позиция добавляется прямо в последний чек, чтобы сработал именно триггер
    INSERT INTO sale_items (sale_id, product_id, quantity, unit_price)
    VALUES ((SELECT max(sale_id) FROM sales), 16, 1, 8990);
EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'Ожидаемая ошибка: %', SQLERRM;
END $$;

\echo '--- proc_make_sale_safe: 1 корректная позиция и 3 ошибочные (снят с продажи, нет остатка, нет товара)'
CALL proc_make_sale_safe(6, 4, 'online',
     '[{"product_id": 3, "quantity": 1},
       {"product_id": 16, "quantity": 1},
       {"product_id": 14, "quantity": 5},
       {"product_id": 999, "quantity": 1}]', NULL, NULL);

\echo '--- proc_make_sale_safe: все позиции ошибочные — продажа отменяется целиком'
SELECT max(sale_id) AS last_sale_before FROM sales;
DO $$
DECLARE
    v_id int;
    v_skipped int;
BEGIN
    CALL proc_make_sale_safe(6, 4, 'online', '[{"product_id": 16, "quantity": 1}]', v_id, v_skipped);
EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'Ожидаемая ошибка: %', SQLERRM;
END $$;
SELECT max(sale_id) AS last_sale_after FROM sales;

\echo '--- Явные SAVEPOINT в обычном SQL: ошибочная позиция откатывается, чек сохраняется'
\set ON_ERROR_STOP off
BEGIN;
INSERT INTO sales (customer_id, employee_id, payment_method) VALUES (7, 2, 'card');
SAVEPOINT item_1;
INSERT INTO sale_items (sale_id, product_id, quantity, unit_price)
VALUES (currval('sales_sale_id_seq'), 8, 1, 1490);
SAVEPOINT item_2;
-- товар 16 снят с продажи: ошибка, транзакция в состоянии aborted
INSERT INTO sale_items (sale_id, product_id, quantity, unit_price)
VALUES (currval('sales_sale_id_seq'), 16, 1, 8990);
ROLLBACK TO SAVEPOINT item_2;
INSERT INTO sale_items (sale_id, product_id, quantity, unit_price)
VALUES (currval('sales_sale_id_seq'), 9, 1, 590);
COMMIT;
\set ON_ERROR_STOP on
SELECT si.sale_id, si.product_id, si.quantity, si.unit_price, s.total_amount
FROM sale_items si JOIN sales s USING (sale_id)
WHERE si.sale_id = currval('sales_sale_id_seq')
ORDER BY si.sale_item_id;

\echo '==================== Бонусы и отчёты по клиентам (init/06_customer_bonuses.sql) ===================='

\echo '--- Контроль: баллы клиентов равны сумме журнала bonus_ledger (ожидаем 0 расхождений)'
SELECT count(*) AS mismatched_points
FROM customers c
WHERE c.loyalty_points <> (SELECT COALESCE(sum(points), 0) FROM bonus_ledger bl WHERE bl.customer_id = c.customer_id);

\echo '--- proc_bonus_accrual(): продажа при отключённом триггере бонусов, затем начисление курсором'
ALTER TABLE sales DISABLE TRIGGER trg_bonus_after_payment;
CALL proc_make_sale(2, 1, 'cash', '[{"product_id": 12, "quantity": 1}]', NULL);
ALTER TABLE sales ENABLE TRIGGER trg_bonus_after_payment;
SELECT customer_id, loyalty_points AS before_accrual FROM customers WHERE customer_id = 2;
CALL proc_bonus_accrual();
SELECT customer_id, loyalty_points AS after_accrual FROM customers WHERE customer_id = 2;

\echo '--- Повторный вызов: обрабатывать нечего'
CALL proc_bonus_accrual();

\echo '--- proc_customer_report(5)'
CALL proc_customer_report(5);

\echo '--- proc_customer_history_cursor(3)'
CALL proc_customer_history_cursor(3);

\echo '==================== Склад и заказы поставщикам (init/07_warehouse.sql) ===================='

\echo '--- proc_order_supplier(): заказы по товарам к дозаказу'
CALL proc_order_supplier();
SELECT so.order_id, s.name AS supplier, p.sku, so.quantity, so.status
FROM supplier_orders so
JOIN suppliers s ON s.supplier_id = so.supplier_id
JOIN products p  ON p.product_id = so.product_id
ORDER BY so.order_id;

\echo '--- Повторный вызов: открытые заказы не дублируются'
CALL proc_order_supplier();

\echo '--- proc_restock(13, 10): поступление закрывает заказ по товару 13'
CALL proc_restock(13, 10);
SELECT product_id, quantity_on_hand, last_restock_date FROM inventory WHERE product_id = 13;
SELECT order_id, product_id, status FROM supplier_orders WHERE product_id = 13;

\echo '--- proc_restock с неверным количеством'
DO $$
BEGIN
    CALL proc_restock(13, 0);
EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'Ожидаемая ошибка: %', SQLERRM;
END $$;

\echo '--- proc_recalc_inventory(): портим остаток товара 7 и пересчитываем'
UPDATE inventory SET quantity_on_hand = 999 WHERE product_id = 7;
CALL proc_recalc_inventory();
SELECT product_id, quantity_on_hand FROM inventory WHERE product_id = 7;

\echo '--- Контроль: остатки равны поступлениям минус продажи (ожидаем 0 расхождений)'
SELECT count(*) AS mismatched_stock
FROM inventory i
WHERE i.quantity_on_hand <>
      (SELECT COALESCE(sum(quantity), 0) FROM stock_receipts sr WHERE sr.product_id = i.product_id)
    - (SELECT COALESCE(sum(quantity), 0) FROM sale_items si WHERE si.product_id = i.product_id);

\echo '==================== Премии сотрудников (init/08_staff_bonuses.sql) ===================='

\echo '--- proc_pay_bonus(01.11.2026)'
CALL proc_pay_bonus('2026-11-15');
SELECT eb.employee_id, e.full_name, eb.bonus_month, eb.checks_count, eb.revenue, eb.bonus_amount
FROM employee_bonus eb JOIN employees e USING (employee_id)
ORDER BY eb.bonus_amount DESC;

\echo '--- proc_kpi_before_bonus_temp(01.11.2026): расчёт совпадает с уже начисленной премией'
CALL proc_kpi_before_bonus_temp('2026-11-01');
SELECT employee_id, full_name, checks_count, revenue, avg_check, revenue_rank, projected_bonus, already_paid
FROM tmp_kpi_before_bonus;

\echo '==================== Контроль цен и скидок (init/09_price_discount_control.sql) ===================='

\echo '--- trg_price_audit: меняем розничную цену товара 1, затем «меняем» на ту же (не пишется)'
UPDATE products SET retail_price = 12490 WHERE product_id = 1;
UPDATE products SET retail_price = 12490 WHERE product_id = 1;
UPDATE products SET cost_price = 7500, retail_price = 12990 WHERE product_id = 1;
SELECT audit_id, product_id, old_cost_price, new_cost_price, old_retail_price, new_retail_price, changed_by
FROM product_price_audit ORDER BY audit_id;

\echo '--- proc_audit_discounts(01.09.2026, 30.11.2026)'
CALL proc_audit_discounts('2026-09-01', '2026-11-30');
SELECT * FROM tmp_discount_audit WHERE verdict <> 'OK' ORDER BY sale_id;
SELECT verdict = 'OK' AS is_ok, count(*) FROM tmp_discount_audit GROUP BY 1 ORDER BY 1;

\echo '==================== Загрузка продаж из файла (init/11_sales_import.sql) ===================='

\echo '--- staging_sales_import + proc_load_staging_sales()'
INSERT INTO staging_sales_import
    (receipt_no, sale_ts, customer_phone, employee_id, payment_method, sku, quantity, unit_price, discount)
VALUES
    -- корректный чек клиента из двух позиций, цена второй не указана — берётся розничная
    ('R-1001', '2026-11-29 12:30', '+79120000004', '2', 'card', 'TM-AD-010', '1', '2690', '0'),
    ('R-1001', '2026-11-29 12:30', '+79120000004', '2', 'card', 'CL-DM-004', '2', '',     ''),
    -- корректный анонимный чек
    ('R-1002', '2026-11-30 18:05', '',             '4', 'CASH', 'FT-DM-008', '1', '1490', '50'),
    -- ошибка: неизвестный SKU
    ('R-1003', '2026-11-30 19:00', '',             '3', 'card', 'NO-SUCH-SKU', '1', '', ''),
    -- ошибка: товара 14 на складе меньше 50 шт., первая позиция тоже откатывается
    ('R-1004', '2026-11-30 19:10', '+79120000001', '1', 'card', 'SH-AD-002', '1', '', ''),
    ('R-1004', '2026-11-30 19:10', '+79120000001', '1', 'card', 'WN-SL-014', '50', '', ''),
    -- ошибка: недопустимый способ оплаты
    ('R-1005', '2026-11-30 20:00', '',             '2', 'crypto', 'FT-TR-009', '1', '', '');
CALL proc_load_staging_sales();
SELECT receipt_no, count(*) AS lines, min(status) AS status, min(sale_id) AS sale_id, min(error_text) AS error_text
FROM staging_sales_import GROUP BY receipt_no ORDER BY receipt_no;
SELECT sale_id, sale_date, customer_name, payment_method, total_amount
FROM v_sale_full WHERE sale_id IN (SELECT sale_id FROM staging_sales_import WHERE status = 'loaded')
ORDER BY sale_id;

\echo '==================== Отчёты по продажам (init/10_sales_reports.sql) ===================='

\echo '--- proc_month_revenue_temp()'
CALL proc_month_revenue_temp();
SELECT * FROM tmp_month_revenue;

\echo '--- proc_top_products_temp(01.10.2026, 31.10.2026, 5)'
CALL proc_top_products_temp('2026-10-01', '2026-10-31', 5);
SELECT place, sku, product_name, units_sold, revenue, share_in_top_pct FROM tmp_top_products;

\echo '--- proc_compare_periods: сентябрь против октября 2026'
CALL proc_compare_periods('2026-09-01', '2026-09-30', '2026-10-01', '2026-10-31');
SELECT metric, value_1, value_2, diff, diff_pct FROM tmp_compare_periods;

\echo '--- mv_month_revenue до обновления (только тестовые данные из 12_seed_data.sql)'
SELECT * FROM mv_month_revenue ORDER BY month;
CALL proc_refresh_mv_month_revenue();

\echo '--- mv_month_revenue после REFRESH CONCURRENTLY'
\echo '    декабрь — чеки, оформленные тестом текущей датой; себестоимость считается'
\echo '    по текущей cost_price, поэтому после смены цены товара 1 она изменилась'
SELECT * FROM mv_month_revenue ORDER BY month;

\echo '==================== Отчёты по месяцам (reports/monthly_reports.sql) ===================='
\ir ../reports/monthly_reports.sql

RESET ROLE;


-- ============================================================================
-- Права ролей: что доступно и что запрещено
-- Сначала матрица прав из системного каталога, затем реальные попытки
-- от имени каждой роли (SET ROLE). Вспомогательная
--       функция pg_temp.try_sql выполняет команду и откатывает её изменения:
--       РАЗРЕШЕНО — команда прошла, ЗАПРЕЩЕНО — ошибка прав доступа.
--       Функция временная и исчезнет вместе с сеансом.
-- ============================================================================

\echo '==================== Права ролей: матрица прав на таблицы и представления ===================='
SELECT obj AS object,
       r.rolname AS role,
       concat_ws(',',
           CASE WHEN has_table_privilege(r.rolname, obj, 'SELECT') THEN 'S' END,
           CASE WHEN has_table_privilege(r.rolname, obj, 'INSERT') THEN 'I' END,
           CASE WHEN has_table_privilege(r.rolname, obj, 'UPDATE') THEN 'U' END,
           CASE WHEN has_table_privilege(r.rolname, obj, 'DELETE') THEN 'D' END) AS privileges
FROM unnest(ARRAY['products', 'employees', 'customers', 'sales', 'sale_items', 'inventory',
                  'suppliers', 'product_price_audit', 'v_sale_full', 'v_employee_kpi',
                  'mv_month_revenue']) AS obj
CROSS JOIN (SELECT rolname FROM pg_roles WHERE rolname IN ('admin_bd', 'seller', 'analyst')) r
ORDER BY obj, r.rolname;

\echo '==================== Права ролей: матрица прав на функции и процедуры ===================='
SELECT p.oid::regprocedure AS routine,
       has_function_privilege('admin_bd', p.oid, 'EXECUTE') AS admin_bd,
       has_function_privilege('seller',   p.oid, 'EXECUTE') AS seller,
       has_function_privilege('analyst',  p.oid, 'EXECUTE') AS analyst
FROM pg_proc p
WHERE p.pronamespace = 'public'::regnamespace
  AND (p.proname LIKE 'fn\_%' OR p.proname LIKE 'proc\_%')
ORDER BY p.prokind, p.proname;

CREATE FUNCTION pg_temp.try_sql(label text, cmd text)
RETURNS text
LANGUAGE plpgsql
AS $$
BEGIN
    BEGIN
        EXECUTE cmd;
        RAISE EXCEPTION USING ERRCODE = 'P0099';   -- откат изменений команды
    EXCEPTION
        WHEN SQLSTATE 'P0099' THEN
            RETURN format('%-10s %-12s %s', 'РАЗРЕШЕНО', current_user, label);
        WHEN insufficient_privilege THEN
            RETURN format('%-10s %-12s %s — %s', 'ЗАПРЕЩЕНО', current_user, label, SQLERRM);
    END;
END;
$$;
GRANT EXECUTE ON FUNCTION pg_temp.try_sql(text, text) TO PUBLIC;

\echo '==================== Права ролей: проверка от имени seller ===================='
SET ROLE seller;
SHOW search_path;
SELECT pg_temp.try_sql('SELECT products',              'SELECT * FROM products')
UNION ALL SELECT pg_temp.try_sql('SELECT employees',     'SELECT * FROM employees')
UNION ALL SELECT pg_temp.try_sql('INSERT customers',     $q$INSERT INTO customers (full_name, phone) VALUES ('Тест', '+70000000000')$q$)
UNION ALL SELECT pg_temp.try_sql('UPDATE inventory',     'UPDATE inventory SET reorder_level = reorder_level WHERE product_id = 1')
UNION ALL SELECT pg_temp.try_sql('CALL proc_make_sale',  $q$CALL proc_make_sale(1, 2, 'cash', '[{"product_id": 4, "quantity": 1}]')$q$)
UNION ALL SELECT pg_temp.try_sql('CALL proc_make_sale_safe', $q$CALL proc_make_sale_safe(NULL, 2, 'cash', '[{"product_id": 4, "quantity": 1}]')$q$)
UNION ALL SELECT pg_temp.try_sql('DELETE sales',         'DELETE FROM sales WHERE sale_id = 1')
UNION ALL SELECT pg_temp.try_sql('UPDATE products',      'UPDATE products SET retail_price = 1 WHERE product_id = 1')
UNION ALL SELECT pg_temp.try_sql('UPDATE employees',     'UPDATE employees SET salary = 1000000 WHERE employee_id = 3')
UNION ALL SELECT pg_temp.try_sql('SELECT suppliers',     'SELECT * FROM suppliers')
UNION ALL SELECT pg_temp.try_sql('SELECT v_employee_kpi','SELECT * FROM v_employee_kpi')
UNION ALL SELECT pg_temp.try_sql('fn_top_products',      $q$SELECT * FROM fn_top_products('2026-09-01', '2026-11-30', 3)$q$)
UNION ALL SELECT pg_temp.try_sql('CALL proc_restock',    'CALL proc_restock(1, 10)')
UNION ALL SELECT pg_temp.try_sql('CREATE TABLE',         'CREATE TABLE seller_tmp (id int)');
RESET ROLE;

\echo '==================== Права ролей: проверка от имени analyst ===================='
SET ROLE analyst;
SELECT pg_temp.try_sql('SELECT v_sale_full',           'SELECT * FROM v_sale_full')
UNION ALL SELECT pg_temp.try_sql('SELECT v_employee_kpi','SELECT * FROM v_employee_kpi')
UNION ALL SELECT pg_temp.try_sql('SELECT v_low_stock',   'SELECT * FROM v_low_stock')
UNION ALL SELECT pg_temp.try_sql('SELECT mv_month_revenue', 'SELECT * FROM mv_month_revenue')
UNION ALL SELECT pg_temp.try_sql('fn_revenue_by_category', $q$SELECT * FROM fn_revenue_by_category('2026-09-01', '2026-11-30')$q$)
UNION ALL SELECT pg_temp.try_sql('fn_customer_history',  'SELECT * FROM fn_customer_history(1)')
UNION ALL SELECT pg_temp.try_sql('SELECT sales',         'SELECT * FROM sales')
UNION ALL SELECT pg_temp.try_sql('SELECT employees',     'SELECT * FROM employees')
UNION ALL SELECT pg_temp.try_sql('UPDATE products',      'UPDATE products SET retail_price = 1 WHERE product_id = 1')
UNION ALL SELECT pg_temp.try_sql('CALL proc_make_sale',  $q$CALL proc_make_sale(1, 2, 'cash', '[{"product_id": 4, "quantity": 1}]')$q$)
UNION ALL SELECT pg_temp.try_sql('CALL proc_pay_bonus',  $q$CALL proc_pay_bonus('2026-11-01')$q$)
UNION ALL SELECT pg_temp.try_sql('REFRESH mv',           'REFRESH MATERIALIZED VIEW mv_month_revenue')
UNION ALL SELECT pg_temp.try_sql('CREATE TABLE',         'CREATE TABLE analyst_tmp (id int)');
\echo '--- Отчёт аналитика через функцию (данные базовых таблиц доступны только так)'
SELECT * FROM fn_payment_summary('2026-09-01', '2026-11-30');
RESET ROLE;

\echo '==================== Права ролей: проверка от имени admin_bd ===================='
SET ROLE admin_bd;
SELECT pg_temp.try_sql('SELECT employees',             'SELECT * FROM employees')
UNION ALL SELECT pg_temp.try_sql('DELETE sales',         'DELETE FROM sales WHERE sale_id = 1')
UNION ALL SELECT pg_temp.try_sql('UPDATE products',      'UPDATE products SET retail_price = retail_price WHERE product_id = 1')
UNION ALL SELECT pg_temp.try_sql('CREATE TABLE',         'CREATE TABLE admin_tmp (id int)')
UNION ALL SELECT pg_temp.try_sql('ALTER TABLE products', 'ALTER TABLE products ADD COLUMN tmp_col int')
UNION ALL SELECT pg_temp.try_sql('CREATE INDEX',         'CREATE INDEX idx_tmp ON customers(birth_date)')
UNION ALL SELECT pg_temp.try_sql('DROP VIEW',            'DROP VIEW v_low_stock CASCADE')
UNION ALL SELECT pg_temp.try_sql('CALL proc_pay_bonus',  $q$CALL proc_pay_bonus('2026-10-01')$q$)
UNION ALL SELECT pg_temp.try_sql('REFRESH mv',           'REFRESH MATERIALIZED VIEW mv_month_revenue');
RESET ROLE;

\echo '==================== Тестовый прогон завершён ===================='
