-- 2026-12-07: KPI per phone agent (Lena, Alexander, Ola, Jan) + intent 'complaint'.
--   * dbo.calls.agent: which Vapi assistant took the call (n8n "Map call report" maps the assistant id).
--   * dbo.usp_log_call: same as sql/12 plus @agent (kept on update if the new report has none).
-- The dashboard part is in sql/09 (call_agents). Additive only. Safe to re-run.
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
IF COL_LENGTH('dbo.calls', 'agent') IS NULL ALTER TABLE dbo.calls ADD agent NVARCHAR(30) NULL;
GO
CREATE OR ALTER PROCEDURE dbo.usp_log_call
    @payload NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF ISJSON(@payload) <> 1 BEGIN SELECT N'invalid_json' AS result; RETURN; END;

    DECLARE @call_id NVARCHAR(100), @channel NVARCHAR(20), @caller NVARCHAR(30), @started DATETIME2, @ended DATETIME2,
            @duration INT, @reason NVARCHAR(100), @turns INT, @tools INT, @used NVARCHAR(400), @tool_errors INT,
            @intent NVARCHAR(30), @transferred BIT, @cost DECIMAL(9,4), @summary NVARCHAR(2000), @transcript NVARCHAR(MAX),
            @agent NVARCHAR(30);

    SELECT @call_id = call_id, @channel = channel, @caller = NULLIF(caller, N''),
           @started = TRY_CONVERT(DATETIME2, LEFT(started_at, 27)), @ended = TRY_CONVERT(DATETIME2, LEFT(ended_at, 27)),
           @duration = duration_sec, @reason = ended_reason, @turns = ISNULL(user_turns, 0), @tools = ISNULL(tool_calls, 0),
           @used = NULLIF(tools_used, N''), @tool_errors = ISNULL(tool_errors, 0), @intent = ISNULL(NULLIF(intent, N''), N'other'),
           @transferred = ISNULL(transferred, 0), @cost = cost_usd, @summary = NULLIF(summary, N''), @transcript = NULLIF(transcript, N''),
           @agent = NULLIF(agent, N'')
      FROM OPENJSON(@payload) WITH (
           call_id NVARCHAR(100), channel NVARCHAR(20), caller NVARCHAR(30), started_at NVARCHAR(40), ended_at NVARCHAR(40),
           duration_sec INT, ended_reason NVARCHAR(100), user_turns INT, tool_calls INT, tools_used NVARCHAR(400),
           tool_errors INT, intent NVARCHAR(30), transferred BIT, cost_usd DECIMAL(9,4), summary NVARCHAR(2000),
           transcript NVARCHAR(MAX), agent NVARCHAR(30));

    IF @call_id IS NULL OR @call_id = N'' BEGIN SELECT N'missing_call_id' AS result; RETURN; END;
    IF @duration IS NULL AND @started IS NOT NULL AND @ended IS NOT NULL SET @duration = DATEDIFF(SECOND, @started, @ended);

    DECLARE @order_ref NVARCHAR(30) = (SELECT TOP 1 order_ref FROM dbo.orders WHERE source_call_id = @call_id);
    -- Containment: a call counts as solved by the bot unless it was transferred to a person or the caller never spoke.
    -- A complaint settled by policy (voucher) or registered for a callback counts as solved by the bot.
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
        summary = @summary, transcript = @transcript, agent = ISNULL(@agent, t.agent)
    WHEN NOT MATCHED THEN INSERT
        (call_id, channel, caller, started_at, ended_at, duration_sec, ended_reason, user_turns, tool_calls, tools_used,
         tool_errors, intent, transferred, outcome, order_ref, cost_usd, summary, transcript, agent)
    VALUES (@call_id, ISNULL(@channel, N'phone'), @caller, @started, @ended, @duration, @reason, @turns, @tools, @used,
         @tool_errors, @intent, @transferred, @outcome, @order_ref, @cost, @summary, @transcript, @agent);

    SELECT N'logged' AS result, @call_id AS call_id, @outcome AS outcome, @intent AS intent, @order_ref AS order_ref,
           @duration AS duration_sec, @agent AS agent;
END
GO
-- dbo.v_orders_report (sql/14) uses SELECT o.*: SQL Server binds its columns at creation, so new columns on
-- dbo.orders (sql/17-19) shifted them and broke the KPI dashboard. Refresh after every ALTER TABLE dbo.orders.
EXEC sp_refreshview N'dbo.v_orders_report';
GO
