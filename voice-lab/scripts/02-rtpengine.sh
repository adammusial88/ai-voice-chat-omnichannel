#!/usr/bin/env bash
# 02-rtpengine.sh — media relay for the SBC (Debian 13 "trixie", host install, kernel forwarding)
# Run on the server:  sudo bash 02-rtpengine.sh
# Safe to re-run.
set -euo pipefail

### ---- settings -------------------------------------------------------------
PORT_MIN=10000          # rtpengine media ports: 10000-14999
PORT_MAX=14999          # 15000-20000 stays free for LiveKit SIP / other media later
NG_LISTEN="127.0.0.1:2223"   # control port for Kamailio (localhost only)
### --------------------------------------------------------------------------

[[ $EUID -eq 0 ]] || { echo "Run with sudo"; exit 1; }
export DEBIAN_FRONTEND=noninteractive

PUBLIC_IP=$(ip -4 -o route get 1.1.1.1 | sed -n 's/.* src \([0-9.]*\).*/\1/p')
[[ -n "$PUBLIC_IP" ]] || { echo "Could not detect the public IPv4"; exit 1; }
echo ">>> Public IPv4 on the interface: $PUBLIC_IP"

echo ">>> 1/5 Kernel check"
RUNNING=$(uname -r)
NEWEST=$(ls -1 /lib/modules | sort -V | tail -1)
if [[ "$NEWEST" != "$RUNNING" ]]; then
  echo "A newer kernel ($NEWEST) is installed than the one running ($RUNNING)."
  echo "Reboot first (sudo reboot), log in again and re-run this script."
  exit 2
fi
# headers metapackage, so DKMS rebuilds the module automatically after future kernel updates
if [[ "$RUNNING" == *cloud-amd64 ]]; then HDR_META=linux-headers-cloud-amd64; else HDR_META=linux-headers-amd64; fi

echo ">>> 2/5 Packages (official Sipwise builds for Debian trixie from GitHub releases)"
# rtpengine is not in Debian 13 stable; Sipwise publishes trixie .debs with every release on GitHub.
apt-get update
apt-get -y install "linux-headers-${RUNNING}" "$HDR_META" dkms jq curl netcat-openbsd

DEB_DIR=/tmp/rtpengine-debs
rm -rf "$DEB_DIR"; mkdir -p "$DEB_DIR"
RELEASE_JSON=$(curl -fsSL https://api.github.com/repos/sipwise/rtpengine/releases/latest)
TAG=$(jq -r .tag_name <<<"$RELEASE_JSON")
echo "    latest release: $TAG"
mapfile -t URLS < <(jq -r '.assets[]
    | select(.name | test("^rtpengine-(daemon|kernel-dkms|utils)_.*\\+trixie_(amd64|all)\\.deb$"))
    | .browser_download_url' <<<"$RELEASE_JSON")
if [[ ${#URLS[@]} -lt 2 ]]; then
  echo "Could not find trixie packages in release $TAG — send me this output."
  jq -r '.assets[].name' <<<"$RELEASE_JSON"
  exit 3
fi
for u in "${URLS[@]}"; do echo "    downloading $(basename "$u")"; curl -fsSL -o "$DEB_DIR/$(basename "$u")" "$u"; done
chmod 644 "$DEB_DIR"/*.deb
apt-get -y install "$DEB_DIR"/*.deb          # apt resolves the library dependencies from Debian
echo "    installed: $(dpkg-query -W -f='${Version}' rtpengine-daemon)"

# service name differs between packagings
SVC=$(systemctl list-unit-files --no-legend 'rtpengine*.service' 'ngcp-rtpengine*.service' | awk '/daemon/ {print $1; exit}')
SVC=${SVC:-rtpengine-daemon.service}
echo "    service: $SVC"

echo ">>> 3/5 Kernel module"
modprobe xt_RTPENGINE
echo xt_RTPENGINE >/etc/modules-load.d/rtpengine.conf
lsmod | grep -q xt_RTPENGINE && echo "    xt_RTPENGINE loaded"

echo ">>> 4/5 Configuration"
[[ -f /etc/rtpengine/rtpengine.conf.dist ]] || cp /etc/rtpengine/rtpengine.conf /etc/rtpengine/rtpengine.conf.dist
cat >/etc/rtpengine/rtpengine.conf <<EOF
[rtpengine]
# kernel forwarding table (0 = in-kernel RTP relay via xt_RTPENGINE)
table = 0

# two logical interfaces: 'pub' = public IPv4 directly on the NIC (no NAT), 'lo' = loopback towards Asterisk
interface = pub/${PUBLIC_IP};lo/127.0.0.1

# control (Kamailio rtpengine module), CLI and HTTP — localhost only
listen-ng = ${NG_LISTEN}
listen-cli = 127.0.0.1:2224
listen-http = 127.0.0.1:2225

port-min = ${PORT_MIN}
port-max = ${PORT_MAX}

# media timeouts: kill a call after 60 s without RTP, 1 h if on hold, 3 h hard limit
timeout = 60
silent-timeout = 3600
final-timeout = 10800
delete-delay = 30

# DSCP EF for outgoing media
tos = 184

log-level = 6
log-facility = daemon

# Homer / HEP capture — enabled in the observability step
# homer = 127.0.0.1:9060
# homer-protocol = udp
# homer-id = 2001
EOF

systemctl enable "$SVC"
systemctl restart "$SVC"
sleep 2

echo ">>> 5/5 Checks"
systemctl is-active --quiet "$SVC" && echo "    service      : running" || { echo "    service      : NOT running"; journalctl -u "$SVC" -n 30 --no-pager; exit 4; }
if [[ -d /proc/rtpengine/0 ]]; then echo "    kernel table : /proc/rtpengine/0 present (in-kernel forwarding available)"; else echo "    kernel table : MISSING (media will be relayed in userspace)"; fi
PONG=$(echo -n "t1 d7:command4:pinge" | nc -u -w1 127.0.0.1 "${NG_LISTEN##*:}" || true)
echo "    ng ping      : ${PONG:-no answer}"
echo "    listening    :"; ss -lnup | grep -E ':(2223|2224|2225)\b' | sed 's/^/      /' || true
echo
echo "=== rtpengine ready on ${PUBLIC_IP}, media ports ${PORT_MIN}-${PORT_MAX} ==="
echo "Logs: journalctl -u ${SVC} -f"
echo "Note: after 'systemctl restart nftables' also run 'systemctl restart docker ${SVC}' (the ruleset flush removes their rules)."
