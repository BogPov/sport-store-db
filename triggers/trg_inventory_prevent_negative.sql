-- Запрет отрицательных остатков

CREATE OR REPLACE FUNCTION fn_inventory_prevent_negative()
RETURNS TRIGGER AS $$
BEGIN
    IF NEW.quantity_on_hand < 0 THEN
        RAISE EXCEPTION 'Insufficient stock for product_id %: requested decrease would result in %', NEW.product_id, NEW.quantity_on_hand;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_inventory_prevent_negative ON inventory;
CREATE TRIGGER trg_inventory_prevent_negative
BEFORE UPDATE ON inventory
FOR EACH ROW
EXECUTE FUNCTION fn_inventory_prevent_negative();
