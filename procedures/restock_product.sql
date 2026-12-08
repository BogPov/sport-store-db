-- Пополнение остатков товара на складе

CREATE OR REPLACE FUNCTION restock_product(
    p_product_id INT,
    p_quantity INT,
    p_restock_date DATE DEFAULT CURRENT_DATE
) RETURNS VOID AS $$
BEGIN
    IF p_quantity <= 0 THEN
        RAISE EXCEPTION 'Quantity must be positive';
    END IF;

    UPDATE inventory
    SET quantity_on_hand = quantity_on_hand + p_quantity,
        last_restock_date = p_restock_date
    WHERE product_id = p_product_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Product not found in inventory';
    END IF;
END;
$$ LANGUAGE plpgsql;
