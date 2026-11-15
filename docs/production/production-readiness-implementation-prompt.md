# Production Readiness Implementation Prompt

**Use this prompt when you're ready to implement the production readiness checklist.**

Copy and paste this into Claude Code when you want to start the actual implementation work:

---

## PROMPT TO USE

```
I'm ready to implement production readiness for my project before launch.

Reference: /docs/production-readiness.md

I'm a solo founder with concerns about security, reliability, and payment handling.

Priority order:
1. Security (API validation, input sanitization, rate limiting)
2. Data reliability (backups, transactions, constraints)
3. Uptime (monitoring, error tracking, health checks)
4. Payments (safe flow, webhook verification, logging)
5. Support (incident response, alerting)

Please help me implement these in order. For each priority:
- Audit current codebase for gaps
- Show me exactly what needs to change
- Give clear, minimal implementation steps
- Explain the why, not just the how

Start with: **[CHOOSE ONE]**
- Audit current security implementation
- Set up error monitoring/Sentry
- Implement rate limiting on payment endpoints
- Add database constraints for data integrity
- Create incident response procedures

My tech stack:
- Frontend: Next.js (App Router), React 19, TypeScript
- Backend: NestJS, TypeScript
- Database: Prisma + PostgreSQL
- Payments: [FILL IN: which payment provider?]
- Hosting: [FILL IN: where will you host?]
```

---

## Two Ways to Start

### Option A: Build the Production Check CLI First
```
Build the production-check CLI
```

This creates a tool that instantly shows your readiness % across all areas. Then you can prioritize fixes based on the results.

**Time:** 30-45 minutes
**Output:** `npm run production-check` gives you a score and action items

---

### Option B: Manual Implementation (Using the Prompt Below)

1. **Save this prompt** (you're reading it now ✓)

2. **When ready to implement**, open Claude Code and:
   - Fill in the blanks (payment provider, hosting choice)
   - Replace `[CHOOSE ONE]` with the area you want to start with
   - Paste the prompt

3. **I will then:**
   - Audit your codebase for that priority area
   - Show specific gaps and fixes
   - Implement with minimal, production-ready code
   - Explain the reasoning

---

## Before You Paste the Prompt

Make sure you have these answers ready:

- [ ] What payment provider are you using? (Stripe, PayPing, custom?)
- [ ] Where will you host the backend? (Railway, Render, AWS Lambda?)
- [ ] Where will you host the frontend? (Vercel?)
- [ ] Which implementation area to start with?
  - Security hardening
  - Error tracking setup
  - Rate limiting
  - Database constraints
  - Backup strategy
  - Incident response

---

## Expected Timeline

- **Security audit:** 1-2 hours
- **Error monitoring setup:** 30 minutes
- **Rate limiting:** 30 minutes  
- **Database constraints:** 1 hour
- **Backup testing:** 1 hour
- **Incident response plan:** 30 minutes

**Total estimated:** 4-5 hours of work before production-ready

---

## Related

- [Production Readiness Strategy](./production-readiness.md) — Overview and rationale
- Reference: `rzghorbani72@gmail.com` — Your email if needed for services
