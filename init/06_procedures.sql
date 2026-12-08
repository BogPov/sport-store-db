-- ============================================================================
-- Хранимые процедуры
-- Имена параметров совпадают с именами столбцов (как в задании), поэтому
-- внутри тела параметры записаны с именем процедуры: proc_restock.product_id.
-- CALL вне явной транзакции выполняется как одна транзакция: при любой
-- ошибке откатываются все изменения процедуры.
-- ============================================================================
SET ROLE admin_bd;


-- ----------------------------------------------------------------------------
-- Вспомогательные таблицы для процедур. Существующие таблицы не меняются.
-- ----------------------------------------------------------------------------

-- Журнал поступлений на склад. Вместе с sale_items это источник истины
-- для пересчёта остатков (этап 26).
CREATE TABLE IF NOT EXISTS stock_receipts (
    receipt_id  BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    product_id  INT NOT NULL REFERENCES products(product_id) ON DELETE CASCADE,
    quantity    INT NOT NULL CHECK (quantity > 0),
    received_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_stock_receipts_product ON stock_receipts(product_id);
COMMENT ON TABLE stock_receipts IS 'Журнал поступлений товара на склад';

-- Заказы поставщикам (этап 27). Одна строка — один товар в заказе.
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

-- Премии сотрудников по итогам месяца (этап 24)
CREATE TABLE IF NOT EXISTS employee_bonus (
    employee_id   INT NOT NULL REFERENCES employees(employee_id),
    bonus_month   DATE NOT NULL CHECK (bonus_month = date_trunc('month', bonus_month)::date),
    checks_count  INT NOT NULL,
    revenue       DECIMAL(12,2) NOT NULL,
    bonus_amount  DECIMAL(12,2) NOT NULL CHECK (bonus_amount >= 0),
    calculated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (employee_id, bonus_month)
);
COMMENT ON TABLE employee_bonus IS 'Начисленные премии сотрудников по месяцам';

-- Формула премии в одном месте: используется в этапах 24 и 33.
-- 3 % от выручки за месяц и ещё 2000 ₽ лучшему по выручке сотруднику.
CREATE OR REPLACE FUNCTION fn_kpi_bonus(revenue numeric, is_best boolean)
RETURNS numeric
LANGUAGE sql IMMUTABLE
AS $$
    SELECT round(COALESCE(revenue, 0) * 0.03, 2)
           + CASE WHEN is_best THEN 2000 ELSE 0 END;
$$;
COMMENT ON FUNCTION fn_kpi_bonus(numeric, boolean) IS
    'Премия по KPI: 3 % выручки + 2000 ₽ лучшему сотруднику месяца';


-- ============================================================================
-- ЭТАП 22: proc_make_sale — оформление продажи в одной транзакции
-- Параметры:
--   customer_id    — клиент (NULL — анонимный покупатель);
--   employee_id    — продавец;
--   payment_method — 'cash' | 'card' | 'online';
--   items          — JSON-массив позиций:
--                    [{"product_id": 1, "quantity": 2, "discount": 100}, ...]
--                    discount — скидка на позицию в рублях, необязательна;
--   new_sale_id    — INOUT, номер созданного чека.
-- Цена берётся из products.retail_price. Остаток, активность товара, сумма
-- чека и бонусы обрабатываются триггерами этапов 16–21. Ошибка в любой
-- позиции откатывает всю продажу.
-- Строки остатков блокируются заранее в порядке product_id: две продажи
-- с одними товарами не попадут во взаимную блокировку (этап 40).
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
-- ЭТАП 23: proc_restock(product_id int, qty int) — пополнение склада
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
-- ЭТАП 24: proc_pay_bonus(month date) — начисление премии по KPI
-- Параметры: month — любая дата нужного месяца (берётся его первое число).
-- Действие: для каждого сотрудника с продажами за месяц считает число чеков,
--           выручку и премию fn_kpi_bonus и записывает в employee_bonus.
--           Повторный вызов за тот же месяц пересчитывает премию.
-- ============================================================================
CREATE OR REPLACE PROCEDURE proc_pay_bonus(month date)
LANGUAGE plpgsql
AS $$
DECLARE
    v_from  date := date_trunc('month', month)::date;
    v_to    date := (date_trunc('month', month) + interval '1 month')::date;
    v_rows  int;
    v_total numeric;
BEGIN
    IF month IS NULL THEN
        RAISE EXCEPTION 'Не указан месяц';
    END IF;

    WITH kpi AS (
        SELECT s.employee_id,
               count(*)            AS checks_count,
               sum(s.total_amount) AS revenue
        FROM sales s
        WHERE s.sale_date >= v_from AND s.sale_date < v_to
        GROUP BY s.employee_id
    ), ranked AS (
        SELECT k.*, rank() OVER (ORDER BY k.revenue DESC) AS rnk
        FROM kpi k
    )
    INSERT INTO employee_bonus AS eb (employee_id, bonus_month, checks_count, revenue, bonus_amount)
    SELECT r.employee_id, v_from, r.checks_count, r.revenue, fn_kpi_bonus(r.revenue, r.rnk = 1)
    FROM ranked r
    ON CONFLICT (employee_id, bonus_month) DO UPDATE
        SET checks_count  = EXCLUDED.checks_count,
            revenue       = EXCLUDED.revenue,
            bonus_amount  = EXCLUDED.bonus_amount,
            calculated_at = now();

    GET DIAGNOSTICS v_rows = ROW_COUNT;

    SELECT COALESCE(sum(eb.bonus_amount), 0) INTO v_total
    FROM employee_bonus eb
    WHERE eb.bonus_month = v_from;

    RAISE NOTICE 'Премии за % начислены: сотрудников %, сумма % ₽',
                 to_char(v_from, 'MM.YYYY'), v_rows, v_total;
END;
$$;

COMMENT ON PROCEDURE proc_pay_bonus(date) IS
    'Начисляет премии сотрудникам за месяц по выручке (fn_kpi_bonus)';


-- ============================================================================
-- ЭТАП 25: proc_customer_report(cust_id int) — отчёт по клиенту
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
-- ЭТАП 26: proc_recalc_inventory() — пересчёт остатков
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
-- ЭТАП 27: proc_order_supplier() — заказ поставщику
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


-- ----------------------------------------------------------------------------
-- Права на процедуры: продавец оформляет продажи, остальное — admin_bd
-- (владелец). PUBLIC ничего не получает.
-- ----------------------------------------------------------------------------
REVOKE ALL ON PROCEDURE proc_make_sale(int, int, text, jsonb, int),
                        proc_restock(int, int),
                        proc_pay_bonus(date),
                        proc_customer_report(int),
                        proc_recalc_inventory(),
                        proc_order_supplier()
FROM PUBLIC;
REVOKE ALL ON FUNCTION fn_kpi_bonus(numeric, boolean) FROM PUBLIC;

GRANT EXECUTE ON PROCEDURE proc_make_sale(int, int, text, jsonb, int) TO seller;

RESET ROLE;
