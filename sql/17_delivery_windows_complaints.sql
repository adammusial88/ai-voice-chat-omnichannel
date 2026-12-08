-- 2026-12-07: delivery time windows with capacity + complaints with automatic delay vouchers.
--   * dbo.delivery_windows: windows the PLANNER defines per area (owner: 17-19, 19-21, 21-23, 8 stops each).
--     Customers only pick a window that still has a free stop; the planner keeps control of the route.
--   * dbo.fn_window_availability(area, date): free stops per window (orders with status 'cancelled' do not count).
--   * dbo.usp_place_order gets @delivery_window (default NULL = old behaviour for preview). A real order (preview 0)
--     needs a window with a free stop; the seat check runs under an app lock, so two callers can never take the
--     last stop at the same moment.
--   * dbo.voucher_rules / dbo.vouchers / dbo.complaints + dbo.usp_register_complaint: the AI never decides
--     compensation. Code computes the delay from the order's window end and the delivery time the caller reports,
--     and issues at most ONE voucher per order. Everything except a late delivery goes to a person.
-- Additive only (new tables, new optional parameter). Safe to re-run.
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

IF OBJECT_ID(N'dbo.delivery_windows', N'U') IS NULL
CREATE TABLE dbo.delivery_windows (
    area_code   CHAR(3)      NOT NULL CONSTRAINT FK_delivery_windows_area REFERENCES dbo.delivery_areas(code),
    window_code NVARCHAR(20) NOT NULL,             -- '17:00-19:00' (stored on dbo.orders.delivery_window)
    start_time  TIME(0)      NOT NULL,
    end_time    TIME(0)      NOT NULL,
    capacity    INT          NOT NULL CONSTRAINT CK_delivery_windows_capacity CHECK (capacity >= 0),
    active      BIT          NOT NULL CONSTRAINT DF_delivery_windows_active DEFAULT 1,
    CONSTRAINT PK_delivery_windows PRIMARY KEY (area_code, window_code)
);
GO
-- Only inserts missing windows: capacity changed by the planner is kept on re-run.
INSERT INTO dbo.delivery_windows (area_code, window_code, start_time, end_time, capacity)
SELECT a.code, w.window_code, w.start_time, w.end_time, 8
FROM dbo.delivery_areas AS a
CROSS JOIN (VALUES (N'17:00-19:00', '17:00', '19:00'),
                   (N'19:00-21:00', '19:00', '21:00'),
                   (N'21:00-23:00', '21:00', '23:00')) AS w (window_code, start_time, end_time)
WHERE NOT EXISTS (SELECT 1 FROM dbo.delivery_windows AS d WHERE d.area_code = a.code AND d.window_code = w.window_code);
GO

CREATE OR ALTER FUNCTION dbo.fn_window_availability (@area_code CHAR(3), @date DATE)
RETURNS TABLE
AS RETURN
SELECT w.window_code, w.start_time, w.end_time, w.capacity,
       ISNULL(b.booked, 0) AS booked,
       CASE WHEN w.capacity > ISNULL(b.booked, 0) THEN w.capacity - ISNULL(b.booked, 0) ELSE 0 END AS free_stops
FROM dbo.delivery_windows AS w
JOIN dbo.delivery_areas AS a ON a.code = w.area_code
OUTER APPLY (SELECT COUNT(*) AS booked FROM dbo.orders AS o
             WHERE o.city = a.city AND o.delivery_date = @date AND o.delivery_window = w.window_code
               AND o.status <> N'cancelled') AS b
WHERE w.area_code = @area_code AND w.active = 1;
GO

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
    SELECT m.id, CASE @lang WHEN 'de' THEN ISNULL(m.name_de, m.name) WHEN 'pl' THEN ISNULL(m.name_pl, m.name) ELSE m.name END, r.qty,   -- name_pl: sql/16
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

    -- Order reference FFP-yyMMdd-XXXXXX (local date, crypto-random, no 0/O/1/I).
    DECLARE @A CHAR(32) = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    DECLARE @rnd VARBINARY(6) = CRYPT_GEN_RANDOM(6), @i INT = 1, @suffix VARCHAR(6) = '';
    WHILE @i <= 6 BEGIN SET @suffix += SUBSTRING(@A, (CAST(SUBSTRING(@rnd, @i, 1) AS INT) % 32) + 1, 1); SET @i += 1; END
    DECLARE @ref NVARCHAR(30) = N'FFP-' + FORMAT(CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Central European Standard Time' AS DATE), 'yyMMdd') + N'-' + @suffix;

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

-- ---------------------------------------------------------------- complaints and vouchers
IF OBJECT_ID(N'dbo.voucher_rules', N'U') IS NULL
CREATE TABLE dbo.voucher_rules (
    min_delay_minutes INT NOT NULL PRIMARY KEY,    -- delay after the end of the booked window
    percent_off       INT NOT NULL CONSTRAINT CK_voucher_rules_pct CHECK (percent_off BETWEEN 1 AND 100)
);
GO
IF NOT EXISTS (SELECT 1 FROM dbo.voucher_rules)
INSERT INTO dbo.voucher_rules (min_delay_minutes, percent_off) VALUES (30, 10), (60, 20), (120, 30);
GO

IF OBJECT_ID(N'dbo.vouchers', N'U') IS NULL
CREATE TABLE dbo.vouchers (
    code         NVARCHAR(20)  NOT NULL PRIMARY KEY,
    order_id     INT           NOT NULL CONSTRAINT FK_vouchers_orders REFERENCES dbo.orders(id),
    percent_off  INT           NOT NULL,
    amount       DECIMAL(9,2)  NOT NULL,
    currency     CHAR(3)       NOT NULL,
    valid_until  DATE          NOT NULL,
    redeemed_at  DATETIME2     NULL,
    created_at   DATETIME2     NOT NULL CONSTRAINT DF_vouchers_created DEFAULT SYSUTCDATETIME(),
    CONSTRAINT UX_vouchers_order UNIQUE (order_id)       -- at most one voucher per order
);
GO

IF OBJECT_ID(N'dbo.complaints', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.complaints (
        id                INT IDENTITY(1,1) PRIMARY KEY,
        complaint_ref     NVARCHAR(20)   NOT NULL CONSTRAINT UX_complaints_ref UNIQUE,
        order_id          INT            NULL CONSTRAINT FK_complaints_orders REFERENCES dbo.orders(id),
        channel           NVARCHAR(20)   NOT NULL,
        call_id           NVARCHAR(100)  NULL,
        phone             NVARCHAR(30)   NULL,
        category          NVARCHAR(20)   NOT NULL,   -- late_delivery | missing_item | wrong_item | quality | damaged | health | other
        description       NVARCHAR(1000) NULL,
        delay_minutes     INT            NULL,
        priority          NVARCHAR(10)   NOT NULL,   -- URGENT | HIGH | NORMAL
        status            NVARCHAR(20)   NOT NULL,   -- resolved_voucher | open | escalated
        voucher_code      NVARCHAR(20)   NULL,
        created_at        DATETIME2      NOT NULL CONSTRAINT DF_complaints_created DEFAULT SYSUTCDATETIME()
    );
    CREATE INDEX IX_complaints_call ON dbo.complaints(call_id);
END
GO

CREATE OR ALTER PROCEDURE dbo.usp_register_complaint
    @channel       NVARCHAR(20),
    @call_id       NVARCHAR(100),
    @phone         NVARCHAR(30),            -- caller number: finds the order when no reference is given
    @order_ref     NVARCHAR(30) = NULL,
    @category      NVARCHAR(20),
    @description   NVARCHAR(1000) = NULL,
    @delivered_at  NVARCHAR(5) = NULL,      -- 'HH:MM' local time the delivery arrived (late_delivery)
    @not_delivered BIT = 0,                 -- 1 = nothing has arrived yet
    @area_city     NVARCHAR(80) = NULL      -- the phone line's city: only orders of this market
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @now DATETIME2(0) = CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Central European Standard Time' AS DATETIME2(0));
    DECLARE @today DATE = CAST(@now AS DATE);
    IF @category NOT IN (N'late_delivery', N'missing_item', N'wrong_item', N'quality', N'damaged', N'health', N'other') SET @category = N'other';

    -- Same call + same category already registered: return it (the model may call the tool twice).
    IF EXISTS (SELECT 1 FROM dbo.complaints WHERE call_id = @call_id AND category = @category)
    BEGIN
        SELECT TOP 1 N'duplicate' AS result, c.complaint_ref, o.order_ref, c.category, c.priority, c.status, c.delay_minutes,
               v.code AS voucher_code, v.percent_off, v.amount AS voucher_amount, v.currency, CONVERT(VARCHAR(10), v.valid_until, 23) AS valid_until,
               o.delivery_window, CONVERT(VARCHAR(10), o.delivery_date, 23) AS delivery_date
        FROM dbo.complaints AS c LEFT JOIN dbo.orders AS o ON o.id = c.order_id LEFT JOIN dbo.vouchers AS v ON v.code = c.voucher_code
        WHERE c.call_id = @call_id AND c.category = @category ORDER BY c.id DESC;
        RETURN;
    END

    -- The order: by reference, else the caller's most recent order delivered in the last 7 days (incl. today).
    DECLARE @oid INT, @oref NVARCHAR(30), @odate DATE, @owin NVARCHAR(20), @ototal DECIMAL(9,2), @ocur CHAR(3);
    DECLARE @digits NVARCHAR(30) = RIGHT(REPLACE(REPLACE(REPLACE(ISNULL(@phone, N''), N' ', N''), N'-', N''), N'+', N''), 9);
    SELECT TOP 1 @oid = id, @oref = order_ref, @odate = delivery_date, @owin = delivery_window, @ototal = total, @ocur = currency
    FROM dbo.orders
    WHERE status <> N'cancelled'
      AND (@area_city IS NULL OR city = @area_city)
      AND (   (NULLIF(@order_ref, N'') IS NOT NULL AND order_ref = @order_ref)
           OR (NULLIF(@order_ref, N'') IS NULL AND LEN(@digits) = 9
               AND REPLACE(REPLACE(REPLACE(ISNULL(phone, N''), N' ', N''), N'-', N''), N'+', N'') LIKE N'%' + @digits
               AND delivery_date BETWEEN DATEADD(DAY, -7, @today) AND @today))
    ORDER BY delivery_date DESC, id DESC;

    IF @oid IS NULL AND @category = N'late_delivery'
    BEGIN
        SELECT N'order_not_found' AS result, NULL AS complaint_ref, NULL AS order_ref, @category AS category, NULL AS priority, NULL AS status,
               NULL AS delay_minutes, NULL AS voucher_code, NULL AS percent_off, NULL AS voucher_amount, NULL AS currency, NULL AS valid_until,
               NULL AS delivery_window, NULL AS delivery_date; RETURN;
    END

    -- Delay = arrival time (or now, if nothing arrived) minus the end of the booked window. Old orders: 17:00-21:00.
    DECLARE @delay INT = NULL, @pct INT = NULL, @status NVARCHAR(20), @priority NVARCHAR(10), @vcode NVARCHAR(20) = NULL, @why NVARCHAR(40) = NULL;
    IF @category = N'late_delivery'
    BEGIN
        DECLARE @wend DATETIME2(0) = DATEADD(SECOND, DATEDIFF(SECOND, CAST('00:00' AS TIME(0)),
                                      ISNULL(TRY_CAST(RIGHT(ISNULL(@owin, N'17:00-21:00'), 5) AS TIME(0)), CAST('21:00' AS TIME(0)))), CAST(@odate AS DATETIME2(0)));
        DECLARE @arrived DATETIME2(0) = CASE WHEN @not_delivered = 1 THEN @now
            ELSE DATEADD(SECOND, DATEDIFF(SECOND, CAST('00:00' AS TIME(0)), TRY_CAST(@delivered_at AS TIME(0))), CAST(@odate AS DATETIME2(0))) END;
        IF @arrived IS NULL SET @why = N'delivered_at_missing'
        ELSE IF @arrived < @wend AND @not_delivered = 1 SET @why = N'window_not_over'   -- still inside the window: nothing is late yet
        ELSE BEGIN
            SET @delay = CASE WHEN DATEDIFF(MINUTE, @wend, @arrived) > 0 THEN DATEDIFF(MINUTE, @wend, @arrived) ELSE 0 END;
            SELECT TOP 1 @pct = percent_off FROM dbo.voucher_rules WHERE min_delay_minutes <= @delay ORDER BY min_delay_minutes DESC;
            IF @pct IS NULL SET @why = N'below_threshold';
            IF EXISTS (SELECT 1 FROM dbo.vouchers WHERE order_id = @oid) BEGIN SET @pct = NULL; SET @why = N'voucher_already_issued'; END
        END
    END

    -- Nothing to register yet: the agent asks for the arrival time, or explains that the window is not over.
    IF @why IN (N'delivered_at_missing', N'window_not_over')
    BEGIN
        SELECT @why AS result, NULL AS complaint_ref, @oref AS order_ref, @category AS category, NULL AS priority, NULL AS status,
               NULL AS delay_minutes, NULL AS voucher_code, NULL AS percent_off, NULL AS voucher_amount, NULL AS currency, NULL AS valid_until,
               ISNULL(@owin, N'17:00-21:00') AS delivery_window, CONVERT(VARCHAR(10), @odate, 23) AS delivery_date; RETURN;
    END

    SET @priority = CASE @category WHEN N'health' THEN N'URGENT' WHEN N'late_delivery' THEN N'NORMAL' ELSE N'HIGH' END;
    -- Not delivered at all: a person must check with the driver (redelivery or refund), voucher or not.
    SET @status = CASE WHEN @category = N'health' THEN N'escalated'
                       WHEN @pct IS NOT NULL AND @not_delivered = 0 THEN N'resolved_voucher'
                       ELSE N'open' END;
    IF @not_delivered = 1 AND @category = N'late_delivery' AND @why IS NULL SET @priority = N'HIGH';

    DECLARE @A CHAR(32) = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    DECLARE @rnd VARBINARY(8) = CRYPT_GEN_RANDOM(8), @i INT = 1, @s1 VARCHAR(4) = '', @s2 VARCHAR(4) = '';
    WHILE @i <= 4 BEGIN SET @s1 += SUBSTRING(@A, (CAST(SUBSTRING(@rnd, @i, 1) AS INT) % 32) + 1, 1);
                        SET @s2 += SUBSTRING(@A, (CAST(SUBSTRING(@rnd, @i + 4, 1) AS INT) % 32) + 1, 1); SET @i += 1; END
    DECLARE @cref NVARCHAR(20) = N'REK-' + FORMAT(@today, 'yyMMdd') + N'-' + @s1;

    BEGIN TRAN;
        IF @pct IS NOT NULL
        BEGIN
            SET @vcode = N'GUT-' + @s2;
            INSERT INTO dbo.vouchers (code, order_id, percent_off, amount, currency, valid_until)
            VALUES (@vcode, @oid, @pct, ROUND(@ototal * @pct / 100.0, 2), @ocur, DATEADD(DAY, 90, @today));
        END
        INSERT INTO dbo.complaints (complaint_ref, order_id, channel, call_id, phone, category, description, delay_minutes, priority, status, voucher_code)
        VALUES (@cref, @oid, @channel, @call_id, @phone, @category, @description, @delay, @priority, @status, @vcode);
    COMMIT;

    SELECT CASE WHEN @vcode IS NOT NULL THEN N'voucher_issued' WHEN @why IS NOT NULL THEN @why ELSE N'registered' END AS result,
           @cref AS complaint_ref, @oref AS order_ref, @category AS category, @priority AS priority, @status AS status, @delay AS delay_minutes,
           @vcode AS voucher_code, @pct AS percent_off, CAST(ROUND(@ototal * @pct / 100.0, 2) AS DECIMAL(9,2)) AS voucher_amount, @ocur AS currency,
           CONVERT(VARCHAR(10), DATEADD(DAY, 90, @today), 23) AS valid_until, @owin AS delivery_window, CONVERT(VARCHAR(10), @odate, 23) AS delivery_date;
END
GO

SELECT area_code, window_code, capacity FROM dbo.delivery_windows ORDER BY area_code, start_time;
SELECT * FROM dbo.voucher_rules;
