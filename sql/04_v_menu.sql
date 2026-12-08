-- Phase 1 / step 4: single source of truth for the agent's menu (Load Menu reads this view).
-- allergens / may_contain derived from dbo.dish_ingredients; the old menu_items.allergens column is NOT used.
SET NOCOUNT ON;
GO
CREATE OR ALTER VIEW dbo.v_menu AS
SELECT
    m.id,
    m.name,
    m.price,
    m.portion_g,
    (SELECT STRING_AGG(a.code, N', ') WITHIN GROUP (ORDER BY a.code)
       FROM (SELECT DISTINCT LTRIM(RTRIM(s.value)) AS code
               FROM dbo.dish_ingredients di
               CROSS APPLY STRING_SPLIT(di.allergens, N',') s
              WHERE di.dish_id = m.id AND di.may_contain = 0) a) AS allergens,
    (SELECT STRING_AGG(a.code, N', ') WITHIN GROUP (ORDER BY a.code)
       FROM (SELECT DISTINCT LTRIM(RTRIM(s.value)) AS code
               FROM dbo.dish_ingredients di
               CROSS APPLY STRING_SPLIT(di.allergens, N',') s
              WHERE di.dish_id = m.id AND di.may_contain = 1
                AND NOT EXISTS (SELECT 1 FROM dbo.dish_ingredients d2
                                CROSS APPLY STRING_SPLIT(d2.allergens, N',') s2
                                WHERE d2.dish_id = m.id AND d2.may_contain = 0
                                  AND LTRIM(RTRIM(s2.value)) = LTRIM(RTRIM(s.value)))) a) AS may_contain,
    (SELECT STRING_AGG(di.ingredient, N'; ') WITHIN GROUP (ORDER BY di.id)
       FROM dbo.dish_ingredients di
      WHERE di.dish_id = m.id AND di.may_contain = 0) AS ingredients,
    m.recipe_note
FROM dbo.menu_items m
WHERE m.active = 1;
GO
