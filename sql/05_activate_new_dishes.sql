-- Phase 1: run ONLY after dish_ingredients data is approved/loaded, Load Menu reads dbo.v_menu
-- and the new agent prompt is live.
SET NOCOUNT ON;
UPDATE dbo.menu_items SET active = 1 WHERE id IN (5, 6, 7);
SELECT id, name, price, portion_g, allergens, may_contain FROM dbo.v_menu ORDER BY id;
