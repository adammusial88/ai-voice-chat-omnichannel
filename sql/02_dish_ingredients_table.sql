-- Phase 1 / step 2: ingredient table. Safe to re-run.
-- allergens: comma-separated codes from the 14 EU allergens (Reg. (EU) 1169/2011, Annex II):
-- gluten, crustaceans, eggs, fish, peanuts, soy, milk, nuts, celery, mustard, sesame, sulphites, lupin, molluscs
-- may_contain = 1: the row's allergens are traces / cross-contact only, not an ingredient.
SET NOCOUNT ON;

IF OBJECT_ID('dbo.dish_ingredients', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.dish_ingredients (
        id          INT IDENTITY(1,1) PRIMARY KEY,
        dish_id     INT NOT NULL CONSTRAINT FK_dish_ingredients_menu_items REFERENCES dbo.menu_items(id),
        ingredient  NVARCHAR(120) NOT NULL,
        allergens   NVARCHAR(100) NULL,
        may_contain BIT NOT NULL CONSTRAINT DF_dish_ingredients_may_contain DEFAULT 0,
        note        NVARCHAR(200) NULL
    );
    CREATE INDEX IX_dish_ingredients_dish ON dbo.dish_ingredients(dish_id);
END
