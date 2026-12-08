// Node "Apply address" (workflow "Vapi voice tools"). Deploy: node n8n/deploy-code-node.js.
// Input: OpenStreetMap Nominatim results from "Look up address". Picks the best match, takes the official street
// spelling and postcode, and builds the dbo.usp_place_order call. The caller confirms the full address in the summary.
const p = $('Parse tool call').first().json;
const o = p.order;
const SQ = String.fromCharCode(39);
const q = v => (v === null || v === undefined || v === '') ? 'NULL' : 'N' + SQ + String(v).split(SQ).join(SQ + SQ) + SQ;
const norm = s => String(s || '').toLowerCase().replace(/\s+/g, '');
const done = (extra) => [{ json: Object.assign({}, p, { sql: 'SELECT 1 AS ok;', result: null }, extra) }];

const raw = $input.all().map(i => i.json || {});
const lookupFailed = raw.some(h => h.error);
const hits = raw.filter(h => h.address && h.address.postcode);
const wantNo = norm(o.a.building);
const district = h => h.address.suburb || h.address.city_district || h.address.quarter || h.address.borough || '';
const digits = s => String(s || '').replace(/\D/g, '');
// Prefer exact house-number matches; the same street name can exist in several districts (Berlin: 3x Kastanienallee).
let pool = hits.filter(h => norm(h.address.house_number) === wantNo);
const exactFound = pool.length > 0;
if (!exactFound) pool = hits.filter(h => h.address.road);
// The caller picked one of the offered districts: the model sends back that option's postcode.
const chosen = digits(o.a.postcode) ? pool.filter(h => digits(h.address.postcode) === digits(o.a.postcode)) : [];
if (chosen.length) pool = chosen;
// One option per district (a long street can have several postcodes inside one district: not a question for the caller).
const options = [...new Map(pool.map(h => [district(h) || digits(h.address.postcode), { district: district(h), postcode: h.address.postcode }])).values()];
if (options.length > 1) {
  return done({ result: { ok: false, error: 'address_ambiguous', street: pool[0].address.road, options,
    hint: 'This street exists in several districts. Ask the caller which district (Ortsteil) is meant, naming the options. Then call place_order again with the same data and postcode = the postcode of the chosen option.' } });
}
const exact = exactFound ? pool[0] : null;
const best = pool[0];
const a = Object.assign({}, o.a);
let match;
if (best) {
  a.street = String(best.address.road || a.street).slice(0, 120);
  a.postcode = String(best.address.postcode).trim();
  match = exact ? 'exact' : 'street_only';
} else if (lookupFailed && /^\d{2}-?\d{3}$/.test(a.postcode)) {
  match = 'caller_postcode';                       // service down, caller gave the postcode on request
} else if (lookupFailed) {
  return done({ result: { ok: false, error: 'address_lookup_unavailable', hint: 'The address service is not reachable. Ask the caller for the postcode and call place_order again with postcode.' } });
} else {
  return done({ result: { ok: false, error: 'address_not_found', hint: 'This street was not found in ' + a.city + '. Ask the caller to spell the street name letter by letter and repeat the house number. Do not guess.' } });
}
const pd = a.postcode.replace(/\D/g, '');
if (pd.length === 5) a.postcode = a.city === 'Berlin' ? pd : pd.slice(0, 2) + '-' + pd.slice(2);

const addressText = a.street + ' ' + a.building + (a.apartment ? '/' + a.apartment : '') + ', ' + a.postcode + ' ' + a.city;
const sql = `SET NOCOUNT ON; EXEC dbo.usp_place_order @channel = N'voice', @sender_id = ${q(p.senderId)}, @call_id = ${q(p.callId)}, @items = ${q(JSON.stringify(o.items))}, @delivery_date = ${q(o.date)}, @street = ${q(a.street)}, @building = ${q(a.building)}, @apartment = ${q(a.apartment)}, @postcode = ${q(a.postcode)}, @city = ${q(a.city)}, @phone = ${q(a.phone)}, @preview_only = ${o.confirmed ? 0 : 1}, @lang = ${q(p.lang || 'de')}, @delivery_window = ${q(o.window)};`;
return [{ json: Object.assign({}, p, { sql, result: null, address_text: addressText, phone: a.phone, confirmed: o.confirmed, address_match: match }) }];
