-- Data retention (owner decision 2026-12-02):
--  * delivery address + phone on orders are cleared 6 months after the order (items, totals, dates stay for KPIs)
--  * unfinished order drafts are deleted after 7 days without activity
-- Called nightly by the n8n workflow "Nightly data cleanup". Safe to re-run.
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
CREATE OR ALTER PROCEDURE dbo.usp_retention_cleanup
    @address_months INT = 6,
    @draft_days     INT = 7
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @orders_cleared INT, @drafts_deleted INT;

    UPDATE dbo.orders
       SET street = NULL, building = NULL, apartment = NULL, postcode = NULL, phone = NULL
     WHERE created_at < DATEADD(MONTH, -@address_months, SYSUTCDATETIME())
       AND (street IS NOT NULL OR building IS NOT NULL OR apartment IS NOT NULL OR postcode IS NOT NULL OR phone IS NOT NULL);
    SET @orders_cleared = @@ROWCOUNT;

    DELETE FROM dbo.order_drafts
     WHERE updated_at < DATEADD(DAY, -@draft_days, SYSUTCDATETIME());
    SET @drafts_deleted = @@ROWCOUNT;

    SELECT @orders_cleared AS orders_address_cleared, @drafts_deleted AS drafts_deleted, SYSUTCDATETIME() AS run_at_utc;
END
GO
