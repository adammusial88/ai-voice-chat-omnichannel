// Order state for the agent prompt + next valid delivery dates (Tue/Fri 17:00; order deadline = midnight two days before, Europe/Warsaw).
const TZ = 'Europe/Warsaw';
const row = $input.first().json || {};
const draft = row.step ? row : null;
const lastOrder = row.last_order_ref ? { ref: row.last_order_ref, items: row.last_order_items } : null;
const byId = new Map($('Load Menu').all().map(i => [Number(i.json.id), i.json]));
const now = DateTime.now().setZone(TZ);

const isSlot = d => {
  const start = d.set({ hour: 17, minute: 0, second: 0, millisecond: 0 });
  const deliveryDay = start.weekday === 2 || start.weekday === 5;
  return deliveryDay && now < d.startOf('day').minus({ days: 1 });
};
const next = [];
for (let d = now.startOf('day'); next.length < 2; d = d.plus({ days: 1 })) if (isSlot(d)) next.push(d.toISODate());

const WAIT = {
  basket: 'the customer is choosing dishes',
  delivery_date: 'the customer to choose a delivery date',
  address: 'the customer to give the delivery address and phone',
  address_confirm: 'the customer to confirm the delivery address (yes/no)',
  delivery_window: 'the customer to choose a delivery window (17-19, 19-21 or 21-23; the system lists the free ones)',
  final_confirm: 'the customer to confirm the whole order (yes/no)'
};

const lines = [
  `TODAY: ${now.toFormat('cccc yyyy-LL-dd HH:mm')} (Europe/Warsaw)`,
  `NEXT DELIVERY DATES: ${next.map(x => DateTime.fromISO(x).toFormat('cccc yyyy-LL-dd')).join(', ')} (windows 17-19, 19-21, 21-23; limited stops)`
];
if (!draft) {
  lines.push('ORDER IN PROGRESS: none (empty basket)');
  if (lastOrder) lines.push(`The previous order ${lastOrder.ref} is already placed and needs nothing more. Start a new basket only if the customer asks for dishes again; otherwise items must be an empty list.`);
} else {
  let items = [];
  try { items = JSON.parse(draft.items_json || '[]'); } catch (e) { items = []; }
  const basket = items.map(i => `${i.qty}x ${(byId.get(Number(i.id)) || {}).name || '?'} (id ${i.id})`).join(', ') || 'empty';
  const address = [draft.street, [draft.building, draft.apartment].filter(Boolean).join('/'), draft.postcode, draft.city].filter(Boolean).join(' ');
  lines.push(
    `ORDER IN PROGRESS: step = ${draft.step}; waiting for: ${WAIT[draft.step] || draft.step}`,
    `  basket: ${basket}`,
    `  delivery date: ${draft.delivery_date || 'not set'}; delivery window: ${draft.delivery_window || 'not set'}`,
    `  address: ${address || 'not set'}; phone: ${draft.phone || 'not set'}; address confirmed: ${draft.address_confirmed ? 'yes' : 'no'}`
  );
}
return [{ json: { draft, last_order: lastOrder, draft_text: lines.join('\n'), next_dates: next } }];