-- ============================================================================
-- Загрузка продаж из внешнего файла
-- Новая таблица: staging_sales_import — промежуточная таблица для строк
-- выгрузки (например, из CSV кассы). Каждый чек загружается отдельно:
-- ошибочный чек помечается, остальные загружаются.
-- ============================================================================
SET ROLE admin_bd;


-- ============================================================================
-- staging_sales_import + proc_load_staging_sales() — загрузка продаж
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


REVOKE ALL ON PROCEDURE proc_load_staging_sales() FROM PUBLIC;

RESET ROLE;
