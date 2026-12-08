-- Phone/voice call log (one row per Vapi call), filled from Vapi's end-of-call report by the n8n workflow
-- "Vapi voice tools" (POST /webhook/vapi-events). Feeds the KPI dashboard: containment, handover, intents, duration, cost.
-- Intent is derived deterministically from the tools the bot used (no extra LLM call); outcome is decided here.
-- Safe to re-run.
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

IF OBJECT_ID(N'dbo.calls', N'U') IS NULL
CREATE TABLE dbo.calls (
    id            INT IDENTITY(1,1) PRIMARY KEY,
    call_id       NVARCHAR(100) NOT NULL,
    channel       NVARCHAR(20)  NOT NULL CONSTRAINT DF_calls_channel DEFAULT N'phone',  -- phone | web_call
    caller        NVARCHAR(30)  NULL,          -- E.164 number, NULL for web calls
    started_at    DATETIME2     NULL,          -- UTC
    ended_at      DATETIME2     NULL,          -- UTC
    duration_sec  INT           NULL,
    ended_reason  NVARCHAR(100) NULL,
    user_turns    INT           NOT NULL CONSTRAINT DF_calls_user_turns DEFAULT 0,
    tool_calls    INT           NOT NULL CONSTRAINT DF_calls_tool_calls DEFAULT 0,
    tools_used    NVARCHAR(400) NULL,          -- distinct tool names, comma separated
    tool_errors   INT           NOT NULL CONSTRAINT DF_calls_tool_errors DEFAULT 0,
    intent        NVARCHAR(30)  NOT NULL CONSTRAINT DF_calls_intent DEFAULT N'other',  -- order | order_status | menu_question | handover | other
    transferred   BIT           NOT NULL CONSTRAINT DF_calls_transferred DEFAULT 0,
    outcome       NVARCHAR(20)  NOT NULL CONSTRAINT DF_calls_outcome DEFAULT N'answered', -- order_placed | answered | handover | abandoned
    order_ref     NVARCHAR(30)  NULL,
    cost_usd      DECIMAL(9,4)  NULL,
    summary       NVARCHAR(2000) NULL,
    transcript    NVARCHAR(MAX) NULL,          -- cleared by usp_retention_cleanup after @message_months
    created_at    DATETIME2     NOT NULL CONSTRAINT DF_calls_created_at DEFAULT SYSUTCDATETIME()
);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_calls_call_id')
    CREATE UNIQUE INDEX UX_calls_call_id ON dbo.calls (call_id);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_calls_started_at')
    CREATE INDEX IX_calls_started_at ON dbo.calls (started_at) INCLUDE (channel, outcome, intent, duration_sec, cost_usd);
GO

-- Upsert one call from a JSON payload (idempotent: Vapi may resend the report).
CREATE OR ALTER PROCEDURE dbo.usp_log_call
    @payload NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF ISJSON(@payload) <> 1 BEGIN SELECT N'invalid_json' AS result; RETURN; END;

    DECLARE @call_id NVARCHAR(100), @channel NVARCHAR(20), @caller NVARCHAR(30), @started DATETIME2, @ended DATETIME2,
            @duration INT, @reason NVARCHAR(100), @turns INT, @tools INT, @used NVARCHAR(400), @tool_errors INT,
            @intent NVARCHAR(30), @transferred BIT, @cost DECIMAL(9,4), @summary NVARCHAR(2000), @transcript NVARCHAR(MAX);

    SELECT @call_id = call_id, @channel = channel, @caller = NULLIF(caller, N''),
           @started = TRY_CONVERT(DATETIME2, LEFT(started_at, 27)), @ended = TRY_CONVERT(DATETIME2, LEFT(ended_at, 27)),
           @duration = duration_sec, @reason = ended_reason, @turns = ISNULL(user_turns, 0), @tools = ISNULL(tool_calls, 0),
           @used = NULLIF(tools_used, N''), @tool_errors = ISNULL(tool_errors, 0), @intent = ISNULL(NULLIF(intent, N''), N'other'),
           @transferred = ISNULL(transferred, 0), @cost = cost_usd, @summary = NULLIF(summary, N''), @transcript = NULLIF(transcript, N'')
      FROM OPENJSON(@payload) WITH (
           call_id NVARCHAR(100), channel NVARCHAR(20), caller NVARCHAR(30), started_at NVARCHAR(40), ended_at NVARCHAR(40),
           duration_sec INT, ended_reason NVARCHAR(100), user_turns INT, tool_calls INT, tools_used NVARCHAR(400),
           tool_errors INT, intent NVARCHAR(30), transferred BIT, cost_usd DECIMAL(9,4), summary NVARCHAR(2000),
           transcript NVARCHAR(MAX));

    IF @call_id IS NULL OR @call_id = N'' BEGIN SELECT N'missing_call_id' AS result; RETURN; END;
    IF @duration IS NULL AND @started IS NOT NULL AND @ended IS NOT NULL SET @duration = DATEDIFF(SECOND, @started, @ended);

    DECLARE @order_ref NVARCHAR(30) = (SELECT TOP 1 order_ref FROM dbo.orders WHERE source_call_id = @call_id);
    -- Containment: a call counts as solved by the bot unless it was transferred to a person or the caller never spoke.
    DECLARE @outcome NVARCHAR(20) =
        CASE WHEN @transferred = 1 OR @intent = N'handover' THEN N'handover'
             WHEN @order_ref IS NOT NULL THEN N'order_placed'
             WHEN @turns = 0 THEN N'abandoned'
             ELSE N'answered' END;
    IF @order_ref IS NOT NULL AND @intent <> N'handover' SET @intent = N'order';

    MERGE dbo.calls AS t
    USING (SELECT @call_id AS call_id) AS s ON t.call_id = s.call_id
    WHEN MATCHED THEN UPDATE SET
        channel = ISNULL(@channel, t.channel), caller = @caller, started_at = @started, ended_at = @ended, duration_sec = @duration,
        ended_reason = @reason, user_turns = @turns, tool_calls = @tools, tools_used = @used, tool_errors = @tool_errors,
        intent = @intent, transferred = @transferred, outcome = @outcome, order_ref = @order_ref, cost_usd = @cost,
        summary = @summary, transcript = @transcript
    WHEN NOT MATCHED THEN INSERT
        (call_id, channel, caller, started_at, ended_at, duration_sec, ended_reason, user_turns, tool_calls, tools_used,
         tool_errors, intent, transferred, outcome, order_ref, cost_usd, summary, transcript)
    VALUES (@call_id, ISNULL(@channel, N'phone'), @caller, @started, @ended, @duration, @reason, @turns, @tools, @used,
         @tool_errors, @intent, @transferred, @outcome, @order_ref, @cost, @summary, @transcript);

    SELECT N'logged' AS result, @call_id AS call_id, @outcome AS outcome, @intent AS intent, @order_ref AS order_ref, @duration AS duration_sec;
END
GO

-- Retention: call transcripts, summaries and caller numbers are cleared like message text (default 6 months).
CREATE OR ALTER PROCEDURE dbo.usp_retention_cleanup
    @address_months INT = 6,
    @draft_days     INT = 7,
    @message_months INT = 6
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @orders_cleared INT, @drafts_deleted INT, @messages_cleared INT, @calls_cleared INT;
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

    UPDATE dbo.calls
       SET transcript = NULL, summary = NULL, caller = NULL
     WHERE created_at < DATEADD(MONTH, -@message_months, SYSUTCDATETIME())
       AND (transcript IS NOT NULL OR summary IS NOT NULL OR caller IS NOT NULL);
    SET @calls_cleared = @@ROWCOUNT;

    SELECT @orders_cleared AS orders_address_cleared, @drafts_deleted AS drafts_deleted,
           @messages_cleared AS messages_text_cleared, @calls_cleared AS calls_cleared, SYSUTCDATETIME() AS run_at_utc;
END
GO
