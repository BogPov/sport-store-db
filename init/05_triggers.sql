-- ============================================================================
-- Триггеры
-- Порядок срабатывания на sale_items (в PostgreSQL триггеры с одинаковым
-- моментом срабатывают в алфавитном порядке имён):
--   BEFORE: trg_block_inactive -> trg_check_stock
--   AFTER : trg_decrement_stock -> trg_recalc_sale_total
-- На sales: AFTER trg_bonus_after_payment (срабатывает после пересчёта суммы).
-- ============================================================================
SET ROLE admin_bd;


-- ============================================================================
-- ЭТАП 16: trg_recalc_sale_total — пересчёт sales.total_amount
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


-- ============================================================================
-- ЭТАП 17: trg_check_stock — запрет продажи при нехватке остатка
-- Срабатывает: BEFORE INSERT/UPDATE OF product_id, quantity на sale_items.
-- Действие: блокирует строку остатка (SELECT ... FOR UPDATE) и проверяет,
--           что товара хватает. Блокировка нужна, чтобы две параллельные
--           продажи не прошли проверку одновременно (см. этапы 37–38).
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


-- ============================================================================
-- ЭТАП 18: trg_decrement_stock — автосписание остатка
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
-- ЭТАП 19: trg_bonus_after_payment — начисление бонусов после оплаты
-- Правило: 1 балл за каждые полные 100 ₽ итоговой суммы чека (функция
--          fn_bonus_points). Анонимные чеки баллов не дают.
-- Журнал bonus_ledger хранит, сколько баллов уже начислено по каждому чеку.
--          Поэтому при пересчёте суммы начисляется только разница, а курсор
--          из этапа 28 видит, какие чеки ещё не обработаны.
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

-- Правило начисления в одном месте: используется триггером и курсором (этап 28)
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
-- ЭТАП 20: product_price_audit + trg_price_audit — аудит изменения цен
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
-- ЭТАП 21: trg_block_inactive — запрет продажи неактивного товара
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

-- Триггерные функции не вызываются напрямую, EXECUTE у PUBLIC не нужен
REVOKE ALL ON FUNCTION trg_recalc_sale_total_fn(), trg_check_stock_fn(),
                       trg_decrement_stock_fn(), trg_bonus_after_payment_fn(),
                       trg_price_audit_fn(), trg_block_inactive_fn()
FROM PUBLIC;

RESET ROLE;
