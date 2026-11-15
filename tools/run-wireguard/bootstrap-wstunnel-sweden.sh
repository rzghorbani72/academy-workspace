#!/usr/bin/env bash
# Install wstunnel on Sweden VPS: TCP/WSS 8443 → local WireGuard UDP 51820
# (443 is used by VLESS Reality — keep wstunnel on 8443)
set -euo pipefail

SSH_TARGET="${SSH_TARGET:-sweden}"
WSTUNNEL_VERSION="${WSTUNNEL_VERSION:-10.6.1}"
WG_UDP_PORT="${WG_UDP_PORT:-51820}"
WSS_PORT="${WSS_PORT:-8443}"

echo "==> Installing wstunnel server on ${SSH_TARGET} ..."
ssh -o BatchMode=yes "$SSH_TARGET" true \
  || { echo "SSH failed. Try: ssh sweden"; exit 1; }

ssh "$SSH_TARGET" bash -s <<REMOTE
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
WSTUNNEL_VERSION="${WSTUNNEL_VERSION}"
WG_UDP_PORT="${WG_UDP_PORT}"
WSS_PORT="${WSS_PORT}"

ARCH=\$(uname -m)
case "\$ARCH" in
  x86_64) WARCH=linux_amd64 ;;
  aarch64) WARCH=linux_arm64 ;;
  *) echo "Unsupported arch: \$ARCH"; exit 1 ;;
esac

TMP=\$(mktemp -d)
curl -fsSL "https://github.com/erebe/wstunnel/releases/download/v\${WSTUNNEL_VERSION}/wstunnel_\${WSTUNNEL_VERSION}_\${WARCH}.tar.gz" \
  | tar -xzf - -C "\$TMP"
install -m 755 "\$TMP/wstunnel" /usr/local/bin/wstunnel
rm -rf "\$TMP"
/usr/local/bin/wstunnel --version | head -1

# WireGuard listens UDP locally; wstunnel is the public entry on TCP 443.
sed -i "s/^ListenPort = .*/ListenPort = \${WG_UDP_PORT}/" /etc/wireguard/wg0.conf
grep ListenPort /etc/wireguard/wg0.conf

if ! iptables -C INPUT -p tcp --dport \${WSS_PORT} -j ACCEPT 2>/dev/null; then
  iptables -I INPUT -p tcp --dport \${WSS_PORT} -j ACCEPT
fi
if ! iptables -C INPUT -p udp --dport \${WG_UDP_PORT} -j ACCEPT 2>/dev/null; then
  iptables -I INPUT -p udp --dport \${WG_UDP_PORT} -j ACCEPT
fi

cat >/etc/systemd/system/wstunnel-wg.service <<EOF
[Unit]
Description=wstunnel WireGuard transport (WSS ${WSS_PORT} -> UDP ${WG_UDP_PORT})
After=network-online.target wg-quick@wg0.service
Wants=network-online.target

[Service]
Type=simple
ExecStart=/usr/local/bin/wstunnel server wss://0.0.0.0:${WSS_PORT} --restrict-to 127.0.0.1:${WG_UDP_PORT}
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl restart wg-quick@wg0
systemctl enable --now wstunnel-wg.service
sleep 2
systemctl is-active wg-quick@wg0
systemctl is-active wstunnel-wg.service
wg show
REMOTE

echo
echo "==> VPS ready: wstunnel WSS :${WSS_PORT} → WireGuard UDP :${WG_UDP_PORT}"
echo "On Ubuntu, run: wg-on"
echo "(wstunnel client is started automatically by wg-vpn)"
