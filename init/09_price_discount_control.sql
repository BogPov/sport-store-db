-- ============================================================================
-- Контроль цен и скидок
-- Новая таблица: product_price_audit — история изменения цен товаров.
-- ============================================================================
SET ROLE admin_bd;


-- ============================================================================
-- product_price_audit + trg_price_audit — аудит изменения цен
-- Таблица хранит старые и новые закупочную и розничную цены, кто и когда
-- их изменил.
-- Срабатывает: AFTER UPDATE OF cost_price, retail_price на products, только
--              если хотя бы одна цена действительно изменилась.
-- ============================================================================
CREATE TABLE IF NOT EXISTS product_price_audit (
    audit_id         BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    product_id       INT NOT NULL REFERENCES products(product_id) ON DELETE CASCADE,
    old_cost_price   DECIMAL(10,2),
    new_cost_price   DECIMAL(10,2),
    old_retail_price DECIMAL(10,2),
    new_retail_price DECIMAL(10,2),
    changed_by       TEXT NOT NULL DEFAULT current_user,
    changed_at       TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_price_audit_product ON product_price_audit(product_id, changed_at);

COMMENT ON TABLE product_price_audit IS 'История изменения закупочных и розничных цен товаров';

CREATE OR REPLACE FUNCTION trg_price_audit_fn()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    INSERT INTO product_price_audit
        (product_id, old_cost_price, new_cost_price, old_retail_price, new_retail_price)
    VALUES
        (NEW.product_id, OLD.cost_price, NEW.cost_price, OLD.retail_price, NEW.retail_price);
    RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS trg_price_audit ON products;
CREATE TRIGGER trg_price_audit
AFTER UPDATE OF cost_price, retail_price ON products
FOR EACH ROW
WHEN (OLD.cost_price   IS DISTINCT FROM NEW.cost_price
   OR OLD.retail_price IS DISTINCT FROM NEW.retail_price)
EXECUTE FUNCTION trg_price_audit_fn();

COMMENT ON TRIGGER trg_price_audit ON products IS
    'Записывает изменение цен товара в product_price_audit';


-- ============================================================================
-- proc_audit_discounts(d1 date, d2 date) — аудит скидок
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


REVOKE ALL ON FUNCTION trg_price_audit_fn() FROM PUBLIC;
REVOKE ALL ON PROCEDURE proc_audit_discounts(date, date) FROM PUBLIC;

RESET ROLE;
