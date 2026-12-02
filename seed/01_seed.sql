-- ============================================================================
-- Назначение: Наполнение базы данных офлайн-спортивного магазина тестовыми данными
-- СУБД: PostgreSQL 16
-- Автор: BogPov
-- Дата: 2026-12-02
-- Объём: 15 категорий, 20 брендов, 15 поставщиков, 500 товаров, 1000 клиентов,
--        30 сотрудников, 3000 продаж, ~9000 позиций чеков, 500 записей остатков
-- ============================================================================

BEGIN;

-- Фиксируем seed для воспроизводимости генерации
SELECT setseed(0.42);

-- 1. Категории товаров (15 записей)
INSERT INTO categories (name, description) VALUES
('Бег', 'Кроссовки, экипировка и аксессуары для бега на шоссе и по пересечённой местности'),
('Фитнес и тренажёры', 'Гантели, коврики, эспандеры, домашние тренажёры и инвентарь'),
('Велоспорт', 'Велосипеды, шлемы, велоодежда, насосы и комплектующие'),
('Плавание', 'Очки, шапочки, купальники, плавки и инвентарь для бассейна'),
('Футбол', 'Бутсы, мячи, щитки, вратарские перчатки и игровая форма'),
('Баскетбол', 'Баскетбольные мячи, кроссовки, форма и аксессуары'),
('Теннис', 'Ракетки, мячи, струны, намотки и теннисная экипировка'),
('Единоборства', 'Боксёрские перчатки, бинты, кимоно, защита и груши'),
('Туризм и кемпинг', 'Палатки, спальники, рюкзаки, треккинговые палки и термосы'),
('Зимние виды спорта', 'Лыжи, сноуборды, коньки, термобельё и горнолыжные маски'),
('Спортивное питание', 'Протеин, аминокислоты, изотоники, батончики и витамины'),
('Спортивная одежда', 'Футболки, толстовки, ветровки, леггинсы и спортивные костюмы'),
('Спортивная обувь', 'Повседневные и специализированные кроссовки, сланцы, кеды'),
('Аксессуары', 'Спортивные сумки, бутылки для воды, носки, напульсники и кепки'),
('Восстановление и массаж', 'Массажные роллы, мячи, тейпы и перкуссионные массажёры');

-- 2. Бренды (20 записей)
INSERT INTO brands (name, country) VALUES
('Nike', 'США'),
('Adidas', 'Германия'),
('Puma', 'Германия'),
('Asics', 'Япония'),
('Reebok', 'США'),
('New Balance', 'США'),
('Under Armour', 'США'),
('Salomon', 'Франция'),
('Demix', 'Россия'),
('Outventure', 'Россия'),
('Wilson', 'США'),
('Head', 'Австрия'),
('Speedo', 'Великобритания'),
('Arena', 'Италия'),
('Merida', 'Тайвань'),
('GT', 'США'),
('Venum', 'Франция'),
('Everlast', 'США'),
('Optimum Nutrition', 'США'),
('Garmin', 'США');

-- 3. Поставщики (15 записей)
INSERT INTO suppliers (name, contact_person, phone, email, inn) VALUES
('ООО «СпортОптТрейд»', 'Алексей Соколов', '+7-495-101-20-31', 'sales@sportopttrade.ru', '7701234567'),
('ООО «УралСпортСнаб»', 'Мария Кузнецова', '+7-343-202-30-42', 'info@uralsportsnab.ru', '6671234568'),
('АО «Атлетика Дистрибьюшн»', 'Дмитрий Волков', '+7-495-303-40-53', 'b2b@atletika-dist.ru', '7702345679'),
('ООО «ВелоМир Поставка»', 'Сергей Морозов', '+7-812-404-50-64', 'opt@velomir-postavka.ru', '7803456780'),
('ООО «АкваСпорт Импорт»', 'Елена Павлова', '+7-495-505-60-75', 'orders@aquasport-imp.ru', '7704567891'),
('ООО «Ринг и Татами»', 'Игорь Семёнов', '+7-343-606-70-86', 'supply@ringtatami.ru', '6675678902'),
('ООО «ТурСнаряжение Плюс»', 'Ольга Фёдорова', '+7-351-707-80-97', 'partner@tursnar.ru', '7456789013'),
('ООО «ЗимаСпорт Логистик»', 'Андрей Новиков', '+7-383-808-90-08', 'zakup@zimasport.ru', '5407890124'),
('ООО «НутриПро РФ»', 'Наталья Егорова', '+7-495-909-10-19', 'wholesale@nutripro-rf.ru', '7708901235'),
('ООО «Балтик Спорт Групп»', 'Павел Васильев', '+7-812-111-22-33', 'trade@balticsport.ru', '7809012346'),
('ИП Ковалёв А.В.', 'Артём Ковалёв', '+7-343-222-33-44', 'kovalev.sport@mail.ru', '667012345678'),
('ООО «ПроФитнес Снаб»', 'Татьяна Зайцева', '+7-495-333-44-55', 'sales@profitness-snab.ru', '7711234567'),
('ООО «Теннис Про Импорт»', 'Виктор Белов', '+7-495-444-55-66', 'tennis@proimport.ru', '7712345678'),
('ООО «Глобал Спорт Текстиль»', 'Юлия Орлова', '+7-843-555-66-77', 'textile@globalsport.ru', '1653456789'),
('ООО «ТехноСпорт Гаджет»', 'Максим Громов', '+7-495-666-77-88', 'gadgets@technosport.ru', '7714567890');

-- 4. Товары (500 записей)
INSERT INTO products (
    sku, name, category_id, brand_id, supplier_id,
    cost_price, retail_price, size, color, is_active
)
SELECT
    'SKU-' || LPAD(gs::TEXT, 5, '0') AS sku,
    (ARRAY[
        'Кроссовки беговые', 'Футболка тренировочная', 'Шорты спортивные', 'Толстовка флисовая',
        'Рюкзак туристический', 'Гантель разборная', 'Коврик для фитнеса', 'Мяч футбольный',
        'Мяч баскетбольный', 'Очки для плавания', 'Велошлем защитный', 'Ракетка теннисная',
        'Перчатки боксёрские', 'Термобельё мужское', 'Ветровка беговая', 'Леггинсы компрессионные',
        'Бутылка спортивная', 'Сумка тренировочная', 'Протеин сывороточный', 'Ролл массажный',
        'Бутсы игровые', 'Кимоно тренировочное', 'Спальный мешок', 'Палки треккинговые',
        'Часы спортивные GPS'
    ])[1 + ((gs - 1) % 25)]
    || ' ' ||
    (ARRAY['Pro', 'Lite', 'Air', 'Max', 'Ultra', 'Active', 'Classic', 'Force', 'Prime', 'Flex'])[1 + ((gs * 3) % 10)]
    || ' ' || (2024 + (gs % 3))::TEXT AS name,
    1 + ((gs - 1) % 15) AS category_id,
    1 + ((gs * 7) % 20) AS brand_id,
    1 + ((gs * 5) % 15) AS supplier_id,
    ROUND((450 + (random() * 14550))::NUMERIC, 2) AS cost_price,
    0 AS retail_price, -- обновим ниже, чтобы retail_price гарантированно был >= cost_price
    (ARRAY['XS', 'S', 'M', 'L', 'XL', 'XXL', '38', '39', '40', '41', '42', '43', '44', '45', 'One Size'])[1 + ((gs * 11) % 15)] AS size,
    (ARRAY['Чёрный', 'Белый', 'Синий', 'Красный', 'Серый', 'Зелёный', 'Оранжевый', 'Жёлтый', 'Тёмно-синий', 'Хаки'])[1 + ((gs * 13) % 10)] AS color,
    (gs % 20 <> 0) AS is_active
FROM generate_series(1, 500) AS gs;

-- Устанавливаем розничную цену с наценкой от 25% до 85%
UPDATE products
SET retail_price = ROUND((cost_price * (1.25 + random() * 0.60))::NUMERIC, 2);

-- 5. Клиенты (1000 записей)
INSERT INTO customers (
    full_name, phone, email, birth_date, registration_date, loyalty_points
)
SELECT
    (ARRAY[
        'Иванов', 'Петров', 'Сидоров', 'Смирнов', 'Кузнецов', 'Попов', 'Васильев', 'Соколов',
        'Михайлов', 'Новиков', 'Фёдоров', 'Морозов', 'Волков', 'Алексеев', 'Лебедев', 'Семёнов',
        'Егоров', 'Павлов', 'Козлов', 'Степанов'
    ])[1 + ((gs * 3) % 20)]
    || ' ' ||
    (ARRAY[
        'Александр', 'Дмитрий', 'Максим', 'Сергей', 'Андрей', 'Алексей', 'Артём', 'Илья',
        'Кирилл', 'Михаил', 'Елена', 'Ольга', 'Наталья', 'Анна', 'Мария', 'Татьяна',
        'Екатерина', 'Светлана', 'Юлия', 'Дарья'
    ])[1 + ((gs * 7) % 20)]
    || ' ' ||
    (ARRAY[
        'Александрович', 'Дмитриевич', 'Сергеевич', 'Андреевич', 'Алексеевич',
        'Михайлович', 'Игоревич', 'Владимирович', 'Николаевич', 'Павлович'
    ])[1 + ((gs * 11) % 10)] AS full_name,
    '+79' || LPAD((100000000 + gs * 7919 % 899999999)::TEXT, 9, '0') AS phone,
    'customer' || gs::TEXT || '@sportmail.ru' AS email,
    DATE '1965-01-01' + ((random() * 14500)::INT) AS birth_date,
    DATE '2023-01-01' + ((random() * 1400)::INT) AS registration_date,
    (random() * 5000)::INT AS loyalty_points
FROM generate_series(1, 1000) AS gs;

-- 6. Сотрудники (30 записей)
INSERT INTO employees (full_name, position, phone, hire_date, salary)
SELECT
    (ARRAY[
        'Белов', 'Громов', 'Зайцев', 'Орлов', 'Ковалёв', 'Тарасов',
        'Макаров', 'Никитин', 'Захаров', 'Борисов'
    ])[1 + ((gs - 1) % 10)]
    || ' ' ||
    (ARRAY[
        'Иван', 'Роман', 'Виктор', 'Денис', 'Евгений',
        'Алина', 'Ксения', 'Вероника', 'Полина', 'Ирина'
    ])[1 + ((gs * 3) % 10)]
    || ' ' ||
    (ARRAY['Сергеевич', 'Андреевич', 'Павлович', 'Олегович', 'Викторович'])[1 + (gs % 5)] AS full_name,
    CASE
        WHEN gs = 1 THEN 'Директор магазина'
        WHEN gs BETWEEN 2 AND 4 THEN 'Старший продавец'
        WHEN gs BETWEEN 5 AND 18 THEN 'Продавец-консультант'
        WHEN gs BETWEEN 19 AND 24 THEN 'Кассир'
        WHEN gs BETWEEN 25 AND 28 THEN 'Кладовщик'
        ELSE 'Мерчандайзер'
    END AS position,
    '+7902' || LPAD((1000000 + gs * 12345)::TEXT, 7, '0') AS phone,
    DATE '2021-01-15' + ((gs * 47) % 1600) AS hire_date,
    CASE
        WHEN gs = 1 THEN 145000.00
        WHEN gs BETWEEN 2 AND 4 THEN 85000.00
        WHEN gs BETWEEN 5 AND 18 THEN 62000.00 + ((gs % 5) * 3000)
        WHEN gs BETWEEN 19 AND 24 THEN 55000.00 + ((gs % 3) * 2500)
        WHEN gs BETWEEN 25 AND 28 THEN 58000.00 + ((gs % 4) * 2000)
        ELSE 60000.00
    END AS salary
FROM generate_series(1, 30) AS gs;

-- 7. Чеки / продажи (3000 записей за последние 2 года)
INSERT INTO sales (sale_date, customer_id, employee_id, total_amount, payment_method)
SELECT
    TIMESTAMP '2024-12-01 09:00:00'
        + (random() * INTERVAL '730 days')
        + (random() * INTERVAL '12 hours') AS sale_date,
    CASE
        WHEN random() < 0.20 THEN NULL
        ELSE 1 + FLOOR(random() * 1000)::INT
    END AS customer_id,
    1 + FLOOR(random() * 30)::INT AS employee_id,
    0.00 AS total_amount, -- пересчитается после вставки sale_items
    (ARRAY['cash', 'card', 'online'])[1 + FLOOR(random() * 3)::INT] AS payment_method
FROM generate_series(1, 3000) AS gs;

-- 8. Позиции чеков (от 1 до 5 позиций на каждый чек, всего ~9000 записей)
INSERT INTO sale_items (sale_id, product_id, quantity, unit_price, discount)
SELECT
    s.sale_id,
    p.product_id,
    qty.quantity,
    p.retail_price AS unit_price,
    CASE
        WHEN random() < 0.25 THEN ROUND((p.retail_price * qty.quantity * (0.05 + random() * 0.15))::NUMERIC, 2)
        ELSE 0.00
    END AS discount
FROM sales AS s
CROSS JOIN LATERAL generate_series(1, 1 + FLOOR(random() * 5)::INT) AS item_num
CROSS JOIN LATERAL (
    SELECT 1 + FLOOR(random() * 500)::INT AS product_id,
           1 + FLOOR(random() * 3)::INT AS quantity
) AS qty
JOIN products AS p ON p.product_id = qty.product_id;

-- Пересчёт итоговой суммы каждого чека на основе позиций
UPDATE sales AS s
SET total_amount = sub.calc_total
FROM (
    SELECT
        sale_id,
        ROUND(SUM(GREATEST(0, unit_price * quantity - discount))::NUMERIC, 2) AS calc_total
    FROM sale_items
    GROUP BY sale_id
) AS sub
WHERE s.sale_id = sub.sale_id;

-- 9. Остатки товаров на складе (500 записей, 1-к-1 к таблице products)
INSERT INTO inventory (product_id, quantity_on_hand, reorder_level, last_restock_date)
SELECT
    p.product_id,
    CASE
        WHEN p.is_active = FALSE THEN 0
        WHEN random() < 0.08 THEN FLOOR(random() * 5)::INT
        ELSE 5 + FLOOR(random() * 145)::INT
    END AS quantity_on_hand,
    5 + FLOOR(random() * 16)::INT AS reorder_level,
    DATE '2026-12-01' - FLOOR(random() * 90)::INT AS last_restock_date
FROM products AS p;

COMMIT;
