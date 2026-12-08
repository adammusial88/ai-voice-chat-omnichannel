// Vapi end-of-call report -> one row for dbo.calls (via dbo.usp_log_call, sql/12). Other server messages are ignored.
const m = ($json.body || {}).message || {};
if (m.type !== 'end-of-call-report') return [];
const call = m.call || {};
const art = m.artifact || {};
const msgs = art.messages || m.messages || [];
const names = [];
for (const x of msgs) if (x.role === 'tool_calls') for (const tc of (x.toolCalls || [])) names.push((tc.function || {}).name || tc.name || '');
const used = [...new Set(names.filter(Boolean))];
const toolErrors = msgs.filter(x => x.role === 'tool_call_result' && /system_error|unknown_tool/.test(String(x.result || ''))).length;
const reason = String(m.endedReason || call.endedReason || '');
const transferred = /forward|transfer/i.test(reason) || (art.transfers || []).length > 0 || used.some(n => /transfer|handover/i.test(n));
const has = n => used.includes(n);
// Phone agent (KPI per agent, sql/20): assistant id -> name; fallback = assistant metadata set by New-VapiAssistant.ps1.
const AGENTS = { 'LENA_ASSISTANT_ID': 'Lena', 'LENA_OLD_ASSISTANT_ID': 'Lena',
  'ALEXANDER_ASSISTANT_ID': 'Alexander', 'OLA_ASSISTANT_ID': 'Ola', 'JAN_ASSISTANT_ID': 'Jan' };
const asst = m.assistant || call.assistant || {};
const meta = asst.metadata || {};
const agent = AGENTS[call.assistantId || asst.id] || ({ 'BER-order': 'Lena', 'BER-care': 'Alexander', 'WAW-order': 'Ola', 'WAW-care': 'Jan' })[meta.market + '-' + meta.role] || '';
const intent = transferred ? 'handover'
  : has('register_complaint') ? 'complaint'
  : (has('place_order') || has('check_delivery_date')) ? 'order'
  : has('order_status') ? 'order_status'
  : has('get_menu') ? 'menu_question'
  : 'other';
const payload = {
  call_id: String(call.id || '').slice(0, 100),
  channel: call.type === 'webCall' ? 'web_call' : 'phone',
  caller: String((call.customer || {}).number || '').slice(0, 30),
  started_at: m.startedAt || call.startedAt || null,
  ended_at: m.endedAt || call.endedAt || null,
  duration_sec: m.durationSeconds !== undefined ? Math.round(Number(m.durationSeconds)) : null,
  ended_reason: reason.slice(0, 100),
  user_turns: msgs.filter(x => x.role === 'user').length,
  tool_calls: names.length,
  tools_used: used.join(',').slice(0, 400),
  tool_errors: toolErrors,
  intent,
  agent,
  transferred,
  cost_usd: m.cost !== undefined ? Number(m.cost) : null,
  summary: String((m.analysis || {}).summary || m.summary || '').slice(0, 2000),
  transcript: String(art.transcript || m.transcript || '').slice(0, 50000)
};
const SQ = String.fromCharCode(39);
const sql = 'SET NOCOUNT ON; EXEC dbo.usp_log_call @payload = N' + SQ + JSON.stringify(payload).split(SQ).join(SQ + SQ) + SQ + ';';
return [{ json: { call_id: payload.call_id, intent, sql } }];