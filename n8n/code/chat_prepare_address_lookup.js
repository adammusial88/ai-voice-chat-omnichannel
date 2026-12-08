// Node "Prepare address lookup" (omni-channel workflow). Deploy: node n8n/deploy-code-node.js.
// Decides whether this message needs an OpenStreetMap lookup: only when it brings new address data
// (street, house number, city or postcode) and the merged address (this message + saved draft) is complete.
// Builds the Nominatim URL; "Finalize reply" applies the result. Passes the agent output through unchanged.
const src = $input.first().json;
const ext = src.extracted || {};
const draft = $('Draft context').first().json.draft || {};
const s = v => (v === null || v === undefined) ? '' : String(v).trim();
const plain = v => s(v).toLowerCase().replace(/ł/g, 'l').normalize('NFD').replace(/[̀-ͯ]/g, '');
let areas = [];
try { areas = JSON.parse($('Load draft').first().json.areas_json || '[]'); } catch (e) { areas = []; }
const areaOf = c => areas.find(a => String(a.aliases || '').split(',').map(plain).includes(plain(c))) || null;

// The model sometimes repeats old address values from memory (e.g. after "Ja"): count a field only if it
// really appears in THIS message (same rule as in "Finalize reply").
const msg = plain(src.text).replace(/\s+/g, ' ');
const msgDigits = s(src.text).replace(/\D/g, '');
const inMsg = (f, v) => {
  if (f === 'postcode') { const d = v.replace(/\D/g, ''); return d.length > 0 && msgDigits.includes(d); }
  const p = plain(v).replace(/\s+/g, ' ').replace(/^(ul|al|ulica|aleja|os|pl)\.?\s+/, '');
  return p.length > 0 && msg.includes(p);
};
const e = {};
for (const f of ['street', 'building', 'city', 'postcode']) e[f] = s(ext[f]) && inMsg(f, s(ext[f])) ? s(ext[f]) : '';
const newData = Object.values(e).some(Boolean);
// A new street without a house number means a new, still incomplete address (Finalize reply resets the old number).
const street = e.street || s(draft.street);
const building = e.street && !e.building ? '' : (e.building || s(draft.building));
const city = e.city || s(draft.city);
const postcode = e.postcode;                      // only a postcode typed in THIS message narrows the search
const area = city ? areaOf(city) : null;

let lookup_url = null;
if (newData && street && building && area) {
  // (URLSearchParams is not available in the n8n Code sandbox)
  const p = { street: building + ' ' + street, city: area.city, countrycodes: area.code === 'BER' ? 'de' : 'pl',
    format: 'jsonv2', addressdetails: '1', limit: '10', 'accept-language': 'de' };
  if (postcode) p.postalcode = postcode.replace(/\s/g, '');
  lookup_url = 'https://nominatim.openstreetmap.org/search?' + Object.entries(p).map(([k, v]) => k + '=' + encodeURIComponent(v)).join('&');
}
return [{ json: { ...src, lookup_url } }];
