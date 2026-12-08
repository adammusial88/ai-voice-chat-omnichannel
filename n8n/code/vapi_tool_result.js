// Node "Tool result" (workflow "Vapi voice tools"). Deploy: node n8n/deploy-code-node.js.
// Turns SQL rows into the short JSON string Vapi gives back to the model.
// place_order goes through "Apply address" (postcode lookup); all other tools come straight from "Parse tool call".
const p = $('Apply address').isExecuted ? $('Apply address').first().json
  : $('Knowledge result').isExecuted ? $('Knowledge result').first().json
  : $('Parse tool call').first().json;
const rows = $input.all().map(i => i.json || {});
const failed = rows.some(r => r.error);
const J = s => { try { return JSON.parse(s || '[]'); } catch (e) { return []; } };
const lineText = l => l.map(x => x.qty + ' x ' + x.name).join(', ');
let res = p.result;
let placed = false;
let alert = '';
if (res === null || res === undefined) {
  if (failed) res = { ok: false, error: 'system_error', hint: 'Apologise, retry at most once, then offer a callback or a colleague.' };
  else if (p.tool === 'get_menu') {
    // One market per phone line (Parse tool call: ?market=BER|WAW) -> exactly one currency in the result.
    const cur = p.currency || 'EUR';
    const city = cur === 'PLN' ? 'Warsaw' : 'Berlin';
    res = { currency: cur, rules: `Prices are in ${cur} for ${city}; never mention another currency. Minimum order 3 portions in total. Delivery only in ${city}, Tuesdays and Fridays in one of the windows 17-19, 19-21 or 21-23 (limited stops; check_delivery_date shows the free ones); order deadline midnight two days before (Tuesday: Sunday 24:00, Friday: Wednesday 24:00). Say dish names in the caller's language (field name). Name only the allergens listed here; for severe allergies offer a colleague.`,
      dishes: rows.filter(r => r.id).map(r => ({ id: r.id, name: r.name, name_en: r.name_en, price: Number(r.price), portion_g: r.portion_g, allergens: r.allergens || 'none', may_contain: r.may_contain || 'none', ingredients: r.ingredients })) };
  }
  else if (p.tool === 'order_status') {
    const found = rows.filter(r => r.order_ref);
    res = found.length ? { found: true, orders: found.map(r => ({ order_ref: r.order_ref, status: r.status, delivery_date: r.delivery_date, delivery_window: r.delivery_window, total: Number(r.total), currency: r.currency, dishes: lineText(J(r.items)) })) } : { found: false, hint: 'No order found. Ask for the order reference or offer a colleague.' };
  }
  else if (p.tool === 'check_delivery_date') {
    // Free stops per window (dbo.fn_window_availability, sql/17).
    const free = rows.filter(r => r.window && Number(r.free_stops) > 0).map(r => r.window);
    res = Object.assign({}, p.date_info, free.length
      ? { delivery_windows_free: free, hint: 'Offer at most these free windows (e.g. "17 bis 19 oder 19 bis 21 Uhr") and ask which one suits. Pass the chosen one as delivery_window to place_order.' }
      : { ok: false, error: 'day_full', hint: 'All delivery windows on this day are fully booked. Offer the next delivery date.' });
  }
  else if (p.tool === 'register_complaint') {
    const r = rows[0] || {};
    const base = { complaint_ref: r.complaint_ref, order_ref: r.order_ref, delivery_date: r.delivery_date, delivery_window: r.delivery_window };
    const spell = 'Say references and codes slowly, character by character.';
    if (r.result === 'voucher_issued') res = Object.assign({ ok: true, status: 'voucher_issued', delay_minutes: r.delay_minutes, voucher_code: r.voucher_code, percent_off: r.percent_off, voucher_amount: Number(r.voucher_amount), currency: r.currency, valid_until: r.valid_until,
      next_step: 'Apologise for the delay. Tell the caller the voucher (amount, code, valid until; it is given at the next order) and the complaint reference. ' + spell }, base);
    else if (r.result === 'below_threshold') res = Object.assign({ ok: true, status: 'registered_no_voucher', delay_minutes: r.delay_minutes,
      next_step: 'The delivery came less than 30 minutes after the booked window: by our policy there is no voucher. Apologise, say the feedback goes to the delivery team, give the complaint reference. ' + spell }, base);
    else if (r.result === 'voucher_already_issued') res = Object.assign({ ok: true, status: 'registered_for_review',
      next_step: 'A voucher was already issued for this order, so a colleague reviews this personally and calls back by the next working day. Give the complaint reference. ' + spell }, base);
    else if (r.result === 'window_not_over') res = Object.assign({ ok: false, error: 'window_not_over',
      hint: 'The booked delivery window has not ended yet, so the delivery is not late. Tell the caller the window and offer to help if nothing arrives by its end.' }, base);
    else if (r.result === 'order_not_found') res = { ok: false, error: 'order_not_found', hint: 'No delivered order in the last 7 days for this number. Ask for the order number (letter + number, e.g. B1042) and call again with order_ref; if still nothing, offer a colleague (handover).' };
    else if (r.category === 'health') res = Object.assign({ ok: true, status: 'escalated_urgent',
      next_step: 'Health issue: if the caller has acute symptoms (breathing problems, swelling), tell them to call 112 now. Otherwise say you connect them to a colleague right away and call transfer_to_human immediately. Do not discuss causes or compensation.' }, base);
    else if (r.complaint_ref) res = Object.assign({ ok: true, status: 'registered',
      next_step: 'Apologise. A colleague checks this and calls back by the next working day (refund or redelivery is decided by a person). Give the complaint reference. ' + spell }, base);
    else res = { ok: false, error: 'system_error', hint: 'Apologise, then offer a colleague (handover).' };
    if (r.complaint_ref) {
      const c = p.complaint || {};
      p.handover = { reason: 'Reklamation ' + r.complaint_ref + ' (' + r.category + ')', phone: p.caller, name: c.caller_name || '',
        priority: r.priority === 'NORMAL' ? 'MEDIUM' : 'HIGH',          // HubSpot ticket priorities: LOW | MEDIUM | HIGH
        title: (r.priority === 'URGENT' ? '🚨 URGENT complaint (phone)' : '🧾 Complaint (phone)') + ' ' + (p.market || ''),
        summary: [c.description || '(no description)', 'Order: ' + (r.order_ref || 'not found') + (r.delivery_date ? ' (' + r.delivery_date + ' ' + (r.delivery_window || '') + ')' : ''),
          r.delay_minutes !== null && r.delay_minutes !== undefined ? 'Delay: ' + r.delay_minutes + ' min' : '',
          r.voucher_code ? 'Voucher: ' + r.voucher_code + ' = ' + r.percent_off + '% = ' + Number(r.voucher_amount).toFixed(2) + ' ' + r.currency + ' (auto, policy)' : '',
          'Status: ' + r.status].filter(Boolean).join('\n') };
    }
  }
  else if (p.tool === 'place_order') {
    const r = rows[0] || {};
    const lines = J(r.lines);
    const free = J(r.windows).map(w => w.window);
    if (r.result === 'preview' && !r.delivery_window) res = { ok: true, status: 'choose_delivery_window', delivery_windows_free: free, dishes: lineText(lines), total: Number(r.total), currency: r.currency,
      next_step: 'Ask which delivery window suits (offer the free ones), then call place_order again with the same data and delivery_window.' };
    else if (r.result === 'preview') res = { ok: true, status: 'summary_not_placed_yet', dishes: lineText(lines), total: Number(r.total), currency: r.currency, city: r.city, delivery_date: r.delivery_date, delivery_window: r.delivery_window, address: p.address_text, phone: p.phone,
      next_step: (p.address_match === 'street_only' ? 'The house number was not found exactly; the postcode is for the street. ' : '')
        + 'Read this summary including the delivery window and the full address with postcode and ask for a clear yes. Only then call place_order again with the same data and confirmed=true.' };
    else if (r.result === 'placed' || r.result === 'duplicate') {
      res = { ok: true, status: 'order_placed', order_ref: r.order_ref, total: Number(r.total), currency: r.currency, delivery_date: r.delivery_date, delivery_window: r.delivery_window, next_step: 'Tell the customer the order number: the letter, then the number in pairs (B1042 = "B ten forty-two" / "B zehn zweiundvierzig" / "B dziesięć czterdzieści dwa").' };
      placed = r.result === 'placed';
      alert = '🆕 New voice order ' + r.order_ref + '\nCaller: ' + (p.caller || 'web call') + '\n' + lines.map(x => x.qty + ' x ' + x.name).join('\n') + '\nTotal: ' + Number(r.total).toFixed(2) + ' ' + (r.currency || 'PLN') + '\nDelivery: ' + r.delivery_date + ' ' + (r.delivery_window || '') + '\nAddress: ' + p.address_text + '\nPhone: ' + p.phone;
    }
    else if (r.result === 'window_required' || r.result === 'window_full') res = { ok: false, error: r.result, delivery_windows_free: free,
      hint: (r.result === 'window_full' ? 'This window was just fully booked. ' : 'No delivery window chosen yet. ') + 'Offer the free windows, then call place_order again with delivery_window (not yet confirmed: read the summary first).' };
    else if (r.result === 'day_full') res = { ok: false, error: 'day_full', hint: 'All delivery windows on this day are fully booked. Offer the next delivery date (check_delivery_date).' };
    else if (r.result === 'outside_area') res = { ok: false, error: 'outside_delivery_area', hint: 'This address is outside our delivery area. We deliver only in Berlin and Warsaw.' };
    else if (r.result === 'min_portions') res = { ok: false, error: 'minimum_3_portions_in_total', dishes: lineText(lines) };
    else res = { ok: false, error: 'invalid_dishes', hint: 'Use dish ids from get_menu.' };
  }
}
const result = JSON.stringify(res);
const response = { results: [{ toolCallId: p.toolCallId, result }].concat((p.otherIds || []).map(id => ({ toolCallId: id, result: 'Not processed: call one tool at a time.' }))) };
return [{ json: { tool: p.tool, toolCallId: p.toolCallId, callId: p.callId, result, placed, alert_text: alert, response,
  handover: (p.handover && res && res.ok) ? p.handover : null } }];