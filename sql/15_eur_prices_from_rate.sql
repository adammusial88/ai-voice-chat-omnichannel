-- 2026-12-04: owner decision - Berlin EUR prices are the PLN prices converted at the ONE reporting rate
-- (dbo.delivery_areas.fx_to_pln for EUR, sql/14), rounded to 0.10 EUR. Replaces the proposed values from sql/13
-- (those were ~30% above the converted price without explanation). Re-run after changing a PLN price or the rate.
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
GO
DECLARE @fx DECIMAL(9,4) = (SELECT TOP 1 fx_to_pln FROM dbo.delivery_areas WHERE currency = 'EUR' AND active = 1);
UPDATE dbo.menu_items SET price_eur = ROUND(price / @fx, 1) WHERE @fx > 0;
SELECT id, name, price AS price_pln, price_eur, @fx AS rate FROM dbo.menu_items ORDER BY id;
GO
