# 06 — Zadarma: carrier and phone number

| Item | Value |
|---|---|
| Number | +48 22 123 45 67 (Warsaw geographic number, 1 channel) |
| Plan | Standard (no subscription); number about 4 USD / month |
| Verification | ID document + Warsaw address (required for local Polish numbers) |
| Forwarding | Settings → Virtual phone numbers → ⚙ → External server (SIP URI): `48221234567@<PUBLIC_IP>` |
| Signalling to us | from `sipurifr.zadarma.com` (Frankfurt) / `sipuriny.zadarma.com` |
| Subnets to allow | `185.45.152.0/24`, `185.45.154.0/24`, `185.45.155.0/24` (covered by `185.45.152.0/22`), `195.122.19.0/27`, `31.31.222.192/27`, `15.235.128.64/28` |
| Codec | G.711 A-law (PCMA) end to end on the carrier leg |
| DTMF | RFC 4733 (telephone-event), passed through rtpengine |

The subnet list comes from the Zadarma panel (External server settings). It is longer than the range usually quoted
(`185.45.152.0/22`); the extra subnets were added to Kamailio (`CARRIER_NET`) and the firewall (`zadarma4`) before
the first live call.

## Costs

| Item | Cost |
|---|---|
| Incoming calls delivered over the internet (SIP URI) | free |
| Number | ~4 USD / month (yearly prepay cheaper) |
| Forwarding to a phone number | charged as an outgoing call — avoided: human handover stays inside Asterisk |
| Outgoing calls (not built yet) | per-minute tariff |

## Checks

- Zadarma call history: incoming SIP URI calls should show 0 cost.
- Server: `sudo journalctl -u kamailio -f` shows `INVITE src=zadarma ...` for every call; a `Rejected ... unknown
  source` line means Zadarma used an address outside the allowed subnets.
- `sudo nft list ruleset | grep counter` — a growing drop counter during a call points at the firewall.
