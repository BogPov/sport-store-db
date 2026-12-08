-- ============================================================================
-- Назначение: Создание ролей и назначение прав доступа
-- СУБД: PostgreSQL 16
-- Запускать после init/01_schema.sql (и желательно после 02_seed.sql)
-- ============================================================================

-- Удаляем роли, если уже существуют (для повторного запуска)
DROP ROLE IF EXISTS admin_bd;
DROP ROLE IF EXISTS seller;
DROP ROLE IF EXISTS analyst;

-- 1. Роль admin_bd — полный доступ DDL/DML
CREATE ROLE admin_bd WITH
    LOGIN
    PASSWORD 'AdminBd2026!'
    CREATEDB
    CREATEROLE
    INHERIT;

-- Полные права на схему public
GRANT ALL PRIVILEGES ON SCHEMA public TO admin_bd;
GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA public TO admin_bd;
GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA public TO admin_bd;
GRANT ALL PRIVILEGES ON ALL FUNCTIONS IN SCHEMA public TO admin_bd;

-- Права на будущие объекты
ALTER DEFAULT PRIVILEGES IN SCHEMA public
    GRANT ALL PRIVILEGES ON TABLES TO admin_bd;
ALTER DEFAULT PRIVILEGES IN SCHEMA public
    GRANT ALL PRIVILEGES ON SEQUENCES TO admin_bd;
ALTER DEFAULT PRIVILEGES IN SCHEMA public
    GRANT ALL PRIVILEGES ON FUNCTIONS TO admin_bd;

-- 2. Роль seller — продавец/кассир
CREATE ROLE seller WITH
    LOGIN
    PASSWORD 'Seller2026!'
    INHERIT;

-- SELECT + INSERT + UPDATE на операционные таблицы
GRANT SELECT, INSERT, UPDATE ON sales TO seller;
GRANT SELECT, INSERT, UPDATE ON sale_items TO seller;
GRANT SELECT, INSERT, UPDATE ON customers TO seller;
GRANT SELECT, INSERT, UPDATE ON inventory TO seller;

-- Только SELECT на справочники
GRANT SELECT ON products TO seller;
GRANT SELECT ON employees TO seller;
GRANT SELECT ON categories TO seller;
GRANT SELECT ON brands TO seller;
GRANT SELECT ON suppliers TO seller;

-- Доступ к последовательностям для INSERT
GRANT USAGE, SELECT ON SEQUENCE sales_sale_id_seq TO seller;
GRANT USAGE, SELECT ON SEQUENCE sale_items_sale_item_id_seq TO seller;
GRANT USAGE, SELECT ON SEQUENCE customers_customer_id_seq TO seller;

-- 3. Роль analyst — только чтение и выполнение функций/представлений
CREATE ROLE analyst WITH
    LOGIN
    PASSWORD 'Analyst2026!'
    INHERIT;

-- Только SELECT на все таблицы
GRANT SELECT ON ALL TABLES IN SCHEMA public TO analyst;

-- EXECUTE на все функции (на будущее)
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA public TO analyst;

-- Права на будущие таблицы и функции
ALTER DEFAULT PRIVILEGES IN SCHEMA public
    GRANT SELECT ON TABLES TO analyst;
ALTER DEFAULT PRIVILEGES IN SCHEMA public
    GRANT EXECUTE ON FUNCTIONS TO analyst;

-- Комментарии к ролям
COMMENT ON ROLE admin_bd IS 'Администратор БД: полный доступ DDL/DML';
COMMENT ON ROLE seller IS 'Продавец: работа с продажами, клиентами и остатками';
COMMENT ON ROLE analyst IS 'Аналитик: только чтение данных и выполнение отчётных функций';

-- Готово
-- Пароли:
--   admin_bd  → AdminBd2026!
--   seller    → Seller2026!
--   analyst   → Analyst2026!
