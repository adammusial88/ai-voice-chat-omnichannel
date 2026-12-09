// Builds the MENU block of the agent prompt from dbo.v_menu (single source of truth),
// plus a precomputed ALLERGEN INDEX so the model never has to cross-check lists itself.
const EU14 = ['gluten','crustaceans','eggs','fish','peanuts','soy','milk','nuts','celery','mustard','sesame','sulphites','lupin','molluscs'];
const rows = $input.all().map(i => i.json);
const split = v => (v ? String(v).split(',').map(s => s.trim()).filter(Boolean) : []);

const menu = rows.map(r => [
  `#${r.id} ${r.name} (Polish name: ${r.name_pl || r.name}; German name: ${r.name_de || r.name}) | Warsaw ${Number(r.price).toFixed(2)} PLN | Berlin ${r.price_eur !== null && r.price_eur !== undefined ? Number(r.price_eur).toFixed(2) + ' EUR' : 'not available'} | portion ${r.portion_g ? r.portion_g + ' g' : 'unknown'}`,
  `  ingredients: ${r.ingredients || 'NO DATA'}`,
  `  allergens (EU 14): ${r.allergens || (r.ingredients ? 'none of the 14 EU allergens' : 'NO DATA')}`,
  `  may contain (traces): ${r.may_contain || 'none listed'}`
].join('\n')).join('\n');

const withData = rows.filter(r => r.ingredients);
const noData = rows.filter(r => !r.ingredients).map(r => r.name);
const list = a => (a.length ? a.join(', ') : '-');
const index = EU14.map(code => {
  const contains = [], may = [], free = [];
  for (const r of withData) {
    if (split(r.allergens).includes(code)) contains.push(r.name);
    else if (split(r.may_contain).includes(code)) may.push(r.name);
    else free.push(r.name);
  }
  return `${code}: CONTAINS: ${list(contains)} | MAY CONTAIN TRACES: ${list(may)} | FREE FROM: ${list(free)}`;
}).join('\n') + (noData.length ? `\nNO DATA (never call these free from anything): ${noData.join(', ')}` : '');

return [{ json: { menu_text: menu, allergen_index: index } }];