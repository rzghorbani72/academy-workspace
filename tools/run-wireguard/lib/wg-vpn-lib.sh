#!/usr/bin/env bash
# Shared library for wg-vpn. Sourced by the main CLI — do not execute directly.
# Design: kill switch lives ONLY in a dedicated nftables table (preferred) or
# named iptables chains. Never flush the user's firewall. Disconnect = delete
# our artifacts. Failed connect = delete our artifacts + stop WireGuard.

# ---------------------------------------------------------------------------
# Paths & constants
# ---------------------------------------------------------------------------

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE_DIR="${WG_VPN_STATE_DIR:-${SCRIPT_DIR}/state}"
LOG_DIR="${WG_VPN_LOG_DIR:-${SCRIPT_DIR}/logs}"
LOCK_FILE="${STATE_DIR}/wg-vpn.lock"
LOCK_PID_FILE="${STATE_DIR}/wg-vpn.lock.pid"
SESSION_FILE="${STATE_DIR}/session.env"
FW_BACKUP_NFT="${STATE_DIR}/firewall-backup.nft"
FW_BACKUP_V4="${STATE_DIR}/firewall-backup.v4"
FW_BACKUP_V6="${STATE_DIR}/firewall-backup.v6"
DNS_BACKUP="${STATE_DIR}/dns-backup.env"
RESOLV_BACKUP="${STATE_DIR}/resolv.conf.bak"

# Dedicated nftables table — deleting it removes every kill-switch rule we added.
NFT_TABLE="inet wg_vpn_ks"
# Dedicated iptables chains (legacy backend).
IPT_CHAIN="WG_VPN_KS"
IP6T_CHAIN="WG_VPN_KS6"

WG_IFACE="${WG_IFACE:-wg0}"
WG_CONF="${WG_CONF:-/etc/wireguard/${WG_IFACE}.conf}"
HANDSHAKE_TIMEOUT_SEC="${HANDSHAKE_TIMEOUT_SEC:-30}"
CONNECT_VERIFY_URL="${CONNECT_VERIFY_URL:-https://ifconfig.co}"
# wg0 MTU. Over wstunnel (WireGuard-in-TCP/TLS) effective path MTU is ~1180-1200.
# wg-quick otherwise auto-picks a huge loopback MTU (65456) because the peer
# endpoint is 127.0.0.1 — that causes fragmentation, stalls, and packet loss.
WG_MTU="${WG_MTU:-1180}"
# TCP MSS clamp offset from route MTU on wg0 (IP+TCP+WG+TLS overhead).
WG_MSS_CLAMP_OFFSET="${WG_MSS_CLAMP_OFFSET:-80}"
# wstunnel: keep idle UDP tunnel open for WireGuard (0 = no timeout).
WSTUNNEL_UDP_TIMEOUT_SEC="${WSTUNNEL_UDP_TIMEOUT_SEC:-0}"
# Pre-warm TLS connections to Sweden (reduces latency on new flows).
WSTUNNEL_CONN_IDLE="${WSTUNNEL_CONN_IDLE:-2}"
# Keep TLS/WebSocket alive through Iran middleboxes (NAT/DPI idle timeouts).
WSTUNNEL_WS_PING_SEC="${WSTUNNEL_WS_PING_SEC:-15}"

# wstunnel: UDP WireGuard over WSS/TCP (bypasses Iran UDP/DPI blocks).
# Port 8443 — 443 is VLESS Reality. Override with WSTUNNEL_REMOTE_PORT if needed.
# Set WSTUNNEL_ENABLED=0 to try raw UDP WireGuard again.
# Default: carry WSS inside SSH (direct WSS to :8443 is DPI-broken from Iran).
WSTUNNEL_ENABLED="${WSTUNNEL_ENABLED:-1}"
WSTUNNEL_VIA_SSH="${WSTUNNEL_VIA_SSH:-1}"
WSTUNNEL_SSH_HOST="${WSTUNNEL_SSH_HOST:-sweden}"
WSTUNNEL_LOCAL_WSS_PORT="${WSTUNNEL_LOCAL_WSS_PORT:-18443}"
WSTUNNEL_TLS_SNI="${WSTUNNEL_TLS_SNI:-www.google.com}"
WSTUNNEL_PATH_PREFIX="${WSTUNNEL_PATH_PREFIX:-}"
WSTUNNEL_REMOTE_HOST="${WSTUNNEL_REMOTE_HOST:-82.115.8.126}"
WSTUNNEL_REMOTE_PORT="${WSTUNNEL_REMOTE_PORT:-8443}"
WSTUNNEL_LOCAL_UDP="${WSTUNNEL_LOCAL_UDP:-127.0.0.1:51820}"
WSTUNNEL_LOCAL_PORT="${WSTUNNEL_LOCAL_PORT:-51820}"
WSTUNNEL_REMOTE_UDP="${WSTUNNEL_REMOTE_UDP:-127.0.0.1:51820}"
WSTUNNEL_VERSION="${WSTUNNEL_VERSION:-10.6.1}"
WSTUNNEL_BIN="${WSTUNNEL_BIN:-${SCRIPT_DIR}/bin/wstunnel}"
WSTUNNEL_PID_FILE="${STATE_DIR}/wstunnel.pid"
WSTUNNEL_SSH_PID_FILE="${STATE_DIR}/wstunnel-ssh.pid"
WSTUNNEL_LOG="${STATE_DIR}/wstunnel.log"
ORIG_DEFAULT_GW=""
ORIG_DEFAULT_DEV=""
NM_WIFI_CON=""

# Runtime flags (set by main)
LOG_FILE="${LOG_FILE:-}"
ROLLBACK_ON_EXIT=0
SUDO_CMD=(sudo)

mkdir -p "$STATE_DIR" "$LOG_DIR"

# ---------------------------------------------------------------------------
# Logging + colored status
# ---------------------------------------------------------------------------

# ANSI colors (disabled when not a TTY or NO_COLOR is set)
_color_ok() {
  [[ -t 2 && -z "${NO_COLOR:-}" ]]
}

C_RESET='' C_ORANGE='' C_GREEN='' C_RED='' C_DIM='' C_BOLD=''
if _color_ok; then
  C_RESET=$'\033[0m'
  C_ORANGE=$'\033[38;5;208m'
  C_GREEN=$'\033[32m'
  C_RED=$'\033[31m'
  C_DIM=$'\033[2m'
  C_BOLD=$'\033[1m'
fi

log() {
  local level="$1"
  shift
  local msg="$*"
  local ts line
  ts="$(date '+%Y-%m-%d %H:%M:%S')"
  line="$(printf '[%s] %-5s %s' "$ts" "$level" "$msg")"
  # Always end with a real newline (never rely on escaped \\n in nested quotes)
  printf '%s\n' "$line" >&2
  if [[ -n "$LOG_FILE" ]]; then
    printf '%s\n' "$line" >>"$LOG_FILE"
  fi
}

status_line() {
  # Big, colorized user-facing state (also written to the log without ANSI).
  local color="$1"
  local label="$2"
  shift 2
  local detail="$*"
  local plain ts
  ts="$(date '+%Y-%m-%d %H:%M:%S')"
  plain="$(printf '[%s] STATE %s %s' "$ts" "$label" "$detail")"
  if [[ -n "$LOG_FILE" ]]; then
    printf '%s\n' "$plain" >>"$LOG_FILE"
  fi
  if _color_ok; then
    printf '%s%s%s%s %s%s%s\n' "$color" "$C_BOLD" "$label" "$C_RESET" "$color" "$detail" "$C_RESET" >&2
  else
    printf '%s %s\n' "$label" "$detail" >&2
  fi
}

status_connecting() {
  status_line "$C_ORANGE" "CONNECTING..." "$*"
}

status_connected() {
  status_line "$C_GREEN" "CONNECTED TO SWEDEN" "$*"
}

status_failed() {
  status_line "$C_RED" "FAILED TO CONNECT" "$*"
}

status_disconnected() {
  status_line "$C_GREEN" "DISCONNECTED" "$*"
}

banner() {
  local level="$1"
  shift
  log "$level" "========================================"
  while [[ $# -gt 0 ]]; do
    log "$level" "  $1"
    shift
  done
  log "$level" "========================================"
}

die() {
  status_failed "$*"
  banner "ERROR" "$@"
  exit 1
}

require_root_helper() {
  if [[ "${EUID}" -eq 0 ]]; then
    SUDO_CMD=()
    return 0
  fi
  if ! command -v sudo >/dev/null 2>&1; then
    die "sudo is required when not running as root"
  fi
  if ! sudo -n true 2>/dev/null; then
    die "Passwordless sudo required for firewall/WireGuard." \
      "Run: ${SCRIPT_DIR}/install-sudoers.sh" \
      "Or: sudo ${SCRIPT_DIR}/wg-vpn $*"
  fi
}

run_root() {
  if [[ "${EUID}" -eq 0 ]]; then
    "$@"
  else
    sudo -n "$@"
  fi
}

# ---------------------------------------------------------------------------
# Locking (idempotent connect/disconnect under concurrency)
# ---------------------------------------------------------------------------

with_lock() {
  mkdir -p "$STATE_DIR"
  # Use fd 9 cloexec — closed on exec, so background children never inherit it.
  exec 9>"$LOCK_FILE"
  if ! flock -n 9; then
    local holder_pid=""
    [[ -f "$LOCK_PID_FILE" ]] && holder_pid="$(cat "$LOCK_PID_FILE" 2>/dev/null || true)"
    if [[ -n "$holder_pid" ]] && kill -0 "$holder_pid" 2>/dev/null; then
      die "Another wg-vpn operation is in progress (pid $holder_pid, lock: $LOCK_FILE)"
    fi
    # Stale lock (holder exited without cleanup).
    log "WARN" "Stale lock from dead pid ${holder_pid:-?} — recovering"
    rm -f "$LOCK_FILE" "$LOCK_PID_FILE"
    exec 9>"$LOCK_FILE"
    flock -n 9 || die "Cannot acquire lock: $LOCK_FILE"
  fi
  echo "$$" >"$LOCK_PID_FILE"
  # Mark fd 9 close-on-exec so no child we spawn can hold the lock open.
  if command -v python3 >/dev/null 2>&1; then
    python3 -c "import fcntl,os; fcntl.fcntl(9, fcntl.F_SETFD, fcntl.FD_CLOEXEC)" 2>/dev/null || true
  fi
}

# ---------------------------------------------------------------------------
# Backend detection
# ---------------------------------------------------------------------------

detect_firewall_backend() {
  # Prefer nftables when the kernel nft API works. Many Ubuntu systems have
  # both nft and iptables-nft; using a dedicated nft table is the safest
  # isolation from UFW/firewalld rules.
  if command -v nft >/dev/null 2>&1 && run_root nft list tables >/dev/null 2>&1; then
    printf 'nft'
    return 0
  fi
  if command -v iptables >/dev/null 2>&1 && command -v iptables-save >/dev/null 2>&1; then
    printf 'iptables'
    return 0
  fi
  die "Neither working nftables nor iptables found"
}

# ---------------------------------------------------------------------------
# Config parsing
# ---------------------------------------------------------------------------

parse_endpoint() {
  # Reads Endpoint = host:port from [Peer] and resolves host → IPv4.
  local conf="$1"
  local endpoint host port ip

  endpoint="$(
    awk '
      BEGIN { IGNORECASE=1 }
      /^\[Peer\]/ { in_peer=1; next }
      /^\[/ { in_peer=0 }
      in_peer && $1 ~ /^Endpoint/ {
        sub(/^[^=]*=[[:space:]]*/, "", $0)
        gsub(/[[:space:]]/, "", $0)
        print $0
        exit
      }
    ' "$conf"
  )"

  [[ -n "$endpoint" ]] || die "No Endpoint= found in $conf"

  if [[ "$endpoint" == \[*\]:* ]]; then
    die "IPv6 Endpoint is not supported by this manager yet: $endpoint"
  fi

  host="${endpoint%:*}"
  port="${endpoint##*:}"
  [[ "$host" != "$port" && -n "$port" ]] || die "Invalid Endpoint format: $endpoint"

  if [[ "$host" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    ip="$host"
  else
    ip="$(getent ahostsv4 "$host" | awk '{print $1; exit}')"
    [[ -n "$ip" ]] || die "Cannot resolve Endpoint host: $host"
  fi

  printf '%s %s %s\n' "$ip" "$port" "$endpoint"
}

strip_hooks_to_runtime_conf() {
  # CRITICAL: never let wg-quick PostUp/PostDown own the kill switch.
  # That is the exact failure class that left REJECT rules after wg stopped.
  local src="$1"
  local dst="$2"
  grep -vE '^[[:space:]]*(PreUp|PostUp|PreDown|PostDown)[[:space:]]*=' "$src" >"$dst"
  chmod 600 "$dst"
  if grep -qE '^[[:space:]]*(PreUp|PostUp|PreDown|PostDown)[[:space:]]*=' "$src"; then
    log "WARN" "Ignored Pre/Post Up/Down hooks in $src (manager owns firewall/DNS)"
  fi
}

# Rewrite AllowedIPs / Table for a handshake-safe bring-up.
# Full-tunnel (0.0.0.0/0) makes wg-quick install nft+policy routing that can
# drop handshake replies before the tunnel is alive — especially on filtered links.
write_handshake_conf() {
  local src="$1"
  local dst="$2"
  strip_hooks_to_runtime_conf "$src" "$dst"
  local tmp
  tmp="$(mktemp)"
  grep -vE '^[[:space:]]*(AllowedIPs|Table|Endpoint)[[:space:]]*=' "$dst" >"$tmp"

  grep -vE '^[[:space:]]*MTU[[:space:]]*=' "$tmp" >"${tmp}.2" && mv "${tmp}.2" "$tmp"

  awk -v wstunnel="${WSTUNNEL_ENABLED}" -v local_ep="${WSTUNNEL_LOCAL_UDP}" -v mtu="${WG_MTU}" '
    function close_iface() {
      if (iface && !table_done) { print "Table = off"; table_done=1 }
      if (iface && !mtu_done)   { print "MTU = " mtu;   mtu_done=1 }
    }
    BEGIN { iface=0; peer=0; table_done=0; mtu_done=0; allowed_done=0; endpoint_done=0 }
    /^\[Interface\]/ {
      iface=1; peer=0
      print
      next
    }
    /^\[Peer\]/ {
      close_iface()
      iface=0; peer=1
      print
      next
    }
    /^\[/ {
      close_iface()
      if (peer && !allowed_done) {
        print "AllowedIPs = 10.8.0.0/24"
        allowed_done=1
      }
      if (peer && wstunnel == "1" && !endpoint_done) {
        print "Endpoint = " local_ep
        endpoint_done=1
      }
      iface=0; peer=0
      print
      next
    }
    { print }
    END {
      close_iface()
      if (peer && !allowed_done) print "AllowedIPs = 10.8.0.0/24"
      if (peer && wstunnel == "1" && !endpoint_done) print "Endpoint = " local_ep
    }
  ' "$tmp" >"$dst"
  rm -f "$tmp"
  chmod 600 "$dst"
}

parse_peer_public_key() {
  local conf="$1"
  awk '
    BEGIN { IGNORECASE=1 }
    /^\[Peer\]/ { in_peer=1; next }
    /^\[/ { in_peer=0 }
    in_peer && $1 ~ /^PublicKey/ {
      sub(/^[^=]*=[[:space:]]*/, "", $0)
      gsub(/[[:space:]]/, "", $0)
      print $0
      exit
    }
  ' "$conf"
}

escalate_full_tunnel() {
  # After handshake: enable default routes through wg0 + fwmark (wg-quick style).
  local iface="$1"
  local peer_pub="$2"
  local table="${3:-51820}"

  log "INFO" "Escalating to full tunnel (AllowedIPs 0.0.0.0/0 + routes)"
  run_root wg set "$iface" peer "$peer_pub" allowed-ips "0.0.0.0/0,::/0"

  # IPv4 policy routing (same idea as wg-quick)
  run_root wg set "$iface" fwmark "$table"
  run_root ip -4 route add 0.0.0.0/0 dev "$iface" table "$table" 2>/dev/null || true
  if ! run_root ip -4 rule show | grep -q "not from all fwmark 0x$(printf '%x' "$table") lookup $table"; then
    run_root ip -4 rule add not fwmark "$table" table "$table" 2>/dev/null || true
  fi
  if ! run_root ip -4 rule show | grep -q "lookup main suppress_prefixlength 0"; then
    run_root ip -4 rule add table main suppress_prefixlength 0 2>/dev/null || true
  fi
  run_root sysctl -q net.ipv4.conf.all.src_valid_mark=1 2>/dev/null || true

  # IPv6 (best-effort)
  run_root ip -6 route add ::/0 dev "$iface" table "$table" 2>/dev/null || true
  run_root ip -6 rule add not fwmark "$table" table "$table" 2>/dev/null || true
  run_root ip -6 rule add table main suppress_prefixlength 0 2>/dev/null || true

  log "INFO" "Full tunnel routes active"
}

parse_route_via_dev() {
  # Sets locals via out-params: prints "gw|dev" from a route line / ip route get line.
  local line="$1" gw="" dev="" tok prev=""
  for tok in $line; do
    if [[ "$prev" == "via" ]]; then gw="$tok"; fi
    if [[ "$prev" == "dev" ]]; then dev="$tok"; fi
    prev="$tok"
  done
  printf '%s|%s' "$gw" "$dev"
}

# Clear ipv4.never-default left by a previous VPN session (common cause of
# "No IPv4 default route" on the next wg-on). Skip loopback.
restore_nm_never_default_all() {
  command -v nmcli >/dev/null 2>&1 || return 0
  local name device
  while IFS=: read -r name device; do
    [[ -n "$name" ]] || continue
    [[ "$device" == "lo" || "$name" == "lo" ]] && continue
    run_root nmcli con modify "$name" ipv4.never-default no ipv6.never-default no 2>/dev/null || true
    log "INFO" "NetworkManager: cleared never-default on ${name}"
  done < <(nmcli -t -f NAME,DEVICE con show --active 2>/dev/null | awk -F: 'NF && $2!="" {print $1":"$2}')
}

ensure_wan_default_route() {
  # If a previous VPN left the system without a default route, recover it.
  if [[ -n "$(ip -4 route show default 2>/dev/null | head -1 || true)" ]]; then
    return 0
  fi
  log "WARN" "No IPv4 default route — recovering WAN (clear NM never-default)"
  restore_nm_never_default_all
  # Re-activate primary connection so DHCP installs default again.
  if command -v nmcli >/dev/null 2>&1; then
    local name
    name="$(nmcli -t -f NAME,DEVICE,TYPE con show --active 2>/dev/null \
      | awk -F: '$3 ~ /wifi|802-11|ethernet|802-3/ && $2!="" {print $1; exit}')"
    if [[ -n "$name" ]]; then
      run_root nmcli con up "$name" 2>/dev/null || true
    fi
  fi
  local i
  for ((i = 1; i <= 15; i++)); do
    [[ -n "$(ip -4 route show default 2>/dev/null | head -1 || true)" ]] && return 0
    sleep 1
  done
  return 1
}

capture_wan_route() {
  local def gw dev parsed
  ensure_wan_default_route || true

  def="$(ip -4 route show default | head -1 || true)"
  if [[ -z "$def" ]]; then
    # Fallback: ask kernel how it would reach a public IP (works even if
    # "default" is briefly missing but interface+gateway exist).
    def="$(ip -4 route get 1.1.1.1 2>/dev/null | head -1 || true)"
  fi
  if [[ -z "$def" ]] && command -v nmcli >/dev/null 2>&1; then
    # Last resort: pull DEVICE + IP4.GATEWAY from NetworkManager.
    local nm_dev nm_gw
    nm_dev="$(nmcli -t -f DEVICE,TYPE,STATE device status 2>/dev/null \
      | awk -F: '$2 ~ /wifi|ethernet/ && $3 ~ /connected/ {print $1; exit}')"
    if [[ -n "$nm_dev" ]]; then
      nm_gw="$(nmcli -t -f IP4.GATEWAY device show "$nm_dev" 2>/dev/null \
        | awk -F: 'NR==1 {print $2; exit}')"
      if [[ -n "$nm_gw" ]]; then
        log "INFO" "Installing temporary default via NM (${nm_gw} dev ${nm_dev})"
        run_root ip -4 route replace default via "$nm_gw" dev "$nm_dev"
        def="default via ${nm_gw} dev ${nm_dev}"
      fi
    fi
  fi

  [[ -n "$def" ]] || die "No IPv4 default route found before VPN connect" \
    "Try: nmcli con modify <wifi> ipv4.never-default no && nmcli con up <wifi>" \
    "Or: sudo systemctl restart NetworkManager"

  parsed="$(parse_route_via_dev "$def")"
  gw="${parsed%%|*}"
  dev="${parsed#*|}"
  # ip route get format: "1.1.1.1 via GW dev DEV src ..."
  if [[ -z "$dev" ]]; then
    die "Could not parse default route device from: $def"
  fi
  # Skip tunnel/loopback devices for WAN capture.
  if [[ "$dev" == "wg0" || "$dev" == "lo" ]]; then
    die "WAN device looks wrong (${dev}) — restore Wi-Fi first, then wg-on"
  fi
  ORIG_DEFAULT_GW="$gw"
  ORIG_DEFAULT_DEV="$dev"
  log "INFO" "Captured WAN route: dev=${dev} gw=${gw:-none}"
}

# NetworkManager often re-adds "default via Wi-Fi" and steals traffic from wg0.
enforce_tunnel_default_route() {
  local iface="$1"
  local endpoint_ip="$2"
  [[ -n "${ORIG_DEFAULT_DEV:-}" ]] || capture_wan_route
  local i
  for ((i = 0; i < 5; i++)); do
    ip -4 route show default 2>/dev/null | grep -q "dev ${ORIG_DEFAULT_DEV}\\b" || break
    run_root ip -4 route del default dev "$ORIG_DEFAULT_DEV" 2>/dev/null || true
  done
  if [[ -n "${ORIG_DEFAULT_GW:-}" ]]; then
    run_root ip -4 route replace "${endpoint_ip}/32" via "$ORIG_DEFAULT_GW" dev "$ORIG_DEFAULT_DEV"
  else
    run_root ip -4 route replace "${endpoint_ip}/32" dev "$ORIG_DEFAULT_DEV"
  fi
  run_root ip -4 route replace default dev "$iface" metric 1
}

apply_nm_vpn_routing_on() {
  command -v nmcli >/dev/null 2>&1 || return 0
  [[ -n "${ORIG_DEFAULT_DEV:-}" ]] || return 0
  NM_WIFI_CON="$(nmcli -t -f NAME,DEVICE con show --active 2>/dev/null \
    | awk -F: -v d="$ORIG_DEFAULT_DEV" '$2==d {print $1; exit}')"
  [[ -n "$NM_WIFI_CON" ]] || return 0
  run_root nmcli con modify "$NM_WIFI_CON" ipv4.never-default yes ipv6.never-default yes 2>/dev/null || true
  log "INFO" "NetworkManager: never-default on ${NM_WIFI_CON} (${ORIG_DEFAULT_DEV})"
}

restore_nm_vpn_routing() {
  command -v nmcli >/dev/null 2>&1 || return 0
  local con="${NM_WIFI_CON:-}"
  if [[ -n "$con" ]]; then
    run_root nmcli con modify "$con" ipv4.never-default no ipv6.never-default no 2>/dev/null || true
    log "INFO" "NetworkManager: restored default route on ${con}"
  fi
  # Always clear never-default on every active link (session may have been lost).
  restore_nm_never_default_all
  NM_WIFI_CON=""
}

escalate_full_tunnel_wstunnel() {
  local iface="$1"
  local endpoint_ip="$2"
  local peer_pub="$3"

  [[ -n "${ORIG_DEFAULT_DEV:-}" ]] || capture_wan_route

  run_root wg set "$iface" peer "$peer_pub" allowed-ips "0.0.0.0/0,::/0"
  log "INFO" "Peer AllowedIPs expanded to 0.0.0.0/0,::/0"

  enforce_tunnel_default_route "$iface" "$endpoint_ip"
  apply_nm_vpn_routing_on
  log "INFO" "Full tunnel routes active (wstunnel mode, WAN pin: ${endpoint_ip}/32 via ${ORIG_DEFAULT_DEV})"
}

# Pin wg0 MTU and enable TCP PMTU discovery — critical for WG-over-wstunnel stability.
apply_tunnel_tuning() {
  local iface="$1"
  run_root ip link set dev "$iface" mtu "$WG_MTU"
  run_root ip link set dev "$iface" txqueuelen 1000 2>/dev/null || true
  run_root sysctl -q -w net.ipv4.tcp_mtu_probing=1 2>/dev/null || true
  run_root sysctl -q -w net.ipv4.tcp_slow_start_after_idle=0 2>/dev/null || true
  log "INFO" "Tunnel tuning: ${iface} MTU=${WG_MTU}, tcp_mtu_probing=1"
}

verify_tunnel_data_plane() {
  local iface="$1"
  if ping -I "$iface" -c 1 -W 5 10.8.0.1 >/dev/null 2>&1; then
    log "INFO" "Tunnel data plane OK (10.8.0.1 reachable on ${iface})"
    return 0
  fi
  return 1
}

# Confirm real internet egress through the tunnel by pinging a public host.
# Retries because the first packets after route change can be dropped.
verify_internet_egress() {
  local iface="$1"
  local host="${2:-8.8.8.8}"
  local tries="${3:-5}"
  local i
  for ((i = 1; i <= tries; i++)); do
    if ping -I "$iface" -c 1 -W 3 "$host" >/dev/null 2>&1; then
      log "INFO" "Internet egress OK (${host} reachable via ${iface}, try ${i})"
      return 0
    fi
    sleep 1
  done
  log "ERROR" "Internet egress FAILED (${host} unreachable via ${iface} after ${tries} tries)"
  return 1
}

# Fetch the public IP seen by the outside world and confirm it is the Sweden
# VPS exit IP. Uses IP-literal endpoints first (no DNS needed), so it works
# even if DNS through the tunnel is slow/blocked. DNS-based URLs are fallbacks.
# Prints the detected IP on stdout; returns non-zero if it does not match.
verify_public_ip_is_vpn() {
  local expected_ip="$1"
  local ip="" loc="" trace=""

  trace="$(curl -4 --noproxy '*' -fsS --max-time 8 "https://1.1.1.1/cdn-cgi/trace" 2>/dev/null || true)"
  ip="$(sed -n 's/^ip=//p' <<<"$trace" | tr -d '[:space:]')"
  loc="$(sed -n 's/^loc=//p' <<<"$trace" | tr -d '[:space:]')"

  if [[ -z "$ip" ]]; then
    local url
    local urls=("$CONNECT_VERIFY_URL" "https://api.ipify.org" "https://ifconfig.me/ip")
    for url in "${urls[@]}"; do
      ip="$(curl -4 --noproxy '*' -fsS --max-time 6 "$url" 2>/dev/null | tr -d '[:space:]' || true)"
      [[ -n "$ip" ]] && break
    done
  fi

  if [[ -z "$ip" ]]; then
    log "ERROR" "Public IP check FAILED — no endpoint reachable"
    return 1
  fi
  printf '%s' "$ip"
  if [[ "$ip" != "$expected_ip" ]]; then
    return 2
  fi
  if [[ -n "$loc" && "$loc" != "SE" ]]; then
    log "ERROR" "Geo check FAILED — loc=${loc}, expected SE (sweden)"
    return 2
  fi
  return 0
}

# ---------------------------------------------------------------------------
# wstunnel — WireGuard over TLS (TCP 8443; 443 is VLESS)
# ---------------------------------------------------------------------------

wstunnel_arch() {
  local m
  m="$(uname -m)"
  case "$m" in
    x86_64|amd64) printf 'linux_amd64' ;;
    aarch64|arm64) printf 'linux_arm64' ;;
    *) die "Unsupported CPU for wstunnel download: $m" ;;
  esac
}

ensure_wstunnel_binary() {
  if [[ -x "$WSTUNNEL_BIN" ]]; then
    return 0
  fi
  local arch url dir tmp
  arch="$(wstunnel_arch)"
  dir="$(dirname "$WSTUNNEL_BIN")"
  mkdir -p "$dir"
  url="https://github.com/erebe/wstunnel/releases/download/v${WSTUNNEL_VERSION}/wstunnel_${WSTUNNEL_VERSION}_${arch}.tar.gz"
  tmp="$(mktemp -d)"
  log "INFO" "Downloading wstunnel v${WSTUNNEL_VERSION} (${arch})"
  curl -fsSL "$url" | tar -xzf - -C "$tmp"
  install -m 755 "$tmp/wstunnel" "$WSTUNNEL_BIN"
  rm -rf "$tmp"
}

wstunnel_running() {
  [[ -f "$WSTUNNEL_PID_FILE" ]] && kill -0 "$(cat "$WSTUNNEL_PID_FILE")" 2>/dev/null
}

wstunnel_ssh_running() {
  [[ -f "$WSTUNNEL_SSH_PID_FILE" ]] && kill -0 "$(cat "$WSTUNNEL_SSH_PID_FILE")" 2>/dev/null
}

stop_wstunnel_ssh_forward() {
  if wstunnel_ssh_running; then
    log "INFO" "Stopping wstunnel SSH forward (pid $(cat "$WSTUNNEL_SSH_PID_FILE"))"
    kill "$(cat "$WSTUNNEL_SSH_PID_FILE")" 2>/dev/null || true
    sleep 0.2
    kill -9 "$(cat "$WSTUNNEL_SSH_PID_FILE")" 2>/dev/null || true
  fi
  rm -f "$WSTUNNEL_SSH_PID_FILE"
  pkill -f "ssh .* -L 127.0.0.1:${WSTUNNEL_LOCAL_WSS_PORT}:127.0.0.1:${WSTUNNEL_REMOTE_PORT}" 2>/dev/null || true
}

start_wstunnel_ssh_forward() {
  stop_wstunnel_ssh_forward
  log "INFO" "Starting SSH LocalForward 127.0.0.1:${WSTUNNEL_LOCAL_WSS_PORT} → ${WSTUNNEL_SSH_HOST}:127.0.0.1:${WSTUNNEL_REMOTE_PORT}"

  local ssh_user="${SUDO_USER:-}"
  local ssh_pid=""
  local ssh_launch
  ssh_launch=$(cat <<EOF
nohup ssh -N \
  -o BatchMode=yes \
  -o ExitOnForwardFailure=yes \
  -o ServerAliveInterval=20 \
  -o ServerAliveCountMax=3 \
  -L 127.0.0.1:${WSTUNNEL_LOCAL_WSS_PORT}:127.0.0.1:${WSTUNNEL_REMOTE_PORT} \
  ${WSTUNNEL_SSH_HOST} >>'${WSTUNNEL_LOG}' 2>&1 &
echo \$!
EOF
)
  (
    exec 9>&-
    if [[ -n "$ssh_user" && "$ssh_user" != "root" && "$(id -u)" -eq 0 ]]; then
      # Keep using the user's SSH key/config when wg-on runs under sudo.
      ssh_pid="$(sudo -u "$ssh_user" -H bash -c "$ssh_launch")"
    else
      ssh_pid="$(bash -c "$ssh_launch")"
    fi
    echo "$ssh_pid" >"$WSTUNNEL_SSH_PID_FILE"
  )

  local i
  for ((i = 1; i <= 15; i++)); do
    if wstunnel_ssh_running && ss -tln 2>/dev/null | grep -q "127.0.0.1:${WSTUNNEL_LOCAL_WSS_PORT}\\b"; then
      log "INFO" "SSH forward ready (127.0.0.1:${WSTUNNEL_LOCAL_WSS_PORT})"
      return 0
    fi
    sleep 1
  done
  log "ERROR" "SSH forward failed — log:"
  tail -20 "$WSTUNNEL_LOG" >&2 || true
  die "SSH LocalForward to wstunnel did not bind 127.0.0.1:${WSTUNNEL_LOCAL_WSS_PORT}"
}

stop_wstunnel() {
  if wstunnel_running; then
    log "INFO" "Stopping wstunnel client (pid $(cat "$WSTUNNEL_PID_FILE"))"
    kill "$(cat "$WSTUNNEL_PID_FILE")" 2>/dev/null || true
    sleep 0.5
    kill -9 "$(cat "$WSTUNNEL_PID_FILE")" 2>/dev/null || true
  fi
  rm -f "$WSTUNNEL_PID_FILE"
  pkill -f "wstunnel client.*${WSTUNNEL_REMOTE_HOST}" 2>/dev/null || true
  pkill -f "wstunnel client.*127.0.0.1:${WSTUNNEL_LOCAL_WSS_PORT}" 2>/dev/null || true
  stop_wstunnel_ssh_forward
}

start_wstunnel_client() {
  ensure_wstunnel_binary
  stop_wstunnel

  local url
  local -a extra_args=()
  : >"$WSTUNNEL_LOG"

  if [[ "${WSTUNNEL_VIA_SSH}" == "1" ]]; then
    start_wstunnel_ssh_forward
    url="wss://127.0.0.1:${WSTUNNEL_LOCAL_WSS_PORT}"
    extra_args+=(--tls-sni-override "${WSTUNNEL_TLS_SNI}")
    log "INFO" "Starting wstunnel client → ${url} via SSH (local UDP ${WSTUNNEL_LOCAL_UDP})"
  else
    url="wss://${WSTUNNEL_REMOTE_HOST}:${WSTUNNEL_REMOTE_PORT}"
    extra_args+=(--tls-sni-override "${WSTUNNEL_TLS_SNI}")
    log "INFO" "Starting wstunnel client → ${url} (local UDP ${WSTUNNEL_LOCAL_UDP})"
  fi
  if [[ -n "${WSTUNNEL_PATH_PREFIX}" ]]; then
    extra_args+=(-P "${WSTUNNEL_PATH_PREFIX}")
  fi

  (
    # Prevent inherited wg-vpn lock fd from being held by background process.
    exec 9>&-
    export TOKIO_WORKER_THREADS="${TOKIO_WORKER_THREADS:-4}"
    nohup "$WSTUNNEL_BIN" client \
      -c "${WSTUNNEL_CONN_IDLE}" \
      --websocket-ping-frequency "${WSTUNNEL_WS_PING_SEC}s" \
      "${extra_args[@]}" \
      -L "udp://${WSTUNNEL_LOCAL_PORT}:${WSTUNNEL_REMOTE_UDP}?timeout_sec=${WSTUNNEL_UDP_TIMEOUT_SEC}" \
      "$url" \
      >>"$WSTUNNEL_LOG" 2>&1 &
    echo $! >"$WSTUNNEL_PID_FILE"
  )

  local i
  for ((i = 1; i <= 15; i++)); do
    if wstunnel_running; then
      if ss -ulnp 2>/dev/null | grep -q ":${WSTUNNEL_LOCAL_PORT}\\b"; then
        log "INFO" "wstunnel client ready (UDP 127.0.0.1:${WSTUNNEL_LOCAL_PORT})"
        return 0
      fi
    else
      log "ERROR" "wstunnel exited early — log:"
      tail -20 "$WSTUNNEL_LOG" >&2 || true
      die "wstunnel client failed to start"
    fi
    sleep 1
  done
  die "wstunnel client did not bind ${WSTUNNEL_LOCAL_UDP} in time"
}

transport_endpoint_for_killswitch() {
  # Prints: ip port proto  (proto = tcp for wstunnel/ssh, udp for direct WG)
  if [[ "${WSTUNNEL_ENABLED}" == "1" && "${WSTUNNEL_VIA_SSH}" == "1" ]]; then
    # WSS rides inside SSH — kill switch must allow TCP/22, not public :8443.
    printf '%s %s tcp\n' "$WSTUNNEL_REMOTE_HOST" "22"
  elif [[ "${WSTUNNEL_ENABLED}" == "1" ]]; then
    printf '%s %s tcp\n' "$WSTUNNEL_REMOTE_HOST" "$WSTUNNEL_REMOTE_PORT"
  else
    parse_endpoint "$WG_CONF" | awk '{print $1, $2, "udp"}'
  fi
}

# ---------------------------------------------------------------------------
# Firewall backup / emergency restore
# ---------------------------------------------------------------------------

save_firewall_backup() {
  local backend="$1"
  log "INFO" "Saving firewall backup (backend=$backend)"
  case "$backend" in
    nft)
      run_root nft list ruleset >"$FW_BACKUP_NFT"
      ;;
    iptables)
      run_root iptables-save >"$FW_BACKUP_V4"
      if command -v ip6tables-save >/dev/null 2>&1; then
        run_root ip6tables-save >"$FW_BACKUP_V6"
      else
        : >"$FW_BACKUP_V6"
      fi
      ;;
  esac
}

emergency_restore_firewall() {
  # Used only when connect fails mid-flight OR remove_killswitch cannot
  # cleanly delete our artifacts. Restores the pre-connect snapshot.
  local backend="$1"
  log "WARN" "Emergency firewall restore from pre-connect snapshot"
  case "$backend" in
    nft)
      if [[ -s "$FW_BACKUP_NFT" ]]; then
        # Flushing then loading the saved ruleset is intentional emergency
        # recovery: it returns the machine to the exact pre-VPN state.
        run_root nft flush ruleset || true
        run_root nft -f "$FW_BACKUP_NFT" || true
      fi
      ;;
    iptables)
      [[ -s "$FW_BACKUP_V4" ]] && run_root iptables-restore <"$FW_BACKUP_V4" || true
      [[ -s "$FW_BACKUP_V6" ]] && run_root ip6tables-restore <"$FW_BACKUP_V6" || true
      ;;
  esac
}

# ---------------------------------------------------------------------------
# Kill switch — nftables
# ---------------------------------------------------------------------------

nft_table_exists() {
  run_root nft list table $NFT_TABLE >/dev/null 2>&1
}

apply_killswitch_nft() {
  local endpoint_ip="$1"
  local endpoint_port="$2"
  local iface="$3"
  local proto="${4:-udp}"
  local wan_dev="${5:-${ORIG_DEFAULT_DEV:-}}"
  local tcp_mss=$((WG_MTU - WG_MSS_CLAMP_OFFSET))
  local wan_rule=""

  if [[ -n "$wan_dev" && "$wan_dev" != "$iface" ]]; then
    wan_rule="oifname \"${wan_dev}\" reject"
  fi

  log "INFO" "Applying nftables kill switch (table ${NFT_TABLE}, ${proto}/${endpoint_port}, block WAN=${wan_dev:-none})"

  if nft_table_exists; then
    log "INFO" "Removing existing ${NFT_TABLE} before recreate (idempotent)"
    run_root nft delete table $NFT_TABLE
  fi

  run_root nft -f - <<EOF
table ${NFT_TABLE} {
  chain output {
    type filter hook output priority 100; policy drop;

    oifname "lo" accept
    ip daddr ${endpoint_ip} ${proto} dport ${endpoint_port} accept
    oifname "${iface}" tcp flags syn tcp option maxseg size set ${tcp_mss}
    oifname "${iface}" accept
    ${wan_rule}
    reject
  }

  chain forward {
    type filter hook forward priority 100; policy drop;
    oifname "${iface}" tcp flags syn tcp option maxseg size set ${tcp_mss}
    iifname "${iface}" accept
    oifname "${iface}" accept
    ${wan_rule}
    reject
  }
}
EOF

  log "INFO" "nftables kill switch active (TCP MSS=${tcp_mss})"
}

remove_killswitch_nft() {
  if nft_table_exists; then
    log "INFO" "Deleting nftables table ${NFT_TABLE}"
    run_root nft delete table $NFT_TABLE
  else
    log "INFO" "nftables table ${NFT_TABLE} already absent (idempotent)"
  fi
}

# ---------------------------------------------------------------------------
# Kill switch — iptables
# ---------------------------------------------------------------------------

iptables_jump_exists() {
  local bin="$1"
  local chain="$2"
  run_root "$bin" -C OUTPUT -j "$chain" >/dev/null 2>&1
}

apply_killswitch_iptables() {
  local endpoint_ip="$1"
  local endpoint_port="$2"
  local iface="$3"
  local proto="${4:-udp}"
  local wan_dev="${5:-${ORIG_DEFAULT_DEV:-}}"

  log "INFO" "Applying iptables kill switch (${proto}/${endpoint_port}, block WAN=${wan_dev:-none})"

  # IPv4 — recreate chain contents every time (idempotent).
  run_root iptables -N "$IPT_CHAIN" 2>/dev/null || true
  run_root iptables -F "$IPT_CHAIN"
  run_root iptables -A "$IPT_CHAIN" -o lo -j ACCEPT
  if [[ "$proto" == "tcp" ]]; then
    run_root iptables -A "$IPT_CHAIN" -p tcp -d "$endpoint_ip" --dport "$endpoint_port" -j ACCEPT
  else
    run_root iptables -A "$IPT_CHAIN" -p udp -d "$endpoint_ip" --dport "$endpoint_port" -j ACCEPT
  fi
  run_root iptables -A "$IPT_CHAIN" -o "$iface" -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu
  run_root iptables -A "$IPT_CHAIN" -o "$iface" -j ACCEPT
  if [[ -n "$wan_dev" && "$wan_dev" != "$iface" ]]; then
    run_root iptables -A "$IPT_CHAIN" -o "$wan_dev" -j REJECT --reject-with icmp-port-unreachable
  fi
  run_root iptables -A "$IPT_CHAIN" -j REJECT --reject-with icmp-port-unreachable

  if ! iptables_jump_exists iptables "$IPT_CHAIN"; then
    run_root iptables -I OUTPUT 1 -j "$IPT_CHAIN"
  fi

  # IPv6 — block everything except lo + wg iface (no IPv6 endpoint assumed).
  if command -v ip6tables >/dev/null 2>&1; then
    run_root ip6tables -N "$IP6T_CHAIN" 2>/dev/null || true
    run_root ip6tables -F "$IP6T_CHAIN"
    run_root ip6tables -A "$IP6T_CHAIN" -o lo -j ACCEPT
    run_root ip6tables -A "$IP6T_CHAIN" -o "$iface" -j ACCEPT
    run_root ip6tables -A "$IP6T_CHAIN" -j REJECT --reject-with icmp6-port-unreachable
    if ! iptables_jump_exists ip6tables "$IP6T_CHAIN"; then
      run_root ip6tables -I OUTPUT 1 -j "$IP6T_CHAIN"
    fi
  fi

  log "INFO" "iptables kill switch active"
}

remove_killswitch_iptables() {
  log "INFO" "Removing iptables kill switch chains"

  if iptables_jump_exists iptables "$IPT_CHAIN"; then
    run_root iptables -D OUTPUT -j "$IPT_CHAIN" || true
  fi
  if run_root iptables -L "$IPT_CHAIN" >/dev/null 2>&1; then
    run_root iptables -F "$IPT_CHAIN" || true
    run_root iptables -X "$IPT_CHAIN" || true
  fi

  if command -v ip6tables >/dev/null 2>&1; then
    if iptables_jump_exists ip6tables "$IP6T_CHAIN"; then
      run_root ip6tables -D OUTPUT -j "$IP6T_CHAIN" || true
    fi
    if run_root ip6tables -L "$IP6T_CHAIN" >/dev/null 2>&1; then
      run_root ip6tables -F "$IP6T_CHAIN" || true
      run_root ip6tables -X "$IP6T_CHAIN" || true
    fi
  fi
}

apply_killswitch() {
  local backend="$1" endpoint_ip="$2" endpoint_port="$3" iface="$4" proto="${5:-udp}"
  local wan_dev="${6:-${ORIG_DEFAULT_DEV:-}}"
  case "$backend" in
    nft) apply_killswitch_nft "$endpoint_ip" "$endpoint_port" "$iface" "$proto" "$wan_dev" ;;
    iptables) apply_killswitch_iptables "$endpoint_ip" "$endpoint_port" "$iface" "$proto" "$wan_dev" ;;
    *) die "Unknown firewall backend: $backend" ;;
  esac
}

remove_killswitch() {
  local backend="$1"
  case "$backend" in
    nft) remove_killswitch_nft ;;
    iptables) remove_killswitch_iptables ;;
    *) log "WARN" "Unknown backend during remove: $backend" ;;
  esac
}

killswitch_residue_present() {
  local backend="$1"
  case "$backend" in
    nft)
      nft_table_exists && return 0
      return 1
      ;;
    iptables)
      run_root iptables -L "$IPT_CHAIN" >/dev/null 2>&1 && return 0
      command -v ip6tables >/dev/null 2>&1 && run_root ip6tables -L "$IP6T_CHAIN" >/dev/null 2>&1 && return 0
      return 1
      ;;
  esac
  return 1
}

# ---------------------------------------------------------------------------
# DNS backup / apply / restore
# ---------------------------------------------------------------------------

IPV6_BACKUP="${STATE_DIR}/ipv6-backup.env"

disable_ipv6_leak() {
  log "INFO" "Disabling IPv6 egress (leak guard)"
  {
    echo "ALL_DISABLE=$(sysctl -n net.ipv6.conf.all.disable_ipv6 2>/dev/null || echo 0)"
    echo "DEFAULT_DISABLE=$(sysctl -n net.ipv6.conf.default.disable_ipv6 2>/dev/null || echo 0)"
  } >"$IPV6_BACKUP"
  run_root sysctl -q -w net.ipv6.conf.all.disable_ipv6=1 2>/dev/null || true
  run_root sysctl -q -w net.ipv6.conf.default.disable_ipv6=1 2>/dev/null || true
}

restore_ipv6() {
  if [[ ! -f "$IPV6_BACKUP" ]]; then
    return 0
  fi
  local all_disable default_disable
  # shellcheck source=/dev/null
  source "$IPV6_BACKUP"
  all_disable="${ALL_DISABLE:-0}"
  default_disable="${DEFAULT_DISABLE:-0}"
  run_root sysctl -q -w "net.ipv6.conf.all.disable_ipv6=${all_disable}" 2>/dev/null || true
  run_root sysctl -q -w "net.ipv6.conf.default.disable_ipv6=${default_disable}" 2>/dev/null || true
  rm -f "$IPV6_BACKUP"
  log "INFO" "IPv6 settings restored"
}

save_dns_backup() {
  log "INFO" "Saving DNS configuration"
  {
    echo "HAS_RESOLVECTL=0"
    echo "HAS_RESOLV_SYMLINK=0"
    if command -v resolvectl >/dev/null 2>&1; then
      echo "HAS_RESOLVECTL=1"
      # Capture per-link DNS for later human debugging (restore uses resolvectl revert).
      resolvectl status >"${STATE_DIR}/resolvectl-status.bak" 2>/dev/null || true
    fi
    if [[ -L /etc/resolv.conf ]]; then
      echo "HAS_RESOLV_SYMLINK=1"
      echo "RESOLV_TARGET=$(readlink /etc/resolv.conf)"
    elif [[ -f /etc/resolv.conf ]]; then
      cp -a /etc/resolv.conf "$RESOLV_BACKUP"
      echo "HAS_RESOLV_FILE=1"
    fi
  } >"$DNS_BACKUP"
}

apply_dns_leak_guard() {
  local iface="$1"
  local dns_servers="${2:-1.1.1.1 1.0.0.1}"

  log "INFO" "Applying DNS leak guard on ${iface} → ${dns_servers}"

  if command -v resolvectl >/dev/null 2>&1; then
    # '~.' makes this interface the DNS route for all queries (systemd-resolved).
    run_root resolvectl dns "$iface" $dns_servers
    run_root resolvectl domain "$iface" '~.'
    run_root resolvectl default-route "$iface" true
    run_root resolvectl llmnr "$iface" no
    run_root resolvectl mdns "$iface" no
    return 0
  fi

  # Fallback: rewrite resolv.conf only if it is a regular file (not a symlink
  # managed by resolvconf/NetworkManager — those we refuse to clobber).
  if [[ -f /etc/resolv.conf && ! -L /etc/resolv.conf ]]; then
    {
      echo "# Managed by wg-vpn — do not edit while VPN is connected"
      for s in $dns_servers; do
        echo "nameserver $s"
      done
    } | run_root tee /etc/resolv.conf >/dev/null
    return 0
  fi

  log "WARN" "Could not harden DNS automatically; rely on DNS= in WireGuard config"
}

restore_dns() {
  local iface="$1"

  log "INFO" "Restoring DNS configuration"
  if [[ ! -f "$DNS_BACKUP" ]]; then
    log "INFO" "No DNS backup present (idempotent)"
    if command -v resolvectl >/dev/null 2>&1; then
      run_root resolvectl revert "$iface" 2>/dev/null || true
    fi
    return 0
  fi

  # shellcheck disable=SC1090
  source "$DNS_BACKUP"

  if [[ "${HAS_RESOLVECTL:-0}" == "1" ]] && command -v resolvectl >/dev/null 2>&1; then
    run_root resolvectl revert "$iface" 2>/dev/null || true
  fi

  if [[ "${HAS_RESOLV_FILE:-0}" == "1" && -f "$RESOLV_BACKUP" ]]; then
    run_root cp -a "$RESOLV_BACKUP" /etc/resolv.conf
  fi
}

# ---------------------------------------------------------------------------
# WireGuard lifecycle
# ---------------------------------------------------------------------------

wg_iface_exists() {
  local iface="$1"
  ip link show "$iface" >/dev/null 2>&1
}

# wg-quick (and AppArmor on Ubuntu) expects configs under /etc/wireguard/.
# Using /run/wg-vpn/*.conf causes: "Permission denied" when wg-quick reads it.
etc_wg_conf() {
  printf '/etc/wireguard/%s.conf' "$1"
}

stop_wireguard() {
  local iface="$1"
  local table=51820

  log "INFO" "Stopping WireGuard interface ${iface}"

  # Remove routes/rules we may have added in escalate_full_tunnel (Table=off path).
  run_root ip -4 route flush table "$table" 2>/dev/null || true
  run_root ip -6 route flush table "$table" 2>/dev/null || true
  while run_root ip -4 rule del not fwmark "$table" table "$table" 2>/dev/null; do :; done
  while run_root ip -6 rule del not fwmark "$table" table "$table" 2>/dev/null; do :; done
  while run_root ip -4 rule del table main suppress_prefixlength 0 2>/dev/null; do :; done
  while run_root ip -6 rule del table main suppress_prefixlength 0 2>/dev/null; do :; done

  # Restore pre-VPN default route if we switched to wstunnel full-tunnel mode.
  if [[ -n "${ORIG_DEFAULT_DEV:-}" ]]; then
    if [[ -n "${ORIG_DEFAULT_GW:-}" ]]; then
      run_root ip -4 route replace default via "$ORIG_DEFAULT_GW" dev "$ORIG_DEFAULT_DEV" 2>/dev/null || true
    else
      run_root ip -4 route replace default dev "$ORIG_DEFAULT_DEV" 2>/dev/null || true
    fi
  fi

  if wg_iface_exists "$iface"; then
    run_root wg-quick down "$iface" 2>/dev/null \
      || run_root ip link delete "$iface" 2>/dev/null \
      || true
  else
    log "INFO" "Interface ${iface} already absent (idempotent)"
  fi

  if wg_iface_exists "$iface"; then
    log "WARN" "Force-deleting lingering interface ${iface}"
    run_root ip link delete "$iface" || true
  fi
}

start_wireguard() {
  local iface="$1"
  local src_conf="$2"
  local staged="${STATE_DIR}/${iface}.runtime.conf"
  local etc_conf
  etc_conf="$(etc_wg_conf "$iface")"

  [[ -f "$src_conf" ]] || die "WireGuard config not found: $src_conf"
  # Handshake-safe conf: no 0.0.0.0/0 yet (avoids wg-quick nft dropping replies).
  write_handshake_conf "$src_conf" "$staged"

  if wg_iface_exists "$iface"; then
    log "WARN" "Interface ${iface} already exists — bringing it down first"
    stop_wireguard "$iface"
  fi

  if run_root test -f "$etc_conf" && [[ ! -f "${STATE_DIR}/${iface}.conf.pre-wg-vpn" ]]; then
    run_root cp "$etc_conf" "${STATE_DIR}/${iface}.conf.pre-wg-vpn" 2>/dev/null \
      || cp "$etc_conf" "${STATE_DIR}/${iface}.conf.pre-wg-vpn" 2>/dev/null \
      || true
  fi
  run_root install -m 600 -o root -g root "$staged" "$etc_conf"

  log "INFO" "Starting WireGuard (handshake mode: AllowedIPs=10.8.0.0/24, Table=off)"
  run_root wg-quick up "$iface" || die "wg-quick up failed for ${iface}"

  wg_iface_exists "$iface" || die "WireGuard interface ${iface} did not appear"
  log "INFO" "WireGuard interface ${iface} is up (handshake mode)"
}

wait_for_handshake() {
  local iface="$1"
  local timeout="$2"
  local i hs now age

  log "INFO" "Waiting up to ${timeout}s for WireGuard handshake on ${iface}"
  for ((i = 1; i <= timeout; i++)); do
    hs="$(run_root wg show "$iface" latest-handshakes 2>/dev/null | awk '{print $2; exit}')"
    if [[ -n "$hs" && "$hs" != "0" ]]; then
      now="$(date +%s)"
      age=$((now - hs))
      if [[ "$age" -ge 0 && "$age" -lt 180 ]]; then
        log "INFO" "Handshake OK (age=${age}s)"
        return 0
      fi
    fi
    if (( i % 2 == 0 )); then
      status_connecting "waiting for Sweden handshake… ${i}s/${timeout}s"
    fi
    sleep 1
  done

  log "ERROR" "Handshake dump:"
  run_root wg show "$iface" >&2 || true
  return 1
}

# ---------------------------------------------------------------------------
# Session state
# ---------------------------------------------------------------------------

write_session() {
  local backend="$1" iface="$2" endpoint_ip="$3" endpoint_port="$4" proto="${5:-udp}"
  cat >"$SESSION_FILE" <<EOF
CONNECTED_AT="$(date -Iseconds)"
FIREWALL_BACKEND="${backend}"
WG_IFACE="${iface}"
ENDPOINT_IP="${endpoint_ip}"
ENDPOINT_PORT="${endpoint_port}"
TRANSPORT_PROTO="${proto}"
WSTUNNEL_ENABLED="${WSTUNNEL_ENABLED}"
ORIG_DEFAULT_GW="${ORIG_DEFAULT_GW}"
ORIG_DEFAULT_DEV="${ORIG_DEFAULT_DEV}"
NM_WIFI_CON="${NM_WIFI_CON}"
WG_CONF="${WG_CONF}"
EOF
  chmod 600 "$SESSION_FILE"
}

clear_session() {
  rm -f "$SESSION_FILE" \
    "$FW_BACKUP_NFT" "$FW_BACKUP_V4" "$FW_BACKUP_V6" \
    "$DNS_BACKUP" "$RESOLV_BACKUP" \
    "${STATE_DIR}/resolvectl-status.bak" \
    "${STATE_DIR}/${WG_IFACE}.runtime.conf" \
    "$WSTUNNEL_PID_FILE" \
    "$LOCK_PID_FILE" 2>/dev/null || true
}

load_session() {
  if [[ -f "$SESSION_FILE" && -r "$SESSION_FILE" ]]; then
    # shellcheck disable=SC1090
    source "$SESSION_FILE"
    return 0
  fi
  if [[ -f "$SESSION_FILE" && ! -r "$SESSION_FILE" ]]; then
    log "WARN" "Session exists but is not readable (run status with sudo)"
  fi
  return 1
}

session_active() {
  [[ -f "$SESSION_FILE" ]] && wg_iface_exists "${WG_IFACE}"
}

# ---------------------------------------------------------------------------
# Full rollback / disconnect primitives
# ---------------------------------------------------------------------------

full_teardown() {
  # Always safe to call. Order matters:
  # 1) Remove kill switch FIRST so a failed wg-quick down cannot leave us offline.
  # 2) Restore DNS.
  # 3) Stop WireGuard.
  # 4) Verify residue; emergency restore if needed.
  local backend="${1:-}"
  local iface="${2:-$WG_IFACE}"

  if [[ -z "$backend" ]]; then
    backend="$(detect_firewall_backend)"
  fi

  log "INFO" "Teardown start (backend=$backend iface=$iface)"

  stop_watchdog || true
  stop_local_proxy || true
  restore_nm_vpn_routing || true
  remove_killswitch "$backend" || true
  restore_ipv6 || true
  restore_dns "$iface" || true
  stop_wireguard "$iface" || true
  stop_wstunnel || true

  if killswitch_residue_present "$backend"; then
    log "WARN" "Kill-switch residue still present — emergency snapshot restore"
    emergency_restore_firewall "$backend"
    remove_killswitch "$backend" || true
  fi

  if wg_iface_exists "$iface"; then
    log "WARN" "Interface still present after teardown — force delete"
    run_root ip link delete "$iface" || true
  fi

  clear_session
  log "INFO" "Teardown complete"
}

# Nuclear network reset after VPN disconnect — clears any stuck nft rules and
# restarts NetworkManager so Wi-Fi/DNS/routing return to normal on Ubuntu.
flush_host_network_stack() {
  log "INFO" "Resetting host network stack (nft flush + NetworkManager restart)"

  if command -v nft >/dev/null 2>&1; then
    if run_root nft flush ruleset 2>/dev/null; then
      log "INFO" "nftables ruleset flushed"
    else
      log "WARN" "nft flush ruleset failed (may need sudo)"
    fi
  fi

  restore_nm_never_default_all || true

  if command -v systemctl >/dev/null 2>&1; then
    if systemctl list-unit-files NetworkManager.service 2>/dev/null | grep -qE '^NetworkManager\.service'; then
      if run_root systemctl restart NetworkManager; then
        log "INFO" "NetworkManager restarted — waiting for Wi-Fi default route"
        local i
        for ((i = 1; i <= 20; i++)); do
          if [[ -n "$(ip -4 route show default 2>/dev/null | head -1 || true)" ]]; then
            log "INFO" "WAN default route restored after ${i}s"
            break
          fi
          sleep 1
        done
      else
        log "WARN" "NetworkManager restart failed"
      fi
    else
      log "INFO" "NetworkManager not installed — skipped"
    fi
  fi

  log "INFO" "Host network stack reset complete"
}

verify_disconnected() {
  local backend="$1"
  local iface="$2"
  local ok=1

  if wg_iface_exists "$iface"; then
    log "ERROR" "VERIFY FAIL: interface ${iface} still exists"
    ok=0
  else
    log "INFO" "VERIFY OK: interface ${iface} gone"
  fi

  if killswitch_residue_present "$backend"; then
    log "ERROR" "VERIFY FAIL: kill-switch residue still present"
    ok=0
  else
    log "INFO" "VERIFY OK: no VPN firewall residue"
  fi

  if ping -c 1 -W 3 1.1.1.1 >/dev/null 2>&1 \
    || ping -c 1 -W 3 8.8.8.8 >/dev/null 2>&1; then
    log "INFO" "VERIFY OK: Internet reachable"
  else
    log "WARN" "VERIFY: ping failed (may be ICMP-blocked); trying HTTPS"
    if curl -4 -fsS --max-time 8 -o /dev/null https://1.1.1.1 2>/dev/null \
      || curl -4 -fsS --max-time 8 -o /dev/null https://example.com 2>/dev/null; then
      log "INFO" "VERIFY OK: HTTPS reachable"
    else
      log "ERROR" "VERIFY FAIL: no Internet after disconnect"
      ok=0
    fi
  fi

  [[ "$ok" -eq 1 ]]
}

# ---------------------------------------------------------------------------
# Connect / disconnect / status
# ---------------------------------------------------------------------------

cmd_connect() {
  require_root_helper
  with_lock

  LOG_FILE="${LOG_DIR}/wg-vpn-connect-$(date +%Y%m%d-%H%M%S).log"
  log "INFO" "Log file: $LOG_FILE"

  command -v wg >/dev/null || die "wireguard-tools (wg) not installed"
  command -v wg-quick >/dev/null || die "wg-quick not installed"
  [[ -f "$WG_CONF" ]] || die "Config not found: $WG_CONF" \
    "Create it or set WG_CONF=/path/to/conf"

  local backend endpoint_ip endpoint_port endpoint_proto endpoint_raw

  backend="$(detect_firewall_backend)"
  log "INFO" "Firewall backend: $backend"
  if [[ "${WSTUNNEL_ENABLED}" == "1" && "${WSTUNNEL_VIA_SSH}" == "1" ]]; then
    log "INFO" "Transport: wstunnel WSS via SSH (${WSTUNNEL_SSH_HOST}) → ${WSTUNNEL_REMOTE_HOST}:${WSTUNNEL_REMOTE_PORT}"
  elif [[ "${WSTUNNEL_ENABLED}" == "1" ]]; then
    log "INFO" "Transport: wstunnel WSS → ${WSTUNNEL_REMOTE_HOST}:${WSTUNNEL_REMOTE_PORT}"
  fi

  if session_active; then
    fail_closed_rearm_from_session
    start_watchdog
    start_local_proxy || log "WARN" "Proxy ports not ready — system VPN still active"
    status_connected "already up (iface=${WG_IFACE})"
    banner "OK" "Already connected" "iface=${WG_IFACE}" "backend=${FIREWALL_BACKEND:-$backend}" \
      "Watchdog: ON"
    return 0
  fi

  if proxy_session_active; then
    die "Proxy-only mode is active (wg-proxy-on)." \
      "Full tunnel needs a free system. Run: wg-proxy-off" \
      "Then: wg-on"
  fi

  # Orphan session (crash): fail-closed before reconnect — block Iran IP immediately.
  if [[ -f "$SESSION_FILE" ]] && load_session && ! wg_iface_exists "$WG_IFACE"; then
    fail_closed_rearm_from_session
  fi

  # If a previous crash left residue, clean it before starting.
  if [[ -f "$SESSION_FILE" ]] || killswitch_residue_present "$backend" || wg_iface_exists "$WG_IFACE"; then
    log "WARN" "Stale VPN state detected — cleaning before connect"
    full_teardown "$backend" "$WG_IFACE"
  fi

  read -r endpoint_ip endpoint_port endpoint_proto <<<"$(transport_endpoint_for_killswitch)"
  endpoint_raw="${endpoint_ip}:${endpoint_port} (${endpoint_proto})"
  log "INFO" "Kill-switch transport ${endpoint_raw}"

  save_firewall_backup "$backend"
  save_dns_backup

  capture_wan_route

  # ARM KILL SWITCH IMMEDIATELY — before wstunnel/WG handshake.
  # Previously kill switch was applied after handshake, leaving a window where
  # browsers/DNS could expose the real Iran IP during connect.
  apply_killswitch "$backend" "$endpoint_ip" "$endpoint_port" "$WG_IFACE" "$endpoint_proto"
  disable_ipv6_leak
  log "INFO" "Leak guards armed (kill switch + IPv6 off) — only wstunnel path allowed until tunnel up"

  if [[ "${WSTUNNEL_ENABLED}" == "1" ]]; then
    if [[ "${WSTUNNEL_VIA_SSH}" == "1" ]]; then
      status_connecting "wstunnel via SSH → Sweden ${WSTUNNEL_REMOTE_HOST}:22"
    else
      status_connecting "wstunnel TLS → Sweden ${WSTUNNEL_REMOTE_HOST}:${WSTUNNEL_REMOTE_PORT}"
    fi
    start_wstunnel_client
  else
    status_connecting "Sweden ${endpoint_ip}:${endpoint_port}"
  fi

  # Capture in global so rollback_guard (called from trap) can always see them.
  _RB_BACKEND="$backend"
  _RB_IFACE="$WG_IFACE"

  ROLLBACK_ON_EXIT=1
  rollback_guard() {
    if [[ "$ROLLBACK_ON_EXIT" -eq 1 ]]; then
      status_failed "rolling back to normal networking"
      log "ERROR" "Connect failed — automatic rollback"
      full_teardown "${_RB_BACKEND:-nft}" "${_RB_IFACE:-wg0}"
      banner "ERROR" "Rolled back to normal networking" "See log: $LOG_FILE"
    fi
  }
  trap rollback_guard EXIT
  trap 'ROLLBACK_ON_EXIT=1; rollback_guard; exit 1' ERR INT TERM

  # Phase 1: bring tunnel up in HANDSHAKE MODE (no full-tunnel nft/routes).
  # VPS already receives our packets and replies; full-tunnel wg-quick nft can
  # drop those replies on the client before handshake completes.
  start_wireguard "$WG_IFACE" "$WG_CONF"

  status_connecting "WireGuard interface up — handshaking with Sweden…"
  if ! wait_for_handshake "$WG_IFACE" "$HANDSHAKE_TIMEOUT_SEC"; then
    die "WireGuard handshake timed out after ${HANDSHAKE_TIMEOUT_SEC}s" \
      "Check wstunnel log: ${WSTUNNEL_LOG}"
  fi

  local peer_pub
  peer_pub="$(parse_peer_public_key "$WG_CONF")"
  [[ -n "$peer_pub" ]] || die "Cannot parse peer PublicKey from $WG_CONF"

  status_connecting "handshake OK — enabling full tunnel"
  if [[ "${WSTUNNEL_ENABLED}" == "1" ]]; then
    escalate_full_tunnel_wstunnel "$WG_IFACE" "$endpoint_ip" "$peer_pub"
  else
    escalate_full_tunnel "$WG_IFACE" "$peer_pub"
  fi
  apply_tunnel_tuning "$WG_IFACE"
  apply_dns_leak_guard "$WG_IFACE"

  if ! verify_tunnel_data_plane "$WG_IFACE"; then
    die "Tunnel data plane failed (cannot reach 10.8.0.1 over ${WG_IFACE})"
  fi

  # Phase 2: confirm real internet egress via the tunnel (ping 8.8.8.8).
  status_connecting "verifying internet through tunnel (ping 8.8.8.8)…"
  if ! verify_internet_egress "$WG_IFACE" "8.8.8.8" 5; then
    die "No internet through tunnel — ping 8.8.8.8 failed over ${WG_IFACE}"
  fi

  # Phase 3: confirm public IP is the Sweden VPS exit IP.
  status_connecting "verifying public IP is Sweden…"
  local public_ip="" ip_rc=0
  public_ip="$(verify_public_ip_is_vpn "$endpoint_ip")" || ip_rc=$?
  if [[ "$ip_rc" -eq 1 ]]; then
    die "Could not verify public IP — no IP-check endpoint reachable through tunnel"
  elif [[ "$ip_rc" -eq 2 ]]; then
    die "Public IP mismatch — got ${public_ip}, expected Sweden ${endpoint_ip} (traffic not exiting via VPN)"
  fi
  log "INFO" "Public IP via VPN: ${public_ip} (matches Sweden ${endpoint_ip})"

  write_session "$backend" "$WG_IFACE" "$endpoint_ip" "$endpoint_port" "$endpoint_proto"
  start_watchdog
  start_local_proxy || log "WARN" "Proxy ports not ready — system VPN still active"

  # Success — disable rollback trap so EXIT does not tear the VPN down.
  ROLLBACK_ON_EXIT=0
  trap - ERR INT TERM
  trap - EXIT

  status_connected "iface=${WG_IFACE}  ip=${public_ip:-unknown}  kill-switch=ON"
  banner "OK" "VPN CONNECTED" \
    "Interface: ${WG_IFACE}" \
    "Endpoint: ${endpoint_ip}:${endpoint_port}" \
    "Backend: ${backend}" \
    "Kill switch: ON" \
    "Public IP: ${public_ip:-unknown}" \
    "SOCKS5 proxy: ${PROXY_BIND}:${PROXY_SOCKS_PORT}" \
    "HTTP proxy: ${PROXY_BIND}:${PROXY_HTTP_PORT}" \
    "Terminal: eval \"\$(wg-vpn proxy-env)\"  or  proxy-on"
}

cmd_disconnect() {
  require_root_helper
  with_lock

  LOG_FILE="${LOG_DIR}/wg-vpn-disconnect-$(date +%Y%m%d-%H%M%S).log"
  log "INFO" "Log file: $LOG_FILE"

  local backend="${FIREWALL_BACKEND:-}"
  local iface="${WG_IFACE}"

  if load_session; then
    backend="${FIREWALL_BACKEND}"
    iface="${WG_IFACE}"
    log "INFO" "Loaded session: iface=$iface backend=$backend"
  else
    backend="$(detect_firewall_backend)"
    log "INFO" "No session file — performing idempotent cleanup (backend=$backend)"
  fi

  full_teardown "$backend" "$iface"

  # Flush + NM restart FIRST, then verify — internet cannot work until Wi-Fi
  # default route returns after NetworkManager comes back.
  flush_host_network_stack

  local disconnect_ok=0
  if verify_disconnected "$backend" "$iface"; then
    disconnect_ok=1
  else
    log "WARN" "Verification failed — attempting emergency firewall restore"
    emergency_restore_firewall "$backend"
    remove_killswitch "$backend" || true
    restore_dns "$iface" || true
    stop_wireguard "$iface" || true
    restore_nm_never_default_all || true
    clear_session
    # Give Wi-Fi a bit more time after emergency path.
    sleep 3
    if verify_disconnected "$backend" "$iface"; then
      disconnect_ok=1
    fi
  fi

  if [[ "$disconnect_ok" -eq 1 ]]; then
    status_disconnected "network restored — kill switch removed"
    banner "OK" "VPN DISCONNECTED" "Network restored" "No kill-switch residue"
    return 0
  fi

  # Soft success if VPN artifacts are gone even when ping is still settling.
  if ! wg_iface_exists "$iface" && ! killswitch_residue_present "$backend"; then
    log "WARN" "VPN residue gone; Internet check still flaky after NM restart"
    status_disconnected "VPN down — wait a few seconds for Wi-Fi"
    banner "OK" "VPN DISCONNECTED" "Kill switch removed" "If no Internet: wait 5s or restart Wi-Fi"
    return 0
  fi

  status_failed "disconnect incomplete — see commands below"
  banner "ERROR" "Disconnect incomplete — manual check needed" \
    "Run: sudo nft list tables | grep wg_vpn" \
    "Run: sudo iptables -L OUTPUT -n | head" \
    "Run: ip link show type wireguard" \
    "Log: $LOG_FILE"
  return 1
}

country_name_from_code() {
  local code="${1^^}"
  case "$code" in
    SE) printf 'sweden' ;;
    IR) printf 'iran' ;;
    US) printf 'united states' ;;
    GB|UK) printf 'united kingdom' ;;
    DE) printf 'germany' ;;
    FR) printf 'france' ;;
    NL) printf 'netherlands' ;;
    FI) printf 'finland' ;;
    NO) printf 'norway' ;;
    DK) printf 'denmark' ;;
    TR) printf 'turkey' ;;
    AE) printf 'uae' ;;
    CA) printf 'canada' ;;
    AU) printf 'australia' ;;
    JP) printf 'japan' ;;
    CN) printf 'china' ;;
    RU) printf 'russia' ;;
    IN) printf 'india' ;;
    '') printf 'unknown' ;;
    *) printf '%s' "${code,,}" ;;
  esac
}

fetch_public_ip_location() {
  # Cloudflare trace via raw IP — works with or without VPN (no DNS needed).
  # Optional arg $1 = socks5h URL to force check through local proxy.
  local via_proxy="${1:-}"
  local trace ip loc country
  if [[ -n "$via_proxy" ]]; then
    trace="$(curl -4 --noproxy '*' -fsS --max-time 12 -x "$via_proxy" \
      "https://1.1.1.1/cdn-cgi/trace" 2>/dev/null || true)"
  else
    trace="$(curl -4 --noproxy '*' -fsS --max-time 10 "https://1.1.1.1/cdn-cgi/trace" 2>/dev/null || true)"
  fi
  ip="$(sed -n 's/^ip=//p' <<<"$trace" | tr -d '[:space:]')"
  loc="$(sed -n 's/^loc=//p' <<<"$trace" | tr -d '[:space:]')"
  if [[ -z "$ip" ]]; then
    return 1
  fi
  country="$(country_name_from_code "$loc")"
  printf '%s %s %s\n' "$ip" "$country" "$loc"
}

cmd_my_ip() {
  local row ip country loc vpn_up=0 proxy_only=0 expected_ip="82.115.8.126" route_dev="" tries=0
  local proxy_url=""

  if [[ -f "$PROXY_SESSION_FILE" ]] && wg_iface_exists "$WG_IFACE" 2>/dev/null; then
    proxy_only=1
    expected_ip="82.115.8.126"
    if [[ -r "$PROXY_SESSION_FILE" ]]; then
      load_proxy_session 2>/dev/null && expected_ip="${ENDPOINT_IP:-82.115.8.126}"
    fi
    proxy_url="socks5h://${PROXY_BIND:-127.0.0.1}:${PROXY_SOCKS_PORT:-1080}"
    if [[ "${SECURE_MODE:-0}" == "1" ]]; then
      echo "vpn: SECURE PROXY + kill switch (VS Code/Claude — no leak)"
    else
      echo "vpn: PROXY-ONLY (system/Wi-Fi unchanged — company VPN OK)"
    fi
    echo "check: via ${proxy_url}"
  elif wg_iface_exists "$WG_IFACE"; then
    vpn_up=1
    if [[ -r "$SESSION_FILE" ]]; then
      load_session 2>/dev/null && expected_ip="${ENDPOINT_IP:-82.115.8.126}"
    fi
    route_dev="$(ip -4 route show default 2>/dev/null | head -1 | awk '{
      for (i = 1; i <= NF; i++) if ($i == "dev") { print $(i + 1); exit }
    }')"
    echo "vpn: FULL-TUNNEL (expected ${expected_ip} sweden)"
    if [[ -n "$route_dev" && "$route_dev" != "$WG_IFACE" ]]; then
      echo "WARNING: default route uses ${route_dev}, not ${WG_IFACE} — run: sudo wg-recover" >&2
    fi
  elif [[ -f "$SESSION_FILE" ]]; then
    echo "vpn: session file present (run wg-status with sudo)"
  else
    echo "vpn: disconnected"
  fi

  for ((tries = 1; tries <= 3; tries++)); do
    if [[ "$proxy_only" -eq 1 ]]; then
      row="$(fetch_public_ip_location "$proxy_url")" && break
    else
      row="$(fetch_public_ip_location)" && break
    fi
    sleep 1
  done

  if [[ -z "${row:-}" ]]; then
    if [[ "$proxy_only" -eq 1 ]]; then
      echo "FAIL: proxy-only up but SOCKS check failed — run: wg-proxy-off && wg-proxy-on" >&2
    elif [[ "$vpn_up" -eq 1 ]]; then
      echo "FAIL: tunnel up but no public IP (fail-closed / stalled)" >&2
      echo "  kill switch is blocking leaks — run: sudo wg-recover && my-ip" >&2
    else
      echo "FAIL: no network (or blocked)" >&2
    fi
    return 1
  fi
  read -r ip country loc <<<"$row"
  printf '%s %s\n' "$ip" "$country"

  if [[ "$proxy_only" -eq 1 || "$vpn_up" -eq 1 ]]; then
    if [[ "$ip" != "$expected_ip" ]]; then
      echo "WARNING: got ${ip} (${country}), expected ${expected_ip} (sweden)" >&2
      return 2
    fi
    if [[ "$loc" != "SE" ]]; then
      echo "WARNING: geo location is ${loc}, not SE (sweden)" >&2
      return 2
    fi
  fi

  if [[ -f "$SESSION_FILE" ]] && ! killswitch_residue_present "$(detect_firewall_backend 2>/dev/null || echo nft)" 2>/dev/null; then
    echo "CRITICAL: full-tunnel session but kill switch OFF — run: wg-recover" >&2
  fi
}

cmd_status() {
  local backend
  backend="$(detect_firewall_backend 2>/dev/null || echo unknown)"

  echo "Firewall backend: $backend"
  echo "Config:           $WG_CONF"
  echo "Interface:        $WG_IFACE"

  if load_session; then
    echo "Session:          active (file present)"
    echo "  connected_at:   ${CONNECTED_AT:-?}"
    echo "  backend:        ${FIREWALL_BACKEND:-?}"
    echo "  endpoint:       ${ENDPOINT_IP:-?}:${ENDPOINT_PORT:-?}"
  else
    echo "Session:          none"
  fi

  if wg_iface_exists "$WG_IFACE"; then
    echo "Link:             UP"
    run_root wg show "$WG_IFACE" 2>/dev/null || wg show "$WG_IFACE" 2>/dev/null || true
  else
    echo "Link:             DOWN"
  fi

  if killswitch_residue_present "$backend" 2>/dev/null; then
    echo "Kill switch:      PRESENT"
  else
    echo "Kill switch:      absent"
  fi
  if watchdog_running 2>/dev/null; then
    echo "Watchdog:         RUNNING (pid $(cat "$WATCHDOG_PID_FILE" 2>/dev/null))"
  else
    echo "Watchdog:         stopped"
  fi
  if proxy_running 2>/dev/null; then
    echo "SOCKS5 proxy:     ${PROXY_BIND}:${PROXY_SOCKS_PORT} (RUNNING)"
    echo "HTTP proxy:       ${PROXY_BIND}:${PROXY_HTTP_PORT} (RUNNING)"
  else
    echo "Local proxy:      stopped"
  fi
  if proxy_session_active 2>/dev/null; then
    load_proxy_session 2>/dev/null || true
    if [[ "${SECURE_MODE:-0}" == "1" ]]; then
      echo "Mode:             SECURE PROXY + kill switch (VS Code/Claude)"
    else
      echo "Mode:             PROXY-ONLY (no kill switch, Wi-Fi kept)"
    fi
  elif session_active 2>/dev/null; then
    echo "Mode:             FULL-TUNNEL + kill switch"
  else
    echo "Mode:             off"
  fi
  if [[ -f "$SESSION_FILE" ]] && ! killswitch_residue_present "$backend" 2>/dev/null; then
    echo "WARNING: session active but kill switch missing — run: sudo wg-vpn recover" >&2
  fi
}

cmd_doctor() {
  require_root_helper
  echo "=== wg-vpn doctor ==="
  echo "wg:        $(command -v wg || echo MISSING)"
  echo "wg-quick:  $(command -v wg-quick || echo MISSING)"
  echo "nft:       $(command -v nft || echo MISSING)"
  echo "iptables:  $(command -v iptables || echo MISSING)"
  echo "backend:   $(detect_firewall_backend)"
  echo "conf:      $WG_CONF ($( [[ -f $WG_CONF ]] && echo found || echo MISSING))"
  if [[ -f "$WG_CONF" ]]; then
    if grep -qE '^[[:space:]]*(PostUp|PostDown)=' "$WG_CONF"; then
      echo "WARNING: $WG_CONF still has PostUp/PostDown — wg-vpn strips them at runtime."
      echo "         Remove kill-switch hooks from the file to avoid confusion."
    fi
    parse_endpoint "$WG_CONF" || true
  fi
  echo "nft table: $(nft_table_exists && echo present || echo absent)"
  cmd_status
}

# shellcheck source=lib/watchdog.sh
source "${SCRIPT_DIR}/lib/watchdog.sh"
# shellcheck source=lib/local-proxy.sh
source "${SCRIPT_DIR}/lib/local-proxy.sh"
# shellcheck source=lib/ide-proxy.sh
source "${SCRIPT_DIR}/lib/ide-proxy.sh"
# shellcheck source=lib/proxy-mode.sh
source "${SCRIPT_DIR}/lib/proxy-mode.sh"
