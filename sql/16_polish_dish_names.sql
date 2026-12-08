-- 2026-12-06: Polish phone agent (Warsaw, PLN). Polish dish names for the phone line.
-- Additive only (new column). Order: run THIS script, then re-run sql/13 (usp_place_order uses name_pl for @lang='pl').
-- Names are only filled where still empty, so owner changes are kept on re-run. Safe to re-run.
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF COL_LENGTH('dbo.menu_items', 'name_pl') IS NULL ALTER TABLE dbo.menu_items ADD name_pl NVARCHAR(100) NULL;
GO
UPDATE m SET name_pl = ISNULL(m.name_pl, s.name_pl)
FROM dbo.menu_items AS m
JOIN (VALUES
    (1, N'Bowl z kurczakiem i ryżem'),
    (2, N'Wegańskie curry z ciecierzycą'),
    (3, N'Bowl z łososiem i komosą ryżową'),
    (4, N'Chili z wołowiną'),
    (5, N'Ramen shoyu'),
    (6, N'Kurczak tikka masala'),
    (7, N'Pasta z sardynek')
) AS s (id, name_pl) ON s.id = m.id;
SELECT id, name, name_de, name_pl, price AS price_pln, price_eur FROM dbo.menu_items ORDER BY id;
