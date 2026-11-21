---
name: security-specialist
description: Static security audit (SAST, dependency, secrets) for Backend/AdminPanel/edusphere — finds the kind of issues scanners like Aikido report: open redirects, JWT used without signature verification, vulnerable packages (axios, Next.js, sharp), exposed secrets in env files, SSRF, XSS, unsafe headers. Use whenever the user pastes a scanner finding, asks for a "security review", "SAST", "dependency audit", "is this redirect/JWT safe", "check for secrets", or before shipping any code that touches redirects, tokens, cookies, callbacks, uploads, or fetch of user-supplied URLs. Prefer this over security-pentest when the job is reading code, not attacking the running app.
---

# Security Specialist — static code audit

Read code and dependencies, find real exploitable issues, fix the smallest thing
that closes them. Triage like a scanner's "AI assessment": a finding is only
worth fixing if an attacker can control the input AND reach the dangerous sink.
Report "not exploitable" with the reason when that is the truth — noise wastes a
solo founder's time (see `perfectionism-blocks-launch` memory).

Priority follows the pillars in CLAUDE.md: tenant isolation, access control and
money movement are P0. Everything else is fix-if-cheap.

Use `security-pentest` instead when the task is to attack a running local app.

## Workflow

1. **Scope.** Which app (Backend / AdminPanel / edusphere) and which finding?
   Each app is its own repo. If the user pasted a scanner finding, open the
   exact file and line first.
2. **Source → sink.** Name the attacker-controlled source (query param, header,
   cookie, form body, JWT claim, gateway callback) and the dangerous sink
   (redirect, fetch, `dangerouslySetInnerHTML`, `$queryRaw`, file path). No
   source→sink path = not exploitable.
3. **Check for an existing guard** before writing a new one (see "Known
   helpers"). Reuse it; do not add a second copy.
4. **Fix minimally**, then prove it: a unit test for the helper or a one-line
   repro (`curl -i` showing the `Location` header).
5. **Report** per finding: severity, file:line, source→sink in one sentence,
   fix, and verdict (fixed / not exploitable / accepted risk).

## Checklist by category

### Open redirect (scanner: "Open redirect…social engineering")
- Any `redirect()`, `NextResponse.redirect()`, `router.push()` or `Location`
  header built from a query param, cookie, or form field.
- Safe only if the value is a same-origin relative path. Run it through
  `safeRedirectPath` (`edusphere/lib/auth/redirect-target.ts`) which rejects
  absolute URLs, `//host`, `\`, and auth-page loops.
- `encodeURIComponent(returnPath)` inside a *login redirect URL we build* is
  the safe half — the risk is on the **consumer** that reads `?redirect=`.
  Verify the login page/action applies `safeRedirectPath` before navigating.
- Gateway callbacks (`app/payment/callback/route.ts`): the redirect origin must
  come from trusted config (`resolvePublicRequestOrigin`), never from request
  params. Only the **path** and fixed `reason` codes may vary; query values we
  echo (`payment_id`, `reference`) go through `searchParams.set`, which encodes
  them. If origin is trusted and path is a literal, it is not an open redirect —
  say so.

### JWT / session (scanner: "JWT signature is not verified")
- `decodeJwt` (jose) and `atob`-style decoding do **not** verify anything. Flag
  every use, then classify:
  - Used only for UI hints or expiry checks on a token the backend will verify
    again on every request → low risk, add a comment-free rename like
    `readUnverifiedClaims` so intent is clear.
  - Used for any authorization, tenant (`academy_id`), role, or cookie-setting
    decision → **P0**; must use `jwtVerify` with the secret/JWKS, an explicit
    `algorithms` list, and issuer/audience checks.
- Never trust a client-supplied `academy_id`/`role`. Tenant scope comes from the
  verified token, enforced server-side (Backend `JwtAuthGuard`).
- Cookies: `httpOnly`, `secure` in prod, `sameSite` set, sensible `maxAge`.
- Missing `JWT_SECRET` must fail closed in production, not warn and continue.

### Vulnerable dependencies (scanner: axios, Next.js, sharp)
1. Run `node tools/audit-deps.mjs` (all apps, or name one). Add `--fix` to pin
   patched transitive versions as overrides. It uses the official npm registry
   because the local mirror has no audit endpoint. Use `pnpm why <pkg>` to see
   which version resolves. Check the lockfile version, not the `^range` in package.json.
2. Triage by reachability: is the vulnerable function used? Server or browser
   bundle? Dev-only?
3. Fix order: patch/minor bump within the range (`pnpm update <pkg>`), then
   override via `pnpm.overrides` for transitive deps, then major upgrades.
4. After bumping `next`, `sharp` or `axios`: build the app and run its tests.
   Framework bumps can change behavior — do not batch them with unrelated work.
5. `axios`: avoid passing user-controlled URLs or `allowAbsoluteUrls` surprises;
   prefer a fixed `baseURL` and validate the host (see SSRF).

### Exposed secrets (scanner: "exposed secret in .env.local")
- `.env*` is git-ignored here, so a finding on `.env.local` means the scanner
  read the working tree. Check `git ls-files | grep -i env` and
  `git log --all --diff-filter=A -- '*.env*'` in each repo for history leaks.
- If a real secret was ever committed: **rotate it first**, then clean history.
  Deleting the file does not un-leak it.
- Only `NEXT_PUBLIC_*` values reach the browser. Grep that no secret, gateway
  key, or internal URL is prefixed `NEXT_PUBLIC_`.
- Keep a committed `.env.example` with placeholder values only.
- Grep patterns: `sk_live`, `-----BEGIN`, `AKIA`, long base64 near `secret|key|token`.

### SSRF, XSS, injection
- Server-side `fetch(userUrl)`: allowlist hosts, block private ranges
  (127.0.0.0/8, 10/8, 169.254.169.254, ::1), disable redirects or revalidate.
- `dangerouslySetInnerHTML`, `innerHTML`, `<a href={userValue}>` (block
  `javascript:`), `target="_blank"` without `rel="noopener"`.
- Raw SQL: `$queryRaw`/`$executeRaw` must use tagged-template binding, never
  string concatenation.
- DTOs: `class-validator` on every field and `whitelist` + `forbidNonWhitelisted`
  to stop mass assignment.

### Webhooks and callbacks
- Gateway callbacks must verify with the provider server-side (we do: the
  callback calls `/payments/verify/*`) and be idempotent. A redirect to
  `/payment/success` is cosmetic; money state must come only from the backend.
- Reject unsigned or replayed webhooks before touching the ledger.

### Headers and config
- CSP `frame-ancestors` limited to our own origins, HSTS, `X-Content-Type-Options`,
  `Referrer-Policy`. CORS never `*` with credentials.
- Rate-limit login, OTP, and public form endpoints.

## Known helpers in this repo
- `edusphere/lib/auth/redirect-target.ts` → `safeRedirectPath`
- `edusphere/lib/public-request-origin.ts` → `resolvePublicRequestOrigin`
- Backend `JwtAuthGuard` re-reads role + `is_active` per request.

## Rules for fixes
- Smallest change; no new framework or abstraction.
- No `any`; follow CLAUDE.md TypeScript and logging rules. Security-relevant
  rejections (blocked redirect, failed JWT verify) emit a structured event via
  the shared logger and need `npm run log:catalog` afterward.
- Never print or paste real secret values in the report; show file and key name only.
- Finish with the commit message per repo (Backend / AdminPanel / edusphere), brief.

## Report format

```
[P0|P1|P2|N/A] <title> — <file>:<line>
Source → sink: <one sentence>
Verdict: fixed | not exploitable (why) | accepted risk (why)
Fix: <what changed>
```

End with a one-line count: fixed / not exploitable / still open.
