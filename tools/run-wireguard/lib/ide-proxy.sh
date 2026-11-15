#!/usr/bin/env bash
# Force VS Code / Cursor / Claude to use local Sweden proxy ports.
# Applied by wg-secure-on; restored by wg-secure-off.

IDE_PROXY_BACKUP="${STATE_DIR}/ide-proxy-backup.env"
# Prefer explicit URL. Default HTTP port 10808 = v2rayN mixed inbound (HTTP+SOCKS).
# wg-secure-on still overrides PROXY_HTTP_PORT to its local 8080 listener.
HTTP_PROXY_URL="${HTTP_PROXY_URL:-http://${PROXY_BIND:-127.0.0.1}:${PROXY_HTTP_PORT:-10808}}"
SOCKS_PROXY_URL="socks5://${PROXY_BIND:-127.0.0.1}:${PROXY_SOCKS_PORT:-10808}"

ide_user_home() {
  # sudo sets HOME=/root — always target the real user's config.
  if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
    getent passwd "$SUDO_USER" | cut -d: -f6
  else
    printf '%s' "${HOME}"
  fi
}

_ide_python_set_proxy() {
  local settings_file="$1"
  local http_url="$2"
  python3 - "$settings_file" "$http_url" <<'PY'
import json, sys, pathlib
path = pathlib.Path(sys.argv[1])
http_url = sys.argv[2]
data = {}
if path.exists():
    text = path.read_text(encoding="utf-8")
    # Strip // comments for json5-ish VS Code settings
    lines = []
    for line in text.splitlines():
        stripped = line.lstrip()
        if stripped.startswith("//"):
            continue
        # remove trailing line comments carefully (simple)
        if "//" in line:
            in_str = False
            out = []
            i = 0
            while i < len(line):
                c = line[i]
                if c == '"' and (i == 0 or line[i-1] != "\\"):
                    in_str = not in_str
                if not in_str and line[i:i+2] == "//":
                    break
                out.append(c)
                i += 1
            line = "".join(out).rstrip().rstrip(",")
            if line.endswith(","):
                pass
        lines.append(line)
    cleaned = "\n".join(lines)
    # Fix trailing commas before } or ]
    import re
    cleaned = re.sub(r",(\s*[}\]])", r"\1", cleaned)
    try:
        data = json.loads(cleaned)
    except Exception:
        data = json.loads(path.read_text(encoding="utf-8"))
proxy_env = [
    {"name": "HTTP_PROXY", "value": http_url},
    {"name": "HTTPS_PROXY", "value": http_url},
    {"name": "ALL_PROXY", "value": http_url},
    {"name": "http_proxy", "value": http_url},
    {"name": "https_proxy", "value": http_url},
    {"name": "all_proxy", "value": http_url},
    {"name": "NO_PROXY", "value": "localhost,127.0.0.1,::1"},
    {"name": "no_proxy", "value": "localhost,127.0.0.1,::1"},
]
data["http.proxy"] = http_url
data["http.proxySupport"] = "override"
data["http.proxyStrictSSL"] = False
data["http.noProxy"] = ["localhost", "127.0.0.1", "::1"]
# Never store a URL in Kerberos principal — breaks proxy for some extensions.
data.pop("http.proxyKerberosServicePrincipal", None)
term = data.get("terminal.integrated.env.linux") or {}
if not isinstance(term, dict):
    term = {}
term.update({
    "HTTP_PROXY": http_url,
    "HTTPS_PROXY": http_url,
    "ALL_PROXY": http_url,
    "http_proxy": http_url,
    "https_proxy": http_url,
    "all_proxy": http_url,
    "NO_PROXY": "localhost,127.0.0.1,::1",
    "no_proxy": "localhost,127.0.0.1,::1",
})
data["terminal.integrated.env.linux"] = term
data["claudeCode.environmentVariables"] = proxy_env
path.parent.mkdir(parents=True, exist_ok=True)
path.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
print(f"updated {path}")
PY
}

_ide_python_clear_proxy() {
  local settings_file="$1"
  python3 - "$settings_file" <<'PY'
import json, sys, pathlib, re
path = pathlib.Path(sys.argv[1])
if not path.exists():
    raise SystemExit(0)
text = path.read_text(encoding="utf-8")
lines = []
for line in text.splitlines():
    stripped = line.lstrip()
    if stripped.startswith("//"):
        continue
    if "//" in line:
        in_str = False
        out = []
        i = 0
        while i < len(line):
            c = line[i]
            if c == '"' and (i == 0 or line[i-1] != "\\"):
                in_str = not in_str
            if not in_str and line[i:i+2] == "//":
                break
            out.append(c)
            i += 1
        line = "".join(out).rstrip()
    lines.append(line)
cleaned = re.sub(r",(\s*[}\]])", r"\1", "\n".join(lines))
try:
    data = json.loads(cleaned)
except Exception:
    data = json.loads(text)
for k in ("http.proxy", "http.proxyKerberosServicePrincipal"):
    data.pop(k, None)
data["http.proxySupport"] = "off"
term = data.get("terminal.integrated.env.linux")
if isinstance(term, dict):
    for k in ("HTTP_PROXY","HTTPS_PROXY","ALL_PROXY","http_proxy","https_proxy","all_proxy","NO_PROXY","no_proxy"):
        term.pop(k, None)
    data["terminal.integrated.env.linux"] = term
data["claudeCode.environmentVariables"] = []
path.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
print(f"cleared proxy in {path}")
PY
}

apply_ide_sweden_proxy() {
  local user_home code_settings cursor_settings
  user_home="$(ide_user_home)"
  code_settings="${user_home}/.config/Code/User/settings.json"
  cursor_settings="${user_home}/.config/Cursor/User/settings.json"

  {
    echo "HTTP_PROXY_URL=${HTTP_PROXY_URL}"
    echo "APPLIED_AT=$(date -Iseconds)"
    echo "USER_HOME=${user_home}"
  } >"$IDE_PROXY_BACKUP"

  if [[ -f "$code_settings" ]]; then
    _ide_python_set_proxy "$code_settings" "$HTTP_PROXY_URL" || log "WARN" "Could not update VS Code settings"
    log "INFO" "VS Code → proxy ${HTTP_PROXY_URL}"
  else
    log "WARN" "VS Code settings not found: ${code_settings}"
  fi
  if [[ -f "$cursor_settings" ]]; then
    _ide_python_set_proxy "$cursor_settings" "$HTTP_PROXY_URL" || log "WARN" "Could not update Cursor settings"
    log "INFO" "Cursor → proxy ${HTTP_PROXY_URL}"
  else
    log "WARN" "Cursor settings not found: ${cursor_settings}"
  fi

  mkdir -p "${user_home}/.config/wg-vpn"
  cat >"${user_home}/.config/wg-vpn/ide-proxy.env" <<EOF
# Managed by wg-secure-on — do not edit by hand
export HTTP_PROXY=${HTTP_PROXY_URL}
export HTTPS_PROXY=${HTTP_PROXY_URL}
export ALL_PROXY=${HTTP_PROXY_URL}
export http_proxy=${HTTP_PROXY_URL}
export https_proxy=${HTTP_PROXY_URL}
export all_proxy=${HTTP_PROXY_URL}
export NO_PROXY=localhost,127.0.0.1,::1
export no_proxy=localhost,127.0.0.1,::1
EOF
  if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
    chown -R "${SUDO_USER}:${SUDO_USER}" "${user_home}/.config/wg-vpn" 2>/dev/null || true
    [[ -f "$code_settings" ]] && chown "${SUDO_USER}:${SUDO_USER}" "$code_settings" 2>/dev/null || true
    [[ -f "$cursor_settings" ]] && chown "${SUDO_USER}:${SUDO_USER}" "$cursor_settings" 2>/dev/null || true
  fi
  log "INFO" "Claude CLI env file: ${user_home}/.config/wg-vpn/ide-proxy.env"
}

clear_ide_sweden_proxy() {
  local user_home code_settings cursor_settings
  user_home="$(ide_user_home)"
  code_settings="${user_home}/.config/Code/User/settings.json"
  cursor_settings="${user_home}/.config/Cursor/User/settings.json"
  [[ -f "$code_settings" ]] && _ide_python_clear_proxy "$code_settings" || true
  [[ -f "$cursor_settings" ]] && _ide_python_clear_proxy "$cursor_settings" || true
  rm -f "${user_home}/.config/wg-vpn/ide-proxy.env" "$IDE_PROXY_BACKUP"
  if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
    [[ -f "$code_settings" ]] && chown "${SUDO_USER}:${SUDO_USER}" "$code_settings" 2>/dev/null || true
    [[ -f "$cursor_settings" ]] && chown "${SUDO_USER}:${SUDO_USER}" "$cursor_settings" 2>/dev/null || true
  fi
  log "INFO" "IDE proxy settings cleared"
}
