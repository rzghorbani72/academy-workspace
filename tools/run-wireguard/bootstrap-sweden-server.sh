#!/usr/bin/env bash
# Bootstrap WireGuard on the Sweden VPS over SSH (Host sweden / root@82.115.8.126).
# Generates server+client keys on the VPS, writes server config, prints client keys
# for /etc/wireguard/wg0.conf on Ubuntu.
set -euo pipefail

SSH_TARGET="${SSH_TARGET:-sweden}"
WG_PORT="${WG_PORT:-443}"
CLIENT_VPN_IP="10.8.0.2/24"
SERVER_VPN_IP="10.8.0.1/24"

echo "==> Connecting to ${SSH_TARGET} ..."
ssh -o BatchMode=yes "$SSH_TARGET" true \
  || { echo "SSH failed. Try: ssh sweden   or: ssh root@82.115.8.126"; exit 1; }

echo "==> Installing WireGuard + enabling forwarding on VPS ..."
ssh "$SSH_TARGET" bash -s <<'REMOTE'
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq wireguard wireguard-tools iptables
echo 'net.ipv4.ip_forward=1' >/etc/sysctl.d/99-wireguard.conf
sysctl --system >/dev/null
umask 077
mkdir -p /etc/wireguard
cd /etc/wireguard
if [[ ! -f server_private.key ]]; then
  wg genkey | tee server_private.key | wg pubkey >server_public.key
fi
if [[ ! -f client_private.key ]]; then
  wg genkey | tee client_private.key | wg pubkey >client_public.key
fi
chmod 600 /etc/wireguard/*.key
REMOTE

NIC="$(ssh "$SSH_TARGET" "ip -o route get 1.1.1.1 | awk '{print \$5; exit}'")"
echo "==> Public NIC on VPS: ${NIC}"

echo "==> Writing /etc/wireguard/wg0.conf on VPS ..."
ssh "$SSH_TARGET" bash -s <<REMOTE
set -euo pipefail
SERVER_PRIV=\$(cat /etc/wireguard/server_private.key)
CLIENT_PUB=\$(cat /etc/wireguard/client_public.key)
cat >/etc/wireguard/wg0.conf <<EOF
[Interface]
Address = ${SERVER_VPN_IP}
ListenPort = ${WG_PORT}
PrivateKey = \${SERVER_PRIV}
PostUp = iptables -t nat -A POSTROUTING -o ${NIC} -j MASQUERADE
PostDown = iptables -t nat -D POSTROUTING -o ${NIC} -j MASQUERADE

[Peer]
PublicKey = \${CLIENT_PUB}
AllowedIPs = 10.8.0.2/32
EOF
chmod 600 /etc/wireguard/wg0.conf
systemctl enable --now wg-quick@wg0
# Best-effort firewall open (ignore if no ufw)
if command -v ufw >/dev/null 2>&1; then
  ufw allow ${WG_PORT}/udp || true
  ufw allow OpenSSH || true
fi
wg show
REMOTE

echo
echo "==> Client values for Ubuntu /etc/wireguard/wg0.conf"
echo "    (paste into Interface/Peer — do NOT share privately)"
echo
CLIENT_PRIV="$(ssh "$SSH_TARGET" cat /etc/wireguard/client_private.key)"
SERVER_PUB="$(ssh "$SSH_TARGET" cat /etc/wireguard/server_public.key)"
cat <<EOF
[Interface]
PrivateKey = ${CLIENT_PRIV}
Address = ${CLIENT_VPN_IP}
DNS = 1.1.1.1, 1.0.0.1

[Peer]
PublicKey = ${SERVER_PUB}
Endpoint = 82.115.8.126:${WG_PORT}
AllowedIPs = 0.0.0.0/0, ::/0
PersistentKeepalive = 25
EOF

echo
echo "Next on Ubuntu:"
echo "  1) sudo nano /etc/wireguard/wg0.conf   # paste block above"
echo "  2) sudo chmod 600 /etc/wireguard/wg0.conf"
echo "  3) Open UDP ${WG_PORT} in VPS provider firewall if present"
echo "  4) cd $(cd "$(dirname "$0")" && pwd)"
echo "  5) sudo ./install-sudoers.sh   # optional"
echo "  6) sudo ./wg-vpn connect"
echo "  7) sudo ./wg-vpn disconnect"
