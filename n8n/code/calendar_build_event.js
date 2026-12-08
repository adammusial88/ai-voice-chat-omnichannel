// Node "Build event" (workflow "Driver calendar sync"). Deploy: node n8n/deploy-code-node.js <wf> "Build event" <this file>.
// One calendar event per order, inside its delivery window, in the driver calendar of the order's city
// (delivery_areas.calendar_id, sql/19) and in that country's language: Berlin German, Warszawa Polish.
// Event id is derived from the order reference (hex = valid Google base32hex id), so a retry after a failed
// SQL update can never create a second event for the same order (Google answers 409 instead).
const T = {
  de: { order: 'Bestellung', window: 'Lieferfenster', address: 'Adresse', phone: 'Telefon', total: 'Summe', nav: 'Navigation', portions: 'Port.' },
  pl: { order: 'Zamówienie', window: 'Okno dostawy', address: 'Adres', phone: 'Telefon', total: 'Suma', nav: 'Nawigacja', portions: 'porc.' }
};
const hex = s => Array.from(String(s)).map(c => c.charCodeAt(0).toString(16).padStart(2, '0')).join('');
return $input.all().filter(i => i.json && i.json.order_ref && i.json.calendar_id).map(i => {
  const o = i.json;
  const t = T[o.lang] || T.de;
  const zone = o.time_zone || 'Europe/Berlin';
  const [from, to] = String(o.delivery_window || '17:00-21:00').split('-');
  const start = DateTime.fromISO(o.delivery_date + 'T' + from, { zone });
  const end = DateTime.fromISO(o.delivery_date + 'T' + to, { zone });
  let lines = [];
  try { lines = JSON.parse(o.items || '[]'); } catch (e) { lines = []; }
  const portions = lines.reduce((s, l) => s + Number(l.qty || 0), 0);
  const street = o.street + ' ' + o.building + (o.apartment ? '/' + o.apartment : '');
  const city = o.lang === 'pl' ? 'Warszawa' : (o.city || '');
  const address = street + ', ' + (o.postcode || '') + ' ' + city;
  return { json: {
    order_id: o.id,
    calendar_id: o.calendar_id,
    event_id: 'ffp' + hex(o.order_ref).toLowerCase(),
    start: start.toISO(), end: end.toISO(),
    summary: street + ' · ' + portions + ' ' + t.portions + ' · ' + o.order_ref,
    location: address,
    description: [
      t.order + ' ' + o.order_ref + ' (' + o.channel + ')',
      t.window + ': ' + o.delivery_window,
      t.address + ': ' + address,
      t.phone + ': ' + (o.phone || '-'),
      '',
      ...lines.map(l => l.qty + ' x ' + l.name),
      '',
      t.total + ': ' + Number(o.total).toFixed(2) + ' ' + (o.currency || ''),
      t.nav + ': https://www.google.com/maps/dir/?api=1&destination=' + encodeURIComponent(address)
    ].join('\n')
  } };
});
