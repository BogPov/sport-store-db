-- ============================================================================
-- Назначение: Создание схемы базы данных (DDL) для офлайн-спортивного магазина
-- СУБД: PostgreSQL 16
-- Автор: BogPov
-- Дата: 2026-12-02
-- ============================================================================

-- 1. Справочник категорий товаров
CREATE TABLE categories (
    category_id SERIAL PRIMARY KEY,
    name VARCHAR(100) NOT NULL UNIQUE,
    description TEXT
);

COMMENT ON TABLE categories IS 'Справочник категорий спортивных товаров';

-- 2. Справочник брендов
CREATE TABLE brands (
    brand_id SERIAL PRIMARY KEY,
    name VARCHAR(100) NOT NULL UNIQUE,
    country VARCHAR(50)
);

COMMENT ON TABLE brands IS 'Справочник производителей и брендов товаров';

-- 3. Поставщики
CREATE TABLE suppliers (
    supplier_id SERIAL PRIMARY KEY,
    name VARCHAR(150) NOT NULL,
    contact_person VARCHAR(100),
    phone VARCHAR(20),
    email VARCHAR(100) UNIQUE,
    inn VARCHAR(12) UNIQUE
);

COMMENT ON TABLE suppliers IS 'Поставщики товаров и их контактные реквизиты';

-- 4. Товары
CREATE TABLE products (
    product_id SERIAL PRIMARY KEY,
    sku VARCHAR(50) NOT NULL UNIQUE,
    name VARCHAR(200) NOT NULL,
    category_id INT NOT NULL REFERENCES categories(category_id),
    brand_id INT REFERENCES brands(brand_id),
    supplier_id INT REFERENCES suppliers(supplier_id),
    cost_price DECIMAL(10,2) NOT NULL CHECK (cost_price >= 0),
    retail_price DECIMAL(10,2) NOT NULL CHECK (retail_price >= 0),
    size VARCHAR(20),
    color VARCHAR(50),
    is_active BOOLEAN DEFAULT TRUE
);

COMMENT ON TABLE products IS 'Каталог товаров спортивного магазина с характеристиками и ценами';

-- 5. Клиенты
CREATE TABLE customers (
    customer_id SERIAL PRIMARY KEY,
    full_name VARCHAR(200) NOT NULL,
    phone VARCHAR(20) UNIQUE,
    email VARCHAR(100) UNIQUE,
    birth_date DATE,
    registration_date DATE DEFAULT CURRENT_DATE,
    loyalty_points INT DEFAULT 0 CHECK (loyalty_points >= 0)
);

COMMENT ON TABLE customers IS 'База клиентов магазина и их бонусные баллы';

-- 6. Сотрудники
CREATE TABLE employees (
    employee_id SERIAL PRIMARY KEY,
    full_name VARCHAR(200) NOT NULL,
    position VARCHAR(100) NOT NULL,
    phone VARCHAR(20),
    hire_date DATE NOT NULL,
    salary DECIMAL(10,2) CHECK (salary > 0)
);

COMMENT ON TABLE employees IS 'Сотрудники спортивного магазина';

-- 7. Чеки/продажи
CREATE TABLE sales (
    sale_id SERIAL PRIMARY KEY,
    sale_date TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    customer_id INT REFERENCES customers(customer_id) ON DELETE SET NULL,
    employee_id INT NOT NULL REFERENCES employees(employee_id),
    total_amount DECIMAL(12,2) NOT NULL DEFAULT 0 CHECK (total_amount >= 0),
    payment_method VARCHAR(50) NOT NULL CHECK (payment_method IN ('cash','card','online'))
);

COMMENT ON TABLE sales IS 'Заголовки чеков и информация о совершённых продажах';

-- 8. Позиции чека
CREATE TABLE sale_items (
    sale_item_id SERIAL PRIMARY KEY,
    sale_id INT NOT NULL REFERENCES sales(sale_id) ON DELETE CASCADE,
    product_id INT NOT NULL REFERENCES products(product_id),
    quantity INT NOT NULL CHECK (quantity > 0),
    unit_price DECIMAL(10,2) NOT NULL CHECK (unit_price >= 0),
    discount DECIMAL(10,2) DEFAULT 0 CHECK (discount >= 0)
);

COMMENT ON TABLE sale_items IS 'Позиции в чеках продаж (связь многие-ко-многим между продажами и товарами)';

-- 9. Остатки товаров на складе
CREATE TABLE inventory (
    product_id INT PRIMARY KEY REFERENCES products(product_id) ON DELETE CASCADE,
    quantity_on_hand INT NOT NULL DEFAULT 0 CHECK (quantity_on_hand >= 0),
    reorder_level INT NOT NULL DEFAULT 5 CHECK (reorder_level >= 0),
    last_restock_date DATE
);

COMMENT ON TABLE inventory IS 'Текущие остатки товаров на складе и пороги дозаказа';

-- Индексы
CREATE INDEX idx_products_category ON products(category_id);
CREATE INDEX idx_products_brand ON products(brand_id);
CREATE INDEX idx_sales_date ON sales(sale_date);
CREATE INDEX idx_sale_items_sale ON sale_items(sale_id);
CREATE INDEX idx_sale_items_product ON sale_items(product_id);
