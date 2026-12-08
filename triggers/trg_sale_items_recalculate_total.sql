-- Пересчет total_amount при изменении позиций чека

CREATE OR REPLACE FUNCTION fn_sale_items_recalculate_total()
RETURNS TRIGGER AS $$
DECLARE
    v_sale_id INT;
BEGIN
    IF TG_OP = 'DELETE' THEN
        v_sale_id := OLD.sale_id;
    ELSE
        v_sale_id := NEW.sale_id;
    END IF;

    UPDATE sales
    SET total_amount = COALESCE((
        SELECT SUM(quantity * unit_price - discount)
        FROM sale_items
        WHERE sale_id = v_sale_id
    ), 0)
    WHERE sale_id = v_sale_id;

    RETURN COALESCE(NEW, OLD);
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_sale_items_recalculate_total ON sale_items;
CREATE TRIGGER trg_sale_items_recalculate_total
AFTER INSERT OR UPDATE OR DELETE ON sale_items
FOR EACH ROW
EXECUTE FUNCTION fn_sale_items_recalculate_total();
