-- Корректировка остатков при изменении позиций чека

CREATE OR REPLACE FUNCTION fn_sale_items_update_inventory()
RETURNS TRIGGER AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        UPDATE inventory
        SET quantity_on_hand = quantity_on_hand - NEW.quantity
        WHERE product_id = NEW.product_id;
        RETURN NEW;
    ELSIF TG_OP = 'UPDATE' THEN
        UPDATE inventory
        SET quantity_on_hand = quantity_on_hand + OLD.quantity - NEW.quantity
        WHERE product_id = NEW.product_id;
        RETURN NEW;
    ELSIF TG_OP = 'DELETE' THEN
        UPDATE inventory
        SET quantity_on_hand = quantity_on_hand + OLD.quantity
        WHERE product_id = OLD.product_id;
        RETURN OLD;
    END IF;
    RETURN NULL;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_sale_items_update_inventory ON sale_items;
CREATE TRIGGER trg_sale_items_update_inventory
AFTER INSERT OR UPDATE OR DELETE ON sale_items
FOR EACH ROW
EXECUTE FUNCTION fn_sale_items_update_inventory();
