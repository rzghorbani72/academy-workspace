#!/usr/bin/env bash
# Apply MTU/MSS/BBR tuning on Sweden VPS for WireGuard-over-wstunnel.
set -euo pipefail

SSH_TARGET="${SSH_TARGET:-sweden}"
WG_MTU="${WG_MTU:-1180}"

echo "==> Tuning Sweden VPS (${SSH_TARGET}) MTU=${WG_MTU} ..."

ssh "$SSH_TARGET" bash -s <<REMOTE
set -euo pipefail
WG_MTU="${WG_MTU}"

# BBR + PMTU discovery — improves TCP throughput for wstunnel transport.
cat >/etc/sysctl.d/99-wg-tuning.conf <<EOF
net.ipv4.ip_forward = 1
net.ipv4.tcp_congestion_control = bbr
net.core.default_qdisc = fq
net.ipv4.tcp_mtu_probing = 1
net.ipv4.tcp_slow_start_after_idle = 0
EOF
sysctl --system >/dev/null

# Match client wg0 MTU (must be same both sides over wstunnel).
if grep -q '^MTU' /etc/wireguard/wg0.conf; then
  sed -i "s/^MTU = .*/MTU = \${WG_MTU}/" /etc/wireguard/wg0.conf
else
  sed -i "/^\\[Interface\\]/a MTU = \${WG_MTU}" /etc/wireguard/wg0.conf
fi

# MSS clamp on forwarded traffic (TCP through double encapsulation).
iptables -t mangle -C FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null \
  || iptables -t mangle -A FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu

systemctl restart wg-quick@wg0
systemctl restart wstunnel-wg

echo "--- server status ---"
sysctl net.ipv4.tcp_congestion_control net.ipv4.ip_forward
ip link show wg0 | grep -o 'mtu [0-9]*'
wg show wg0 | head -6
systemctl is-active wg-quick@wg0 wstunnel-wg
REMOTE

echo "==> Server tuned. Reconnect client: wg-off && wg-on"
