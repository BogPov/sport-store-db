-- Создание чека с позициями, обновление остатков и начисление баллов

CREATE OR REPLACE FUNCTION create_sale(
    p_customer_id INT,
    p_employee_id INT,
    p_payment_method VARCHAR,
    p_product_ids INT[],
    p_quantities INT[],
    p_unit_prices DECIMAL[],
    p_discounts DECIMAL[]
) RETURNS INT AS $$
DECLARE
    v_sale_id INT;
    v_total DECIMAL(12,2) := 0;
    v_i INT;
    v_points INT;
BEGIN
    IF array_length(p_product_ids, 1) IS NULL OR
       array_length(p_product_ids, 1) <> array_length(p_quantities, 1) OR
       array_length(p_product_ids, 1) <> array_length(p_unit_prices, 1) OR
       array_length(p_product_ids, 1) <> array_length(p_discounts, 1) THEN
        RAISE EXCEPTION 'Arrays must have the same length';
    END IF;

    INSERT INTO sales (customer_id, employee_id, payment_method, total_amount)
    VALUES (p_customer_id, p_employee_id, p_payment_method, 0)
    RETURNING sale_id INTO v_sale_id;

    FOR v_i IN 1..array_length(p_product_ids, 1) LOOP
        INSERT INTO sale_items (sale_id, product_id, quantity, unit_price, discount)
        VALUES (v_sale_id, p_product_ids[v_i], p_quantities[v_i], p_unit_prices[v_i], COALESCE(p_discounts[v_i], 0));

        UPDATE inventory
        SET quantity_on_hand = quantity_on_hand - p_quantities[v_i]
        WHERE product_id = p_product_ids[v_i];

        v_total := v_total + (p_quantities[v_i] * p_unit_prices[v_i] - COALESCE(p_discounts[v_i], 0));
    END LOOP;

    UPDATE sales SET total_amount = v_total WHERE sale_id = v_sale_id;

    IF p_customer_id IS NOT NULL THEN
        v_points := FLOOR(v_total / 100);
        UPDATE customers
        SET loyalty_points = loyalty_points + v_points
        WHERE customer_id = p_customer_id;
    END IF;

    RETURN v_sale_id;
END;
$$ LANGUAGE plpgsql;
