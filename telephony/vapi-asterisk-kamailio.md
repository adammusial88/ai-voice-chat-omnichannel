# Voice lab -> Vapi: one number, two-level IVR, four AI agents, transfer to a human

```
Phone -> Zadarma DID <YOUR_DID> -> Kamailio (SBC, rtpengine) -> Asterisk
  Asterisk: recording/AI notice -> level 1 language (1 Deutsch / 2 Polski) -> level 2 topic (1 order / 2 problem/complaint)
     DE 1 -> sip:your-prefix-lena@sip.vapi.ai       Lena       (Berlin, EUR, orders)
     DE 2 -> sip:your-prefix-alexander@sip.vapi.ai  Alexander  (Berlin, EUR, problems + complaints)
     PL 1 -> sip:your-prefix-ola@sip.vapi.ai        Ola        (Warszawa, PLN, orders)
     PL 2 -> sip:your-prefix-jan@sip.vapi.ai       Jan       (Warszawa, PLN, problems + complaints)
  Agent -> SIP REFER -> Asterisk context ffp-transfer:
     human      -> MicroSIP (PJSIP endpoint agent1)   urgent / health / caller wants a person
     lena|ola|alexander|jan -> the other AI agent    wrong topic chosen in the IVR
```
Why the menu is in Asterisk and not in the AI: recorded prompts + DTMF cost nothing and are deterministic;
Vapi minutes start only at the right agent. With REFER, Vapi leaves the call at transfer -> the human part costs no Vapi minutes.

## Vapi side (created via API, 2026-12-07)
| Agent | SIP URI | Vapi phone-number id | Assistant id |
|---|---|---|---|
| Lena (DE, orders) | `sip:your-prefix-lena@sip.vapi.ai` | LENA_SIP_NUMBER_ID | LENA_ASSISTANT_ID |
| Alexander (DE, service) | `sip:your-prefix-alexander@sip.vapi.ai` | ALEXANDER_SIP_NUMBER_ID | ALEXANDER_ASSISTANT_ID |
| Ola (PL, orders) | `sip:your-prefix-ola@sip.vapi.ai` | OLA_SIP_NUMBER_ID | OLA_ASSISTANT_ID |
| Jan (PL, service) | `sip:your-prefix-jan@sip.vapi.ai` | JAN_SIP_NUMBER_ID | JAN_ASSISTANT_ID |

- Inbound digest auth on all four URIs: username `your-sip-auth-user`, realm `sip.vapi.ai`,
  password = Windows User env var `VAPI_SIP_PASSWORD` (never in git). Without auth anyone knowing the URI could call and burn credit.
- Vapi region: US (EU = Premier plan only). Signalling IPs (US): 44.229.228.186, 44.238.177.138 (https://docs.vapi.ai/advanced/sip/sip-networking).
  US media (RTP) source IPs are dynamic -> keep the RTP range open (already the case: udp 10000-20000).
- Cost: same per-minute price as dashboard test calls; no Vapi number fee.
- The caller's number (From) is passed to Vapi -> `call.customer.number` -> order phone, order_status and complaints by caller id.
- Transfers: each agent has Vapi's `transferCall` tool with SIP destinations `sip:<ext>@pbx.example.com`,
  `transferPlan = blind-transfer + sipVerb refer` (https://docs.vapi.ai/tools/transfer-call/blind-transfer).
  Vapi sends an in-dialog REFER; Asterisk performs the blind transfer of the caller to `<ext>` in `TRANSFER_CONTEXT`.

## 1. nftables
Allow SIP from Vapi's signalling IPs (in-dialog requests such as BYE and REFER come from Vapi):
```
# add to the SIP allow set next to Zadarma 185.45.152.0/22 and siptest4
44.229.228.186, 44.238.177.138
```
Remember: restarting nftables flushes Docker/rtpengine/fail2ban rules -> restart those too.

## 2. Kamailio: route Asterisk -> Vapi
Today Asterisk -> outside returns 403. Add a branch for requests from Asterisk whose R-URI host is sip.vapi.ai
(adapt names to your config: source classification, rtpengine flags as for the Zadarma leg, but reversed):
```
# in request_route, after source classification, for requests FROM asterisk:
if ($var(src) == "asterisk" && $rd == "sip.vapi.ai") {
    record_route();
    rtpengine_manage("direction=lo direction=pub replace-origin replace-session-connection ICE=remove RTP/AVP");
    $du = "sip:sip.vapi.ai:5060;transport=udp";   # or TLS 5061 later (sips + SRTP)
    t_on_reply("VAPI_REPLY");
    t_relay();
    exit;
}
onreply_route[VAPI_REPLY] {
    if (has_body("application/sdp")) rtpengine_manage("direction=pub direction=lo replace-origin replace-session-connection");
}
```
- 401/407 challenges from Vapi are relayed back to Asterisk unchanged; Asterisk answers them (outbound_auth below).
- In-dialog requests from Vapi (BYE, re-INVITE, **REFER**) must be accepted from the two Vapi IPs and follow the
  Record-Route (loose_route) to Asterisk. REFER has no SDP -> no rtpengine call for it.

## 3. Asterisk: pjsip.conf
```
[vapi-auth]
type=auth
auth_type=userpass
username=your-sip-auth-user
password=<VAPI_SIP_PASSWORD>          ; copy from the Windows env var, keep this file out of git
realm=sip.vapi.ai

[vapi]
type=endpoint
context=from-vapi                      ; nothing should arrive here as a new call; safe empty context
disallow=all
allow=ulaw,alaw
outbound_auth=vapi-auth
outbound_proxy=sip:127.0.0.1:5060\;lr   ; Kamailio (use the address Kamailio listens on for Asterisk)
from_domain=pbx.example.com
direct_media=no
rtp_symmetric=yes
dtmf_mode=rfc4733
send_pai=yes
trust_id_outbound=yes                  ; pass the caller's number on to Vapi
allow_transfer=yes                     ; accept Vapi's REFER (default yes, explicit for clarity)

[vapi-aor]
type=aor
contact=sip:sip.vapi.ai

; The human agent: MicroSIP must REGISTER (today it calls without an account).
[agent1]
type=endpoint
context=internal-test
disallow=all
allow=alaw,ulaw
auth=agent1-auth
aors=agent1
direct_media=no
rtp_symmetric=yes
force_rport=yes
rewrite_contact=yes

[agent1-auth]
type=auth
auth_type=userpass
username=agent1
password=<choose a strong one>

[agent1]
type=aor
max_contacts=1
remove_existing=yes
qualify_frequency=30
```
MicroSIP account: SIP server / domain `pbx.example.com`, user `agent1`, the password above.
If Kamailio is in front of Asterisk for REGISTER too, it must relay REGISTER from the laptop to Asterisk (or be the registrar
and route `agent1` calls to the laptop). Check with `pjsip show contacts` -> agent1 must show "Avail".

## 4. Asterisk: extensions.conf
```
[from-zadarma]                         ; context your DID currently lands in (today: beep + Echo)
exten => _X.,1,Goto(s,1)               ; any DID -> IVR
exten => s,1,NoOp(FitFoodPrep IVR, caller ${CALLERID(num)})
 same => n,Answer()
 same => n,Playback(custom/ffp-notice)              ; "KI-Assistent, Gespräch wird zur Qualitätssicherung verarbeitet" DE+PL (GDPR/§201 StGB)
 same => n,Set(TIMEOUT(response)=6)
 same => n(menu),Background(custom/ffp-language-menu)   ; "Für Deutsch drücken Sie die 1. Po polsku wciśnij 2."
 same => n,WaitExten(6)
 same => n,Goto(t,1)
exten => 1,1,Goto(ffp-de,s,1)
exten => 2,1,Goto(ffp-pl,s,1)
exten => t,1,Goto(ffp-pl,s,1)          ; no input -> Polish menu (Polish number); change if preferred
exten => i,1,Playback(beep)
 same => n,Goto(s,menu)

[ffp-de]                               ; level 2, German
exten => s,1,Background(custom/ffp-topic-de)       ; "Für eine Bestellung drücken Sie die 1. Bei Problemen mit einer Lieferung oder einer Reklamation die 2."
 same => n,WaitExten(6)
 same => n,Goto(1,1)                   ; no input -> orders
exten => 1,1,Goto(ffp-ai,lena,1)
exten => 2,1,Goto(ffp-ai,alexander,1)
exten => i,1,Goto(s,1)

[ffp-pl]                               ; level 2, Polish
exten => s,1,Background(custom/ffp-topic-pl)       ; "Aby złożyć zamówienie, wciśnij 1. W sprawie problemu z dostawą lub reklamacji wciśnij 2."
 same => n,WaitExten(6)
 same => n,Goto(1,1)
exten => 1,1,Goto(ffp-ai,ola,1)
exten => 2,1,Goto(ffp-ai,jan,1)
exten => i,1,Goto(s,1)

[ffp-ai]
; __TRANSFER_CONTEXT (inherited by the Vapi channel): where Asterisk looks up the REFER target (Refer-To user part).
exten => lena,1,Set(__TRANSFER_CONTEXT=ffp-transfer)
 same => n,Dial(PJSIP/vapi/sip:your-prefix-lena@sip.vapi.ai,60)
 same => n,Hangup()
exten => alexander,1,Set(__TRANSFER_CONTEXT=ffp-transfer)
 same => n,Dial(PJSIP/vapi/sip:your-prefix-alexander@sip.vapi.ai,60)
 same => n,Hangup()
exten => ola,1,Set(__TRANSFER_CONTEXT=ffp-transfer)
 same => n,Dial(PJSIP/vapi/sip:your-prefix-ola@sip.vapi.ai,60)
 same => n,Hangup()
exten => jan,1,Set(__TRANSFER_CONTEXT=ffp-transfer)
 same => n,Dial(PJSIP/vapi/sip:your-prefix-jan@sip.vapi.ai,60)
 same => n,Hangup()

[ffp-transfer]                         ; targets of Vapi's REFER (sip:<ext>@pbx.example.com)
exten => human,1,NoOp(AI -> human, caller ${CALLERID(num)})
 same => n,Dial(PJSIP/agent1,25,m)     ; ring MicroSIP, music on hold for the caller meanwhile
 same => n,Playback(custom/ffp-callback)   ; not answered: "Kollegin ruft Sie zurück / konsultantka oddzwoni" (ticket already exists in HubSpot)
 same => n,Hangup()
exten => lena,1,Goto(ffp-ai,lena,1)
exten => alexander,1,Goto(ffp-ai,alexander,1)
exten => ola,1,Goto(ffp-ai,ola,1)
exten => jan,1,Goto(ffp-ai,jan,1)

; Record prompts yourself: call 700/701/702/703/704 from MicroSIP, speak after the beep, press # to finish.
[internal-test]                        ; context of your softphone (today: 600 echo)
exten => 700,1,Set(P=ffp-language-menu)
 same => n,Goto(rec,1)
exten => 701,1,Set(P=ffp-topic-de)
 same => n,Goto(rec,1)
exten => 702,1,Set(P=ffp-topic-pl)
 same => n,Goto(rec,1)
exten => 703,1,Set(P=ffp-notice)
 same => n,Goto(rec,1)
exten => 704,1,Set(P=ffp-callback)
 same => n,Goto(rec,1)
exten => rec,1,Answer()
 same => n,Record(custom/${P}.wav,3,20,k)
 same => n,Playback(custom/${P})
 same => n,Hangup()
exten => 811,1,Goto(ffp-ai,lena,1)    ; direct tests without IVR
exten => 812,1,Goto(ffp-ai,alexander,1)
exten => 813,1,Goto(ffp-ai,ola,1)
exten => 814,1,Goto(ffp-ai,jan,1)
```
Tip: prompts can also be generated with the agents' ElevenLabs voices and converted with
`sox in.mp3 -r 8000 -c 1 <name>.wav` into /var/lib/asterisk/sounds/custom/.

Prompt texts (suggestion):
- ffp-notice: „Willkommen bei FitFoodPrep. Sie sprechen gleich mit einem KI-Assistenten; das Gespräch wird zur Bearbeitung Ihres Anliegens verarbeitet. Witamy w FitFoodPrep. Za chwilę połączymy z asystentem AI; rozmowa jest przetwarzana w celu obsługi zgłoszenia.”
- ffp-language-menu: „Für Deutsch drücken Sie die 1. Po polsku wciśnij 2.”
- ffp-topic-de: „Für eine Bestellung drücken Sie die 1. Bei Problemen mit einer Lieferung oder einer Reklamation drücken Sie die 2.”
- ffp-topic-pl: „Aby złożyć zamówienie, wciśnij 1. W sprawie problemu z dostawą lub reklamacji wciśnij 2.”
- ffp-callback: „Leider ist gerade niemand frei. Eine Kollegin ruft Sie zurück. Niestety wszyscy konsultanci są zajęci. Oddzwonimy.”

## 5. Test order
1. MicroSIP -> 811 (Lena directly, no IVR). Watch `journalctl -u kamailio -f` and `asterisk -rvvv` (`pjsip set logger on`):
   expect INVITE -> 401 -> INVITE with auth -> 200.
2. 812 -> tell Alexander "ich möchte bestellen" -> he transfers to Lena: expect REFER from Vapi -> 202 Accepted -> NOTIFY,
   then a new INVITE to Lena.
3. Register MicroSIP as agent1 (second account or second softphone), call 812 from a mobile via the DID, report a
   health issue -> transfer to `human` rings MicroSIP.
4. Full path via the DID: notice -> language -> topic -> agent.
5. Measure: time from the last key press to the agent's first word (US region) -> slide "why self-hosted EU (LiveKit) next".
