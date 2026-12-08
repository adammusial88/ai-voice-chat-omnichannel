-- 2026-12-07: one driver calendar per city (owner): Berlin = "FitFoodPrep – Touren" (German),
-- Warszawa = "FitFoodPrep – Trasy Warszawa" (Polish). The calendar is configuration of the delivery area, not code.
--   * delivery_areas.calendar_id: target calendar per city.
--   * orders.calendar_id: calendar the order's event currently lives in.
--   * v_calendar_outbox: + target calendar, language, time zone.
--   * v_calendar_to_remove (replaces v_calendar_cancelled): events of cancelled orders AND events in the wrong
--     calendar (e.g. after a calendar change). "Driver calendar sync" deletes them and clears the ids, so the
--     outbox re-creates the event in the right calendar on the next run (self-healing).
-- Additive only. Safe to re-run.
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
IF COL_LENGTH('dbo.delivery_areas', 'calendar_id') IS NULL ALTER TABLE dbo.delivery_areas ADD calendar_id NVARCHAR(200) NULL;
IF COL_LENGTH('dbo.orders', 'calendar_id')         IS NULL ALTER TABLE dbo.orders ADD calendar_id NVARCHAR(200) NULL;
GO
UPDATE dbo.delivery_areas SET calendar_id = N'BERLIN_CALENDAR_ID@group.calendar.google.com' WHERE code = 'BER';
UPDATE dbo.delivery_areas SET calendar_id = N'WARSAW_CALENDAR_ID@group.calendar.google.com' WHERE code = 'WAW';
-- Events created before this script all went to the first calendar ("Touren").
UPDATE dbo.orders SET calendar_id = N'BERLIN_CALENDAR_ID@group.calendar.google.com'
WHERE calendar_event_id IS NOT NULL AND calendar_id IS NULL;
GO
CREATE OR ALTER VIEW dbo.v_calendar_outbox
AS
SELECT o.id, o.order_ref, CONVERT(VARCHAR(10), o.delivery_date, 23) AS delivery_date,
       ISNULL(o.delivery_window, N'17:00-21:00') AS delivery_window,
       o.street, o.building, o.apartment, o.postcode, o.city, o.phone, o.items, o.total, o.currency, o.channel,
       a.calendar_id, LOWER(a.country) AS lang,
       CASE a.country WHEN 'PL' THEN 'Europe/Warsaw' ELSE 'Europe/Berlin' END AS time_zone
FROM dbo.orders AS o
JOIN dbo.delivery_areas AS a ON a.city = o.city
WHERE o.calendar_event_id IS NULL
  AND o.order_ref IS NOT NULL
  AND o.status <> N'cancelled'
  AND a.calendar_id IS NOT NULL
  AND o.delivery_date >= CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Central European Standard Time' AS DATE);
GO
CREATE OR ALTER VIEW dbo.v_calendar_to_remove
AS
SELECT o.id, o.order_ref, o.calendar_event_id, o.calendar_id,
       CASE WHEN o.status = N'cancelled' THEN 'cancelled' ELSE 'wrong_calendar' END AS reason
FROM dbo.orders AS o
LEFT JOIN dbo.delivery_areas AS a ON a.city = o.city
WHERE o.calendar_event_id IS NOT NULL
  AND (o.status = N'cancelled' OR o.calendar_id IS NULL OR a.calendar_id IS NULL OR o.calendar_id <> a.calendar_id);
GO
IF OBJECT_ID(N'dbo.v_calendar_cancelled', N'V') IS NOT NULL DROP VIEW dbo.v_calendar_cancelled;   -- replaced by v_calendar_to_remove (created in sql/18 today, used only by the sync workflow)
GO
SELECT o.order_ref, o.city, r.reason FROM dbo.v_calendar_to_remove AS r JOIN dbo.orders AS o ON o.id = r.id;
