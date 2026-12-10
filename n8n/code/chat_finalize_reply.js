// Node "Finalize reply" (omni-channel workflow). Deploy: node n8n/deploy-code-node.js.
// Phase 2 order state machine. The model only extracts fields; this code decides the step,
// validates basket, delivery slot and address, writes the reply suffix and builds the SQL.
// Delivery areas (Berlin EUR / Warsaw PLN) come from dbo.delivery_areas (sql/13) via "Load draft": same data as voice.
const MIN_ITEMS = 3;
const TZ = 'Europe/Warsaw';
// Delivery windows (17-19 / 19-21 / 21-23, capacity per area) come from dbo.delivery_windows via "Load draft" (sql/17, sql/21).
const src = $('Prepare address lookup').first().json;   // agent output (input may be the OpenStreetMap result)
const ext = src.extracted || {};
const ctx = $('Draft context').first().json;
const hasDraft = !!ctx.draft;
const draft = ctx.draft || {};
const byId = new Map($('Load Menu').all().map(i => [Number(i.json.id), i.json]));
const lang = ['pl', 'en', 'de'].includes(src.language) ? src.language : 'en';
const now = DateTime.now().setZone(TZ);

// ---------- basket ----------
const normBasket = arr => {
  const m = new Map();
  let valid = true;
  for (const it of (Array.isArray(arr) ? arr : [])) {
    const id = Number(it && it.id), qty = Number(it && it.qty);
    if (!byId.has(id) || !Number.isInteger(qty) || qty < 1 || qty > 50) { valid = false; continue; }
    m.set(id, (m.get(id) || 0) + qty);
  }
  const items = [...m.entries()].map(([id, qty]) => ({ id, qty })).sort((a, b) => a.id - b.id);
  return { items, valid };
};
let draftItems = [];
try { draftItems = JSON.parse(draft.items_json || '[]'); } catch (e) { draftItems = []; }
let fromAgent = normBasket(ext.items);
const fromDraft = normBasket(draftItems);
const bkey = b => b.items.map(i => i.id + 'x' + i.qty).join(',');
// Chat memory still holds the basket of an order placed in the last 12 h: ignore it if the model repeats it.
const lastOrder = ctx.last_order || null;
if (!hasDraft && lastOrder && fromAgent.items.length) {
  let lastItems = [];
  try { lastItems = JSON.parse(lastOrder.items || '[]'); } catch (e) { lastItems = []; }
  if (bkey(fromAgent) === bkey(normBasket(lastItems))) fromAgent = { items: [], valid: true };
}
const basket = fromAgent.items.length ? fromAgent : fromDraft;
const basketChanged = fromAgent.items.length > 0 && bkey(fromAgent) !== bkey(fromDraft);
const count = basket.items.reduce((s, i) => s + i.qty, 0);   // prices come after the address (currency depends on the city)

// ---------- delivery slot: Tue/Fri 17:00-21:00; order deadline = midnight two days before (Tue -> Sun 24:00, Fri -> Wed 24:00) ----------
const slotError = iso => {
  const d = DateTime.fromISO(String(iso || '').slice(0, 10), { zone: TZ });
  if (!d.isValid) return 'format';
  if (d.weekday !== 2 && d.weekday !== 5) return 'weekday';
  const start = d.set({ hour: 17, minute: 0, second: 0, millisecond: 0 });
  if (now >= d.startOf('day').minus({ days: 1 })) return 'too_soon';
  if (start > now.plus({ days: 90 })) return 'too_far';
  return null;
};
let deliveryDate = draft.delivery_date || null;
let dateError = null;
let dateChanged = false;
// A date counts only while we ask for it, or if the message names a day/number (the model sometimes repeats old dates from memory).
const DAY_WORDS = /\d|mon|tue|wed|thu|fri|sat|sun|tomorrow|week|poniedz|wtor|srod|środ|czwart|piat|piąt|sobot|niedziel|jutr|tydzie|montag|dienstag|mittwoch|donnerstag|freitag|samstag|sonntag|morgen|woche/i;
const dateMentioned = (hasDraft && draft.step === 'delivery_date') || DAY_WORDS.test(String(src.text || ''));
if (ext.delivery_date && dateMentioned) {
  const iso = String(ext.delivery_date).slice(0, 10);
  dateError = slotError(iso);
  if (dateError) { deliveryDate = null; dateChanged = true; }
  else { dateChanged = iso !== deliveryDate; deliveryDate = iso; }
}
if (deliveryDate && slotError(deliveryDate)) { dateError = dateError || 'expired'; deliveryDate = null; dateChanged = true; }
const prepareOn = deliveryDate ? DateTime.fromISO(deliveryDate, { zone: TZ }).minus({ days: 1 }).toISODate() : null;
const fmtDate = iso => DateTime.fromISO(iso, { zone: TZ }).setLocale(lang).toFormat(lang === 'de' ? 'cccc, d. MMMM yyyy' : 'cccc, d MMMM yyyy');

// ---------- address (Berlin or Warsaw; areas from dbo.delivery_areas) ----------
const MAX = { street: 120, building: 20, apartment: 20, postcode: 10, city: 80, phone: 30 };
const FIELDS = Object.keys(MAX);
// Address fields count only if they really appear in THIS message (the model sometimes refills them from memory).
const plain = s => String(s || '').toLowerCase().replace(/ł/g, 'l').normalize('NFD').replace(/[̀-ͯ]/g, '').replace(/\s+/g, ' ').trim();
let AREAS = [];
try { AREAS = JSON.parse($('Load draft').first().json.areas_json || '[]'); } catch (e) { AREAS = []; }
if (!AREAS.length) AREAS = [{ code: 'WAW', city: 'Warszawa', aliases: 'warszawa,warsaw,warschau,varsovie,varsovia', postcode_format: 'NN-NNN', postcode_min: 0, postcode_max: 4999, currency: 'PLN' }];
const aliasesOf = a => String(a.aliases || '').split(',').map(plain).filter(Boolean);
// Polish declension: "we Warszawie", "z Warszawy", "w Berlinie" must count as the city. Only these endings, so a street
// such as "Warszawska" is not taken for the city.
const CITY_ENDINGS = ['', 'a', 'e', 'y', 'ie', 'u', 'em', 'owi'];
const cityForms = al => { const base = al.endsWith('a') ? al.slice(0, -1) : al; return new Set(CITY_ENDINGS.map(e => base + e).concat(al)); };
const wordsOf = s => plain(s).split(/[^a-z]+/).filter(Boolean);
const mentionsAlias = (s, a) => { const ws = wordsOf(s); return aliasesOf(a).some(al => plain(s).includes(al) || ws.some(w => cityForms(al).has(w))); };
const areaByCity = c => AREAS.find(a => aliasesOf(a).includes(plain(c))) || AREAS.find(a => mentionsAlias(c, a)) || null;
// Postcode format depends on the city: Berlin 10115 (5 digits), Warsaw 00-950. Guess the city from this message or the draft.
const guessArea = (ext.city && areaByCity(String(ext.city))) || (draft.city && areaByCity(draft.city)) || null;
const fmtPostcode = v => {
  const d = v.replace(/\D/g, '');
  if (d.length !== 5) return v;
  const five = guessArea ? guessArea.postcode_format === 'NNNNN' : /^1[0-4]/.test(d);
  return five ? d : d.slice(0, 2) + '-' + d.slice(2);
};
const msgPlain = plain(src.text);
const msgDigits = String(src.text || '').replace(/\D/g, '');
const inMsg = (f, v) => {
  if (f === 'phone' || f === 'postcode') { const dg = v.replace(/\D/g, ''); return dg.length > 0 && msgDigits.includes(dg); }
  if (f === 'city' && areaByCity(v)) return mentionsAlias(src.text, areaByCity(v));
  const p = plain(v).replace(/^(ul|al|ulica|aleja|os|pl)\.?\s+/, '');
  return p.length > 0 && msgPlain.includes(p);
};
const addr = {};
const given = {};
let addressChanged = false;
for (const f of FIELDS) {
  let v = ext[f] === null || ext[f] === undefined ? '' : String(ext[f]).trim();
  if (f === 'postcode' && v) v = fmtPostcode(v);
  v = v.slice(0, MAX[f]);
  if (v && !inMsg(f, v)) v = '';
  if (f === 'city' && v && areaByCity(v)) v = areaByCity(v).city;   // "Warsaw" / "Warschau" -> "Warszawa"
  const old = draft[f] || null;
  if (v) given[f] = true;
  if (v && v !== old) { addr[f] = v; addressChanged = true; } else { addr[f] = old; }
}
// A new street means a new address: drop the old building / apartment / postcode unless given again.
if (given.street && addr.street !== (draft.street || null)) { for (const f of ['building', 'apartment', 'postcode']) if (!given[f]) addr[f] = null; }
else if (given.building && addr.building !== (draft.building || null) && !given.apartment) addr.apartment = null;
const area = addr.city ? areaByCity(addr.city) : null;

// ---------- OpenStreetMap lookup ("Prepare address lookup" -> "Look up address (chat)"), same rules as the voice bot ----------
// The customer is not asked for a postcode: the lookup fills it in (and the official street spelling); the customer
// confirms the full address in the address check. Only if the lookup is impossible or ambiguous do we ask for it.
let geoProblem = null, geoOptions = '';
if ($('Look up address (chat)').isExecuted && area && Object.keys(given).length) {
  const raw = $('Look up address (chat)').all().map(i => i.json || {});
  const failed = raw.some(h => h.error);
  const hits = raw.filter(h => h.address && h.address.postcode);
  const norm = v => String(v || '').toLowerCase().replace(/\s+/g, '');
  const district = h => h.address.suburb || h.address.city_district || h.address.quarter || h.address.borough || '';
  let pool = hits.filter(h => norm(h.address.house_number) === norm(addr.building));
  if (!pool.length) pool = hits.filter(h => h.address.road);
  // A postcode typed in this message picks the district (OpenStreetMap treats it only as a hint).
  const dg = v => String(v || '').replace(/\D/g, '');
  if (given.postcode && addr.postcode) { const picked = pool.filter(h => dg(h.address.postcode) === dg(addr.postcode)); if (picked.length) pool = picked; }
  const opts = [...new Map(pool.map(h => [district(h) || h.address.postcode, { d: district(h), p: h.address.postcode }])).values()];
  if (opts.length > 1) {
    geoProblem = 'address_ambiguous'; addr.postcode = null;
    geoOptions = opts.slice(0, 6).map(o => (o.d ? o.d + ' ' : '') + o.p).join(', ');
  } else if (pool.length) {
    const road = String(pool[0].address.road || addr.street).slice(0, MAX.street);
    const d = String(pool[0].address.postcode).replace(/\D/g, '');
    const pc = area.postcode_format === 'NNNNN' ? d : d.slice(0, 2) + '-' + d.slice(2);
    if (road !== addr.street || pc !== addr.postcode) addressChanged = true;
    addr.street = road; addr.postcode = pc;
  } else if (!failed) {
    geoProblem = 'address_not_found'; addr.postcode = null;   // ask to check street / number (and a typed postcode)
  }                                                           // failed = service down: a typed postcode is accepted
}

const problems = [];
if (!addr.street) problems.push('street');
if (!addr.building) problems.push('building');
else if (!/\d/.test(addr.building)) problems.push('building_format');
if (!addr.city) problems.push('city');
else if (!area) problems.push('city_area');
if (geoProblem) problems.push(geoProblem);
// The postcode comes from the lookup; we only ask for it when street, number and city are fine but none was found.
else if (!addr.postcode && addr.street && addr.building && area) problems.push('postcode_needed');
if (addr.postcode) {
  const fmtOk = area ? (area.postcode_format === 'NNNNN' ? /^\d{5}$/.test(addr.postcode) : /^\d{2}-\d{3}$/.test(addr.postcode)) : /^\d{2}-?\d{3}$/.test(addr.postcode);
  const pdn = Number(addr.postcode.replace(/\D/g, ''));
  if (!fmtOk) problems.push('postcode_format');
  else if (area && (pdn < Number(area.postcode_min) || pdn > Number(area.postcode_max))) problems.push('postcode_area');
}
const phoneDigits = String(addr.phone || '').replace(/\D/g, '');
if (!addr.phone) problems.push('phone');
else if (phoneDigits.length < 9 || phoneDigits.length > 15) problems.push('phone_format');
const addressValid = problems.length === 0;
// ---------- delivery window (after the address check: the city decides which windows and stops apply) ----------
// The customer picks a window that still has a free stop. The window is read from the message by code ("19", "19-21",
// "od 19", "ab 21 Uhr"): a number that is the start hour of one of the area's windows. Final check on save (app lock).
let WINS = [], BOOKED = [];
try { WINS = JSON.parse($('Load draft').first().json.windows_json || '[]'); } catch (e) { WINS = []; }
try { BOOKED = JSON.parse($('Load draft').first().json.booked_json || '[]'); } catch (e) { BOOKED = []; }
const startH = w => parseInt(String(w).slice(0, 2), 10);
const areaWins = area ? WINS.filter(w => w.area_code === area.code) : [];
const freeWins = (area && deliveryDate) ? areaWins.filter(w => {
  const booked = BOOKED.filter(b => b.d === deliveryDate && b.w === w.window_code && areaByCity(b.city) && areaByCity(b.city).code === area.code).reduce((s, b) => s + Number(b.n), 0);
  return booked < Number(w.capacity);
}).map(w => w.window_code) : [];
const cityChanged = !!(addr.city && draft.city && addr.city !== draft.city);
let win = (dateChanged || cityChanged) ? null : (draft.delivery_window || null);
let winError = null, windowChanged = false;
// 12-hour times ("7 pm", "7:00 p.m.") become 24-hour ones ("19") so the window rules below see them.
const msgText = String(src.text || '').replace(/\b(1[0-2]|[1-9])(?::00)?\s*(?:pm|p\.\s?m\.?)(?![a-z])/gi, (m, h) => (Number(h) === 12 ? 12 : Number(h) + 12) + ':00');
const rangeInMsg = /\b(1[0-9]|2[0-3])(?::00)?\s*(?:-|–|—|do|to|bis)\s*(1[0-9]|2[0-3])\b/i.test(msgText);
// A clear time given before the window step ("piątek o 17", "um 19 Uhr", "17:00") is remembered, so the customer is
// not asked for the window again. Without a city yet it is kept unchecked; the free-stop check below runs once the city is known.
const timeInMsg = /\b(?:o|od|na|godz\.?|godzin[aeiy]?|um|ab|gegen|at|from|around|about|by)\s+(?:godz\.?\s*)?(1[0-9]|2[0-3])\b|\b(1[0-9]|2[0-3]):00\b|\b(1[0-9]|2[0-3])\s*(?:uhr|h)\b/i.test(msgText);
if (deliveryDate && (area || timeInMsg || rangeInMsg) && (['delivery_window', 'final_confirm'].includes(hasDraft ? draft.step : 'basket') || rangeInMsg || timeInMsg)) {
  const nums = (msgText.match(/\b\d{1,2}(?=\b|:)/g) || []).map(Number);
  const picked = (area ? areaWins : WINS).find(w => nums.includes(startH(w.window_code)));
  if (picked) {
    if (!area) { windowChanged = picked.window_code !== win; win = picked.window_code; }
    else if (freeWins.includes(picked.window_code)) { windowChanged = picked.window_code !== win; win = picked.window_code; }
    else winError = 'full';
  }
}
// A window chosen earlier can fill up before the final yes (other customers, phone line): ask again.
if (win && area && deliveryDate && !freeWins.includes(win)) { win = null; winError = winError || 'full'; windowChanged = true; }
// No free window at all on this day: back to the date step.
if (area && deliveryDate && addressValid && areaWins.length && !freeWins.length && !win) { dateError = 'full'; deliveryDate = null; dateChanged = true; }
const fmtWin = w => String(w).replace(/:00/g, '').replace('-', '–');

const addressText = [[addr.street, [addr.building, addr.apartment].filter(Boolean).join('/')].filter(Boolean).join(' '), [addr.postcode, addr.city].filter(Boolean).join(' ')].filter(Boolean).join(', ');
const anyAddress = FIELDS.some(f => addr[f]);

// ---------- prices in the city's currency (Warsaw PLN = menu_items.price, Berlin EUR = menu_items.price_eur) ----------
const cur = area ? area.currency : 'PLN';
const dishName = m => (lang === 'de' && m.name_de) ? m.name_de : (lang === 'pl' && m.name_pl) ? m.name_pl : m.name;   // name in the chat language
const lines = basket.items.map(i => { const m = byId.get(i.id); return { ...i, name: dishName(m), price: Number(cur === 'EUR' ? m.price_eur : m.price) || 0 }; });
const total = lines.reduce((s, i) => s + i.qty * i.price, 0);

// ---------- step (decided here, never by the model) ----------
const prev = hasDraft ? draft.step : 'basket';
const confirms = ext.customer_confirms === true;
const agentStatus = src.status;
let addrConfirmed = !!draft.address_confirmed && !addressChanged;
if (prev === 'address_confirm' && confirms && !addressChanged && addressValid) addrConfirmed = true;
const movingOn = agentStatus === 'confirm_order' || !!ext.delivery_date || FIELDS.some(f => ext[f]);
const basketDone = count >= MIN_ITEMS && (prev !== 'basket' || movingOn);
let step;
if (agentStatus === 'cancel_order') step = 'cancelled';
else if (!basketDone) step = 'basket';
else if (!deliveryDate) step = 'delivery_date';
else if (!addressValid) step = 'address';
else if (!addrConfirmed) step = 'address_confirm';
else if (!win) step = 'delivery_window';
else if (prev === 'final_confirm' && confirms && !basketChanged && !addressChanged && !dateChanged && !windowChanged && agentStatus !== 'handover') step = 'placed';
else step = 'final_confirm';

// ---------- localized texts ----------
const T = {
  pl: {
    min: n => `Minimalne zamówienie to ${MIN_ITEMS} porcje, a w koszyku jest ${n}. Dodamy jeszcze coś?`,
    invalid: 'Nie udało mi się odczytać części zamówienia. Czy możesz podać dania jeszcze raz?',
    dateAsk: d => `Dostarczamy we wtorki i piątki wieczorem, w oknach 17–19, 19–21 lub 21–23; zamówienia przyjmujemy do północy dwa dni wcześniej (na wtorek do niedzieli, na piątek do środy). Najbliższe terminy: ${d}. Który termin wybierasz?`,
    winAsk: (d, o) => `W jakim oknie dostawy mamy przyjechać (${d})? Wolne okna: ${o}.`,
    winFull: 'To okno jest już pełne.',
    dateErr: { full: 'Na ten dzień wszystkie okna dostawy są już zajęte.', format: 'Nie rozpoznałem tej daty.', weekday: 'W ten dzień nie dowozimy – dostawy są tylko we wtorki i piątki.', too_soon: 'Na ten termin minął już czas na zamówienie – przyjmujemy je do północy dwa dni przed dostawą.', too_far: 'Ten termin jest zbyt odległy.', expired: 'Wybrany wcześniej termin jest już niedostępny (minął czas na zamówienie).' },
    addrAsk: 'Podaj proszę adres dostawy: ulicę, numer budynku, numer mieszkania (jeśli jest), miasto (Warszawa lub Berlin) oraz numer telefonu.',
    addrMissing: { street: 'ulica', building: 'numer budynku', city: 'miasto (Warszawa lub Berlin)', phone: 'numer telefonu' },
    addrNeed: l => `Brakuje jeszcze: ${l}.`,
    addrErr: { building_format: 'Numer budynku powinien zawierać cyfrę.', postcode_format: 'Kod pocztowy wygląda na niepoprawny (Warszawa np. 00-950, Berlin np. 10115).', city_area: 'Przepraszamy, dowozimy tylko na terenie Warszawy i Berlina.', postcode_area: 'Ten kod pocztowy nie pasuje do podanego miasta.', address_ambiguous: o => `Ta ulica występuje w kilku dzielnicach (${o}). Podaj proszę kod pocztowy.`, address_not_found: (o, c) => `Nie znalazłem tego adresu w mieście ${c}. Sprawdź proszę ulicę i numer budynku (oraz kod pocztowy, jeśli był podany).`, postcode_needed: 'Podaj proszę jeszcze kod pocztowy.', phone_format: 'Numer telefonu wygląda na niepoprawny.' },
    addrConfirm: (a, p) => `Adres dostawy: ${a}, tel. ${p}. Czy adres jest poprawny?`,
    final: (it, m, d, a, p, w) => `Podsumowanie zamówienia:\n${it}\nRazem: ${m}\nDostawa: ${d}, ${w}\nAdres: ${a}, tel. ${p}\nCzy potwierdzasz zamówienie?`,
    done: (r, m, d, w) => `Zamówienie ${r} zostało przyjęte. Razem: ${m}. Dostawa: ${d}, ${w}. Dziękujemy i smacznego!`,
    cancelled: 'Zamówienie zostało anulowane. Jeśli zechcesz zamówić ponownie, po prostu napisz.'
  },
  en: {
    min: n => `Our minimum order is ${MIN_ITEMS} portions and your basket has ${n}. Would you like to add more?`,
    invalid: 'I could not read part of the order. Could you list the dishes again?',
    dateAsk: d => `We deliver on Tuesday and Friday evenings, in the windows 17–19, 19–21 or 21–23; orders close at midnight two days before (Sunday for Tuesday, Wednesday for Friday). The next available dates are ${d}. Which one would you like?`,
    winAsk: (d, o) => `Which delivery window suits you (${d})? Free windows: ${o}.`,
    winFull: 'That window is already full.',
    dateErr: { full: 'All delivery windows on that day are fully booked.', format: 'I could not recognise that date.', weekday: 'We do not deliver on that day – deliveries are on Tuesdays and Fridays only.', too_soon: 'The order deadline for that date has passed – orders close at midnight two days before delivery.', too_far: 'That date is too far ahead.', expired: 'The date chosen earlier is no longer available (the order deadline has passed).' },
    addrAsk: 'Please send the delivery address: street, building number, apartment number (if any), city (Berlin or Warsaw) and a phone number.',
    addrMissing: { street: 'street', building: 'building number', city: 'city (Berlin or Warsaw)', phone: 'phone number' },
    addrNeed: l => `Still missing: ${l}.`,
    addrErr: { building_format: 'The building number should contain a digit.', postcode_format: 'The postcode does not look valid (Warsaw e.g. 00-950, Berlin e.g. 10115).', city_area: 'Sorry, we only deliver within Berlin and Warsaw.', postcode_area: 'This postcode does not match the city.', address_ambiguous: o => `This street exists in several districts (${o}). Please send the postcode.`, address_not_found: (o, c) => `I could not find this address in ${c}. Please check the street and building number (and the postcode, if you gave one).`, postcode_needed: 'Please also send the postcode.', phone_format: 'The phone number does not look valid.' },
    addrConfirm: (a, p) => `Delivery address: ${a}, phone ${p}. Is this correct?`,
    final: (it, m, d, a, p, w) => `Order summary:\n${it}\nTotal: ${m}\nDelivery: ${d}, ${w}\nAddress: ${a}, phone ${p}\nDo you confirm the order?`,
    done: (r, m, d, w) => `Your order ${r} has been received. Total: ${m}. Delivery: ${d}, ${w}. Thank you!`,
    cancelled: 'Your order has been cancelled. If you would like to order again, just write to us.'
  },
  de: {
    min: n => `Die Mindestbestellung beträgt ${MIN_ITEMS} Portionen, im Warenkorb sind ${n}. Möchten Sie noch etwas hinzufügen?`,
    invalid: 'Ich konnte einen Teil der Bestellung nicht lesen. Könnten Sie die Gerichte bitte noch einmal nennen?',
    winAsk: (d, o) => `In welchem Lieferfenster sollen wir kommen (${d})? Frei sind: ${o} Uhr.`,
    winFull: 'Dieses Fenster ist bereits ausgebucht.',
    dateAsk: d => `Wir liefern dienstags und freitags abends in den Fenstern 17–19, 19–21 oder 21–23 Uhr; Bestellschluss ist um Mitternacht zwei Tage vorher (für Dienstag am Sonntag, für Freitag am Mittwoch). Die nächsten Termine: ${d}. Welcher passt Ihnen?`,
    dateErr: { full: 'An diesem Tag sind alle Lieferfenster ausgebucht.', format: 'Dieses Datum konnte ich nicht erkennen.', weekday: 'An diesem Tag liefern wir nicht – Lieferungen gibt es nur dienstags und freitags.', too_soon: 'Für diesen Termin ist der Bestellschluss schon vorbei – wir nehmen Bestellungen bis Mitternacht zwei Tage vor der Lieferung an.', too_far: 'Dieser Termin liegt zu weit in der Zukunft.', expired: 'Der zuvor gewählte Termin ist nicht mehr verfügbar (die Bestellfrist ist abgelaufen).' },
    addrAsk: 'Bitte senden Sie die Lieferadresse: Straße, Hausnummer, Wohnungsnummer (falls vorhanden), Stadt (Berlin oder Warschau) und eine Telefonnummer.',
    addrMissing: { street: 'Straße', building: 'Hausnummer', city: 'Stadt (Berlin oder Warschau)', phone: 'Telefonnummer' },
    addrNeed: l => `Es fehlt noch: ${l}.`,
    addrErr: { building_format: 'Die Hausnummer sollte eine Ziffer enthalten.', postcode_format: 'Die Postleitzahl scheint ungültig zu sein (Berlin z. B. 10115, Warschau z. B. 00-950).', city_area: 'Leider liefern wir nur innerhalb von Berlin und Warschau.', postcode_area: 'Diese Postleitzahl passt nicht zur angegebenen Stadt.', address_ambiguous: o => `Diese Straße gibt es in mehreren Ortsteilen (${o}). Bitte nennen Sie die Postleitzahl.`, address_not_found: (o, c) => `Diese Adresse konnte ich in ${c} nicht finden. Bitte prüfen Sie Straße und Hausnummer (und die Postleitzahl, falls angegeben).`, postcode_needed: 'Bitte nennen Sie noch die Postleitzahl.', phone_format: 'Die Telefonnummer scheint ungültig zu sein.' },
    addrConfirm: (a, p) => `Lieferadresse: ${a}, Tel. ${p}. Ist das korrekt?`,
    final: (it, m, d, a, p, w) => `Bestellübersicht:\n${it}\nGesamt: ${m}\nLieferung: ${d}, ${w} Uhr\nAdresse: ${a}, Tel. ${p}\nBestätigen Sie die Bestellung?`,
    done: (r, m, d, w) => `Ihre Bestellung ${r} ist eingegangen. Gesamt: ${m}. Lieferung: ${d}, ${w} Uhr. Vielen Dank!`,
    cancelled: 'Ihre Bestellung wurde storniert. Wenn Sie erneut bestellen möchten, schreiben Sie uns einfach.'
  }
};
const L = T[lang];
const money = v => cur === 'EUR'
  ? (lang === 'en' ? v.toFixed(2) + ' EUR' : v.toFixed(2).replace('.', ',') + ' €')
  : (lang === 'pl' ? v.toFixed(2).replace('.', ',') + ' zł' : v.toFixed(2) + ' PLN');
const orWord = { pl: ' lub ', en: ' or ', de: ' oder ' }[lang];
const itemLines = lines.map(i => `${i.qty} × ${i.name}`).join('\n');

let suffix = '';
if (step === 'cancelled') suffix = L.cancelled;
else if (!fromAgent.valid) suffix = L.invalid;
else if (agentStatus === 'handover' || agentStatus === 'needs_time') suffix = '';
else if (step === 'basket') { if (count > 0 && count < MIN_ITEMS && (basketChanged || agentStatus === 'confirm_order')) suffix = L.min(count); }
else if (step === 'delivery_date') suffix = (dateError ? L.dateErr[dateError] + ' ' : '') + L.dateAsk((ctx.next_dates || []).map(fmtDate).join(orWord));
else if (step === 'address') {
  if (!anyAddress) suffix = L.addrAsk;
  else {
    const errs = problems.filter(p => L.addrErr[p]).map(p => typeof L.addrErr[p] === 'function' ? L.addrErr[p](geoOptions, addr.city) : L.addrErr[p]);
    const miss = problems.filter(p => L.addrMissing[p]).map(p => L.addrMissing[p]);
    suffix = [...errs, miss.length ? L.addrNeed(miss.join(', ')) : ''].filter(Boolean).join(' ');
  }
}
else if (step === 'address_confirm') suffix = L.addrConfirm(addressText, addr.phone);
else if (step === 'delivery_window') suffix = (winError ? L.winFull + ' ' : '') + L.winAsk(fmtDate(deliveryDate), freeWins.map(fmtWin).reduce((s, w, i, a) => s + (i === 0 ? '' : i === a.length - 1 ? orWord : ', ') + w, ''));
else if (step === 'final_confirm') suffix = L.final(itemLines, money(total), fmtDate(deliveryDate), addressText, addr.phone, fmtWin(win));

// ---------- order reference ----------
// Short reference B1042 / W1043 is created by SQL inside the save transaction (dbo.usp_next_order_ref, sql/22).
// Until then the reply carries a placeholder; "Restore reply" puts in the saved reference.
const REF_PLACEHOLDER = '#ORDER_REF#';
let orderRef = null;
if (step === 'placed') {
  orderRef = REF_PLACEHOLDER;
  suffix = L.done(orderRef, money(total), fmtDate(deliveryDate), fmtWin(win));
}
// In flow steps the system text is the reply; the model's text is kept only if the customer asked a question.
const FLOW = ['delivery_date', 'address', 'address_confirm', 'delivery_window', 'final_confirm', 'placed', 'cancelled'];
const asked = String(src.text || '').includes('?');
let reply = !suffix ? src.reply
  : (FLOW.includes(step) && !asked) ? suffix
  : (String(src.reply || '').trim() + '\n\n' + suffix).trim();
const ALREADY = {
  pl: r => `Zamówienie ${r} zostało już przyjęte. Jeśli chcesz zamówić coś jeszcze, napisz, co wybierasz.`,
  en: r => `Your order ${r} has already been received. If you would like to order something else, just tell me what.`,
  de: r => `Ihre Bestellung ${r} ist bereits eingegangen. Wenn Sie noch etwas bestellen möchten, sagen Sie mir einfach, was.`
};
if (!hasDraft && lastOrder && count === 0 && (confirms || agentStatus === 'confirm_order')) reply = ALREADY[lang](lastOrder.ref);
const status = step === 'placed' ? 'order_placed'
  : (agentStatus === 'handover' || agentStatus === 'needs_time') ? agentStatus
  : step === 'final_confirm' ? 'confirm_order' : 'open';

// ---------- SQL (every value escaped; T-SQL N'...' with doubled quotes) ----------
const SQ = String.fromCharCode(39);
const q = v => (v === null || v === undefined || v === '') ? 'NULL' : 'N' + SQ + String(v).split(SQ).join(SQ + SQ) + SQ;
const ch = q(src.channel), sid = q(src.sender_id);
let draftSql = 'SELECT 1 AS ok;';
if (step === 'cancelled') {
  draftSql = `DELETE FROM dbo.order_drafts WHERE channel = ${ch} AND sender_id = ${sid}; SELECT 1 AS ok;`;
} else if (step !== 'placed' && (hasDraft || lines.length)) {
  const vals = { step: q(step), items_json: q(JSON.stringify(basket.items)), delivery_date: q(deliveryDate), street: q(addr.street), building: q(addr.building), apartment: q(addr.apartment), postcode: q(addr.postcode), city: q(addr.city), phone: q(addr.phone), address_confirmed: addrConfirmed ? '1' : '0', delivery_window: q(win) };
  const set = Object.entries(vals).map(([k, v]) => `${k} = ${v}`).join(', ');
  draftSql = `SET NOCOUNT ON; MERGE dbo.order_drafts WITH (HOLDLOCK) AS t USING (SELECT ${ch} AS channel, ${sid} AS sender_id) AS s ON t.channel = s.channel AND t.sender_id = s.sender_id WHEN MATCHED THEN UPDATE SET ${set}, updated_at = SYSUTCDATETIME() WHEN NOT MATCHED THEN INSERT (channel, sender_id, ${Object.keys(vals).join(', ')}) VALUES (${ch}, ${sid}, ${Object.values(vals).join(', ')}); SELECT 1 AS ok;`;
}
let orderSql = null;
if (step === 'placed') {
  const rows = lines.map(i => `(@oid, ${i.id}, ${i.qty}, ${i.price.toFixed(2)})`).join(', ');
  // Same app lock as dbo.usp_place_order (sql/17): chat and phone never overbook a window together.
  // Window just filled up -> nothing is saved, the draft goes back to the window step, "Restore reply" offers the free ones.
  orderSql = [
    'SET NOCOUNT ON; SET XACT_ABORT ON; BEGIN TRAN;',
    `DECLARE @area CHAR(3) = ${q(area.code)}, @date DATE = ${q(deliveryDate)}, @win NVARCHAR(20) = ${q(win)};`,
    `DECLARE @lock NVARCHAR(255) = N'window:' + @area + N':' + CONVERT(NVARCHAR(10), @date, 23) + N':' + @win;`,
    `EXEC sp_getapplock @Resource = @lock, @LockMode = 'Exclusive', @LockOwner = 'Transaction', @LockTimeout = 10000;`,
    'IF NOT EXISTS (SELECT 1 FROM dbo.fn_window_availability(@area, @date) WHERE window_code = @win AND free_stops > 0) BEGIN',
    `UPDATE dbo.order_drafts SET step = N'delivery_window', delivery_window = NULL, updated_at = SYSUTCDATETIME() WHERE channel = ${ch} AND sender_id = ${sid};`,
    `COMMIT; SELECT CAST(0 AS BIT) AS inserted, NULL AS order_id, N'window_full' AS reason, (SELECT STRING_AGG(window_code, N', ') WITHIN GROUP (ORDER BY start_time) FROM dbo.fn_window_availability(@area, @date) WHERE free_stops > 0) AS free_windows; RETURN; END`,
    `DELETE FROM dbo.order_drafts WHERE channel = ${ch} AND sender_id = ${sid} AND step = N'final_confirm';`,
    'IF @@ROWCOUNT = 1 BEGIN',
    'DECLARE @ref NVARCHAR(30); EXEC dbo.usp_next_order_ref @area_code = @area, @ref = @ref OUTPUT;',
    `INSERT INTO dbo.orders (channel, sender_id, items, total, order_ref, delivery_date, delivery_window, prepare_on, street, building, apartment, postcode, city, phone, status, currency) VALUES (${ch}, ${sid}, ${q(JSON.stringify(lines))}, ${total.toFixed(2)}, @ref, ${q(deliveryDate)}, @win, ${q(prepareOn)}, ${q(addr.street)}, ${q(addr.building)}, ${q(addr.apartment)}, ${q(addr.postcode)}, ${q(addr.city)}, ${q(addr.phone)}, N'new', ${q(cur)});`,
    'DECLARE @oid INT = SCOPE_IDENTITY();',
    `INSERT INTO dbo.order_items (order_id, dish_id, qty, unit_price) VALUES ${rows};`,
    'COMMIT; SELECT CAST(1 AS BIT) AS inserted, @oid AS order_id, @ref AS order_ref;',
    'END ELSE BEGIN COMMIT; SELECT CAST(0 AS BIT) AS inserted, NULL AS order_id; END'
  ].join('\n');
}

const out = {
  ...src, reply, status, step, language: lang,
  items_clean: JSON.stringify(lines),
  items_text: lines.map(i => `${i.qty} x ${i.name}`).join('\n'),
  item_count: count, total: total.toFixed(2), currency: cur,
  delivery_date: deliveryDate, delivery_window: win, prepare_on: prepareOn,
  street: addr.street, building: addr.building, apartment: addr.apartment, postcode: addr.postcode, city: addr.city, phone: addr.phone,
  address_text: addressText,
  order_ref: orderRef, place_order: step === 'placed',
  draft_sql: draftSql, order_sql: orderSql
};
return [{ json: out }];