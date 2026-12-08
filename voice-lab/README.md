# FitFoodPrep Voice Lab — SBC + IVR + AI voice agents

A self-built, carrier-grade style voice stack in front of four AI voice agents.
A caller dials a Polish number, passes a bilingual IVR, talks to an AI agent (Vapi) for orders or complaints,
and can be handed over to a human agent or to another AI agent with a standard SIP REFER.

Built as a portfolio project for AI Voice / Solutions Engineer roles: it shows the telephony layer that an
integrator puts between a carrier, an enterprise PBX and an AI voice platform — not just the bot itself.

```mermaid
flowchart LR
    Caller(("Caller<br/>mobile / PSTN")) --> Z["Zadarma<br/>DID +48 22 123 45 67<br/>Frankfurt"]
    Z -- "SIP / RTP" --> K

    subgraph OVH["OVH Public Cloud — Warsaw (Debian 13)"]
        K["Kamailio 6.0<br/>SBC / edge proxy"] <-- "ng control" --> R["rtpengine<br/>kernel RTP relay"]
        K -- "SIP loopback" --> A["Asterisk 22<br/>IVR + transfers<br/>Docker"]
        R -- "RTP loopback" --> A
    end

    K -- "SIP + digest auth" --> V["Vapi US<br/>sip.vapi.ai"]
    R -- RTP --> V
    V --- L["Lena · DE orders"]
    V --- AL["Alexander · DE service"]
    V --- O["Ola · PL orders"]
    V --- J["Jan · PL service"]
    H["Human agent<br/>MicroSIP agent1"] -- "REGISTER via SBC (Path)" --> K
```

## What it does

| Step | What happens | Where |
|---|---|---|
| 1 | Caller dials **+48 22 123 45 67**; Zadarma forwards the call to the SBC (SIP URI) | Zadarma → Kamailio |
| 2 | SBC checks the source, anchors media in rtpengine, sends the call to the core | Kamailio + rtpengine |
| 3 | IVR: AI/recording notice → **1 Deutsch / 2 Polski** → **1 order / 2 problem or complaint** | Asterisk |
| 4 | Asterisk dials the chosen Vapi agent; the SBC relays it, Asterisk answers the digest challenge | Asterisk → Kamailio → Vapi |
| 5 | Agent handles the request (caller number passed as E.164 for order lookup) | Vapi |
| 6 | Agent transfers with **SIP REFER** (blind): to a human (`human`) or to another agent | Vapi → Kamailio → Asterisk |
| 7 | Human agent's softphone rings — registered through the SBC behind home NAT | Asterisk → Kamailio → MicroSIP |

Fallbacks: AI agent unreachable → human; human doesn't answer → "we'll call you back" prompt.

## Components

| Component | Version / source | Role |
|---|---|---|
| OVH Public Cloud `d2-8` | 4 vCPU, 8 GB, Warsaw, Debian 13 "trixie" | Host, public IPv4 directly on the NIC (no NAT) |
| Kamailio | 6.0.9 (deb.kamailio.org) | SBC: ACLs, flood protection, NAT handling, routing, REGISTER relay with Path, rtpengine control |
| rtpengine | Sipwise mr13.5 (GitHub trixie .debs) | Media relay with in-kernel forwarding (`xt_RTPENGINE`), bridges public ↔ loopback |
| Asterisk | 22 certified (`andrius/asterisk:22-cert`) | IVR, Vapi trunk with digest auth, REFER handling, human agent registrar |
| Zadarma | Warsaw DID, SIP URI forwarding | Carrier (incoming calls via SIP are free) |
| Vapi | US region | Four AI voice agents (Deepgram · Groq · ElevenLabs) |
| ElevenLabs | Text-to-speech API | IVR prompts (`make-prompts.py`) |
| nftables, fail2ban, Docker | Debian 13 | Firewall, SSH protection, container runtime |

## Repository layout

```
README.md
docs/
  01-infrastructure.md      OVH instance, OS hardening, firewall, ports
  02-kamailio.md            SBC design and routing logic
  03-rtpengine.md           media relay, kernel forwarding, interfaces
  04-asterisk.md            endpoints, IVR dialplan, transfers, prompts
  05-vapi.md                agents, SIP URIs, auth, transfers
  06-zadarma.md             DID, forwarding, carrier subnets, costs
  07-call-flows.md          SIP ladder diagrams of the main scenarios
  08-operations.md          install, update, monitoring, troubleshooting
  09-lessons-learned.md     problems hit during the build and how they were solved
config/                     reference copies of every config (placeholders instead of IPs / secrets)
scripts/
  01-bootstrap.sh           OS hardening, nftables, Docker, UDP tuning
  02-rtpengine.sh           rtpengine + kernel module
  03-voice-core.sh          Kamailio + Asterisk (install = update), all configs embedded
  make-prompts.py           IVR prompts via ElevenLabs
tests/
  kamailio_flows.py         12 SIP flow tests against the Kamailio config (fake carrier / Vapi / Asterisk / softphone)
```

## Quick start (fresh Debian 13 host with a public IPv4)

```bash
sudo bash scripts/01-bootstrap.sh
sudo bash scripts/02-rtpengine.sh            # reboot first if it asks
sudo TEST_IP=${SSH_CLIENT%% *} bash scripts/03-voice-core.sh
sudo python3 scripts/make-prompts.py
```
Then point the Zadarma number to `48221234567@<PUBLIC_IP>` and register MicroSIP as `agent1`.
Details: [docs/08-operations.md](docs/08-operations.md).

## Placeholders used in this repository

| Placeholder | Meaning |
|---|---|
| `<PUBLIC_IP>` / `__PUBLIC_IP__` | Public IPv4 of the server (filled in by the scripts) |
| `<HOME_IP>` / `__TEST_IP__` | Public IP of the PC with the agent softphone |
| `__JAN_USER__` | User part of Jan's Vapi SIP URI (default `your-prefix-jan`) |
| `48221234567` / `+48 22 123 45 67` | Example DID — replace with your carrier number |
| `your-prefix-<agent>`, `your-sip-auth-user` | Your Vapi SIP URIs and the digest username set on them |
| `pjsip-secrets.conf` | Generated on the server, never committed (`.gitignore`) |

## Status (December 2026)

- Working end to end: mobile → DID → IVR → all four agents; agent-to-agent and agent-to-human transfers; human agent behind NAT.
- Verified in a sandbox with real Kamailio + Asterisk and simulated peers (see `tests/`), then on the live server.
- Next: outbound calls via Zadarma, topology hiding (topoh), Homer/HEP capture, SIPp load test, latency
  measurements, and a self-hosted EU voice pipeline (LiveKit) as a second AI route behind the same SBC.
