-- Voice bot (Vapi) orders, 2026-12-03.
-- Business rules that must never depend on the LLM live here, so every channel can reuse them:
--   * dishes must exist and be active, qty 1-50, at least 3 portions in total
--   * prices and total always come from dbo.menu_items (never from the caller or the model)
--   * one order per call: orders.source_call_id is unique (a repeated tool call returns the same order)
-- Delivery date and Warsaw address are validated in n8n before this is called (same rules as chat).
-- Adds a column + index + procedure only. Safe to re-run.
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

IF COL_LENGTH('dbo.orders', 'source_call_id') IS NULL
    ALTER TABLE dbo.orders ADD source_call_id NVARCHAR(100) NULL;
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'UX_orders_source_call_id' AND object_id = OBJECT_ID('dbo.orders'))
    CREATE UNIQUE INDEX UX_orders_source_call_id ON dbo.orders(source_call_id) WHERE source_call_id IS NOT NULL;
GO

CREATE OR ALTER PROCEDURE dbo.usp_place_order
    @channel       NVARCHAR(20),
    @sender_id     NVARCHAR(100),
    @call_id       NVARCHAR(100),          -- idempotency key (Vapi call id)
    @items         NVARCHAR(MAX),          -- JSON: [{"id":1,"qty":2}, ...]
    @delivery_date DATE,
    @street        NVARCHAR(120),
    @building      NVARCHAR(20),
    @apartment     NVARCHAR(20) = NULL,
    @postcode      NVARCHAR(10),
    @city          NVARCHAR(80),
    @phone         NVARCHAR(30),
    @preview_only  BIT = 0                 -- 1 = validate and price only, insert nothing
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    -- Same call already produced an order: return it instead of inserting a second one.
    IF @preview_only = 0 AND EXISTS (SELECT 1 FROM dbo.orders WHERE source_call_id = @call_id)
    BEGIN
        SELECT N'duplicate' AS result, order_ref, total, CONVERT(VARCHAR(10), delivery_date, 23) AS delivery_date, items AS lines
        FROM dbo.orders WHERE source_call_id = @call_id;
        RETURN;
    END

    DECLARE @req TABLE (id INT, qty INT);
    IF ISJSON(@items) = 1
        INSERT INTO @req (id, qty)
        SELECT id, SUM(qty) FROM OPENJSON(@items) WITH (id INT '$.id', qty INT '$.qty') GROUP BY id;

    DECLARE @lines TABLE (id INT, name NVARCHAR(100), qty INT, price DECIMAL(9,2));
    INSERT INTO @lines (id, name, qty, price)
    SELECT m.id, m.name, r.qty, m.price
    FROM @req AS r JOIN dbo.menu_items AS m ON m.id = r.id AND m.active = 1
    WHERE r.qty BETWEEN 1 AND 50;

    DECLARE @portions INT = (SELECT ISNULL(SUM(qty), 0) FROM @lines);
    DECLARE @total DECIMAL(9,2) = (SELECT ISNULL(SUM(qty * price), 0) FROM @lines);
    DECLARE @json NVARCHAR(MAX) = (SELECT id, qty, name, price FROM @lines ORDER BY id FOR JSON PATH);

    IF NOT EXISTS (SELECT 1 FROM @req) OR (SELECT COUNT(*) FROM @req) <> (SELECT COUNT(*) FROM @lines)
    BEGIN
        SELECT N'invalid_items' AS result, NULL AS order_ref, @total AS total, NULL AS delivery_date, @json AS lines; RETURN;
    END
    IF @portions < 3
    BEGIN
        SELECT N'min_portions' AS result, NULL AS order_ref, @total AS total, NULL AS delivery_date, @json AS lines; RETURN;
    END
    IF @preview_only = 1
    BEGIN
        SELECT N'preview' AS result, NULL AS order_ref, @total AS total, CONVERT(VARCHAR(10), @delivery_date, 23) AS delivery_date, @json AS lines; RETURN;
    END

    -- Order reference FFP-yyMMdd-XXXXXX (Warsaw date, crypto-random, no 0/O/1/I).
    DECLARE @A CHAR(32) = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    DECLARE @rnd VARBINARY(6) = CRYPT_GEN_RANDOM(6), @i INT = 1, @suffix VARCHAR(6) = '';
    WHILE @i <= 6 BEGIN SET @suffix += SUBSTRING(@A, (CAST(SUBSTRING(@rnd, @i, 1) AS INT) % 32) + 1, 1); SET @i += 1; END
    DECLARE @ref NVARCHAR(30) = N'FFP-' + FORMAT(CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Central European Standard Time' AS DATE), 'yyMMdd') + N'-' + @suffix;

    BEGIN TRAN;
        INSERT INTO dbo.orders (channel, sender_id, items, total, order_ref, delivery_date, delivery_window, prepare_on,
                                street, building, apartment, postcode, city, phone, status, source_call_id)
        VALUES (@channel, @sender_id, @json, @total, @ref, @delivery_date, N'17:00-21:00', DATEADD(DAY, -1, @delivery_date),
                @street, @building, NULLIF(@apartment, N''), @postcode, @city, @phone, N'new', @call_id);
        DECLARE @oid INT = SCOPE_IDENTITY();
        INSERT INTO dbo.order_items (order_id, dish_id, qty, unit_price) SELECT @oid, id, qty, price FROM @lines;
    COMMIT;

    SELECT N'placed' AS result, @ref AS order_ref, @total AS total, CONVERT(VARCHAR(10), @delivery_date, 23) AS delivery_date, @json AS lines;
END
GO
