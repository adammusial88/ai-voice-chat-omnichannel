// FitFoodPrep KPI dashboard renderer. Input: one row from dbo.usp_kpi_dashboard. Output: { html }.
const row = $input.first().json;
const J = (v, d) => { try { return v ? (typeof v === 'string' ? JSON.parse(v) : v) : d; } catch (e) { return d; } };
const days = Number(row.days) || 30;
const t = J(row.tiles, {});
const weekly = J(row.weekly, []);
const daily = J(row.daily, []);
const dishes = J(row.dishes, []);
const channels = J(row.channels, []);
const funnel = J(row.funnel, []);
const kitchen = J(row.kitchen, []);
const deliveries = J(row.deliveries, []);
const ct = J(row.call_tiles, {});
const callIntents = J(row.call_intents, []);
const callAgents = J(row.call_agents, []);
const kt = J(row.complaint_tiles, {});

const ESC = { '&': '&amp;', '<': '&lt;', '>': '&gt;' };
ESC[String.fromCharCode(34)] = '&quot;';
ESC[String.fromCharCode(39)] = '&#39;';
const esc = s => Array.from(String(s === null || s === undefined ? '' : s)).map(c => ESC[c] || c).join('');
const nf0 = new Intl.NumberFormat('en-US', { maximumFractionDigits: 0 });
const nf2 = new Intl.NumberFormat('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 });
const pln = v => nf0.format(Math.round(Number(v) || 0)) + ' PLN';
const pln2 = v => nf2.format(Number(v) || 0) + ' PLN';
const pct = v => (Math.round(v * 10) / 10) + '%';
const MON = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const WD = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
const dLabel = iso => { const p = String(iso).split('-').map(Number); return p[2] + ' ' + MON[p[1] - 1]; };
const dLong = iso => WD[new Date(iso + 'T12:00:00Z').getUTCDay()] + ' ' + dLabel(iso);

// ---------- figures ----------
const delta = (cur, prev) => {
  if (!prev) return `<div class='delta muted'>No data for the previous ${days} days</div>`;
  const ch = (cur - prev) / prev * 100;
  const up = ch >= 0;
  return `<div class='delta ${up ? 'up' : 'down'}'><span aria-hidden='true'>${up ? '&#9650;' : '&#9660;'}</span> ${up ? 'Up' : 'Down'} ${Math.abs(Math.round(ch))}% vs previous ${days} days</div>`;
};
const tile = (label, value, sub) => `<div class='tile'><div class='tile-label'>${label}</div><div class='tile-value'>${value}</div>${sub ? `<div class='tile-sub'>${sub}</div>` : ''}</div>`;
const orders = Number(t.orders) || 0;
const revenue = Number(t.revenue) || 0;                 // PLN; EUR orders converted at the reporting rate (sql/14)
const byCur = Array.isArray(t.revenue_by_currency) ? t.revenue_by_currency : J(t.revenue_by_currency, []);
const aov = orders ? revenue / orders : 0;
const conv = t.customers ? t.customers_ordered / t.customers * 100 : 0;
const hand = t.conversations ? t.conversations_handed / t.conversations * 100 : 0;

// ---------- chart helpers (thin marks, 4px rounded data-end, hairline grid, hover + focus tooltips) ----------
const niceMax = v => { if (v <= 0) return 1; const p = Math.pow(10, Math.floor(Math.log10(v))); const f = v / p; return (f <= 1 ? 1 : f <= 2 ? 2 : f <= 5 ? 5 : 10) * p; };
const fmtTick = v => v >= 10000 ? nf0.format(v / 1000) + 'K' : nf0.format(v);
const topRounded = (x, y, w, h, r) => { r = Math.min(r, h, w / 2); return `M${x},${y + h}V${y + r}Q${x},${y} ${x + r},${y}H${x + w - r}Q${x + w},${y} ${x + w},${y + r}V${y + h}Z`; };
const rightRounded = (x, y, w, h, r) => { r = Math.min(r, w, h / 2); return `M${x},${y}H${x + w - r}Q${x + w},${y} ${x + w},${y + r}V${y + h - r}Q${x + w},${y + h} ${x + w - r},${y + h}H${x}Z`; };

const colChart = (points, labelEvery, title) => {
  const W = 520, H = 210, L = 34, R = 8, T = 22, B = 28;
  const pw = W - L - R, ph = H - T - B;
  const max = niceMax(Math.max(0, ...points.map(p => p.value)));
  const band = pw / Math.max(1, points.length);
  const bw = Math.min(24, band * 0.7);
  const y = v => T + ph - (v / max) * ph;
  const n = points.length;
  const ticks = Number.isInteger(max / 2) ? [0, max / 2, max] : [0, max];
  let s = `<svg viewBox='0 0 ${W} ${H}' class='chart' role='img' aria-label='${esc(title)}'>`;
  for (const tv of ticks) {
    s += `<line x1='${L}' x2='${W - R}' y1='${y(tv)}' y2='${y(tv)}' class='${tv === 0 ? 'axis' : 'grid'}'/>`;
    s += `<text x='${L - 6}' y='${y(tv) + 4}' class='tick' text-anchor='end'>${fmtTick(tv)}</text>`;
  }
  points.forEach((p, i) => {
    const cx = L + band * i + band / 2;
    if (p.value > 0) s += `<path d='${topRounded(cx - bw / 2, y(p.value), bw, T + ph - y(p.value), 4)}' class='bar'/>`;
    if ((n - 1 - i) % labelEvery === 0) s += `<text x='${cx}' y='${H - 8}' class='tick' text-anchor='middle'>${esc(p.label)}</text>`;
  });
  const last = points[n - 1];
  if (last && last.value > 0) s += `<text x='${L + band * (n - 1) + band / 2}' y='${y(last.value) - 6}' class='val' text-anchor='middle'>${nf0.format(last.value)}</text>`;
  points.forEach((p, i) => { s += `<rect x='${L + band * i}' y='${T}' width='${band}' height='${ph}' class='hit' tabindex='0' data-tip='${esc(p.tip)}'/>`; });
  return s + '</svg>';
};

const hBar = (rows, title) => {
  const W = 520, LW = 160, RW = 60, RH = 34, T = 4;
  const H = T * 2 + rows.length * RH;
  const max = Math.max(1, ...rows.map(r => r.value));
  const pw = W - LW - RW;
  let s = `<svg viewBox='0 0 ${W} ${H}' class='chart' role='img' aria-label='${esc(title)}'>`;
  s += `<line x1='${LW}' x2='${LW}' y1='${T}' y2='${H - T}' class='axis'/>`;
  rows.forEach((r, i) => {
    const yy = T + i * RH, bh = 20, by = yy + (RH - bh) / 2;
    const w = r.value / max * pw;
    s += `<text x='${LW - 10}' y='${yy + RH / 2 + 4}' class='lbl' text-anchor='end'>${esc(r.label)}</text>`;
    if (w > 0) s += `<path d='${rightRounded(LW, by, w, bh, 4)}' class='bar'/>`;
    s += `<text x='${LW + w + 8}' y='${yy + RH / 2 + 4}' class='val'>${esc(r.valueLabel)}</text>`;
  });
  rows.forEach((r, i) => { s += `<rect x='0' y='${T + i * RH}' width='${W}' height='${RH}' class='hit' tabindex='0' data-tip='${esc(r.tip)}'/>`; });
  return s + '</svg>';
};

const table = (head, rows, numFrom) => `<table><thead><tr>${head.map((h, i) => `<th class='${i >= numFrom ? 'num' : ''}'>${h}</th>`).join('')}</tr></thead><tbody>${rows.map(r => `<tr>${r.map((c, i) => `<td class='${i >= numFrom ? 'num' : ''}'>${c}</td>`).join('')}</tr>`).join('')}</tbody></table>`;
const tableView = (head, rows, numFrom) => `<details><summary>Show table</summary>${table(head, rows, numFrom)}</details>`;
const card = (title, sub, body) => `<section class='card'><h2>${title}</h2>${sub ? `<p class='sub'>${sub}</p>` : ''}${body}</section>`;
const empty = msg => `<p class='empty'>${msg}</p>`;

// ---------- sections ----------
const periodNav = [7, 30, 90].map(d => `<a href='?days=${d}' class='${d === days ? 'on' : ''}'${d === days ? ` aria-current='page'` : ''}>${d} days</a>`).join('');

const hero = `<section class='card hero'>
  <div class='tile-label'>Revenue, last ${days} days</div>
  <div class='hero-value'>${pln(revenue)}</div>
  ${delta(revenue, Number(t.revenue_prev) || 0)}
  ${byCur.some(c => c.currency !== 'PLN') ? `<div class='tile-sub'>${byCur.map(c => c.currency === 'PLN'
      ? `${pln(c.total)} from Warsaw`
      : `${nf2.format(Number(c.total) || 0)} ${esc(c.currency)} from Berlin (at ${nf2.format(Number(c.fx) || 0)} PLN/${esc(c.currency)})`).join(' &middot; ')}</div>` : ''}
</section>`;

const tiles = `<div class='tiles'>
  ${tile('Orders', nf0.format(orders), delta(orders, Number(t.orders_prev) || 0))}
  ${tile('Average order value', pln2(aov), '')}
  ${tile('Portions sold', nf0.format(Number(t.portions) || 0), '')}
  ${tile('Conversion', pct(conv), `${nf0.format(t.customers_ordered || 0)} of ${nf0.format(t.customers || 0)} customers who wrote`)}
  ${tile('Handover rate', pct(hand), `${nf0.format(t.conversations_handed || 0)} of ${nf0.format(t.conversations || 0)} conversations`)}
  ${tile('Orders in progress', nf0.format(Number(t.open_drafts) || 0), 'open drafts now')}
</div>`;

const byDate = {};
for (const k of kitchen) (byDate[k.delivery_date] = byDate[k.delivery_date] || []).push(k);
const kitchenBody = deliveries.length ? deliveries.map(d => {
  const rows = byDate[d.delivery_date] || [];
  const prep = rows.length && rows[0].prepare_on ? dLong(rows[0].prepare_on) : '-';
  const total = rows.reduce((s, r) => s + Number(r.portions), 0);
  const win = J(d.windows, []);
  return `<div class='delivery'><h3>${dLong(d.delivery_date)}</h3>
    <p class='sub'>Prepare on <strong>${prep}</strong> &middot; ${nf0.format(d.orders)} orders &middot; ${pln(d.revenue)}</p>
    ${win.length ? `<p class='sub'>Stops booked: ${win.map(w => `${esc(w.city)} ${esc(String(w.window).replace(':00', '').replace(':00', ''))} <strong>${nf0.format(w.booked)}/${nf0.format(w.capacity)}</strong>`).join(' &middot; ')}</p>` : ''}
    ${table(['Dish', 'Portions'], rows.map(r => [esc(r.dish), nf0.format(r.portions)]).concat([['<strong>Total</strong>', `<strong>${nf0.format(total)}</strong>`]]), 1)}</div>`;
}).join('') : empty('No upcoming deliveries yet.');

const weeklyPts = weekly.map(w => ({ label: dLabel(w.week), value: Number(w.orders), tip: `Week of ${dLabel(w.week)} · ${nf0.format(w.orders)} orders · ${pln(w.revenue)}` }));
const weeklyCard = card('Orders per week', 'Last 12 weeks, weeks start on Monday',
  colChart(weeklyPts, 2, 'Orders per week') + tableView(['Week of', 'Orders', 'Revenue'], weekly.map(w => [dLabel(w.week), nf0.format(w.orders), pln(w.revenue)]), 1));

const dailyPts = daily.map(d => ({ label: dLabel(d.day), value: Number(d.messages), tip: `${dLong(d.day)} · ${nf0.format(d.messages)} customer messages` }));
const dailyCard = card('Customer messages per day', `Incoming messages on all channels, last ${days} days`,
  colChart(dailyPts, days === 7 ? 1 : days === 30 ? 5 : 15, 'Customer messages per day') + tableView(['Day', 'Messages'], daily.map(d => [dLong(d.day), nf0.format(d.messages)]), 1));

const dishCard = card('Top dishes', `Portions sold, last ${days} days`,
  dishes.length ? hBar(dishes.map(d => ({ label: d.dish, value: Number(d.portions), valueLabel: nf0.format(d.portions), tip: `${d.dish} · ${nf0.format(d.portions)} portions · ${pln(d.revenue)}` })), 'Top dishes by portions')
    + tableView(['Dish', 'Portions', 'Revenue'], dishes.map(d => [esc(d.dish), nf0.format(d.portions), pln(d.revenue)]), 1)
  : empty('No orders in this period.'));

const CH = { telegram: 'Telegram', web: 'Web', voice: 'Voice', email: 'Email' };
const channelCard = card('Channels', `Last ${days} days`,
  table(['Channel', 'Customers who wrote', 'Handed to a colleague', 'Orders', 'Revenue'], channels.map(c => [CH[c.channel] || esc(c.channel), nf0.format(c.customers), nf0.format(c.handovers || 0), nf0.format(c.orders), pln(c.revenue)]), 1));

const STEP = { basket: 'Choosing dishes', delivery_date: 'Delivery date', address: 'Address', address_confirm: 'Address check', final_confirm: 'Final confirmation' };
const funnelTotal = funnel.reduce((s, f) => s + Number(f.drafts), 0);
const funnelCard = card('Orders in progress by step', 'Where open conversations are right now',
  funnelTotal ? hBar(funnel.map(f => ({ label: STEP[f.step] || f.step, value: Number(f.drafts), valueLabel: nf0.format(f.drafts), tip: `${STEP[f.step] || f.step} · ${nf0.format(f.drafts)} open drafts` })), 'Open drafts by step')
    + tableView(['Step', 'Open drafts'], funnel.map(f => [STEP[f.step] || esc(f.step), nf0.format(f.drafts)]), 1)
  : empty('No orders in progress right now.'));

// Phone assistant (Vapi calls, dbo.calls). Rates are over engaged calls (the caller said something).
const INTENT = { order: 'Order', order_status: 'Order status', menu_question: 'Menu and allergens', complaint: 'Complaint', handover: 'Passed to a person', other: 'Other' };
const ROLE = { Lena: 'Orders, Berlin (DE)', Alexander: 'Service, Berlin (DE)', Ola: 'Orders, Warsaw (PL)', Jan: 'Service, Warsaw (PL)', unknown: 'Not recorded' };
const callsN = Number(ct.calls) || 0;
const engaged = Number(ct.engaged) || 0;
const usd = v => '$' + nf2.format(Number(v) || 0);
const mmss = s => { s = Math.round(Number(s) || 0); return Math.floor(s / 60) + ':' + String(s % 60).padStart(2, '0') + ' min'; };
const callCard = card('Phone assistant', `Calls to the voice bot (Vapi), last ${days} days`,
  callsN ? `<div class='tiles'>
    ${tile('Calls', nf0.format(callsN), `${nf0.format(ct.abandoned || 0)} ended before the caller spoke`)}
    ${tile('Containment rate', pct(engaged ? ct.contained / engaged * 100 : 0), `${nf0.format(ct.contained || 0)} of ${nf0.format(engaged)} solved without a person`)}
    ${tile('Handover rate', pct(engaged ? ct.handed / engaged * 100 : 0), `${nf0.format(ct.handed || 0)} of ${nf0.format(engaged)} passed to a colleague`)}
    ${tile('Average call', mmss(ct.avg_duration_sec), 'engaged calls')}
    ${tile('Cost per call', usd(ct.cost_usd / callsN), `${usd(ct.cost_usd)} in total (Vapi)`)}
    ${tile('Orders by phone', nf0.format(ct.orders || 0), Number(ct.tool_errors) === 1 ? '1 system error in tools' : `${nf0.format(ct.tool_errors || 0)} system errors in tools`)}
  </div>`
    + hBar(callIntents.map(i => ({ label: INTENT[i.intent] || i.intent, value: Number(i.calls), valueLabel: nf0.format(i.calls), tip: `${INTENT[i.intent] || i.intent} · ${nf0.format(i.calls)} calls · ${nf0.format(i.contained)} solved by the bot · ${nf0.format(i.orders)} orders` })), 'Engaged calls by intent')
    + tableView(['Intent', 'Calls', 'Solved by the bot', 'Orders'], callIntents.map(i => [INTENT[i.intent] || esc(i.intent), nf0.format(i.calls), nf0.format(i.contained), nf0.format(i.orders)]), 1)
  : empty('No calls in this period.'));

// Per phone agent (IVR: language -> 1 orders / 2 service). Rates over engaged calls.
const rate = (a, b) => b ? pct(a / b * 100) : '-';
const agentCard = card('Phone agents', `Per AI agent, last ${days} days. Containment = solved without a person`,
  callAgents.length ? table(['Agent', 'Role', 'Calls', 'Containment', 'Handover', 'Orders', 'Complaints', 'Average call', 'Cost'],
    callAgents.map(a => [`<strong>${esc(a.agent)}</strong>`, esc(ROLE[a.agent] || ''), nf0.format(a.calls), rate(a.contained, a.engaged), rate(a.handed, a.engaged),
      nf0.format(a.orders), nf0.format(a.complaints), mmss(a.avg_duration_sec), usd(a.cost_usd)]), 2)
    + (Number(kt.complaints) ? `<div class='tiles' style='margin-top:12px'>
      ${tile('Complaints', nf0.format(kt.complaints), `${nf0.format(kt.urgent || 0)} urgent (health)`)}
      ${tile('Settled automatically', rate(kt.auto_resolved, kt.complaints), `${nf0.format(kt.auto_resolved || 0)} late deliveries, voucher by policy`)}
      ${tile('Vouchers issued', pln2(kt.vouchers_pln), 'value, EUR at the reporting rate')}
    </div>` : `<p class='sub' style='margin-top:10px'>No complaints in this period.</p>`)
  : empty('No calls in this period.'));

const css = `
.viz-root{color-scheme:light;--page:#f9f9f9;--surface-1:#ffffff;--text-primary:#191919;--text-secondary:#666666;--series-1:#257de0;--grid:#e7e7e7;--axis:#c2c2c2;--border:rgba(11,11,11,0.10);--up:#006c10;--down:#dc3c3d;--hover:rgba(11,11,11,0.04)}
@media (prefers-color-scheme: dark){:root:where(:not([data-theme='light'])) .viz-root{color-scheme:dark;--page:#0b0b0b;--surface-1:#191919;--text-primary:#efefef;--text-secondary:#9c9c9c;--series-1:#338ced;--grid:#303030;--axis:#474747;--border:rgba(255,255,255,0.10);--up:#53c556;--down:#eb6263;--hover:rgba(255,255,255,0.06)}}
:root[data-theme='dark'] .viz-root{color-scheme:dark;--page:#0b0b0b;--surface-1:#191919;--text-primary:#efefef;--text-secondary:#9c9c9c;--series-1:#338ced;--grid:#303030;--axis:#474747;--border:rgba(255,255,255,0.10);--up:#53c556;--down:#eb6263;--hover:rgba(255,255,255,0.06)}
*{box-sizing:border-box}
body{margin:0}
.viz-root{min-height:100vh;background:var(--page);color:var(--text-primary);font-family:system-ui,-apple-system,'Segoe UI',sans-serif;font-size:14px;line-height:1.45}
.wrap{max-width:1120px;margin:0 auto;padding:24px 20px 48px}
header{display:flex;flex-wrap:wrap;align-items:center;justify-content:space-between;gap:12px;margin-bottom:16px}
h1{font-size:20px;font-weight:600;margin:0}
h2{font-size:15px;font-weight:600;margin:0 0 2px}
h3{font-size:14px;font-weight:600;margin:0}
.updated{color:var(--text-secondary);font-size:12px;margin-top:2px}
.seg{display:flex;gap:4px;padding:3px;border:1px solid var(--border);border-radius:10px;background:var(--page)}
.seg a{padding:5px 12px;border-radius:8px;color:var(--text-secondary);text-decoration:none;font-size:13px}
.seg a:hover{background:var(--hover)}
.seg a.on{background:var(--surface-1);color:var(--text-primary);font-weight:600;box-shadow:0 0 0 1px var(--border)}
.card{background:var(--surface-1);border:1px solid var(--border);border-radius:12px;padding:18px 20px}
.top{display:grid;grid-template-columns:minmax(260px,1fr) 2fr;gap:16px;margin-bottom:16px}
.hero-value{font-size:52px;font-weight:600;line-height:1.1;margin:6px 0 8px}
.tiles{display:grid;grid-template-columns:repeat(3,1fr);gap:12px}
.tile{background:var(--surface-1);border:1px solid var(--border);border-radius:12px;padding:14px 16px}
.tile-label{color:var(--text-secondary);font-size:13px}
.tile-value{font-size:24px;font-weight:600;margin-top:4px}
.tile-sub,.sub{color:var(--text-secondary);font-size:12px;margin:2px 0 0}
.delta{font-size:12px;margin-top:4px}.delta.up{color:var(--up)}.delta.down{color:var(--down)}.delta.muted{color:var(--text-secondary)}
.grid2{display:grid;grid-template-columns:repeat(auto-fit,minmax(440px,1fr));gap:16px;margin-top:16px}
.chart{width:100%;height:auto;display:block;margin-top:12px}
.chart .bar{fill:var(--series-1)}
.chart .grid{stroke:var(--grid);stroke-width:1}
.chart .axis{stroke:var(--axis);stroke-width:1}
.chart .tick{fill:var(--text-secondary);font-size:12px;font-variant-numeric:tabular-nums}
.chart .lbl{fill:var(--text-primary);font-size:13.5px}
.chart .val{fill:var(--text-primary);font-size:13px;font-weight:600}
.chart .hit{fill:transparent;outline:none;cursor:default}
.chart .hit:hover,.chart .hit:focus-visible{fill:var(--hover)}
.chart .hit:focus-visible{stroke:var(--text-secondary);stroke-width:1}
table{width:100%;border-collapse:collapse;margin-top:10px;font-size:13px}
th,td{text-align:left;padding:6px 8px;border-bottom:1px solid var(--grid)}
th{color:var(--text-secondary);font-weight:500}
.num{text-align:right;font-variant-numeric:tabular-nums}
details{margin-top:8px}summary{cursor:pointer;color:var(--text-secondary);font-size:12px}
.empty{color:var(--text-secondary);margin:14px 0 4px}
.delivery{margin-top:16px}
.delivery+.delivery{margin-top:18px;padding-top:14px;border-top:1px solid var(--grid)}
.kitchen{margin-top:16px}
.card .tiles{margin-top:12px;grid-template-columns:repeat(auto-fit,minmax(140px,1fr))}
.card .tile{padding:10px 12px}.card .tile-value{font-size:20px}
footer{color:var(--text-secondary);font-size:12px;margin-top:20px}
#tip{position:fixed;z-index:10;pointer-events:none;display:none;max-width:280px;background:var(--surface-1);color:var(--text-primary);border:1px solid var(--border);border-radius:8px;padding:6px 10px;font-size:12px;box-shadow:0 4px 14px rgba(0,0,0,0.14)}
@media (max-width:820px){.top{grid-template-columns:1fr}.tiles{grid-template-columns:repeat(2,1fr)}.grid2{grid-template-columns:1fr}}
`;

const script = `
var tip = document.getElementById('tip');
function show(e, el) {
  tip.textContent = el.getAttribute('data-tip');
  tip.style.display = 'block';
  var r = el.getBoundingClientRect();
  var x = e ? e.clientX : r.left + r.width / 2;
  var y = e ? e.clientY : r.top;
  tip.style.left = Math.max(8, Math.min(x + 14, window.innerWidth - tip.offsetWidth - 8)) + 'px';
  tip.style.top = Math.max(8, y - tip.offsetHeight - 10) + 'px';
}
function hide() { tip.style.display = 'none'; }
document.querySelectorAll('[data-tip]').forEach(function (el) {
  el.addEventListener('mousemove', function (e) { show(e, el); });
  el.addEventListener('focus', function () { show(null, el); });
  el.addEventListener('mouseleave', hide);
  el.addEventListener('blur', hide);
});
`;

const html = `<!DOCTYPE html>
<html lang='en'><head><meta charset='utf-8'><meta name='viewport' content='width=device-width, initial-scale=1'>
<meta name='robots' content='noindex'><title>FitFoodPrep KPI dashboard</title><style>${css}</style></head>
<body><div class='viz-root'><div class='wrap'>
<header><div><h1>FitFoodPrep KPI dashboard</h1><div class='updated'>Updated ${esc(row.generated_at)} (Warsaw time) &middot; refreshes on every page load</div></div>
<nav class='seg' aria-label='Period'>${periodNav}</nav></header>
<div class='top'>${hero}${tiles}</div>
${card('Kitchen plan: upcoming deliveries', 'Confirmed orders by delivery day. The kitchen prepares them the day before.', kitchenBody).replace(`class='card'`, `class='card kitchen'`)}
<div class='grid2'>${weeklyCard}${dishCard}${dailyCard}${funnelCard}</div>
<div class='grid2'>${callCard}${channelCard}</div>
<div style='margin-top:16px'>${agentCard}</div>
<footer>Conversion = customers who placed an order &divide; customers who wrote, per channel and sender. Handover rate = conversations where the bot asked a colleague to take over &divide; conversations the bot answered. Phone: containment = engaged calls solved without a person &divide; engaged calls (the caller said something); intent comes from the tools the bot used. Revenue counts confirmed orders, in PLN; Berlin orders (EUR) are converted at a fixed reporting rate. Dates in Europe/Warsaw.</footer>
</div><div id='tip' role='tooltip'></div></div>
<script>${script}</script></body></html>`;

return [{ json: { html } }];
