-- ============================================================================
-- Табличные функции (отчёты)
-- Все функции: LANGUAGE sql, STABLE, SECURITY DEFINER.
-- SECURITY DEFINER нужен, потому что analyst не имеет доступа к базовым
-- таблицам: функция выполняется с правами владельца (admin_bd).
-- SET search_path закрывает подмену объектов через чужие схемы.
-- Период [d1; d2] включает обе границы: sale_date >= d1 AND sale_date < d2 + 1.
-- Если d1 > d2, функция вернёт пустой результат.
-- ============================================================================
SET ROLE admin_bd;


-- ============================================================================
-- ЭТАП 10: fn_revenue_by_category(d1 date, d2 date) — выручка по категориям
-- Параметры: d1, d2 — начало и конец периода.
-- Возвращает: категорию, число чеков, проданные единицы, выручку и долю
--             категории в выручке периода (%). Категории без продаж — с нулями.
-- ============================================================================
CREATE OR REPLACE FUNCTION fn_revenue_by_category(d1 date, d2 date)
RETURNS TABLE (
    category_id   int,
    category_name varchar,
    checks_count  bigint,
    units_sold    bigint,
    revenue       numeric,
    share_pct     numeric
)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
    WITH lines AS (
        SELECT p.category_id,
               si.sale_id,
               si.quantity,
               si.quantity * si.unit_price - COALESCE(si.discount, 0) AS line_total
        FROM sale_items si
        JOIN sales s    ON s.sale_id = si.sale_id
        JOIN products p ON p.product_id = si.product_id
        WHERE s.sale_date >= d1 AND s.sale_date < d2 + 1
    )
    SELECT c.category_id,
           c.name,
           count(DISTINCT l.sale_id),
           COALESCE(sum(l.quantity), 0),
           COALESCE(sum(l.line_total), 0),
           COALESCE(round(100 * sum(l.line_total)
                          / NULLIF(sum(sum(l.line_total)) OVER (), 0), 2), 0)
    FROM categories c
    LEFT JOIN lines l ON l.category_id = c.category_id
    GROUP BY c.category_id, c.name
    ORDER BY 5 DESC, c.name;
$$;

COMMENT ON FUNCTION fn_revenue_by_category(date, date) IS
    'Выручка, чеки, единицы и доля по категориям за период [d1; d2]';


-- ============================================================================
-- ЭТАП 11: fn_employee_sales(emp_id int, d1 date, d2 date)
-- Параметры: emp_id — сотрудник; d1, d2 — период.
-- Возвращает одну строку: сотрудник, число продаж, выручка, средний чек.
--            Если продаж не было — нули. Если сотрудника нет — пусто.
-- ============================================================================
CREATE OR REPLACE FUNCTION fn_employee_sales(emp_id int, d1 date, d2 date)
RETURNS TABLE (
    employee_id  int,
    full_name    varchar,
    sales_count  bigint,
    revenue      numeric,
    avg_check    numeric
)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
    SELECT e.employee_id,
           e.full_name,
           count(s.sale_id),
           COALESCE(sum(s.total_amount), 0),
           COALESCE(round(avg(s.total_amount), 2), 0)
    FROM employees e
    LEFT JOIN sales s
           ON s.employee_id = e.employee_id
          AND s.sale_date >= d1 AND s.sale_date < d2 + 1
    WHERE e.employee_id = emp_id
    GROUP BY e.employee_id, e.full_name;
$$;

COMMENT ON FUNCTION fn_employee_sales(int, date, date) IS
    'Число продаж, выручка и средний чек сотрудника за период';


-- ============================================================================
-- ЭТАП 12: fn_customer_history(cust_id int) — история покупок клиента
-- Параметры: cust_id — клиент.
-- Возвращает по одной строке на позицию чека: дата, номер чека, товар,
--            категория, количество, цена, скидка, сумма строки, оплата, продавец.
-- ============================================================================
CREATE OR REPLACE FUNCTION fn_customer_history(cust_id int)
RETURNS TABLE (
    sale_id        int,
    sale_date      timestamp,
    sku            varchar,
    product_name   varchar,
    category_name  varchar,
    quantity       int,
    unit_price     numeric,
    discount       numeric,
    line_total     numeric,
    payment_method varchar,
    employee_name  varchar
)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
    SELECT s.sale_id,
           s.sale_date,
           p.sku,
           p.name,
           c.name,
           si.quantity,
           si.unit_price,
           COALESCE(si.discount, 0),
           si.quantity * si.unit_price - COALESCE(si.discount, 0),
           s.payment_method,
           e.full_name
    FROM sales s
    JOIN sale_items si ON si.sale_id = s.sale_id
    JOIN products p    ON p.product_id = si.product_id
    JOIN categories c  ON c.category_id = p.category_id
    JOIN employees e   ON e.employee_id = s.employee_id
    WHERE s.customer_id = cust_id
    ORDER BY s.sale_date, s.sale_id, si.sale_item_id;
$$;

COMMENT ON FUNCTION fn_customer_history(int) IS
    'История покупок клиента по позициям чеков';


-- ============================================================================
-- ЭТАП 13: fn_low_stock() — остатки ниже порога
-- Параметры: нет.
-- Возвращает строки из v_low_stock и рекомендуемый объём заказа: столько,
--            чтобы остаток стал равен двум порогам дозаказа.
-- ============================================================================
CREATE OR REPLACE FUNCTION fn_low_stock()
RETURNS TABLE (
    product_id       int,
    sku              varchar,
    product_name     varchar,
    supplier_name    varchar,
    quantity_on_hand int,
    reorder_level    int,
    deficit          int,
    suggested_order  int
)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
    SELECT v.product_id,
           v.sku,
           v.product_name,
           v.supplier_name,
           v.quantity_on_hand,
           v.reorder_level,
           v.deficit,
           GREATEST(2 * v.reorder_level - v.quantity_on_hand, 1)
    FROM v_low_stock v
    ORDER BY v.deficit DESC, v.product_id;
$$;

COMMENT ON FUNCTION fn_low_stock() IS
    'Товары с остатком ниже порога и рекомендуемый объём заказа';


-- ============================================================================
-- ЭТАП 14: fn_top_products(d1 date, d2 date, n int) — топ-N товаров
-- Параметры: d1, d2 — период; n — сколько товаров вернуть.
-- Возвращает: место, товар, категорию, проданные единицы и выручку.
--            Сортировка по выручке, при равенстве — по количеству.
-- ============================================================================
CREATE OR REPLACE FUNCTION fn_top_products(d1 date, d2 date, n int)
RETURNS TABLE (
    place         bigint,
    product_id    int,
    sku           varchar,
    product_name  varchar,
    category_name varchar,
    units_sold    bigint,
    revenue       numeric
)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
    SELECT row_number() OVER (ORDER BY sum(si.quantity * si.unit_price - COALESCE(si.discount, 0)) DESC,
                                       sum(si.quantity) DESC, p.product_id),
           p.product_id,
           p.sku,
           p.name,
           c.name,
           sum(si.quantity),
           sum(si.quantity * si.unit_price - COALESCE(si.discount, 0))
    FROM sale_items si
    JOIN sales s      ON s.sale_id = si.sale_id
    JOIN products p   ON p.product_id = si.product_id
    JOIN categories c ON c.category_id = p.category_id
    WHERE s.sale_date >= d1 AND s.sale_date < d2 + 1
    GROUP BY p.product_id, p.sku, p.name, c.name
    ORDER BY 1
    LIMIT GREATEST(n, 0);
$$;

COMMENT ON FUNCTION fn_top_products(date, date, int) IS
    'Топ-N товаров по выручке за период';


-- ============================================================================
-- ЭТАП 15: fn_payment_summary(d1 date, d2 date) — сводка по способам оплаты
-- Параметры: d1, d2 — период.
-- Возвращает по каждому способу оплаты (cash, card, online — всегда три
--            строки): число чеков, выручку, средний чек, долю в выручке (%).
-- ============================================================================
CREATE OR REPLACE FUNCTION fn_payment_summary(d1 date, d2 date)
RETURNS TABLE (
    payment_method varchar,
    checks_count   bigint,
    revenue        numeric,
    avg_check      numeric,
    share_pct      numeric
)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
    SELECT pm.method::varchar,
           count(s.sale_id),
           COALESCE(sum(s.total_amount), 0),
           COALESCE(round(avg(s.total_amount), 2), 0),
           COALESCE(round(100 * sum(s.total_amount)
                          / NULLIF(sum(sum(s.total_amount)) OVER (), 0), 2), 0)
    FROM (VALUES ('cash'), ('card'), ('online')) AS pm(method)
    LEFT JOIN sales s
           ON s.payment_method = pm.method
          AND s.sale_date >= d1 AND s.sale_date < d2 + 1
    GROUP BY pm.method
    ORDER BY 3 DESC;
$$;

COMMENT ON FUNCTION fn_payment_summary(date, date) IS
    'Чеки, выручка, средний чек и доля по способам оплаты за период';


-- Права: аналитик вызывает все отчётные функции, PUBLIC — никакие
REVOKE ALL ON FUNCTION fn_revenue_by_category(date, date),
                       fn_employee_sales(int, date, date),
                       fn_customer_history(int),
                       fn_low_stock(),
                       fn_top_products(date, date, int),
                       fn_payment_summary(date, date)
FROM PUBLIC;

GRANT EXECUTE ON FUNCTION fn_revenue_by_category(date, date),
                          fn_employee_sales(int, date, date),
                          fn_customer_history(int),
                          fn_low_stock(),
                          fn_top_products(date, date, int),
                          fn_payment_summary(date, date)
TO analyst;

RESET ROLE;
