-- 2026-12-04: deliveries in Berlin (EUR) and Warsaw (PLN); German dish names for the phone line.
--   * dbo.delivery_areas: one row per city (name variants, postcode format/range, currency). The address rule now
--     lives here, so every channel can reuse it; usp_place_order rejects addresses outside an active area.
--   * menu_items.name_de + price_eur (proposed values below, owner may change them with a simple UPDATE).
--   * orders.currency (existing orders = PLN). Totals are stored in the order's currency.
-- Additive only (new table, new columns, procedure update). dbo.v_menu is unchanged, so the chat is not affected.
-- Safe to re-run.
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

IF OBJECT_ID(N'dbo.delivery_areas', N'U') IS NULL
CREATE TABLE dbo.delivery_areas (
    code            CHAR(3)       NOT NULL PRIMARY KEY,   -- WAW | BER
    city            NVARCHAR(80)  NOT NULL,               -- canonical name stored on the order
    country         CHAR(2)       NOT NULL,
    aliases         NVARCHAR(400) NOT NULL,               -- comma separated, compared case- and accent-insensitive
    postcode_format VARCHAR(10)   NOT NULL,               -- NN-NNN | NNNNN
    postcode_min    INT           NOT NULL,               -- postcode digits as number, inclusive
    postcode_max    INT           NOT NULL,
    currency        CHAR(3)       NOT NULL,
    active          BIT           NOT NULL CONSTRAINT DF_delivery_areas_active DEFAULT 1
);
GO
MERGE dbo.delivery_areas AS t
USING (VALUES
    ('WAW', N'Warszawa', 'PL', N'warszawa,warsaw,warschau,varsovie,varsovia', 'NN-NNN',     0,  4999, 'PLN'),
    ('BER', N'Berlin',   'DE', N'berlin',                                      'NNNNN',  10115, 14199, 'EUR')
) AS s (code, city, country, aliases, postcode_format, postcode_min, postcode_max, currency)
ON t.code = s.code
WHEN MATCHED THEN UPDATE SET city = s.city, country = s.country, aliases = s.aliases, postcode_format = s.postcode_format,
                             postcode_min = s.postcode_min, postcode_max = s.postcode_max, currency = s.currency
WHEN NOT MATCHED THEN INSERT (code, city, country, aliases, postcode_format, postcode_min, postcode_max, currency)
     VALUES (s.code, s.city, s.country, s.aliases, s.postcode_format, s.postcode_min, s.postcode_max, s.currency);
GO

IF COL_LENGTH('dbo.menu_items', 'name_de') IS NULL   ALTER TABLE dbo.menu_items ADD name_de NVARCHAR(100) NULL;
IF COL_LENGTH('dbo.menu_items', 'price_eur') IS NULL ALTER TABLE dbo.menu_items ADD price_eur DECIMAL(9,2) NULL;
IF COL_LENGTH('dbo.orders', 'currency') IS NULL
    ALTER TABLE dbo.orders ADD currency CHAR(3) NOT NULL CONSTRAINT DF_orders_currency DEFAULT 'PLN' WITH VALUES;
GO
-- Proposed German names and EUR prices (only filled where still empty, so owner changes are kept on re-run).
-- NOTE: the EUR values below are superseded by sql/15 (EUR = PLN / reporting rate, owner decision 2026-12-04).
UPDATE m SET name_de = ISNULL(m.name_de, s.name_de), price_eur = ISNULL(m.price_eur, s.price_eur)
FROM dbo.menu_items AS m
JOIN (VALUES
    (1, N'Hähnchen-Reis-Bowl',          8.90),
    (2, N'Veganes Kichererbsen-Curry',  7.90),
    (3, N'Lachs-Quinoa-Bowl',          10.90),
    (4, N'Rindfleisch-Chili',           9.40),
    (5, N'Shoyu-Ramen',                 9.90),
    (6, N'Hähnchen Tikka Masala',      10.40),
    (7, N'Sardinen-Aufstrich',          8.90)
) AS s (id, name_de, price_eur) ON s.id = m.id;
GO

-- Address check shared by all channels: returns the matching area (or nothing).
-- City is optional: without it the postcode alone decides (Warsaw 00-000..04-999 and Berlin 10115..14199 do not overlap).
CREATE OR ALTER FUNCTION dbo.fn_delivery_area (@city NVARCHAR(80), @postcode NVARCHAR(10))
RETURNS TABLE
AS RETURN
SELECT TOP (1) a.code, a.city, a.country, a.currency, a.postcode_format
FROM dbo.delivery_areas AS a
WHERE a.active = 1
  AND (   (a.postcode_format = 'NN-NNN' AND @postcode LIKE '[0-9][0-9]-[0-9][0-9][0-9]'
           AND TRY_CAST(REPLACE(@postcode, '-', '') AS INT) BETWEEN a.postcode_min AND a.postcode_max)
       OR (a.postcode_format = 'NNNNN' AND @postcode LIKE '[0-9][0-9][0-9][0-9][0-9]' AND LEN(@postcode) = 5
           AND TRY_CAST(@postcode AS INT) BETWEEN a.postcode_min AND a.postcode_max))   -- TRY_CAST: SQL may evaluate this before the LIKE
  AND (   NULLIF(LTRIM(RTRIM(@city)), N'') IS NULL
       OR EXISTS (SELECT 1 FROM STRING_SPLIT(a.aliases, N',') AS s
                  WHERE LTRIM(RTRIM(s.value)) = LTRIM(RTRIM(@city)) COLLATE Latin1_General_CI_AI))
ORDER BY a.code;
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
    @preview_only  BIT = 0,                -- 1 = validate and price only, insert nothing
    @lang          CHAR(2) = 'en'          -- 'de' / 'pl' = German / Polish dish names in the returned lines
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    -- Same call already produced an order: return it instead of inserting a second one.
    IF @preview_only = 0 AND EXISTS (SELECT 1 FROM dbo.orders WHERE source_call_id = @call_id)
    BEGIN
        SELECT N'duplicate' AS result, order_ref, total, CONVERT(VARCHAR(10), delivery_date, 23) AS delivery_date, items AS lines,
               currency, city
        FROM dbo.orders WHERE source_call_id = @call_id;
        RETURN;
    END

    DECLARE @area_city NVARCHAR(80), @currency CHAR(3);
    SELECT @area_city = city, @currency = currency FROM dbo.fn_delivery_area(@city, @postcode);
    IF @currency IS NULL
    BEGIN
        SELECT N'outside_area' AS result, NULL AS order_ref, NULL AS total, NULL AS delivery_date, NULL AS lines,
               NULL AS currency, NULL AS city; RETURN;
    END

    DECLARE @req TABLE (id INT, qty INT);
    IF ISJSON(@items) = 1
        INSERT INTO @req (id, qty)
        SELECT id, SUM(qty) FROM OPENJSON(@items) WITH (id INT '$.id', qty INT '$.qty') GROUP BY id;

    DECLARE @lines TABLE (id INT, name NVARCHAR(100), qty INT, price DECIMAL(9,2));
    INSERT INTO @lines (id, name, qty, price)
    SELECT m.id, CASE @lang WHEN 'de' THEN ISNULL(m.name_de, m.name) WHEN 'pl' THEN ISNULL(m.name_pl, m.name) ELSE m.name END, r.qty,   -- name_pl: sql/16 (run 16 first)
           CASE WHEN @currency = 'EUR' THEN m.price_eur ELSE m.price END
    FROM @req AS r JOIN dbo.menu_items AS m ON m.id = r.id AND m.active = 1
    WHERE r.qty BETWEEN 1 AND 50
      AND (CASE WHEN @currency = 'EUR' THEN m.price_eur ELSE m.price END) IS NOT NULL;   -- no EUR price = not sold in Berlin

    DECLARE @portions INT = (SELECT ISNULL(SUM(qty), 0) FROM @lines);
    DECLARE @total DECIMAL(9,2) = (SELECT ISNULL(SUM(qty * price), 0) FROM @lines);
    DECLARE @json NVARCHAR(MAX) = (SELECT id, qty, name, price FROM @lines ORDER BY id FOR JSON PATH);

    IF NOT EXISTS (SELECT 1 FROM @req) OR (SELECT COUNT(*) FROM @req) <> (SELECT COUNT(*) FROM @lines)
    BEGIN
        SELECT N'invalid_items' AS result, NULL AS order_ref, @total AS total, NULL AS delivery_date, @json AS lines, @currency AS currency, @area_city AS city; RETURN;
    END
    IF @portions < 3
    BEGIN
        SELECT N'min_portions' AS result, NULL AS order_ref, @total AS total, NULL AS delivery_date, @json AS lines, @currency AS currency, @area_city AS city; RETURN;
    END
    IF @preview_only = 1
    BEGIN
        SELECT N'preview' AS result, NULL AS order_ref, @total AS total, CONVERT(VARCHAR(10), @delivery_date, 23) AS delivery_date, @json AS lines, @currency AS currency, @area_city AS city; RETURN;
    END

    -- Order reference FFP-yyMMdd-XXXXXX (local date, crypto-random, no 0/O/1/I).
    DECLARE @A CHAR(32) = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    DECLARE @rnd VARBINARY(6) = CRYPT_GEN_RANDOM(6), @i INT = 1, @suffix VARCHAR(6) = '';
    WHILE @i <= 6 BEGIN SET @suffix += SUBSTRING(@A, (CAST(SUBSTRING(@rnd, @i, 1) AS INT) % 32) + 1, 1); SET @i += 1; END
    DECLARE @ref NVARCHAR(30) = N'FFP-' + FORMAT(CAST(SYSDATETIMEOFFSET() AT TIME ZONE 'Central European Standard Time' AS DATE), 'yyMMdd') + N'-' + @suffix;

    BEGIN TRAN;
        INSERT INTO dbo.orders (channel, sender_id, items, total, order_ref, delivery_date, delivery_window, prepare_on,
                                street, building, apartment, postcode, city, phone, status, source_call_id, currency)
        VALUES (@channel, @sender_id, @json, @total, @ref, @delivery_date, N'17:00-21:00', DATEADD(DAY, -1, @delivery_date),
                @street, @building, NULLIF(@apartment, N''), @postcode, @area_city, @phone, N'new', @call_id, @currency);
        DECLARE @oid INT = SCOPE_IDENTITY();
        INSERT INTO dbo.order_items (order_id, dish_id, qty, unit_price) SELECT @oid, id, qty, price FROM @lines;
    COMMIT;

    SELECT N'placed' AS result, @ref AS order_ref, @total AS total, CONVERT(VARCHAR(10), @delivery_date, 23) AS delivery_date, @json AS lines,
           @currency AS currency, @area_city AS city;
END
GO
