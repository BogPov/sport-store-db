-- ============================================================================
-- Склад: поступления, пересчёт остатков, заказы поставщикам
-- Новые таблицы: stock_receipts — журнал поступлений, supplier_orders —
-- заказы поставщикам. Остаток в inventory всегда можно проверить:
-- сумма поступлений минус сумма проданного (proc_recalc_inventory).
-- Параметры названы как столбцы (product_id), поэтому внутри тела к ним
-- обращаются через имя процедуры: proc_restock.product_id.
-- ============================================================================
SET ROLE admin_bd;


-- ----------------------------------------------------------------------------
-- Таблицы склада
-- ----------------------------------------------------------------------------

-- Журнал поступлений на склад. Вместе с sale_items это источник истины
-- для пересчёта остатков (proc_recalc_inventory).
CREATE TABLE IF NOT EXISTS stock_receipts (
    receipt_id  BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    product_id  INT NOT NULL REFERENCES products(product_id) ON DELETE CASCADE,
    quantity    INT NOT NULL CHECK (quantity > 0),
    received_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_stock_receipts_product ON stock_receipts(product_id);
COMMENT ON TABLE stock_receipts IS 'Журнал поступлений товара на склад';

-- Заказы поставщикам (proc_order_supplier). Одна строка — один товар в заказе.
CREATE TABLE IF NOT EXISTS supplier_orders (
    order_id    BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    supplier_id INT NOT NULL REFERENCES suppliers(supplier_id),
    product_id  INT NOT NULL REFERENCES products(product_id),
    quantity    INT NOT NULL CHECK (quantity > 0),
    status      VARCHAR(20) NOT NULL DEFAULT 'new'
                CHECK (status IN ('new', 'received', 'cancelled')),
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    received_at TIMESTAMPTZ
);
-- По одному товару может быть только один открытый заказ
CREATE UNIQUE INDEX IF NOT EXISTS uq_supplier_orders_open
    ON supplier_orders(product_id) WHERE status = 'new';
COMMENT ON TABLE supplier_orders IS 'Заказы поставщикам по товарам, требующим дозаказа';


-- ============================================================================
-- proc_restock(product_id int, qty int) — пополнение склада
-- Параметры: product_id — товар; qty — количество (> 0).
-- Действие: увеличивает остаток (создаёт запись inventory, если её нет),
--           ставит дату пополнения, пишет поступление в stock_receipts,
--           закрывает открытый заказ поставщику по этому товару.
-- ============================================================================
CREATE OR REPLACE PROCEDURE proc_restock(product_id int, qty int)
LANGUAGE plpgsql
AS $$
DECLARE
    v_new_qty int;
BEGIN
    IF qty IS NULL OR qty <= 0 THEN
        RAISE EXCEPTION 'Количество пополнения должно быть больше нуля, передано %', qty;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM products p WHERE p.product_id = proc_restock.product_id) THEN
        RAISE EXCEPTION 'Товар product_id = % не найден', proc_restock.product_id;
    END IF;

    INSERT INTO inventory AS i (product_id, quantity_on_hand, last_restock_date)
    VALUES (proc_restock.product_id, qty, current_date)
    -- ON CONFLICT (product_id) здесь неоднозначен из-за параметра product_id,
    -- поэтому конфликт указан через имя первичного ключа
    ON CONFLICT ON CONSTRAINT inventory_pkey DO UPDATE
        SET quantity_on_hand  = i.quantity_on_hand + EXCLUDED.quantity_on_hand,
            last_restock_date = current_date
    RETURNING i.quantity_on_hand INTO v_new_qty;

    INSERT INTO stock_receipts (product_id, quantity)
    VALUES (proc_restock.product_id, qty);

    UPDATE supplier_orders so
    SET status = 'received', received_at = now()
    WHERE so.product_id = proc_restock.product_id AND so.status = 'new';

    RAISE NOTICE 'Товар % пополнен на % шт., остаток % шт.', proc_restock.product_id, qty, v_new_qty;
END;
$$;

COMMENT ON PROCEDURE proc_restock(int, int) IS
    'Пополняет склад, записывает поступление и закрывает заказ поставщику';


-- ============================================================================
-- proc_recalc_inventory() — пересчёт остатков
-- Параметры: нет.
-- Действие: остаток = сумма поступлений (stock_receipts) − сумма продаж
--           (sale_items). Создаёт недостающие записи inventory, исправляет
--           расхождения и обновляет дату последнего поступления.
--           На время пересчёта inventory блокируется от параллельных продаж.
-- Выводит: число исправленных товаров и предупреждения, если продано
--          больше, чем поступило.
-- ============================================================================
CREATE OR REPLACE PROCEDURE proc_recalc_inventory()
LANGUAGE plpgsql
AS $$
DECLARE
    v_created int;
    v_fixed   int;
    v_rec     record;
BEGIN
    -- SHARE ROW EXCLUSIVE: чтение разрешено, изменения остатков ждут
    LOCK TABLE inventory IN SHARE ROW EXCLUSIVE MODE;

    INSERT INTO inventory (product_id, quantity_on_hand)
    SELECT p.product_id, 0
    FROM products p
    WHERE NOT EXISTS (SELECT 1 FROM inventory i WHERE i.product_id = p.product_id);
    GET DIAGNOSTICS v_created = ROW_COUNT;

    CREATE TEMP TABLE IF NOT EXISTS tmp_inventory_calc (
        product_id   int PRIMARY KEY,
        expected_qty int,
        last_receipt date
    ) ON COMMIT DROP;
    TRUNCATE tmp_inventory_calc;

    INSERT INTO tmp_inventory_calc
    SELECT p.product_id,
           COALESCE(r.qty, 0) - COALESCE(s.qty, 0),
           r.last_receipt
    FROM products p
    LEFT JOIN (SELECT sr.product_id, sum(sr.quantity) AS qty, max(sr.received_at)::date AS last_receipt
               FROM stock_receipts sr GROUP BY sr.product_id) r ON r.product_id = p.product_id
    LEFT JOIN (SELECT si.product_id, sum(si.quantity) AS qty
               FROM sale_items si GROUP BY si.product_id) s ON s.product_id = p.product_id;

    FOR v_rec IN SELECT * FROM tmp_inventory_calc WHERE expected_qty < 0 LOOP
        RAISE WARNING 'Товар %: продано больше, чем поступило (разница %), остаток будет 0',
                      v_rec.product_id, v_rec.expected_qty;
    END LOOP;

    UPDATE inventory i
    SET quantity_on_hand  = GREATEST(t.expected_qty, 0),
        last_restock_date = COALESCE(t.last_receipt, i.last_restock_date)
    FROM tmp_inventory_calc t
    WHERE t.product_id = i.product_id
      AND (i.quantity_on_hand <> GREATEST(t.expected_qty, 0)
           OR i.last_restock_date IS DISTINCT FROM COALESCE(t.last_receipt, i.last_restock_date));
    GET DIAGNOSTICS v_fixed = ROW_COUNT;

    RAISE NOTICE 'Пересчёт остатков: создано записей %, исправлено %', v_created, v_fixed;
END;
$$;

COMMENT ON PROCEDURE proc_recalc_inventory() IS
    'Пересчитывает остатки по журналу поступлений и продажам';


-- ============================================================================
-- proc_order_supplier() — заказ поставщику
-- Параметры: нет.
-- Действие: по каждому активному товару с need_reorder = TRUE (остаток
--           <= порога), у которого есть поставщик и нет открытого заказа,
--           создаёт строку supplier_orders. Объём заказа доводит остаток
--           до двух порогов дозаказа.
-- Выводит: заказы по поставщикам и товары без поставщика.
-- ============================================================================
CREATE OR REPLACE PROCEDURE proc_order_supplier()
LANGUAGE plpgsql
AS $$
DECLARE
    r         record;
    v_created int := 0;
BEGIN
    FOR r IN
        SELECT v.product_id, v.sku, v.product_name, v.supplier_id, v.supplier_name,
               v.quantity_on_hand, v.reorder_level
        FROM v_active_products_stock v
        WHERE v.need_reorder
          AND NOT EXISTS (SELECT 1 FROM supplier_orders so
                          WHERE so.product_id = v.product_id AND so.status = 'new')
        ORDER BY v.supplier_name NULLS LAST, v.product_id
    LOOP
        IF r.supplier_id IS NULL THEN
            RAISE WARNING 'Товар % «%» требует дозаказа, но поставщик не указан', r.sku, r.product_name;
            CONTINUE;
        END IF;

        INSERT INTO supplier_orders (supplier_id, product_id, quantity)
        VALUES (r.supplier_id, r.product_id, GREATEST(2 * r.reorder_level - r.quantity_on_hand, 1));

        v_created := v_created + 1;
        RAISE NOTICE 'Заказ «%»: % «%» — % шт. (остаток %, порог %)',
                     r.supplier_name, r.sku, r.product_name,
                     GREATEST(2 * r.reorder_level - r.quantity_on_hand, 1),
                     r.quantity_on_hand, r.reorder_level;
    END LOOP;

    RAISE NOTICE 'Создано строк заказа поставщикам: %', v_created;
END;
$$;

COMMENT ON PROCEDURE proc_order_supplier() IS
    'Создаёт заказы поставщикам по товарам, требующим дозаказа';


REVOKE ALL ON PROCEDURE proc_restock(int, int),
                        proc_recalc_inventory(),
                        proc_order_supplier()
FROM PUBLIC;

RESET ROLE;
