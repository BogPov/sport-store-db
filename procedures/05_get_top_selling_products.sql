-- Самые продаваемые товары за период

CREATE OR REPLACE FUNCTION get_top_selling_products(
    p_date_from TIMESTAMP,
    p_date_to TIMESTAMP,
    p_limit INT DEFAULT 10
)
RETURNS TABLE (
    product_name VARCHAR,
    brand_name VARCHAR,
    total_quantity BIGINT,
    total_revenue DECIMAL
) AS $$
BEGIN
    RETURN QUERY
    SELECT
        p.name,
        b.name,
        SUM(si.quantity),
        SUM(si.quantity * si.unit_price - si.discount)
    FROM sale_items si
    JOIN sales s ON si.sale_id = s.sale_id
    JOIN products p ON si.product_id = p.product_id
    LEFT JOIN brands b ON p.brand_id = b.brand_id
    WHERE s.sale_date BETWEEN p_date_from AND p_date_to
    GROUP BY p.product_id, p.name, b.name
    ORDER BY SUM(si.quantity) DESC, SUM(si.quantity * si.unit_price - si.discount) DESC
    LIMIT p_limit;
END;
$$ LANGUAGE plpgsql;
