-- ============================================================================
-- Процедуры с явными курсорами
-- Во всех процедурах курсор объявляется в DECLARE, открывается OPEN,
-- строки читаются FETCH в цикле и курсор закрывается CLOSE.
-- ============================================================================
SET ROLE admin_bd;


-- ============================================================================
-- ЭТАП 28: proc_bonus_accrual() — начисление баллов курсором по продажам
-- Параметры: нет.
-- Действие: проходит курсором по чекам с клиентом, которых нет в журнале
--           bonus_ledger, то есть по которым баллы ещё не начислялись:
--           импорт с отключёнными триггерами, продажи до установки триггера.
--           По каждому чеку начисляет fn_bonus_points(total_amount) баллов
--           и записывает чек в журнал с source = 'cursor'. Чеки с нулём
--           баллов тоже попадают в журнал, чтобы не обрабатывать их повторно.
--           FOR UPDATE защищает чек от изменения во время начисления.
-- Выводит: число обработанных чеков и сумму начисленных баллов.
-- ============================================================================
CREATE OR REPLACE PROCEDURE proc_bonus_accrual()
LANGUAGE plpgsql
AS $$
DECLARE
    cur_sales CURSOR FOR
        SELECT s.sale_id, s.customer_id, s.total_amount
        FROM sales s
        WHERE s.customer_id IS NOT NULL
          AND NOT EXISTS (SELECT 1 FROM bonus_ledger bl WHERE bl.sale_id = s.sale_id)
        ORDER BY s.sale_id
        FOR UPDATE OF s;
    v_rec    record;
    v_points int;
    v_count  int := 0;
    v_total  int := 0;
BEGIN
    OPEN cur_sales;
    LOOP
        FETCH cur_sales INTO v_rec;
        EXIT WHEN NOT FOUND;

        v_points := fn_bonus_points(v_rec.total_amount);

        UPDATE customers c
        SET loyalty_points = COALESCE(c.loyalty_points, 0) + v_points
        WHERE c.customer_id = v_rec.customer_id;

        INSERT INTO bonus_ledger (sale_id, customer_id, points, source)
        VALUES (v_rec.sale_id, v_rec.customer_id, v_points, 'cursor');

        v_count := v_count + 1;
        v_total := v_total + v_points;
        RAISE NOTICE 'Чек № %: клиенту % начислено % балл(ов)', v_rec.sale_id, v_rec.customer_id, v_points;
    END LOOP;
    CLOSE cur_sales;

    RAISE NOTICE 'Обработано чеков: %, начислено баллов: %', v_count, v_total;
END;
$$;

COMMENT ON PROCEDURE proc_bonus_accrual() IS
    'Курсором начисляет баллы по чекам, которых нет в журнале bonus_ledger';


-- ============================================================================
-- ЭТАП 29: proc_audit_discounts(d1 date, d2 date) — аудит скидок
-- Параметры: d1, d2 — период проверки (включительно).
-- Действие: курсор с параметрами проходит по чекам периода и проверяет:
--   1) общая скидка по чеку больше 15 % от суммы без скидки;
--   2) скидка на позицию больше её стоимости;
--   3) скидка дана анонимному покупателю.
-- Результат: временная таблица tmp_discount_audit (по строке на чек со
--            скидкой) и NOTICE по каждому нарушению.
-- ============================================================================
CREATE OR REPLACE PROCEDURE proc_audit_discounts(d1 date, d2 date)
LANGUAGE plpgsql
AS $$
DECLARE
    c_limit_pct CONSTANT numeric := 15;
    cur_checks CURSOR (p_from date, p_to date) FOR
        SELECT s.sale_id,
               s.sale_date,
               s.customer_id,
               e.full_name                                                     AS employee_name,
               sum(si.quantity * si.unit_price)                                AS gross,
               sum(COALESCE(si.discount, 0))                                   AS discount,
               bool_or(COALESCE(si.discount, 0) > si.quantity * si.unit_price) AS line_overflow
        FROM sales s
        JOIN sale_items si ON si.sale_id = s.sale_id
        JOIN employees e   ON e.employee_id = s.employee_id
        WHERE s.sale_date >= p_from AND s.sale_date < p_to + 1
        GROUP BY s.sale_id, s.sale_date, s.customer_id, e.full_name
        HAVING sum(COALESCE(si.discount, 0)) > 0
        ORDER BY s.sale_id;
    v_rec     record;
    v_pct     numeric;
    v_verdict text;
    v_checked int := 0;
    v_bad     int := 0;
BEGIN
    DROP TABLE IF EXISTS tmp_discount_audit;
    CREATE TEMP TABLE tmp_discount_audit (
        sale_id       int,
        sale_date     timestamp,
        employee_name varchar,
        gross_amount  numeric,
        discount      numeric,
        discount_pct  numeric,
        verdict       text
    );

    OPEN cur_checks(d1, d2);
    LOOP
        FETCH cur_checks INTO v_rec;
        EXIT WHEN NOT FOUND;

        v_checked := v_checked + 1;
        v_pct := round(100 * v_rec.discount / NULLIF(v_rec.gross, 0), 2);

        v_verdict := concat_ws('; ',
            CASE WHEN v_pct > c_limit_pct   THEN format('скидка %s %% больше лимита %s %%', v_pct, c_limit_pct) END,
            CASE WHEN v_rec.line_overflow   THEN 'скидка на позицию больше её стоимости' END,
            CASE WHEN v_rec.customer_id IS NULL THEN 'скидка анонимному покупателю' END);

        IF v_verdict = '' THEN
            v_verdict := 'OK';
        ELSE
            v_bad := v_bad + 1;
            RAISE NOTICE 'Чек № % (%, продавец %): %',
                         v_rec.sale_id, to_char(v_rec.sale_date, 'DD.MM.YYYY'),
                         v_rec.employee_name, v_verdict;
        END IF;

        INSERT INTO tmp_discount_audit
        VALUES (v_rec.sale_id, v_rec.sale_date, v_rec.employee_name,
                v_rec.gross, v_rec.discount, v_pct, v_verdict);
    END LOOP;
    CLOSE cur_checks;

    RAISE NOTICE 'Проверено чеков со скидкой: %, с нарушениями: %. Результат в tmp_discount_audit',
                 v_checked, v_bad;
END;
$$;

COMMENT ON PROCEDURE proc_audit_discounts(date, date) IS
    'Курсором проверяет скидки в чеках периода, результат в tmp_discount_audit';


-- ============================================================================
-- ЭТАП 30: proc_customer_history_cursor(cust_id int) — история покупок
-- Параметры: cust_id — клиент.
-- Действие: курсор по позициям чеков клиента в хронологическом порядке.
--           Каждая позиция выводится через RAISE NOTICE с нарастающим итогом.
-- ============================================================================
CREATE OR REPLACE PROCEDURE proc_customer_history_cursor(cust_id int)
LANGUAGE plpgsql
AS $$
DECLARE
    cur_history CURSOR (p_cust int) FOR
        SELECT s.sale_id, s.sale_date, p.name AS product_name, si.quantity, si.unit_price,
               COALESCE(si.discount, 0) AS discount,
               si.quantity * si.unit_price - COALESCE(si.discount, 0) AS line_total
        FROM sales s
        JOIN sale_items si ON si.sale_id = s.sale_id
        JOIN products p    ON p.product_id = si.product_id
        WHERE s.customer_id = p_cust
        ORDER BY s.sale_date, s.sale_id, si.sale_item_id;
    v_rec     record;
    v_name    varchar;
    v_n       int := 0;
    v_running numeric := 0;
BEGIN
    SELECT c.full_name INTO v_name FROM customers c WHERE c.customer_id = cust_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Клиент customer_id = % не найден', cust_id;
    END IF;

    RAISE NOTICE '===== История покупок: % (№ %) =====', v_name, cust_id;

    OPEN cur_history(cust_id);
    LOOP
        FETCH cur_history INTO v_rec;
        EXIT WHEN NOT FOUND;

        v_n := v_n + 1;
        v_running := v_running + v_rec.line_total;
        RAISE NOTICE '%. % | чек № % | % × % шт. по % ₽, скидка % ₽ = % ₽ | итого %',
                     v_n, to_char(v_rec.sale_date, 'DD.MM.YYYY HH24:MI'), v_rec.sale_id,
                     v_rec.product_name, v_rec.quantity, v_rec.unit_price,
                     v_rec.discount, v_rec.line_total, v_running;
    END LOOP;
    CLOSE cur_history;

    IF v_n = 0 THEN
        RAISE NOTICE 'Покупок нет';
    ELSE
        RAISE NOTICE 'Всего позиций: %, сумма покупок: % ₽', v_n, v_running;
    END IF;
END;
$$;

COMMENT ON PROCEDURE proc_customer_history_cursor(int) IS
    'Построчно выводит историю покупок клиента через курсор';

REVOKE ALL ON PROCEDURE proc_bonus_accrual(),
                        proc_audit_discounts(date, date),
                        proc_customer_history_cursor(int)
FROM PUBLIC;

RESET ROLE;
