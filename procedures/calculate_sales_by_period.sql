-- Расчет выручки и статистики продаж за период

CREATE OR REPLACE FUNCTION calculate_sales_by_period(
    p_date_from TIMESTAMP,
    p_date_to TIMESTAMP
)
RETURNS TABLE (
    total_revenue DECIMAL,
    sale_count BIGINT,
    avg_sale_amount DECIMAL
) AS $$
BEGIN
    RETURN QUERY
    SELECT
        COALESCE(SUM(total_amount), 0),
        COUNT(*),
        COALESCE(AVG(total_amount), 0)
    FROM sales
    WHERE sale_date BETWEEN p_date_from AND p_date_to;
END;
$$ LANGUAGE plpgsql;
