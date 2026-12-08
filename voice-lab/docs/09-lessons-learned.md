# 09 — Lessons learned

Problems hit while building the lab, and what they taught. Most of them are the kind of detail that decides whether
an SBC / AI-voice integration works in production.

## Architecture decisions

| Decision | Reason |
|---|---|
| IVR in Asterisk, not in the AI | recorded prompts + DTMF are free and deterministic; Vapi minutes start only at the right agent |
| Transfers with SIP REFER (blind) | the AI leaves the call after the handover — no AI minutes for the human part |
| Media anchored in rtpengine | the SBC controls and sees all media; Asterisk has no public RTP ports; NAT for softphones |
| Asterisk on loopback only, behind Kamailio | edge/core separation like an enterprise SBC in front of a PBX |
| Human agent registers at Asterisk through the SBC (Path) | the PBX stays the registrar, the SBC handles NAT — the usual "SBC in front of PBX" pattern |
| Vapi as a SIP URI + digest auth, not a carrier trunk | simplest secure integration; one auth user for all agents |
| Host instead of laptop, public IP on the NIC | stable public endpoint, no CGNAT, no advertised-address workarounds |

## Problems and fixes

| # | Problem | Root cause | Fix |
|---|---|---|---|
| 1 | Vapi "EU region" not available | EU region requires the Premier plan; default is US | stay on US for now; plan a self-hosted EU pipeline (LiveKit) and measure the difference |
| 2 | rtpengine package not found on Debian 13 | not in trixie stable (open CVE there) | official Sipwise trixie `.deb`s from GitHub releases |
| 3 | `rtpengine-iptables` package missing | merged into `rtpengine-daemon` since 13.x | drop it from the install list |
| 4 | Install script stopped silently after a check | `cmd \| grep -q` under `set -o pipefail`: grep exits early, the producer gets SIGPIPE (141) | `grep ... >/dev/null`; same for `tr </dev/urandom \| head` |
| 5 | Client IP not detected | `who -m` returns nothing on Debian 13 | pass `TEST_IP=${SSH_CLIENT%% *}` |
| 6 | First apt run blocked | `unattended-upgrades` holds the dpkg lock on first boot | `DPkg::Lock::Timeout`; don't wait on process names (`unattended-upgrade-shutdown` never ends) |
| 7 | Carrier calls could have been rejected | Zadarma publishes more signalling subnets than the commonly quoted /22 | take the list from the carrier panel; keep SBC ACL and firewall in sync |
| 8 | Call to the registered agent not routed | for an initial request whose only Route is local, `loose_route()` returns -3 but sets `$du` from Path `;received` | test `isdsturiset()` instead of the return code |
| 9 | `420 Bad Extension` on REGISTER | Asterisk only accepts Path if the UA sent `Supported: path`; MicroSIP doesn't | SBC adds `Supported: path` before `add_path_received()` |
| 10 | Agent registrations attributed to the wrong endpoint | all requests come from 127.0.0.1 | `endpoint_identifier_order=username,ip` |
| 11 | Behind an SBC, `rewrite_contact=yes` would break the agent | Asterisk would store Kamailio's address | `rewrite_contact=no`, `force_rport=no`; NAT handled by the SBC |
| 12 | One agent always went to the human | the Vapi URI had been renamed (Olek → Jan); old URI answered 403; fallback hid it | explicit `VAPI_USER` per agent, clear warning in the log before the fallback |
| 13 | Dialplan change "not applied" | `sed -i` replaced the file (new inode); the single-file bind mount still showed the old one | write files in place or recreate/restart the container |
| 14 | No echo although everything looked fine | laptop microphone; server counters showed RTP both ways | read the counters first (rtpengine / `pjsip show channelstats`) before changing config |
| 15 | IVR read "die erste" for "die 1." | TTS treats digit + period as an ordinal | write digits as words in prompts |
| 16 | `chan_sip` grabbed port 5060 in the test environment | Ubuntu's Asterisk 20 still ships `chan_sip` | `noload chan_sip.so` (not present in Asterisk 21+) |
| 17 | After a REFER the test expected Asterisk to hang up the AI | RFC 5589: the transferor sends BYE after the final NOTIFY | correct expectation; Vapi does send BYE |

## Testing approach

- Kamailio routing tested with scripted SIP peers before touching the live server (`tests/kamailio_flows.py`: 12 flows —
  REGISTER relay with Path, call to the agent behind NAT, Vapi 401/digest/200, REFER, DID routing, rejected sources).
- End-to-end in a sandbox with real Kamailio + real Asterisk and simulated carrier / Vapi / softphone: IVR timeout path,
  digest verification, REFER → 202 → NOTIFY → BYE, human agent ringing via Path.
- Live tests in a fixed order: echo (media), one agent directly, agent → agent transfer, agent → human from a mobile, full IVR.

## Next steps
1. Outbound calls via Zadarma (`uac` auth in Kamailio) and caller-ID handling.
2. Topology hiding (`topoh`) and Homer/HEP capture from Kamailio and rtpengine.
3. SIPp load test and a latency table (key press → first word; US Vapi vs. EU self-hosted).
4. Second AI route: LiveKit (server + SIP + agent) in the EU behind the same SBC, routed by DID or IVR choice.
5. Move from Public Cloud trial to a VPS with the same scripts.
