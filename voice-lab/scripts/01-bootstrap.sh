#!/usr/bin/env bash
# 01-bootstrap.sh — base setup for the SBC / voice-AI lab host (OVH Public Cloud, Debian 12/13)
# Run as the default "debian" user:  sudo bash 01-bootstrap.sh
# Safe to re-run.
set -euo pipefail

### ---- settings -------------------------------------------------------------
ADMIN_USER="debian"                  # OVH Debian images log in as "debian"
SSH_PORT=22
ZADARMA_NETS="185.45.152.0/22, 195.122.19.0/27, 31.31.222.192/27, 15.235.128.64/28"   # Zadarma signalling ranges (panel: External server -> Podsieci)
RTP_RANGE="10000-20000"              # rtpengine / LiveKit SIP media ports
TIMEZONE="Europe/Warsaw"
### --------------------------------------------------------------------------

[[ $EUID -eq 0 ]] || { echo "Run with sudo"; exit 1; }
export DEBIAN_FRONTEND=noninteractive
. /etc/os-release
echo ">>> Debian ${VERSION_CODENAME}, kernel $(uname -r), virt: $(systemd-detect-virt)"

# On first boot unattended-upgrades often holds the dpkg lock: wait for it instead of failing
echo 'DPkg::Lock::Timeout "900";' >/etc/apt/apt.conf.d/90lock-timeout

echo ">>> 1/7 Packages"
apt-get update
apt-get -y full-upgrade
apt-get -y install \
  ca-certificates curl gnupg git jq htop mtr-tiny tcpdump sngrep dnsutils \
  nftables fail2ban python3-systemd unattended-upgrades chrony \
  "linux-headers-$(uname -r)" dkms build-essential
timedatectl set-timezone "$TIMEZONE"

echo ">>> 2/7 Automatic security updates"
cat >/etc/apt/apt.conf.d/20auto-upgrades <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
EOF

echo ">>> 3/7 SSH hardening (keys only, no root login)"
cat >/etc/ssh/sshd_config.d/99-hardening.conf <<EOF
Port ${SSH_PORT}
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
AllowUsers ${ADMIN_USER}
MaxAuthTries 3
LoginGraceTime 30
X11Forwarding no
EOF
sshd -t && systemctl reload ssh

echo ">>> 4/7 fail2ban for SSH"
cat >/etc/fail2ban/jail.local <<EOF
[DEFAULT]
backend = systemd
bantime = 1h
findtime = 10m
maxretry = 5

[sshd]
enabled = true
port = ${SSH_PORT}
EOF
systemctl enable --now fail2ban
systemctl restart fail2ban

echo ">>> 5/7 Kernel / network tuning for real-time media"
cat >/etc/sysctl.d/90-voip.conf <<'EOF'
net.core.rmem_max = 16777216
net.core.wmem_max = 16777216
net.core.rmem_default = 1048576
net.core.wmem_default = 1048576
net.core.netdev_max_backlog = 5000
net.ipv4.ip_local_port_range = 32768 60999
EOF
sysctl --system >/dev/null

echo ">>> 6/7 Docker (official repo)"
if ! command -v docker >/dev/null; then
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian ${VERSION_CODENAME} stable" \
    >/etc/apt/sources.list.d/docker.list
  apt-get update
  apt-get -y install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
fi
usermod -aG docker "$ADMIN_USER"
systemctl enable --now docker

echo ">>> 7/7 Host firewall (nftables)"
cat >/etc/nftables.conf <<EOF
#!/usr/sbin/nft -f
flush ruleset

table inet filter {
  set zadarma4 {
    type ipv4_addr; flags interval
    elements = { ${ZADARMA_NETS} }
  }

  chain input {
    type filter hook input priority 0; policy drop;

    ct state established,related accept
    ct state invalid drop
    iif lo accept

    ip protocol icmp limit rate 20/second accept
    ip6 nexthdr icmpv6 accept

    # SSH (fail2ban adds bans on top)
    tcp dport ${SSH_PORT} ct state new limit rate 15/minute accept

    # SIP signalling: only from the carrier for now (AI platforms are added per route later)
    ip saddr @zadarma4 udp dport 5060 accept
    ip saddr @zadarma4 tcp dport 5060 accept

    # RTP media
    udp dport ${RTP_RANGE} accept

    # everything else: count and drop
    counter drop
  }

  chain output {
    type filter hook output priority 0; policy accept;
  }
}
EOF
nft -c -f /etc/nftables.conf          # syntax check before applying
systemctl enable nftables
systemctl restart nftables
systemctl restart docker fail2ban     # let Docker and fail2ban re-add their rules after the flush

echo
echo "=== Done ==="
echo "Public IPv4 : $(curl -4 -s https://ifconfig.me || echo '?')"
echo "Virt        : $(systemd-detect-virt)   (must be 'kvm')"
echo "Docker      : $(docker --version)"
echo "Firewall    : nft list ruleset | less"
echo
echo "NEXT: open a NEW ssh session to confirm you can still log in BEFORE closing this one."
echo "      Then log out/in once so the docker group applies to ${ADMIN_USER}."
