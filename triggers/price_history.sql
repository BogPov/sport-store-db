-- Таблица для истории изменения цен

CREATE TABLE IF NOT EXISTS price_history (
    history_id SERIAL PRIMARY KEY,
    product_id INT NOT NULL REFERENCES products(product_id) ON DELETE CASCADE,
    old_cost_price DECIMAL(10,2),
    new_cost_price DECIMAL(10,2),
    old_retail_price DECIMAL(10,2),
    new_retail_price DECIMAL(10,2),
    changed_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP
);

COMMENT ON TABLE price_history IS 'История изменения цен товаров';
