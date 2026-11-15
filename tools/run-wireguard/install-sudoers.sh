#!/usr/bin/env bash
# Allow passwordless sudo for wg-vpn firewall/WireGuard commands only.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
USER_NAME="${SUDO_USER:-$USER}"
DROP_IN="/etc/sudoers.d/wg-vpn-${USER_NAME}"

if [[ "${EUID}" -ne 0 ]]; then
  echo "Run with: sudo $0"
  exit 1
fi

cat >"$DROP_IN" <<EOF
# Managed by tools/run-wireguard/install-sudoers.sh
${USER_NAME} ALL=(root) NOPASSWD: \\
  /usr/bin/wg, \\
  /usr/bin/wg-quick, \\
  /usr/sbin/nft, \\
  /usr/sbin/iptables, \\
  /usr/sbin/ip6tables, \\
  /usr/sbin/iptables-save, \\
  /usr/sbin/ip6tables-save, \\
  /usr/sbin/iptables-restore, \\
  /usr/sbin/ip6tables-restore, \\
  /usr/bin/ip, \\
  /usr/bin/resolvectl, \\
  /usr/bin/tee, \\
  /usr/bin/cp, \\
  /usr/bin/install, \\
  /usr/bin/mkdir, \\
  /usr/bin/rm, \\
  /usr/bin/chmod, \\
  /usr/bin/systemctl, \\
  /usr/bin/nmcli, \\
  /usr/sbin/sysctl, \\
  /usr/bin/test, \\
  ${SCRIPT_DIR}/bin/wstunnel, \\
  ${SCRIPT_DIR}/bin/gost, \\
  ${SCRIPT_DIR}/wg-vpn
EOF

chmod 440 "$DROP_IN"
visudo -cf "$DROP_IN"
echo "Installed: $DROP_IN"
echo "Test: sudo -n ${SCRIPT_DIR}/wg-vpn status"
