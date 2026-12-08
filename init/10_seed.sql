-- ============================================================================
-- Тестовые данные
-- ============================================================================
SET ROLE admin_bd;


-- ============================================================================
-- ЭТАП 50: ГЕНЕРАЦИЯ ТЕСТОВЫХ ДАННЫХ
-- Состав: 6 категорий, 6 брендов, 4 поставщика, 16 товаров (один снят
--   с продажи, у одного нет поставщика), 8 клиентов, 5 сотрудников,
--   60 продаж с 01.09.2026 по 30.11.2026.
-- Продажи вставляются обычными INSERT в sales и sale_items, поэтому суммы
--   чеков, списание остатков и бонусы считают триггеры этапов 16–21.
-- setseed делает генерацию воспроизводимой: на чистой базе каждый запуск
--   даёт одинаковые данные.
-- Скрипт рассчитан на пустые таблицы.
-- ============================================================================
BEGIN;

-- 50.1. Справочники
INSERT INTO categories (name, description) VALUES
    ('Обувь',                  'Кроссовки, бутсы, треккинговая обувь'),
    ('Одежда',                 'Спортивная и outdoor-одежда'),
    ('Фитнес и тренажёры',     'Гантели, коврики, эспандеры'),
    ('Командные виды спорта',  'Мячи и экипировка для игровых видов'),
    ('Туризм',                 'Рюкзаки, палатки, туристическое снаряжение'),
    ('Зимние виды спорта',     'Лыжи, коньки, аксессуары');

INSERT INTO brands (name, country) VALUES
    ('Nike',     'США'),
    ('Adidas',   'Германия'),
    ('Demix',    'Россия'),
    ('Torneo',   'Россия'),
    ('Columbia', 'США'),
    ('Salomon',  'Франция');

INSERT INTO suppliers (name, contact_person, phone, email, inn) VALUES
    ('ООО «СпортОпт»',          'Королёв Андрей Петрович', '+7 343 200-10-01', 'opt@sportopt.example',    '6670123456'),
    ('ООО «Атлет-Дистрибуция»', 'Миронова Ольга Игоревна', '+7 343 200-10-02', 'sales@atlet.example',     '6671234567'),
    ('АО «ТуристСнаб»',         'Захаров Илья Сергеевич',  '+7 495 300-20-03', 'order@turistsnab.example','7701234568'),
    ('ИП Смирнов А. В.',        'Смирнов Алексей Викторович', '+7 912 600-30-04', 'smirnov@ip.example', '667012345678');

-- 50.2. Товары: id задаются явно, чтобы тесты могли на них ссылаться
INSERT INTO products (product_id, sku, name, category_id, brand_id, supplier_id,
                      cost_price, retail_price, size, color, is_active) VALUES
    ( 1, 'SH-NK-001', 'Кроссовки беговые Nike Pegasus',     1, 1, 1,  7200.00, 11990.00, '42',  'чёрный',  TRUE),
    ( 2, 'SH-AD-002', 'Кроссовки Adidas Runfalcon',         1, 2, 1,  3900.00,  6490.00, '41',  'белый',   TRUE),
    ( 3, 'SH-SL-003', 'Ботинки треккинговые Salomon X Ultra',1, 6, 3, 9800.00, 15990.00, '43',  'серый',   TRUE),
    ( 4, 'CL-DM-004', 'Футболка беговая Demix',             2, 3, 2,   550.00,   1199.00, 'M',   'синий',   TRUE),
    ( 5, 'CL-CO-005', 'Куртка Columbia Watertight',         2, 5, 3,  6100.00,  9990.00, 'L',   'красный', TRUE),
    ( 6, 'CL-AD-006', 'Брюки спортивные Adidas',            2, 2, 1,  2100.00,  3790.00, 'L',   'чёрный',  TRUE),
    ( 7, 'FT-TR-007', 'Гантели разборные Torneo 2×10 кг',   3, 4, 2,  3300.00,  5490.00, NULL,  'чёрный',  TRUE),
    ( 8, 'FT-DM-008', 'Коврик для йоги Demix 6 мм',         3, 3, 2,   700.00,  1490.00, NULL,  'зелёный', TRUE),
    ( 9, 'FT-TR-009', 'Эспандер ленточный Torneo',          3, 4, 4,   250.00,   590.00, NULL,  'жёлтый',  TRUE),
    (10, 'TM-AD-010', 'Мяч футбольный Adidas Tiro',         4, 2, 1,  1500.00,  2690.00, '5',   'белый',   TRUE),
    (11, 'TM-NK-011', 'Мяч баскетбольный Nike Elite',       4, 1, 1,  2300.00,  3990.00, '7',   'оранжевый', TRUE),
    (12, 'TU-CO-012', 'Рюкзак Columbia 30 л',               5, 5, 3,  3600.00,  5990.00, NULL,  'хаки',    TRUE),
    (13, 'TU-DM-013', 'Палатка Demix 2-местная',            5, 3, 3,  5200.00,  8490.00, NULL,  'оливковый', TRUE),
    (14, 'WN-SL-014', 'Лыжные палки Salomon',               6, 6, 4,  1900.00,  3290.00, '130', 'чёрный',  TRUE),
    (15, 'WN-TR-015', 'Коньки хоккейные Torneo',            6, 4, NULL, 3400.00, 5790.00, '42', 'чёрный',  TRUE),
    (16, 'SH-NK-016', 'Кроссовки Nike Air (коллекция 2024)',1, 1, 1,  5000.00,  8990.00, '40',  'белый',   FALSE);


-- 50.3. Клиенты: часть зарегистрирована в октябре и ноябре — для отчёта
-- «новые и вернувшиеся клиенты»
INSERT INTO customers (customer_id, full_name, phone, email, birth_date, registration_date, loyalty_points) VALUES
    (1, 'Иванов Сергей Петрович',      '+79120000001', 'ivanov@mail.example',    '1990-04-12', '2025-03-10', 0),
    (2, 'Петрова Анна Викторовна',     '+79120000002', 'petrova@mail.example',   '1995-08-23', '2025-06-01', 0),
    (3, 'Сидоров Михаил Андреевич',    '+79120000003', 'sidorov@mail.example',   '1987-01-30', '2026-01-15', 0),
    (4, 'Кузнецова Елена Олеговна',    '+79120000004', 'kuznetsova@mail.example','2000-11-05', '2026-05-20', 0),
    (5, 'Смирнов Дмитрий Игоревич',    '+79120000005', 'smirnov@mail.example',   '1998-02-17', '2026-08-28', 0),
    (6, 'Волкова Мария Сергеевна',     '+79120000006', 'volkova@mail.example',   '1993-07-09', '2026-10-03', 0),
    (7, 'Морозов Алексей Денисович',   '+79120000007', 'morozov@mail.example',   '2002-12-01', '2026-10-21', 0),
    (8, 'Лебедева Ольга Николаевна',   '+79120000008', 'lebedeva@mail.example',  '1985-05-14', '2026-11-08', 0);


-- 50.4. Сотрудники
INSERT INTO employees (employee_id, full_name, position, phone, hire_date, salary) VALUES
    (1, 'Орлова Татьяна Ивановна',   'Управляющий магазином', '+79220000001', '2022-02-01', 85000.00),
    (2, 'Белов Кирилл Андреевич',    'Старший продавец',      '+79220000002', '2023-04-15', 62000.00),
    (3, 'Николаева Дарья Павловна',  'Продавец-консультант',  '+79220000003', '2024-09-01', 52000.00),
    (4, 'Григорьев Артём Олегович',  'Продавец-консультант',  '+79220000004', '2025-03-10', 50000.00),
    (5, 'Фёдорова Юлия Романовна',   'Кассир',                '+79220000005', '2025-11-20', 45000.00);


-- Счётчики SERIAL продолжают нумерацию после явно заданных id
SELECT setval(pg_get_serial_sequence('products',  'product_id'),  (SELECT max(product_id)  FROM products))  AS products_seq,
       setval(pg_get_serial_sequence('customers', 'customer_id'), (SELECT max(customer_id) FROM customers)) AS customers_seq,
       setval(pg_get_serial_sequence('employees', 'employee_id'), (SELECT max(employee_id) FROM employees)) AS employees_seq;

-- 50.5. Начальные остатки на 31.08.2026: поступления в журнал и остатки
-- в inventory. Для товаров 9, 13, 14 запас специально небольшой: к концу
-- периода они окажутся у порога дозаказа.
INSERT INTO stock_receipts (product_id, quantity, received_at)
SELECT p.product_id,
       CASE p.product_id WHEN 9 THEN 12 WHEN 13 THEN 7 WHEN 14 THEN 9 ELSE 30 END,
       '2026-08-31 10:00'
FROM products p;

-- Допоставка в середине периода
INSERT INTO stock_receipts (product_id, quantity, received_at) VALUES
    (1, 10, '2026-10-15 09:30'),
    (4, 20, '2026-10-15 09:30'),
    (8, 15, '2026-10-15 09:30');

INSERT INTO inventory (product_id, quantity_on_hand, reorder_level, last_restock_date)
SELECT sr.product_id, sum(sr.quantity),
       CASE WHEN sr.product_id IN (4, 8, 9) THEN 8 ELSE 5 END,
       max(sr.received_at)::date
FROM stock_receipts sr
GROUP BY sr.product_id;

-- 50.6. Продажи. 60 чеков, в каждом 1–3 позиции по 1–2 шт.
-- 25 % чеков анонимные. Скидки: в 70 % позиций нет, в 25 % — 5–10 %,
-- в 5 % — 25 % (такие чеки найдёт аудит скидок, этап 29).
-- Товар выбирается только из активных и только при достаточном остатке.
-- Клиент выбирается только из зарегистрированных к дате продажи.
DO $$
DECLARE
    v_date     timestamp;
    v_sale_id  int;
    v_customer int;
    v_employee int;
    v_payment  text;
    v_lines    int;
    v_product  record;
    v_qty      int;
    v_disc_k   numeric;
    r          numeric;
BEGIN
    PERFORM setseed(0.42);

    FOR i IN 1..60 LOOP
        -- Дата: чеки идут по порядку, примерно каждые 1,5 дня с 01.09 по 30.11;
        -- время — в часы работы магазина 10:00–21:00
        v_date := timestamp '2026-09-01 10:00'
                  + make_interval(days => floor((i - 1) * 1.5 + random())::int)
                  + make_interval(mins => floor(random() * 660)::int);

        r := random();
        IF r < 0.25 THEN
            v_customer := NULL;
        ELSE
            SELECT c.customer_id INTO v_customer
            FROM customers c
            WHERE c.registration_date <= v_date::date
            ORDER BY random()
            LIMIT 1;
        END IF;

        -- Кассир Фёдорова (5) продаёт реже остальных
        v_employee := CASE WHEN random() < 0.1 THEN 5 ELSE 1 + floor(random() * 4)::int END;

        r := random();
        v_payment := CASE WHEN r < 0.55 THEN 'card' WHEN r < 0.85 THEN 'cash' ELSE 'online' END;

        INSERT INTO sales (sale_date, customer_id, employee_id, payment_method)
        VALUES (v_date, v_customer, v_employee, v_payment)
        RETURNING sale_id INTO v_sale_id;

        v_lines := 1 + floor(random() * 3)::int;
        FOR j IN 1..v_lines LOOP
            v_qty := CASE WHEN random() < 0.75 THEN 1 ELSE 2 END;

            SELECT p.product_id, p.retail_price INTO v_product
            FROM products p
            JOIN inventory i ON i.product_id = p.product_id
            WHERE p.is_active
              AND i.quantity_on_hand >= v_qty
              AND NOT EXISTS (SELECT 1 FROM sale_items si
                              WHERE si.sale_id = v_sale_id AND si.product_id = p.product_id)
            ORDER BY random()
            LIMIT 1;

            CONTINUE WHEN NOT FOUND;

            r := random();
            v_disc_k := CASE WHEN r < 0.70 THEN 0
                             WHEN r < 0.95 THEN 0.05 + round((random() * 0.05)::numeric, 2)
                             ELSE 0.25 END;

            INSERT INTO sale_items (sale_id, product_id, quantity, unit_price, discount)
            VALUES (v_sale_id, v_product.product_id, v_qty, v_product.retail_price,
                    round(v_product.retail_price * v_qty * v_disc_k, 0));
        END LOOP;
    END LOOP;
END
$$;

COMMIT;

-- Материализованное представление создано на пустой базе — обновляем
CALL proc_refresh_mv_month_revenue(FALSE);

-- Контроль объёма данных
SELECT 'categories' AS table_name, count(*) FROM categories
UNION ALL SELECT 'brands',      count(*) FROM brands
UNION ALL SELECT 'suppliers',   count(*) FROM suppliers
UNION ALL SELECT 'products',    count(*) FROM products
UNION ALL SELECT 'customers',   count(*) FROM customers
UNION ALL SELECT 'employees',   count(*) FROM employees
UNION ALL SELECT 'sales',       count(*) FROM sales
UNION ALL SELECT 'sale_items',  count(*) FROM sale_items
UNION ALL SELECT 'inventory',   count(*) FROM inventory
UNION ALL SELECT 'bonus_ledger',count(*) FROM bonus_ledger;

RESET ROLE;
