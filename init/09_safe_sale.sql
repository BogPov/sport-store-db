-- ============================================================================
-- Оформление продажи с точками сохранения
-- ============================================================================
SET ROLE admin_bd;


-- ============================================================================
-- ЭТАП 42: proc_make_sale_safe — продажа с SAVEPOINT и откатом позиции
-- Параметры: те же, что у proc_make_sale (этап 22), плюс
--   INOUT new_sale_id   — номер чека;
--   INOUT skipped_items — сколько позиций не удалось оформить.
-- Действие: команда SAVEPOINT внутри PL/pgSQL запрещена. Её роль играет
--   блок BEGIN … EXCEPTION: на входе в блок PostgreSQL ставит неявную точку
--   сохранения, а при ошибке откатывается к ней (ROLLBACK TO SAVEPOINT).
--   Поэтому каждая позиция вставляется в своём блоке: ошибочная позиция
--   (нет остатка, товар снят с продажи, не найден, неверное количество)
--   откатывается и пропускается, остальные остаются в чеке.
--   Если не оформилась ни одна позиция, вся продажа отменяется.
-- Пример с явными SAVEPOINT в обычном SQL — в tests/run_tests.sql, раздел 42.
-- ============================================================================
CREATE OR REPLACE PROCEDURE proc_make_sale_safe(
    customer_id    int,
    employee_id    int,
    payment_method text,
    items          jsonb,
    INOUT new_sale_id   int DEFAULT NULL,
    INOUT skipped_items int DEFAULT NULL
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_item  record;
    v_price numeric;
    v_ok    int := 0;
    v_total numeric;
    v_msg   text;
BEGIN
    skipped_items := 0;

    IF items IS NULL OR jsonb_typeof(items) <> 'array' OR jsonb_array_length(items) = 0 THEN
        RAISE EXCEPTION 'Список позиций пуст или не является JSON-массивом';
    END IF;

    -- Остатки блокируются в порядке product_id, как в proc_make_sale
    PERFORM 1
    FROM inventory i
    WHERE i.product_id IN (SELECT (e ->> 'product_id')::int FROM jsonb_array_elements(items) e)
    ORDER BY i.product_id
    FOR UPDATE;

    INSERT INTO sales (customer_id, employee_id, payment_method)
    VALUES (proc_make_sale_safe.customer_id, proc_make_sale_safe.employee_id,
            proc_make_sale_safe.payment_method)
    RETURNING sales.sale_id INTO new_sale_id;

    FOR v_item IN
        SELECT * FROM jsonb_to_recordset(items) AS x(product_id int, quantity int, discount numeric)
    LOOP
        BEGIN   -- неявный SAVEPOINT
            IF v_item.quantity IS NULL OR v_item.quantity <= 0 THEN
                RAISE EXCEPTION 'некорректное количество %', v_item.quantity;
            END IF;

            SELECT p.retail_price INTO v_price FROM products p WHERE p.product_id = v_item.product_id;
            IF NOT FOUND THEN
                RAISE EXCEPTION 'товар не найден';
            END IF;

            INSERT INTO sale_items (sale_id, product_id, quantity, unit_price, discount)
            VALUES (new_sale_id, v_item.product_id, v_item.quantity, v_price,
                    COALESCE(v_item.discount, 0));

            v_ok := v_ok + 1;
        EXCEPTION WHEN OTHERS THEN   -- неявный ROLLBACK TO SAVEPOINT
            GET STACKED DIAGNOSTICS v_msg = MESSAGE_TEXT;
            skipped_items := skipped_items + 1;
            RAISE NOTICE 'Позиция product_id = % пропущена: %', v_item.product_id, v_msg;
        END;
    END LOOP;

    IF v_ok = 0 THEN
        RAISE EXCEPTION 'Ни одна позиция не оформлена, продажа отменена';
    END IF;

    SELECT s.total_amount INTO v_total FROM sales s WHERE s.sale_id = new_sale_id;
    RAISE NOTICE 'Продажа № % оформлена: позиций %, пропущено %, сумма % ₽',
                 new_sale_id, v_ok, skipped_items, v_total;
END;
$$;

COMMENT ON PROCEDURE proc_make_sale_safe(int, int, text, jsonb, int, int) IS
    'Оформляет продажу, пропуская ошибочные позиции (откат к точке сохранения)';

REVOKE ALL ON PROCEDURE proc_make_sale_safe(int, int, text, jsonb, int, int) FROM PUBLIC;
GRANT EXECUTE ON PROCEDURE proc_make_sale_safe(int, int, text, jsonb, int, int) TO seller;

RESET ROLE;
