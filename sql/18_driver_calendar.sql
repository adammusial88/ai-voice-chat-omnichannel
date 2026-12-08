-- 2026-12-07: driver calendar (Google Calendar "FitFoodPrep – Touren").
-- n8n workflow "Driver calendar sync" polls every minute for orders without an event (outbox pattern: voice and chat
-- need no change; a Google outage is caught up on the next run) and stores the created event id here.
-- Additive only. Safe to re-run.
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
IF COL_LENGTH('dbo.orders', 'calendar_event_id') IS NULL ALTER TABLE dbo.orders ADD calendar_event_id NVARCHAR(200) NULL;
GO
-- Orders that still need a calendar entry (upcoming, not cancelled). Old orders without a window = 17:00-21:00.
CREATE OR ALTER VIEW dbo.v_calendar_outbox
AS
SELECT o.id, o.order_ref, CONVERT(VARCHAR(10), o.delivery_date, 23) AS delivery_date,
       ISNULL(o.delivery_window, N'17:00-21:00') AS delivery_window,
       o.street, o.building, o.apartment, o.postcode, o.city, o.phone, o.items, o.total, o.currency, o.channel
FROM dbo.orders AS o
WHERE o.calendar_event_id IS NULL
  AND o.order_ref IS NOT NULL
  AND o.status <> N'cancelled'
  AND o.delivery_date >= CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Central European Standard Time' AS DATE);
GO
-- Cancelled orders that still have an event: "Driver calendar sync" deletes the event and clears the id.
CREATE OR ALTER VIEW dbo.v_calendar_cancelled
AS
SELECT o.id, o.order_ref, o.calendar_event_id
FROM dbo.orders AS o
WHERE o.status = N'cancelled' AND o.calendar_event_id IS NOT NULL;
GO
SELECT COUNT(*) AS waiting_for_calendar FROM dbo.v_calendar_outbox;
