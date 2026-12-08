-- 2026-12-07: delivery windows in the chat (same windows and capacity as the phone agents, sql/17).
--   * order_drafts.delivery_window: the window the customer chose (step 'delivery_window' after the address check).
-- The capacity check on save is in the chat's order SQL ("Finalize reply": app lock per area/day/window, same lock
-- name as dbo.usp_place_order, so chat and phone can never overbook a window together).
-- Additive only. Safe to re-run.
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
IF COL_LENGTH('dbo.order_drafts', 'delivery_window') IS NULL ALTER TABLE dbo.order_drafts ADD delivery_window NVARCHAR(20) NULL;
GO
