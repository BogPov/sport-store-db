-- Проверка цен товара

CREATE OR REPLACE FUNCTION fn_products_price_check()
RETURNS TRIGGER AS $$
BEGIN
    IF NEW.cost_price < 0 OR NEW.retail_price < 0 THEN
        RAISE EXCEPTION 'Prices cannot be negative';
    END IF;
    IF NEW.retail_price < NEW.cost_price THEN
        RAISE EXCEPTION 'Retail price cannot be less than cost price';
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_products_price_check ON products;
CREATE TRIGGER trg_products_price_check
BEFORE INSERT OR UPDATE ON products
FOR EACH ROW
EXECUTE FUNCTION fn_products_price_check();
