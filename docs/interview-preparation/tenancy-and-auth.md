# Tenancy and authentication

These are the strongest Backend-first stories. Commit IDs belong to Backend unless another repository is named.

## 1. Multi-tenant isolation beyond a WHERE clause

**Problem.** Many academies share one application and database. A manager can belong to multiple academies, platform support can legitimately cross academies, and public sites can use platform subdomains or customer domains. A single missing academy filter can expose a different customer's data.

**Way of thinking: tenant selection is a trust decision that must survive every layer, including the database connection.**

The implementation evolved in layers:

1. Resolve the host to an active academy domain. Keep a person (`User`), academy membership (`Profile`) and platform staff (`AdminProfile`) as separate concepts.
2. Verify authentication, then establish the permitted academy context. An ordinary member cannot turn a caller-supplied `X-Academy-ID` into platform-level authority.
3. Carry the context through request-local CLS. CLS stores context for the current asynchronous request rather than in a process-wide variable.
4. Apply PostgreSQL row-level security (RLS). SQL policies decide which rows the runtime role can read/write; application filters remain useful but are no longer the only boundary.
5. The Prisma extension sets `app.academy_id` and `app.rls_mode` transaction-locally, using `set_config(..., true)`, on the same connection as the protected query. It handles model operations, raw methods, interactive transactions and batch transactions.
6. Declare platform work explicitly for jobs, bootstrap/auth paths and privileged endpoints. Missing context can throw when strict mode is configured. Add academy IDs to learning-record children and a CI check for tables missing policies.

**The subtle failure.** Database pools reuse connections. A session-wide tenant setting could survive checkout and be seen by the next request. Setting the context on one connection and querying on another is also incorrect. Transaction-local settings couple context and query and reset at transaction end. Lazy Prisma operations must actually execute inside the async scope, not merely be constructed there.

**Trade-off.** A shared schema is operationally simple for the product's scale. RLS adds query wrapping, role management, migration work and exceptional platform contexts. Separate databases provide a different isolation boundary but add provisioning, migration and reporting costs. A global platform mode is privileged and still requires narrow server authorization.

**Evidence.** `369c3bcb` (isolation tests and public draft leak); `b7d9b4b9` (cart/middleware/ID scope); `68d624b0`, `ae39fda2`, `f4cbef0e`, `2a454da4`, `a0fd0bad` (RLS rollout); `129d6526` (wrong storefront token); `2936d983` (guest-read scope).

Read [RLS extension](../../Backend/src/prisma/prisma-rls.extension.ts), [tenant context](../../Backend/src/common/tenant/tenant-context.ts), [domain resolver](../../Backend/src/middleware/domain-resolver.middleware.ts), [runtime role setup](../../Backend/scripts/rls-create-app-role.sql), and [SQL policies](../../Backend/prisma/migrations/20260920090000_enable_rls_tenant_policies/migration.sql). Existing coverage includes [HTTP isolation](../../Backend/test/multi-tenant-isolation.e2e-spec.ts), [RLS injection](../../Backend/test/rls-injection.e2e-spec.ts), and [database policies](../../Backend/test/rls-db-policies.e2e-spec.ts).

**Interview answer.** “We began with middleware and academy filters, then added RLS because an engineer could forget a filter. The difficult part was getting request identity onto the exact pooled connection executing the query. We used request-local context and transaction-local PostgreSQL settings, with explicit platform scopes for exceptional work. That made tenant isolation a database-enforced boundary as well as an application convention.”

**Follow-ups.** Why does a superuser/table-owner connection matter? How do raw queries get scoped? How do you test tenant A trying tenant B's IDs? How are jobs scoped without a request? What prevents misuse of platform context? Mention policy exceptions: some nullable platform rows are intentionally readable; do not claim every table follows an identical rule.

## 2. Cookies, custom domains and middleware order

**Problem.** Login could succeed at the API but the next page could still behave as a guest. Requests pass through a browser, a Next.js proxy, NestJS middleware, guards and server rendering. Hostnames, cookie rules, old JWTs and internal versus public URLs all affect the result.

**Way of thinking: trace the credential's complete round trip, and identify the first request where expected identity disappears or becomes the wrong academy.**

Keep these distinctions clear:

- Cookie `Domain` controls matching hosts; `Path` controls matching paths; `Secure` restricts HTTPS delivery; `HttpOnly` prevents JavaScript from reading the cookie; `SameSite` controls cross-site sending. These solve different problems.
- An academy subdomain and the platform API can be different origins yet belong to the same site under HTTPS. An unrelated customer domain is a different site. `SameSite=None` cannot make one domain set cookies for an unrelated domain.
- CORS controls cross-origin browser access. It does not replace authentication, tenant authorization or CSRF protection.
- A Next.js rewrite selects an internal route without changing the address shown to the user. It must preserve platform routes, static assets and reserved prefixes such as `/preview`.

Historical fixes included `SameSite=None` for custom-domain auth, preserving academy subdomain cookies, proxy refresh, API-prefix normalization and stale-token handling. **The current backend constant is `SameSite=Lax`.** Describe this as an evolution, not a universal claim that direct cross-site cookie auth currently works on every browser.

The current storefront session step verifies the JWT and compares its academy with the visited academy. A valid token from another academy is treated as a guest for that request. After refresh, it copies the new JWT into the forwarded request cookie header so server components see it immediately, and copies authoritative `Set-Cookie` headers onto the response so the browser retains the refreshed session. It distinguishes an invalid refresh credential from a temporary network/server failure.

Another subtle bug was a leftover JWT stamping an old academy onto public login/OTP requests. Pre-session auth now avoids enriching those paths with old session context. IDs also migrated from numbers to cuid strings; numeric parsing silently broke identity and routing assumptions.

For authenticated writes, the CSRF middleware compares a request token to a cookie token. Fresh tabs can bootstrap a token and retry after `CSRF_REQUIRED`. Route normalization handles `/v1`, `/api`, and language prefixes, so exemptions are not matched against obsolete URLs. Bearer requests have a separate path because browsers do not automatically attach an Authorization header like a cookie.

Dynamic origin approval accepts configured platform origins or active academy custom domains, with bounded positive/negative caching and failure rejection. Do not equate origin approval with academy access.

**Evidence.** `28cfbbbe` (historical None); `6990dcad` (CSRF bootstrap); `071a0228` (academy origins); `f4441647` (Lax). edusphere: `9e927f6a` (cookies), `03ffbc0d` (proxy refresh), `a7add3c4` (transient refresh failure), `160bb9d6` (dead JWT cookie). AdminPanel: `213ba8e2` (CSRF retry), `1172414c` (logout redirect).

Read [backend guard](../../Backend/src/auth/jwt-auth.guard.ts), [cookie constants](../../Backend/src/auth/constants.ts), [CSRF middleware](../../Backend/src/middleware/csrf.middleware.ts), [origin approval](../../Backend/src/common/security/tenant-origin.service.ts), [storefront session resolution](../../edusphere/lib/proxy/steps/resolve-session.ts), and [proxy pipeline](../../edusphere/proxy.ts).

**Interview answer.** “I learned to debug login as a sequence of HTTP requests. A successful response did not guarantee the browser stored the cookie, the next request sent it, or SSR received the refreshed token. We fixed those boundaries and separated invalid credentials from temporary refresh failures. We also stopped old tokens from choosing an academy during a new login.”

**Follow-ups.** Why can SSR render guest content even after refresh? Why does a frontend redirect not enforce access? How would you inspect `Set-Cookie`, request cookies, forwarded headers and redirect chains? Which proxy headers are trusted, and where must the edge replace caller-supplied values? Current browser/deployment behavior needs an end-to-end check before making blanket compatibility claims.

## 3. Live authorization, custom roles and session revocation

**Problem.** A JWT can remain valid after a manager demotes or disables its owner. Custom roles can have names absent from hardcoded role lists. An academy role with a high rank must never become platform staff.

**Way of thinking: identity can come from a token, but current authority must come from the server's live state.**

`JwtAuthGuard` reloads the actor's current role and user/profile active state. For tokens carrying `sid`, it checks the corresponding session row. The permission catalog defines the grid; role hierarchy controls rank relationships, while resource ownership/course assignment restricts which records a teacher may act on. Rank, feature permission and object scope answer different questions.

Custom role names are normalized to a role kind for domain behavior, while the actual role name remains available for permission checks. Exact platform staff identity is handled separately, avoiding the error of allowing an academy-defined “manager-like” role to target any academy via a header. Role edits also require rank ceilings and limits on permissions the caller can grant.

**Trade-off.** Live DB checks add latency and dependence on the database; they provide revocation without waiting for token expiry. Caching authority requires an explicit staleness/invalidation policy. The current refresh service uses 5-hour access JWTs, so do not explain this as security achieved purely through short expiry. Legacy tokens without `sid` do not follow the same session check.

**Evidence.** `e39ee9e7` and `efff2258` (live actor checks); `f546f35c` (JWT bound to session); `fb624cb7` (custom-role escalation); `7f430f40`, `81e0089f`, `b760d001` (shared permission/rank rules); `e404d038` (feedback and teacher payment scope).

Read [JWT guard](../../Backend/src/auth/jwt-auth.guard.ts) and [permission catalog](../../Backend/src/roles/permission-catalog.ts). Existing tests: [role grid](../../Backend/test/rbac-permission-grid.e2e-spec.ts), [demote-teacher journey](../../Backend/test/journeys/rbac-demote-teacher.journey.e2e-spec.ts), [guard tests](../../Backend/src/auth/jwt-auth.guard.spec.ts).

**Interview answer.** “A signed JWT proves it was issued by us; it does not prove its permissions are still current. We reload live role and account state, check the session for session-bound tokens, then enforce feature permission and record scope. This lets a demotion take effect on the next authenticated request.”

**Follow-ups.** How does RBAC differ from ownership checks? What happens when a custom role's permissions change? Why are hidden buttons and Next.js route guards insufficient? How would an authority cache affect the revocation guarantee?

## 4. Refresh-token rotation and concurrent tabs

**Problem.** Long-lived credentials need revocation and reuse detection, but two legitimate tabs can refresh simultaneously with the same old credential.

**Way of thinking: distinguish suspicious replay from expected request concurrency using an explicit state transition.**

Refresh credentials are random opaque tokens whose hashes are stored in the database. Rotation keeps a stable session ID, replaces the current hash with a new hash, records the previous hash and rotation time, and uses a conditional update to choose one rotation winner. The previous token is accepted within a 30-second grace window for concurrent requests; reuse outside that window triggers session revocation. A losing request does not emit a second replacement refresh cookie. Access tokens preserve `User.id`, membership identity and session ID through refresh.

**Trade-off.** Grace reduces false-positive logouts but deliberately creates a bounded replay tolerance. The scheme tracks the current and previous token, not an unlimited historical token family. Database hashes limit exposure of raw refresh credentials; they do not prevent active browser credential theft.

**Evidence.** `7bafe7bb` (refresh rotation, hashed refresh/OTP values); `6db7d90e` (split refresh flow); `489a865d` (preserve User identity). Read [refresh service](../../Backend/src/auth/services/refresh-token.service.ts) and [tests](../../Backend/src/auth/services/refresh-token.service.spec.ts).

**Interview answer.** “We rotated refresh tokens with a conditional database update so concurrent tabs could not both replace the session credential. We kept a short grace window for the previous token to avoid treating normal browser races as theft. Outside the window, reuse revokes sessions.”

**Follow-ups.** What if two responses arrive out of order? Why store hashes? What if a session is revoked while its access JWT remains valid? What exact reuse history is retained? Explain the implemented current/previous model without claiming a full token-family protocol.
