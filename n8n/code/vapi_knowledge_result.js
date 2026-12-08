// Node "Knowledge result" (workflow "Vapi voice tools"). Deploy: node n8n/deploy-code-node.js.
// Turns the Qdrant hits into the tool result. The model may answer ONLY from these passages.
const p = $('Parse tool call').first().json;
// Below 0.60 similarity the hit is off-topic (measured: unrelated questions score <= 0.59, real ones >= 0.64).
const MIN_SCORE = 0.6;
const hits = $input.all().map(i => i.json || {}).filter(h => h.document && h.document.pageContent && Number(h.score) >= MIN_SCORE);
const failed = $input.all().some(i => i.json && i.json.error);
const passages = hits.slice(0, 3).map(h => ({
  topic: (h.document.metadata || {}).title || '',
  text: String(h.document.pageContent).slice(0, 900),
  score: Math.round((Number(h.score) || 0) * 100) / 100 }));
const result = failed
  ? { ok: false, error: 'system_error', hint: 'The knowledge base is not reachable. Apologise and offer a callback (handover).' }
  : { ok: true, passages,
      rule: 'Answer ONLY with facts from these passages, briefly and in German. Prices and dishes come from get_menu, never from here. If the passages do not answer the question, say you do not know and offer a callback by a colleague (handover). Never invent policies.' };
return [{ json: Object.assign({}, p, { result }) }];
