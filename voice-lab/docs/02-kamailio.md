# 02 — Kamailio: the SBC

Kamailio 6.0.9 runs natively on the host (package from `deb.kamailio.org/kamailio60`), started by systemd with
`/opt/voice-lab/kamailio/kamailio.cfg` (set in `/etc/default/kamailio.d/voice-lab`, 128 MB shared / 16 MB private memory).
Config: [`config/kamailio/kamailio.cfg`](../config/kamailio/kamailio.cfg).

It is a **stateful proxy with SBC behaviour**: it never answers calls itself, but it decides who may talk to whom,
anchors every media stream in rtpengine, hides the core behind loopback and fixes NAT for softphones.

## Sockets

| Socket | Side | Used for |
|---|---|---|
| `udp:<PUBLIC_IP>:5060`, `tcp:<PUBLIC_IP>:5060` | edge | Zadarma, Vapi, agent softphone |
| `udp:127.0.0.1:5060` | core | Asterisk (`127.0.0.1:5080`) |

Crossing from one socket to the other is explicit (`force_send_socket`), and `record_route()` then inserts a
**double Record-Route** (one per socket), so in-dialog requests from either side find the way through the SBC.

## Source classification (`route[CLASSIFY]`)

Every new request is classified by source IP before anything else is done. Unknown sources get `403` and a log line.

| Class | Match | Allowed to |
|---|---|---|
| `edge` / peer `zadarma` | `CARRIER_NET` = `185.45.152.0/22, 195.122.19.0/27, 31.31.222.192/27, 15.235.128.64/28` | call into the core |
| `edge` / peer `test` | `TEST_IP` (home IP of the agent PC) | call into the core, REGISTER |
| `vapi` | `VAPI_NET` = `44.229.228.186/32, 44.238.177.138/32` | in-dialog only; new INVITEs → `403` (transfers use REFER) |
| `core` | `127.0.0.1:5080` | call Vapi, call the registered agent |

The same lists exist in the firewall (`zadarma4`, `siptest4`, `vapi4`) — defence in depth.

## Request processing

```mermaid
flowchart TD
    A["request"] --> B["REQINIT: max-forwards, scanner UA drop,<br/>pike flood check, sanity check"]
    B --> C["NATDETECT: force_rport,<br/>contact alias for NATed UAs"]
    C --> D{"OPTIONS to SBC?"}
    D -- yes --> D1["200 OK"]
    D -- no --> E{"has To-tag?"}
    E -- yes --> W["WITHINDLG: loose_route,<br/>rtpengine on SDP / BYE, relay"]
    E -- no --> F["retransmission check,<br/>allowed methods"]
    F --> G["CLASSIFY"]
    G -- core --> H["FROM_CORE"]
    G -- REGISTER from test --> I["REGISTRAR_RELAY"]
    G -- vapi --> J["403"]
    G -- edge --> K["record_route + TO_CORE"]
    H -- "R-URI host sip.vapi.ai" --> H1["to Vapi via edge socket"]
    H -- "Route from Path" --> H2["to agent softphone"]
    H -- other --> H3["403 outbound not enabled"]
```

### Edge → core (`route[TO_CORE]`)
- Strips a leading `+` from the called number (`+48221234567` → `48221234567`).
- Destination from **dispatcher** set 1 (`sip:127.0.0.1:5080`, socket `udp:127.0.0.1:5060`).
  Dispatcher sends `OPTIONS` every 15 s; 2 failures mark Asterisk inactive → new calls get `503`.
  `kamcmd dispatcher.list` shows `FLAGS: AP` (active, probing) when healthy.
- rtpengine direction `pub → lo`.

### Core → Vapi (`route[FROM_CORE]`, R-URI host `sip.vapi.ai`)
- Asterisk dials `sip:<agent>@sip.vapi.ai` with `outbound_proxy` = Kamailio, so the INVITE arrives with a
  `Route: <sip:127.0.0.1:5060;lr>`; Kamailio removes it, adds Record-Route and sends via the public socket.
- Vapi answers the first INVITE with **401**; Kamailio relays it back, Asterisk re-sends with digest credentials.
  (The 401 shows up in the log as `INVITE to ... failed: 401 Unauthorized` — that is normal.)
- rtpengine direction `lo → pub`.

### Agent softphone registration (`route[REGISTRAR_RELAY]`)
The human agent (MicroSIP, user `agent1`) sits behind home NAT; Asterisk is the registrar, Kamailio relays.
1. Only `TEST_IP` may register.
2. If the UA did not send `Supported: path`, Kamailio adds it — Asterisk otherwise rejects Path with
   `420 Bad Extension` ("Invalid modifications made to REGISTER request by intervening proxy").
3. `add_path_received()` inserts `Path: <sip:127.0.0.1;lr;received=sip:<home-ip>:<port>>`.
4. Asterisk stores the contact **and the Path** (`support_path=yes`).

### Core → agent softphone
Asterisk sends the INVITE (and qualify OPTIONS) with the stored Path as `Route`. For an initial request whose only
Route is local, `loose_route()` returns **-3**, but it still sets `$du` from the Path's `received` parameter
(`modparam("path","use_received",1)`). The config therefore checks `isdsturiset()` instead of the return code.
The reply's SDP carries the softphone's private address, so rtpengine gets `SIP-source-address` for that answer.

### In-dialog requests (`route[WITHINDLG]`)
`loose_route()` + relay for BYE, re-INVITE, ACK, **REFER**, NOTIFY. rtpengine is updated for SDP and deleted on BYE.
`handle_ruri_alias()` restores the real contact of NATed endpoints (alias added by `set_contact_alias()`).

## rtpengine control

| Hook | What |
|---|---|
| `branch_route[MANAGE_BRANCH]` | offer: `$avp(rtpdir)` + `replace-origin replace-session-connection ICE=remove RTP/AVP` (+ `SIP-source-address` for NATed callers) |
| `onreply_route[MANAGE_REPLY]` | answer with the same flags; `fix_nated_contact()` for NATed replies |
| `failure_route[MANAGE_FAILURE]` | `rtpengine_delete()`, log `$T_reply_code` |

Directions per leg:

| Leg | Flags |
|---|---|
| Zadarma / softphone → Asterisk | `direction=pub direction=lo` |
| Asterisk → Vapi | `direction=lo direction=pub` |
| Asterisk → agent softphone | `direction=lo direction=pub`, answer with `SIP-source-address` |

`$avp` (not `$var`) is used for the direction because branch and failure routes may run in another process.

## Protection

| Mechanism | Setting |
|---|---|
| `pike` | 30 requests / 2 s per source (loopback exempt), blocked sources logged as `PIKE blocked` |
| Scanner filter | drop User-Agents `friendly-scanner\|sipcli\|sipvicious\|VaxSIPUserAgent\|pplsip\|sundayddr` |
| `sanity_check` | malformed requests dropped |
| `maxfwd` | 10 hops |
| Headers | `server_signature=no`, `User-Agent/Server: voice-lab-sbc` |
| Method filter | `INVITE ACK BYE CANCEL OPTIONS REGISTER NOTIFY` out of dialog, else `405` |

Not yet enabled: topology hiding (`topoh`) — Asterisk's loopback Contact is visible to Vapi (harmless, the
Record-Route keeps Vapi talking to the SBC). Planned together with Homer/HEP.

## Useful commands

```bash
sudo journalctl -u kamailio -f                         # script log (INVITE src=..., Core -> Vapi agent ..., failures)
sudo kamcmd dispatcher.list                            # core health (FLAGS AP)
sudo kamcmd core.uptime
sudo kamailio -c -f /opt/voice-lab/kamailio/kamailio.cfg   # syntax check
sudo sngrep -d any port 5060 or port 5080              # live SIP, both edge and loopback legs
```

Log lines to know:

| Line | Meaning |
|---|---|
| `INVITE src=zadarma from=... to=48221234567@...` | carrier call accepted |
| `Core -> Vapi agent your-prefix-ola from=+48...` | Asterisk dials an agent |
| `INVITE to your-prefix-...@sip.vapi.ai failed: 401` | normal digest challenge |
| `... failed: 403 Forbidden (target=vapi)` | Vapi rejected the credentials or the URI does not exist |
| `REFER from ... to <sip:human@...>` | an agent transfers the call |
| `Rejected INVITE from unknown source x.x.x.x` | source not in any list |
