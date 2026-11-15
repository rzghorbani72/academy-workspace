#!/usr/bin/env bash
# Proxy-only VPN mode (no system-wide tunnel, no kill switch).
# Company VPN / normal apps keep using Wi-Fi; only apps that use
# SOCKS5 :1080 or HTTP :8080 exit via Sweden.
#
#   wg-proxy-on   /  wg-vpn proxy-connect
#   wg-proxy-off  /  wg-vpn proxy-disconnect
#
# Full-tunnel mode remains: wg-on / wg-off (kill switch, whole system).

PROXY_SESSION_FILE="${STATE_DIR}/session-proxy.env"
PROXY_TABLE="${PROXY_TABLE:-51821}"
PROXY_FWMARK="${PROXY_FWMARK:-51821}"

proxy_session_active() {
  [[ -f "$PROXY_SESSION_FILE" ]] && wg_iface_exists "$WG_IFACE"
}

write_proxy_session() {
  cat >"$PROXY_SESSION_FILE" <<EOF
PROXY_MODE=1
SECURE_MODE="${3:-0}"
CONNECTED_AT="$(date -Iseconds)"
WG_IFACE="${WG_IFACE}"
ENDPOINT_IP="${1}"
ENDPOINT_PORT="${2}"
WSTUNNEL_ENABLED="${WSTUNNEL_ENABLED}"
ORIG_DEFAULT_GW="${ORIG_DEFAULT_GW}"
ORIG_DEFAULT_DEV="${ORIG_DEFAULT_DEV}"
PROXY_SOCKS_PORT="${PROXY_SOCKS_PORT}"
PROXY_HTTP_PORT="${PROXY_HTTP_PORT}"
FIREWALL_BACKEND="${FIREWALL_BACKEND:-$(detect_firewall_backend)}"
EOF
  chmod 600 "$PROXY_SESSION_FILE"
}

clear_proxy_session() {
  rm -f "$PROXY_SESSION_FILE"
}

load_proxy_session() {
  [[ -f "$PROXY_SESSION_FILE" ]] || return 1
  # shellcheck disable=SC1090
  source "$PROXY_SESSION_FILE"
  return 0
}

# Route only marked packets into wg0 — main default route stays on Wi-Fi.
apply_proxy_policy_routing() {
  local iface="$1"
  local endpoint_ip="$2"

  [[ -n "${ORIG_DEFAULT_DEV:-}" ]] || capture_wan_route

  if [[ -n "${ORIG_DEFAULT_GW:-}" ]]; then
    run_root ip -4 route replace "${endpoint_ip}/32" via "$ORIG_DEFAULT_GW" dev "$ORIG_DEFAULT_DEV"
  else
    run_root ip -4 route replace "${endpoint_ip}/32" dev "$ORIG_DEFAULT_DEV"
  fi

  run_root ip -4 route replace default dev "$iface" table "$PROXY_TABLE"
  if ! run_root ip -4 rule show | grep -q "fwmark 0x$(printf '%x' "$PROXY_FWMARK") lookup ${PROXY_TABLE}"; then
    run_root ip -4 rule add fwmark "$PROXY_FWMARK" table "$PROXY_TABLE" 2>/dev/null || true
  fi
  log "INFO" "Proxy policy routing: fwmark ${PROXY_FWMARK} → table ${PROXY_TABLE} → ${iface}"
}

remove_proxy_policy_routing() {
  run_root ip -4 rule del fwmark "$PROXY_FWMARK" table "$PROXY_TABLE" 2>/dev/null || true
  run_root ip -4 route flush table "$PROXY_TABLE" 2>/dev/null || true
  if [[ -n "${ENDPOINT_IP:-}" && -n "${ORIG_DEFAULT_DEV:-}" ]]; then
    run_root ip -4 route del "${ENDPOINT_IP}/32" 2>/dev/null || true
  fi
}

# Force gost outbound onto wg0 (kill switch blocks unmarked Wi-Fi).
start_local_proxy_marked() {
  ensure_gost_binary
  stop_local_proxy
  remove_proxy_fwmark || true

  local iface="${WG_IFACE:-wg0}" pid
  : >"$PROXY_LOG"
  (
    exec 9>&-
    nohup "$GOST_BIN" \
      -L "socks5://${PROXY_BIND}:${PROXY_SOCKS_PORT}" \
      -L "http://${PROXY_BIND}:${PROXY_HTTP_PORT}" \
      -F "direct://?interface=${iface}" \
      >>"$PROXY_LOG" 2>&1 &
    echo $! >"$PROXY_PID_FILE"
  )

  local i
  for ((i = 1; i <= 20; i++)); do
    if proxy_running; then
      if ss -lntp 2>/dev/null | grep -q "${PROXY_BIND}:${PROXY_SOCKS_PORT}"; then
        pid="$(cat "$PROXY_PID_FILE")"
        # MARK in mangle OUTPUT + ip rule (triggers route recalc) — reliable under kill switch.
        run_root iptables -t mangle -A OUTPUT -m owner --pid-owner "$pid" \
          -j MARK --set-mark "$PROXY_FWMARK" 2>/dev/null || true
        echo "$pid" >"${STATE_DIR}/gost-proxy.mark.pid"
        log "INFO" "Proxy ready SOCKS5 ${PROXY_BIND}:${PROXY_SOCKS_PORT} HTTP ${PROXY_BIND}:${PROXY_HTTP_PORT} (via ${iface}, mark ${PROXY_FWMARK})"
        sleep 0.8
        return 0
      fi
    fi
    sleep 0.3
  done
  log "ERROR" "gost log:"; tail -30 "$PROXY_LOG" >&2 || true
  die "Proxy gost failed to start — see ${PROXY_LOG}"
}

remove_proxy_fwmark() {
  local pid=""
  [[ -f "${STATE_DIR}/gost-proxy.mark.pid" ]] && pid="$(cat "${STATE_DIR}/gost-proxy.mark.pid" 2>/dev/null || true)"
  if [[ -n "$pid" ]]; then
    run_root iptables -t mangle -D OUTPUT -m owner --pid-owner "$pid" \
      -j MARK --set-mark "$PROXY_FWMARK" 2>/dev/null || true
  fi
  rm -f "${STATE_DIR}/gost-proxy.mark.pid"
  while run_root iptables -t mangle -D OUTPUT -m mark --mark "$PROXY_FWMARK" -j CONNMARK --save-mark 2>/dev/null; do :; done
  true
}

# Fetch public IP through local SOCKS/HTTP (retries). Prints IP or empty.
verify_proxy_exit_ip() {
  local expected="${1:-}"
  local tries="${2:-8}"
  local i ip err socks http
  socks="socks5h://${PROXY_BIND}:${PROXY_SOCKS_PORT}"
  http="http://${PROXY_BIND}:${PROXY_HTTP_PORT}"

  for ((i = 1; i <= tries; i++)); do
    err="$(mktemp)"
    ip="$(curl -4 --noproxy '*' -fsS --max-time 10 -x "$socks" \
      "https://1.1.1.1/cdn-cgi/trace" 2>"$err" \
      | sed -n 's/^ip=//p' | tr -d '[:space:]' || true)"
    if [[ -z "$ip" ]]; then
      ip="$(curl -4 --noproxy '*' -fsS --max-time 10 -x "$http" \
        "https://1.1.1.1/cdn-cgi/trace" 2>>"$err" \
        | sed -n 's/^ip=//p' | tr -d '[:space:]' || true)"
    fi
    if [[ -n "$ip" ]]; then
      rm -f "$err"
      log "INFO" "Proxy exit IP: ${ip} (try ${i})"
      printf '%s' "$ip"
      return 0
    fi
    log "WARN" "Proxy IP check try ${i}/${tries} failed: $(tr '\n' ' ' <"$err" | head -c 200)"
    rm -f "$err"
    sleep 1
  done
  return 1
}

teardown_proxy_mode() {
  log "INFO" "Proxy-mode teardown start"
  local backend="${FIREWALL_BACKEND:-}"
  if [[ -z "$backend" ]] && load_proxy_session 2>/dev/null; then
    backend="${FIREWALL_BACKEND:-}"
  fi
  backend="${backend:-$(detect_firewall_backend)}"
  if [[ "${SECURE_MODE:-0}" == "1" ]] || killswitch_residue_present "$backend" 2>/dev/null; then
    remove_killswitch "$backend" || true
    restore_ipv6 || true
  fi
  if [[ "${SECURE_MODE:-0}" == "1" ]]; then
    clear_ide_sweden_proxy || true
  fi
  stop_local_proxy || true
  remove_proxy_fwmark || true
  remove_proxy_policy_routing || true
  stop_wireguard "$WG_IFACE" || true
  stop_wstunnel || true
  clear_proxy_session
  log "INFO" "Proxy-mode teardown complete"
}

cmd_proxy_connect() {
  require_root_helper
  with_lock

  LOG_FILE="${LOG_DIR}/wg-vpn-proxy-connect-$(date +%Y%m%d-%H%M%S).log"
  log "INFO" "Log file: $LOG_FILE"
  log "INFO" "Mode: PROXY-ONLY (no kill switch, Wi-Fi default route kept)"

  if session_active; then
    die "Full-tunnel VPN is active (wg-on)." \
      "Company VPN / proxy-only needs the system free. Run: wg-off" \
      "Then: wg-proxy-on"
  fi

  if proxy_session_active; then
    start_local_proxy_marked || true
    banner "OK" "Proxy-only already up" \
      "SOCKS5 ${PROXY_BIND}:${PROXY_SOCKS_PORT}" \
      "HTTP  ${PROXY_BIND}:${PROXY_HTTP_PORT}"
    return 0
  fi

  # Clean leftover proxy/full residue without killing the user's Wi-Fi.
  if [[ -f "$PROXY_SESSION_FILE" ]] || [[ -f "$SESSION_FILE" ]] || wg_iface_exists "$WG_IFACE"; then
    log "WARN" "Cleaning leftover VPN state before proxy-only connect"
    if [[ -f "$SESSION_FILE" ]]; then
      full_teardown "$(detect_firewall_backend)" "$WG_IFACE"
    else
      teardown_proxy_mode
    fi
  fi

  local endpoint_ip endpoint_port endpoint_proto peer_pub
  read -r endpoint_ip endpoint_port endpoint_proto <<<"$(transport_endpoint_for_killswitch)"

  ensure_wan_default_route || true
  capture_wan_route

  ROLLBACK_ON_EXIT=1
  _RB_PROXY=1
  rollback_proxy() {
    if [[ "$ROLLBACK_ON_EXIT" -eq 1 ]]; then
      status_failed "proxy-only connect failed — rolling back"
      teardown_proxy_mode
    fi
  }
  trap rollback_proxy EXIT
  trap 'ROLLBACK_ON_EXIT=1; rollback_proxy; exit 1' ERR INT TERM

  if [[ "${WSTUNNEL_ENABLED}" == "1" ]]; then
    status_connecting "proxy-only wstunnel → ${endpoint_ip}:${endpoint_port}"
    start_wstunnel_client
  fi

  start_wireguard "$WG_IFACE" "$WG_CONF"
  if ! wait_for_handshake "$WG_IFACE" "$HANDSHAKE_TIMEOUT_SEC"; then
    die "WireGuard handshake timed out (proxy-only)"
  fi

  peer_pub="$(parse_peer_public_key "$WG_CONF")"
  [[ -n "$peer_pub" ]] || die "Cannot parse peer PublicKey"

  # Allow encrypting any destination via wg0, but do NOT install system default route.
  run_root wg set "$WG_IFACE" peer "$peer_pub" allowed-ips "0.0.0.0/0,::/0"
  apply_tunnel_tuning "$WG_IFACE"
  apply_proxy_policy_routing "$WG_IFACE" "$endpoint_ip"

  if ! verify_tunnel_data_plane "$WG_IFACE"; then
    die "Proxy-only tunnel data plane failed (10.8.0.1 unreachable)"
  fi

  start_local_proxy_marked

  # Verify: traffic WITH proxy is Sweden.
  local via_proxy=""
  via_proxy="$(verify_proxy_exit_ip "$endpoint_ip" 6 || true)"
  if [[ "$via_proxy" != "$endpoint_ip" ]]; then
    die "Proxy IP check failed — got '${via_proxy:-none}', expected ${endpoint_ip}"
  fi
  log "INFO" "Proxy exit IP OK: ${via_proxy} (Sweden)"

  write_proxy_session "$endpoint_ip" "$endpoint_port" "0"

  ROLLBACK_ON_EXIT=0
  trap - ERR INT TERM
  trap - EXIT

  status_connected "PROXY-ONLY  socks5://${PROXY_BIND}:${PROXY_SOCKS_PORT}  ip=${via_proxy}"
  banner "OK" "PROXY-ONLY VPN READY" \
    "System routing: UNCHANGED (company VPN OK)" \
    "Kill switch: OFF (by design)" \
    "SOCKS5: ${PROXY_BIND}:${PROXY_SOCKS_PORT}" \
    "HTTP:   ${PROXY_BIND}:${PROXY_HTTP_PORT}" \
    "Exit IP: ${via_proxy} sweden" \
    "Terminal: proxy-on && my-ip" \
    "Browser: SOCKS5 ${PROXY_BIND}:${PROXY_SOCKS_PORT}" \
    "Stop: wg-proxy-off"
}

# SECURE proxy mode: full-tunnel kill switch + local SOCKS/HTTP for VS Code/Claude.
# Direct Wi-Fi is blocked; all apps exit via Sweden. Company VPN will NOT work.
cmd_secure_connect() {
  require_root_helper
  with_lock

  LOG_FILE="${LOG_DIR}/wg-vpn-secure-connect-$(date +%Y%m%d-%H%M%S).log"
  log "INFO" "Log file: $LOG_FILE"
  log "INFO" "Mode: SECURE (kill switch + proxy ports — no IP leak)"

  if session_active; then
    die "Full-tunnel VPN is active (wg-on). Run: wg-off then wg-secure-on"
  fi

  if proxy_session_active; then
    load_proxy_session || true
    if [[ "${SECURE_MODE:-0}" == "1" ]]; then
      apply_ide_sweden_proxy || true
      start_local_proxy || true
      banner "OK" "Secure already up" \
        "SOCKS5 ${PROXY_BIND}:${PROXY_SOCKS_PORT}" \
        "Kill switch: ON" \
        "Restart VS Code / Cursor / Claude after first enable"
      return 0
    fi
    die "Proxy-only (no kill switch) is active. Run: wg-proxy-off then wg-secure-on"
  fi

  if [[ -f "$PROXY_SESSION_FILE" ]] || [[ -f "$SESSION_FILE" ]] || wg_iface_exists "$WG_IFACE"; then
    log "WARN" "Cleaning leftover VPN state before secure connect"
    if [[ -f "$SESSION_FILE" ]]; then
      full_teardown "$(detect_firewall_backend)" "$WG_IFACE"
    else
      load_proxy_session || true
      teardown_proxy_mode
    fi
  fi

  local backend endpoint_ip endpoint_port endpoint_proto peer_pub via_proxy wan_dev
  backend="$(detect_firewall_backend)"
  FIREWALL_BACKEND="$backend"
  read -r endpoint_ip endpoint_port endpoint_proto <<<"$(transport_endpoint_for_killswitch)"

  ensure_wan_default_route || true
  capture_wan_route
  wan_dev="${ORIG_DEFAULT_DEV}"
  save_firewall_backup "$backend"
  save_dns_backup

  # Kill switch FIRST — no Iran leak window.
  apply_killswitch "$backend" "$endpoint_ip" "$endpoint_port" "$WG_IFACE" "$endpoint_proto" "$wan_dev"
  disable_ipv6_leak
  log "INFO" "Kill switch armed — only lo / Sweden:${ENDPOINT_PORT:-8443} / ${WG_IFACE} allowed"

  ROLLBACK_ON_EXIT=1
  rollback_secure() {
    if [[ "$ROLLBACK_ON_EXIT" -eq 1 ]]; then
      status_failed "secure connect failed — rolling back"
      SECURE_MODE=1
      # Tear down proxy session bits + full tunnel leftovers
      stop_local_proxy || true
      remove_proxy_fwmark || true
      remove_proxy_policy_routing || true
      clear_ide_sweden_proxy || true
      clear_proxy_session || true
      full_teardown "$backend" "$WG_IFACE"
    fi
  }
  trap rollback_secure EXIT
  trap 'ROLLBACK_ON_EXIT=1; rollback_secure; exit 1' ERR INT TERM

  if [[ "${WSTUNNEL_ENABLED}" == "1" ]]; then
    status_connecting "secure wstunnel → ${endpoint_ip}:${endpoint_port}"
    start_wstunnel_client
  fi

  start_wireguard "$WG_IFACE" "$WG_CONF"
  if ! wait_for_handshake "$WG_IFACE" "$HANDSHAKE_TIMEOUT_SEC"; then
    die "WireGuard handshake timed out (secure)"
  fi

  peer_pub="$(parse_peer_public_key "$WG_CONF")"
  [[ -n "$peer_pub" ]] || die "Cannot parse peer PublicKey"

  # Full tunnel: default route via wg0 (same reliable path as wg-on).
  # Proxy ports are for VS Code/Claude config; kill switch still blocks Wi-Fi leaks.
  escalate_full_tunnel_wstunnel "$WG_IFACE" "$endpoint_ip" "$peer_pub"
  apply_tunnel_tuning "$WG_IFACE"
  apply_dns_leak_guard "$WG_IFACE"

  if ! verify_tunnel_data_plane "$WG_IFACE"; then
    die "Secure tunnel data plane failed (10.8.0.1 unreachable)"
  fi

  # Plain gost is enough — system default already goes through wg0.
  start_local_proxy || die "Local proxy failed to start"

  via_proxy="$(verify_proxy_exit_ip "$endpoint_ip" 8 || true)"
  if [[ "$via_proxy" != "$endpoint_ip" ]]; then
    # Fallback: system path (full tunnel) must still be Sweden
    via_proxy="$(curl -4 --noproxy '*' -fsS --max-time 10 \
      "https://1.1.1.1/cdn-cgi/trace" 2>/dev/null | sed -n 's/^ip=//p' | tr -d '[:space:]' || true)"
  fi
  if [[ "$via_proxy" != "$endpoint_ip" ]]; then
    log "ERROR" "gost log:"; tail -40 "$PROXY_LOG" >&2 || true
    die "Secure IP check failed — got '${via_proxy:-none}', expected ${endpoint_ip}"
  fi
  log "INFO" "Exit IP OK: ${via_proxy} (Sweden)"

  # Kill switch check: traffic forced onto Wi-Fi device must fail.
  if [[ -n "$wan_dev" ]] && curl -4 --noproxy '*' --interface "$wan_dev" -fsS --max-time 5 \
    "https://1.1.1.1/cdn-cgi/trace" >/dev/null 2>&1; then
    die "Kill switch FAILED — Wi-Fi (${wan_dev}) still reaches internet (would leak)"
  fi
  log "INFO" "Kill switch verified: Wi-Fi (${wan_dev:-wan}) blocked"

  SECURE_MODE=1
  # Also write full session so status/recover/watchdog understand kill switch.
  write_session "$backend" "$WG_IFACE" "$endpoint_ip" "$endpoint_port" "$endpoint_proto"
  write_proxy_session "$endpoint_ip" "$endpoint_port" "1"
  start_watchdog
  apply_ide_sweden_proxy

  ROLLBACK_ON_EXIT=0
  trap - ERR INT TERM
  trap - EXIT

  status_connected "SECURE  kill-switch+proxy  ip=${via_proxy}"
  banner "OK" "SECURE READY (no IP leak)" \
    "Kill switch: ON" \
    "System tunnel: ON (same as wg-on)" \
    "SOCKS5: ${PROXY_BIND}:${PROXY_SOCKS_PORT}" \
    "HTTP:   ${PROXY_BIND}:${PROXY_HTTP_PORT}" \
    "Exit IP: ${via_proxy} sweden" \
    "VS Code / Cursor / Claude: proxy forced — RESTART them now" \
    "Company VPN: NOT available — use wg-secure-off first" \
    "Stop: wg-secure-off"
}

cmd_secure_disconnect() {
  require_root_helper
  with_lock

  LOG_FILE="${LOG_DIR}/wg-vpn-secure-disconnect-$(date +%Y%m%d-%H%M%S).log"
  log "INFO" "Log file: $LOG_FILE"

  load_proxy_session || true
  SECURE_MODE=1
  stop_local_proxy || true
  clear_ide_sweden_proxy || true
  clear_proxy_session || true

  local backend iface
  backend="$(detect_firewall_backend)"
  iface="$WG_IFACE"
  if load_session; then
    backend="${FIREWALL_BACKEND:-$backend}"
    iface="${WG_IFACE}"
  fi
  full_teardown "$backend" "$iface"
  flush_host_network_stack

  status_disconnected "secure mode stopped — network restored"
  banner "OK" "SECURE DISCONNECTED" \
    "Kill switch removed" \
    "IDE proxy settings cleared" \
    "Restart VS Code / Cursor if they still show proxy errors"
}

cmd_proxy_disconnect() {
  require_root_helper
  with_lock

  LOG_FILE="${LOG_DIR}/wg-vpn-proxy-disconnect-$(date +%Y%m%d-%H%M%S).log"
  log "INFO" "Log file: $LOG_FILE"

  if session_active; then
    die "Full-tunnel session is active — use: wg-off (not wg-proxy-off)"
  fi

  load_proxy_session || true
  teardown_proxy_mode

  status_disconnected "proxy-only stopped — system network unchanged"
  banner "OK" "PROXY-ONLY DISCONNECTED" \
    "SOCKS/HTTP proxy stopped" \
    "Wi-Fi / company VPN path left alone"
}
