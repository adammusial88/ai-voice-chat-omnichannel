// After Save order: inserted = 1 -> order saved; 0 -> duplicate confirmation (draft already gone); error -> technical problem.
const fin = $('Finalize reply').first().json;
const r = $input.first().json || {};
const T = {
  pl: { already: 'To zamówienie zostało już przyjęte. Jeśli chcesz złożyć nowe, napisz, co zamawiasz.', failed: 'Przepraszamy, wystąpił problem techniczny przy zapisie zamówienia. Nasz pracownik wkrótce się z Tobą skontaktuje.' },
  en: { already: 'This order has already been received. If you would like to place a new one, just tell me what you want.', failed: 'Sorry, there was a technical problem saving your order. A colleague will contact you shortly.' },
  de: { already: 'Diese Bestellung ist bereits eingegangen. Wenn Sie eine neue aufgeben möchten, sagen Sie mir einfach, was Sie wünschen.', failed: 'Entschuldigung, beim Speichern Ihrer Bestellung ist ein technisches Problem aufgetreten. Ein Kollege meldet sich in Kürze bei Ihnen.' }
};
// window_full: another customer (chat or phone) took the last stop of the chosen window meanwhile; the SQL put the
// draft back to the window step and returns the windows that are still free.
const FULL = {
  pl: w => w ? `Przepraszamy, wybrane okno dostawy właśnie się zapełniło. Wolne okna: ${w}. Które wybierasz?` : 'Przepraszamy, wszystkie okna na ten dzień właśnie się zapełniły. Wybierz proszę inny termin.',
  en: w => w ? `Sorry, the chosen delivery window has just filled up. Free windows: ${w}. Which one would you like?` : 'Sorry, all windows on that day have just filled up. Please choose another date.',
  de: w => w ? `Entschuldigung, das gewählte Lieferfenster ist gerade ausgebucht. Frei sind: ${w} Uhr. Welches passt Ihnen?` : 'Entschuldigung, an diesem Tag sind gerade alle Fenster ausgebucht. Bitte wählen Sie einen anderen Termin.'
};
const L = T[fin.language] || T.en;
const ok = r.inserted === true || r.inserted === 1;
const already = r.inserted === false || r.inserted === 0;
const full = r.reason === 'window_full';
const freeText = String(r.free_windows || '').split(', ').filter(Boolean).map(w => w.replace(/:00/g, '').replace('-', '–')).join(', ');
// The reference is created by SQL in the save transaction (sql/22): put it into the reply in place of the placeholder.
const ref = r.order_ref || '';
const out = ok
  ? { ...fin, order_inserted: true, order_id: r.order_id, order_ref: ref, reply: String(fin.reply || '').split('#ORDER_REF#').join(ref) }
  : full
  ? { ...fin, order_inserted: false, place_order: false, order_ref: null, status: 'open', step: 'delivery_window', reply: (FULL[fin.language] || FULL.en)(freeText) }
  : { ...fin, order_inserted: false, place_order: false, order_ref: null, status: already ? 'open' : 'handover', reply: already ? L.already : L.failed };
return [{ json: out }];