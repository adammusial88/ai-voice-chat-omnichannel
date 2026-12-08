-- KPI dashboard data layer. Used by the n8n workflow "KPI dashboard" (GET /webhook/kpi?days=7|30|90).
-- All dates are shown in Europe/Warsaw; created_at columns are UTC. Safe to re-run.
-- Revenue is in PLN: EUR orders are converted via dbo.v_orders_report (sql/14, run that first).
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

-- One row per ordered dish. New orders use order_items; older orders (before Phase 2) only have JSON in orders.items.
CREATE OR ALTER VIEW dbo.v_order_lines AS
SELECT oi.order_id, oi.dish_id, oi.qty, oi.unit_price
FROM dbo.order_items AS oi
UNION ALL
SELECT o.id, j.dish_id, j.qty, j.unit_price
FROM dbo.orders AS o
CROSS APPLY OPENJSON(CASE WHEN ISJSON(o.items) = 1 THEN o.items ELSE N'[]' END)
     WITH (dish_id INT '$.id', qty INT '$.qty', unit_price DECIMAL(9,2) '$.price') AS j
WHERE NOT EXISTS (SELECT 1 FROM dbo.order_items AS x WHERE x.order_id = o.id);
GO

CREATE OR ALTER PROCEDURE dbo.usp_kpi_dashboard
    @days INT = 30
AS
BEGIN
    SET NOCOUNT ON;
    IF @days NOT IN (7, 30, 90) SET @days = 30;

    DECLARE @tz   SYSNAME   = N'Central European Standard Time';
    DECLARE @now  DATETIME2 = SYSUTCDATETIME();
    DECLARE @from DATETIME2 = DATEADD(DAY, -@days, @now);
    DECLARE @prev DATETIME2 = DATEADD(DAY, -2 * @days, @now);
    DECLARE @today DATE     = CAST(SYSDATETIMEOFFSET() AT TIME ZONE @tz AS DATE);
    DECLARE @thisWeek DATE  = DATEADD(DAY, -(DATEDIFF(DAY, '19000101', @today) % 7), @today);  -- Monday

    ;WITH o_local AS (
        SELECT o.*, CAST(CAST(o.created_at AS DATETIMEOFFSET) AT TIME ZONE @tz AS DATE) AS local_day
        FROM dbo.v_orders_report AS o
    ),
    o_week AS (
        SELECT *, DATEADD(DAY, -(DATEDIFF(DAY, '19000101', local_day) % 7), local_day) AS wk FROM o_local
    ),
    nums AS (
        SELECT TOP (90) ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) - 1 AS n FROM sys.all_objects
    )
    SELECT
        @days AS days,
        CONVERT(VARCHAR(16), CAST(SYSDATETIMEOFFSET() AT TIME ZONE @tz AS DATETIME2), 120) AS generated_at,
        (SELECT
            (SELECT COUNT(*) FROM dbo.orders WHERE created_at >= @from) AS orders,
            (SELECT COUNT(*) FROM dbo.orders WHERE created_at >= @prev AND created_at < @from) AS orders_prev,
            (SELECT ISNULL(SUM(total_pln), 0) FROM dbo.v_orders_report WHERE created_at >= @from) AS revenue,
            (SELECT ISNULL(SUM(total_pln), 0) FROM dbo.v_orders_report WHERE created_at >= @prev AND created_at < @from) AS revenue_prev,
            (SELECT r.currency, SUM(r.total) AS total, COUNT(*) AS orders, MAX(r.fx) AS fx
               FROM dbo.v_orders_report AS r WHERE r.created_at >= @from GROUP BY r.currency ORDER BY r.currency DESC
               FOR JSON PATH) AS revenue_by_currency,
            (SELECT ISNULL(SUM(l.qty), 0) FROM dbo.v_order_lines AS l JOIN dbo.orders AS o ON o.id = l.order_id WHERE o.created_at >= @from) AS portions,
            (SELECT COUNT(*) FROM (SELECT DISTINCT channel, sender_id FROM dbo.messages WHERE direction = N'in' AND created_at >= @from) AS c) AS customers,
            (SELECT COUNT(*) FROM (SELECT DISTINCT channel, sender_id FROM dbo.orders WHERE created_at >= @from) AS c) AS customers_ordered,
            (SELECT COUNT(*) FROM dbo.messages WHERE direction = N'out' AND created_at >= @from) AS replies,
            (SELECT COUNT(*) FROM dbo.messages WHERE direction = N'out' AND created_at >= @from AND needs_human = 1) AS handovers,
            -- per conversation (= customer per channel); rows still on channel 'bot' could not be linked and are left out
            (SELECT COUNT(*) FROM (SELECT DISTINCT channel, sender_id FROM dbo.messages WHERE direction = N'out' AND channel <> N'bot' AND created_at >= @from) AS c) AS conversations,
            (SELECT COUNT(*) FROM (SELECT DISTINCT channel, sender_id FROM dbo.messages WHERE direction = N'out' AND channel <> N'bot' AND needs_human = 1 AND created_at >= @from) AS c) AS conversations_handed,
            (SELECT COUNT(*) FROM dbo.order_drafts) AS open_drafts
         FOR JSON PATH, WITHOUT_ARRAY_WRAPPER) AS tiles,
        (SELECT CONVERT(VARCHAR(10), w.wk, 23) AS week, COUNT(o.id) AS orders, ISNULL(SUM(o.total_pln), 0) AS revenue
           FROM (SELECT DATEADD(WEEK, -n, @thisWeek) AS wk FROM nums WHERE n < 12) AS w
           LEFT JOIN o_week AS o ON o.wk = w.wk
          GROUP BY w.wk ORDER BY w.wk
          FOR JSON PATH) AS weekly,
        (SELECT CONVERT(VARCHAR(10), d.day, 23) AS day,
                (SELECT COUNT(*) FROM dbo.messages AS m
                  WHERE m.direction = N'in'
                    AND CAST(CAST(m.created_at AS DATETIMEOFFSET) AT TIME ZONE @tz AS DATE) = d.day) AS messages
           FROM (SELECT DATEADD(DAY, -n, @today) AS day FROM nums WHERE n < @days) AS d
          ORDER BY d.day
          FOR JSON PATH) AS daily,
        (SELECT m.name AS dish, SUM(l.qty) AS portions, SUM(l.qty * l.unit_price * o.fx) AS revenue
           FROM dbo.v_order_lines AS l
           JOIN dbo.v_orders_report AS o ON o.id = l.order_id
           JOIN dbo.menu_items AS m ON m.id = l.dish_id
          WHERE o.created_at >= @from
          GROUP BY m.name ORDER BY SUM(l.qty) DESC, m.name
          FOR JSON PATH) AS dishes,
        (SELECT ch.channel,
                (SELECT COUNT(*) FROM (SELECT DISTINCT sender_id FROM dbo.messages WHERE direction = N'in' AND channel = ch.channel AND created_at >= @from) AS c) AS customers,
                (SELECT COUNT(*) FROM (SELECT DISTINCT sender_id FROM dbo.messages WHERE direction = N'out' AND needs_human = 1 AND channel = ch.channel AND created_at >= @from) AS c) AS handovers,
                (SELECT COUNT(*) FROM dbo.orders WHERE channel = ch.channel AND created_at >= @from) AS orders,
                (SELECT ISNULL(SUM(total_pln), 0) FROM dbo.v_orders_report WHERE channel = ch.channel AND created_at >= @from) AS revenue
           FROM (VALUES (1, N'telegram'), (2, N'web'), (3, N'voice'), (4, N'email')) AS ch(pos, channel)
          ORDER BY ch.pos
          FOR JSON PATH) AS channels,
        (SELECT s.step, (SELECT COUNT(*) FROM dbo.order_drafts AS d WHERE d.step = s.step) AS drafts
           FROM (VALUES (1, N'basket'), (2, N'delivery_date'), (3, N'address'), (4, N'address_confirm'), (5, N'final_confirm')) AS s(pos, step)
          ORDER BY s.pos
          FOR JSON PATH) AS funnel,
        (SELECT CONVERT(VARCHAR(10), o.delivery_date, 23) AS delivery_date, CONVERT(VARCHAR(10), o.prepare_on, 23) AS prepare_on,
                m.name AS dish, SUM(l.qty) AS portions
           FROM dbo.orders AS o
           JOIN dbo.v_order_lines AS l ON l.order_id = o.id
           JOIN dbo.menu_items AS m ON m.id = l.dish_id
          WHERE o.delivery_date >= @today AND o.status <> N'cancelled'
          GROUP BY o.delivery_date, o.prepare_on, m.name
          ORDER BY o.delivery_date, m.name
          FOR JSON PATH) AS kitchen,
        (SELECT CONVERT(VARCHAR(10), o.delivery_date, 23) AS delivery_date, COUNT(*) AS orders, SUM(o.total_pln) AS revenue,
                -- booked stops per delivery window and city (sql/17); old orders without a window are not counted
                (SELECT a.city, x.window_code AS [window], x.booked, x.capacity
                   FROM dbo.delivery_areas AS a CROSS APPLY dbo.fn_window_availability(a.code, o.delivery_date) AS x
                  WHERE x.booked > 0 ORDER BY a.code, x.start_time FOR JSON PATH) AS windows
           FROM dbo.v_orders_report AS o
          WHERE o.delivery_date >= @today AND o.status <> N'cancelled'
          GROUP BY o.delivery_date ORDER BY o.delivery_date
          FOR JSON PATH) AS deliveries,
        -- Phone assistant (dbo.calls, sql/12). Abandoned = caller never spoke; rates are over engaged calls.
        (SELECT COUNT(*) AS calls,
                ISNULL(SUM(CASE WHEN c.outcome <> N'abandoned' THEN 1 ELSE 0 END), 0) AS engaged,
                ISNULL(SUM(CASE WHEN c.outcome IN (N'answered', N'order_placed') THEN 1 ELSE 0 END), 0) AS contained,
                ISNULL(SUM(CASE WHEN c.outcome = N'handover' THEN 1 ELSE 0 END), 0) AS handed,
                ISNULL(SUM(CASE WHEN c.outcome = N'abandoned' THEN 1 ELSE 0 END), 0) AS abandoned,
                ISNULL(SUM(CASE WHEN c.outcome = N'order_placed' THEN 1 ELSE 0 END), 0) AS orders,
                ISNULL(AVG(CASE WHEN c.outcome <> N'abandoned' THEN c.duration_sec END), 0) AS avg_duration_sec,
                ISNULL(SUM(ISNULL(c.cost_usd, 0)), 0) AS cost_usd,
                ISNULL(SUM(c.tool_errors), 0) AS tool_errors
           FROM dbo.calls AS c
          WHERE ISNULL(c.started_at, c.created_at) >= @from
          FOR JSON PATH, WITHOUT_ARRAY_WRAPPER) AS call_tiles,
        (SELECT i.intent, COUNT(c.id) AS calls,
                ISNULL(SUM(CASE WHEN c.outcome IN (N'answered', N'order_placed') THEN 1 ELSE 0 END), 0) AS contained,
                ISNULL(SUM(CASE WHEN c.outcome = N'order_placed' THEN 1 ELSE 0 END), 0) AS orders
           FROM (VALUES (1, N'order'), (2, N'order_status'), (3, N'menu_question'), (4, N'complaint'), (5, N'handover'), (6, N'other')) AS i(pos, intent)
           LEFT JOIN dbo.calls AS c ON c.intent = i.intent AND c.outcome <> N'abandoned' AND ISNULL(c.started_at, c.created_at) >= @from
          GROUP BY i.pos, i.intent ORDER BY i.pos
          FOR JSON PATH) AS call_intents,
        -- Per phone agent (dbo.calls.agent, sql/20). Calls from before 2026-12-07 have no agent -> 'unknown'.
        (SELECT ISNULL(c.agent, N'unknown') AS agent,
                COUNT(*) AS calls,
                SUM(CASE WHEN c.outcome <> N'abandoned' THEN 1 ELSE 0 END) AS engaged,
                SUM(CASE WHEN c.outcome IN (N'answered', N'order_placed') THEN 1 ELSE 0 END) AS contained,
                SUM(CASE WHEN c.outcome = N'handover' THEN 1 ELSE 0 END) AS handed,
                SUM(CASE WHEN c.outcome = N'order_placed' THEN 1 ELSE 0 END) AS orders,
                SUM(CASE WHEN c.intent = N'complaint' THEN 1 ELSE 0 END) AS complaints,
                ISNULL(AVG(CASE WHEN c.outcome <> N'abandoned' THEN c.duration_sec END), 0) AS avg_duration_sec,
                ISNULL(SUM(ISNULL(c.cost_usd, 0)), 0) AS cost_usd
           FROM dbo.calls AS c
          WHERE ISNULL(c.started_at, c.created_at) >= @from
          GROUP BY ISNULL(c.agent, N'unknown')
          ORDER BY CASE ISNULL(c.agent, N'unknown') WHEN N'Lena' THEN 1 WHEN N'Alexander' THEN 2 WHEN N'Ola' THEN 3 WHEN N'Jan' THEN 4 ELSE 9 END
          FOR JSON PATH) AS call_agents,
        -- Complaints (sql/17): automatic vouchers vs. cases for a person.
        (SELECT COUNT(*) AS complaints,
                ISNULL(SUM(CASE WHEN k.status = N'resolved_voucher' THEN 1 ELSE 0 END), 0) AS auto_resolved,
                ISNULL(SUM(CASE WHEN k.priority = N'URGENT' THEN 1 ELSE 0 END), 0) AS urgent,
                (SELECT ISNULL(SUM(v.amount * ISNULL(a.fx_to_pln, 1)), 0) FROM dbo.vouchers AS v
                   LEFT JOIN dbo.delivery_areas AS a ON a.currency = v.currency WHERE v.created_at >= @from) AS vouchers_pln
           FROM dbo.complaints AS k
          WHERE k.created_at >= @from
          FOR JSON PATH, WITHOUT_ARRAY_WRAPPER) AS complaint_tiles;
END
GO
