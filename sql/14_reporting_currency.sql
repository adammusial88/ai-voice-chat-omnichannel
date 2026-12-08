-- 2026-12-04: reporting currency for the KPI dashboard. Orders keep their own currency (orders.currency);
-- the dashboard shows revenue in PLN, converting other currencies with delivery_areas.fx_to_pln (fixed reporting rate,
-- change it here when needed). Run before sql/09_kpi_dashboard.sql. Additive only. Safe to re-run.
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
IF COL_LENGTH('dbo.delivery_areas', 'fx_to_pln') IS NULL
    ALTER TABLE dbo.delivery_areas ADD fx_to_pln DECIMAL(9,4) NOT NULL CONSTRAINT DF_delivery_areas_fx DEFAULT 1;
GO
UPDATE dbo.delivery_areas SET fx_to_pln = 1.0000 WHERE currency = 'PLN';
UPDATE dbo.delivery_areas SET fx_to_pln = 4.2500 WHERE currency = 'EUR';   -- reporting rate, not a live exchange rate
GO
-- Orders with their PLN value for reporting.
CREATE OR ALTER VIEW dbo.v_orders_report AS
SELECT o.*,
       ISNULL((SELECT TOP 1 a.fx_to_pln FROM dbo.delivery_areas AS a WHERE a.currency = o.currency), 1) AS fx,
       o.total * ISNULL((SELECT TOP 1 a.fx_to_pln FROM dbo.delivery_areas AS a WHERE a.currency = o.currency), 1) AS total_pln
FROM dbo.orders AS o;
GO
