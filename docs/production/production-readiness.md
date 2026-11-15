# Production Readiness Strategy

**Date:** 2026-06-11  
**Status:** Pre-launch planning  
**Solo Founder Situation:** Yes

## Overview

Going to production as a solo founder is risky but manageable. This document outlines the priority order for addressing real risks before launch.

---

## Priority Risks (in order)

### 1. Security
- SQL injection, auth bypass, stolen payments/data
- **Action:** Audit API endpoints, validate all inputs server-side

### 2. Data Loss
- Database corruption, backups failing
- **Action:** Automated backups + restore testing

### 3. Downtime
- Users can't use product, transactions fail
- **Action:** Managed hosting with monitoring

### 4. Payment Handling
- Double-charges, failed refunds, PCI issues
- **Action:** Safe payment flow, webhook verification

### 5. Support Chaos
- Bugs you can't debug fast, overwhelming requests
- **Action:** Error tracking, incident response plan

---

## What You Can Control NOW

### Security Checklist
- [ ] Audit API endpoints for validation (class-validator on every DTO)
- [ ] Never trust user input — validate server-side only
- [ ] Use HTTPS only, secure cookies (httpOnly, Secure flags)
- [ ] Implement rate limiting on payments/auth endpoints
- [ ] Keep dependencies updated (`npm audit` regularly)
- [ ] No secrets in code (use environment variables only)
- [ ] Review payment flow — audit for safety

### Data Reliability Checklist
- [ ] Set up automated daily backups
- [ ] Test backup restore process before production
- [ ] Use Prisma transactions for multi-step operations
- [ ] Add database constraints (foreign keys, unique indexes)

### Uptime Checklist
- [ ] Use managed hosting (Vercel for frontend, Railway/Render for backend)
- [ ] Set up error monitoring (Sentry)
- [ ] Add health checks
- [ ] Graceful error handling (show users "something broke" message)
- [ ] Plan rollback procedure (deploy previous version in 5 minutes)

### Payments Checklist
- [ ] Never store card details yourself
- [ ] Test full payment flow in sandbox mode
- [ ] Log every transaction attempt
- [ ] Implement webhook signature verification

### Support Checklist
- [ ] Set up error tracking (Sentry alerts)
- [ ] Create incident response checklist
- [ ] Plan communication with users if something breaks

---

## What You Can't Control (Don't Delay Launch)

- 100% zero-downtime uptime
- Handling 1M concurrent users
- Being available 24/7

---

## Recommended Launch Path

1. **Phase 1: 50 Real Users** (friends, early adopters)
   - Goal: Catch obvious bugs
   - Duration: 1 week

2. **Phase 2: Heavy Monitoring** (same 50 users)
   - Goal: Fix what breaks
   - Duration: 1 week

3. **Phase 3: Gradual Scale**
   - Goal: Add more users weekly
   - Duration: 4-6 weeks

4. **Phase 4: "Real" Audience**
   - Milestone: 1-2 months of stability
   - Ready for broader launch

---

## Key Principle

The best time to go live is when you're uncomfortable, not when you're confident. You'll learn more from real users in 2 weeks than from planning for 2 months.

---

## Testing Your Readiness

Use the **Production Readiness Check CLI** to scan your entire codebase and get a percentage score:

```bash
cd Backend
npm run production-check
```

This will:
- Audit security (validation, rate limiting, secrets)
- Check data reliability (backups, transactions, constraints)
- Verify uptime setup (error tracking, health checks)
- Validate payment safety (webhook verification, logging)
- Confirm support readiness (incident response, alerting)

**Run with verbose output to see all checks:**
```bash
npm run production-check:verbose
```

**Your Current Results:**
```
Security              83% ✅
Data Reliability     100% ✅ (Perfect!)
Uptime                80% ✅
Payments              80% ✅
Support               75% ⚠️  (Need incident response plan)

Overall Readiness:  84% ✅ Ready to Deploy!
```

See [Production Check Results](./production-check-results.md) for detailed breakdown and action items.

See [Production Check CLI](./production-check-cli.md) for implementation details.

---

## Execution Pillars — Engineering Checklist

These six pillars must be **perfect** — "90% done" = failed, because a single breach destroys what we sell to academies and investors. Strategy and rationale: [Strategy & Positioning](../business/mentoma-strategy-and-positioning.md). For each pillar: **Guards** (code-level invariants), **Tests** (automated proof), **Monitors** (runtime detection).

### Pillar 1 — Multi-tenant isolation (zero leaks, ever)
- [ ] **Guard:** Tenant scope (`academy_id`) derived from the JWT only, never from request body/query/header for reads.
- [ ] **Guard:** Every Prisma query that returns tenant data filters by the resolved tenant; no raw query bypasses it.
- [ ] **Guard:** No public/unauthenticated endpoint returns another tenant's draft or private data.
- [ ] **Test:** e2e isolation suite — two academies (incl. same owner) cannot read/write each other's students, courses, payments, ui-template drafts.
- [ ] **Test:** Build fails if an isolation test fails (block merge).
- [ ] **Monitor:** Log + alert on any request where requested `academy_id` ≠ token `academy_id` (except authorized platform/support mode).

### Pillar 2 — Learning-record durability (complete, never lost)
- [ ] **Guard:** Quiz attempts, grades, submissions, feedback, and attendance are written in transactions; no partial writes.
- [ ] **Guard:** Soft-delete or archive for learning records — never hard-delete student history.
- [ ] **Guard:** Foreign keys + constraints prevent orphaned submissions/grades.
- [ ] **Test:** Restore-from-backup drill recovers full learning history for a sample student.
- [ ] **Test:** Concurrency test — simultaneous submission/grade writes do not drop or corrupt records.
- [ ] **Monitor:** Daily heartbeat counting new assessment records; alert on unexpected zero/drop.

### Pillar 3 — Money movement (idempotent, auditable, no double-charge)
- [ ] **Guard:** Payment confirmation + crediting is idempotent (unique key per gateway transaction); replays never double-credit.
- [ ] **Guard:** Webhook signatures verified before any state change.
- [ ] **Guard:** Commission cut computed once and persisted, never recomputed ad hoc.
- [ ] **Test:** Replay the same gateway callback twice → balance changes once.
- [ ] **Test:** e2e payments suite covers success, failure, and the manual-renewal (no card-on-file) path.
- [ ] **Monitor:** Reconciliation job (heartbeat) that balances gateway totals vs. internal ledger; alert on drift.

### Pillar 4 — Access control & roles (right person, right data)
- [ ] **Guard:** Role + `is_active` re-read from DB on every request (demote/disable effective next request, no re-login).
- [ ] **Guard:** Server-side authorization on every mutating action; never trust client-sent role.
- [ ] **Guard:** Least-privilege defaults — new roles get no access unless granted.
- [ ] **Test:** e2e RBAC suite — teacher cannot reach finance/admin routes; removed staff is blocked on next request.
- [ ] **Test:** Token-staleness test (demote mid-session → next request 403).
- [ ] **Monitor:** Log + alert on authorization-denied spikes (probing) and on platform/support-mode access (SupportAccessLog).

### Pillar 5 — Reliability & observability (it's an OS; downtime stops their school)
- [ ] **Guard:** All operational/business events go through the structured logger (`logger.event`), never interpolated strings.
- [ ] **Guard:** Every scheduled/background job emits a completion heartbeat event each run.
- [ ] **Guard:** Graceful failure — user-facing errors degrade cleanly, no stack traces leaked.
- [ ] **Test:** Health-check endpoint covered; smoke test on deploy.
- [ ] **Test:** Load test (k6) for live-class and enrollment peak paths.
- [ ] **Monitor:** Grafana dashboards per `(category, type)`; alert on missing heartbeat (= job did not run) and error-rate thresholds.

### Pillar 6 — Time-to-value / onboarding (manager goes live alone)
- [ ] **Guard:** Self-serve academy setup — no developer or manual DB step required.
- [ ] **Guard:** Guided empty states for academy/teacher/course/first-class.
- [ ] **Guard:** All user-facing strings via i18n (fa now), so onboarding is localized.
- [ ] **Test:** e2e happy-path — create academy → add teacher → create course → run first class, no support intervention.
- [ ] **Monitor:** Funnel event logs for each onboarding step; alert/track drop-off between steps.

---

## Related Documents

- [Production Check CLI](./production-check-cli.md) - Test your readiness with CLI tool
- [Security Audit Implementation](./security-audit.md) - When ready to execute
- [Production Deployment Checklist](./deployment-checklist.md) - Before first launch
- [Incident Response Plan](./incident-response.md) - Emergency procedures
