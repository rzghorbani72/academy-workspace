---
target: owner panel behind admin-login
total_score: 19
max_score: 40
na_heuristics: 
p0_count: 1
p1_count: 2
target_identity: "file:/home/rayan/Develope/Academy/AdminPanel/app/(protected)/platform"
timestamp: 2026-10-20T09-25-14Z
slug: adminpanel-app-protected-platform
---
# Owner panel critique — 19/40 (Poor)
Method: dual-agent. Browser overlay skipped (no server, no owner login).

| # | Heuristic | Score | Key issue |
|---|---|---|---|
| 1 | System status | 2 | Full-screen spinners; health table shows API errors as "empty" |
| 2 | Real-world match | 2 | "Platform Commission" column despite 0% model; raw COMPLETED |
| 3 | Control/freedom | 2 | No undo; RTL back arrow wrong |
| 4 | Consistency | 1 | 6 header styles, 4 gate styles, 2 academy lists, duplicate settings |
| 5 | Error prevention | 2 | Plan delete, broadcast send, staff deactivate, gateway off: no confirm |
| 6 | Recognition | 2 | Broadcast targets typed as comma IDs |
| 7 | Efficiency | 1 | No global search/⌘K, no bulk, state not in URL, 200-row client list |
| 8 | Minimalism | 2 | Home repeats links; ID/UUID columns; pricing 7 cards |
| 9 | Error recovery | 2 | Academy outside first 200 silently falls back to list |
| 10 | Help | 3 | TabGuide, reset mode explanations |

## Priority issues
- [P0] Academy pages broken: /platform/academies/create 404, English headers, hard-coded 0 courses/students, plan always none, Edit=View, Settlement goes to list. Fix: one index on AcademiesHealthTable + real /platform/academies/[id].
- [P1] One-click risky actions: plan delete, broadcast, staff deactivate, gateway off, learning-record reset next to Ban without reason. Fix: impact confirm, reasons, audit visibility.
- [P1] Home = vanity KPIs. Fix: Attention inbox (settlements, abuse, tickets, trials ending, quota 80%, failed payments, heartbeats), 4 KPIs.
- [P2] Each page own layout. Fix: PlatformPage shell + one DataList table with server search.
- [P2] Nav 22 links, dup labels, Storage under Content, moderation hidden for SUPPORT, 6 settings duplicated, retired PayPing/overage fields. Fix: ~5 groups, one home per setting.

## Persona red flags
- Solo founder: triage spread over 5 pages; dead Export button; hover-only View.
- New support: Users opens on staff tab; no person page; reset next to Ban.
- Power user: no ⌘K, no bulk, no sort, tabs reset.

## Minor
12 physical RTL classes; English aria-labels; icon buttons without aria-label; 16 files >200 lines; sidebar-old.tsx dead.
