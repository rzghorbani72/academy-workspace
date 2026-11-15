# wg-vpn — reversible WireGuard + kill switch

Single-command connect/disconnect for Ubuntu → Sweden VPS (`82.115.8.126`, SSH: `ssh sweden`).

```bash
sudo ./wg-vpn connect
sudo ./wg-vpn disconnect
./wg-vpn status
```

## Why the old approach failed

Putting kill-switch `iptables REJECT` rules in WireGuard `PostUp` / `PostDown` is unsafe:

1. If the interface dies without `PostDown` running, REJECT rules stay.
2. You lose all Internet with no automatic recovery.
3. Rules are not owned by a manager that can roll them back.

**This manager never puts the kill switch in `wg-quick` hooks.** It owns firewall rules in a dedicated nftables table (or named iptables chains), and always removes them *before* stopping WireGuard.

## Design decisions (safety)

| Decision | Why |
|----------|-----|
| Dedicated `nft` table `inet wg_vpn_ks` | `nft delete table` removes **all** our rules atomically; never flushes UFW/firewalld |
| Named iptables chains `WG_VPN_KS` / `WG_VPN_KS6` | Fallback when nft is unavailable; only our jump + chain are deleted |
| Strip `PreUp`/`PostUp`/`PreDown`/`PostDown` at runtime | Prevents old hook-based kill switches from applying again |
| Kill switch **before** tunnel up | Only UDP to `82.115.8.126:51820` + loopback allowed during handshake → no Iran IP leak |
| `trap` rollback on connect failure | Any failed step tears down KS + WG + DNS restore |
| Teardown order: KS → DNS → WG | If `wg-quick down` fails, you still have Internet |
| Pre-connect firewall snapshot | Emergency restore only if residue cannot be deleted cleanly |
| Idempotent connect/disconnect | Connect twice = no-op if up; disconnect twice = cleanup + success |
| DNS via `resolvectl … domain '~.'` | Forces DNS through the tunnel (leak guard) |
| Runtime conf at `/etc/wireguard/wg0.conf` | Ubuntu AppArmor blocks `wg-quick` from reading `/run/...` configs |

## Quick start (your VPS)

### 1) SSH works?

```bash
ssh sweden
# or: ssh root@82.115.8.126
```

### 2) Bootstrap server + print client config

```bash
cd /home/rayan/Develope/Academy/tools/run-wireguard
chmod +x wg-vpn bootstrap-sweden-server.sh install-sudoers.sh
./bootstrap-sweden-server.sh
```

Paste the printed `[Interface]` / `[Peer]` block into:

```bash
sudo nano /etc/wireguard/wg0.conf
sudo chmod 600 /etc/wireguard/wg0.conf
```

Open **UDP 51820** in the VPS provider firewall if they have one.

### 3) Connect / disconnect

```bash
sudo ./install-sudoers.sh   # optional passwordless sudo
sudo ./wg-vpn connect
curl -4 https://ipinfo.io    # expect Sweden
sudo ./wg-vpn disconnect
curl -4 https://ipinfo.io    # expect normal Iran ISP again
```

## Connect flow

```
save firewall snapshot
save DNS backup
apply kill switch (allow: lo + UDP to VPS + later wg0)
wg-quick up (hooks stripped)
wait for handshake
DNS leak guard
write session file
on ANY failure → full_teardown (KS off, DNS restore, WG down)
```

## Disconnect flow

```
remove kill switch FIRST
restore DNS
wg-quick down
verify: no iface, no KS residue, Internet works
if verify fails → emergency restore from snapshot
```

## Files

| Path | Role |
|------|------|
| `wg-vpn` | CLI |
| `lib/wg-vpn-lib.sh` | All logic |
| `bootstrap-sweden-server.sh` | Remote setup on `ssh sweden` |
| `examples/wg0.conf.example` | Client template (no kill-switch hooks) |
| `examples/server-wg0.conf.example` | Server template |
| `state/` | Session + backups (local) |
| `logs/` | Per-run logs |

## Recovery if something still goes wrong

```bash
sudo ./wg-vpn disconnect
# or nuclear (nft):
sudo nft delete table inet wg_vpn_ks
sudo wg-quick down wg0
# or nuclear (iptables):
sudo iptables -D OUTPUT -j WG_VPN_KS
sudo iptables -F WG_VPN_KS; sudo iptables -X WG_VPN_KS
```
