-- Обновление цен товара

CREATE OR REPLACE FUNCTION update_product_price(
    p_product_id INT,
    p_new_cost_price DECIMAL DEFAULT NULL,
    p_new_retail_price DECIMAL DEFAULT NULL
) RETURNS VOID AS $$
DECLARE
    v_current_cost DECIMAL;
    v_current_retail DECIMAL;
BEGIN
    SELECT cost_price, retail_price
    INTO v_current_cost, v_current_retail
    FROM products
    WHERE product_id = p_product_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Product not found';
    END IF;

    IF p_new_cost_price IS NOT NULL AND p_new_cost_price < 0 THEN
        RAISE EXCEPTION 'Cost price cannot be negative';
    END IF;

    IF p_new_retail_price IS NOT NULL AND p_new_retail_price < 0 THEN
        RAISE EXCEPTION 'Retail price cannot be negative';
    END IF;

    IF p_new_retail_price IS NOT NULL AND p_new_cost_price IS NOT NULL AND p_new_retail_price < p_new_cost_price THEN
        RAISE EXCEPTION 'Retail price cannot be less than cost price';
    END IF;

    IF p_new_retail_price IS NOT NULL AND p_new_cost_price IS NULL AND p_new_retail_price < v_current_cost THEN
        RAISE EXCEPTION 'Retail price cannot be less than current cost price';
    END IF;

    UPDATE products
    SET cost_price = COALESCE(p_new_cost_price, cost_price),
        retail_price = COALESCE(p_new_retail_price, retail_price)
    WHERE product_id = p_product_id;
END;
$$ LANGUAGE plpgsql;
