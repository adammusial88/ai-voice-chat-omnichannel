# 03 — rtpengine: media relay

Every call's RTP passes through rtpengine on the host: the SBC sees and controls all media, Asterisk keeps no
public RTP ports, and NATed softphones work because rtpengine latches onto the real source address.

## Installation — `scripts/02-rtpengine.sh`

rtpengine is **not in Debian 13 stable** (only in testing/sid, and the trixie version had an open CVE-2025-53399,
fixed in 13.4.1.1). Sipwise publishes official `.deb` builds for trixie with every GitHub release, so the script:

1. checks that the running kernel is the newest installed one (otherwise asks for a reboot — DKMS builds for the running kernel);
2. installs `linux-headers-$(uname -r)` + `linux-headers-cloud-amd64` (so DKMS rebuilds after kernel updates);
3. downloads `rtpengine-daemon`, `rtpengine-kernel-dkms`, `rtpengine-utils` (`*+trixie_amd64/all.deb`) from the latest
   release of `github.com/sipwise/rtpengine` and installs them with apt (dependencies from Debian);
4. loads `xt_RTPENGINE` and persists it in `/etc/modules-load.d/rtpengine.conf`;
5. writes the config and checks: service running, `/proc/rtpengine/0` present, ng `ping` → `pong`.

Since 13.x the iptables helper is part of `rtpengine-daemon` (no separate `rtpengine-iptables` package).

## Configuration — `/etc/rtpengine/rtpengine.conf`

Reference: [`config/rtpengine/rtpengine.conf`](../config/rtpengine/rtpengine.conf)

| Option | Value | Why |
|---|---|---|
| `table` | `0` | in-kernel forwarding table |
| `interface` | `pub/<PUBLIC_IP>;lo/127.0.0.1` | two logical interfaces: internet side and loopback side towards Asterisk |
| `listen-ng` | `127.0.0.1:2223` | control protocol for Kamailio, local only |
| `listen-cli` / `listen-http` | `127.0.0.1:2224` / `:2225` | `rtpengine-ctl`, local only |
| `port-min` / `port-max` | `10000` / `14999` | 15000–20000 kept free for LiveKit later |
| `timeout` / `silent-timeout` / `final-timeout` | 60 s / 1 h / 3 h | kill dead calls, allow hold, hard limit |
| `delete-delay` | 30 | keep stats briefly after BYE |
| `tos` | 184 (DSCP EF) | voice QoS marking |

## How the interfaces are used

```
Zadarma / Vapi / softphone  <-- pub/<PUBLIC_IP>:10000-14999 -->  rtpengine  <-- lo/127.0.0.1:10000-14999 -->  Asterisk 127.0.0.1:20000-20999
```
Kamailio picks the pair per call leg with `direction=` flags (see [02-kamailio.md](02-kamailio.md#rtpengine-control)).
Codecs are passed through unchanged (PCMA from Zadarma; Asterisk negotiates PCMU/PCMA with Vapi and transcodes if needed).
`ICE=remove` and `RTP/AVP` keep the SDP plain for the carrier and Asterisk.

## Commands

```bash
sudo rtpengine-ctl list totals                       # counters since start
sudo rtpengine-ctl list sessions all                 # active calls
sudo rtpengine-ctl list sessions <call-id>           # both legs, packets/bytes/errors per stream
sudo cat /proc/rtpengine/0/list                      # streams forwarded in the kernel
sudo journalctl -u rtpengine-daemon -f
```

Reading a session: each tag (caller / callee) lists its ports, the learned peer address, and packet counters.
Example from the first test: laptop leg 1427 packets, Asterisk leg 1402 packets, 0 errors, ~172 bytes per packet
(20 ms G.711) — media fine on the server, the problem was the laptop microphone.

## After a firewall reload
`nftables` restarts with `flush ruleset`, which removes rtpengine's kernel-forwarding rule. Restart rtpengine
afterwards (`systemctl restart rtpengine-daemon`), otherwise media falls back to user-space forwarding.
