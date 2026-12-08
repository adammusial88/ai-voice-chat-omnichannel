-- Phase 2 / steps 1-2: order drafts (state per conversation), richer orders, order_items.
-- Additive only, safe to re-run. Sizes follow the real dbo.orders columns (channel 20, sender_id 100).
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;   -- required for the filtered unique index (sqlcmd defaults to OFF)
SET ANSI_NULLS ON;

IF OBJECT_ID('dbo.order_drafts', 'U') IS NULL
CREATE TABLE dbo.order_drafts (
    channel           NVARCHAR(20)  NOT NULL,
    sender_id         NVARCHAR(100) NOT NULL,
    step              NVARCHAR(30)  NOT NULL,          -- basket | delivery_date | address | address_confirm | final_confirm
    items_json        NVARCHAR(MAX) NULL,              -- [{"id":1,"qty":2}, ...]
    delivery_date     DATE          NULL,
    street            NVARCHAR(120) NULL,
    building          NVARCHAR(20)  NULL,
    apartment         NVARCHAR(20)  NULL,
    postcode          NVARCHAR(10)  NULL,
    city              NVARCHAR(80)  NULL,
    phone             NVARCHAR(30)  NULL,
    address_confirmed BIT           NOT NULL CONSTRAINT DF_order_drafts_addr_conf DEFAULT 0,
    updated_at        DATETIME2     NOT NULL CONSTRAINT DF_order_drafts_updated DEFAULT SYSUTCDATETIME(),
    CONSTRAINT PK_order_drafts PRIMARY KEY (channel, sender_id)
);
GO

IF COL_LENGTH('dbo.orders', 'delivery_date')   IS NULL ALTER TABLE dbo.orders ADD delivery_date DATE NULL;
IF COL_LENGTH('dbo.orders', 'delivery_window') IS NULL ALTER TABLE dbo.orders ADD delivery_window NVARCHAR(20) NULL;
IF COL_LENGTH('dbo.orders', 'prepare_on')      IS NULL ALTER TABLE dbo.orders ADD prepare_on DATE NULL;
IF COL_LENGTH('dbo.orders', 'street')          IS NULL ALTER TABLE dbo.orders ADD street NVARCHAR(120) NULL;
IF COL_LENGTH('dbo.orders', 'building')        IS NULL ALTER TABLE dbo.orders ADD building NVARCHAR(20) NULL;
IF COL_LENGTH('dbo.orders', 'apartment')       IS NULL ALTER TABLE dbo.orders ADD apartment NVARCHAR(20) NULL;
IF COL_LENGTH('dbo.orders', 'postcode')        IS NULL ALTER TABLE dbo.orders ADD postcode NVARCHAR(10) NULL;
IF COL_LENGTH('dbo.orders', 'city')            IS NULL ALTER TABLE dbo.orders ADD city NVARCHAR(80) NULL;
IF COL_LENGTH('dbo.orders', 'phone')           IS NULL ALTER TABLE dbo.orders ADD phone NVARCHAR(30) NULL;
IF COL_LENGTH('dbo.orders', 'status')          IS NULL ALTER TABLE dbo.orders ADD status NVARCHAR(20) NOT NULL CONSTRAINT DF_orders_status DEFAULT N'new';
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'UX_orders_order_ref' AND object_id = OBJECT_ID('dbo.orders'))
    CREATE UNIQUE INDEX UX_orders_order_ref ON dbo.orders(order_ref) WHERE order_ref IS NOT NULL;
GO

IF OBJECT_ID('dbo.order_items', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.order_items (
        id         INT IDENTITY(1,1) PRIMARY KEY,
        order_id   INT NOT NULL CONSTRAINT FK_order_items_orders REFERENCES dbo.orders(id),
        dish_id    INT NOT NULL CONSTRAINT FK_order_items_menu_items REFERENCES dbo.menu_items(id),
        qty        INT NOT NULL CONSTRAINT CK_order_items_qty CHECK (qty > 0),
        unit_price DECIMAL(9,2) NOT NULL
    );
    CREATE INDEX IX_order_items_order ON dbo.order_items(order_id);
END
GO

SELECT TABLE_NAME, COUNT(*) AS columns_ FROM INFORMATION_SCHEMA.COLUMNS
WHERE TABLE_NAME IN ('orders', 'order_drafts', 'order_items') GROUP BY TABLE_NAME;
