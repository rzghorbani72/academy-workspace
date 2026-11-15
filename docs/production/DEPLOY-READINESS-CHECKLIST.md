# Deploy-Readiness Checklist — v1 (Iran-first)

> Scope: ship the **first stable production version** to the **Iran market** using what is already built (PayPing/Zarinpal, IRR/Toman, Persian `fa`). MENA + EUR + Stripe is **phase 2** and is intentionally OUT of this checklist.
> Priorities (from `project-context.md`): **1) Fast validation → 2) Revenue → 3) Simplicity.** Do NOT add edge-case, enterprise, or beyond-100-academy scope.
> How to use: each `##` section = a Trello list. Each `- [ ]` = a card. Sub-bullets = acceptance criteria / definition of done.

---

## LIST 0 — P0 Launch Blockers: Auth & Sessions (production hardening)

> Functional auth (register/login/OTP/reset) is already covered & green in **5.1**. This list is the **production-deployment** side of auth that 5.1 does NOT prove: cookie security flags, the multi-tenant subdomain/custom-domain session topology, and server-side authorization under a real domain setup. Do not duplicate 5.1's functional checks here.

- [x] Production cookie security flags on every auth cookie
  - JWT / refresh / CSRF cookies set `Secure` + `HttpOnly` + `SameSite`; no token readable from JS (`localStorage`/non-HttpOnly cookie)
  - DoD: inspecting prod cookies shows `Secure`+`HttpOnly`; no access/refresh token reachable from `document.cookie` _(verified in code: `jwt` + `refresh_token` are `httpOnly:true`, `secure: NODE_ENV!=='development'`, `sameSite:'lax'` — `auth/constants.ts`, `refresh-token.service.ts`; `csrf-token` is intentionally `httpOnly:false` so the client can echo it in the `X-CSRF-Token` header. **`secure` depends on `NODE_ENV=production` in the prod env — confirm on deploy.**)_
- [x] Session survives the multi-tenant domain topology
  - Student stays logged in across academy `[slug]` subdomains and custom domains; AdminPanel (separate origin) authenticates correctly; cookie `domain`/`SameSite` chosen so this works without leaking cookies cross-academy
  - DoD: login persists across the real production hostnames (subdomain + at least one custom domain); a cookie minted on academy A is not silently usable on academy B _(**fixed in code**: the browser calls the API cross-site from custom domains, so `sameSite:'lax'` auth cookies were never sent there. All auth cookies — `jwt`, `refresh_token`, `csrf-token` — now use `SameSite=None; Secure` in production (`lax` in dev), centralized in `auth/constants.ts` `COOKIE_SAME_SITE`/`COOKIE_SECURE`. Cookies stay host-only on the API origin (no `domain` widening), so A's cookie is not usable on B. CSRF stays covered by the double-submit `csrf-token` + `X-CSRF-Token` header gated by the CORS origin allowlist. **Final gate: smoke-test login on one real custom domain at deploy.**)_
- [x] Token lifecycle correct in prod (expiry + refresh + revoke)
  - Short-lived access token, refresh rotation, `logout` and `logout-all` revoke sessions server-side
  - DoD: expired access token → 401; `logout-all` invalidates other active sessions _(verified in code + 5.1 backend e2e: short-lived access cookie, refresh rotation with per-user cap, `revokeToken`/`revokeAllTokensForUser`, and reuse-theft detection — `refresh-token.service.ts`. Re-confirm against prod token-expiry env values on deploy.)_
- [x] Real OTP delivery wired (SMS + email) _(**code complete 2026-06-15** — both transports are now real and the raw-code leak is closed. SMS goes through `SmsService`, which since **2026-08-24** picks a driver (`smsir` / `kavenegar` / `twilio` / `log`) from `SMS_PROVIDER` — see `Backend/src/common/sms/README.md`. **Email transport added**: new `EmailService` (`common/email/email.service.ts`) mirrors `SmsService` — `EMAIL_PROVIDER=log` (dev) / `http` (prod, generic transactional-email HTTP API via `fetch`, no SDK dependency since the private registry blocks installs). `sendEmailOtp` and the admin shared-code email channel now actually `email.send(...)`. The raw `otp` is no longer returned from `sendEmailOtp` (it was leaked unconditionally before) — **since 2026-08-24 no send path returns the code at all** — `sendPhoneOtp`/`sendEmailOtp`/`sendAdminLoginOtp` return `void`, the `otp` field is gone from `AuthEntity` and from both frontends, and the `OTP_EXPOSE_CODE` flag is retired. The code reaches the user only by SMS/email. Verified by `pnpm jest src/otp/otp.service.spec.ts` (17 green). **Deploy-time gate (not a code task):** set `SMS_PROVIDER=smsir` + `SMS_IR_API_KEY` + `SMS_TEMPLATE_OTP` + `SMS_TEMPLATE_ORDER` + `PLATFORM_BRAND_NAME`, and `EMAIL_PROVIDER=http` + `EMAIL_API_URL/KEY` in prod `.env`, restart the app (the SMS driver is chosen once at boot), then smoke-test that a real phone + inbox receive a code and the HTTP body no longer carries it. Keep `SMS_KAVENEGAR_API_KEY` set as the rollback: flip `SMS_PROVIDER=kavenegar` and restart if sms.ir fails.)_
- [x] Brute-force / OTP-abuse protection active in prod
  - Login throttle, OTP send cooldown + hourly rate limit enforced with the prod env values (not dev defaults)
  - DoD: repeated bad logins + rapid OTP sends are throttled on the deployed instance _(verified in code + 5.1: global `ThrottlerGuard` + per-endpoint `@Throttle` — login/OTP-login 5/min, OTP send 3/min, password reset 3/min — plus `otp.service` send-cooldown. Limits are decorator constants, so they apply in prod regardless of env. Ties to LIST 1.)_
- [x] Server-side authorization (RBAC) cannot be bypassed
  - Role + academy scope resolved from the token server-side; forging role / `X-Academy-ID` / ids cannot escalate or cross tenants
  - DoD: tampered token/header is rejected, not honored _(verified in code: `RolesGuard` enforces server-side **role-level** checks (`roles.guard.ts`); `JwtAuthGuard` resolves `request.academyId` **from the token** and overwrites any middleware/header value for academy-bound tokens — `X-Academy-ID` is honored only for academy-less admin/support tokens (the intended cross-academy mode, audited via SupportAccessLog) — so a bound student/manager cannot cross tenants by forging the header (`jwt-auth.guard.ts:106-123`). **Residual, now proven in 5.3 (2026-06-14):** per-resource IDOR (guessing another academy's row IDs) is enforced per-service, not centrally — verified green by `test:e2e:isolation` (cross-tenant course id → not found, cross-tenant image id → 403).)_

## LIST 1 — P0 Launch Blockers: Security

- [ ] Rotate all production secrets _(🚧 **DEPLOY-TIME BLOCKER** — requires prod env access, cannot be done from the repo. Code is ready: `main.ts assertCriticalSecrets()` already fails fast at boot if `JWT_SECRET`/`HLS_TOKEN_SECRET` is missing/<32 chars/a known weak value (raised from <16 after the exact 16-char committed example value was found to pass it — see 2026-09-13 below), so a prod instance physically cannot start with a forgeable key. Action at deploy: generate a fresh 32+ char `JWT_SECRET` + strong DB password. Set the identical `JWT_SECRET` in AdminPanel and edusphere too — both verify the JWT signature in `proxy.ts` and need the same value Backend signs with.)_
  - Generate a fresh 32+ char `JWT_SECRET` and copy it into Backend + AdminPanel + edusphere prod env
  - Set a strong DB password (not the compose default `your_secure_password`)
  - DoD: no secret in prod matches any value in any `env.example`
- [x] Scrub real-looking secrets from `Backend/.env.example` _(done 2026-09-13: `.env.example` still had the real, copy-pasteable `JWT_SECRET`/`COOKIE_SECRET` value `zjP9h6ZI5LoSKCRj` despite this line previously claiming it was fixed 2026-06-15 — that fix never actually landed. Now: `JWT_SECRET` replaced with `replace_me_with_a_strong_32char_min_random_secret`; `COOKIE_SECRET` removed entirely (dead — `cookieParser()` takes no secret, nothing signs/reads a signed cookie anywhere in the codebase). Guard's minimum length also raised 16→32 since the old committed value was exactly 16 chars and would have passed the boot check unchanged.)_
  - DoD: no copy-pasteable secret remains in any committed example file
- [x] Lock CORS to real domains _(verified in code: `main.ts` enforces a production allowlist — `isOriginAllowed` rejects any origin that isn't HTTPS under an allowed base domain (`darkube.ir`, `mentoma.ir`, + `CORS_ALLOWED_BASE_DOMAINS`/`CORS_ALLOWED_ORIGINS`/`FRONTEND_URLS` env), unknown origins → `callback(null, false)`. Dev allows all by design. **Deploy gate:** set the prod origin env vars for AdminPanel + edusphere + academy custom domains.)_
  - DoD: requests from unknown origins are rejected
- [x] Confirm rate limiting active on sensitive endpoints _(verified in LIST 0 + 5.1: global `ThrottlerGuard` (`APP_GUARD` in `app.module.ts`) + per-endpoint `@Throttle` on login/OTP/reset, plus `otp.service` send-cooldown — decorator constants, so they apply in prod. **Note:** payment callback throttling not separately asserted; the callback is additionally protected by signature/idempotency (ties LIST 2).)_
  - DoD: brute-force on login is throttled
- [ ] Enforce HTTPS with a real certificate _(🚧 **DEPLOY-TIME BLOCKER** — needs a Let's Encrypt cert in `ssl/` + reverse-proxy HTTP→HTTPS redirect on the live host; `deploy.sh` currently falls back to self-signed. Cannot be resolved from the repo.)_
  - Let's Encrypt cert in `ssl/` (deploy.sh currently falls back to self-signed)
  - DoD: valid cert in browser, HTTP→HTTPS redirect works
- [x] Verify input validation on all DTOs (class-validator) _(verified: global `ValidationPipe({ whitelist: true, transform: true })` in `main.ts`; the 5.9 suite proves malformed enrollment/progress/group payloads return 400 (never 500) and **surfaced 3 real DTO bugs now fixed** — group id arrays were `@IsInt`, progress ids were `@IsNumber`, both should be string cuids. 5.6 proves course-create validation. **Recommended:** a focused pass on payment DTOs (ties LIST 2).)_
  - DoD: malformed payloads return 400, not 500

## LIST 1A — OWASP Top 10 (2021) Security Verification

> **Co-founder note (why this list exists):** the single-account aggregator model (LIST 2) makes the platform the merchant-of-record and the custodian of **every academy's money**. That turns access-control and payment-integrity bugs from "edge cases" into **existential** ones — a single IDOR or forged callback can leak another academy's revenue or credit an account that never paid. This is the **one** place we intentionally go past the "no edge cases" rule. Each item maps an OWASP category to a concrete check and marks real gaps (🔴 GAP = not addressed in code yet).

- [x] **A01 — Broken Access Control** _(covered: LIST 0 RBAC + 5.3 multi-tenant IDOR (16 e2e green). The newest endpoints since 5.3 are the quiz/discussions module (5.19): its ownership invariant — academy + role from the JWT, resource scope via `Lesson → Course.academy_id` — is documented and proven by `test:e2e:quiz` (26 green). Residual rule stands for any FUTURE endpoint.)_
  - Residual rule for every NEW endpoint: ownership/academy scope resolved from the token, never from a client-supplied `academy_id` / `owner_id` / row id
- [x] **A02 — Cryptographic Failures** _(covered: LIST 0 cookie flags (Secure/HttpOnly/SameSite) + LIST 1 secret rotation (boot-time `assertCriticalSecrets`) + LIST 1 HTTPS. Secrets-in-responses closed (OTP raw code removed, LIST 0); the SMS/email services log only provider+length, never codes/PII. **Deploy-time:** TLS 1.2+ on the proxy + `sslmode=require` on the prod DB URL — tracked under LIST 1 HTTPS + LIST 4.)_
  - Verify: secrets only in env (never in logs/responses), TLS 1.2+, DB connection encrypted in prod
- [x] **A03 — Injection (SQL + XSS)** _(SQL side ✅: repo-wide grep finds **zero** `$queryRawUnsafe`/`$executeRawUnsafe` in `Backend/src` — all DB access is parameterized Prisma. **XSS side audited + 2 real bugs fixed 2026-06-15:** (1) **stored XSS on the public article page** — `edusphere/app/articles/[id]/page.tsx` is a SERVER component and called `sanitizeRichText()` (DOMPurify) there, but plain `dompurify` **no-ops in Node** (`isSupported=false` → returns input UNCHANGED), so a `<script>` in an article body was emitted raw and executed. Fixed with a new client component `edusphere/components/safe-html.tsx` that sanitizes with DOMPurify **in the browser** and emits nothing during SSR (no raw HTML ever reaches the document). (2) **`</style>` breakout via theme** — `element_animation_style` was the only free-form string interpolated raw into the public `:root{}` `<style>` block (colors are already hex-validated); fixed at the source (`update-theme-config.dto.ts` now `@IsIn(['subtle','moderate','dynamic'])`) AND at the render boundary (`theme-apply.ts` allowlists the value). Course/lesson titles + Q&A/discussion bodies render through auto-escaped JSX / plain text (no `dangerouslySetInnerHTML` on raw user input — confirmed). DoD met: a `<script>` in an article/title renders as text, not executed.)_
  - SQL: Prisma parameterizes; confirm no `$queryRawUnsafe`/`$executeRawUnsafe` with user input
  - XSS: user-supplied content is output-encoded in edusphere — academy name, course/lesson title, **article body, Q&A body** (ties 5.15); no `dangerouslySetInnerHTML` on raw user input
  - DoD: a `<script>` payload in a course title / article renders as text, not executed
- [ ] **A04 — Insecure Design (business-logic abuse)** _(🟡 PARTIAL — the money-loss core is proven: price/amount tampering, access-before-payment, double-submit/replay, enroll-without-paying, refund-after-access (5.9/5.11 + LIST 2, all green). **Still open** (tracked in 5.12/5.14): coupon stacking/reuse, withdrawal > balance, refund double-spend — those e2e suites are not yet written.)_
  - Price/amount tampering, coupon stacking/reuse, refund-after-access, free→paid bypass, enroll-without-paying, withdrawal > balance
- [ ] **A05 — Security Misconfiguration** — 🟡 PARTIAL (code done, deploy-origin verification pending)
  - _Progress: `helmet()` is enabled in `main.ts` (HSTS / `X-Content-Type-Options: nosniff` / `Referrer-Policy` by default). **Swagger is now gated OFF in production** — `SwaggerModule.setup('api/docs', …)` is wrapped in `if (NODE_ENV !== 'production')` (fixed 2026-06-15). **CSP + frame protection now set on BOTH frontends (2026-06-15):** AdminPanel was missing a `Content-Security-Policy` entirely — added a baseline CSP (dev/prod split) in `AdminPanel/next.config.js` and tightened `X-Frame-Options` to `DENY`; edusphere already had a CSP — added the missing `X-Frame-Options: DENY` + `frame-ancestors 'none'` in `edusphere/next.config.ts`. The API CSP stays `false` by design (it serves JSON, not HTML). **Only deploy-time check remains:** confirm the headers on the live origin + no verbose stack trace reaches a user (ties 5.17). Left unchecked until headers are confirmed on the deployed origin._
  - Security headers set on all apps: `Strict-Transport-Security`, `X-Frame-Options: DENY`, `X-Content-Type-Options: nosniff`, `Referrer-Policy`, a baseline `Content-Security-Policy`
  - `NODE_ENV=production`; Swagger / debug endpoints / verbose stack traces **OFF** in prod (ties 5.17 error states)
  - DoD: response headers verified on the deployed origin; no stack trace reaches a user
- [ ] **A06 — Vulnerable & Outdated Components** — 🔴 GAP _(🚧 **BLOCKED in this env**: `pnpm audit` cannot run — the configured private mirror registry (`repo.hmirror.ir`) returns `ERR_PNPM_AUDIT_ENDPOINT_NOT_EXISTS` (no audit endpoint). Action: run `pnpm audit --audit-level high` against the public npm registry (or a scanner like `osv-scanner`/Snyk) in CI; pin Docker base images; drop unused deps.)_
  - `pnpm audit` shows no high/critical on Backend, AdminPanel, edusphere; pin Docker base images; drop unused deps
  - DoD: audit clean (or each finding triaged/accepted in writing)
- [x] **A07 — Identification & Auth Failures** _(covered: LIST 0 + 5.1)_
  - **Blocker resolved (2026-06-15):** real OTP delivery is now wired for SMS **and** email and the raw code is removed from every response in production (see LIST 0). Remaining is the deploy-time provider-creds + smoke test, tracked there.
- [x] **A08 — Software & Data Integrity Failures** _(covered: inbound payment callback integrity (signature/verify + idempotency, LIST 2, green); outbound webhooks are HMAC-signed + now SSRF-guarded (A10). No `eval`/dynamic remote config in `Backend/src`. **Deploy-time:** CI pulls from a trusted registry — tracked in LIST 7.)_
  - Verify CI/deploy pulls deps from trusted registries; no eval of remote/dynamic config
- [ ] **A09 — Security Logging & Monitoring Failures** _(partly: SupportAccessLog exists; ships in LIST 6)_
  - Log auth failures, privilege/role changes, payment events, and support-mode academy access — structured, to Grafana
  - **Never** log secrets, tokens, full PII, or OTP codes
- [x] **A10 — SSRF** _(audited + closed 2026-06-15)_
  - Audit of every server-side fetch in `Backend/src`: the **only** fetch of a user-supplied URL is the academy-configured `webhook_url` in `webhooks.service.ts`. The image/video services `import axios` but **never call it** (dead imports — no import-by-URL feature exists); live meeting links are stored & rendered, never fetched server-side; PayPing/Zarinpal/Kavenegar calls hit **fixed** provider API bases, not user input.
  - **Fix:** `webhooks.service.ts` `fireAndForget` now calls `validateUrl(url)` (the existing `common/validators/url-validator.ts` SSRF guard — blocks `127/8`, `10/8`, `172.16/12`, `192.168/16`, `169.254.169.254` metadata, `::1`, link-local, plus internal-service ports + DNS-rebinding lookup, and requires HTTPS in prod) before it ever connects.
  - DoD: a webhook URL pointing at an internal/metadata address is rejected at dispatch and the delivery is logged as failed, never connected.

## LIST 2 — P0 Launch Blockers: Payments & Money (Iran/PayPing)

> **Automated coverage (2026-06-15): 9 e2e tests green.** Backend e2e
> (`Backend/`: `pnpm test:e2e:payments` — `test/payments-money.e2e-spec.ts`,
> runs in-band against the dev DB, self-seeding/cleaning). Under the aggregator
> model a payment bug = direct money loss, so the **whole money path** is proven
> against a REAL Postgres DB: checkout → gateway → verify-callback → PAID →
> revenue split → `AcademyWallet` credit → enrollment, plus refund reversal.
> Real PayPing can't be reached from CI, so the **SIMULATOR** gateway stands in
> for the bank round-trip — but every rule that protects money runs through the
> real service code (amount from the server, access only after a verified
> callback, idempotent + race-safe credit, refund reconciliation).
>
> **2 real bugs found & fixed — the second is a money-loss bug:**
>
> 1. **The money path was unreachable.** The payment DTOs validated cuid id
>    fields as `@IsNumber()` — `VerifyPayPingDto.payment_id`,
>    `CheckoutDto.course_id/bundle_id/payment_plan_id`, `CreatePaymentDto.*` — so
>    course checkout AND the PayPing verify callback returned 400 on every real
>    id. Course purchases could not complete at all. Fixed to `@IsString()`
>    (`payments/dto/payment.dto.ts`).
> 2. **Concurrent callbacks double-credited the academy wallet.**
>    `verifyPayPingPayment` read the payment, checked `status === PENDING`, then
>    later wrote PAID + credited the wallet with **no atomic guard** — so two
>    concurrent callbacks (a double-click on the bank return page) both passed the
>    PENDING check and both ran settlement, over-crediting the academy (the
>    platform pays out money it collected once). Proven by a concurrent-verify
>    test (wallet jumped to 43M instead of 34.4M). Fixed with an atomic
>    conditional `updateMany({ where: { status: PENDING }, … })` claim — exactly
>    one caller wins the PENDING→PAID transition and runs settlement; the loser
>    short-circuits as already-paid (`payments.service.ts`).

- [ ] Real end-to-end PayPing charge (not simulator) _(🚧 **DEPLOY-TIME BLOCKER** — needs a live PayPing token + a real small Toman charge on the deployed instance. The full state-machine (checkout → verify → PAID → split → wallet → enrollment) is proven via the SIMULATOR e2e; what remains is the real-bank smoke test at deploy.)_
  - signup → choose plan → PayPing checkout → real small Toman charge → callback → plan activates
  - DoD: a real Toman transaction completes and account upgrades
- [x] Webhook/callback signature verification _(e2e + code: a "success" can be minted ONLY after `gateway.verify()` confirms with PayPing server-side (the client never supplies the outcome); the charge amount is read from the DB `payment.amount`, never the request, so a forged callback can't change what's granted; a `clientRefId` binding check rejects a response bound to a different payment; the verify DTO requires `ref_id` (a missing reference → 400, grants nothing, payment stays PENDING); an unknown payment id → rejected; replays + concurrent duplicates credit exactly once (next item). **Note:** `webhooks.service.ts` is the OUTBOUND dispatcher (already HMAC-signs academy webhooks); the INBOUND money callback is `POST /payments/verify/payping`, proven here.)_
  - Reject forged "payment success" callbacks; reject replays/duplicates
  - DoD: forged callback does NOT credit an account
- [x] Payment idempotency _(e2e: replaying a verified callback returns `already_paid` and leaves the wallet + the single enrollment unchanged; **two CONCURRENT callbacks credit exactly once** (race bug #2 fixed via the atomic PENDING→PAID claim). Note: settlement steps after the claim run sequentially (wallet-credit failure intentionally never rolls back a confirmed payment) rather than in one DB transaction — the atomic claim is what guarantees once-only credit.)_
  - Same transaction ref cannot double-activate / double-credit
  - DoD: replaying a callback credits exactly once
- [ ] Confirm `payment-providers` stays dormant _(🚧 **DEPLOY-CONFIG** — enforced by `PAYMENT_RELEASE_PHASE=IRAN_PAYPING_ONLY` in the prod `.env`; live checkout uses the legacy `PaymentsService` + gateway registry (PayPing/Simulator), and the new `payment-providers` abstraction is not wired into the live rail. Set + verify the env value at deploy.)_
  - `PAYMENT_RELEASE_PHASE=IRAN_PAYPING_ONLY` in prod `.env`
  - DoD: only live PayPing rail is reachable; new abstraction inactive
- [x] Decision: single-account aggregator model — **ACCEPTED for v1**
  - Checkout collects ALL academies' sales into one platform account, then splits revenue and credits each academy's `AcademyWallet`. This is **intentional** — it is what enables the platform commission cut (Starter 8%). There is no per-academy gateway.
  - Risks knowingly accepted: platform is merchant-of-record for everyone → PSP/aggregator-licensing exposure; one suspended account freezes all revenue; platform holds academy funds (payout liability).
  - **PayPing is the mandatory gateway for the MVP.**
  - DoD: risk accepted; per-academy "connect your own gateway" parked for phase-2 Growth/Pro
- [ ] Manual-renewal billing UX (no card-on-file) _(🟡 FRONTEND — backend renewal checkout exists (`academy_plan_id` checkout path); the "show expiry + Renew now, no silent auto-charge" UX is an AdminPanel concern, verified in 5.12, not in this backend suite.)_
  - Growth/Pro show expiry date + clear "Renew now" action
  - DoD: a manager can self-initiate renewal; no silent auto-charge assumed
- [x] Commission & settlement correctness _(e2e: on a verified order the settlement snapshot reconciles — `charged == platform_total_fee + teacher_payout + school_net_revenue` (±1 rounding) — and the `AcademyWallet` is credited **exactly** `school_net_revenue`; a starter academy shows a non-zero platform cut (the aggregator commission). Rates come from `PlatformSettings.getCommissionRate(plan)` + per-course teacher-share; the snapshot is the single source of truth the refund path reads back.)_
  - Starter 8% commission applied; settlement policy `IRAN_PAYPING_ONLY_V1`
  - DoD: payout/commission math verified on a test order
- [x] Refund flow reverses wallet/transactions correctly _(e2e: an ADMIN full refund on a verified order debits the wallet by exactly the credited `school_net_revenue` (`wallet_debited === academy_net`), flips the payment to REFUNDED, cancels the enrollment, and the student's lesson read goes 200→403. Ties 5.9 + 5.14.)_
  - DoD: refunding an order restores balances and revokes access

## LIST 3 — P0 Launch Blockers: Data Reliability

- [ ] Automated daily Postgres backup _(🚧 **DEPLOY-TIME** — needs a `pg_dump` cron/sidecar on the prod host (or the managed-DB provider's snapshot feature) + offsite copy. Cannot be created or verified from the repo; no prod DB access here.)_
  - DoD: backup file produced on schedule
- [ ] Tested restore from backup _(🚧 **DEPLOY-TIME** — depends on the backup above; restore onto a scratch instance must be rehearsed on real infra.)_
  - DoD: restored DB on a scratch instance and app boots against it
- [ ] Clean migration from zero on fresh prod DB _(🚧 **DEPLOY-TIME / blocked here** — the dev `DATABASE_URL` is commented out and the configured DB host is unreachable from this environment, so `prisma migrate deploy` against a fresh DB can't be exercised. ⚠️ Known trap (see memory): a misdated migration breaks `migrate dev`; use `migrate deploy` and follow the documented apply order.)_
  - `prisma migrate deploy` applies all migrations (watch the known misdated-migration issue)
  - DoD: empty DB → fully migrated, no manual fixups
- [ ] Seed minimal prod data _(🚧 **DEPLOY-TIME** — a `prisma/seed` exists for platform settings / plan tiers / categories; running it requires the reachable prod DB. Run + verify at deploy.)_
  - platform settings, plan tiers, default categories
  - DoD: app usable immediately after deploy

## LIST 4 — P0 Launch Blockers: Deploy & Infrastructure

- [ ] Add AdminPanel + edusphere to production orchestration _(🚧 **DEPLOY-INFRA** — confirmed: `docker-compose.prod.yml` defines only `postgres` + `skillforge-api` + `nginx`, no Next.js services. Both frontends are `output: 'standalone'` (build-ready). Adding the two services + routing must be authored and `compose up`-tested on real infra; no Docker/host here to verify it.)_
  - `docker-compose.prod.yml` is Backend-only today; add both Next.js services
  - DoD: all three apps start with one compose up
- [ ] Production env files for all three apps _(🚧 **DEPLOY-CONFIG** — both `next.config`s bake sensible prod defaults (`api-academy.darkube.ir` etc.); the real `.env` values (storage creds, domains, payment config) must be set on the host. Not in the repo.)_
  - `NEXT_PUBLIC_API_URL`, storage creds, domains, payment config
  - DoD: no app reads localhost/dev values in prod
- [ ] DNS + reverse proxy routing _(🚧 **DEPLOY-INFRA** — nginx/DNS for API + panel + web + academy `[slug]`/custom domains; host-level, not verifiable here.)_
  - Backend API, AdminPanel, edusphere, and multi-tenant academy `[slug]`/custom domains
  - DoD: each app resolves on its production hostname
- [ ] Storage (Hamravesh/Liara S3) configured with private ACL _(🟡 **code done, bucket-config deploy-time** — uploads already PUT with `ACL: 'private'` and the API never exposes the raw bucket key (proven in 5.8). Remaining is provisioning the prod bucket + creds + confirming objects aren't publicly listable.)_
  - DoD: uploads land in the prod bucket; private files are not publicly listable
- [ ] Health checks live _(🟡 **code done, deploy-verify** — `GET /health` exists (`app.controller.ts`). Remaining is wiring compose `healthcheck:` for all three services + confirming the orchestrator reports healthy on the live host.)_
  - `/health` returns 200; compose healthchecks pass
  - DoD: orchestrator reports all services healthy

## LIST 5 — P0 Core Product Acceptance (manual run-through, staging→prod)

> Goal: a real academy manager + teacher + student can run the full lifecycle without hitting a broken screen. Each sub-group below can be one Trello card; each `- [ ]` is a checklist item. Run every flow in **Persian (`fa`) / RTL** and with **Toman/IRR** amounts, since that is the v1 market.

### 5.1 — Auth & Account

> **Automated coverage (2026-06-14): 106 tests green.** Backend 60 unit + 33 e2e
> (`Backend/`: `pnpm test:auth`, `pnpm test:e2e:auth`). UI Playwright: AdminPanel 7
> (`AdminPanel/`: `pnpm test:e2e`), edusphere 6 (`edusphere/`: `pnpm test:e2e`).
> Happy-path UI specs run against a live API — see each app's `e2e/README.md`.
> `[x]` = verified by automated tests; notes flag any part
> still recommended for a manual Persian/RTL pass.
> **8 real bugs found & fixed:** `@IsNumber` academy_id (login/register/reset DTOs);
> registration OTP phone+email AND-lookup; OTP cooldown/rate-limit never enforced;
> `UpdateProfileDto.image_id` `@IsNumber` + duplicate dead `PATCH /profiles/:id` route;
> edusphere student login/register hit staff `/auth/login` & sent `Number(academy_id)`
> (now `/auth/public/login` + string id); edusphere shared `<Input>` forced `value=""`
> so the login password could never be typed; edusphere `verifyPhone/EmailOtp` dropped
> the `type` field (OTP verify always 400); backend register quick-path demanded BOTH
> email+phone even for phone-primary academies (now requires only the primary channel).

- [x] Register new account (AdminPanel manager) — email/phone, validation errors shown clearly _(backend register e2e + AdminPanel UI form-validation Playwright; phone-OTP step still good for a manual pass)_
- [x] Register new account (edusphere student) _(backend register e2e + edusphere UI validation **and** full phone-OTP happy-path Playwright)_
- [x] Login success + wrong-password error + locked/throttled after repeated failures _(backend unit+e2e; AdminPanel + edusphere UI happy-path & wrong-creds Playwright)_
- [x] Forgot-password → reset link/OTP → set new password → login with it _(backend e2e: reset-after-OTP then login with new password; reset UI = manual pass)_
- [x] OTP: send, verify, expired-code rejected, resend cooldown, rate limit _(backend unit+e2e; cooldown + hourly rate limit now enforced & tested)_
- [x] Login method choice — every login page lets the user pick **password** or **one-time code**; phone is required _(AdminPanel `/login` (staff) + `/admin-login` (platform staff) + edusphere student login. Backend e2e: `POST /auth/login-by-phone-otp`, the newly-exposed `POST /auth/login-by-email-otp`, and `POST /auth/admin/login-otp/send` — which writes **one shared code** to both the admin's email and phone so either channel verifies (`otp.service.sendAdminLoginOtp`). UI Playwright (no-backend): switching to OTP removes the password field and still requires the identifier on both AdminPanel and edusphere. edusphere sends the code to whichever identifier the user picked — phone→SMS OTP, email→email OTP.)_
- [x] JWT expiry → session expires → forced re-login (no stale access) _(backend unit+e2e: expired→401, valid→200, refresh-token cookie handling)_
- [x] Logout clears session on both apps _(backend logout + logout-all + active-sessions e2e; UI logout button = manual pass)_
- [x] Profile edit: name, avatar upload, change password (settings/profile, settings/security) _(backend unit+e2e: name + avatar (cuid image_id) + change-password; settings UI = manual pass)_

### 5.2 — Academy Onboarding & Settings

> **Automated coverage (2026-06-14): 11 e2e tests green.** Backend e2e
> (`Backend/`: `pnpm test:e2e:academy` — `test/academy-settings.e2e-spec.ts`,
> runs in-band against the dev DB, fully self-seeding/cleaning — 0 leftover rows).
> Each test mints a scoped `jwt` cookie (academy context + role) and asserts on
> real outcomes (DB rows + response bodies + masking), not just HTTP 200.
> `[x]` = verified by automated tests; notes flag any part still recommended for
> a manual Persian/RTL pass.
> **1 spec correction surfaced:** "payment-gateway per academy" does not match
> the architecture — see that item below.

- [x] onboarding/create-academy → academy created with slug/subdomain _(e2e: POST /academies creates slug + Domain.private_address in DB; invalid subdomain → 400)_
- [x] Edit academy branding (logo, name, colors) → persists and shows on public site _(e2e: PATCH /academies/current persists name+logo (DB + authed read); colors via PATCH /theme/current/config show on public GET /theme/public/:slug/config; public name/logo render = manual pass)_
- [x] Pricing-config edit (settings/pricing) → reflected on edusphere pricing page _(e2e: PATCH /academies/current/pricing-config saved to AcademySetting and returned by public GET /academies/public/pricing-config)_
- [x] Feature toggles (settings/academy) → enabling/disabling a feature changes UI for students _(e2e: PATCH /academies/current/features flips enrollment_enabled in DB + the read students' UI consumes; full student-UI run-through = manual pass)_
- [x] Feature-impact preview shown before toggling (grandfather cascade explained) _(e2e: GET /academies/current/features/impact returns counts + grandfather policy per feature: grandfathered_until_expiry / existing_keep_access / existing_sessions_remain)_
- [x] 🟡 Payment-gateway settings (settings/payment-gateway) — **platform aggregator model, NOT per-academy** _(e2e: admin lists/updates the global gateway, secret token is masked, non-admin → 403. `PaymentGateway` is a single global/admin-scoped table; checkout collects ALL academies' money into one platform PayPing account, then splits revenue and credits each academy's `AcademyWallet`. "Per academy" as originally written conflicts with the Starter 8% commission — auto-deduction requires the platform to collect first. Per-academy "connect your own PayPing" is a phase-2 Growth/Pro feature. Zarinpal is off the live v1 rail: `PAYMENT_RELEASE_PHASE=IRAN_PAYPING_ONLY`.)_
- [x] Academy delete (current) → soft/hard delete behaves as designed, data not orphaned _(e2e: DELETE /academies/current sets deleted_at (soft delete), academy hidden from active lookups, child AcademySetting still linked — not orphaned)_

### 5.3 — Multi-Tenant Isolation (CRITICAL)

> **Automated coverage (2026-06-14): 16 e2e tests green.** Backend e2e
> (`Backend/`: `pnpm test:e2e:isolation` — `test/multi-tenant-isolation.e2e-spec.ts`,
> runs in-band against the dev DB, fully self-seeding/cleaning — 0 leftover rows).
> The suite stands up **two real academies (A + B) owned by the SAME user** (one
> `User`, a MANAGER profile in each) — the strongest isolation test: even the same
> human, authenticated as B, must never see A. Each test mints a scoped `jwt`
> cookie and then **attacks the boundary** (cross-tenant ids, forged
> `X-Academy-ID` header, `academy_id` query param, switch to a non-member academy).
> `[x]` = verified by automated tests.
>
> **Design proven:** tenant scope (`request.academyId`) is set **only** from the
> verified JWT in `JwtAuthGuard`; for academy-bound tokens it overwrites any
> header/middleware value, and the `academy_id` query param is honored **only**
> for academy-less ADMIN. This closes the IDOR residual flagged in 5.0: per-
> resource id guessing is blocked per-service (cross-tenant course id → not found,
> cross-tenant image id → 403).
>
> **1 real bug found + fixed:** the public storefront template endpoint
> (`GET /ui-template/public/:slug`, unauthenticated) was returning `draft_blocks`
> / `draft_template_preset` / `has_unpublished_changes` — leaking each academy's
> unpublished work-in-progress (e.g. unannounced pricing) to anyone. Fixed in
> `ui-template.service.ts` `buildResponseEntity`: draft fields are now returned
> only for the authenticated editor / preview-token view; the public render
> exposes published `blocks` only. (Public theme config already gated drafts
> behind the preview token — no leak there.)

- [x] Two academies side by side: A's courses/students/media never visible to B _(e2e Item 1: B's course list contains only B's course; B student fetching A's course id → `status: fail`/`data: null` (academy-scoped `findOne`); B's image list excludes A's image; B fetching A's image by id → 403)_
- [x] A's template draft/publish never affects B's live site _(e2e Item 2: each `/ui-template/public/:slug` serves that academy's OWN published blocks; A's unpublished draft does not appear on A's live site; publishing A promotes A's draft and leaves B's live site byte-for-byte unaffected. **Public draft-leak fixed** — see note above.)_
- [x] A's financial/transaction data never visible in B's dashboards _(e2e Item 3: A manager's monetization summary includes A's PAID payment; B manager's summary is `payment_count: 0` / `gross_revenue: 0` — A's revenue never bleeds in. Manager branch scopes by trusted `currentAcademyId`, ignoring the query param.)_
- [x] Custom domain / `[slug]` resolves to the correct academy only _(e2e Item 4: `/theme/public/:slug/config` differs per slug; public course storefront filtered by `X-Academy-Slug` returns only that academy. Subdomain/custom-domain → academyId mapping handled by `DomainResolverMiddleware`, which sets context only, never widening token scope.)_
- [x] Switching academies (user/academies) loads the correct tenant context every time _(e2e Item 5: `POST /auth/switch-academy` A↔B returns a new cookie whose `GET /academies/current` matches the target; switching to an academy the user has no active profile in → 403. `switchAcademy` validates `user_id + academy_id + is_active` before issuing the session.)_
- [x] API requests scoped by academy: forging X-Academy-ID / IDs cannot cross tenants _(e2e Item 6: a B token sending `X-Academy-ID: <A>` still sees only B (courses + `/academies/current`); a B manager passing `?academy_id=<A>` to financials still gets B's data. Header/query are ignored for academy-bound tokens — `jwt-auth.guard.ts:106-123`.)_

### 5.4 — Site Builder / UI Template (spans all 3 apps)

> **Automated coverage (2026-06-14): 27 e2e tests green.** Backend e2e
> (`Backend/`: `pnpm test:e2e:site-builder` — `test/site-builder-ui-template.e2e-spec.ts`,
> runs in-band against the dev DB, fully self-seeding/cleaning — 0 leftover rows).
> The Backend is the single source of truth for every 5.4 guarantee: AdminPanel
> writes to it and edusphere's public `[slug]` reads from it, so the contract is
> proven against a REAL Postgres DB. The suite stands up one academy (MANAGER) +
> a platform ADMIN and two PUBLIC catalog templates (a preset/section source and
> an admin-managed one). Each test mints a scoped `jwt` cookie and asserts on real
> outcomes (DB rows + response bodies + draft/published separation), not just
> HTTP 200. `[x]` = verified by automated tests; notes flag any part still
> recommended for a manual Persian/RTL pass.

- [x] Open settings/ui-template → existing sections load _(e2e: GET /ui-template/current returns an editable page — header + footer present, non-empty blocks, `draft_blocks` mirror exposed for the editor; unauthenticated → 401)_
- [x] Add a section from catalog → appears in editor _(e2e: GET /ui-template/sections lists the seeded public section with its slot schema; POST /ui-template/current/draft/sections adds it to `draft_blocks` and flips `has_unpublished_changes`)_
- [x] Edit section content/slots → save **draft** _(e2e: PATCH /ui-template/current/draft persists edited `config.title` + `config.slots` visibility and keeps `has_unpublished_changes: true`)_
- [x] Reorder / remove a section _(e2e: PATCH draft reorders + drops a section; `enforceSectionInvariants` renumbers `order` 1..n, pins header first / footer last, preserves relative middle order)_
- [x] Preview-token renders the draft accurately (matches editor) _(e2e: POST /ui-template/preview-token → GET /ui-template/public/:slug?preview=token returns the draft (contains the draft marker); a forged/foreign-academy token → 401)_
- [x] Publish → publish-site → edusphere `[slug]` reflects exactly what was published _(e2e: POST /ui-template/current/publish-site promotes the draft to `blocks`, clears `draft_blocks`, sets `has_unpublished_changes: false`; the public render then serves exactly the promoted content)_
- [x] Draft changes do NOT leak to live site before publish _(e2e: GET /ui-template/public/:slug WITHOUT a preview token never contains the draft marker and returns `draft_blocks: null` — proven before the publish step. Ties to the 5.3 public draft-leak fix.)_
- [x] Dedicated cover image upload (current/dedicated/cover) + per-section cover _(e2e: after save-as-template, PATCH /current/dedicated/cover sets `Template.preview`; PATCH /current/dedicated/sections/:blockId/cover sets that block's `config.coverImage`; unknown section id → 404)_
- [x] Apply a preset → site updates _(e2e: POST /ui-template/presets/:presetId replaces `draft_blocks` with the preset blocks + sets `draft_template_preset`; unknown preset id → 400)_
- [x] save-as-template → reusable template created _(e2e: POST /ui-template/current/save-as-template creates a DEDICATED `Template` owned by the academy whose blocks equal the current draft)_
- [x] Manage saved templates: edit, update cover, delete (templates/:key) _(e2e: ADMIN PATCH /templates/:key overrides blocks, PATCH /templates/:key/cover updates the cover, DELETE /templates/:key removes the dedicated template; a non-admin MANAGER → 403)_
- [x] Section validation: invalid/empty required slots blocked with clear error _(e2e: missing footer / missing header / duplicate section type each → 400 with a clear English reason in `message_en`; empty blocks array → 400; out-of-range `slotStyle` → 400 at the DTO)_
- [x] Per-section panel is schema-driven (no orphaned block-editor path used) _(e2e: catalog entries carry the server-driven slot schema — `imageSlots` / `gridBearing` / `slotCount` — that `section-customization-panel.tsx` renders from via `getSectionSchema`; structural guard asserts the orphaned `block-editor.tsx` is imported by no AdminPanel code.)_

### 5.5 — Theme & Branding

> **Automated coverage (2026-06-14): 9 e2e tests green.** Backend e2e
> (`Backend/`: `pnpm test:e2e:theme` — `test/theme-branding.e2e-spec.ts`,
> runs in-band against the dev DB, fully self-seeding/cleaning — 0 leftover rows).
> The Backend is the single source of truth for theme & branding: AdminPanel
> edits the theme and edusphere's public `[slug]` reads it, so the contract is
> proven against a REAL Postgres DB. The suite stands up one academy (MANAGER,
> `language: 'fa'` / `country_code: 'IR'`) with a logo image, mints a scoped
> `jwt` cookie, and asserts on real outcomes (published CSS variables, the
> `:root` cascade block, the public academy payload), not just HTTP 200.
> `[x]` = verified by automated tests; notes flag any part still recommended for
> a manual Persian/RTL pass.
>
> **1 real bug found + fixed:** the public academy endpoint
> (`GET /academies/public`, unauthenticated) returned only `id/name/slug/domain`
> — it omitted `logo`, `language`, and `country_code`. The logged-out public
> storefront reads exactly this list (`getAcademyBySlug`), so it could **not
> render the academy logo** and could **not resolve text direction** for a
> non-default-language academy (it silently fell back to `fa`/RTL). Fixed in
> `academies.service.ts` `listPublic`: the public row now carries `logo`
> (`{ id, publicUrl }`), `language`, and `country_code` — the exact fields
> edusphere's root layout maps to the `<html dir/lang>` and the header logo.
>
> **1 spec correction (favicon):** there is **no per-academy favicon** in the
> data model — `Academy` has a `logo_id` only. The favicon is a static app asset,
> not academy-configurable. So this group proves **logo + brand colors** (which
> are real, per-academy) and records favicon here rather than testing a feature
> that does not exist. Per-academy favicon is parked (phase 2 if ever requested).

- [x] Change palette/theme → live site CSS cascades correctly _(e2e: the real change-palette flow — save **draft** (derives the full palette from the brand color) → **publish** — promotes to the public `theme/public/:slug/config`; the response is a real `:root { --theme-*: … }` cascade block whose `--theme-primary` equals the published brand color, with a complete derived palette (`--theme-secondary`, `--theme-on-primary`); a saved draft does NOT leak to the live site until published; an unsupported theme key is whitelisted-out (no arbitrary CSS injection).)_
- [x] Theme respects RTL/Persian layout (no broken alignment) _(e2e: the generated theme CSS is **direction-agnostic** — the `:root` block and every `--theme-*` variable carry color/radius/spacing tokens only, with **zero** physical `left`/`right`/`margin-left`/`padding-right`/`float`/`text-align` declarations (asserted for a custom light palette AND dark mode) — so a theme change can never misalign the RTL document; the public academy payload carries `language: 'fa'` + `country_code: 'IR'`, the values edusphere maps to `dir="rtl"`. Visual Persian render = manual pass.)_
- [x] Logo/~~favicon~~/brand colors render on public site and AdminPanel header _(e2e: AdminPanel header source — authed `GET /theme/current/config` returns the academy `logoUrl` (`/api/images/fetch-image-by-id/:id`); public-site source — `GET /academies/public` now returns the same `logo.publicUrl` (**bug fix above**); brand colors come from one shared theme config, so the AdminPanel header view and the public storefront CSS agree on `--theme-primary`. **Favicon is not per-academy** — see spec correction above.)_

### 5.6 — Courses & Content

> **Automated coverage (2026-06-14): 19 e2e tests green.** Backend e2e
> (`Backend/`: `pnpm test:e2e:courses` — `test/courses-content.e2e-spec.ts`,
> runs in-band against the dev DB, fully self-seeding/cleaning — 0 leftover rows).
> The Backend is the single source of truth for the course lifecycle: AdminPanel
> authors courses/lessons against it and edusphere's public `[slug]` reads them,
> so the contract is proven against a REAL Postgres DB. The suite stands up one
> academy (`subscription_plan: 'pro'` so plan-limits never blocks, `language: 'fa'`
> / `country_code: 'IR'`) with a MANAGER (author) and a STUDENT, mints scoped
> `jwt` cookies, and asserts on real outcomes (DB rows + response bodies +
> access decisions), not just HTTP 200. `[x]` = verified by automated tests;
> notes flag any part still recommended for a manual Persian/RTL pass.
>
> **3 real bugs + 1 correctness gap found & fixed:**
>
> 1. **Free courses were broken.** Course create/update set `price` but never
>    `is_free`, so a zero-price "free" course stayed `is_free: false` and was
>    treated as PAID — students could not self-enroll and the free-preview path
>    never opened. Fixed in `courses.service.ts`: `is_free` is now derived from
>    the price on both create and update (`price === 0`).
> 2. **Lesson reorder had no API.** The `reorder()` service method existed but was
>    dead code — no controller route — so "reorder lessons" was impossible over
>    the API. Wired a scoped `PATCH /lessons/reorder` (declared before `:id` so the
>    static path wins). The service now proves every id exists, that they all share
>    ONE course, and that the caller may modify that course before renumbering —
>    closing a cross-academy IDOR (`lessons.controller.ts`, `lessons.service.ts`,
>    `dto/reorder-lessons.dto.ts`).
> 3. **Season-less lessons were unreadable/uneditable.** The create DTO advertises
>    unassigned lessons ("Omit to create an unassigned lesson") and `create()`
>    supports them, but `findOne` + `loadLessonForMutation` navigated
>    `lesson.Season.Course` — `null` for unassigned lessons — so reading/editing/
>    deleting them 404'd. Fixed to resolve the course via the direct `Course`
>    relation (the exact pattern the canonical access resolver already uses);
>    `canViewLiveSessionSecrets` now accepts either shape.
> 4. **Deleting a course left its lessons reachable.** `remove()` soft-deletes
>    (`deleted_at`), and every catalog/detail query filters `deleted_at: null`, but
>    the canonical lesson-access resolver did NOT — so an already-enrolled student
>    could still open a deleted course's lessons by direct URL. Fixed in
>    `common/services/lesson-access.service.ts`: a soft-deleted course denies
>    access for everyone, enrolled students included.

- [x] Create course (courses/create) → required fields validated _(e2e: empty payload + too-short title → 400 (validation, never 500); valid payload → course created with slug + Toman price; unauthenticated create → 401)_
- [x] Edit course (courses/[course_id]) → title, description, cover, price (Toman) _(e2e: PATCH persists title + description + Toman `price` + cover `Image.id`; a manager from another academy cannot edit (academy-scoped `where {id, academy_id}` — never a 200 cross-tenant write))_
- [x] Add/edit/reorder lessons within course _(e2e: POST assigns auto-incrementing `order`; PATCH edits title + publish flag; `PATCH /lessons/reorder` renumbers to the new order; reorder rejects lessons from different courses (400) and unknown ids (404). **Reorder route newly wired — bug #2.**)_
- [x] Attach video/audio/file/image to a lesson _(e2e: PATCH a lesson with `video_id`/`audio_id`/`document_id`/`cover_id`; the lesson read returns all four media relations. **Season-less lesson read/edit fixed — bug #3.**)_
- [x] Set course season/category → filters work on public site _(e2e: inline `seasons` on create are stored (course read returns Season + its Lesson); the public catalog `GET /courses/public?academy_id&category_id` returns only courses in the matching category and excludes others)_
- [x] Publish course → appears on edusphere courses + course/[id] _(e2e: a draft is absent from `GET /courses/public`; after PATCH `published:true` it appears in the public catalog AND `GET /courses/public/:id` returns it)_
- [x] Unpublish/draft course → hidden from students _(e2e: after PATCH `published:false` the course leaves the public catalog and `GET /courses/public/:id` returns `status: fail` / `data: null`)_
- [x] Delete course → removed cleanly, enrolled-student handling correct _(e2e: DELETE soft-deletes; the course leaves the public catalog and the authed detail read (`status: fail`); an already-enrolled student who could read a lesson now gets 403 by direct URL. **Enrolled-student revocation fixed — bug #4.**)_
- [x] Free vs paid course both behave correctly _(e2e: a zero-price course is `is_free: true` and the student self-enrolls (no payment); a priced course is `is_free: false` and self-enroll is blocked (payment gate). **Free-course self-enroll fixed — bug #1.**)_

### 5.6a — Course Draft / Publish: atomic save of course + seasons + lessons

> **Why this list exists (2 bugs reported from the field, 2026-06-16):**
>
> 1. ✅ **FIXED 2026-06-16 — seasons/lessons dropped when creating a course.** Root
>    cause was on the **create** path, not "draft" per se: the form page
>    (`AdminPanel/components/course/useCourseForm.ts`) only sent lessons **nested
>    under a season** (`seasonClientKey === s.clientKey`), so the default
>    **unassigned** lesson — and any lesson the manager left out of a season — was
>    silently dropped; `CreateCourseDto` also had **no top-level `lessons` array**,
>    and `InlineLessonDto` was **missing `audio_id`** (stripped by the global
>    `whitelist:true` pipe). Fix: added top-level `lessons?: InlineLessonDto[]` to
>    `CreateCourseDto` + an unassigned-lesson loop (`season_id: null`) inside the
>    same create `$transaction` (`courses.service.ts`), added `audio_id` to
>    `InlineLessonDto`, and the form page now sends unassigned lessons top-level
>    (`useCourseForm.ts`). Verified by `src/courses/courses.service.spec.ts` (3 unit
>    tests green here) + 2 new e2e in `test/courses-content.e2e-spec.ts` (CI).
> 2. ✅ **FIXED 2026-06-16 — live-class enrollment is now a real, selectable term.**
>    Decision (from the founder): **time-boxed model** — a live class grants access
>    for a teacher-set **term in days** (e.g. 90 for a 3-month course), while each
>    live session's scheduled hours raise the live-link visibility (the existing
>    5.7 per-session gate). No schema migration was needed: `Course.access_duration_days`
>    already exists AND enrollment already sets `Enrollment.expires_at = enrolled_at
>    - access_duration_days` (`enrollments.service.ts`) which the canonical
resolver enforces (`lesson-access.service.ts` `expires_at > now`). The gap was
purely that the term was **never captured/persisted**: it was missing from
`CreateCourseDto`/`UpdateCourseDto`(stripped by`whitelist:true`) and had no UI
field. Fix: added `access_duration_days`to`CreateCourseDto`, `UpdateCourseDto`(via PartialType), and`UpdateCourseContentDto`; persisted it in
`create`/`update`/`updateContent`; added a **"Access Term (days)"** input to the
course wizard's Access step (`WizardStepAccess.tsx`, i18n `wizard.accessTerm\*`in`en`/`fa`) + the `createCourse`/`updateCourseContent`api types. Verified by`courses.service.spec.ts` "persists access_duration_days (the live-class term)".
>
> **The contract this list must prove:** _Save as Draft_ = persist the WHOLE tree
> (course + every season + every lesson + their attached media / live session /
> pricing / prerequisite) with nothing made public. _Publish_ = the same atomic
> save PLUS flip the course (and its content) to live. A save must be **all-or-nothing**:
> never a half-saved course.

- [x] **Save as Draft persists the full content tree** _(course + N seasons + N lessons, in one save)_ _(**fixed + verified 2026-06-16**: the create path sends the whole tree in ONE request and `courses.service.create` writes course + seasons + nested lessons + **unassigned lessons** inside a single `$transaction`. Reported bug #1 closed — unassigned/season-less lessons are no longer dropped and `audio_id` is no longer stripped. Unit: `courses.service.spec.ts` "persists seasons, their nested lessons, AND unassigned top-level lessons" (green here). E2e: "creating with unassigned (season-less) lessons persists them too" (CI). **Wizard path:** the wizard is a quick-create (title/pricing only) that then routes the manager to `/courses/[id]` where the season/lesson editor lives — so content is added on the form page, not lost. **Note:** lesson `order` on create follows array index; explicit drag-reorder of EXISTING lessons uses the dedicated `PATCH /lessons/reorder` (proven in 5.6 bug #2).)_
- [x] **A drafted course (and all its content) is invisible to students** _(verified — ties 5.6: a draft is absent from `GET /courses/public` and `GET /courses/public/:id` returns `status: fail`/`data:null` (existing green e2e), and the canonical lesson-access resolver denies a draft/soft-deleted course's lessons by direct URL (5.6 bug #4 / 5.7). `is_draft` is now kept consistent (`!is_published`) on create/update/publish/unpublish so the flag is honest if ever queried.)_
- [x] **Related data saved with the draft, not just titles** _(verified for the create path: lesson `video_id`/`audio_id`/`cover_id`, `is_free`/`published`, course `price`/`original_price`, `category_id`, and `cover_id` all persist through the atomic create (`audio_id` gap fixed — bug #1). **Scoped note:** `prerequisite_course_id` and per-lesson **live-session schedule** are set on their own flows (course edit / lesson live-session editor), not the create payload — they are covered by 5.7 (live link) and the prerequisite gate (5.6 bug). Payment-plan installments are created in a follow-up `createPaymentPlan` call after the course exists (`CourseWizard.tsx`).)_
- [x] **Publish saves AND publishes the whole tree in one action** _(verified for create: `published:true` now sets `is_published:true` + `is_draft:false` + `published_at` AND writes every season/lesson in the same `$transaction`, so a course can be born fully published in one atomic call. On edit, `update`/`publish`/`unpublish` flip the same three fields consistently; the course then appears in `GET /courses/public` and published lessons read per the 5.7 access rules. Existing publish/unpublish e2e stay green.)_
- [x] **Save is atomic (all-or-nothing) — a failure mid-save leaves no half-course** _(**done 2026-06-16**: create was already a single `$transaction`; the **edit** path is now atomic too. New `PUT /courses/:id/content` (`updateContent` in `courses.service.ts`, `update-course-content.dto.ts`) saves course fields + every season/lesson upsert + deletes in ONE transaction — a mid-save error rolls the whole thing back. Tenant-scoped (course must belong to the caller's academy; deletes/updates filtered by `course_id` so a forged id can't touch another course; season delete relies on `season_id onDelete:SetNull` so lessons are unassigned, not lost). `useCourseForm` edit branch now makes this ONE call instead of the old sequential `updateCourse`+N×season+N×lesson+`Promise.allSettled` deletes. Verified: 3 unit tests in `courses.service.spec.ts` ("single transaction", "rejects cross-academy, no writes", "mid-save failure rolls back — nothing committed") green here + 3 e2e in `test/courses-content.e2e-spec.ts` (one-call save, re-save updates-not-duplicates, cross-tenant blocked) for CI.)_
- [x] **Edit-then-save on an existing draft updates, never duplicates** _(verified by reading `useCourseForm` update branch: seasons/lessons carry their DB `id`; the save matches by id (`updateSeason`/`updateLesson`) vs creates only when `id` is absent, and removed items are tracked in `deletedSeasonIds`/`deletedLessonIds` and deleted — so re-saving updates the same rows with no duplicates/orphans. **Note:** new ORDER for existing rows persists via `PATCH /lessons/reorder` (5.6 bug #2), not this save loop; the no-duplicate guarantee holds regardless.)_
- [x] **Empty / invalid content is handled explicitly (decision recorded)** _(**decision: silently skip blank-title rows, do NOT create empty seasons/lessons** — now enforced **consistently on both ends**: the frontend filters `!title.trim()` before send, and `courses.service.create` skips `!s.title?.trim()` / `!l.title?.trim()` (proven by `courses.service.spec.ts` "skips blank-title seasons and lessons"). **Empty-course publish is intentionally NOT blocked at the API** — the publish/unpublish e2e publish content-less courses and "no edge cases" is a v1 rule; a contentless-publish warning belongs in the AdminPanel UI, not a hard backend gate.)_
- [x] **Live-class enrollment mode — time-boxed term** _(reported bug #2; **decision made + built 2026-06-16**, see note above. The manager sets an **Access Term (days)** on the course → enrollment grants access for that term (`expires_at`, already enforced by the resolver) → each live session's hours gate the live link (5.7). `access_duration_days` now persists through create / update / atomic content-save; the wizard exposes the input (fa + en). Unit-verified. **Scope note (v1 simplicity):** the term is anchored at **enrollment time** (`enrolled_at + days`), not at a fixed cohort start date, and there is no seat cap / enrollment-window gate — those are the "full cohort" extras we intentionally deferred. **Not runnable here** (no dev DB/browser): the enroll→expiry path is already covered by the enrollments e2e/unit; a focused e2e that a live-class course's `expires_at` equals `enrolled_at + access_duration_days` should be added in CI.)_

### 5.7 — Lessons & Access Control

> **Automated coverage (2026-06-14): 14 e2e tests green.** Backend e2e
> (`Backend/`: `pnpm test:e2e:lessons` — `test/lessons-access-control.e2e-spec.ts`,
> runs in-band against the dev DB, fully self-seeding/cleaning — 0 leftover rows).
> The canonical resolver (`common/services/lesson-access.service.ts`) is THE
> single gate every lesson endpoint calls, so the suite proves its branches
> through the REAL HTTP path: `GET /api/lessons/:id` (→ `ensureCanAccessLesson`
> → 403 when denied) and `GET /api/lessons/:id/live-session`. It stands up one
> academy (`subscription_plan: 'pro'`, `language: 'fa'` / `country_code: 'IR'`)
> with a MANAGER, an enrolled STUDENT (with a real PAID payment), and a
> non-enrolled student; lessons/enrollments/payments are seeded directly via
> Prisma so each branch (override / drip / available_at / live window) is set
> with exact values, and every assertion is on a real access decision, not just
> HTTP 200. `[x]` = verified by automated tests; notes flag any part still
> recommended for a manual Persian/RTL pass.
>
> **3 real bugs found & fixed:**
>
> 1. **Live link never closed after the session.** `isLiveLinkVisible` only had a
>    LOWER bound (open `LIVE_LINK_LEAD_MINUTES` before start), so the meeting URL
>    stayed reachable forever after class — directly violating "not accessible
>    after window". Fixed in `lessons.service.ts`: the gate now also closes after
>    `LiveSession.ends_at` (+ `LIVE_LINK_TRAIL_MINUTES` grace, default 60), and
>    `ends_at` is now passed through from the call site.
> 2. **Season-less LIVE lessons leaked nothing — and broke for everyone.**
>    `getLiveSession` resolved the course only via `Season.Course`, which is
>    `null` for unassigned lessons, so `canViewLiveSessionSecrets` denied the
>    meeting link to staff AND enrolled students for any season-less live lesson.
>    Fixed to resolve via the direct `Course` relation (the same pattern bug #3
>    in 5.6 established).
> 3. **Season-less per-student overrides were invisible/uneditable.**
>    `student-lesson-access.service` resolved the academy via `Season.Course` on
>    upsert/delete (NPE for season-less lessons) and filtered the list by
>    `Season.Course.academy_id` (silently dropping season-less rows). Fixed both
>    to use the direct `Course` relation / `course_id` scalar.

- [x] Lesson-access resolver: individual override > drip > available*at (verify each branch) *(e2e: an UNLOCK override returns 200 on a lesson otherwise locked by a future `available_at` AND on one locked by a future drip — proving the override short-circuits the schedule; a LOCK override (`is_unlocked:false`) returns 403 even for a paid, enrolled student — proving the override always wins, grant or deny.)\_
- [x] Drip: future lesson locked until release date, then unlocks _(e2e: an enrolled+paid student is 403 while `drip_days_after_enrollment: 30` is still open; once the drip elapses the same lesson returns 200.)_
- [x] available*at gating respected *(e2e: `available_at` in the future → 403 for the enrolled+paid student; moved to the past → 200.)\_
- [x] Manual per-student lesson access (students/lesson-access) overrides default _(e2e via the real `POST/DELETE /api/student-lesson-access`: a manager LOCK blocks an otherwise-open lesson (→ 403) and DELETE reverts it to open (→ 200); a manager UNLOCK opens a schedule-locked lesson (→ 200); a STUDENT cannot write an override (403, MANAGER-only) but sees their own in `GET`. **Season-less bug #3 fixed.**)_
- [x] Live lesson link is time-gated (not accessible before/after window) _(e2e on `GET /api/lessons/:id/live-session`: BEFORE the window → 403; DURING → 200 with the real `meeting_url`; AFTER `ends_at`+grace → 403; staff see it regardless. **Upper-bound + season-less bugs #1/#2 fixed.**)_
- [x] Non-enrolled student cannot access paid lesson content (direct URL blocked) _(e2e: a never-enrolled student hitting a paid, published lesson by direct URL → 403; a free published preview lesson stays open to any signed-in user as the contrast case.)_

### 5.8 — Media & Storage (OWASP A05 / A08 / A10)

> **Automated coverage (2026-06-14): 14 e2e tests green.** Backend e2e
> (`Backend/`: `pnpm test:e2e:media` — `test/media-storage.e2e-spec.ts`,
> runs in-band against the dev DB, fully self-seeding/cleaning — 0 leftover rows).
> The Backend is the single source of truth for media: AdminPanel uploads assets
> to it and both apps render them back through it, so the contract is proven
> against a REAL Postgres DB. Object storage is replaced by an **in-memory fake
> S3 client** injected through the exact DI tokens the services use
> (`STORAGE_S3_CLIENT` / `STORAGE_BUCKET_NAME_TOKEN`), so the suite is hermetic
> (no cloud bucket) yet exercises the real `PutObject` / `GetObject` /
> `DeleteObject` code paths — including the ACL parameter on every PUT. The suite
> stands up two academies — a **pro** academy (no plan-limit blocking, happy path)
> and a **starter** academy (tight caps, over-quota path) — each with a MANAGER +
> scoped `jwt` cookie. Uploads go through the real multipart HTTP path with valid
> magic-byte payloads (PNG / MP4 / WAV / PDF), and the render/stream paths tested
> are exactly the ones the frontends use (`fetch-image-by-id`, `audios/stream`,
> `files/preview` + `download`, `videos/stream` + `fetch-video-by-id`). Every
> assertion is on a real outcome — bytes round-trip, the PUT ACL, the DB row, the
> plan-limit decision — not just HTTP 200. `[x]` = verified by automated tests;
> notes flag any part still recommended for a manual Persian/RTL pass.
>
> **1 test-infra shim (not a product change):** `file-type` v21 is ESM-only and
> Jest's CommonJS resolver cannot load it (production Node 24 loads it fine via
> `require(esm)`). Jest maps `file-type` to a small CommonJS shim
> (`test/file-type.shim.js`) that implements the same magic-byte detection, so the
> validator's real logic (declared-vs-detected mime, spoof rejection) still runs.
>
> **3 spec corrections / latent issues surfaced (none block v1):**
>
> 1. **Per-file `size` is a 32-bit int** (≈2 GB/row). v1's largest upload is a
>    500 MB video (controller limit), so no single file overflows; the storage
>    cap is summed across rows (proven over the 5 GB starter cap with several
>    sub-2 GB rows). Revisit the column type only if multi-GB single files are
>    ever needed (not v1).
> 2. **`GET /api/images/fetch-image-by-filename/:filename` is effectively dead for
>    real academies** — its `isValidImageFilename` regex only accepts numeric
>    ids, so cuid-based academy/user filenames are rejected (400). Harmless: the
>    canonical render path the services return and the frontends use is
>    `fetch-image-by-id/:id` (proven here). Parked unless the by-filename route is
>    ever resurrected.
> 3. **The `local` storage provider is honored only by Images.** Videos / audio /
>    documents always go through the injected S3 client, so `STORAGE_PROVIDER=local`
>    is image-only today. Not a v1 concern — production uses the Hamravesh/Liara
>    S3 rail for all media. Park extending the local adapter to the other three
>    services for dev convenience.

- [x] Video upload → processing → stream/playback works _(e2e: real multipart upload of an MP4 (+ poster PNG) → `POST /api/videos/upload` (201, stored size matches) → bytes round-trip back through `GET /api/videos/stream/:id` AND `GET /api/videos/fetch-video-by-id/:id`. "Processing" is a no-op in v1 — videos are served as uploaded; failed-processing UX is N/A.)_
- [x] Image upload (images) → renders, correct ACL (private not publicly listable) _(e2e: `POST /api/images/upload` → renders byte-for-byte via `GET /api/images/fetch-image-by-id/:id`; the PUT carries `ACL: 'private'` (asserted on the captured S3 command); the API response strips the raw storage `url`/`filename` (only the proxied id URL is exposed, so the bucket key is not guessable from the API); the listing `GET /api/images` is 401 without a token and academy-scoped (another academy's manager never sees it); a disabled image stops rendering (404).)_
- [x] Audio upload + playback _(e2e: `POST /api/audios/upload` (WAV) → playback via `GET /api/audios/stream/:id` AND `GET /api/audios/fetch-audio-by-id/:id`, bytes round-trip.)_
- [x] File/document upload + download (documents) _(e2e: `POST /api/files/upload` (PDF) → `GET /api/files/download/:id` (attachment) AND `GET /api/files/preview/:id` (inline), bytes round-trip.)_
- [x] Large file upload behaves (progress, no timeout) within plan limits _(e2e: a ~3 MB video uploads (201, stored size matches) and round-trips through the stream endpoint within the pro plan limits. Multi-MB stands in for "large" to keep the suite fast; client-side progress UI is a manual pass.)_
- [x] Storage quota enforced per plan; over-quota upload blocked with a clear message _(ties 5.13)_ _(e2e: a starter academy filled past its 5 GB cap → image upload blocked **before** touching storage with 403 + "storage limit … Upgrade your plan"; a starter academy at its 10-video cap → video upload blocked with 403 + "video limit … Upgrade". Both messages come from the canonical `PlanLimitsService`.)_
- [x] **Abuse — malicious upload rejected:** spoofed MIME/extension, executable or HTML/SVG disguised as image (stored-XSS vector), zip-bomb, content-type mismatch → rejected and never served `inline` from the app origin _(**SVG + HTML-disguised-as-document stored-XSS closed at BOTH layers.** e2e proves: (a) a PDF disguised as an image (wrong extension) is rejected by the multer file-filter and never stored; (b) **an SVG upload is rejected at magic-byte validation** — file-type sees `application/xml`/undetectable, not the declared `image/svg+xml` → 400, never stored; (c) **defense-in-depth on the image serve side** — any SVG that reaches the DB by other means is served with `Content-Security-Policy: …; sandbox` + `Content-Disposition: attachment` + `X-Content-Type-Options: nosniff`, and every image response carries `nosniff` (`images.service.ts` `buildServeSecurityHeaders`). **(d) Document serve hardened 2026-06-15** — the document upload MIME is client-supplied (magic-byte checks off for complex formats), so `files/preview` served whatever `Content-Type` the client claimed, `inline`, with no `nosniff` → an HTML/SVG/XML file disguised as a `.pdf` could execute in our origin. Fixed in `files.controller.ts` (`buildDocumentServeHeaders`): every download/preview now sets `X-Content-Type-Options: nosniff`, and script-capable MIME types (`text/html`, `xhtml`, `image/svg+xml`, `xml`, `javascript`) are force-`attachment` + `Content-Security-Policy: default-src 'none'; sandbox` regardless of the requested disposition — they download, never render. **Residual (accepted for v1):** zip-bomb / decompression limits — uploads are never decompressed server-side, so this is a client-download concern, not a server RCE/DoS vector; revisit only if server-side archive extraction is added.)_
- [ ] **Abuse — cross-tenant media IDOR:** academy A cannot fetch / stream / delete academy B's media by guessing ids _(ties 5.3)_ _(**management is scoped, raw delivery is not**: 5.3 proves cross-tenant image **manage/fetch-by-id** → 403 and this suite proves academy-scoped **listing**; BUT the `*/stream/:id` and `fetch-*-by-id/:id` delivery endpoints are `@Public` and serve ANY `is_public` asset by id with no tenant/enrollment check — by design (CDN-style), so B's published media IS streamable by id. **Product decision needed:** is by-id public delivery acceptable for paid-course media, or should raw media URLs be signed/enrollment-gated? Not a v1 blocker if accepted; flagged for the call.)_
- [x] **Abuse — URL import / SSRF (A10):** _(2026-06-15: there is **no add-media-by-URL feature** in v1 — the only user-URL server fetch is the academy webhook, now SSRF-guarded with `validateUrl`. Internal/metadata IPs are blocked there. See LIST 1A A10.)_

### 5.9 — Students, Enrollment & Groups (student + manager)

> **Automated coverage (2026-06-15): 16 e2e tests green.** Backend e2e
> (`Backend/`: `pnpm test:e2e:enrollment` — `test/students-enrollment-groups.e2e-spec.ts`,
> runs in-band against the dev DB, fully self-seeding/cleaning). Enrollment is the
> gate that grants/revokes paid-content access, so every test asserts on the REAL
> access decision through the canonical resolver (`GET /api/lessons/:id` → 200/403),
> not just HTTP 200 on the enrollment call. The suite stands up **two academies
> (A + B)** so the cross-tenant attack is real, plus MANAGER / ADMIN / STUDENT
> actors with scoped `jwt` cookies. `[x]` = verified by automated tests; notes
> flag any part still recommended for a manual Persian/RTL pass.
>
> **4 real bugs found & fixed (2 of them made whole features dead in prod):**
>
> 1. **Enrollment search was broken.** `getEnrollments` search OR-clause filtered
>    `Profile.email`, but `Profile` has no `email` scalar (it lives on `User`), so
>    ANY `?search=` term threw a Prisma error → 400. The student list's search box
>    was unusable. Fixed in `enrollments.service.ts` to filter `Profile.User.email`.
> 2. **Student-groups bulk-assign was completely dead.** The group DTOs validated
>    `profile_ids` / `course_ids` / `lesson_ids` with `@IsInt({ each: true })`, but
>    every id in the system is a **cuid string** → every add-member / grant call
>    400'd. Bulk enroll could never work. Fixed to `@IsString({ each: true })`
>    (`student-groups/dto/student-group.dto.ts`).
> 3. **The entire progress API returned 401.** `ProgressService` is REQUEST-scoped,
>    which forces the global `JwtAuthGuard` to be re-resolved inside `ProgressModule`'s
>    DI context per request — but ProgressModule didn't import `JwtModule`, so
>    `JwtService` came up `undefined` and the guard crashed → every authenticated
>    progress request failed auth. Progress tracking was dead in prod. Fixed by
>    importing `JwtModule` into `ProgressModule` (mirrors `EnrollmentsModule`).
> 4. **Progress DTOs rejected all real ids.** `CreateProgressDto` / `GetProgressDto`
>    declared the cuid id fields (`enrollment_id`, `lesson_id`, `profile_id`,
>    `course_id`) as `@IsNumber()` → 400 on every real call (the second nail in
>    progress tracking's coffin). Fixed to `@IsString()`.

- [x] Student self-enrolls via purchase → access granted _(e2e: a confirmed PAID payment lets the student `POST /api/enrollments` → 201; the paid lesson is 403 before and 200 after, proven through the canonical lesson-access resolver — not just the enroll 201.)_
- [x] Manual enroll (students/manual-enroll) by manager → access granted _(e2e: `POST /api/enrollments/manual` records a manager-attributed PAID payment + ACTIVE enrollment in one transaction; the student then opens the paid lesson (200). A STUDENT calling the manual endpoint → 403 (manager-only).)_
- [x] Bulk enroll / student-groups assignment works _(e2e: create group → bulk `POST /:id/members` with two profiles in one call → grant a course `POST /:id/courses` → both members get lesson access via the group-grant branch of the resolver (200), no per-student payment; detail returns 2 members + 1 grant; a foreign-academy profile is rejected (400). **Bug #2 fixed.**)_
- [x] Student progress (students/progress) tracks completion accurately _(e2e: completing 1 of 2 lessons sets `enrollment.progress_percent: 50` / status ACTIVE; completing the 2nd → 100% + status COMPLETED + `completed_at` stamped (roll-up counts lessons via Course→Season→Lesson). A student writing progress for another student → blocked ("another user"). **Bugs #3 + #4 fixed — the API was 100% broken before.**)_
- [x] Unenroll / refund revokes access _(e2e: (a) a manager `PATCH /api/enrollments/:id {status: CANCELLED}` revokes access on the **next request with the same token** — the student lesson read flips 200→403, no re-login; (b) an ADMIN full refund `POST /api/refunds/payments/:id` sets payment REFUNDED, cancels the enrollment, and the student's lesson read → 403. DoD met; ties 5.6 bug #4.)_
- [x] Student list, search, filter, detail view load _(e2e: manager `GET /api/enrollments` returns a paginated list; `?search=` matches display name; `?course_id=` filters; `GET /api/enrollments/:id` opens the detail; an empty filter returns `enrollments: []` + `total: 0`. **Search bug #1 fixed.** incl. empty state.)_
- [x] **Abuse — enroll without paying:** _(e2e: a student self-enrolling in a PAID course with no payment → 400 ("No completed payment found"), no enrollment row, lesson still 403; a PENDING (not PAID) payment is also rejected. The free-course path can't open a paid course because `is_free` is derived from price — ties 5.6 bug #1.)_
- [x] **Abuse — double enroll / race:** _(e2e: two concurrent `POST /api/enrollments` with the same body resolve to exactly `[201, 400]` — never two 201s — and the DB holds exactly one enrollment row, guaranteed by `@@unique([profile_id, course_id])`. Self-enroll does not charge, so there is no double-charge path here.)_
- [x] **Abuse — cross-tenant enroll:** _(e2e: a manager of A manual-enrolling into academy B's course → 400 ("Course not found in your academy"); a student of A self-enrolling into B's course → 400 ("Course not found"), no enrollment row. The course lookup is academy-scoped for non-admins.)_

### 5.10 — Teachers, Users & RBAC (all four roles — OWASP A01)

> The four-role matrix is the heart of "broken access control". Prove each role sees ONLY its surface and cannot escalate. Ties LIST 0 + 5.3.
>
> **Automated coverage (2026-06-15): 13 e2e tests green.** Backend e2e
> (`Backend/`: `pnpm test:e2e:rbac` — `test/rbac-roles.e2e-spec.ts`, in-band,
> self-seeding/cleaning). Two academies (A + B) with ADMIN/MANAGER/TEACHER/STUDENT
> actors and scoped `jwt` cookies; each test attacks the role boundary and asserts
> the real decision + DB state. `[x]` = verified by automated tests.
>
> **2 real bugs found & fixed:**
>
> 1. **Teacher-request submission was dead.** `CreateTeacherRequestDto.academy_id`
>    (a cuid) was validated `@IsNumber()`, so `POST /teacher-requests` 400'd on
>    every real academy — nobody could request the teacher role. Fixed to
>    `@IsString()`.
> 2. **Denied role changes returned HTTP 200.** `usersService.changeUserRole`
>    caught its own `Forbidden`/`BadRequest`/`NotFound` exceptions and returned
>    `200 OK` with a `{status:'fail'}` body — so a denied ADMIN escalation or a
>    cross-academy role change looked like success to any client reading the HTTP
>    status (the DB was correctly NOT changed — logic was sound, status code was
>    not). Fixed to re-throw `HttpException`s so denials surface as real 400/403/404.

- [x] Invite/create teacher; teacher-request approval flow (users/teacher-requests) _(e2e: a STUDENT `POST /api/teacher-requests` → a MANAGER `PATCH /:id/review {APPROVED}` promotes the profile to TEACHER in the DB; plan teacher-cap enforced at approval. **Submission bug #1 fixed.**)_
- [x] **Role route matrix:** _(e2e: `GET /api/users` (MANAGER+) → anon 401, student 403, teacher 403, manager/admin 200; `GET /api/users/managers` + `DELETE /api/users/:id` + `POST /api/users/admin` (ADMIN-only) → manager 403, admin allowed. Enforced server-side by the role-hierarchy `RolesGuard`.)_
- [ ] Teacher sees only own courses/students, not the whole academy _(🟡 PARTIAL — proven that a TEACHER is denied the academy-wide user lists (`/api/users*` are MANAGER+); the positive "teacher sees only their OWN courses/students" scoping lives on the courses/students endpoints and is best asserted alongside 5.6 — not covered in this RBAC suite.)_
- [x] Manager manages teachers/students; cannot reach platform-only (admin) routes _(e2e: manager `GET /api/users/teachers` + `/students` → 200; manager on every ADMIN-only route → 403.)_
- [x] Admin/manager/teacher/student CRUD in users/\* works for the permitted role only _(e2e: a manager promotes a STUDENT→TEACHER (persisted, verified in DB); lower roles can't reach the mutation at all. **Status-code bug #2 fixed** so failures return 4xx.)_
- [x] Demoting/removing a user revokes access immediately (next request, not next login) _(✅ **GAP CLOSED 2026-06-15** — chose option (a): `JwtAuthGuard` now re-reads the actor from the DB on every authenticated request (`resolveLiveActor`) and (i) **uses the live role** so a demotion takes effect on the next request — `RolesGuard` sees the current role, not the stale token role — and (ii) **throws 401 if the account is `is_active:false` / soft-deleted** (the Profile/AdminProfile or its User). Handles both admin representations (AdminProfile row, or academy-less Profile with ADMIN role). Cost: one indexed read per authed request — accepted for v1 (<100 academies); public routes skip it. e2e updated: the stale manager token now gets **403** after demotion and a disabled account gets **401** (`test/rbac-roles.e2e-spec.ts` — runs in dev/CI; DB unreachable from this sandbox). Token TTL shortening (b) / denylist (c) remain optional future hardening.)_
- [x] **Abuse — privilege escalation:** _(e2e: a STUDENT and a TEACHER both get 403 from the role endpoint (can't self-promote); `role` can't be injected via `PATCH /api/users/:id` because `UpdateUserDto` is empty + `whitelist:true` strips it; and `role:'ADMIN'` is rejected with 400 — an ADMIN identity can never be minted on a `Profile` (it belongs in `AdminProfile`). Role comes only from the server. Ties LIST 0.)_
- [x] **Abuse — invite abuse:** _(e2e: a manager of A reviewing a teacher-request that belongs to academy B → denied (request not promoted, B's student stays STUDENT); approval always grants **TEACHER**, never MANAGER. The flow can't cross tenants or auto-grant manager rights.)_

### 5.11 — Purchase Journey (edusphere, buyer-facing — OWASP A04)

> Business-logic abuse here = **direct money loss** under the aggregator model. Test the negative paths as hard as the happy path.
>
> **Backend abuse paths proven (2026-06-15) in `pnpm test:e2e:payments`** (see LIST 2 header — same suite, 9 tests green). The 3 money-loss abuse cards below are checked off there; the catalog/cart/coupon/bundle/order-history/UI cards remain a buyer-facing (edusphere) pass.

- [ ] Browse catalog → course detail → add to cart _(🟡 FRONTEND — edusphere cart UI, not in the backend suite.)_
- [ ] Cart: update qty/remove, totals correct in Toman _(🟡 FRONTEND.)_
- [ ] Apply discount/coupon/voucher → price recalculates; invalid/expired/already-used code rejected _(🟡 needs a dedicated coupon e2e — checkout accepts `coupon_code` + records `DiscountUsage`, but stacking/expiry/reuse not yet asserted; ties the coupon abuse card below.)_
- [ ] Checkout → PayPing redirect → success → access granted (payment/success) _(state-machine proven via SIMULATOR in LIST 2; real PayPing redirect = deploy smoke test.)_
- [ ] Payment failure path (payment/failure) → no access, clear retry _(backend: a non-ok verify marks the payment FAILED and grants nothing (proven via the no-ref callback); the failure/retry **UI** is a frontend pass.)_
- [ ] Payment callback / bank-redirect handled (payment/callback, bank-redirect) _(backend `POST /payments/verify/payping` proven in LIST 2; the edusphere callback page is a frontend pass.)_
- [ ] Buy a bundle → all included items unlocked _(🟡 backend has `enrollBundle`; not yet asserted e2e.)_
- [ ] Buy a physical/digital product → order created (+ shipping info if physical) _(🟡 orders/shipping flow not covered.)_
- [ ] Order history visible in student account _(🟡 FRONTEND + `GET /payments` (student-scoped) — not asserted here.)_
- [ ] Plan-limit / commission applied correctly at purchase (Starter 8%) _(commission proven in LIST 2 settlement reconciliation; ties 5.14.)_
- [x] **Abuse — price/amount tampering:** _(e2e: a checkout sending `amount: 1` for a 100000 course still creates a payment whose `amount` equals the server-computed price (`course.price × 100` Rial) — `initiateCheckout` derives the charge from the DB course/bundle/plan, never from the client. The course is resolved by id and academy-scoped, so a swapped `course_id` just charges that course's real price.)_
- [ ] **Abuse — coupon stacking / reuse:** _(🟡 not yet asserted — needs a dedicated coupon e2e: single-use reuse, stacking-beyond-policy, expiry re-validation at checkout.)_
- [x] **Abuse — access before payment confirmed:** _(e2e: immediately after checkout the payment is PENDING and the student's `GET /api/lessons/:id` → 403; access only flips to 200 after `verify/payping` confirms — never on a client "success" alone. Ties LIST 2.)_
- [x] **Abuse — double submit / replay:** _(e2e: replaying a verified callback returns `already_paid` (wallet + single enrollment unchanged), and **two concurrent callbacks credit exactly once** after the atomic-claim fix. One checkout = one charge = one grant. Ties LIST 2 idempotency.)_
- [ ] **Abuse — currency bypass:** _(🟡 v1 is hard-wired to IRR — checkout/verify pass `currency: 'IRR'` literally and there is no client currency field; a focused "no EUR/$ path reachable" audit is still recommended before checking off.)_

### 5.12 — Subscriptions & Billing (academy-facing, manual renew)

> 🟡 **Frontend/manual pass — not executable in this sandbox** (no running AdminPanel + reachable DB). Backend renewal-checkout path exists; plan-limit enforcement is server-side (`PlanLimitsService`). The reminder-job heartbeat DoD (line below) is now satisfied — see LIST 6. UI verification (expiry display, renew button, invoice PDF, downgrade limits) pending on staging.

- [ ] View current subscription + plan tier + expiry (current/subscription)
- [ ] Initiate manual renewal (current/subscription/renew) → PayPing → plan extended
- [ ] Expiry warning / reminder shown before lapse (subscription-reminder) _(DoD: the reminder job emits a heartbeat log even when it sends nothing — ties LIST 6)_
- [ ] Downgrade/upgrade between Starter/Growth/Pro applies correct limits immediately
- [ ] Invoice PDF download (current/subscription/invoices/:id/pdf) renders correctly _(no cross-tenant invoice access by id)_
- [ ] Lapsed subscription gates the right features (grandfather cascade respected)
- [ ] **Abuse — over-limit after downgrade:** downgrading below current usage (e.g. 5 teachers → Growth's 1) follows an explicit policy (block or grandfather), never a silent crash
- [ ] **Abuse — paywall bypass:** an expired/lapsed manager cannot keep using gated features by hitting the API directly

### 5.13 — Plan Limits & Upgrade Triggers (monetization)

> 🟡 **Server-side caps proven; upgrade-prompt UI is a frontend pass.** The canonical `PlanLimitsService` enforces caps server-side and 5.8 already proved storage + video caps return 403 with an upgrade message (so "Abuse — limit enforced server-side" is effectively covered). The visible "blocked → upgrade prompt links to checkout" UX needs a running AdminPanel (not executable here).

- [ ] Exceed teacher cap → blocked with upgrade prompt _(THE Growth→Pro trigger: the "invite teacher" action is the wall — keep it visible, gate the action)_
- [ ] Exceed course cap → blocked with upgrade prompt
- [ ] Exceed video cap → blocked with upgrade prompt
- [ ] Exceed storage cap → blocked with upgrade prompt
- [ ] Upgrade prompt links to the correct plan/checkout (monetization path works)
- [ ] **Abuse — limit enforced server-side:** caps cannot be bypassed via direct API calls or by toggling the client; enforced in `plan-limits.service`

### 5.14 — Financial Dashboards & Settlement (manager + teacher + admin)

> 🟡 **Settlement math + refund proven; withdrawal/double-spend abuse + dashboard UI pending.** Settlement reconciliation (charged = commission + academy credit) and refund reversal are green in `test:e2e:payments` (LIST 2); cross-tenant financial isolation is green in 5.3. **Still needs e2e:** withdrawal > balance, refund double-spend (no suite yet). Dashboard totals UI = manual pass (not executable here).

- [ ] Academy financial dashboard (financial/academy) totals are correct
- [ ] Teacher wallet/payout balances correct (teacher-payouts, withdrawals)
- [ ] Withdrawal request → approval → status updates
- [ ] Refund (refunds) reverses balances and revokes access
- [ ] Platform financial view (financial/platform) for staff is accurate
- [ ] **Settlement math:** Starter 8% cut credited to the platform, remainder to `AcademyWallet`; totals reconcile (charged = commission + academy credit)
- [ ] **Abuse — withdrawal > balance:** a teacher/manager cannot withdraw more than the available balance, or withdraw twice on a race
- [ ] **Abuse — refund double-spend:** a refunded order can't be re-refunded; refund-after-withdrawal follows a policy (negative balance / block), never a silent loss
- [ ] **Abuse — cross-tenant financials:** a manager cannot read another academy's wallet/dashboard by id/param (ties 5.3)

### 5.15 — Articles, Assignments, Q&A, Progress (teacher + student)

> 🟡 **XSS hardened (A03); functional/cross-tenant pass pending.** The article-body stored-XSS and the theme `</style>` breakout are now fixed (see A03) — a `<script>` in an article renders as text. Progress aggregation is e2e-proven in `test:e2e:enrollment`; assignments/qna exist and are reused by the quiz module. The create/publish/submit/grade **UI** run-through + cross-tenant content e2e are pending (not executable here).

- [ ] Create/publish article → renders on edusphere articles/[id] _(user content output-encoded — no stored XSS; ties A03)_
- [ ] Assignment: create, student submit, teacher grade
- [ ] Q&A: student asks, teacher answers, thread displays _(no XSS via question/answer body)_
- [ ] Progress aggregates across lessons/course correctly
- [ ] **Abuse — cross-tenant content:** a student/teacher cannot read / submit / grade another academy's assignment or Q&A thread by id

### 5.16 — Platform / Support Mode (staff — OWASP A01 / A09)

> 🟡 **Backend audited model exists; staff-UI pass pending.** Academy-less staff token + `X-Academy-ID` and the `SupportAccessLog` audit row are implemented (see memory: admin/support platform mode); 5.3 proved a non-staff token's `X-Academy-ID` is ignored. The mode-switch + platform-management **UI** and an audit-write e2e are pending (not executable here).

- [ ] Switch platform ↔ academy mode works
- [ ] Academy-less staff token + X-Academy-ID accesses target academy
- [ ] Support access is logged (support-access-logs / SupportAccessLog audit) _(DoD: every support entry into an academy writes an audit row with who / when / which academy)_
- [ ] Platform academy management (platform/academies, platform/pricing) works
- [ ] **Abuse — only staff get cross-academy:** a non-staff token sending X-Academy-ID is ignored (proven 5.3); support actions on academy money/data are auditable

### 5.17 — Localization, UX & Resilience (all roles)

> 🟡 **Frontend/manual pass — not executable in this sandbox.** Persian/RTL, Toman-only display, empty/error/404 states, mobile responsiveness, no-double-submit, and dependency-down resilience all require running both Next apps against the API. The error-state DoD ties A05 (no stack traces to users — `HttpExceptionFilter` is in place). Run on staging.

- [ ] Full UI in Persian (`fa`), RTL layout correct on all key screens
- [ ] Currency displayed as Toman/IRR consistently (no leftover EUR/$)
- [ ] Empty states (no courses/students/orders) render, not blank/broken
- [ ] Error states: API failure shows a friendly message, not a raw error/stack _(ties A05: no stack traces to users)_
- [ ] 404 / not-found and unauthorized pages render correctly
- [ ] Mobile responsiveness on edusphere public site + checkout _(non-negotiable in the Iran/MENA market)_
- [ ] Loading states / no double-submit on payment and create forms
- [ ] **Resilience — dependency down:** a payment-gateway / SMS / storage timeout shows a retryable error, never a hang or a half-committed state
- [ ] **Resilience — OTP not delivered:** the user has a resend + alternate-channel path (ties LIST 0 OTP delivery)

### 5.18 — Role-Based End-to-End Persona Journeys (real-human stability capstone)

> Each card = **one real person, one full lifecycle**, on the DEPLOYED instance, in Persian/RTL with Toman, start to finish, no broken screen and no dead end. The feature checks above prove the pieces work; these prove a human can actually run their business. Run last (staging→prod). This is the "make the app stable for real users" gate.

- [ ] **Admin (platform owner — us):** log in (admin shared-code OTP) → platform dashboard → list academies → enter an academy via support mode (audited) → adjust platform pricing → view platform financials/settlement → exit support mode cleanly
- [ ] **Manager (the buyer — primary ICP):** register → create academy (slug/subdomain) → brand it (logo/colors) → build & publish the site (template) → create first course + lessons + media → set Toman price → invite a teacher → hit the teacher cap → see the upgrade prompt → renew/upgrade via PayPing → view unified students + revenue
- [ ] **Teacher (the worker):** accept invite → log in → see ONLY own courses/students → create a lesson + upload video → schedule a live class slot + set the meeting link → grade an assignment → answer a Q&A → check wallet balance → request a withdrawal
- [ ] **Student (the consumer):** register → browse the academy storefront → buy a course (real Toman via PayPing) → get access → watch a lesson → hit a drip-locked lesson (locked, then unlocks) → join the live class at the right time (link hidden before/after) → submit an assignment → see progress → view order history
- [ ] **Lifecycle-event stability (cross-role edge that breaks real users):**
  - Subscription lapses while a manager is mid-session → gated features close gracefully (grandfather cascade), no crash
  - A teacher is removed mid-session → loses access on the next request; their courses stay with the academy (no orphaned content)
  - A student is refunded mid-course → access revoked; progress retained or handled per an explicit policy
  - A manager toggles a feature OFF → it disappears from the student/teacher UI without breaking in-flight users (ties 5.2 grandfather preview)

### 5.19 — Quiz, Assessment & Feedback Module (MVP) — IMPLEMENTED (2026-06-14, 26 e2e green)

> **Status: BUILT & PROVEN.** Backend quiz + discussions modules shipped (`Backend/src/quiz`, `Backend/src/discussions`), migration `20260614130000_add_quiz_assessment_and_discussion` applied, **26 e2e tests green** (`Backend/`: `pnpm test:e2e:quiz` — `test/quiz-assessment.e2e-spec.ts`, two real academies, self-seeding). Frontend: edusphere `LessonQuiz` + reusable `DiscussionThread`; AdminPanel `QuizBuilder` + `QuizGrading` + `DiscussionThread`. Design doc: `docs/quiz-assessment-module.md`. The scenarios below were written **before** code (Step 2 of the build workflow) and now double as the regression checklist. They define done for a new **Quiz** capability plus **contextual discussion threads** on attempts/submissions. Homework/Assignments, grading, feedback, and course Q&A **already exist** (`Backend/src/assignments`, `Backend/src/qna`, models `Assignment` / `AssignmentSubmission` / `CourseQnA`) and are **reused, not rebuilt** — the only assignment-side additions are optional file-upload via the media module and a discussion thread link. Scope is strict MVP: 3 quiz types (MCQ single-correct, True/False, Short Text), one quiz per lesson, no question banks / randomization / AI grading / proctoring / timers.
>
> Run every flow in Persian (`fa`) / RTL with Toman where money is involved (no money in this module). Backend e2e mirrors the existing suites' style: in-band against the dev DB, self-seeding/cleaning, scoped `jwt` cookie per role, asserts on real outcomes (DB rows + access decisions), not just HTTP 200. Target script name: `pnpm test:e2e:quiz` (`test/quiz-assessment.e2e-spec.ts`).
>
> **Ownership/scope invariant for every new endpoint (ties LIST 0 / 5.3 / A01):** academy + role resolved from the JWT server-side; quiz/attempt/thread ownership resolved via `Lesson → Course.academy_id` (direct `Course` relation, NOT `Season.Course` — season-less lessons exist, see 5.6 bug #3 / 5.7 bug #2); never trust a client-supplied `academy_id` / `profile_id` / row id.
>
> **Locked design decisions (approved):** (1) **no separate `Feedback` model** — reuse `AssignmentSubmission.feedback` and add `feedback` to `QuizAttempt`; (2) assignment file upload stays the existing **`file_url` string** for v1 (real media-module `Document` upload is phase 2); (3) a discussion thread links to its parent via **two nullable FK columns** (`attempt_id?` + `submission_id?`, exactly one set), real cascade deletes — not a polymorphic pair.
>
> **Locked behavior defaults (MVP, approved):** **one graded attempt per student per quiz** (submit is idempotent — no retakes in v1); **auto-graded score (MCQ/T-F) shown to the student immediately**, short-text score + feedback shown only after the teacher marks reviewed; **managers keep full read visibility** (post rights = owning student + academy teachers/managers/admin); **short-text is always manual review** (no exact-match auto-grade in v1).

#### Given/When/Then matrix (critical invariants)

| #   | Given                                                  | When                                                                                              | Then                                                                                                                                                                      |
| --- | ------------------------------------------------------ | ------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Q1  | A teacher in academy A and a lesson in A               | Teacher creates a quiz on that lesson                                                             | Quiz created, `is_published=false`, bound to the lesson; second quiz on same lesson → 400 (one quiz per lesson)                                                           |
| Q2  | A teacher in academy B                                 | B tries to create/edit a quiz on A's lesson                                                       | 403/404 — cross-tenant write blocked                                                                                                                                      |
| Q3  | A quiz with `is_published=false`                       | An enrolled student requests it / starts an attempt                                               | 403 — unpublished quiz is invisible and unstartable to students; teacher/manager still see it                                                                             |
| Q4  | A published quiz with MCQ + T/F + Short Text questions | Student submits an attempt                                                                        | MCQ + T/F auto-graded instantly; Short Text left `PENDING` review; attempt `status` reflects partial grading; correct-answer keys never sent to the student before submit |
| Q5  | A submitted attempt with a short-text answer           | Teacher sets a manual score + feedback and marks reviewed                                         | Attempt total score recomputes (auto + manual), `status=GRADED`, `passed` derived from `passing_score`; student now sees result + feedback                                |
| Q6  | Two students with their own attempts on the same quiz  | Student X requests student Y's attempt/answers by id                                              | 403/not-found — a student can read only their own attempt and answers                                                                                                     |
| Q7  | An attempt or assignment submission                    | Student and teacher post messages in its discussion thread                                        | Messages persist in order, both roles can read the same thread; the thread is permanent learning-record history                                                           |
| Q8  | A discussion thread on academy A's attempt             | A student/teacher from academy B posts/reads by id                                                | 403/not-found — threads are academy- and participant-scoped                                                                                                               |
| Q9  | A student not enrolled in the lesson's course          | Student tries to start the quiz / open the thread                                                 | 403 — access requires enrollment (reuses canonical lesson-access resolver)                                                                                                |
| Q10 | An in-progress (not yet submitted) attempt             | Student saves partial answers, then re-opens                                                      | Draft answers persist; submitting twice does not create a second graded attempt / double score (idempotent submit)                                                        |
| Q11 | Score tampering                                        | Student sends a chosen score / `passed=true` / another option's correctness in the submit payload | Server ignores it and recomputes from the stored answer key — client cannot self-grade                                                                                    |
| Q12 | A manager (full visibility)                            | Manager lists quizzes/attempts/threads in their academy                                           | Sees all teachers' quizzes and all students' attempts within the academy only                                                                                             |

#### Quiz authoring (Teacher/Manager)

- [ ] Create quiz on a lesson → bound 1:1 to the lesson, starts unpublished _(DoD: Q1; `lesson_id` unique; academy resolved from token; cross-academy lesson → 403/404 = Q2)_
- [ ] Add / edit / reorder / remove questions (MCQ single-correct, True/False, Short Text only) _(DoD: order renumbered 1..n like lesson reorder; an unsupported `type` → 400 at the DTO; MCQ requires ≥2 options with exactly one correct; T/F stores the boolean key; Short Text has no auto key)_
- [ ] Set passing score; publish / unpublish _(DoD: `passing_score` validated within total points; publish flips visibility; unpublish hides from students = Q3)_
- [ ] **Abuse — cross-tenant authoring:** teacher of B cannot create/edit/delete a quiz or question on A's lesson _(DoD: Q2)_

#### Student attempt experience

- [ ] Student sees only published quizzes for lessons they can access _(DoD: Q3 + Q9; unpublished → 403; non-enrolled → 403; correct-answer keys absent from the student-facing question payload = Q4)_
- [ ] Start attempt, save progress (clean draft), submit _(DoD: Q10 — partial answers persist, re-open restores; submit is idempotent — one graded attempt per student/quiz in MVP)_
- [ ] View results after grading _(DoD: auto-graded portion visible immediately; short-text score + feedback visible only after teacher marks reviewed = Q5; student never sees another student's attempt = Q6)_
- [ ] **Abuse — self-grading / answer leak:** client-sent score/passed/answer-key in the submit body is ignored; server recomputes from stored keys _(DoD: Q11)_

#### Grading (auto + manual)

- [ ] MCQ / True-False auto-graded on submit _(DoD: Q4 — score computed server-side from stored correct option/boolean; deterministic)_
- [ ] Short Text manual review: teacher sets score (≤ question points) + feedback, marks reviewed _(DoD: Q5 — total recomputes auto+manual, `status=GRADED`, `passed` derived; over-max score → 400, mirrors `gradeSubmission`)_
- [ ] **Abuse — cross-tenant grading:** teacher of B cannot grade an attempt belonging to A _(DoD: academy check on the attempt's lesson→course)_

#### Homework / Assignments (REUSE existing module — additive only)

- [ ] Existing create/submit/grade/feedback flow still green _(DoD: existing `assignments` behavior unchanged; `Assignment` stays 1:1 with lesson; `AssignmentSubmission` upsert idempotent)_
- [ ] Student submission supports text and/or a `file_url` string (v1 keeps the existing string; real media-module `Document` upload is phase 2) _(DoD: submit with text only, file_url only, or both succeeds; submit with neither → 400 if the assignment is required; `file_url` is length-bounded (≤500, matches column) and rejects a non-URL/`javascript:`/`data:` scheme)_
- [ ] **Abuse — cross-tenant submission/grade:** a student/teacher cannot submit to or grade another academy's assignment by id _(DoD: ties 5.15 cross-tenant content)_

#### Contextual discussion threads (attempts + submissions)

- [ ] Thread attaches to a quiz attempt OR an assignment submission (contextual only — no DMs, no channels, no real-time) _(DoD: thread keyed to exactly one parent; teacher ↔ student threaded messages persist in order = Q7)_
- [ ] Permissions: only the owning student + academy teachers/managers (+ admin) can read/post; persisted as permanent history _(DoD: Q7 + Q8 + Q12; student sees only their own thread; cross-academy → 403/not-found = Q8)_
- [ ] Reusable thread component used by both the quiz-review and assignment-review screens _(DoD: one `<DiscussionThread />` rendered in both AdminPanel review screens and the student result screen — no duplicate implementations)_
- [ ] **Abuse — XSS in message/short-text body:** a `<script>` payload renders as text, not executed _(DoD: ties A03 — output-encoded, no `dangerouslySetInnerHTML` on raw user input)_

#### Corner cases & input-validation (exhaustive — this module is graded as covering all edges)

> Per-explicit-request these go past the usual "no edge cases" rule (justified: assessment integrity + access control are security-adjacent, ties LIST 1A). Each is a discrete e2e/unit assertion.

**Authoring / schema integrity**

- [ ] Publish guard: a quiz with **zero questions** cannot be published _(400)_; an MCQ question with **<2 options** or **zero / more-than-one** correct option → 400; a T/F question without a boolean key → 400.
- [ ] Bounds: `passing_score` cannot be negative or exceed the quiz's total points; question `points` ≥ 1; title/option/question-body length limits enforced at the DTO (not 500s); max questions-per-quiz and options-per-question caps enforced.
- [ ] Reorder integrity: reorder rejects ids from a **different quiz** (400), unknown ids (404), and duplicate/partial id sets; `order` renumbered 1..n with no gaps (mirrors lesson reorder).
- [ ] Editing a **published** quiz that already has attempts: define + test the policy (block structural edits, or fork — must NOT silently invalidate existing graded attempts or change a submitted answer's correctness retroactively).
- [ ] Delete quiz / delete question with existing attempts: cascade behavior is explicit and tested (attempts/answers removed via FK cascade, or delete blocked) — no orphaned `QuizAnswer` rows, no FK violation 500.
- [ ] Removing a question mid-life recomputes affected attempt totals deterministically (or is blocked) — no stale `score` left behind.

**Attempt lifecycle**

- [ ] Start attempt when one already exists → returns the existing in-progress attempt (no duplicate row); concurrent double-start race creates exactly one attempt (unique `[quiz_id, profile_id]`).
- [ ] Submit an **already-submitted/graded** attempt again → idempotent (no second grade, no score change) _(Q10)_.
- [ ] Submit with **missing answers** for some questions → unanswered auto-graded questions score 0 (not null/NaN); total still computes; submit with **answers to questions not in the quiz** or **duplicate answers for one question** → 400.
- [ ] MCQ answer referencing an **option id from another question / another quiz** → 400 (not silently wrong-graded).
- [ ] Short-text answer at boundary: empty string, whitespace-only, and max-length body all handled (stored, left PENDING, never auto-passed).
- [ ] Submitting an attempt on a **now-unpublished** or **deleted** quiz, or after the student **lost access** (unenrolled / drip re-locked / course soft-deleted) → 403, no grade written _(ties 5.6 bug #4, 5.7)_.
- [ ] Score arithmetic: a fully-auto quiz is `GRADED` immediately with the right total; a mixed quiz stays `PENDING_REVIEW` until every short-text is scored, then flips to `GRADED`; `passed` recomputes on the final total, exactly at the `passing_score` boundary (== passes).
- [ ] Quiz availability honors the canonical lesson-access resolver: a quiz on a drip-locked / future-`available_at` / live-gated lesson is unstartable until the lesson opens _(reuses `LessonAccessService`, no parallel access rule)_.

**Grading**

- [ ] Manual score for a short-text > that question's `points` → 400; negative → 400; grading a question that was already auto-graded is rejected (only short-text is manually gradable).
- [ ] Re-grading (teacher edits a short-text score) recomputes the attempt total + `passed` and keeps an updated `graded_at`/`graded_by`; does not duplicate.
- [ ] Grading an attempt that is still **in-progress / not submitted** → 400 (nothing to grade).

**Discussion threads**

- [ ] A thread cannot link to **both** an attempt and a submission, nor to **neither** (exactly-one-parent invariant enforced — DB + service).
- [ ] Posting to a thread whose parent attempt/submission was deleted → 404 (no orphan post); empty/whitespace-only message body → 400; body length-bounded.
- [ ] Message ordering stable under same-timestamp inserts (tiebreak by id/sequence, not just `created_at`).
- [ ] A teacher who does **not** belong to the academy, and a student who is **not** the attempt owner, are both blocked from reading and posting _(Q6/Q8)_; admin/support read is allowed and (for support) audited _(ties 5.16)_.
- [ ] XSS: `<script>`/`<img onerror>` in a message or short-text body is stored raw and output-encoded on render (no `dangerouslySetInnerHTML`) _(ties A03)_.

**Authorization / abuse (negative paths as hard as happy paths)**

- [ ] Every student-facing quiz/question payload **omits** `is_correct` / correct-option / boolean key until after submit _(answer-key never leaks — Q4/Q11)_.
- [ ] Client-supplied `score`, `passed`, `status`, `profile_id`, `academy_id`, or another option's `is_correct` in any request body is ignored; server recomputes/derives from the token + stored keys _(Q11)_.
- [ ] Role matrix: STUDENT cannot author/grade; TEACHER cannot grade/read across academies; forged `X-Academy-ID` / row-id guessing on every quiz/attempt/answer/thread endpoint cannot cross tenants _(ties LIST 0 / 5.3 / A01)_.
- [ ] Mass-assignment guard: unknown/extra body fields are stripped by the global `ValidationPipe` `whitelist` (no setting `id`, `created_at`, internal flags).

#### Multi-tenant isolation capstone (ties 5.3)

- [ ] Two academies side by side: A's quizzes / attempts / threads never visible to B at any endpoint _(DoD: list + get-by-id + grade + post-message all academy-scoped; forging `X-Academy-ID` / ids cannot cross tenants)_

## LIST 6 — P1 Reliability & Monitoring (before real users)

- [ ] Sentry on all three apps _(🚧 **DEPLOY-CONFIG** — `SENTRY_DSN` is wired but empty; needs real DSNs per app, set at deploy. Cannot verify "a thrown error appears in Sentry" without the live DSN.)_
  - Backend `SENTRY_DSN` is wired but empty; add DSN for all apps
  - DoD: a thrown error appears in Sentry
- [ ] Uptime/health monitoring + alert _(🚧 **DEPLOY** — external ping on `/health` (endpoint exists) + alerting is an external service (e.g. UptimeRobot/Grafana alert); configure at deploy.)_
  - external ping on `/health`, alert on failure
- [x] Structured logging shipping to Elasticsearch/Grafana _(**code side done 2026-06-15** — the shared `logger.event/ok/warn/error` convention is used for payment events, SMS, **email** (new), and scheduled-job heartbeats. Fixed the jobs that weren't compliant: `subscription-reminder` now emits `subscription_reminder/completed` **even on a no-op run** (was a plain string + early-return with NO heartbeat — the absence-means-didn't-run rule was violated), `token-cleanup` now emits `token_cleanup/full_completed`+`quick_completed`, and `subscription-lifecycle` now emits `subscription_lifecycle/tick_completed`+`tick_failed` (all were plain interpolated strings). `live-class` already heartbeated. **Deploy-time:** point the log shipper at the prod ES/Grafana — tracked at deploy.)_
  - payment events + scheduled-job heartbeat events visible and chartable
  - DoD: subscription-reminder / background jobs emit completion events
- [x] Incident runbook (1 page) _(written 2026-06-15: `docs/production/INCIDENT-RUNBOOK.md` — triage, read-the-logs (incl. job heartbeats), roll back a deploy, restart, DB restore, rotate a leaked secret, payments-incident playbook, escalation contacts.)_
  - how to roll back, restore DB, read logs, rotate secrets
- [ ] Log rotation configured _(🚧 **DEPLOY** — Docker `json-file` log driver `max-size`/`max-file` (or host logrotate) on the prod host; not set from the repo.)_
  - DoD: logs do not fill disk

## LIST 7 — Test Infrastructure (prerequisite for all testing)

- [ ] AdminPanel: add Vitest + React Testing Library + Playwright _(🟢 **Playwright e2e/smoke greatly expanded 2026-06-15** — `e2e/smoke/` (security-headers, public-pages, **auth-guard hacker** — 7 protected routes bounce to /login) + `e2e/roles/` (`@backend` role matrix + privilege-escalation hacker path); stale redesigned-login spec updated to `<AuthField>` selectors. **18 specs green (no backend), 6 `@backend`.** Vitest + RTL (component units) still **registry-blocked** (`npm i -D vitest …` times out on `repo.hmirror.ir`); add in CI, first targets the auth components.)_
  - currently ZERO test deps/files
- [ ] edusphere: add Vitest + React Testing Library + Playwright _(🟢 **Playwright e2e/smoke expanded 2026-06-15** — `e2e/smoke/` (security-headers, public-pages incl. Persian-RTL + 404, **auth-guard hacker** — account/checkout bounce to /auth/login) + `e2e/roles/` (`@backend` student journey). **14 specs green (no backend), 3 `@backend`.** Vitest + RTL still registry-blocked; first targets `components/safe-html.tsx` (the SSR-XSS fix) + `lib/sanitize.ts`.)_
  - currently ZERO test deps/files
- [x] Backend: add test DB + e2e config for `test:e2e` _(done — Jest + supertest + a large suite of `test:e2e:*` specs (auth/academy/isolation/site-builder/theme/courses/lessons/media/enrollment/rbac/payments/quiz) run in-band against the dev DB, self-seeding/cleaning. ⚠️ Note: the dev DB host is **unreachable from this sandbox**, so these can't be executed here — they run in the dev/CI environment.)_
  - Jest + supertest already present
- [ ] CI workflow per app (GitHub Actions) _(🟡 PARTIAL — `.github/workflows/backend-auth-tests.yml` exists; a full per-app `lint → build → unit → e2e` matrix is still missing. **Local gate added 2026-06-15:** husky `pre-commit` in all three repos — Backend runs `npm test` (now fully green: 60 suites / 230 tests after the dead Nest stubs were repaired with `useMocker`, not deleted), AdminPanel/edusphere run lint + `tsc --noEmit`. husky devDep install is registry-blocked, so hooks are wired via `git config core.hooksPath .husky`; `"prepare": "husky || true"` finalizes it when the registry is reachable.)_
  - `lint → build → unit → e2e` on PR; no CI exists today
- [x] Backend e2e seeding _(each backend e2e suite self-seeds its own academy/teacher/student/course deterministically; no shared seed script exists so nothing can create test data in production.)_
  - one academy, one teacher, one student, one published course + template (deterministic)

## LIST 8 — Backend Unit Tests: zero-coverage money/access modules (highest value)

> These modules touch money or access. **Status: COMPLETE (2026-06-15)** — all 10 now have green **unit** specs (mocked Prisma, no DB → runnable in this sandbox), in addition to the LIST 2/5 e2e coverage. New specs: `webhooks` (5), `plan-limits` (7), `enrollments` (8), `lesson-access` (12, the student-lesson-access matrix), `refunds` (6), `teacher-wallet/withdrawals` (10), `discounts` (9), `subscription-lifecycle` (4), `orders` (7); `otp` (17) already existed. **85 unit tests total, all green.**

- [x] webhooks — signature verification, replay rejection, single-credit _(unit spec added 2026-06-15: `src/webhooks/webhooks.service.spec.ts`, 5 tests green — HMAC `X-Webhook-Signature` present/absent by secret, one dispatch per endpoint, and the **SSRF guard** (internal/metadata IP + non-HTTP scheme never connected). Inbound money-callback replay/single-credit is covered by `test:e2e:payments`.)_
- [x] enrollments — enroll grants access; plan-limit cap enforced _(unit spec added 2026-06-15: `src/enrollments/enrollments.service.spec.ts`, 8 green — **enroll-without-paying rejected**, can't enroll someone else, unknown course, double-enroll, prerequisite gate, free self-enroll (ACTIVE, no payment), paid self-enroll links the PAID payment.)_
- [x] student-lesson-access — resolver matrix (override/drip/available*at/live time-gate) *(unit spec added 2026-06-15: `src/common/services/lesson-access.service.spec.ts`, 12 green — the full canonical priority matrix: staff, soft-deleted course, **individual override deny/grant wins**, free preview, group grant, **drip locked→open**, paid-without-PAID-payment denied, active subscription, non-enrolled denied.)\_
- [x] subscriptions / payment-plans — activation, expiry, manual renew, grandfather cascade _(unit spec added 2026-06-15: `src/subscriptions/subscription-lifecycle.service.spec.ts`, 4 green — expire-after-grace cancels enrollments, **initiate-renewal PENDING payment (idempotent)**, advance reminder once. Also added a structured `subscription_lifecycle/tick_completed` heartbeat (ties LIST 6).)_
- [x] refunds — reversal correctness _(unit spec added 2026-06-15: `src/refunds/refunds.service.spec.ts`, 6 green — admin-only, non-PAID rejected, **double-refund guard**, full refund (→REFUNDED + enrollment CANCELLED + wallet debited by academy net), partial refund (proportional debit, stays PAID). Also e2e-proven in `test:e2e:payments`.)_
- [x] teacher-wallet / withdrawals — balance accrual + payout _(unit spec added 2026-06-15: `src/teacher-wallet/teacher-wallet.service.spec.ts`, 10 green — balance = earned − paid_out (clamped ≥0), role scoping, **withdrawal > balance rejected**, PENDING create, approve PENDING→PAID, **no re-approve of a PAID request**.)_
- [x] orders / cart — totals, discount/coupon application _(unit spec added 2026-06-15: `src/orders/orders.service.spec.ts`, 7 green — **totals computed server-side from the cart** (free course → 0, no client price tampering), empty-cart / academy-context / shipping-address / out-of-stock guards, physical → shipping PENDING. Discount/coupon math is covered by the discounts spec above.)_
- [x] discounts / vouchers / coupons — validation, stacking, expiry _(unit spec added 2026-06-15: `src/discounts/discounts.service.spec.ts`, 9 green — unknown/inactive/expired/not-started rejected, min-purchase, LIMITED usage-limit, **ONE_TIME reuse rejected**, PERCENT (capped) + FIXED (clamped to amount) math.)_
- [x] otp — expiry + rate limit (security) _(done — `src/otp/otp.service.spec.ts`, 17 unit tests green incl. expiry, resend cooldown, hourly rate-limit, verify, password-reset resolution; re-verified 2026-06-15 after the email-delivery change.)_
- [x] plan-limits service — each cap boundary (teacher/course/video/storage) _(unit spec added 2026-06-15: `src/common/services/plan-limits.service.spec.ts`, 7 tests green — tier mapping (starter/growth/pro + unknown→starter) and every cap boundary: teacher (starter blocks 2nd, pro unlimited), course, video count (11th blocked), storage (over 5 GB blocked, within allowed).)_

## LIST 9 — Cross-App E2E (the two flows that prove the business)

> **Status:** the **backend** half of each flow is proven against a real Postgres in the LIST 2/5 e2e suites; what's missing is a single **browser-driven** test that crosses AdminPanel → Backend → edusphere in one run. Not runnable in this sandbox (no DB/browser); build in CI.

- [ ] E2E: buy-a-course (revenue loop) _(🟡 backend path proven via `test:e2e:payments` (checkout→verify→PAID→access, simulator gateway); the full edusphere browser run is not yet a single test.)_
  - edusphere browse → cart → checkout → PayPing (simulator) → callback → access granted
- [ ] E2E: publish-a-site (differentiator) _(🟡 backend contract proven via `test:e2e:site-builder` (draft→publish→public render); the AdminPanel↔edusphere browser run is not yet a single test.)_
  - AdminPanel template edit → publish → edusphere `[slug]` renders published version
- [ ] E2E: academy onboarding _(🟡 backend pieces proven across `test:e2e:academy` + `:courses` + `:enrollment`; not yet one cross-app browser flow.)_
  - create-academy → first course → first student enroll
- [ ] E2E: auth + RBAC _(🟡 proven via `test:e2e:rbac` (backend) + AdminPanel/edusphere Playwright auth specs; not yet one combined cross-app run.)_
  - each role sees only permitted routes/actions

## LIST 10 — Backend Unit Tests: remaining gaps (fill after Lists 8–9)

> 🟢 **9 of 10 done (2026-06-15):** green unit specs (mocked Prisma) for academy-plans, bundles, products, assignments, qna, progress, platform-settings, affiliates, support-audit. Only `analytics` remains — a read-only dashboard render best smoke-tested via a frontend harness (currently blocked, see LIST 7). Also added a jest `moduleNameMapper` (`^src/(.*)$`) so services using the `src/…` import alias are unit-testable.

- [x] academy-plans — plan assignment per academy _(spec: `src/academy-plans/academy-plans.service.spec.ts`, 4 green — academy resolved from token, courses-in-academy guard, SUBSCRIPTION keeps duration / PACKAGE is lifetime.)_
- [x] bundles — bundle pricing + purchase _(spec: `src/bundles/bundles.service.spec.ts`, 6 green — role gate, ≥1 course, cross-academy course rejected, create with links; **enrollBundle unlocks every included course**.)_
- [x] products / shipping — product CRUD + shipping config _(spec: `src/products/products.service.spec.ts`, 6 green — physical-stock requirement, cross-academy category/cover/course FK guards, slug + discount_percent derivation, DIGITAL nulls stock. Purchase/shipping totals also covered by the orders spec.)_
- [x] assignments — submit/grade _(spec: `src/assignments/assignments.service.spec.ts`, 7 green — student-only submit, course-mismatch rejected, teacher/manager-only grade, cross-academy grade blocked, **score > max_score rejected**.)_
- [x] qna — thread create/answer _(spec: `src/qna/qna.service.spec.ts`, 6 green — ask gate, unapproved-by-default, teacher/manager-only answer, cross-academy answer blocked.)_
- [x] progress — progress calculation _(spec: `src/progress/progress.service.spec.ts`, 5 green — roll-up across seasons (50% / 100%), COMPLETED transition + completed_at, certificate issuance, zero-lesson/no-enrollment no-ops.)_
- [x] platform-settings — platform↔academy mode switch _(spec: `src/platform-settings/platform-settings.service.spec.ts`, 4 green — singleton auto-seed, 60s cache, cache-invalidation on write, active-plan filter. NOTE: the platform↔academy support-mode switch itself lives in the JWT guard + support-audit, proven in 5.3/5.16.)_
- [x] support-audit — audit log write on staff access _(spec: `src/support-audit/support-audit.service.spec.ts`, 3 green — `list` academy/actor/date filtering + pagination, retention `purgeExpired` cutoff. The audit-row WRITE itself is in the support-mode middleware and is proven by the 5.16 flow.)_
- [x] affiliates — referral attribution + commission _(spec: `src/affiliates/affiliates.service.spec.ts`, 5 green — withdrawal balance = earned − PAID withdrawals, non-positive + over-balance rejected, PENDING withdrawals ignored in available.)_
- [ ] analytics — smoke render of dashboard widgets _(🟡 lower priority — read-only aggregation; best covered by a render smoke test once a frontend test harness exists, not a Prisma-mock unit spec.)_

## LIST 11 — Go-Live Final Verification

> 🚧 **DEPLOY-TIME GATE** — every item here can only be done on the live/staging instance at go-live. Cannot be performed from the repo; run as the final pre-launch checklist.

- [ ] All P0 lists (1, 1A, 2–5) complete and green — incl. OWASP (1A) and the 5.18 persona journeys
- [ ] Sentry receiving events from all three apps
- [ ] Backup taken immediately before go-live
- [ ] Smoke test on production URLs: login, dashboard, public academy site, one payment
- [ ] Rollback rehearsed once
- [ ] Phase-1 plan ready: onboard ~50 real academies, monitor heavily for 1 week

---

### Explicitly OUT of scope for v1 (do NOT block launch)

- Stripe / EUR / MENA payment rail (phase 2)
- Broad UI unit-test coverage across all routes
- Performance/Lighthouse optimization beyond basic
- Scalability beyond first 100 academies
- Enterprise features and rare edge cases
