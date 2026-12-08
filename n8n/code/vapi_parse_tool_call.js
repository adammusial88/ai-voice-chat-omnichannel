// Vapi tool-call adapter (n8n workflow "Vapi voice tools", node "Parse tool call"). Deploy: node n8n/deploy-code-node.js.
// Delivery slot rules are deterministic code here; address -> postcode via "Look up address" + "Apply address";
// dishes, prices, currency, delivery area, minimum portions and one-order-per-call: dbo.usp_place_order (sql/11, sql/13).
const TZ = 'Europe/Warsaw';
const body = $json.body || {};
const msg = body.message || {};
const calls = msg.toolCallList || msg.toolCalls || [];
const call = msg.call || {};
const tc = calls[0] || {};
const fn = tc.function || {};
const name = fn.name || tc.name || '';
const toolCallId = String(tc.id || '');
const callId = String(call.id || ('no-call-' + toolCallId)).slice(0, 100);
const caller = String((call.customer && call.customer.number) || '').slice(0, 30);
const senderId = (caller || ('vapi-' + callId)).slice(0, 100);
let args = fn.arguments !== undefined ? fn.arguments : (tc.arguments || {});
if (typeof args === 'string') { try { args = JSON.parse(args); } catch (e) { args = {}; } }
args = args || {};
const now = DateTime.now().setZone(TZ);
const SQ = String.fromCharCode(39);
const q = v => (v === null || v === undefined || v === '') ? 'NULL' : 'N' + SQ + String(v).split(SQ).join(SQ + SQ) + SQ;
const clean = (v, max) => (v === null || v === undefined) ? '' : String(v).trim().slice(0, max);
const otherIds = calls.slice(1).map(c => c.id);
// One phone agent per market: the assistant's tool URL carries ?market=BER (German, Berlin, EUR) or ?market=WAW
// (Polish, Warsaw, PLN). City, currency and dish-name language follow from it, so an agent can never quote the
// other market's prices. Without the parameter: BER (the original German agent).
const MARKETS = {
  BER: { city: 'Berlin', currency: 'EUR', priceCol: 'm.price_eur', nameCol: 'm.name_de', lang: 'de', cc: 'de', other: 'Warszawa (Polish line or chat)' },
  WAW: { city: 'Warszawa', currency: 'PLN', priceCol: 'v.price', nameCol: 'm.name_pl', lang: 'pl', cc: 'pl', other: 'Berlin (German line or chat)' } };
const marketCode = String(($json.query && $json.query.market) || 'BER').toUpperCase();
const M = MARKETS[marketCode] || MARKETS.BER;
const out = (sql, result, extra) => [{ json: Object.assign({ tool: name, toolCallId, otherIds, callId, caller, senderId, market: marketCode, currency: M.currency, lang: M.lang, sql: sql || 'SELECT 1 AS ok;', result: result === undefined ? null : result }, extra || {}) }];

// Delivery: Tue/Fri, windows 17-19 / 19-21 / 21-23 with 8 stops each (dbo.delivery_windows, sql/17), Warsaw time (= Berlin time). Order deadline: midnight two days before delivery
// (Tuesday -> Sunday 24:00, Friday -> Wednesday 24:00), because the kitchen buys and cooks the day before. Max 90 days ahead.
const deadlineOf = d => d.startOf('day').minus({ days: 1 });
const slotError = iso => {
  const d = DateTime.fromISO(String(iso || '').slice(0, 10), { zone: TZ });
  if (!d.isValid) return 'date_format';
  if (d.weekday !== 2 && d.weekday !== 5) return 'not_tuesday_or_friday';
  if (now >= deadlineOf(d)) return 'order_deadline_passed';
  if (d.set({ hour: 17 }) > now.plus({ days: 90 })) return 'too_far_ahead';
  return null;
};
const nextDates = () => { const r = []; let d = now.startOf('day'); while (r.length < 3) { d = d.plus({ days: 1 }); if (!slotError(d.toISODate())) r.push({ date: d.toFormat('yyyy-MM-dd cccc'), order_by: deadlineOf(d).minus({ days: 1 }).toFormat('cccc yyyy-MM-dd') + ' 24:00' }); } return r; };

if (name === 'get_menu') return out(`SELECT v.id, ISNULL(${M.nameCol}, v.name) AS name, v.name AS name_en, ${M.priceCol} AS price, v.portion_g, v.allergens, v.may_contain, v.ingredients FROM dbo.v_menu AS v JOIN dbo.menu_items AS m ON m.id = v.id ORDER BY v.id;`);

if (name === 'check_delivery_date') {
  const iso = clean(args.date, 10);
  const err = slotError(iso);
  const info = { ok: !err, date: iso, error: err, today: now.toFormat('yyyy-MM-dd cccc HH:mm'),
    order_deadline_rule: 'midnight two days before delivery (Tuesday: Sunday 24:00, Friday: Wednesday 24:00)', next_delivery_dates: nextDates() };
  if (err) return out(null, info);
  // Valid day: free stops per delivery window (planner's windows + capacity, sql/17). "Tool result" adds them.
  return out(`SELECT window_code AS [window], free_stops FROM dbo.fn_window_availability(${q(marketCode)}, ${q(iso)}) ORDER BY start_time;`, undefined, { date_info: info });
}

// '19', '19:00', '19-21', 'neunzehn Uhr' (as digits) -> '19:00' = start of the window; SQL matches it (sql/17).
const windowStart = v => { const m = String(v || '').match(/(\d{1,2})(?:[:.](\d{2}))?/); return m && Number(m[1]) < 24 ? String(m[1]).padStart(2, '0') + ':' + (m[2] || '00') : ''; };

if (name === 'order_status') {
  const cols = 'SELECT TOP 3 order_ref, status, CONVERT(VARCHAR(10), delivery_date, 23) AS delivery_date, delivery_window, total, currency, items FROM dbo.orders';
  // Short references B1042 / W1043 (sql/22): dbo.fn_resolve_order_ref also takes '1042', a misheard letter
  // ("be"/"we") and old FFP-... numbers.
  const raw = clean(args.order_ref, 40).toUpperCase().replace(/[^A-Z0-9]/g, '');
  if (/\d{3,}/.test(raw)) return out(`${cols} WHERE order_ref = dbo.fn_resolve_order_ref(${q(raw)});`);
  if (raw) return out(null, { found: false, error: 'order_ref_format', hint: 'Order references are a letter and a number, e.g. B1042 (Berlin) or W1043 (Warsaw). Ask the customer for the number.' });
  const digits = caller.replace(/\D/g, '').slice(-9);
  if (digits.length === 9) return out(`${cols} WHERE sender_id = ${q(caller)} OR REPLACE(REPLACE(REPLACE(ISNULL(phone, N''), N' ', N''), N'-', N''), N'+', N'') LIKE ${q('%' + digits)} ORDER BY created_at DESC;`);
  return out(null, { found: false, error: 'no_caller_number', hint: 'No phone number on this call (web call). Ask for the order reference.' });
}

if (name === 'place_order') {
  const items = (Array.isArray(args.items) ? args.items : []).map(i => ({ id: Number(i && (i.id !== undefined ? i.id : i.dish_id)), qty: Number(i && (i.qty !== undefined ? i.qty : i.quantity)) }));
  const date = clean(args.delivery_date, 10);
  const WARSAW = ['warszawa', 'warsaw', 'warschau', 'varsovie', 'varsovia'];
  const BERLIN = ['berlin'];
  const plain = s => String(s || '').toLowerCase().replace(/ł/g, 'l').normalize('NFD').replace(/[̀-ͯ]/g, '').trim();
  // The caller is NOT asked for a postcode: the nodes "Look up address" (OpenStreetMap Nominatim) + "Apply address"
  // find it from street + house number + city, and the caller confirms the full address in the summary.
  // args.postcode is only a fallback when the lookup service is down. Final area check (city + postcode range +
  // currency) = dbo.fn_delivery_area inside usp_place_order (sql/13).
  // The market fixes the city; a different city named by the caller is outside this line's area.
  const cityKey = plain(args.city);
  const mine = (M.city === 'Berlin' ? BERLIN : WARSAW);
  const a = { street: clean(args.street, 120), building: clean(args.building, 20), apartment: clean(args.apartment, 20),
              postcode: clean(args.postcode, 10), city: M.city, phone: clean(args.phone, 30) || caller };
  const errors = [];
  const dErr = slotError(date);
  if (dErr) errors.push('delivery_date: ' + dErr);
  if (!a.street) errors.push('street missing');
  if (!a.building) errors.push('building number missing'); else if (!/\d/.test(a.building)) errors.push('building number must contain a digit');
  if (cityKey && !mine.includes(cityKey)) errors.push('outside delivery area: this line delivers only in ' + M.city + '; for ' + M.other);
  const pdg = a.phone.replace(/\D/g, '');
  if (pdg.length < 9 || pdg.length > 15) errors.push('phone number missing or invalid');
  if (!items.length) errors.push('no dishes');
  if (errors.length) return out(null, { ok: false, errors, next_delivery_dates: nextDates() });
  const confirmed = args.confirmed === true || args.confirmed === 'true';
  return out(null, undefined, {
    lookup: { street: a.building + ' ' + a.street, city: a.city, countrycodes: M.cc },
    order: { items, date, a, confirmed, window: windowStart(args.delivery_window) } });
}

// Complaints (care agents Jan / Alexander): the code decides, not the model. dbo.usp_register_complaint (sql/17)
// finds the order (reference or caller number, last 7 days), computes the delay from the booked window's end and
// issues at most one voucher per order (dbo.voucher_rules). Every complaint becomes a HubSpot ticket ("Tool result").
if (name === 'register_complaint') {
  const CATS = ['late_delivery', 'missing_item', 'wrong_item', 'quality', 'damaged', 'health', 'other'];
  const category = CATS.includes(args.category) ? args.category : 'other';
  const raw = clean(args.order_ref, 40).toUpperCase().replace(/[^A-Z0-9]/g, '');
  const m = /\d{3,}/.test(raw);
  if (raw && !m) return out(null, { ok: false, error: 'order_ref_format', hint: 'Order references are a letter and a number, e.g. B1042 or W1043. Ask the caller for the number, or leave order_ref empty to use the caller\'s number.' });
  const digits = caller.replace(/\D/g, '');
  if (!m && digits.length < 9) return out(null, { ok: false, error: 'no_caller_number', hint: 'No phone number on this call. Ask for the order number (e.g. B1042) and call again with order_ref.' });
  const notDelivered = args.not_delivered === true || args.not_delivered === 'true';
  const t = String(args.delivered_at || '').match(/(\d{1,2})(?:[:.](\d{2}))?/);
  const deliveredAt = t && Number(t[1]) < 24 ? String(t[1]).padStart(2, '0') + ':' + (t[2] || '00') : '';
  if (category === 'late_delivery' && !notDelivered && !deliveredAt)
    return out(null, { ok: false, error: 'delivered_at_missing', hint: 'Ask at what time the delivery arrived (or whether it has not arrived at all), then call register_complaint again with delivered_at (HH:MM) or not_delivered=true.' });
  const description = clean(args.description, 1000);
  return out(`SET NOCOUNT ON; DECLARE @ref NVARCHAR(30) = ${m ? `ISNULL(dbo.fn_resolve_order_ref(${q(raw)}), ${q(raw)})` : 'NULL'}; EXEC dbo.usp_register_complaint @channel = N'voice', @call_id = ${q(callId)}, @phone = ${q(caller)}, @order_ref = @ref, @category = ${q(category)}, @description = ${q(description)}, @delivered_at = ${q(deliveredAt)}, @not_delivered = ${notDelivered ? 1 : 0}, @area_city = ${q(M.city)};`,
    undefined, { complaint: { category, description, caller_name: clean(args.caller_name, 80) } });
}

// Knowledge base (Qdrant, kb/*.md): nodes "Knowledge search?" -> "Search knowledge base" -> "Knowledge result".
if (name === 'search_knowledge') {
  const query = clean(args.query, 300);
  if (!query) return out(null, { ok: false, error: 'query_missing', hint: 'Call search_knowledge with the caller\'s question as query.' });
  return out(null, undefined, { kb_query: query });
}

// Handover to a person: answer Vapi at once; HubSpot ticket + Telegram alert run after the response
// (nodes "Handover?" -> "Caller contact" -> "Create ticket" -> "Handover alert").
if (name === 'handover') {
  const REASONS = ['complaint', 'wants_person', 'cannot_help', 'allergy', 'other'];
  const reason = REASONS.includes(args.reason) ? args.reason : 'other';
  const phone = clean(args.callback_phone, 30) || caller;
  const pdg = phone.replace(/\D/g, '');
  if (pdg.length < 9 || pdg.length > 15) return out(null, { ok: false, error: 'callback_phone_missing', hint: 'This call has no caller number. Ask for a phone number for the callback and call handover again with callback_phone.' });
  const summary = clean(args.summary, 1000) || '(no summary)';
  return out(null, { ok: true, status: 'handover_created', callback_phone: phone,
    next_step: 'Tell the caller that a colleague will call back at this number as soon as possible, at the latest on the next working day. Ask if there is anything else; otherwise say goodbye.' },
    { handover: { reason, summary, phone, name: clean(args.caller_name, 80), priority: (reason === 'complaint' || reason === 'allergy') ? 'HIGH' : 'MEDIUM' } });
}

return out(null, { ok: false, error: 'unknown_tool', tool: name });