-- История покупок клиента

CREATE OR REPLACE FUNCTION get_customer_history(p_customer_id INT)
RETURNS TABLE (
    sale_date TIMESTAMP,
    product_name VARCHAR,
    quantity INT,
    unit_price DECIMAL,
    discount DECIMAL,
    item_total DECIMAL
) AS $$
BEGIN
    RETURN QUERY
    SELECT
        s.sale_date,
        p.name,
        si.quantity,
        si.unit_price,
        si.discount,
        (si.quantity * si.unit_price - si.discount) AS item_total
    FROM sales s
    JOIN sale_items si ON s.sale_id = si.sale_id
    JOIN products p ON si.product_id = p.product_id
    WHERE s.customer_id = p_customer_id
    ORDER BY s.sale_date DESC, si.sale_item_id;
END;
$$ LANGUAGE plpgsql;
