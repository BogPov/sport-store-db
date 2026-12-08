-- ============================================================================
-- Клиенты: бонусные баллы, история покупок, отчёт по клиенту
-- Баллы начисляются триггером при оплате чека. Процедура с курсором
-- proc_bonus_accrual догоняет чеки, по которым баллы не начислены
-- (например, если триггер был отключён).
-- Новая таблица: bonus_ledger — журнал начисленных баллов.
-- ============================================================================
SET ROLE admin_bd;


-- ----------------------------------------------------------------------------
-- Начисление бонусных баллов
-- ----------------------------------------------------------------------------

-- ============================================================================
-- trg_bonus_after_payment — начисление бонусов после оплаты
-- Правило: 1 балл за каждые полные 100 ₽ итоговой суммы чека (функция
--          fn_bonus_points). Анонимные чеки баллов не дают.
-- Журнал bonus_ledger хранит, сколько баллов уже начислено по каждому чеку.
--          Поэтому при пересчёте суммы начисляется только разница, а курсор
--          proc_bonus_accrual видит, какие чеки ещё не обработаны.
-- Срабатывает: AFTER INSERT/UPDATE OF total_amount, customer_id на sales.
--          Сумма чека меняется триггером trg_recalc_sale_total после каждой
--          позиции, поэтому баллы всегда соответствуют оплаченной сумме.
-- SECURITY DEFINER: продавец не имеет прав на bonus_ledger, а триггер
--          срабатывает от его имени.
-- ============================================================================

-- Журнал начисленных баллов
CREATE TABLE IF NOT EXISTS bonus_ledger (
    sale_id     INT PRIMARY KEY REFERENCES sales(sale_id) ON DELETE CASCADE,
    customer_id INT NOT NULL REFERENCES customers(customer_id) ON DELETE CASCADE,
    points      INT NOT NULL CHECK (points >= 0),
    source      VARCHAR(10) NOT NULL DEFAULT 'trigger' CHECK (source IN ('trigger', 'cursor')),
    accrued_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

COMMENT ON TABLE bonus_ledger IS 'Журнал бонусных баллов, начисленных по чекам';

-- Правило начисления в одном месте: используется триггером и proc_bonus_accrual
CREATE OR REPLACE FUNCTION fn_bonus_points(amount numeric)
RETURNS int
LANGUAGE sql IMMUTABLE
AS $$
    SELECT GREATEST(floor(COALESCE(amount, 0) / 100), 0)::int;
$$;

COMMENT ON FUNCTION fn_bonus_points(numeric) IS
    'Бонусные баллы за сумму чека: 1 балл за каждые полные 100 ₽';

CREATE OR REPLACE FUNCTION trg_bonus_after_payment_fn()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_old_customer int;
    v_old_points   int;
    v_new_points   int;
BEGIN
    v_new_points := CASE WHEN NEW.customer_id IS NULL THEN 0
                         ELSE fn_bonus_points(NEW.total_amount) END;

    SELECT bl.customer_id, bl.points
    INTO v_old_customer, v_old_points
    FROM bonus_ledger bl
    WHERE bl.sale_id = NEW.sale_id
    FOR UPDATE;

    -- Ничего не изменилось — выходим без лишних записей
    IF FOUND AND v_old_customer = NEW.customer_id AND v_old_points = v_new_points THEN
        RETURN NULL;
    END IF;
    IF NOT FOUND AND NEW.customer_id IS NULL THEN
        RETURN NULL;
    END IF;

    -- Отменяем прежнее начисление по этому чеку
    IF FOUND THEN
        UPDATE customers c
        SET loyalty_points = GREATEST(COALESCE(c.loyalty_points, 0) - v_old_points, 0)
        WHERE c.customer_id = v_old_customer;
    END IF;

    IF NEW.customer_id IS NULL THEN
        DELETE FROM bonus_ledger WHERE sale_id = NEW.sale_id;
        RETURN NULL;
    END IF;

    -- Начисляем баллы по текущей сумме чека
    UPDATE customers c
    SET loyalty_points = COALESCE(c.loyalty_points, 0) + v_new_points
    WHERE c.customer_id = NEW.customer_id;

    INSERT INTO bonus_ledger AS bl (sale_id, customer_id, points, source)
    VALUES (NEW.sale_id, NEW.customer_id, v_new_points, 'trigger')
    ON CONFLICT (sale_id) DO UPDATE
        SET customer_id = EXCLUDED.customer_id,
            points      = EXCLUDED.points,
            accrued_at  = now();

    RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS trg_bonus_after_payment ON sales;
CREATE TRIGGER trg_bonus_after_payment
AFTER INSERT OR UPDATE OF total_amount, customer_id ON sales
FOR EACH ROW
EXECUTE FUNCTION trg_bonus_after_payment_fn();

COMMENT ON TRIGGER trg_bonus_after_payment ON sales IS
    'Начисляет клиенту бонусные баллы по итоговой сумме чека';


-- ============================================================================
-- proc_bonus_accrual() — начисление баллов курсором по продажам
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


-- ----------------------------------------------------------------------------
-- Отчёты по клиенту
-- ----------------------------------------------------------------------------

-- ============================================================================
-- proc_customer_report(cust_id int) — отчёт по клиенту
-- Параметры: cust_id — клиент.
-- Выводит через RAISE NOTICE: ФИО, контакты, дату регистрации, бонусные
--         баллы, число покупок, сумму покупок, средний чек, первую и
--         последнюю покупку, любимую категорию.
-- ============================================================================
CREATE OR REPLACE PROCEDURE proc_customer_report(cust_id int)
LANGUAGE plpgsql
AS $$
DECLARE
    v_cust     customers%ROWTYPE;
    v_checks   bigint;
    v_sum      numeric;
    v_avg      numeric;
    v_first    timestamp;
    v_last     timestamp;
    v_category text;
BEGIN
    SELECT * INTO v_cust FROM customers c WHERE c.customer_id = cust_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Клиент customer_id = % не найден', cust_id;
    END IF;

    SELECT count(*), COALESCE(sum(s.total_amount), 0), round(avg(s.total_amount), 2),
           min(s.sale_date), max(s.sale_date)
    INTO v_checks, v_sum, v_avg, v_first, v_last
    FROM sales s
    WHERE s.customer_id = cust_id;

    SELECT c.name INTO v_category
    FROM sales s
    JOIN sale_items si ON si.sale_id = s.sale_id
    JOIN products p    ON p.product_id = si.product_id
    JOIN categories c  ON c.category_id = p.category_id
    WHERE s.customer_id = cust_id
    GROUP BY c.name
    ORDER BY sum(si.quantity * si.unit_price - COALESCE(si.discount, 0)) DESC
    LIMIT 1;

    RAISE NOTICE '===== Отчёт по клиенту № % =====', v_cust.customer_id;
    RAISE NOTICE 'ФИО: %', v_cust.full_name;
    RAISE NOTICE 'Телефон: %, e-mail: %', COALESCE(v_cust.phone, '—'), COALESCE(v_cust.email, '—');
    RAISE NOTICE 'Дата регистрации: %', to_char(v_cust.registration_date, 'DD.MM.YYYY');
    RAISE NOTICE 'Бонусные баллы: %', COALESCE(v_cust.loyalty_points, 0);
    RAISE NOTICE 'Покупок: %, на сумму % ₽, средний чек % ₽', v_checks, v_sum, COALESCE(v_avg, 0);
    RAISE NOTICE 'Первая покупка: %, последняя: %',
                 COALESCE(to_char(v_first, 'DD.MM.YYYY'), '—'),
                 COALESCE(to_char(v_last, 'DD.MM.YYYY'), '—');
    RAISE NOTICE 'Любимая категория: %', COALESCE(v_category, '—');
END;
$$;

COMMENT ON PROCEDURE proc_customer_report(int) IS
    'Выводит сводный отчёт по клиенту через RAISE NOTICE';


-- ============================================================================
-- proc_customer_history_cursor(cust_id int) — история покупок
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


REVOKE ALL ON FUNCTION trg_bonus_after_payment_fn() FROM PUBLIC;
REVOKE ALL ON PROCEDURE proc_bonus_accrual(),
                        proc_customer_report(int),
                        proc_customer_history_cursor(int)
FROM PUBLIC;

RESET ROLE;
