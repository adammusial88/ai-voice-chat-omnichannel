// Copies a local file into a node parameter of an n8n workflow (keeps the repo file as the source of truth).
// Usage: node n8n/deploy-code-node.js <workflowId> "<node name>" <file> [parameterPath]
//   parameterPath defaults to jsCode (Code node); e.g. options.systemMessage for an AI Agent prompt.
// The API key is read from env var N8N_API_KEY and never printed. Base URL: env N8N_BASE_URL or http://localhost:5678.
const fs = require('fs');
const [, , wfId, nodeName, file, paramPath = 'jsCode'] = process.argv;
const base = process.env.N8N_BASE_URL || 'http://localhost:5678';
const key = process.env.N8N_API_KEY;
if (!wfId || !nodeName || !file || !key) { console.error('usage: node deploy-code-node.js <workflowId> "<node name>" <file> [parameterPath]  (needs N8N_API_KEY)'); process.exit(2); }
const SETTINGS = ['executionOrder', 'timezone', 'errorWorkflow', 'saveDataErrorExecution', 'saveDataSuccessExecution',
  'saveManualExecutions', 'saveExecutionProgress', 'executionTimeout', 'callerPolicy', 'callerIds'];
(async () => {
  const h = { 'X-N8N-API-KEY': key, 'Content-Type': 'application/json' };
  const r = await fetch(`${base}/api/v1/workflows/${wfId}`, { headers: h });
  if (!r.ok) throw new Error(`GET ${r.status}`);
  const wf = await r.json();
  const node = wf.nodes.find(n => n.name === nodeName);
  if (!node) throw new Error(`node "${nodeName}" not found`);
  const value = fs.readFileSync(file, 'utf8').replace(/^﻿/, '');
  const keys = paramPath.split('.');
  let obj = node.parameters;
  for (const k of keys.slice(0, -1)) obj = obj[k] = obj[k] || {};
  const last = keys[keys.length - 1];
  if (obj[last] === value) { console.log('unchanged'); return; }
  obj[last] = value;
  const settings = Object.fromEntries(Object.entries(wf.settings || {}).filter(([k]) => SETTINGS.includes(k)));
  const p = await fetch(`${base}/api/v1/workflows/${wfId}`, { method: 'PUT', headers: h,
    body: JSON.stringify({ name: wf.name, nodes: wf.nodes, connections: wf.connections, settings }) });
  if (!p.ok) throw new Error(`PUT ${p.status}: ${(await p.text()).slice(0, 300)}`);
  console.log(`deployed ${value.length} chars to "${nodeName}".${paramPath} in "${wf.name}"`);
})().catch(e => { console.error('failed:', e.message); process.exit(1); });
