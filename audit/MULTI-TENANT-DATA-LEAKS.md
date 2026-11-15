# Multi-Tenant Data-Isolation Audit — Backend (NestJS)

**Scope:** Cross-academy data isolation in `/Backend/src/`
**Date:** 2026-05-19
**Severity scale:** CRITICAL → HIGH → MEDIUM → LOW (informal CVSS mapping in parens)
**Format:** flag + brief patch sketch (see header comment per the audit brief)

---

## TL;DR

**The multi-tenant isolation model is broken at the foundation.** Three middlewares ([store-header.middleware.ts:9-58](Backend/src/middleware/store-header.middleware.ts#L9-L58), [domain-resolver.middleware.ts:9-44](Backend/src/middleware/domain-resolver.middleware.ts#L9-L44), [jwt-parser.middleware.ts:21-62](Backend/src/middleware/jwt-parser.middleware.ts#L21-L62)) all write to `req.academyId` **before** the JWT guard runs, and the JWT guard then refuses to overwrite it ([jwt-auth.guard.ts:101](Backend/src/auth/jwt-auth.guard.ts#L101)). Every service that filters by `this.request.academyId` is now driven by **user-controlled input** (header `X-Academy-ID`, query `?academy_id=N`, first path segment, or `Host` header). A comment at [courses.service.ts:108](Backend/src/courses/courses.service.ts#L108) literally says `// From headers/query (might override token)` — the author knew.

Combined with a second class of bug — many services using `prisma.<model>.findUnique({ where: { id } })` and `update({ where: { id } })` with **no academy filter at all** ([lessons.service.ts:266, 375, 416, 428, 469](Backend/src/lessons/lessons.service.ts#L266)) — any authenticated user can read, update, and delete any other academy's content if they know or guess the integer ID.

`ResourceAccessGuard` at [common/guards/resource-access.guard.ts](Backend/src/common/guards/resource-access.guard.ts) is dead code: never imported by any controller, and its `canActivate` returns `true` regardless. It exists to give false confidence.

**You should treat this as a P0 incident-level finding.** Three CRITICAL items need to be fixed before anything else in the Phase-1 roadmap.

---

## SECTION 1 — Foundation Vulnerabilities (break every service)

### CRIT-1 — Academy spoofing via `X-Academy-ID` header
**Severity:** CRITICAL (CVSS ~9.1 — auth required, but trivial; cross-tenant data + writes)
**Files:** [store-header.middleware.ts:10-21](Backend/src/middleware/store-header.middleware.ts#L10-L21), [jwt-auth.guard.ts:97-103](Backend/src/auth/jwt-auth.guard.ts#L97-L103)

**Attack path:**
1. Student in Academy A logs in (JWT has `academyId: 1`).
2. Sends any authenticated request with header `X-Academy-ID: 2`.
3. `StoreHeaderMiddleware` sets `req.academyId = 2` (line 19). In production, only the `req.user` guard exists — but `req.user` isn't populated yet because the JWT guard hasn't run. **The `req.user` check at line 18 is always false at this point** in normal NestJS middleware ordering, which means the header is silently rejected — except it isn't, because `jwt-parser.middleware.ts` runs as a Nest middleware *before* the guard and populates `req.user` from cookies. So if the user authenticates via cookie, `req.user` is set, and the header override succeeds.
4. JWT guard runs: at line 101, condition `!request.academyId` is false (it's 2). Token's academyId is ignored.
5. Service does `this.request.academyId` → 2 → operates on Academy B.

**Patch sketch:**
```ts
// jwt-auth.guard.ts — REPLACE lines 97-103
// Token is the single source of truth for academy context.
// Drop any caller-supplied academyId.
request.academyId = tokenObject.academyId ?? null;
```
Then delete the `req.academyId` writes in `StoreHeaderMiddleware` and `JwtParserMiddleware`. Move the legitimate "header override" use case (admin switching academy) behind an explicit `/auth/switch-profile` endpoint that re-issues a JWT.

---

### CRIT-2 — Academy spoofing via `?academy_id=N` query param
**Severity:** CRITICAL
**File:** [store-header.middleware.ts:29-37](Backend/src/middleware/store-header.middleware.ts#L29-L37)

**Attack path:** Any authenticated user appends `?academy_id=2` to any endpoint. The middleware overrides their academy context.

**Patch sketch:** Delete lines 29-37 entirely. Query params should never set tenant context.

---

### CRIT-3 — Academy spoofing via first path segment
**Severity:** CRITICAL
**File:** [store-header.middleware.ts:39-47](Backend/src/middleware/store-header.middleware.ts#L39-L47)

**Attack path:** Any request whose path begins with a numeric segment becomes that academy. `POST /5/courses` sets `academyId=5`. Worse, since the route doesn't actually live at `/5/courses`, this likely 404s — but for paths that *do* begin with a slug (`/edusphere/...`), `req.academySlug` is set from the URL and then resolved to an academy in the DB (line 49-57). No verification that the caller has any relation to that academy.

**Patch sketch:** Delete lines 39-57. Slug-from-URL resolution belongs in route-specific controllers (e.g. `/public/:slug/courses`), not in global middleware that taints `req.academyId` for *every* request.

---

### CRIT-4 — Duplicate JWT validation paths with drift
**Severity:** HIGH (CVSS ~7.5 — privilege/context inconsistency)
**Files:** [jwt-parser.middleware.ts:21-62](Backend/src/middleware/jwt-parser.middleware.ts#L21-L62), [jwt-auth.guard.ts:65-118](Backend/src/auth/jwt-auth.guard.ts#L65-L118)

Two independent JWT verifiers populate `req.user`:
- `JwtParserMiddleware` (runs as a Nest middleware on every request) — sets `req.user` from the cookie, but **does not set `isAdminProfile`** ([line 34-41](Backend/src/middleware/jwt-parser.middleware.ts#L34-L41)).
- `JwtAuthGuard` (runs per route as a guard) — sets `req.user` with `isAdminProfile`.

If middleware runs and the guard is bypassed for a route (e.g. `@Public()` endpoint), `req.user` is set without `isAdminProfile`. Any service that reads `req.user.role === 'ADMIN'` without also checking `isAdminProfile` (most do) treats an admin-with-no-AdminProfile as an admin. A Profile row with `role_id` pointing to the ADMIN role (which the schema comment says is "enforced by database trigger" — verify the trigger actually exists, see HIGH-7 below) would also be treated as admin.

**Patch sketch:** Pick one — delete `JwtParserMiddleware` entirely and rely solely on `JwtAuthGuard`. Or normalize them to share a single helper that always sets `isAdminProfile`.

---

### CRIT-5 — `ResourceAccessGuard` is dead code masquerading as protection
**Severity:** MEDIUM (informational, but contributes to false confidence)
**File:** [common/guards/resource-access.guard.ts:14-30](Backend/src/common/guards/resource-access.guard.ts#L14-L30)

The guard's `canActivate` always returns `true` with a comment "For now, we'll let the service handle the detailed access control." Grep confirms no controller imports it. Delete it, or implement it properly. Keeping it gives reviewers the false impression that resource-level checks exist.

---

### HIGH-6 — Role from JWT, never revalidated against DB
**Severity:** HIGH
**Files:** [jwt.strategy.ts:16-26](Backend/src/auth/jwt.strategy.ts#L16-L26), all services

The user's `role` is read from the JWT payload (`payload['roles']`) and never re-checked against the current DB state. JWT expiry is `1h` (default per [constants.ts:5](Backend/src/auth/constants.ts#L5)). If a TEACHER is demoted to STUDENT, their existing token still grants TEACHER for up to 1h. There is no token-revocation list and no per-request DB role check.

**Patch sketch:**
- Either drop role from JWT and look it up per-request (cache for 30s in Redis), or
- Add a `tokens_invalidated_after` timestamp on Profile/AdminProfile and reject tokens older than that.

---

### HIGH-7 — Schema relies on "database trigger" comment but trigger not verified
**Severity:** HIGH (data-integrity)
**File:** [schema.prisma:989](Backend/prisma/schema.prisma#L989)

The Profile model comment says `role_id // Cannot be ADMIN role (enforced by database trigger)`. Verify the trigger exists in production: `psql ... -c "\df+ public.* | grep profile_role"`. If absent, the entire AdminProfile/Profile separation can be bypassed by inserting a Profile row with `role_id = <ADMIN role id>`, and that row would pass auth as an admin without an `AdminProfile`.

**Patch sketch:** Replace the trigger with a Prisma-level check or a Postgres CHECK constraint joined to Role:
```sql
ALTER TABLE "Profile" ADD CONSTRAINT profile_no_admin
  CHECK (role_id <> (SELECT id FROM "Role" WHERE name = 'ADMIN'));
```
(Note: subqueries in CHECK are non-standard — a trigger is the only portable answer; just confirm it's deployed.)

---

### HIGH-8 — `hasRoleLevel` lets higher roles access endpoints intended for lower roles
**Severity:** HIGH (business-logic)
**File:** [roles.guard.ts:45](Backend/src/auth/roles.guard.ts#L45), [constants.ts:394-398](Backend/src/auth/constants.ts#L394-L398)

`@Roles(ROLES.STUDENT)` allows ADMIN/MANAGER/TEACHER through. For endpoints that *should* be student-only (e.g. "buy course", "submit teacher request"), a manager can issue purchases or self-requests as if they were a student. This isn't an isolation breach but is a privilege-confusion bug.

**Patch sketch:** Introduce `@RolesOnly(...roles[])` for exact-match cases and convert sensitive endpoints to it. Keep `@Roles(...)` for "this level or higher" semantics. Audit every controller for which semantics is actually intended.

---

## SECTION 2 — Service-Level Findings (cross-tenant queries)

### CRIT-9 — Courses: create() uses `request.academyId` (= user-controlled)
**File:** [courses.service.ts:20-103](Backend/src/courses/courses.service.ts#L20-L103) (line 21, 54)

`create()` reads `academy_id = this.request.academyId` (line 21) and uses it as `Academy.connect.id` (line 54). Combined with CRIT-1/2/3, a teacher of Academy A can issue `POST /courses` with `X-Academy-ID: 2` and create the course inside Academy B. The role check is just `@Roles(ROLES.TEACHER)` ([courses.controller.ts:29](Backend/src/courses/courses.controller.ts#L29)) — no relationship check.

**Patch sketch:**
```ts
// courses.service.ts:21 — replace
const academy_id = await this.assertProfileAcademy(profile_id);  // helper that loads Profile from DB and returns Profile.academy_id, throws if Profile not active
```

---

### CRIT-10 — Courses: filter() acknowledges header override with a comment
**File:** [courses.service.ts:105-180](Backend/src/courses/courses.service.ts#L105-L180) (line 108)

The author wrote `// From headers/query (might override token)` and shipped it. The `where.academy_id = requestStoreId` filter is set from user input. Special-cases ADMIN-without-store to return all platform courses, which means a non-admin who can spoof their role from the JWT (HIGH-6 + token tampering on a leaked secret) could read every academy.

**Patch sketch:** Drop `requestStoreId` entirely. Compute `academy_id` from the token's `academyId` (after fixing CRIT-1) and from `req.user.isAdminProfile`.

---

### CRIT-11 — Lessons: update / delete / publish / unpublish have NO academy check
**File:** [lessons.service.ts:266, 375, 416, 428, 469, 527, 569, 661](Backend/src/lessons/lessons.service.ts#L266)

Every mutator uses `prisma.lesson.findUnique({ where: { id } })` and `prisma.lesson.update({ where: { id } })`. There is no academy filter, no ownership check, no "lesson belongs to a season belongs to a course belongs to my academy" verification.

**Attack:** Teacher in Academy A issues `PATCH /lessons/{any-id-from-Academy-B}` and rewrites/unpublishes/deletes Academy B's lesson content.

**Patch sketch:** Helper + use everywhere:
```ts
private async assertLessonInAcademy(id: number, academyId: number): Promise<void> {
  const lesson = await this.prisma.lesson.findFirst({
    where: { id, Season: { Course: { academy_id: academyId } } },
    select: { id: true },
  });
  if (!lesson) throw new NotFoundException();  // 404, not 403 — don't reveal existence
}
```
Call it at the top of `update`, `remove`, `publish`, `unpublish`, `findOne`. Admin path: skip the check when `isAdminProfile === true`.

---

### CRIT-12 — Lessons: create() doesn't verify season_id belongs to caller's academy
**File:** [lessons.service.ts:121-189](Backend/src/lessons/lessons.service.ts#L121-L189)

`create()` reads `season_id` from the DTO and creates a lesson under it. No check that the season is in the caller's academy. Teacher in Academy A passes `season_id` from Academy B → lesson is created inside Academy B's course.

**Patch sketch:** Before `prisma.lesson.create`, load the season and verify `season.Course.academy_id === academy_id`.

---

### CRIT-13 — Orders: cart can contain items from any academy
**File:** [orders.service.ts:21-185](Backend/src/orders/orders.service.ts#L21-L185)

`createOrder` iterates `cart.CartItem` and trusts that items belong to `academyId`. There is no `item.Course.academy_id === academyId` or `item.Product.academy_id === academyId` check (lines 80-107). The `Order` model itself doesn't have an `academy_id` column, so it can't even be filtered after the fact — orders are tied only to `profile_id`. This means:
- A student logged into Academy A subdomain can buy Academy B's courses if they were able to add them to cart (which has its own missing checks — see CartService).
- Reporting "Academy A revenue" is unreliable because order items can mix academies but the report sums by some other proxy (likely profile.academy_id).

**Patch sketch:**
- Add `academy_id Int` to `Order` (NOT NULL). Set at order creation.
- In `createOrder`, validate every cart item: `if (item.Course.academy_id !== academyId) throw ...`.
- Reject cross-academy cart contents at *add-to-cart* time too.

---

### HIGH-14 — Discounts: protection relies on `request.academyId` (poisoned by CRIT-1/2/3)
**File:** [discounts.service.ts:234-388](Backend/src/discounts/discounts.service.ts#L234-L388)

`getDiscountById` (line 234), `updateDiscount` (line 273), `deleteDiscount` (line 357) all compare `discount.academy_id === currentAcademyId`. This check is correct in shape but reads `currentAcademyId` from `resolveAccessContext()`, which transitively reads `this.request.academyId`. With the header bypass (CRIT-1), a MANAGER from Academy A sends `X-Academy-ID: 2` and now passes the check against Academy B's discount codes.

**Patch sketch:** Once CRIT-1/2/3 are fixed, this is automatically resolved — `currentAcademyId` becomes trustworthy. Add a unit test asserting that overriding the header has no effect.

---

### HIGH-15 — Discount-code application (verify in CartService / OrderService)
**Files:** [discounts.service.ts](Backend/src/discounts/discounts.service.ts), [cart.service.ts](Backend/src/cart/cart.service.ts), [orders.service.ts](Backend/src/orders/orders.service.ts)

I didn't deep-dive cart's discount-application path, but the prerequisites for a leak are present: orders span academies (CRIT-13), and discount codes belong to academies. Verify that applying discount `X` to an order requires `X.academy_id === <all cart items' academy_id>` AND `<= max_uses` AND `>= min_purchase`. The schema has the fields, but per CLAUDE.md spec the validation may be missing.

**Action:** Audit `cart.service.ts` discount-application code as a follow-up slice.

---

### HIGH-16 — UserContextService.switchProfile has no caller authorization
**File:** [user-context.service.ts:110-140](Backend/src/auth/user-context.service.ts#L110-L140)

`switchProfile(profileId)` loads any active profile by id and returns its context. There is no check that `profileId` belongs to the *currently authenticated user*. If this is exposed via an endpoint and called as `POST /auth/switch-profile {profileId: <anyone's>}`, a user takes over another profile's academy context.

**Patch sketch:**
```ts
async switchProfile(currentUserId: number, profileId: number) {
  const profile = await this.prisma.profile.findFirst({
    where: { id: profileId, user_id: currentUserId, is_active: true },
    include: { Academy: true, Role: true },
  });
  if (!profile) throw new ForbiddenException('Cannot switch to that profile');
  // ... then re-issue a JWT carrying the new academyId/role
}
```
And the endpoint must re-issue the JWT — don't just return context.

---

### HIGH-17 — Users service trusts `currentProfile.academy_id` derived from current profile only
**File:** [users.service.ts:175-217, 686-728, 781-812, 897-912](Backend/src/users/users.service.ts#L175)

The `currentAcademyId = currentProfile.academy_id` pattern (which I saw multiple times in the grep output) is mostly correct *if* `currentProfile` is loaded by `this.request.user.profileId`. But the listing endpoints also accept `academy_id` as a query parameter (line 158, 267, 439, 518, 573, 622). For ADMIN, it's used as-is to filter (line 268). For non-admin users, depending on the branch, it may or may not be ignored. Audit each branch for confused-deputy patterns.

**Action:** Read users.service.ts:150-250 carefully and verify non-admin can't supply `academy_id` to escape their own.

---

### HIGH-18 — Public course `findOne` returns any course regardless of academy
**Files:** [courses.controller.ts:50-60](Backend/src/courses/courses.controller.ts#L50-L60), `courses.service.ts findPublicOne` (not yet read)

`@Public() @Get(':id')` returns the course by numeric id. There is no scoping to the requesting subdomain (the `domain-resolver.middleware.ts` sets `req.academyId` from the Host header — fine for filtering — but the controller passes only `id` to the service, and I haven't confirmed the service reads `req.academyId` for public findOne).

**Risk:** Academy A's public-facing site serving Academy B's content if someone guesses an ID. Mostly a SEO/UX problem; data-leak risk only for courses that are published but were not supposed to be cross-academy reachable.

**Action:** Read `findPublicOne` and add `academy_id: req.academyId` to its where-clause.

---

### MED-19 — `accessControl.canViewResource` returns true on ADMIN regardless of `isAdminProfile`
**File:** [common/services/access-control.service.ts:132-147](Backend/src/common/services/access-control.service.ts#L132-L147)

The service infers `isAdmin` purely from `role === ROLES.ADMIN` (line 58). It never consults `isAdminProfile`. If a Profile row has `role_id` pointing to ADMIN (see HIGH-7), this user is admin-equivalent across the entire access-control layer.

**Patch sketch:**
```ts
const isAdmin = role === ROLES.ADMIN && this.request['isAdminProfile'] === true;
```

---

### MED-20 — `domain-resolver` middleware silently swallows DB errors
**File:** [domain-resolver.middleware.ts:40-43](Backend/src/middleware/domain-resolver.middleware.ts#L40-L43)

`console.warn` on error, then `next()`. If the DB is unavailable, requests proceed without `req.academyId` set, which means filters become empty/permissive in some services. Should fail closed for any path that requires tenant context.

---

## SECTION 3 — Highest-Risk Endpoints to Test First

Per the audit brief, here's the prioritized smoke-test list. Each is a one-liner curl reproducer (replace `<TOKEN>` with a STUDENT JWT from Academy 1; replace `2` with another academy id):

```bash
# CRIT-1/9 — create course in someone else's academy
curl -X POST -H "Cookie: jwt=<TOKEN>" -H "X-Academy-ID: 2" \
  -H "Content-Type: application/json" -d '{"title":"hax","description":"...","primary_price":0}' \
  https://api.../courses

# CRIT-11 — read any lesson by id
curl -H "Cookie: jwt=<TOKEN>" https://api.../lessons/<id-from-academy-2>

# CRIT-11 — delete any lesson by id
curl -X DELETE -H "Cookie: jwt=<TOKEN>" https://api.../lessons/<id-from-academy-2>

# CRIT-2 — see other academy's data via query param
curl -H "Cookie: jwt=<TOKEN>" "https://api.../courses?academy_id=2&filter=all"

# HIGH-14 — read other academy's discount codes
curl -H "Cookie: jwt=<MANAGER-TOKEN>" -H "X-Academy-ID: 2" https://api.../discounts/<id>

# HIGH-16 — switch to someone else's profile (if endpoint exists)
curl -X POST -H "Cookie: jwt=<TOKEN>" -d '{"profileId": <victim-profile-id>}' \
  https://api.../auth/switch-profile
```

If any of these return 200, the vulnerability is confirmed exploitable in your current build.

---

## SECTION 4 — Recommended Remediation Order

| Order | Item | Effort | Blast radius if skipped |
|---|---|---|---|
| 1 | **CRIT-1/2/3** — purge header/query/path academy spoofing | 1 day | Fixes most CRITs *transitively* |
| 2 | **CRIT-4** — collapse the two JWT validators into one | 0.5 day | Closes admin-context drift |
| 3 | **CRIT-11/12** — lessons: helper `assertLessonInAcademy`, use in every mutator | 1 day | Stops trivial cross-tenant writes |
| 4 | **CRIT-13** — orders: add `academy_id` column, validate cart items same-academy | 1-2 days | Revenue-reporting integrity |
| 5 | **CRIT-9/10** — courses: same helper pattern, derive `academy_id` from token + DB | 0.5 day | Closes course-create injection |
| 6 | **HIGH-6** — JWT revocation: `tokens_invalidated_after` on profile | 1 day | Demoted users can't act for ≤1h |
| 7 | **HIGH-7** — verify the Profile-role-ADMIN trigger is actually deployed | 0.5 day | Schema invariant integrity |
| 8 | Audit every other service the same way (users, payments, cart, enrollments, products, profiles, articles, qna, files, images, audios, videos, theme, ui-template, shipping, transactions) | 3-4 days | Long tail of HIGH-severity leaks |

Recommended approach for #8: write the audit as **integration tests** rather than reading code. One parameterized test per `(role × academy A × academy B × endpoint)` cell with assertions on status and response body. A green suite is a stronger guarantee than a code-review report.

---

## Appendix A — Services that read `this.request.academyId` (likely impacted by CRIT-1/2/3)

From `grep -rn "this\.request\.academyId" Backend/src --include="*.service.ts"`:

courses, orders, qna, financial, profiles, articles, payments, Files, Audio, lessons, ui-template, shipping, transactions, products, common/services/access-control, images.

Every one of these is presumed vulnerable to academy spoofing until proven otherwise by a regression test.

---

## Appendix B — Out of scope for this slice

- **AdminPanel frontend** — frontend guards are advisory only; backend is the authoritative line. Recommend a frontend audit as a separate slice once the backend is hardened.
- **Financial revenue integrity** — `financial.service.ts` is 2800 lines and deserves its own slice. The role gates (`checkAdminAccess`, `checkManagerOrAdminAccess`) at lines 61-93 look correct in shape, but the queries themselves still consume `this.request.academyId` (line 100), so they inherit CRIT-1/2/3.
- **N+1 / performance** — explicitly deferred per the prompt's MEDIUM-priority classification.
- **Race conditions** — not analyzed; recommend a transaction-boundary audit as a separate slice.
