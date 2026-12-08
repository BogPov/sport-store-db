-- ============================================================================
-- Роли и права доступа
-- СУБД: PostgreSQL 16
-- Запускать суперпользователем (postgres) в базе магазина после 01_schema.sql.
-- Скрипт можно запускать повторно.
-- ============================================================================


-- ============================================================================
-- ЭТАП 1: СОЗДАНИЕ РОЛЕЙ
-- admin_bd — администратор БД: владелец всех объектов схемы, полный DDL/DML.
-- seller   — продавец-кассир: оформляет продажи, ведёт клиентов и остатки.
-- analyst  — аналитик: только чтение представлений и вызов отчётных функций.
-- Пароли учебные, на реальном сервере их нужно заменить.
-- ============================================================================
DO $$
DECLARE
    r record;
BEGIN
    FOR r IN
        SELECT * FROM (VALUES
            ('admin_bd', 'Admin_bd#2026'),
            ('seller',   'Seller#2026'),
            ('analyst',  'Analyst#2026')
        ) AS t(role_name, pwd)
    LOOP
        IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r.role_name) THEN
            EXECUTE format('CREATE ROLE %I LOGIN PASSWORD %L', r.role_name, r.pwd);
        ELSE
            EXECUTE format('ALTER ROLE %I LOGIN PASSWORD %L', r.role_name, r.pwd);
        END IF;
    END LOOP;
END
$$;

COMMENT ON ROLE admin_bd IS 'Администратор БД магазина: владелец объектов, полный DDL/DML';
COMMENT ON ROLE seller   IS 'Продавец: продажи, клиенты, остатки';
COMMENT ON ROLE analyst  IS 'Аналитик: только чтение представлений и отчётных функций';


-- ============================================================================
-- ЭТАП 2: ВЫДАЧА ПРАВ
-- ============================================================================

-- 2.1. admin_bd — полный DDL/DML.
-- В PostgreSQL изменять и удалять таблицу (ALTER/DROP) может только владелец,
-- поэтому admin_bd становится владельцем существующих таблиц. Вместе с таблицей
-- ему переходят её индексы и последовательности SERIAL.
DO $$
DECLARE
    t record;
BEGIN
    FOR t IN SELECT tablename FROM pg_tables WHERE schemaname = 'public' LOOP
        EXECUTE format('ALTER TABLE public.%I OWNER TO admin_bd', t.tablename);
    END LOOP;

    -- Права на базу: подключение, временные таблицы, создание схем
    EXECUTE format('GRANT CONNECT, TEMPORARY, CREATE ON DATABASE %I TO admin_bd', current_database());
END
$$;

GRANT USAGE, CREATE ON SCHEMA public TO admin_bd;
GRANT ALL ON ALL TABLES    IN SCHEMA public TO admin_bd;
GRANT ALL ON ALL SEQUENCES IN SCHEMA public TO admin_bd;
GRANT ALL ON ALL ROUTINES  IN SCHEMA public TO admin_bd;

-- Объекты, которые суперпользователь создаст позже, тоже будут доступны admin_bd
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON TABLES    TO admin_bd;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON SEQUENCES TO admin_bd;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON FUNCTIONS TO admin_bd;

-- 2.2. seller — SELECT/INSERT/UPDATE на продажи, позиции, клиентов и остатки,
-- SELECT на товары и сотрудников. DELETE не выдаётся: продавец не удаляет чеки.
DO $$
BEGIN
    EXECUTE format('GRANT CONNECT ON DATABASE %I TO seller', current_database());
END
$$;

GRANT USAGE ON SCHEMA public TO seller;
GRANT SELECT, INSERT, UPDATE ON sales, sale_items, customers, inventory TO seller;
GRANT SELECT ON products, employees TO seller;
-- Без доступа к последовательностям INSERT в таблицы с SERIAL не сработает
GRANT USAGE, SELECT ON SEQUENCE sales_sale_id_seq,
                                sale_items_sale_item_id_seq,
                                customers_customer_id_seq TO seller;

-- 2.3. analyst — только SELECT на представления и EXECUTE на отчётные функции.
-- К базовым таблицам доступа нет. Права на конкретные объекты выдаются
-- в тех файлах, где эти объекты создаются (этапы 9, 15, 35).
DO $$
BEGIN
    EXECUTE format('GRANT CONNECT ON DATABASE %I TO analyst', current_database());
END
$$;

GRANT USAGE ON SCHEMA public TO analyst;


-- ============================================================================
-- ЭТАП 3: ОТЗЫВ ЛИШНИХ ПРАВ У PUBLIC И НАСТРОЙКА SEARCH_PATH
-- ============================================================================

-- 3.1. По умолчанию любая роль (PUBLIC) может подключаться к базе, создавать
-- временные таблицы, пользоваться схемой public и вызывать любые функции.
-- Всё это отзываем: доступ есть только у ролей из этапа 2.
DO $$
BEGIN
    EXECUTE format('REVOKE ALL ON DATABASE %I FROM PUBLIC', current_database());
END
$$;

REVOKE ALL ON SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL TABLES    IN SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL ROUTINES  IN SCHEMA public FROM PUBLIC;

-- 3.2. Новые функции и процедуры по умолчанию получают EXECUTE для PUBLIC.
-- Отключаем это для объектов, которые создают admin_bd и суперпользователь.
-- Глобальную настройку отменяют без IN SCHEMA: настройка для отдельной
-- схемы не может отозвать то, что выдано глобально.
ALTER DEFAULT PRIVILEGES REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE admin_bd REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;

-- 3.3. search_path: роли работают только со схемой public. Схема "$user"
-- исключена, чтобы одноимённая схема пользователя не перекрыла объекты магазина.
ALTER ROLE admin_bd SET search_path = public;
ALTER ROLE seller   SET search_path = public;
ALTER ROLE analyst  SET search_path = public;

-- 3.4. Ограничения сессий: долгие запросы аналитика не держат блокировки,
-- а зависшая транзакция продавца не блокирует остатки.
ALTER ROLE analyst SET statement_timeout = '60s';
ALTER ROLE seller  SET idle_in_transaction_session_timeout = '5min';
