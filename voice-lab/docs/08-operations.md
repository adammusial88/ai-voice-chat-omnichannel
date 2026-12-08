# 08 — Operations: install, update, monitor, troubleshoot

## Fresh install

On a Debian 13 host with a public IPv4 on the NIC (OVH Public Cloud or VPS), logged in as `debian` with an SSH key:

```bash
git clone <this repo> && cd <repo>
sudo bash scripts/01-bootstrap.sh                              # hardening, nftables, Docker
#   open a second SSH session to confirm you can still log in
sudo bash scripts/02-rtpengine.sh                              # asks for a reboot if a newer kernel was installed
sudo TEST_IP=${SSH_CLIENT%% *} bash scripts/03-voice-core.sh   # Kamailio + Asterisk; asks for the Vapi SIP password
sudo python3 scripts/make-prompts.py                           # ElevenLabs key + voice IDs
```
`03-voice-core.sh` prints the MicroSIP password for `agent1` (generated) — note it.

Outside the server:
1. Zadarma: number → External server (SIP URI) `48221234567@<PUBLIC_IP>`.
2. Vapi: SIP digest auth on all agent URIs; `transferCall` destinations `sip:<ext>@<PUBLIC_IP>` (see [05-vapi.md](05-vapi.md)).
3. MicroSIP: account server/domain `<PUBLIC_IP>`, user `agent1`, UDP, codecs G.711 A-law/µ-law, no ICE/STUN/SRTP.

## Updating the configuration

`03-voice-core.sh` is install **and** update: edit the configs embedded in the script (or in `config/` and rebuild),
then run it again. It keeps the existing passwords and home IP, backs up `/opt/voice-lab` to
`/opt/voice-lab-backup-<date>.tar.gz`, checks the Kamailio config before switching, and prints a rollback command.

Small changes directly on the server:

| Change | How |
|---|---|
| Dialplan | edit `/opt/voice-lab/asterisk/extensions.conf` in place, then `docker exec asterisk asterisk -rx "dialplan reload"` |
| PJSIP | edit in place, then `docker exec asterisk asterisk -rx "module reload res_pjsip.so"` |
| Kamailio | edit, `sudo kamailio -c -f /opt/voice-lab/kamailio/kamailio.cfg`, `sudo systemctl restart kamailio` |
| Home IP changed | `sudo TEST_IP=<new ip> bash scripts/03-voice-core.sh` |
| New agent | add an extension block in `[ffp-ai]` (`AGENT`, `VAPI_USER`), a transfer alias in `[ffp-transfer]`, a menu entry |
| Prompts | edit texts in `make-prompts.py`, run it again (no restart needed) |

Do not use `sed -i` on files that are bind-mounted into the Asterisk container (new inode, container keeps the old
file); if it happens, `docker restart asterisk` re-reads them.

## Health checks

```bash
systemctl is-active kamailio rtpengine-daemon nftables fail2ban docker
sudo kamcmd dispatcher.list | grep -E 'URI|FLAGS'          # FLAGS: AP
docker exec asterisk asterisk -rx "pjsip show contacts"     # agent1 Avail
sudo rtpengine-ctl list totals
sudo nft list ruleset | grep -E 'set |elements|counter'
```

## Watching calls

| Tool | Command | Shows |
|---|---|---|
| sngrep | `sudo sngrep -d any port 5060 or port 5080` | live SIP on both legs; Enter = ladder, F2 = raw / save pcap |
| Kamailio log | `sudo journalctl -u kamailio -f` | routing decisions, rejected sources, failures |
| Asterisk console | `docker exec -it asterisk asterisk -rvvv`, `pjsip set logger on` | dialplan execution, SIP |
| RTP stats | `docker exec asterisk asterisk -rx "pjsip show channelstats"` | packets, loss, jitter per call |
| rtpengine | `sudo rtpengine-ctl list sessions all` | media legs and counters |

## Test extensions (MicroSIP as agent1)

| Dial | Result |
|---|---|
| 600 | beep + echo (media check) |
| 100 | full IVR without using the carrier |
| 811 / 812 / 813 / 814 | Lena / Alexander / Ola / Jan directly |
| 700–704 | record language menu / topic DE / topic PL / notice / callback |

## Troubleshooting

| Symptom | Likely cause | Check / fix |
|---|---|---|
| Call from mobile not arriving | Zadarma forwarding or source subnet | `journalctl -u kamailio` for `Rejected ... unknown source`; Zadarma panel |
| `403` from SBC | source not in CARRIER_NET / TEST_IP / VAPI_NET | update lists in Kamailio and nftables sets |
| MicroSIP `403 Registration not allowed` | home IP changed | rerun `03-voice-core.sh` with new `TEST_IP` |
| MicroSIP `420 Bad Extension` | Path without `Supported: path` | Kamailio adds it — config not loaded? |
| Agent rings the human instead of answering | Vapi `403` / `404` for that agent | `journalctl -u kamailio \| grep failed`; check URI and auth in Vapi; `docker logs asterisk \| grep "VAPI agent"` |
| Human agent busy (`486`) in tests | testing from the same MicroSIP that should ring | test the human path from a mobile |
| Connected, no audio | microphone / speaker on the PC, or firewall | `pjsip show channelstats` and `rtpengine-ctl list sessions <id>`: counters rising both ways = server fine |
| IVR plays only beeps | prompts missing | `ls /opt/voice-lab/asterisk/sounds`, run `make-prompts.py` |
| IVR says "erste / pierwszy" | digits with a period in the prompt text | write numbers as words |
| Script exits silently right after a prompt | `pipefail` + SIGPIPE (`grep -q`, `head`) | fixed in the scripts; pattern to avoid |

## Backups and rollback
`03-voice-core.sh` creates `/opt/voice-lab-backup-<timestamp>.tar.gz` (without prompts) on every run:
```bash
sudo tar -xzf /opt/voice-lab-backup-<timestamp>.tar.gz -C /opt
cd /opt/voice-lab && docker compose up -d --force-recreate && sudo systemctl restart kamailio
```
Secrets are inside the backup — keep backups on the server or encrypted.

## Moving to another host
Run the three scripts on the new host, run `make-prompts.py` (or copy `asterisk/sounds/`), then change the IP in the
Zadarma forwarding and in the agents' `transferCall` destinations in Vapi.
