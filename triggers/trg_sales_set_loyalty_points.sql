-- Начисление баллов лояльности при изменении суммы чека

CREATE OR REPLACE FUNCTION fn_sales_set_loyalty_points()
RETURNS TRIGGER AS $$
DECLARE
    v_points_diff INT;
BEGIN
    IF NEW.customer_id IS NULL THEN
        RETURN NEW;
    END IF;

    IF TG_OP = 'INSERT' THEN
        v_points_diff := FLOOR(NEW.total_amount / 100);
    ELSIF TG_OP = 'UPDATE' AND OLD.total_amount IS DISTINCT FROM NEW.total_amount THEN
        v_points_diff := FLOOR(NEW.total_amount / 100) - FLOOR(COALESCE(OLD.total_amount, 0) / 100);
    ELSE
        RETURN NEW;
    END IF;

    UPDATE customers
    SET loyalty_points = loyalty_points + v_points_diff
    WHERE customer_id = NEW.customer_id;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_sales_set_loyalty_points ON sales;
CREATE TRIGGER trg_sales_set_loyalty_points
AFTER INSERT OR UPDATE OF total_amount ON sales
FOR EACH ROW
EXECUTE FUNCTION fn_sales_set_loyalty_points();
