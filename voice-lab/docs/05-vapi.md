# 05 — Vapi: the AI agents

## Agents

| Agent | Language / market | Topic | SIP URI |
|---|---|---|---|
| Lena | German, Berlin, EUR | orders | `sip:your-prefix-lena@sip.vapi.ai` |
| Alexander | German, Berlin, EUR | delivery problems, complaints | `sip:your-prefix-alexander@sip.vapi.ai` |
| Ola | Polish, Warsaw, PLN | orders | `sip:your-prefix-ola@sip.vapi.ai` |
| Jan | Polish, Warsaw, PLN | delivery problems, complaints | `sip:your-prefix-jan@sip.vapi.ai` |

Pipeline per agent: Deepgram (speech-to-text) · Groq (LLM) · ElevenLabs (voice).
Jan replaced the earlier agent "Olek": the same Vapi phone-number resource was re-pointed to a new SIP URI and
assistant, so `sip:your-prefix-olek@sip.vapi.ai` no longer exists (it returned `403`).

The SIP URIs are Vapi "SIP phone numbers" (provider `vapi`): no Vapi number fee, per-minute price as for any call.

## Security

All four SIP URIs require **SIP digest authentication** (set on each phone number via the Vapi API, `authentication`
object): username `your-sip-auth-user`, realm `sip.vapi.ai`. Without it anyone who knows a URI could call the
agent and use up credit. The password is stored only in the Vapi account and in `pjsip-secrets.conf` on the server.

Check / set it (PowerShell, API key in a user environment variable):
```powershell
$h = @{ Authorization = "Bearer $([Environment]::GetEnvironmentVariable('VAPI_PRIVATE_KEY','User'))" }
Invoke-RestMethod -Uri "https://api.vapi.ai/phone-number" -Headers $h |
  Select-Object name, sipUri, assistantId, @{n='authUser';e={$_.authentication.username}} | Format-Table -AutoSize

$body = @{ authentication = @{ realm = "sip.vapi.ai"; username = "your-sip-auth-user";
           password = [Environment]::GetEnvironmentVariable("VAPI_SIP_PASSWORD","User") } } | ConvertTo-Json -Depth 3
Invoke-RestMethod -Method Patch -Uri "https://api.vapi.ai/phone-number/<phone-number-id>" -Headers $h `
  -ContentType "application/json" -Body $body
```

Expected SIP exchange for every agent call: `INVITE` → `401` → `INVITE` with `Authorization` → `200`.
A `403` after the authenticated INVITE means wrong credentials or a URI that does not exist.

## Region and network

| Item | Value |
|---|---|
| Region | US (the EU region is only available with the Premier Success Package) |
| SIP host | `sip.vapi.ai`, UDP 5060 |
| Signalling IPs | `44.229.228.186`, `44.238.177.138` — firewall set `vapi4`, Kamailio `VAPI_NET` |
| Media IPs | dynamic in the US region → RTP is allowed by port range, not by IP |

The US region adds transatlantic round trips to every conversational turn. Measuring "last key press → first word of
the agent" is a planned test and the argument for a self-hosted EU pipeline (LiveKit) as a second route.

## Caller context

Asterisk sends the caller's number in `From` / `P-Asserted-Identity`, normalised to E.164 (`+48...`).
Vapi exposes it as `call.customer.number`; the agents use it to find orders, order status and complaints.

## Transfers (`transferCall` tool)

Each agent has a `transferCall` tool with SIP destinations `sip:<ext>@<PUBLIC_IP>` and
`transferPlan: blind-transfer, sipVerb: refer`.

| Destination | Result |
|---|---|
| `sip:human@<PUBLIC_IP>` | human agent (MicroSIP agent1); urgent / health topics / caller wants a person |
| `sip:lena@` / `alexander@` / `ola@` / `jan@` | another agent (wrong topic or language chosen in the IVR) |
| anything else | logged as unknown target, caller goes to the human |

With REFER the agent leaves the call after the transfer (Vapi sends BYE after the final NOTIFY), so the human
part of the call costs no Vapi minutes.
