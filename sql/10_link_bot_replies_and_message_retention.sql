-- 2026-12-02 follow-up to the KPI dashboard (owner asked to fix both known limits):
--  1. Bot replies were logged with channel = 'bot' and sender_id = 'bot', so they could not be linked to a customer.
--     From now on n8n ("Map reply to SQL") writes the customer's channel + sender_id and sender = 'bot'.
--     This script backfills the old rows: each bot reply gets the customer of the nearest inbound message
--     (inbound rows are logged 1-4 s after the reply), but ONLY when exactly one customer wrote within
--     +/- 2 minutes. Ambiguous rows stay channel = 'bot' and are left out of per-conversation KPIs.
--  2. Message retention: the text of messages older than 6 months is replaced by a placeholder.
--     The rows stay (dates, direction, handover flag) so counts keep working; addresses/phones in the text are gone.
--     Added to dbo.usp_retention_cleanup (run nightly by n8n "Nightly data cleanup").
--  3. KPI: handover rate is now per conversation (customer) instead of per reply.
-- Safe to re-run.
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

-- 1. Backfill old bot replies -------------------------------------------------------------
;WITH bot AS (
    SELECT b.id, b.created_at
    FROM dbo.messages AS b
    WHERE b.direction = N'out' AND b.channel = N'bot'
),
match AS (
    SELECT bot.id, n.channel, n.sender_id,
           (SELECT COUNT(DISTINCT CONCAT(x.channel, N'|', x.sender_id))
              FROM dbo.messages AS x
             WHERE x.direction = N'in'
               AND x.created_at BETWEEN DATEADD(SECOND, -120, bot.created_at) AND DATEADD(SECOND, 120, bot.created_at)) AS senders
    FROM bot
    CROSS APPLY (SELECT TOP 1 i.channel, i.sender_id
                   FROM dbo.messages AS i
                  WHERE i.direction = N'in'
                    AND ABS(DATEDIFF(MILLISECOND, i.created_at, bot.created_at)) <= 120000
                  ORDER BY ABS(DATEDIFF(MILLISECOND, i.created_at, bot.created_at))) AS n
)
UPDATE m
   SET m.channel = match.channel, m.sender_id = match.sender_id, m.sender = N'bot'
  FROM dbo.messages AS m
  JOIN match ON match.id = m.id
 WHERE match.senders = 1;
SELECT @@ROWCOUNT AS bot_replies_linked;
GO

-- 2. Retention now also covers message text ---------------------------------------------------
CREATE OR ALTER PROCEDURE dbo.usp_retention_cleanup
    @address_months INT = 6,
    @draft_days     INT = 7,
    @message_months INT = 6
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @orders_cleared INT, @drafts_deleted INT, @messages_cleared INT;
    DECLARE @placeholder NVARCHAR(40) = N'[removed after retention period]';

    UPDATE dbo.orders
       SET street = NULL, building = NULL, apartment = NULL, postcode = NULL, phone = NULL
     WHERE created_at < DATEADD(MONTH, -@address_months, SYSUTCDATETIME())
       AND (street IS NOT NULL OR building IS NOT NULL OR apartment IS NOT NULL OR postcode IS NOT NULL OR phone IS NOT NULL);
    SET @orders_cleared = @@ROWCOUNT;

    DELETE FROM dbo.order_drafts
     WHERE updated_at < DATEADD(DAY, -@draft_days, SYSUTCDATETIME());
    SET @drafts_deleted = @@ROWCOUNT;

    UPDATE dbo.messages
       SET message_text = @placeholder
     WHERE created_at < DATEADD(MONTH, -@message_months, SYSUTCDATETIME())
       AND message_text <> @placeholder;
    SET @messages_cleared = @@ROWCOUNT;

    SELECT @orders_cleared AS orders_address_cleared, @drafts_deleted AS drafts_deleted,
           @messages_cleared AS messages_text_cleared, SYSUTCDATETIME() AS run_at_utc;
END
GO
