-- ============================================================================
-- Представления
-- Объекты создаются от имени admin_bd, чтобы он стал их владельцем.
-- Суммы строк чека везде считаются одинаково: quantity * unit_price - discount
-- (discount — скидка на позицию в рублях).
-- ============================================================================
SET ROLE admin_bd;


-- ============================================================================
-- ЭТАП 4: v_active_products_stock — активные товары с остатком
-- Возвращает: товар, категорию, бренд, поставщика, розничную цену, остаток,
--             порог дозаказа и признак need_reorder («пора заказывать»).
-- need_reorder = TRUE, когда остаток дошёл до порога или ниже: заказ делается
-- заранее, пока товар ещё есть. Если записи в inventory нет, остаток равен 0.
-- ============================================================================
CREATE OR REPLACE VIEW v_active_products_stock AS
SELECT
    p.product_id,
    p.sku,
    p.name                                   AS product_name,
    c.name                                   AS category_name,
    b.name                                   AS brand_name,
    p.supplier_id,
    s.name                                   AS supplier_name,
    p.size,
    p.color,
    p.retail_price,
    COALESCE(i.quantity_on_hand, 0)          AS quantity_on_hand,
    COALESCE(i.reorder_level, 0)             AS reorder_level,
    i.last_restock_date,
    COALESCE(i.quantity_on_hand, 0) <= COALESCE(i.reorder_level, 0) AS need_reorder
FROM products p
JOIN categories c      ON c.category_id = p.category_id
LEFT JOIN brands b     ON b.brand_id    = p.brand_id
LEFT JOIN suppliers s  ON s.supplier_id = p.supplier_id
LEFT JOIN inventory i  ON i.product_id  = p.product_id
WHERE p.is_active;

COMMENT ON VIEW v_active_products_stock IS
    'Активные товары с остатком и признаком need_reorder (остаток <= порога дозаказа)';


-- ============================================================================
-- ЭТАП 5: v_sale_full — полная карточка продажи
-- Возвращает одну строку на чек: дату, клиента (или «Анонимный покупатель»),
--             сотрудника, способ оплаты, число позиций и единиц, сумму без
--             скидки, сумму скидок и итог total_amount.
-- ============================================================================
CREATE OR REPLACE VIEW v_sale_full AS
SELECT
    s.sale_id,
    s.sale_date,
    s.customer_id,
    COALESCE(c.full_name, 'Анонимный покупатель') AS customer_name,
    c.phone                                        AS customer_phone,
    s.employee_id,
    e.full_name                                    AS employee_name,
    e.position                                     AS employee_position,
    s.payment_method,
    CASE s.payment_method
        WHEN 'cash'   THEN 'Наличные'
        WHEN 'card'   THEN 'Банковская карта'
        WHEN 'online' THEN 'Онлайн-оплата'
    END                                            AS payment_method_ru,
    COALESCE(li.lines_count, 0)                    AS lines_count,
    COALESCE(li.units, 0)                          AS units,
    COALESCE(li.gross_amount, 0)                   AS gross_amount,
    COALESCE(li.discount_amount, 0)                AS discount_amount,
    s.total_amount
FROM sales s
JOIN employees e      ON e.employee_id = s.employee_id
LEFT JOIN customers c ON c.customer_id = s.customer_id
LEFT JOIN LATERAL (
    SELECT count(*)                          AS lines_count,
           sum(si.quantity)                  AS units,
           sum(si.quantity * si.unit_price)  AS gross_amount,
           sum(COALESCE(si.discount, 0))     AS discount_amount
    FROM sale_items si
    WHERE si.sale_id = s.sale_id
) li ON TRUE;

COMMENT ON VIEW v_sale_full IS
    'Полная карточка продажи: чек, клиент, сотрудник, оплата, суммы';


-- ============================================================================
-- ЭТАП 6: v_revenue_margin_products — выручка и маржа по товарам
-- Возвращает по каждому товару (включая непроданные): число проданных единиц,
--             выручку, себестоимость, маржу в рублях и в процентах от выручки.
-- Себестоимость берётся по текущей cost_price, истории закупочных цен в схеме нет.
-- ============================================================================
CREATE OR REPLACE VIEW v_revenue_margin_products AS
SELECT
    p.product_id,
    p.sku,
    p.name                                                    AS product_name,
    c.name                                                    AS category_name,
    COALESCE(sum(si.quantity), 0)                             AS units_sold,
    COALESCE(sum(si.quantity * si.unit_price - COALESCE(si.discount, 0)), 0) AS revenue,
    COALESCE(sum(si.quantity * p.cost_price), 0)              AS cost_amount,
    COALESCE(sum(si.quantity * si.unit_price - COALESCE(si.discount, 0)
                 - si.quantity * p.cost_price), 0)            AS margin,
    round(100 * sum(si.quantity * si.unit_price - COALESCE(si.discount, 0)
                    - si.quantity * p.cost_price)
          / NULLIF(sum(si.quantity * si.unit_price - COALESCE(si.discount, 0)), 0), 2)
                                                              AS margin_pct
FROM products p
JOIN categories c       ON c.category_id = p.category_id
LEFT JOIN sale_items si ON si.product_id = p.product_id
GROUP BY p.product_id, p.sku, p.name, c.name;

COMMENT ON VIEW v_revenue_margin_products IS
    'Выручка, себестоимость и маржа по каждому товару за всё время';


-- ============================================================================
-- ЭТАП 7: v_employee_kpi — KPI сотрудников
-- Возвращает по каждому сотруднику: число чеков, выручку, средний чек,
--             даты первой и последней продажи. Сотрудники без продаж — с нулями.
-- ============================================================================
CREATE OR REPLACE VIEW v_employee_kpi AS
SELECT
    e.employee_id,
    e.full_name,
    e.position,
    count(s.sale_id)                          AS checks_count,
    COALESCE(sum(s.total_amount), 0)          AS revenue,
    COALESCE(round(avg(s.total_amount), 2), 0) AS avg_check,
    min(s.sale_date)                          AS first_sale,
    max(s.sale_date)                          AS last_sale
FROM employees e
LEFT JOIN sales s ON s.employee_id = e.employee_id
GROUP BY e.employee_id, e.full_name, e.position;

COMMENT ON VIEW v_employee_kpi IS
    'Число чеков, выручка и средний чек по сотрудникам';


-- ============================================================================
-- ЭТАП 8: v_low_stock — остатки ниже порога дозаказа
-- Возвращает активные товары, у которых остаток строго меньше reorder_level:
--             остаток, порог, дефицит до порога и поставщика.
-- ============================================================================
CREATE OR REPLACE VIEW v_low_stock AS
SELECT
    product_id,
    sku,
    product_name,
    category_name,
    supplier_id,
    supplier_name,
    quantity_on_hand,
    reorder_level,
    reorder_level - quantity_on_hand AS deficit
FROM v_active_products_stock
WHERE quantity_on_hand < reorder_level;

COMMENT ON VIEW v_low_stock IS
    'Активные товары с остатком ниже порога дозаказа';


-- ============================================================================
-- ЭТАП 9: ПРАВА НА ПРЕДСТАВЛЕНИЯ
-- analyst читает представления, но не базовые таблицы: представление
-- выполняется с правами владельца (admin_bd).
-- ============================================================================
GRANT SELECT ON v_active_products_stock,
                v_sale_full,
                v_revenue_margin_products,
                v_employee_kpi,
                v_low_stock
TO analyst;

RESET ROLE;
