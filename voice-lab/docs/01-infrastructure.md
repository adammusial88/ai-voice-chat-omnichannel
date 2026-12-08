# 01 — Infrastructure: OVH Public Cloud host

## Instance

| Setting | Value | Why |
|---|---|---|
| Provider / product | OVH Public Cloud (OpenStack) | Hourly billing; first month on the `FREETRIAL` credit |
| Flavor | `d2-8`: 4 vCore, 8 GB RAM, 50 GB, 500 Mbit/s public | Room for Kamailio, rtpengine, Asterisk and later Homer / LiveKit |
| Region | Warsaw (`waw1`) | Close to the users; ~21 ms to Zadarma's SIP balancer in Frankfurt |
| Image | Debian 13 "trixie", kernel `6.12.x-cloud-amd64` | Current stable; `cloud` kernel needs matching headers for DKMS |
| Network | Public mode (Ext-Net), basic public IP on the NIC; no private network, no gateway | rtpengine and Kamailio without NAT — no advertised-address tricks |
| Virtualisation | KVM (`systemd-detect-virt` = `kvm`) | Kernel modules (rtpengine `xt_RTPENGINE`) can be loaded |
| Login | `debian` user, Ed25519 key with passphrase | Root login and passwords disabled |

Cost note: `d2-8` is about 0.16 PLN net per hour (~117 PLN/month). The plan is to move the identical stack to an OVH VPS-2
(4 vCore / 8 GB, ~43 PLN gross/month) when the trial credit ends — all configuration is in the scripts, so a move is
`01 → 02 → 03` on the new host plus changing the IP in Zadarma and Vapi.

Route to the carrier (`mtr sip.zadarma.com` from the server): Warsaw → Frankfurt (DE-CIX) → `sipbalancer-3.fr.zadarma.com`,
~21 ms RTT, 0 % loss, 1.7 ms jitter.

## Base hardening — `scripts/01-bootstrap.sh`

| Area | Setting |
|---|---|
| Updates | `full-upgrade`, `unattended-upgrades` daily; apt waits up to 15 min for the dpkg lock (first boot) |
| SSH (`/etc/ssh/sshd_config.d/99-hardening.conf`) | `PermitRootLogin no`, `PasswordAuthentication no`, `AllowUsers debian`, `MaxAuthTries 3`, `LoginGraceTime 30` |
| fail2ban (`/etc/fail2ban/jail.local`) | `sshd` jail, systemd backend, 5 failures / 10 min → 1 h ban |
| Kernel (`/etc/sysctl.d/90-voip.conf`) | UDP buffers 16 MB max / 1 MB default, `netdev_max_backlog 5000` |
| Time | `chrony`, timezone Europe/Warsaw |
| Docker | Docker CE + Compose plugin from download.docker.com; `debian` in group `docker` |
| Tools | `sngrep`, `tcpdump`, `mtr`, `dnsutils`, kernel headers, `dkms` |

Reference copies: [`config/system/`](../config/system/).

## Firewall — nftables

Default policy **drop**; everything is explicit. The full ruleset is in [`config/nftables/nftables.conf`](../config/nftables/nftables.conf).

| Rule | Source | Purpose |
|---|---|---|
| `ct state established,related accept` | any | replies, in-dialog packets |
| `iif lo accept` | loopback | Kamailio ↔ Asterisk ↔ rtpengine |
| ICMP (rate-limited), ICMPv6 | any | diagnostics |
| `tcp dport 22` (15 new/min) | any | SSH, plus fail2ban |
| `udp/tcp dport 5060` | set **`zadarma4`** | carrier signalling |
| `udp/tcp dport 5060` | set **`vapi4`** | Vapi in-dialog requests (BYE, REFER, re-INVITE) |
| `udp/tcp dport 5060` | set **`siptest4`** | the human agent's softphone (home IP) |
| `udp dport 10000-20000` | any | RTP (Vapi US media IPs are dynamic, so ports, not IPs) |
| `counter drop` | everything else | counted for diagnostics |

| Set | Elements |
|---|---|
| `zadarma4` | `185.45.152.0/22`, `195.122.19.0/27`, `31.31.222.192/27`, `15.235.128.64/28` (from the Zadarma panel) |
| `vapi4` | `44.229.228.186`, `44.238.177.138` (Vapi US SIP signalling) |
| `siptest4` | `<HOME_IP>` |

Important: `/etc/nftables.conf` starts with `flush ruleset`. Restarting nftables also removes the rules that **Docker,
rtpengine and fail2ban** inserted, so always restart those afterwards (the scripts do):
```bash
sudo systemctl restart nftables && sudo systemctl restart docker rtpengine-daemon fail2ban
```

OVH Public Cloud also has OpenStack security groups in front of the instance; this lab relies on nftables on the host.

## Ports

| Port | Proto | Bound to | Service | Reachable from |
|---|---|---|---|---|
| 22 | tcp | 0.0.0.0 | SSH | internet (rate-limited, fail2ban) |
| 5060 | udp, tcp | `<PUBLIC_IP>` | Kamailio edge | Zadarma, Vapi, home IP |
| 5060 | udp | 127.0.0.1 | Kamailio core side | local only |
| 5080 | udp | 127.0.0.1 | Asterisk PJSIP | local only |
| 10000–14999 | udp | `<PUBLIC_IP>`, 127.0.0.1 | rtpengine media | internet / local |
| 15000–20000 | udp | — | reserved (LiveKit SIP later) | open in firewall, unused |
| 20000–20999 | udp | 127.0.0.1 | Asterisk RTP | local only |
| 2223 | udp | 127.0.0.1 | rtpengine ng control (Kamailio) | local only |
| 2224 / 2225 | tcp | 127.0.0.1 | rtpengine CLI / HTTP | local only |

## Filesystem

| Path | Content |
|---|---|
| `/opt/voice-lab/` | Kamailio config, Asterisk configs, `docker-compose.yml`, prompts (`asterisk/sounds/`) |
| `/opt/voice-lab/asterisk/pjsip-secrets.conf` | Vapi + agent1 passwords (mode 640, owned by the container's Asterisk uid, git-ignored) |
| `/etc/default/kamailio.d/voice-lab` | points the Kamailio service at `/opt/voice-lab/kamailio/kamailio.cfg` |
| `/etc/rtpengine/rtpengine.conf` | rtpengine config |
| `/etc/nftables.conf` | firewall |
| `/opt/voice-lab-backup-*.tar.gz` | automatic backups taken by `03-voice-core.sh` |
