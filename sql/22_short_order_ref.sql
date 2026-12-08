-- 2026-12-08: short order references (owner: "FFP-261208-K7MXQP" is too long to say on the phone).
-- Rule: <city letter><running number>, e.g. B1042 (Berlin), W1043 (Warszawa).
--   * The letter is configuration of the delivery area (delivery_areas.ref_prefix), not code.
--   * ONE sequence for all cities: the number alone is unique, so "ten forty-two" finds the order even when the
--     caller forgets the letter. Starts at 1001 (always 4+ digits, never looks like a quantity).
--   * Existing orders are RENAMED, not deleted: old -> new kept in dbo.order_ref_history (audit + old numbers in
--     e-mails / HubSpot still resolve). Copies of the reference (calls.order_ref, chat messages) are renamed too.
--   * dbo.usp_next_order_ref: the only place that creates a reference (phone = usp_place_order, chat = n8n SQL).
--   * dbo.fn_resolve_order_ref: 'B1042', 'b-1042', '1042', old 'FFP-261203-ABCDEF' -> current reference (or NULL).
--   * v_calendar_to_remove: an event whose id was built from the old reference is removed; the outbox re-creates
--     it with the new reference in the title (self-healing, same as a calendar change).
-- Safe to re-run (renames only references that are still in the old format).
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
IF COL_LENGTH('dbo.delivery_areas', 'ref_prefix') IS NULL ALTER TABLE dbo.delivery_areas ADD ref_prefix CHAR(1) NULL;
GO
UPDATE dbo.delivery_areas SET ref_prefix = 'B' WHERE code = 'BER' AND ref_prefix IS NULL;
UPDATE dbo.delivery_areas SET ref_prefix = 'W' WHERE code = 'WAW' AND ref_prefix IS NULL;
GO
IF OBJECT_ID(N'dbo.seq_order_no', N'SO') IS NULL
    CREATE SEQUENCE dbo.seq_order_no AS INT START WITH 1001 INCREMENT BY 1 NO CYCLE CACHE 10;
GO
IF OBJECT_ID(N'dbo.order_ref_history', N'U') IS NULL
CREATE TABLE dbo.order_ref_history (
    old_ref    NVARCHAR(30) NOT NULL PRIMARY KEY,
    new_ref    NVARCHAR(30) NOT NULL,
    order_id   INT          NOT NULL,
    renamed_at DATETIME2    NOT NULL CONSTRAINT DF_order_ref_history_at DEFAULT SYSUTCDATETIME()
);
GO

-- ---------------------------------------------------------------- rename existing orders
BEGIN TRAN;
    DECLARE @map TABLE (order_id INT PRIMARY KEY, old_ref NVARCHAR(30), new_ref NVARCHAR(30));
    INSERT INTO @map (order_id, old_ref, new_ref)
    SELECT o.id, o.order_ref,
           -- older chat orders have no city: currency tells the market
           COALESCE(a.ref_prefix, CASE o.currency WHEN 'EUR' THEN 'B' ELSE 'W' END)
           + CAST(NEXT VALUE FOR dbo.seq_order_no OVER (ORDER BY o.created_at, o.id) AS NVARCHAR(10))
    FROM dbo.orders AS o
    LEFT JOIN dbo.delivery_areas AS a ON a.city = o.city
    WHERE o.order_ref LIKE N'FFP-%';

    INSERT INTO dbo.order_ref_history (old_ref, new_ref, order_id) SELECT old_ref, new_ref, order_id FROM @map;
    UPDATE o SET order_ref = m.new_ref FROM dbo.orders AS o JOIN @map AS m ON m.order_id = o.id;
    UPDATE c SET order_ref = m.new_ref FROM dbo.calls AS c JOIN @map AS m ON m.old_ref = c.order_ref;

    DECLARE @old NVARCHAR(30), @new NVARCHAR(30);
    DECLARE cur CURSOR LOCAL FAST_FORWARD FOR SELECT old_ref, new_ref FROM @map;
    OPEN cur; FETCH NEXT FROM cur INTO @old, @new;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        UPDATE dbo.messages SET message_text = REPLACE(message_text, @old, @new) WHERE message_text LIKE N'%' + @old + N'%';
        FETCH NEXT FROM cur INTO @old, @new;
    END
    CLOSE cur; DEALLOCATE cur;
COMMIT;
GO

-- ---------------------------------------------------------------- one place that creates a reference
CREATE OR ALTER PROCEDURE dbo.usp_next_order_ref
    @area_code CHAR(3),
    @ref       NVARCHAR(30) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @p CHAR(1) = (SELECT ref_prefix FROM dbo.delivery_areas WHERE code = @area_code);
    DECLARE @n INT = NEXT VALUE FOR dbo.seq_order_no;
    SET @ref = ISNULL(@p, 'X') + CAST(@n AS NVARCHAR(10));
END
GO

-- ---------------------------------------------------------------- what the caller / customer says -> reference
CREATE OR ALTER FUNCTION dbo.fn_resolve_order_ref (@input NVARCHAR(60))
RETURNS NVARCHAR(30)
AS
BEGIN
    DECLARE @s NVARCHAR(60) = UPPER(LTRIM(RTRIM(ISNULL(@input, N''))));
    SET @s = REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(@s, N' ', N''), N'-', N''), N'.', N''), N'/', N''), N'#', N'');
    IF @s = N'' RETURN NULL;
    DECLARE @r NVARCHAR(30);
    IF @s LIKE N'FFP%'                                   -- old format, renamed on 2026-12-08
        SELECT @r = new_ref FROM dbo.order_ref_history WHERE REPLACE(old_ref, N'-', N'') = @s;
    ELSE IF @s NOT LIKE N'%[^0-9]%'                      -- number only: the sequence is shared, so it is unique
        SELECT TOP 1 @r = order_ref FROM dbo.orders WHERE SUBSTRING(order_ref, 2, 20) = @s AND order_ref LIKE N'[A-Z]%';
    ELSE
    BEGIN
        SELECT @r = order_ref FROM dbo.orders WHERE order_ref = @s;
        -- German "B" (be) and "W" (we) sound alike on the phone: the number is unique, so a wrong letter still finds it.
        IF @r IS NULL AND @s LIKE N'[A-Z][0-9]%' AND SUBSTRING(@s, 2, 20) NOT LIKE N'%[^0-9]%'
            SELECT TOP 1 @r = order_ref FROM dbo.orders WHERE SUBSTRING(order_ref, 2, 20) = SUBSTRING(@s, 2, 20) AND order_ref LIKE N'[A-Z]%';
    END
    RETURN @r;
END
GO

-- ---------------------------------------------------------------- usp_place_order (sql/17) with the short reference
CREATE OR ALTER PROCEDURE dbo.usp_place_order
    @channel         NVARCHAR(20),
    @sender_id       NVARCHAR(100),
    @call_id         NVARCHAR(100),          -- idempotency key (Vapi call id)
    @items           NVARCHAR(MAX),          -- JSON: [{"id":1,"qty":2}, ...]
    @delivery_date   DATE,
    @street          NVARCHAR(120),
    @building        NVARCHAR(20),
    @apartment       NVARCHAR(20) = NULL,
    @postcode        NVARCHAR(10),
    @city            NVARCHAR(80),
    @phone           NVARCHAR(30),
    @preview_only    BIT = 0,                -- 1 = validate and price only, insert nothing
    @lang            CHAR(2) = 'en',         -- 'de' / 'pl' = German / Polish dish names in the returned lines
    @delivery_window NVARCHAR(20) = NULL     -- '19:00-21:00' or just the start '19:00'; required when @preview_only = 0
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    -- Same call already produced an order: return it instead of inserting a second one.
    IF @preview_only = 0 AND EXISTS (SELECT 1 FROM dbo.orders WHERE source_call_id = @call_id)
    BEGIN
        SELECT N'duplicate' AS result, order_ref, total, CONVERT(VARCHAR(10), delivery_date, 23) AS delivery_date, items AS lines,
               currency, city, delivery_window, CAST(NULL AS NVARCHAR(MAX)) AS windows
        FROM dbo.orders WHERE source_call_id = @call_id;
        RETURN;
    END

    DECLARE @area CHAR(3), @area_city NVARCHAR(80), @currency CHAR(3);
    SELECT @area = code, @area_city = city, @currency = currency FROM dbo.fn_delivery_area(@city, @postcode);
    IF @currency IS NULL
    BEGIN
        SELECT N'outside_area' AS result, NULL AS order_ref, NULL AS total, NULL AS delivery_date, NULL AS lines,
               NULL AS currency, NULL AS city, NULL AS delivery_window, NULL AS windows; RETURN;
    END

    -- Free windows for this day (returned with every answer, so the agent can offer them).
    DECLARE @windows NVARCHAR(MAX) = (SELECT window_code AS [window], free_stops FROM dbo.fn_window_availability(@area, @delivery_date)
                                      WHERE free_stops > 0 ORDER BY start_time FOR JSON PATH);
    DECLARE @win NVARCHAR(20) = NULL;
    IF NULLIF(LTRIM(RTRIM(@delivery_window)), N'') IS NOT NULL
        SELECT @win = window_code FROM dbo.delivery_windows
        WHERE area_code = @area AND active = 1
          AND (window_code = LTRIM(RTRIM(@delivery_window)) OR start_time = TRY_CAST(LEFT(LTRIM(@delivery_window), 5) AS TIME(0)));

    DECLARE @req TABLE (id INT, qty INT);
    IF ISJSON(@items) = 1
        INSERT INTO @req (id, qty)
        SELECT id, SUM(qty) FROM OPENJSON(@items) WITH (id INT '$.id', qty INT '$.qty') GROUP BY id;

    DECLARE @lines TABLE (id INT, name NVARCHAR(100), qty INT, price DECIMAL(9,2));
    INSERT INTO @lines (id, name, qty, price)
    SELECT m.id, CASE @lang WHEN 'de' THEN ISNULL(m.name_de, m.name) WHEN 'pl' THEN ISNULL(m.name_pl, m.name) ELSE m.name END, r.qty,
           CASE WHEN @currency = 'EUR' THEN m.price_eur ELSE m.price END
    FROM @req AS r JOIN dbo.menu_items AS m ON m.id = r.id AND m.active = 1
    WHERE r.qty BETWEEN 1 AND 50
      AND (CASE WHEN @currency = 'EUR' THEN m.price_eur ELSE m.price END) IS NOT NULL;   -- no EUR price = not sold in Berlin

    DECLARE @portions INT = (SELECT ISNULL(SUM(qty), 0) FROM @lines);
    DECLARE @total DECIMAL(9,2) = (SELECT ISNULL(SUM(qty * price), 0) FROM @lines);
    DECLARE @json NVARCHAR(MAX) = (SELECT id, qty, name, price FROM @lines ORDER BY id FOR JSON PATH);

    IF NOT EXISTS (SELECT 1 FROM @req) OR (SELECT COUNT(*) FROM @req) <> (SELECT COUNT(*) FROM @lines)
    BEGIN
        SELECT N'invalid_items' AS result, NULL AS order_ref, @total AS total, NULL AS delivery_date, @json AS lines, @currency AS currency, @area_city AS city, @win AS delivery_window, @windows AS windows; RETURN;
    END
    IF @portions < 3
    BEGIN
        SELECT N'min_portions' AS result, NULL AS order_ref, @total AS total, NULL AS delivery_date, @json AS lines, @currency AS currency, @area_city AS city, @win AS delivery_window, @windows AS windows; RETURN;
    END
    IF @win IS NULL AND (@preview_only = 0 OR NULLIF(LTRIM(RTRIM(@delivery_window)), N'') IS NOT NULL)
    BEGIN   -- no window yet (real order) or a window that does not exist
        SELECT CASE WHEN @windows IS NULL THEN N'day_full' ELSE N'window_required' END AS result, NULL AS order_ref, @total AS total,
               CONVERT(VARCHAR(10), @delivery_date, 23) AS delivery_date, @json AS lines, @currency AS currency, @area_city AS city, NULL AS delivery_window, @windows AS windows; RETURN;
    END
    IF @win IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dbo.fn_window_availability(@area, @delivery_date) WHERE window_code = @win AND free_stops > 0)
    BEGIN
        SELECT CASE WHEN @windows IS NULL THEN N'day_full' ELSE N'window_full' END AS result, NULL AS order_ref, @total AS total,
               CONVERT(VARCHAR(10), @delivery_date, 23) AS delivery_date, @json AS lines, @currency AS currency, @area_city AS city, @win AS delivery_window, @windows AS windows; RETURN;
    END
    IF @preview_only = 1
    BEGIN
        SELECT N'preview' AS result, NULL AS order_ref, @total AS total, CONVERT(VARCHAR(10), @delivery_date, 23) AS delivery_date, @json AS lines, @currency AS currency, @area_city AS city, @win AS delivery_window, @windows AS windows; RETURN;
    END

    DECLARE @ref NVARCHAR(30);

    BEGIN TRAN;
        -- One booking at a time per area/day/window: re-check the free stops under the lock.
        DECLARE @lock NVARCHAR(255) = N'window:' + @area + N':' + CONVERT(NVARCHAR(10), @delivery_date, 23) + N':' + @win;
        EXEC sp_getapplock @Resource = @lock, @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 10000;
        IF NOT EXISTS (SELECT 1 FROM dbo.fn_window_availability(@area, @delivery_date) WHERE window_code = @win AND free_stops > 0)
        BEGIN
            ROLLBACK;
            SET @windows = (SELECT window_code AS [window], free_stops FROM dbo.fn_window_availability(@area, @delivery_date)
                            WHERE free_stops > 0 ORDER BY start_time FOR JSON PATH);
            SELECT CASE WHEN @windows IS NULL THEN N'day_full' ELSE N'window_full' END AS result, NULL AS order_ref, @total AS total,
                   CONVERT(VARCHAR(10), @delivery_date, 23) AS delivery_date, @json AS lines, @currency AS currency, @area_city AS city, @win AS delivery_window, @windows AS windows; RETURN;
        END
        EXEC dbo.usp_next_order_ref @area_code = @area, @ref = @ref OUTPUT;   -- B1042 / W1043 (sql/22)
        INSERT INTO dbo.orders (channel, sender_id, items, total, order_ref, delivery_date, delivery_window, prepare_on,
                                street, building, apartment, postcode, city, phone, status, source_call_id, currency)
        VALUES (@channel, @sender_id, @json, @total, @ref, @delivery_date, @win, DATEADD(DAY, -1, @delivery_date),
                @street, @building, NULLIF(@apartment, N''), @postcode, @area_city, @phone, N'new', @call_id, @currency);
        DECLARE @oid INT = SCOPE_IDENTITY();
        INSERT INTO dbo.order_items (order_id, dish_id, qty, unit_price) SELECT @oid, id, qty, price FROM @lines;
    COMMIT;

    SELECT N'placed' AS result, @ref AS order_ref, @total AS total, CONVERT(VARCHAR(10), @delivery_date, 23) AS delivery_date, @json AS lines,
           @currency AS currency, @area_city AS city, @win AS delivery_window, CAST(NULL AS NVARCHAR(MAX)) AS windows;
END
GO

-- ---------------------------------------------------------------- calendar: events with an old-reference id are re-created
CREATE OR ALTER VIEW dbo.v_calendar_to_remove
AS
SELECT o.id, o.order_ref, o.calendar_event_id, o.calendar_id,
       CASE WHEN o.status = N'cancelled' THEN 'cancelled'
            WHEN o.calendar_id IS NULL OR a.calendar_id IS NULL OR o.calendar_id <> a.calendar_id THEN 'wrong_calendar'
            ELSE 'renamed' END AS reason
FROM dbo.orders AS o
LEFT JOIN dbo.delivery_areas AS a ON a.city = o.city
WHERE o.calendar_event_id IS NOT NULL
  AND (o.status = N'cancelled' OR o.calendar_id IS NULL OR a.calendar_id IS NULL OR o.calendar_id <> a.calendar_id
       -- id = 'ffp' + hex(order_ref) (n8n/calendar_build_event.js): a different id means the reference changed
       OR o.calendar_event_id <> 'ffp' + LOWER(CONVERT(VARCHAR(200), CAST(CAST(o.order_ref AS VARCHAR(60)) AS VARBINARY(60)), 2)));
GO
EXEC sp_refreshview N'dbo.v_orders_report';
GO
SELECT h.old_ref, h.new_ref, o.city, o.currency FROM dbo.order_ref_history AS h JOIN dbo.orders AS o ON o.id = h.order_id ORDER BY h.new_ref;
SELECT order_ref, reason FROM dbo.v_calendar_to_remove;
SELECT dbo.fn_resolve_order_ref(N'b-1001') AS t1, dbo.fn_resolve_order_ref(N'1008') AS t2, dbo.fn_resolve_order_ref(N'FFP-261204-7R7QFU') AS t3, dbo.fn_resolve_order_ref(N'9999') AS t4;
