-- ============================================================================
-- Продажи: проверки позиций чека, списание остатка, сумма чека, оформление продажи
-- Триггеры на sale_items защищают данные при любом способе записи: через
-- процедуры, вручную или при загрузке из файла. Порядок срабатывания
-- (триггеры с одинаковым моментом срабатывают в алфавитном порядке имён):
--   BEFORE: trg_block_inactive -> trg_check_stock
--   AFTER : trg_decrement_stock -> trg_recalc_sale_total
-- После пересчёта суммы на sales срабатывает trg_bonus_after_payment
-- (файл 06_customer_bonuses.sql).
-- Процедуры proc_make_sale и proc_make_sale_safe — основной способ оформить
-- чек для продавца.
-- ============================================================================
SET ROLE admin_bd;


-- ----------------------------------------------------------------------------
-- Проверки позиций чека
-- ----------------------------------------------------------------------------

-- ============================================================================
-- trg_block_inactive — запрет продажи неактивного товара
-- Срабатывает: BEFORE INSERT/UPDATE OF product_id на sale_items.
-- Действие: если товар снят с продажи (is_active = FALSE или NULL) — ошибка.
--           Уже пробитые позиции снятого товара не блокируются: проверка идёт
--           только при добавлении товара в чек или замене товара в позиции.
-- ============================================================================
CREATE OR REPLACE FUNCTION trg_block_inactive_fn()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
    v_active boolean;
    v_name   varchar;
BEGIN
    IF TG_OP = 'UPDATE' AND NEW.product_id = OLD.product_id THEN
        RETURN NEW;
    END IF;

    SELECT p.is_active, p.name
    INTO v_active, v_name
    FROM products p
    WHERE p.product_id = NEW.product_id;

    IF NOT FOUND THEN
        RETURN NEW;   -- несуществующий товар отсечёт внешний ключ
    END IF;

    IF NOT COALESCE(v_active, FALSE) THEN
        RAISE EXCEPTION 'Товар «%» (product_id = %) снят с продажи', v_name, NEW.product_id
              USING ERRCODE = 'check_violation';
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_block_inactive ON sale_items;
CREATE TRIGGER trg_block_inactive
BEFORE INSERT OR UPDATE OF product_id ON sale_items
FOR EACH ROW
EXECUTE FUNCTION trg_block_inactive_fn();

COMMENT ON TRIGGER trg_block_inactive ON sale_items IS
    'Запрещает добавлять в чек товар, снятый с продажи';


-- ============================================================================
-- trg_check_stock — запрет продажи при нехватке остатка
-- Срабатывает: BEFORE INSERT/UPDATE OF product_id, quantity на sale_items.
-- Действие: блокирует строку остатка (SELECT ... FOR UPDATE) и проверяет,
--           что товара хватает. Блокировка нужна, чтобы две параллельные
--           продажи не прошли проверку одновременно (см. demo/race_last_item.sql).
--           При UPDATE того же товара проверяется только прирост количества.
-- Ошибка: «Недостаточно товара …», транзакция откатывается.
-- ============================================================================
CREATE OR REPLACE FUNCTION trg_check_stock_fn()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
    v_need  int;
    v_stock int;
BEGIN
    IF TG_OP = 'UPDATE' AND NEW.product_id = OLD.product_id THEN
        v_need := NEW.quantity - OLD.quantity;   -- старое количество уже списано
    ELSE
        v_need := NEW.quantity;
    END IF;

    IF v_need <= 0 THEN
        RETURN NEW;   -- количество уменьшили: проверять нечего
    END IF;

    SELECT i.quantity_on_hand
    INTO v_stock
    FROM inventory i
    WHERE i.product_id = NEW.product_id
    FOR UPDATE;

    v_stock := COALESCE(v_stock, 0);   -- нет записи в inventory = нет на складе

    IF v_stock < v_need THEN
        RAISE EXCEPTION 'Недостаточно товара (product_id = %): на складе %, требуется %',
                        NEW.product_id, v_stock, v_need
              USING ERRCODE = 'check_violation',
                    HINT = 'Уменьшите количество или пополните склад (proc_restock).';
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_check_stock ON sale_items;
CREATE TRIGGER trg_check_stock
BEFORE INSERT OR UPDATE OF product_id, quantity ON sale_items
FOR EACH ROW
EXECUTE FUNCTION trg_check_stock_fn();

COMMENT ON TRIGGER trg_check_stock ON sale_items IS
    'Запрещает продажу, если на складе не хватает товара';


-- ----------------------------------------------------------------------------
-- Списание остатка и пересчёт суммы чека
-- ----------------------------------------------------------------------------

-- ============================================================================
-- trg_decrement_stock — автосписание остатка
-- Срабатывает: AFTER INSERT/UPDATE OF product_id, quantity/DELETE на sale_items.
-- Действие: INSERT — списывает количество; DELETE — возвращает его на склад;
--           UPDATE — возвращает старое количество и списывает новое.
-- ============================================================================
CREATE OR REPLACE FUNCTION trg_decrement_stock_fn()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    -- Возврат старого количества (DELETE и UPDATE)
    IF TG_OP IN ('UPDATE', 'DELETE') THEN
        INSERT INTO inventory AS i (product_id, quantity_on_hand)
        VALUES (OLD.product_id, OLD.quantity)
        ON CONFLICT (product_id)
        DO UPDATE SET quantity_on_hand = i.quantity_on_hand + EXCLUDED.quantity_on_hand;
    END IF;

    -- Списание нового количества (INSERT и UPDATE).
    -- Наличие проверено в trg_check_stock, CHECK (quantity_on_hand >= 0)
    -- в таблице inventory остаётся последней линией защиты.
    IF TG_OP IN ('INSERT', 'UPDATE') THEN
        UPDATE inventory i
        SET quantity_on_hand = i.quantity_on_hand - NEW.quantity
        WHERE i.product_id = NEW.product_id;
    END IF;

    RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS trg_decrement_stock ON sale_items;
CREATE TRIGGER trg_decrement_stock
AFTER INSERT OR UPDATE OF product_id, quantity OR DELETE ON sale_items
FOR EACH ROW
EXECUTE FUNCTION trg_decrement_stock_fn();

COMMENT ON TRIGGER trg_decrement_stock ON sale_items IS
    'Списывает остаток при продаже и возвращает его при удалении позиции';


-- ============================================================================
-- trg_recalc_sale_total — пересчёт sales.total_amount
-- Срабатывает: AFTER INSERT/UPDATE/DELETE на sale_items, для каждой строки.
-- Действие: total_amount = сумма (quantity * unit_price - discount) по чеку.
--           При переносе позиции в другой чек пересчитываются оба чека.
-- ============================================================================
CREATE OR REPLACE FUNCTION trg_recalc_sale_total_fn()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
    v_sale_id int;
BEGIN
    FOR v_sale_id IN
        SELECT DISTINCT x
        FROM unnest(ARRAY[
                 CASE WHEN TG_OP IN ('INSERT', 'UPDATE') THEN NEW.sale_id END,
                 CASE WHEN TG_OP IN ('UPDATE', 'DELETE') THEN OLD.sale_id END
             ]) AS x
        WHERE x IS NOT NULL
    LOOP
        UPDATE sales s
        SET total_amount = t.total
        FROM (
            SELECT COALESCE(sum(si.quantity * si.unit_price - COALESCE(si.discount, 0)), 0) AS total
            FROM sale_items si
            WHERE si.sale_id = v_sale_id
        ) t
        WHERE s.sale_id = v_sale_id
          AND s.total_amount IS DISTINCT FROM t.total;
    END LOOP;

    RETURN NULL;   -- для AFTER-триггера результат не используется
END;
$$;

DROP TRIGGER IF EXISTS trg_recalc_sale_total ON sale_items;
CREATE TRIGGER trg_recalc_sale_total
AFTER INSERT OR UPDATE OR DELETE ON sale_items
FOR EACH ROW
EXECUTE FUNCTION trg_recalc_sale_total_fn();

COMMENT ON TRIGGER trg_recalc_sale_total ON sale_items IS
    'Пересчитывает sales.total_amount при изменении позиций чека';


-- ----------------------------------------------------------------------------
-- Оформление продажи
-- ----------------------------------------------------------------------------

-- ============================================================================
-- proc_make_sale — оформление продажи в одной транзакции
-- Параметры:
--   customer_id    — клиент (NULL — анонимный покупатель);
--   employee_id    — продавец;
--   payment_method — 'cash' | 'card' | 'online';
--   items          — JSON-массив позиций:
--                    [{"product_id": 1, "quantity": 2, "discount": 100}, ...]
--                    discount — скидка на позицию в рублях, необязательна;
--   new_sale_id    — INOUT, номер созданного чека.
-- Цена берётся из products.retail_price. Остаток, активность товара, сумма
-- чека и бонусы обрабатываются триггерами. Ошибка в любой
-- позиции откатывает всю продажу.
-- Строки остатков блокируются заранее в порядке product_id: две продажи
-- с одними товарами не попадут во взаимную блокировку (demo/deadlock.sql).
-- ============================================================================
CREATE OR REPLACE PROCEDURE proc_make_sale(
    customer_id    int,
    employee_id    int,
    payment_method text,
    items          jsonb,
    INOUT new_sale_id int DEFAULT NULL
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_item  record;
    v_price numeric;
    v_total numeric;
BEGIN
    IF items IS NULL OR jsonb_typeof(items) <> 'array' OR jsonb_array_length(items) = 0 THEN
        RAISE EXCEPTION 'Список позиций пуст или не является JSON-массивом';
    END IF;

    IF proc_make_sale.payment_method NOT IN ('cash', 'card', 'online') THEN
        RAISE EXCEPTION 'Недопустимый способ оплаты: %', proc_make_sale.payment_method;
    END IF;

    -- Блокируем остатки всех товаров чека в одном порядке
    PERFORM 1
    FROM inventory i
    WHERE i.product_id IN (SELECT (e ->> 'product_id')::int FROM jsonb_array_elements(items) e)
    ORDER BY i.product_id
    FOR UPDATE;

    INSERT INTO sales (customer_id, employee_id, payment_method)
    VALUES (proc_make_sale.customer_id, proc_make_sale.employee_id, proc_make_sale.payment_method)
    RETURNING sales.sale_id INTO new_sale_id;

    FOR v_item IN
        SELECT * FROM jsonb_to_recordset(items) AS x(product_id int, quantity int, discount numeric)
    LOOP
        IF v_item.product_id IS NULL OR v_item.quantity IS NULL OR v_item.quantity <= 0 THEN
            RAISE EXCEPTION 'Некорректная позиция: product_id = %, quantity = %',
                            v_item.product_id, v_item.quantity;
        END IF;

        SELECT p.retail_price INTO v_price
        FROM products p
        WHERE p.product_id = v_item.product_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Товар product_id = % не найден', v_item.product_id;
        END IF;

        INSERT INTO sale_items (sale_id, product_id, quantity, unit_price, discount)
        VALUES (new_sale_id, v_item.product_id, v_item.quantity, v_price,
                COALESCE(v_item.discount, 0));
    END LOOP;

    SELECT s.total_amount INTO v_total FROM sales s WHERE s.sale_id = new_sale_id;
    RAISE NOTICE 'Продажа № % оформлена, сумма чека % ₽', new_sale_id, v_total;
END;
$$;

COMMENT ON PROCEDURE proc_make_sale(int, int, text, jsonb, int) IS
    'Оформляет продажу с позициями из JSON в одной транзакции';


-- ============================================================================
-- proc_make_sale_safe — продажа с SAVEPOINT и откатом позиции
-- Параметры: те же, что у proc_make_sale, плюс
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


-- Права: триггерные функции не вызываются напрямую; продавец оформляет
-- продажи процедурами, PUBLIC ничего не получает.
REVOKE ALL ON FUNCTION trg_block_inactive_fn(), trg_check_stock_fn(),
                       trg_decrement_stock_fn(), trg_recalc_sale_total_fn()
FROM PUBLIC;
REVOKE ALL ON PROCEDURE proc_make_sale(int, int, text, jsonb, int),
                        proc_make_sale_safe(int, int, text, jsonb, int, int)
FROM PUBLIC;
GRANT EXECUTE ON PROCEDURE proc_make_sale(int, int, text, jsonb, int),
                           proc_make_sale_safe(int, int, text, jsonb, int, int)
TO seller;

RESET ROLE;
