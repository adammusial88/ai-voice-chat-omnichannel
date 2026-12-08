-- Phase 1 / step 1: portion_g + recipe_note columns, 3 new dishes.
-- Safe to re-run. Does not change or drop the existing `allergens` column.
SET NOCOUNT ON;

IF COL_LENGTH('dbo.menu_items', 'portion_g') IS NULL
    ALTER TABLE dbo.menu_items ADD portion_g INT NULL;
IF COL_LENGTH('dbo.menu_items', 'recipe_note') IS NULL
    ALTER TABLE dbo.menu_items ADD recipe_note NVARCHAR(400) NULL;
GO

-- New dishes (ids 5-7). Works whether or not id is an IDENTITY column.
DECLARE @ident BIT = COLUMNPROPERTY(OBJECT_ID('dbo.menu_items'), 'id', 'IsIdentity');
IF @ident = 1 EXEC(N'SET IDENTITY_INSERT dbo.menu_items ON;
INSERT INTO dbo.menu_items (id, name, price, allergens, active)
SELECT v.id, v.name, v.price, v.allergens, 0  -- inactive until v_menu + new prompt are live (sql/05)
FROM (VALUES (5, N''Ramen Shoyu'', 32.00, N''see dish_ingredients''),
             (6, N''Chicken Tikka Masala'', 33.00, N''see dish_ingredients''),
             (7, N''Sardine Fish Paste'', 28.00, N''see dish_ingredients'')) v(id, name, price, allergens)
WHERE NOT EXISTS (SELECT 1 FROM dbo.menu_items m WHERE m.id = v.id);
SET IDENTITY_INSERT dbo.menu_items OFF;');
ELSE
INSERT INTO dbo.menu_items (id, name, price, allergens, active)
SELECT v.id, v.name, v.price, v.allergens, 0  -- inactive until v_menu + new prompt are live (sql/05)
FROM (VALUES (5, N'Ramen Shoyu', 32.00, N'see dish_ingredients'),
             (6, N'Chicken Tikka Masala', 33.00, N'see dish_ingredients'),
             (7, N'Sardine Fish Paste', 28.00, N'see dish_ingredients')) v(id, name, price, allergens)
WHERE NOT EXISTS (SELECT 1 FROM dbo.menu_items m WHERE m.id = v.id);
GO

-- Portions: user decision 2026-12-02, all dishes 450 g.
UPDATE dbo.menu_items SET portion_g = 450 WHERE id BETWEEN 1 AND 7;

SELECT id, name, price, portion_g, allergens, active FROM dbo.menu_items ORDER BY id;
