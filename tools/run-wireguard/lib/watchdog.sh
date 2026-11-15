#!/usr/bin/env bash
# Leak-guard watchdog — sourced by wg-vpn-lib.sh (do not run directly).
# While session.env exists: keep kill switch on, block IPv6, repair routes/transport.

WATCHDOG_PID_FILE="${STATE_DIR}/watchdog.pid"
WATCHDOG_LOG="${LOG_DIR}/wg-vpn-watchdog.log"
WATCHDOG_INTERVAL_SEC="${WATCHDOG_INTERVAL_SEC:-10}"
WATCHDOG_HANDSHAKE_MAX_AGE="${WATCHDOG_HANDSHAKE_MAX_AGE:-120}"
WATCHDOG_IP_CHECK_EVERY="${WATCHDOG_IP_CHECK_EVERY:-6}"

watchdog_log() {
  printf '[%s] %s\n' "$(date -Iseconds)" "$*" >>"$WATCHDOG_LOG"
}

watchdog_running() {
  [[ -f "$WATCHDOG_PID_FILE" ]] && kill -0 "$(cat "$WATCHDOG_PID_FILE")" 2>/dev/null
}

stop_watchdog() {
  if watchdog_running; then
    kill "$(cat "$WATCHDOG_PID_FILE")" 2>/dev/null || true
    sleep 0.3
    kill -9 "$(cat "$WATCHDOG_PID_FILE")" 2>/dev/null || true
  fi
  rm -f "$WATCHDOG_PID_FILE"
}

fail_closed_rearm_from_session() {
  [[ -f "$SESSION_FILE" ]] || return 0
  load_session || return 1
  local backend="${FIREWALL_BACKEND:-$(detect_firewall_backend)}"
  local proto="${TRANSPORT_PROTO:-tcp}"
  if ! killswitch_residue_present "$backend"; then
    log "WARN" "Fail-closed: re-arming kill switch (session present, no WAN leak)"
    apply_killswitch "$backend" "${ENDPOINT_IP}" "${ENDPOINT_PORT}" "${WG_IFACE}" "$proto" "${ORIG_DEFAULT_DEV:-}"
    disable_ipv6_leak
  fi
}

watchdog_handshake_age() {
  local iface="$1"
  local hs now age
  hs="$(run_root wg show "$iface" latest-handshakes 2>/dev/null | awk '{print $2; exit}')"
  [[ -n "$hs" && "$hs" != "0" ]] || return 1
  now="$(date +%s)"
  age=$((now - hs))
  printf '%s' "$age"
}

watchdog_default_route_dev() {
  ip -4 route show default 2>/dev/null | head -1 | awk '{
    for (i = 1; i <= NF; i++) if ($i == "dev") { print $(i + 1); exit }
  }'
}

watchdog_ensure_routes() {
  [[ "${WSTUNNEL_ENABLED:-1}" == "1" ]] || return 0
  [[ -n "${ENDPOINT_IP:-}" ]] || return 0
  local def_dev
  def_dev="$(watchdog_default_route_dev)"
  if [[ "$def_dev" != "$WG_IFACE" ]]; then
    watchdog_log "route leak: default dev=${def_dev:-none} expected ${WG_IFACE} — repairing"
    enforce_tunnel_default_route "$WG_IFACE" "$ENDPOINT_IP"
    apply_nm_vpn_routing_on
  fi
}

watchdog_ensure_leak_guards() {
  local backend="${FIREWALL_BACKEND:-$(detect_firewall_backend)}"
  local proto="${TRANSPORT_PROTO:-tcp}"
  if ! killswitch_residue_present "$backend"; then
    watchdog_log "CRITICAL kill switch missing — re-applying (fail-closed)"
    apply_killswitch "$backend" "${ENDPOINT_IP}" "${ENDPOINT_PORT}" "${WG_IFACE}" "$proto" "${ORIG_DEFAULT_DEV:-}"
  fi
  if [[ "$(sysctl -n net.ipv6.conf.all.disable_ipv6 2>/dev/null || echo 0)" != "1" ]]; then
    watchdog_log "IPv6 enabled — disabling (leak guard)"
    disable_ipv6_leak
  fi
}

watchdog_repair_transport() {
  local peer_pub age

  if [[ "${WSTUNNEL_ENABLED:-1}" == "1" ]] && ! wstunnel_running; then
    watchdog_log "wstunnel dead — restarting"
    start_wstunnel_client || true
  fi

  if ! wg_iface_exists "$WG_IFACE"; then
    watchdog_log "wg0 down — restarting WireGuard"
    start_wireguard "$WG_IFACE" "${WG_CONF:-/etc/wireguard/${WG_IFACE}.conf}" || return 0
    wait_for_handshake "$WG_IFACE" 20 || true
    peer_pub="$(parse_peer_public_key "${WG_CONF}")"
    [[ -n "$peer_pub" ]] || return 0
    if [[ "${WSTUNNEL_ENABLED:-1}" == "1" ]]; then
      escalate_full_tunnel_wstunnel "$WG_IFACE" "$ENDPOINT_IP" "$peer_pub"
    else
      escalate_full_tunnel "$WG_IFACE" "$peer_pub"
    fi
    apply_tunnel_tuning "$WG_IFACE"
    return 0
  fi

  age="$(watchdog_handshake_age "$WG_IFACE" 2>/dev/null || echo 9999)"
  if [[ "$age" -gt "$WATCHDOG_HANDSHAKE_MAX_AGE" ]]; then
    watchdog_log "stale handshake age=${age}s — restarting transport"
    if [[ "${WSTUNNEL_ENABLED:-1}" == "1" ]]; then
      stop_wstunnel || true
      start_wstunnel_client || true
    fi
    run_root wg set "$WG_IFACE" peer "$(parse_peer_public_key "${WG_CONF}")" \
      persistent-keepalive 25 2>/dev/null || true
  fi
}

watchdog_check_public_ip() {
  local ip loc trace
  [[ -n "${ENDPOINT_IP:-}" ]] || return 0
  trace="$(curl -4 --noproxy '*' -fsS --max-time 8 "https://1.1.1.1/cdn-cgi/trace" 2>/dev/null || true)"
  ip="$(sed -n 's/^ip=//p' <<<"$trace" | tr -d '[:space:]')"
  loc="$(sed -n 's/^loc=//p' <<<"$trace" | tr -d '[:space:]')"
  if [[ -z "$ip" ]]; then
    return 0
  fi
  if [[ "$ip" != "$ENDPOINT_IP" || ( -n "$loc" && "$loc" != "SE" ) ]]; then
    watchdog_log "CRITICAL IP leak detected ip=${ip} loc=${loc:-?} expected ${ENDPOINT_IP}/SE"
    watchdog_ensure_leak_guards
    watchdog_ensure_routes
    watchdog_repair_transport
  fi
}

watchdog_connect_lock_held() {
  local pid=""
  [[ -f "$LOCK_PID_FILE" ]] || return 1
  pid="$(cat "$LOCK_PID_FILE" 2>/dev/null || true)"
  [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null
}

watchdog_loop() {
  local cycle=0
  watchdog_log "watchdog started pid=$$"
  while [[ -f "$SESSION_FILE" ]]; do
    if ! load_session 2>/dev/null; then
      break
    fi
    if watchdog_connect_lock_held; then
      sleep "$WATCHDOG_INTERVAL_SEC"
      continue
    fi
    watchdog_ensure_leak_guards
    watchdog_ensure_routes
    watchdog_repair_transport
    if wg_iface_exists "$WG_IFACE"; then
      apply_dns_leak_guard "$WG_IFACE" 2>/dev/null || true
    fi
    cycle=$((cycle + 1))
    if (( cycle % WATCHDOG_IP_CHECK_EVERY == 0 )); then
      watchdog_check_public_ip
    fi
    sleep "$WATCHDOG_INTERVAL_SEC"
  done
  watchdog_log "watchdog exiting (session gone)"
}

start_watchdog() {
  stop_watchdog
  (
    exec 9>&-
    umask 077
    watchdog_loop
  ) &
  echo $! >"$WATCHDOG_PID_FILE"
  log "INFO" "Leak-guard watchdog started (pid $(cat "$WATCHDOG_PID_FILE"))"
}

cmd_recover() {
  require_root_helper
  with_lock
  LOG_FILE="${LOG_DIR}/wg-vpn-recover-$(date +%Y%m%d-%H%M%S).log"
  log "INFO" "Recover: fail-closed leak guard"
  if [[ ! -f "$SESSION_FILE" ]]; then
    die "No session file — run: wg-on"
  fi
  load_session || die "Cannot load session"
  fail_closed_rearm_from_session
  watchdog_ensure_routes
  watchdog_repair_transport
  start_watchdog
  start_local_proxy || true
  banner "OK" "RECOVERED (fail-closed)" \
    "Kill switch re-armed" \
    "Watchdog running" \
    "Proxy: ${PROXY_BIND}:${PROXY_SOCKS_PORT} (SOCKS5)" \
    "Run: my-ip"
}
