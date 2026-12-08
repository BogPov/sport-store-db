-- ============================================================================
-- Отчётные выборки по месяцам
-- Месяц везде — date_trunc('month', sale_date)::date (первое число месяца).
-- Сумма позиции: quantity * unit_price - discount. Себестоимость — по
-- текущей cost_price.
-- Запросы читают базовые таблицы, поэтому выполняются от admin_bd
-- (аналитику доступна та же информация через mv_month_revenue и функции).
-- ============================================================================


-- ============================================================================
-- Выручка по месяцам
-- Возвращает: месяц, выручку, нарастающий итог и изменение к прошлому месяцу.
-- ============================================================================
\echo '--- Выручка по месяцам'
SELECT
    date_trunc('month', s.sale_date)::date                                   AS month,
    sum(s.total_amount)                                                      AS revenue,
    sum(sum(s.total_amount)) OVER (ORDER BY date_trunc('month', s.sale_date)) AS revenue_running,
    round(100 * (sum(s.total_amount) - lag(sum(s.total_amount)) OVER w)
          / NULLIF(lag(sum(s.total_amount)) OVER w, 0), 2)                   AS growth_pct
FROM sales s
GROUP BY date_trunc('month', s.sale_date)
WINDOW w AS (ORDER BY date_trunc('month', s.sale_date))
ORDER BY month;


-- ============================================================================
-- Число чеков и средний чек по месяцам
-- Возвращает: месяц, число чеков, средний и медианный чек, максимальный чек.
-- ============================================================================
\echo '--- Число чеков и средний чек по месяцам'
SELECT
    date_trunc('month', s.sale_date)::date                          AS month,
    count(*)                                                        AS checks_count,
    round(avg(s.total_amount), 2)                                   AS avg_check,
    percentile_cont(0.5) WITHIN GROUP (ORDER BY s.total_amount)     AS median_check,
    max(s.total_amount)                                             AS max_check
FROM sales s
GROUP BY 1
ORDER BY 1;


-- ============================================================================
-- Выручка по категориям в разрезе месяцев
-- Возвращает: месяц, категорию, выручку и долю категории в выручке месяца.
-- ============================================================================
\echo '--- Выручка по категориям в разрезе месяцев'
WITH cat_month AS (
    SELECT
        date_trunc('month', s.sale_date)::date                      AS month,
        c.name                                                      AS category_name,
        sum(si.quantity * si.unit_price - COALESCE(si.discount, 0)) AS revenue
    FROM sales s
    JOIN sale_items si ON si.sale_id = s.sale_id
    JOIN products p    ON p.product_id = si.product_id
    JOIN categories c  ON c.category_id = p.category_id
    GROUP BY 1, 2
)
SELECT month,
       category_name,
       revenue,
       round(100 * revenue / sum(revenue) OVER (PARTITION BY month), 2) AS share_pct
FROM cat_month
ORDER BY month, revenue DESC;


-- ============================================================================
-- Топ-5 товаров каждого месяца (оконные функции)
-- ROW_NUMBER() нумерует товары внутри месяца (PARTITION BY month) по
-- убыванию выручки, внешний запрос оставляет первые пять.
-- Возвращает: месяц, место, товар, количество, выручку.
-- ============================================================================
\echo '--- Топ-5 товаров каждого месяца (оконные функции)'
WITH monthly AS (
    SELECT
        date_trunc('month', s.sale_date)::date                      AS month,
        p.product_id,
        p.name                                                      AS product_name,
        sum(si.quantity)                                            AS units_sold,
        sum(si.quantity * si.unit_price - COALESCE(si.discount, 0)) AS revenue
    FROM sales s
    JOIN sale_items si ON si.sale_id = s.sale_id
    JOIN products p    ON p.product_id = si.product_id
    GROUP BY 1, 2, 3
), ranked AS (
    SELECT m.*,
           row_number() OVER (PARTITION BY m.month
                              ORDER BY m.revenue DESC, m.units_sold DESC, m.product_id) AS place
    FROM monthly m
)
SELECT month, place, product_name, units_sold, revenue
FROM ranked
WHERE place <= 5
ORDER BY month, place;


-- ============================================================================
-- Новые и вернувшиеся клиенты по месяцам
-- Новый клиент — первая покупка в этом месяце; вернувшийся — покупал и
-- раньше. Анонимные чеки не учитываются.
-- Возвращает: месяц, число новых и вернувшихся клиентов, долю вернувшихся.
-- ============================================================================
\echo '--- Новые и вернувшиеся клиенты по месяцам'
WITH customer_months AS (
    SELECT DISTINCT s.customer_id, date_trunc('month', s.sale_date)::date AS month
    FROM sales s
    WHERE s.customer_id IS NOT NULL
), first_month AS (
    SELECT customer_id, min(month) AS first_month
    FROM customer_months
    GROUP BY customer_id
)
SELECT
    cm.month,
    count(*) FILTER (WHERE cm.month = fm.first_month) AS new_customers,
    count(*) FILTER (WHERE cm.month > fm.first_month) AS returning_customers,
    round(100.0 * count(*) FILTER (WHERE cm.month > fm.first_month) / count(*), 2) AS returning_pct
FROM customer_months cm
JOIN first_month fm USING (customer_id)
GROUP BY cm.month
ORDER BY cm.month;


-- ============================================================================
-- Выручка по сотрудникам по месяцам
-- Возвращает: месяц, сотрудника, чеки, выручку, средний чек и место
-- сотрудника в месяце.
-- ============================================================================
\echo '--- Выручка по сотрудникам по месяцам'
WITH emp_month AS (
    SELECT
        date_trunc('month', s.sale_date)::date AS month,
        e.employee_id,
        e.full_name                            AS employee_name,
        count(*)                               AS checks_count,
        sum(s.total_amount)                    AS revenue,
        round(avg(s.total_amount), 2)          AS avg_check
    FROM sales s
    JOIN employees e ON e.employee_id = s.employee_id
    GROUP BY 1, e.employee_id, e.full_name
)
SELECT month, employee_name, checks_count, revenue, avg_check,
       rank() OVER (PARTITION BY month ORDER BY revenue DESC) AS place
FROM emp_month
ORDER BY month, place;


-- ============================================================================
-- Маржа по месяцам
-- Возвращает: месяц, выручку, себестоимость, маржу в рублях и в процентах
-- от выручки.
-- ============================================================================
\echo '--- Маржа по месяцам'
SELECT
    date_trunc('month', s.sale_date)::date                              AS month,
    sum(si.quantity * si.unit_price - COALESCE(si.discount, 0))         AS revenue,
    sum(si.quantity * p.cost_price)                                     AS cost_amount,
    sum(si.quantity * si.unit_price - COALESCE(si.discount, 0)
        - si.quantity * p.cost_price)                                   AS margin,
    round(100 * sum(si.quantity * si.unit_price - COALESCE(si.discount, 0)
                    - si.quantity * p.cost_price)
          / NULLIF(sum(si.quantity * si.unit_price - COALESCE(si.discount, 0)), 0), 2) AS margin_pct
FROM sales s
JOIN sale_items si ON si.sale_id = s.sale_id
JOIN products p    ON p.product_id = si.product_id
GROUP BY 1
ORDER BY 1;
