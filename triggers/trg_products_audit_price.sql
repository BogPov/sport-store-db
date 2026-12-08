-- Аудит изменения цен товара

CREATE OR REPLACE FUNCTION fn_products_audit_price()
RETURNS TRIGGER AS $$
BEGIN
    IF TG_OP = 'UPDATE' AND (
        OLD.cost_price IS DISTINCT FROM NEW.cost_price OR
        OLD.retail_price IS DISTINCT FROM NEW.retail_price
    ) THEN
        INSERT INTO price_history (
            product_id,
            old_cost_price,
            new_cost_price,
            old_retail_price,
            new_retail_price
        ) VALUES (
            NEW.product_id,
            OLD.cost_price,
            NEW.cost_price,
            OLD.retail_price,
            NEW.retail_price
        );
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_products_audit_price ON products;
CREATE TRIGGER trg_products_audit_price
AFTER UPDATE ON products
FOR EACH ROW
EXECUTE FUNCTION fn_products_audit_price();
