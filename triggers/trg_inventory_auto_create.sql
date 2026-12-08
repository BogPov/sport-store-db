-- Автоматическое создание записи в inventory при добавлении товара

CREATE OR REPLACE FUNCTION fn_inventory_auto_create()
RETURNS TRIGGER AS $$
BEGIN
    INSERT INTO inventory (product_id, quantity_on_hand, reorder_level)
    VALUES (NEW.product_id, 0, 5)
    ON CONFLICT (product_id) DO NOTHING;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_inventory_auto_create ON products;
CREATE TRIGGER trg_inventory_auto_create
AFTER INSERT ON products
FOR EACH ROW
EXECUTE FUNCTION fn_inventory_auto_create();
