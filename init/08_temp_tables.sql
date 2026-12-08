-- ============================================================================
-- Временные таблицы и промежуточные результаты
-- Процедуры этапов 31–33 и 36 создают временные таблицы (CREATE TEMP TABLE).
-- Временная таблица видна только в текущем сеансе и удаляется при его
-- завершении. Повторный вызов пересоздаёт таблицу. Результат читается
-- обычным SELECT сразу после CALL в том же сеансе.
-- ============================================================================
SET ROLE admin_bd;


-- ============================================================================
-- ЭТАП 31: proc_month_revenue_temp() — temp-таблица месячной выручки
-- Параметры: нет.
-- Результат: tmp_month_revenue — месяц, число чеков, выручка, средний чек,
--            нарастающий итог и прирост к прошлому месяцу (%).
-- ============================================================================
CREATE OR REPLACE PROCEDURE proc_month_revenue_temp()
LANGUAGE plpgsql
AS $$
DECLARE
    v_rows int;
BEGIN
    DROP TABLE IF EXISTS tmp_month_revenue;

    CREATE TEMP TABLE tmp_month_revenue AS
    WITH m AS (
        SELECT date_trunc('month', s.sale_date)::date AS month,
               count(*)                               AS checks_count,
               sum(s.total_amount)                    AS revenue,
               round(avg(s.total_amount), 2)          AS avg_check
        FROM sales s
        GROUP BY 1
    )
    SELECT m.month,
           m.checks_count,
           m.revenue,
           m.avg_check,
           sum(m.revenue) OVER (ORDER BY m.month) AS revenue_running,
           round(100 * (m.revenue - lag(m.revenue) OVER (ORDER BY m.month))
                 / NULLIF(lag(m.revenue) OVER (ORDER BY m.month), 0), 2) AS growth_pct
    FROM m
    ORDER BY m.month;

    GET DIAGNOSTICS v_rows = ROW_COUNT;
    RAISE NOTICE 'tmp_month_revenue: % мес.', v_rows;
END;
$$;

COMMENT ON PROCEDURE proc_month_revenue_temp() IS
    'Создаёт временную таблицу tmp_month_revenue с выручкой по месяцам';


-- ============================================================================
-- ЭТАП 32: proc_top_products_temp(d1 date, d2 date, n int) — temp-таблица топ-N
-- Параметры: d1, d2 — период; n — размер топа.
-- Результат: tmp_top_products — результат fn_top_products и доля каждого
--            товара в выручке топа (%).
-- ============================================================================
CREATE OR REPLACE PROCEDURE proc_top_products_temp(d1 date, d2 date, n int)
LANGUAGE plpgsql
AS $$
DECLARE
    v_rows int;
BEGIN
    IF n IS NULL OR n <= 0 THEN
        RAISE EXCEPTION 'Размер топа должен быть больше нуля, передано %', n;
    END IF;

    DROP TABLE IF EXISTS tmp_top_products;

    CREATE TEMP TABLE tmp_top_products AS
    SELECT t.*,
           round(100 * t.revenue / NULLIF(sum(t.revenue) OVER (), 0), 2) AS share_in_top_pct
    FROM fn_top_products(d1, d2, n) t
    ORDER BY t.place;

    GET DIAGNOSTICS v_rows = ROW_COUNT;
    RAISE NOTICE 'tmp_top_products: % товаров за % — %', v_rows, d1, d2;
END;
$$;

COMMENT ON PROCEDURE proc_top_products_temp(date, date, int) IS
    'Создаёт временную таблицу tmp_top_products с топ-N товаров за период';


-- ============================================================================
-- ЭТАП 33: proc_kpi_before_bonus_temp(month date) — KPI перед начислением премии
-- Параметры: month — любая дата нужного месяца.
-- Результат: tmp_kpi_before_bonus — по каждому сотруднику: чеки, выручка,
--            средний чек, место по выручке, расчётная премия (fn_kpi_bonus)
--            и уже начисленная премия из employee_bonus. Таблицу удобно
--            проверить перед вызовом proc_pay_bonus.
-- ============================================================================
CREATE OR REPLACE PROCEDURE proc_kpi_before_bonus_temp(month date)
LANGUAGE plpgsql
AS $$
DECLARE
    v_from date := date_trunc('month', month)::date;
    v_to   date := (date_trunc('month', month) + interval '1 month')::date;
    v_rows int;
BEGIN
    DROP TABLE IF EXISTS tmp_kpi_before_bonus;

    CREATE TEMP TABLE tmp_kpi_before_bonus AS
    WITH kpi AS (
        SELECT e.employee_id,
               e.full_name,
               count(s.sale_id)                           AS checks_count,
               COALESCE(sum(s.total_amount), 0)           AS revenue,
               COALESCE(round(avg(s.total_amount), 2), 0) AS avg_check
        FROM employees e
        LEFT JOIN sales s
               ON s.employee_id = e.employee_id
              AND s.sale_date >= v_from AND s.sale_date < v_to
        GROUP BY e.employee_id, e.full_name
    ), ranked AS (
        SELECT k.*, rank() OVER (ORDER BY k.revenue DESC) AS revenue_rank
        FROM kpi k
    )
    SELECT v_from AS bonus_month,
           r.*,
           CASE WHEN r.checks_count > 0
                THEN fn_kpi_bonus(r.revenue, r.revenue_rank = 1) ELSE 0 END AS projected_bonus,
           eb.bonus_amount AS already_paid
    FROM ranked r
    LEFT JOIN employee_bonus eb
           ON eb.employee_id = r.employee_id AND eb.bonus_month = v_from
    ORDER BY r.revenue_rank, r.employee_id;

    GET DIAGNOSTICS v_rows = ROW_COUNT;
    RAISE NOTICE 'tmp_kpi_before_bonus за %: % сотрудников', to_char(v_from, 'MM.YYYY'), v_rows;
END;
$$;

COMMENT ON PROCEDURE proc_kpi_before_bonus_temp(date) IS
    'Создаёт временную таблицу tmp_kpi_before_bonus с KPI и расчётной премией';


-- ============================================================================
-- ЭТАП 34: staging_sales_import + proc_load_staging_sales() — загрузка продаж
-- staging_sales_import — промежуточная таблица для выгрузки из кассы или
--   файла (COPY). Поля текстовые: данные проверяются при загрузке, а не при
--   вставке. Одна строка — одна позиция. Позиции одного чека объединяет
--   receipt_no.
-- proc_load_staging_sales():
--   - берёт чеки со статусом 'new';
--   - каждый чек загружает в отдельном блоке BEGIN … EXCEPTION (неявная
--     точка сохранения): ошибка в одном чеке не мешает загрузке остальных;
--   - ищет клиента по телефону (пустой телефон — анонимный покупатель),
--     товар — по SKU; пустая цена — текущая розничная;
--   - срабатывают все триггеры (остаток, сумма, бонусы);
--   - помечает строки 'loaded' (с номером чека) или 'error' (с текстом ошибки).
-- ============================================================================
CREATE TABLE IF NOT EXISTS staging_sales_import (
    import_id      BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    receipt_no     TEXT NOT NULL,
    sale_ts        TEXT,
    customer_phone TEXT,
    employee_id    TEXT,
    payment_method TEXT,
    sku            TEXT,
    quantity       TEXT,
    unit_price     TEXT,
    discount       TEXT,
    status         VARCHAR(10) NOT NULL DEFAULT 'new' CHECK (status IN ('new', 'loaded', 'error')),
    sale_id        INT REFERENCES sales(sale_id) ON DELETE SET NULL,
    error_text     TEXT,
    loaded_at      TIMESTAMPTZ
);
CREATE INDEX IF NOT EXISTS idx_staging_status ON staging_sales_import(status, receipt_no);
COMMENT ON TABLE staging_sales_import IS 'Промежуточная таблица для загрузки продаж из внешних источников';

CREATE OR REPLACE PROCEDURE proc_load_staging_sales()
LANGUAGE plpgsql
AS $$
DECLARE
    v_receipt   text;
    v_head      record;
    v_line      record;
    v_sale_id   int;
    v_cust_id   int;
    v_prod      record;
    v_ok        int := 0;
    v_err       int := 0;
    v_msg       text;
BEGIN
    FOR v_receipt IN
        SELECT DISTINCT st.receipt_no FROM staging_sales_import st
        WHERE st.status = 'new' ORDER BY st.receipt_no
    LOOP
        BEGIN
            -- Шапка чека: поля должны совпадать во всех строках чека
            SELECT count(DISTINCT (st.sale_ts, st.customer_phone, st.employee_id, st.payment_method)) AS variants,
                   min(st.sale_ts) AS sale_ts, min(st.customer_phone) AS customer_phone,
                   min(st.employee_id) AS employee_id, min(st.payment_method) AS payment_method
            INTO v_head
            FROM staging_sales_import st
            WHERE st.receipt_no = v_receipt AND st.status = 'new';

            IF v_head.variants > 1 THEN
                RAISE EXCEPTION 'строки чека содержат разные дату, клиента, продавца или оплату';
            END IF;

            v_cust_id := NULL;
            IF NULLIF(trim(v_head.customer_phone), '') IS NOT NULL THEN
                SELECT c.customer_id INTO v_cust_id
                FROM customers c WHERE c.phone = trim(v_head.customer_phone);
                IF NOT FOUND THEN
                    RAISE EXCEPTION 'клиент с телефоном % не найден', v_head.customer_phone;
                END IF;
            END IF;

            INSERT INTO sales (sale_date, customer_id, employee_id, payment_method)
            VALUES (COALESCE(NULLIF(trim(v_head.sale_ts), '')::timestamp, now()::timestamp),
                    v_cust_id,
                    trim(v_head.employee_id)::int,
                    lower(trim(v_head.payment_method)))
            RETURNING sale_id INTO v_sale_id;

            FOR v_line IN
                SELECT st.* FROM staging_sales_import st
                WHERE st.receipt_no = v_receipt AND st.status = 'new'
                ORDER BY st.import_id
            LOOP
                SELECT p.product_id, p.retail_price INTO v_prod
                FROM products p WHERE p.sku = trim(v_line.sku);
                IF NOT FOUND THEN
                    RAISE EXCEPTION 'товар с SKU % не найден', v_line.sku;
                END IF;

                INSERT INTO sale_items (sale_id, product_id, quantity, unit_price, discount)
                VALUES (v_sale_id,
                        v_prod.product_id,
                        trim(v_line.quantity)::int,
                        COALESCE(NULLIF(trim(v_line.unit_price), '')::numeric, v_prod.retail_price),
                        COALESCE(NULLIF(trim(v_line.discount), '')::numeric, 0));
            END LOOP;

            UPDATE staging_sales_import st
            SET status = 'loaded', sale_id = v_sale_id, error_text = NULL, loaded_at = now()
            WHERE st.receipt_no = v_receipt AND st.status = 'new';

            v_ok := v_ok + 1;
        EXCEPTION WHEN OTHERS THEN
            -- Изменения этого чека уже откачены до неявной точки сохранения
            GET STACKED DIAGNOSTICS v_msg = MESSAGE_TEXT;
            UPDATE staging_sales_import st
            SET status = 'error', error_text = v_msg, loaded_at = now()
            WHERE st.receipt_no = v_receipt AND st.status = 'new';
            v_err := v_err + 1;
            RAISE NOTICE 'Чек % не загружен: %', v_receipt, v_msg;
        END;
    END LOOP;

    RAISE NOTICE 'Загрузка завершена: чеков загружено %, с ошибкой %', v_ok, v_err;
END;
$$;

COMMENT ON PROCEDURE proc_load_staging_sales() IS
    'Загружает чеки из staging_sales_import в sales/sale_items с проверками';


-- ============================================================================
-- ЭТАП 35: mv_month_revenue + proc_refresh_mv_month_revenue()
-- mv_month_revenue — материализованное представление: месяц, число чеков,
--   покупателей, проданных единиц, выручка, средний чек, себестоимость, маржа.
--   Данные хранятся физически, поэтому отчёт читается быстро, но устаревает
--   до REFRESH.
-- Уникальный индекс по month нужен для REFRESH … CONCURRENTLY: в этом режиме
--   представление обновляется и при этом остаётся доступным для чтения.
-- proc_refresh_mv_month_revenue(use_concurrently boolean DEFAULT TRUE) —
--   обновляет представление. Если оно ещё не заполнено, выполняется обычный
--   REFRESH, потому что CONCURRENTLY требует заполненного представления.
-- ============================================================================
DROP MATERIALIZED VIEW IF EXISTS mv_month_revenue;
CREATE MATERIALIZED VIEW mv_month_revenue AS
WITH lines AS (
    SELECT date_trunc('month', s.sale_date)::date AS month,
           sum(si.quantity)                       AS units,
           sum(si.quantity * p.cost_price)        AS cost_amount
    FROM sales s
    JOIN sale_items si ON si.sale_id = s.sale_id
    JOIN products p    ON p.product_id = si.product_id
    GROUP BY 1
), checks AS (
    SELECT date_trunc('month', s.sale_date)::date AS month,
           count(*)                               AS checks_count,
           count(DISTINCT s.customer_id)          AS customers_count,
           sum(s.total_amount)                    AS revenue,
           round(avg(s.total_amount), 2)          AS avg_check
    FROM sales s
    GROUP BY 1
)
SELECT c.month,
       c.checks_count,
       c.customers_count,
       COALESCE(l.units, 0)                  AS units_sold,
       c.revenue,
       c.avg_check,
       COALESCE(l.cost_amount, 0)            AS cost_amount,
       c.revenue - COALESCE(l.cost_amount, 0) AS margin
FROM checks c
LEFT JOIN lines l ON l.month = c.month
ORDER BY c.month
WITH DATA;

CREATE UNIQUE INDEX uq_mv_month_revenue_month ON mv_month_revenue(month);

COMMENT ON MATERIALIZED VIEW mv_month_revenue IS
    'Материализованная месячная сводка: чеки, покупатели, выручка, маржа';

CREATE OR REPLACE PROCEDURE proc_refresh_mv_month_revenue(use_concurrently boolean DEFAULT TRUE)
LANGUAGE plpgsql
AS $$
DECLARE
    v_populated boolean;
    v_started   timestamptz := clock_timestamp();
BEGIN
    SELECT m.ispopulated INTO v_populated
    FROM pg_matviews m
    WHERE m.schemaname = 'public' AND m.matviewname = 'mv_month_revenue';

    IF use_concurrently AND v_populated THEN
        REFRESH MATERIALIZED VIEW CONCURRENTLY mv_month_revenue;
    ELSE
        REFRESH MATERIALIZED VIEW mv_month_revenue;
    END IF;

    RAISE NOTICE 'mv_month_revenue обновлено (%), заняло % мс',
                 CASE WHEN use_concurrently AND v_populated THEN 'CONCURRENTLY' ELSE 'обычный режим' END,
                 round(extract(epoch FROM clock_timestamp() - v_started) * 1000);
END;
$$;

COMMENT ON PROCEDURE proc_refresh_mv_month_revenue(boolean) IS
    'Обновляет mv_month_revenue (по умолчанию CONCURRENTLY)';


-- ============================================================================
-- ЭТАП 36: proc_compare_periods(d1, d2, d3, d4) — сравнение двух периодов
-- Параметры: [d1; d2] — первый период, [d3; d4] — второй (включительно).
-- Результат: tmp_compare_periods — по строке на показатель: значение в
--            первом и втором периоде, разница и изменение в %.
--            Показатели: выручка, число чеков, средний чек, проданные единицы,
--            сумма скидок, маржа, число покупателей.
-- ============================================================================
CREATE OR REPLACE PROCEDURE proc_compare_periods(d1 date, d2 date, d3 date, d4 date)
LANGUAGE plpgsql
AS $$
BEGIN
    IF d1 > d2 OR d3 > d4 THEN
        RAISE EXCEPTION 'Начало периода позже его конца: [%; %], [%; %]', d1, d2, d3, d4;
    END IF;

    DROP TABLE IF EXISTS tmp_compare_periods;

    CREATE TEMP TABLE tmp_compare_periods AS
    WITH periods AS (
        SELECT 1 AS period_no, d1 AS date_from, d2 AS date_to
        UNION ALL
        SELECT 2, d3, d4
    ), sale_stats AS (
        SELECT pr.period_no,
               count(s.sale_id)                           AS checks_count,
               COALESCE(sum(s.total_amount), 0)           AS revenue,
               COALESCE(round(avg(s.total_amount), 2), 0) AS avg_check,
               count(DISTINCT s.customer_id)              AS customers_count
        FROM periods pr
        LEFT JOIN sales s ON s.sale_date >= pr.date_from AND s.sale_date < pr.date_to + 1
        GROUP BY pr.period_no
    ), line_stats AS (
        SELECT pr.period_no,
               COALESCE(sum(si.quantity), 0)                 AS units_sold,
               COALESCE(sum(COALESCE(si.discount, 0)), 0)    AS discount_sum,
               COALESCE(sum(si.quantity * p.cost_price), 0)  AS cost_amount
        FROM periods pr
        LEFT JOIN sales s       ON s.sale_date >= pr.date_from AND s.sale_date < pr.date_to + 1
        LEFT JOIN sale_items si ON si.sale_id = s.sale_id
        LEFT JOIN products p    ON p.product_id = si.product_id
        GROUP BY pr.period_no
    ), metrics AS (
        SELECT ss.period_no, m.ord, m.metric, m.value
        FROM sale_stats ss
        JOIN line_stats ls USING (period_no)
        CROSS JOIN LATERAL (VALUES
            (1, 'Выручка, ₽',           ss.revenue::numeric),
            (2, 'Число чеков',          ss.checks_count::numeric),
            (3, 'Средний чек, ₽',       ss.avg_check::numeric),
            (4, 'Продано единиц',       ls.units_sold::numeric),
            (5, 'Сумма скидок, ₽',      ls.discount_sum::numeric),
            (6, 'Маржа, ₽',             (ss.revenue - ls.cost_amount)::numeric),
            (7, 'Покупателей с бонусной картой', ss.customers_count::numeric)
        ) AS m(ord, metric, value)
    )
    SELECT m1.ord,
           m1.metric,
           format('%s — %s', to_char(d1, 'DD.MM.YYYY'), to_char(d2, 'DD.MM.YYYY')) AS period_1,
           m1.value                                                              AS value_1,
           format('%s — %s', to_char(d3, 'DD.MM.YYYY'), to_char(d4, 'DD.MM.YYYY')) AS period_2,
           m2.value                                                              AS value_2,
           m2.value - m1.value                                                   AS diff,
           round(100 * (m2.value - m1.value) / NULLIF(m1.value, 0), 2)           AS diff_pct
    FROM metrics m1
    JOIN metrics m2 ON m2.ord = m1.ord AND m2.period_no = 2
    WHERE m1.period_no = 1
    ORDER BY m1.ord;

    RAISE NOTICE 'tmp_compare_periods: [% — %] против [% — %]', d1, d2, d3, d4;
END;
$$;

COMMENT ON PROCEDURE proc_compare_periods(date, date, date, date) IS
    'Создаёт временную таблицу tmp_compare_periods со сравнением двух периодов';


-- Права: materialized view читает аналитик, процедуры — только admin_bd
GRANT SELECT ON mv_month_revenue TO analyst;

REVOKE ALL ON PROCEDURE proc_month_revenue_temp(),
                        proc_top_products_temp(date, date, int),
                        proc_kpi_before_bonus_temp(date),
                        proc_load_staging_sales(),
                        proc_refresh_mv_month_revenue(boolean),
                        proc_compare_periods(date, date, date, date)
FROM PUBLIC;

RESET ROLE;
