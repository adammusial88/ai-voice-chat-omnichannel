-- Phase 1 / step 3: DEMO ingredient data based on STANDARD recipes, NOT the real kitchen recipes.
-- Must be checked and corrected against the kitchen recipes before production use.
-- Owner confirmed 2026-12-02: bowls 1 and 3 use soy sauce + sesame; tikka masala has cashews;
-- Sardine Fish Paste is a spread (served without bread); stock is homemade (no stock cubes).
-- Not yet confirmed: spice blend brands (mustard "may contain" rows for dishes 2 and 6 kept).
-- Re-running replaces all ingredient rows for dishes 1-7.
SET NOCOUNT ON;
SET XACT_ABORT ON;
BEGIN TRAN;

DELETE FROM dbo.dish_ingredients WHERE dish_id BETWEEN 1 AND 7;

INSERT INTO dbo.dish_ingredients (dish_id, ingredient, allergens, may_contain, note) VALUES
-- 1 Chicken Rice Bowl (teriyaki-style rice bowl)
(1, N'chicken breast', NULL, 0, NULL),
(1, N'jasmine rice', NULL, 0, NULL),
(1, N'broccoli', NULL, 0, NULL),
(1, N'carrot', NULL, 0, NULL),
(1, N'soy sauce (soybeans, wheat, salt)', N'soy,gluten', 0, N'standard brewed soy sauce contains wheat'),
(1, N'mirin', NULL, 0, NULL),
(1, N'brown sugar', NULL, 0, NULL),
(1, N'garlic', NULL, 0, NULL),
(1, N'ginger', NULL, 0, NULL),
(1, N'rapeseed oil', NULL, 0, NULL),
(1, N'sesame seeds', N'sesame', 0, NULL),
(1, N'spring onion', NULL, 0, NULL),
-- 2 Vegan Chickpea Curry
(2, N'chickpeas', NULL, 0, NULL),
(2, N'coconut milk', NULL, 0, N'coconut is not one of the 14 EU allergens'),
(2, N'chopped tomatoes', NULL, 0, NULL),
(2, N'onion', NULL, 0, NULL),
(2, N'garlic', NULL, 0, NULL),
(2, N'ginger', NULL, 0, NULL),
(2, N'spinach', NULL, 0, NULL),
(2, N'curry powder (turmeric, coriander, cumin, fenugreek, chili, celery seed)', N'celery', 0, NULL),
(2, N'curry powder (traces)', N'mustard', 1, N'commercial curry powders often contain or may contain mustard'),
(2, N'rapeseed oil', NULL, 0, NULL),
(2, N'lemon juice', NULL, 0, NULL),
(2, N'basmati rice', NULL, 0, NULL),
(2, N'fresh coriander', NULL, 0, NULL),
(2, N'salt', NULL, 0, NULL),
-- 3 Salmon Quinoa Bowl
(3, N'salmon fillet', N'fish', 0, NULL),
(3, N'quinoa', NULL, 0, NULL),
(3, N'edamame (soybeans)', N'soy', 0, NULL),
(3, N'avocado', NULL, 0, NULL),
(3, N'cucumber', NULL, 0, NULL),
(3, N'carrot', NULL, 0, NULL),
(3, N'soy sauce (soybeans, wheat, salt)', N'soy,gluten', 0, N'standard brewed soy sauce contains wheat'),
(3, N'toasted sesame oil', N'sesame', 0, NULL),
(3, N'sesame seeds', N'sesame', 0, NULL),
(3, N'rice vinegar', NULL, 0, NULL),
(3, N'honey', NULL, 0, NULL),
(3, N'lime juice', NULL, 0, NULL),
(3, N'ginger', NULL, 0, NULL),
(3, N'spring onion', NULL, 0, NULL),
-- 4 Beef Chili (chili con carne with rice)
(4, N'minced beef', NULL, 0, NULL),
(4, N'red kidney beans', NULL, 0, NULL),
(4, N'chopped tomatoes', NULL, 0, NULL),
(4, N'tomato paste', NULL, 0, NULL),
(4, N'onion', NULL, 0, NULL),
(4, N'garlic', NULL, 0, NULL),
(4, N'red bell pepper', NULL, 0, NULL),
(4, N'chili, cumin, smoked paprika, oregano', NULL, 0, NULL),
(4, N'homemade beef stock (beef bones, carrot, parsley root, celeriac, leek, onion)', N'celery', 0, N'made in-house with a standard recipe, no stock cube (confirmed by owner 2026-12-02)'),
(4, N'rapeseed oil', NULL, 0, NULL),
(4, N'long-grain rice', NULL, 0, NULL),
(4, N'salt, black pepper', NULL, 0, NULL),
-- 5 Ramen Shoyu
(5, N'wheat ramen noodles (wheat flour, water, salt, kansui)', N'gluten', 0, NULL),
(5, N'ramen noodles (traces)', N'eggs', 1, N'many ramen noodles contain or may contain egg'),
(5, N'chicken and pork bone broth', NULL, 0, NULL),
(5, N'dashi (kombu seaweed, bonito flakes)', N'fish', 0, N'bonito = katsuobushi, dried fish'),
(5, N'shoyu tare: soy sauce (soybeans, wheat, salt)', N'soy,gluten', 0, NULL),
(5, N'mirin', NULL, 0, NULL),
(5, N'sake', NULL, 0, NULL),
(5, N'chashu pork belly marinated in soy sauce', N'soy,gluten', 0, NULL),
(5, N'marinated soft-boiled egg (ajitama)', N'eggs,soy,gluten', 0, NULL),
(5, N'menma (fermented bamboo shoots)', NULL, 0, NULL),
(5, N'nori seaweed', NULL, 0, NULL),
(5, N'spring onion', NULL, 0, NULL),
(5, N'garlic, ginger', NULL, 0, NULL),
(5, N'toasted sesame oil', N'sesame', 0, NULL),
-- 6 Chicken Tikka Masala (with basmati rice)
(6, N'chicken thigh', NULL, 0, NULL),
(6, N'natural yogurt (marinade)', N'milk', 0, NULL),
(6, N'garam masala, Kashmiri chili, turmeric, cumin', NULL, 0, NULL),
(6, N'spice mix (traces)', N'mustard', 1, N'commercial spice blends often contain or may contain mustard'),
(6, N'garlic, ginger', NULL, 0, NULL),
(6, N'lemon juice', NULL, 0, NULL),
(6, N'onion', NULL, 0, NULL),
(6, N'tomato passata', NULL, 0, NULL),
(6, N'butter', N'milk', 0, NULL),
(6, N'cream', N'milk', 0, NULL),
(6, N'cashew nut paste', N'nuts', 0, N'many standard recipes use cashews or ground almonds; remove if the kitchen does not'),
(6, N'dried fenugreek leaves (kasuri methi)', NULL, 0, NULL),
(6, N'sugar, salt', NULL, 0, NULL),
(6, N'rapeseed oil', NULL, 0, NULL),
(6, N'basmati rice', NULL, 0, NULL),
(6, N'fresh coriander', NULL, 0, NULL),
-- 7 Sardine Fish Paste (Polish-style sardine spread)
(7, N'sardines in oil', N'fish', 0, NULL),
(7, N'twaróg (curd cheese)', N'milk', 0, NULL),
(7, N'hard-boiled egg', N'eggs', 0, NULL),
(7, N'mayonnaise (rapeseed oil, egg yolk, mustard, vinegar)', N'eggs,mustard', 0, NULL),
(7, N'onion and chives', NULL, 0, NULL),
(7, N'tomato paste', NULL, 0, NULL),
(7, N'lemon juice', NULL, 0, NULL),
(7, N'salt, black pepper', NULL, 0, NULL);

UPDATE dbo.menu_items SET recipe_note = v.note
FROM dbo.menu_items m JOIN (VALUES
 (1, N'DEMO: standard teriyaki chicken rice bowl; soy sauce (wheat) and sesame per typical recipes.'),
 (2, N'DEMO: standard vegan chickpea curry; curry powder with celery, mustard traces per typical UK/EU labels.'),
 (3, N'DEMO: standard soy-sesame salmon quinoa bowl (typical recipes: soy sauce, sesame oil, edamame).'),
 (4, N'DEMO: standard chili con carne with homemade beef stock (celeriac in the soup vegetables).'),
 (5, N'DEMO: standard shoyu ramen; wheat/soy/egg/bonito per Nissin and Kikkoman labels.'),
 (6, N'DEMO: standard tikka masala; milk, cashew, mustard per Spice Tailor, Sainsbury''s, Mumtaz labels.'),
 (7, N'DEMO: standard Polish sardine spread (sardines, twaróg, egg, mayonnaise).')
) v(id, note) ON v.id = m.id;

COMMIT;
