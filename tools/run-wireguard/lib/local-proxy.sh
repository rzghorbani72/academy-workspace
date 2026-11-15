#!/usr/bin/env bash
# Local SOCKS5 + HTTP proxy on loopback — traffic exits via WireGuard (Sweden).
# Browser: SOCKS5 127.0.0.1:1080  |  Terminal: proxy-on (ALL_PROXY)
# Kill switch stays system-wide; proxy is an extra entry point, not a bypass.

PROXY_SOCKS_PORT="${PROXY_SOCKS_PORT:-1080}"
PROXY_HTTP_PORT="${PROXY_HTTP_PORT:-8080}"
PROXY_BIND="${PROXY_BIND:-127.0.0.1}"
GOST_VERSION="${GOST_VERSION:-3.2.6}"
GOST_BIN="${GOST_BIN:-${SCRIPT_DIR}/bin/gost}"
PROXY_PID_FILE="${STATE_DIR}/gost-proxy.pid"
PROXY_LOG="${STATE_DIR}/gost-proxy.log"

gost_arch() {
  local m
  m="$(uname -m)"
  case "$m" in
    x86_64|amd64) printf 'linux_amd64' ;;
    aarch64|arm64) printf 'linux_arm64' ;;
    *) die "Unsupported CPU for gost download: $m" ;;
  esac
}

ensure_gost_binary() {
  if [[ -x "$GOST_BIN" ]]; then
    return 0
  fi
  local arch url dir tmp
  arch="$(gost_arch)"
  dir="$(dirname "$GOST_BIN")"
  mkdir -p "$dir"
  # go-gost release asset name pattern
  url="https://github.com/go-gost/gost/releases/download/v${GOST_VERSION}/gost_${GOST_VERSION}_${arch}.tar.gz"
  tmp="$(mktemp -d)"
  log "INFO" "Downloading gost v${GOST_VERSION} (${arch})"
  if ! curl -fsSL "$url" | tar -xzf - -C "$tmp"; then
    rm -rf "$tmp"
    die "Failed to download gost from ${url}"
  fi
  if [[ -x "$tmp/gost" ]]; then
    install -m 755 "$tmp/gost" "$GOST_BIN"
  elif [[ -x "$tmp/gost_${GOST_VERSION}_${arch}/gost" ]]; then
    install -m 755 "$tmp/gost_${GOST_VERSION}_${arch}/gost" "$GOST_BIN"
  else
    local found
    found="$(find "$tmp" -type f -name gost | head -1)"
    [[ -n "$found" ]] || die "gost binary not found in archive"
    install -m 755 "$found" "$GOST_BIN"
  fi
  rm -rf "$tmp"
}

proxy_running() {
  [[ -f "$PROXY_PID_FILE" ]] && kill -0 "$(cat "$PROXY_PID_FILE")" 2>/dev/null
}

stop_local_proxy() {
  if proxy_running; then
    log "INFO" "Stopping local proxy (pid $(cat "$PROXY_PID_FILE"))"
    kill "$(cat "$PROXY_PID_FILE")" 2>/dev/null || true
    sleep 0.3
    kill -9 "$(cat "$PROXY_PID_FILE")" 2>/dev/null || true
  fi
  rm -f "$PROXY_PID_FILE"
  pkill -f "${GOST_BIN}.*socks5://${PROXY_BIND}:${PROXY_SOCKS_PORT}" 2>/dev/null || true
}

start_local_proxy() {
  ensure_gost_binary
  stop_local_proxy

  : >"$PROXY_LOG"
  (
    exec 9>&-
    nohup "$GOST_BIN" \
      -L "socks5://${PROXY_BIND}:${PROXY_SOCKS_PORT}" \
      -L "http://${PROXY_BIND}:${PROXY_HTTP_PORT}" \
      >>"$PROXY_LOG" 2>&1 &
    echo $! >"$PROXY_PID_FILE"
  )

  local i
  for ((i = 1; i <= 10; i++)); do
    if proxy_running; then
      if ss -lntp 2>/dev/null | grep -q "${PROXY_BIND}:${PROXY_SOCKS_PORT}"; then
        log "INFO" "Local proxy ready SOCKS5 ${PROXY_BIND}:${PROXY_SOCKS_PORT} HTTP ${PROXY_BIND}:${PROXY_HTTP_PORT}"
        return 0
      fi
      # ss may need a moment; pid alive is enough
      if (( i >= 3 )); then
        log "INFO" "Local proxy started (SOCKS5 :${PROXY_SOCKS_PORT}, HTTP :${PROXY_HTTP_PORT})"
        return 0
      fi
    fi
    sleep 0.5
  done
  log "WARN" "Local proxy may have failed — see ${PROXY_LOG}"
  return 1
}

cmd_proxy_env() {
  cat <<EOF
# Paste into a shell, or: eval "\$(wg-vpn proxy-env)"
export ALL_PROXY=socks5h://${PROXY_BIND}:${PROXY_SOCKS_PORT}
export all_proxy=socks5h://${PROXY_BIND}:${PROXY_SOCKS_PORT}
export HTTP_PROXY=http://${PROXY_BIND}:${PROXY_HTTP_PORT}
export HTTPS_PROXY=http://${PROXY_BIND}:${PROXY_HTTP_PORT}
export http_proxy=http://${PROXY_BIND}:${PROXY_HTTP_PORT}
export https_proxy=http://${PROXY_BIND}:${PROXY_HTTP_PORT}
export NO_PROXY=localhost,127.0.0.1,::1
export no_proxy=localhost,127.0.0.1,::1
EOF
}

cmd_proxy_info() {
  echo "=== Three VPN modes ==="
  echo "1) wg-on / wg-off           FULL system + kill switch"
  echo "2) wg-secure-on / off      PROXY + kill switch ← VS Code / Claude (no leak)"
  echo "3) wg-proxy-on / off       PROXY only (company VPN OK, apps can leak)"
  echo
  echo "SOCKS5:  ${PROXY_BIND}:${PROXY_SOCKS_PORT}"
  echo "HTTP:    ${PROXY_BIND}:${PROXY_HTTP_PORT}"
  if proxy_running; then
    echo "Status:  RUNNING (pid $(cat "$PROXY_PID_FILE"))"
  else
    echo "Status:  stopped"
  fi
  echo
  echo "VS Code / Claude (required — no Iran IP leak):"
  echo "  wg-secure-on"
  echo "  # fully quit & reopen VS Code, Cursor, Claude"
  echo "  my-ip"
  echo "  # or launch: code-secure / cursor-secure / claude-secure"
  echo
  echo "Company VPN:"
  echo "  wg-secure-off   # or wg-off"
  echo "  # then connect company VPN"
  echo "  # (do not use Claude/VS Code for Sweden work in that mode)"
}
