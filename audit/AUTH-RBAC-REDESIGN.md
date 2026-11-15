# Auth & RBAC Redesign — Backend (NestJS)

**Scope:** Authentication flows, token lifecycle, role hierarchy, permission model, and the SUPPORT-role rollout
**Date:** 2026-05-19
**Format:** flag + brief patch sketch, plus a design proposal at the end
**Companion document:** [MULTI-TENANT-DATA-LEAKS.md](./MULTI-TENANT-DATA-LEAKS.md)

---

## TL;DR

The auth layer has one **CRITICAL** vulnerability that, by itself, gives any registered user full platform-admin takeover. There are also four **HIGH**-severity issues in role management, identity classification, and token revocation that need to be fixed before the SUPPORT role can be rolled out safely.

**The headline:** [auth.service.ts:907-918](Backend/src/auth/auth.service.ts#L907-L918) silently creates an `AdminProfile` for any user calling `POST /auth/admin/login`. The forgot-password endpoint then accepts an OTP for the user's own (already-verified) email/phone and sets the admin password. **Net result: any signup → platform admin in two API calls.** Full exploit chain in CRIT-21 below.

The role hierarchy itself works mechanically (`hasRoleLevel` correctly compares numeric levels), but the permission list is bloated (5 roles × ~30 permissions each), the SUPPORT role spec requires schema-level work that the current trigger-based ADMIN restriction makes awkward, and access tokens are valid for **5 hours** with no revocation list — so role changes don't take effect until the next refresh.

---

## SECTION 1 — Critical Auth Bugs

### CRIT-21 — Any registered user → platform ADMIN via admin-login + forgot-password chain
**Severity:** CRITICAL (CVSS ~9.8 — full privilege escalation, no auth required beyond a normal signup)
**Files:** [auth.service.ts:861-970](Backend/src/auth/auth.service.ts#L861-L970), [auth.service.ts:1199-1292](Backend/src/auth/auth.service.ts#L1199-L1292)

**Exploit chain (2 API calls + 1 OTP):**

1. User signs up normally → has a User row with their real email + phone, and a Profile somewhere (role STUDENT, USER, or whatever).
2. **`POST /auth/admin/login`** with their real `email`, `phone_number`, and any password.
   - [auth.service.ts:885-895](Backend/src/auth/auth.service.ts#L885-L895): User found (their own row).
   - [auth.service.ts:905](Backend/src/auth/auth.service.ts#L905): `user.AdminProfile` is null.
   - [auth.service.ts:907-918](Backend/src/auth/auth.service.ts#L907-L918): **AdminProfile is silently created** for this user with no password set.
   - [auth.service.ts:932-934](Backend/src/auth/auth.service.ts#L932-L934): Password check fails (no password set), 401 returned. The user thinks login failed — but the side effect (AdminProfile creation) persists.
3. **`POST /auth/send-otp-email`** (or `/auth/send-otp-phone`) for their own email — succeeds, since they own the inbox.
4. **`POST /auth/admin/forget-password`** with their email/phone, new password, and the OTP.
   - [auth.service.ts:1242-1246](Backend/src/auth/auth.service.ts#L1242-L1246): `user.AdminProfile` exists (created in step 2).
   - [auth.service.ts:1249-1275](Backend/src/auth/auth.service.ts#L1249-L1275): OTP verifies (user controls the email/phone).
   - [auth.service.ts:1279-1291](Backend/src/auth/auth.service.ts#L1279-L1291): Password set on AdminProfile; admin session issued.
5. User is now a platform admin with full `manage_database`, `manage_financial`, etc. permissions ([constants.ts:48-112](Backend/src/auth/constants.ts#L48-L112)).

**Patch sketch:**
```ts
// auth.service.ts:861 — adminLogin
if (!adminProfile) {
  // DO NOT auto-create. Fail the login.
  this.logger.warn(`Admin login attempted for non-admin user ${user.id}`);
  throw new UnauthorizedException('Invalid email, phone number, or password');
}
```
Then add a separate **admin-bootstrap CLI command** that creates the first AdminProfile. New admins after that are created by an existing admin via `POST /admin/users` with explicit DTO and auth.

**Test to add (must fail then pass after patch):**
```ts
it('should not allow non-admin users to bootstrap an AdminProfile via /auth/admin/login', async () => {
  const user = await createTestUser({ role: 'STUDENT' });
  await request(app).post('/auth/admin/login').send({
    email: user.email, phone_number: user.phone, password: 'nope',
  }).expect(401);
  const post = await prisma.adminProfile.findUnique({ where: { user_id: user.id } });
  expect(post).toBeNull();  // currently: this is a non-null AdminProfile
});
```

---

### HIGH-22 — Role management allows cross-academy role changes
**Severity:** HIGH (CVSS ~7.5 — cross-tenant write)
**File:** [role-management.service.ts:14-138](Backend/src/auth/role-management.service.ts#L14-L138)

`promoteStudentToTeacher(managerProfileId, studentProfileId, academyId)` (and the symmetric `demoteTeacherToStudent`, `getStoreUsers`) accept `academyId` as a parameter and:
- Load the manager profile by `id` only — no check that `managerProfile.academy_id === academyId`.
- Load the student profile with `academy_id: academyId` — so the student is found in whatever academy the caller named.

**Attack:** A MANAGER of Academy A calls the endpoint with `academyId=2` and a student ID from Academy B. The check `canManageRoles(managerProfile.Role.name)` passes (they are a MANAGER), and the student in Academy B is promoted to TEACHER. Cross-academy role write.

**Patch sketch:**
```ts
// role-management.service.ts:20 — promoteStudentToTeacher
const managerProfile = await this.prisma.profile.findUnique({
  where: { id: managerProfileId },
  include: { Role: true },
});
if (!managerProfile || managerProfile.academy_id !== academyId) {
  throw new ForbiddenException('Manager is not authorized for this academy');
}
// ... rest stays
```
Apply identical fix to `demoteTeacherToStudent` and `getStoreUsers`. (Admin override: skip the academy match check when `managerProfile.Role.name === 'ADMIN'` — but per the schema-level "Profile cannot be ADMIN" trigger, that branch shouldn't even fire from this service. The admin path should call an `AdminProfile`-specific service that bypasses scope checks.)

---

### HIGH-23 — AdminProfile detection by structural typing
**Severity:** HIGH (CVSS ~7.0 — silent privilege bug)
**File:** [session.service.ts:48](Backend/src/auth/services/session.service.ts#L48)

```ts
const isAdminProfile = profile && !('Role' in profile) && !('role_id' in profile) && !('academy_id' in profile);
```

Identity classification by *object shape*. Any caller that loads a Profile with `select: { id: true, display_name: true }` will hand `setSession` a profile with no `Role`/`role_id`/`academy_id` keys → it is classified as AdminProfile → the JWT is signed with `roles: [ADMIN], isAdminProfile: true`. A `select` clause anywhere in the codebase becomes a silent privilege bug.

**Patch sketch:**
- Refactor `setSession` to take a discriminated union:
  ```ts
  async setSession(args: { kind: 'admin'; profile: AdminProfile } | { kind: 'staff'; profile: Profile & {Role; Academy} }) { … }
  ```
- Every caller must pass `kind` explicitly. The compiler enforces it.

---

### HIGH-24 — `academyId: 0` conflates "admin" with "Profile.academy_id is null"
**Severity:** HIGH (multi-tenant)
**Files:** [session.service.ts:69](Backend/src/auth/services/session.service.ts#L69), [jwt-auth.guard.ts:101](Backend/src/auth/jwt-auth.guard.ts#L101)

- AdminProfile path: token gets `academyId: 0` (admin sentinel).
- Profile path: token gets `academyId: profile.academy_id ?? 0` — so a Profile with `academy_id: null` also gets `0`.
- JWT guard treats `academyId === 0` as "no academy context": [jwt-auth.guard.ts:101](Backend/src/auth/jwt-auth.guard.ts#L101) skips setting `request.academyId`. Once `request.academyId` is unset, the user can spoof it via the header bypass (see CRIT-1 in the previous report). So a Profile with `academy_id: null` is functionally indistinguishable from an admin from the guard's perspective.

The Profile schema declares `academy_id Int?` so nullability is legal at the column level, even though the application semantics probably want it required for non-admin Profiles.

**Patch sketch:**
- Use `null` for "no academy" (not `0`). Drop the `?? 0` fallback.
- Tighten the schema: `academy_id Int` (non-null) on Profile, since the schema comment says admins use AdminProfile. Migration plan: backfill orphan Profiles, then alter column.
- Distinguish admin vs no-academy-Profile in the JWT guard by checking `isAdminProfile` instead of the magic 0.

---

### HIGH-25 — Access tokens are 5 hours with no revocation list
**Severity:** HIGH
**Files:** [refresh-token.service.ts:19-28](Backend/src/auth/services/refresh-token.service.ts#L19-L28), [constants.ts:5](Backend/src/auth/constants.ts#L5)

- `TOKEN_CONFIG.ACCESS_TOKEN_EXPIRY: '5h'` — five hours.
- The `JWT_EXPIRES_IN` env default in `constants.ts` says `'1h'`, but `RefreshTokenService.generateTokenPair` (lines 87-89) overrides the JwtModule default with the 5h constant when signing. **The codebase has two opinions about access-token lifetime** and `refresh-token.service.ts` wins.
- Access tokens carry `roles` directly. There is no `tokens_invalidated_after` timestamp on Profile/AdminProfile. So if a MANAGER is demoted, their existing access token still grants MANAGER until 5h elapse or they refresh.
- Refresh tokens *are* revocable ([revokeAllTokensForUser](Backend/src/auth/services/refresh-token.service.ts#L286)), which is correct. But that doesn't revoke live access tokens.

**Patch sketch — two changes:**
1. **Shorten access tokens to 15 minutes** (industry default). The frontend already implements refresh-token rotation per the comment at [jwt-parser.middleware.ts:1-16](Backend/src/middleware/jwt-parser.middleware.ts#L1-L16).
2. **Add `tokens_invalidated_after DateTime?`** column on Profile and AdminProfile. Update `JwtAuthGuard.canActivate` to reject tokens where `payload.iat < profile.tokens_invalidated_after`. Update role-change paths to set `tokens_invalidated_after = now()`.

This is cheaper than a Redis blacklist for the scale described in the audit brief.

---

### MED-26 — `selectAcademy` filters by `email`/`phone` on a Profile table that doesn't have those columns
**Severity:** MEDIUM (correctness + auth bypass risk if Prisma silently ignores unknown filters)
**File:** [session.service.ts:152-164](Backend/src/auth/services/session.service.ts#L152-L164)

```ts
const profile = await this.prisma.profile.findFirst({
  where: {
    academy_id,
    ...(decoded.email ? { email: decoded.email } : {}),       // Profile has no `email`
    ...(decoded.phone ? { phone_number: decoded.phone } : {}), // Profile has no `phone_number`
    is_active: true,
  },
  // …
});
```

The Profile model in [schema.prisma:985-1054](Backend/prisma/schema.prisma#L985-L1054) does not declare `email` or `phone_number`. Prisma's typed client would refuse to compile this — meaning either (a) types are out of sync with the schema, (b) `any` is being used somewhere, or (c) Prisma is silently dropping unknown fields at runtime. In case (c), the only effective filter is `academy_id` → **any active profile in that academy matches**, and `findFirst` picks one arbitrarily. Combined with a leaked or forged temp-token, that's a profile-takeover primitive.

**Patch sketch:**
```ts
const profile = await this.prisma.profile.findFirst({
  where: {
    academy_id,
    is_active: true,
    User: {
      ...(decoded.email ? { email: decoded.email } : {}),
      ...(decoded.phone ? { phone_number: decoded.phone } : {}),
    },
  },
  include: { Role: true, Academy: true, User: true },
});
```

---

### MED-27 — Two JWT-lifetime sources of truth
**File:** [constants.ts:5](Backend/src/auth/constants.ts#L5) vs [refresh-token.service.ts:20](Backend/src/auth/services/refresh-token.service.ts#L20)

`constants.ts` says `'1h'`. `TOKEN_CONFIG.ACCESS_TOKEN_EXPIRY` says `'5h'`. Whichever is used depends on which signing path you went through. Consolidate to one constant exported from `refresh-token.service.ts`. Delete the `jwtConstants` in `constants.ts`.

---

### MED-28 — `getCurrentUser` defaults to AdminProfile when `isAdminProfile` is undefined
**File:** [auth.service.ts:1369-1383](Backend/src/auth/auth.service.ts#L1369-L1383)

```ts
if (useAdminProfile === undefined || useAdminProfile === true) {
  // Auto-detect: Try AdminProfile first
  adminProfile = await this.prisma.adminProfile.findUnique({ where: { id: profileId } });
  if (adminProfile) useAdminProfile = true;
  else if (useAdminProfile === undefined) useAdminProfile = false;
}
```

If a user has both an `AdminProfile` (e.g. residue from CRIT-21) **and** a regular `Profile`, `/auth/me` returns admin data. Combine with the JWT guard's per-request `isAdminProfile` flag — if a JWT was issued via the staff path (`isAdminProfile: false`) but the user also happens to have an AdminProfile, `getCurrentUser(profileId)` (called without the flag from anywhere in the codebase) will return admin context.

**Patch sketch:** `getCurrentUser` must require an explicit `kind: 'admin' | 'staff'` parameter. Throw if undefined.

---

### MED-29 — `cleanupOldTokensForUser` uses `>=` for the cap, off-by-one
**File:** [refresh-token.service.ts:477](Backend/src/auth/services/refresh-token.service.ts#L477)

`MAX_REFRESH_TOKENS_PER_USER = 5`. The condition is `activeTokens.length >= 5`, and it revokes `activeTokens.slice(4)` — leaving 4 tokens before adding the new one (which makes 5). Subsequent logins keep cycling at 5. Mostly harmless but inconsistent with the documented cap.

---

## SECTION 2 — Role Hierarchy Redesign (SUPPORT role)

### Current model (from [constants.ts:22-43](Backend/src/auth/constants.ts#L22-L43))

```
ADMIN     4   Platform-wide
MANAGER   3   Academy-wide
TEACHER   2   Academy-scoped content
STUDENT   1   Academy-scoped consumer
USER      0   Guest / browse-only
```

### Proposed model

```
ADMIN     5   Platform-wide; only role that can manage admins
SUPPORT   4   Platform-wide read+write, MINUS finance + MINUS admin user-management
MANAGER   3   Academy-wide
TEACHER   2   Academy-scoped content
STUDENT   1   Academy-scoped consumer
USER      0   Guest
```

**Why a new tier instead of "permission flags":** The current `hasRoleLevel` check is everywhere. Inserting SUPPORT between ADMIN and MANAGER preserves all existing `@Roles(ROLES.MANAGER)` semantics (SUPPORT and ADMIN automatically pass, which matches the spec). Adding a permission flag instead would force a rewrite of every `@Roles` decorator across 33 controllers.

**Permission diff from ADMIN:** SUPPORT loses every permission whose resource starts with `financial` or `admin_users`:

| Permission | ADMIN | SUPPORT |
|---|---|---|
| `manage_financial`, `view_financial_reports`, `manage_*_financial_records`, `manage_financial_formulas`, `modify_financial_records`, `delete_financial_records` | ✅ | ❌ |
| `create_admin_users`, `disconnect_users_from_stores` | ✅ | ❌ |
| `manage_users` (against AdminProfile rows) | ✅ | ❌ — SUPPORT can manage regular Profiles only |
| Everything else (`manage_users` on Profiles, `manage_stores`, `manage_courses`, …) | ✅ | ✅ |

**Implementation:** since SUPPORT is platform-wide like ADMIN, they should sit in **`AdminProfile`** (not Profile) — same multi-tenant invariant. Add a `kind` column:

```prisma
model AdminProfile {
  id          Int           @id @default(autoincrement())
  user_id     Int           @unique
  kind        AdminKind     @default(ADMIN)   // NEW
  // … existing fields
}

enum AdminKind {
  ADMIN
  SUPPORT
}
```

Then in `SessionService.setSession`, the JWT `roles` is `[adminProfile.kind === 'SUPPORT' ? 'SUPPORT' : 'ADMIN']`. The financial controller gets one extra line:

```ts
// financial.controller.ts — class-level
@UseGuards(JwtAuthGuard, RolesGuard)
@Roles(ROLES.ADMIN)   // SUPPORT cannot inherit ADMIN — exact match
@OnlyExactRole()      // new decorator, see below
```

`OnlyExactRole()` is the new `@RolesOnly` decorator referenced in HIGH-8 of the previous report. It overrides `hasRoleLevel` semantics for the marked controller / route.

### Permission simplification (optional but recommended)

The current permission list (~30 entries per role, ~150 total) is mostly action-oriented (`create_courses`, `view_courses`, `update_courses`, …). A resource-based ACL collapses it to ~20 base permissions:

```
<resource>.read           course.read, financial.read, …
<resource>.write          course.write
<resource>.delete         course.delete
<resource>.admin          course.admin (manage/configure/publish flags)
```

That's 4 actions × ~7 core resources = 28 base permissions. Each role gets a sparse map.

Not blocking. Do it after CRIT-21 is patched.

---

## SECTION 3 — Token Lifecycle Redesign

### Current
| | Lifetime | Revocable | Stored |
|---|---|---|---|
| Access token | 5h | No | Cookie + Authorization header |
| Refresh token | 7d | Yes (DB row) | HttpOnly cookie |
| CSRF token | 7d | No | Cookie (HttpOnly: false) |

### Issues
1. 5-hour access token + no revocation = ~5h post-demotion exposure.
2. No `iss`, `aud` claims — token isn't bound to this service. If another service signs JWTs with the same secret, those tokens are accepted here too.
3. No `jti` (token id) on access token — can't blacklist a specific session's access tokens without invalidating all of them.

### Proposed
| | Lifetime | Revocation | Notes |
|---|---|---|---|
| Access token | **15m** | `tokens_invalidated_after` (per profile) | Carries `iss`, `aud`, `jti`, `iat` |
| Refresh token | 7d | DB row (already done) | Already correct |

**`tokens_invalidated_after` column** on both Profile and AdminProfile. The guard rejects access tokens with `payload.iat < profile.tokens_invalidated_after`. Set this timestamp on:
- Role change
- Manual password reset
- Admin force-logout
- Account deactivation

Add an indexed `Profile.tokens_invalidated_after` lookup to the guard's hot path. ~1 query per request; cache for 30s in Redis if it becomes an issue.

---

## SECTION 4 — Recommended Remediation Order

| Order | Item | Effort | Risk if skipped |
|---|---|---|---|
| 1 | **CRIT-21** — disable auto-create of AdminProfile in admin-login; add bootstrap CLI | 0.5 day | Trivial platform takeover |
| 2 | **HIGH-22** — fix cross-academy role promotion in `role-management.service.ts` | 0.5 day | Cross-tenant role manipulation |
| 3 | **HIGH-23** — explicit `kind` parameter in `setSession`; type discrimination | 1 day | Silent admin-classification on selective queries |
| 4 | **HIGH-24** — distinguish admin vs `Profile.academy_id = null`; tighten schema | 1-2 days | Multi-tenant bypass (combines with previous-report CRITs) |
| 5 | **HIGH-25** — shorten access tokens to 15m; add `tokens_invalidated_after` | 1 day | Demoted users retain power for 5h |
| 6 | **MED-26** — fix `selectAcademy` query; relocate filters to `User` relation | 0.5 day | Endpoint either broken or insecure |
| 7 | **MED-27/28/29** — consolidate JWT lifetime constant; require `kind` in `getCurrentUser`; fix off-by-one | 0.5 day | Maintenance hazards |
| 8 | **SUPPORT role rollout** — add `AdminProfile.kind`, `@OnlyExactRole()`, financial guard | 2-3 days | Spec feature |

Sequence #1 first. Everything else can be parallelized in pairs.

---

## SECTION 5 — Test Scenarios

A regression suite is more valuable than another round of code review. Each scenario is a single `it(...)` against a seeded multi-academy fixture.

### CRIT-21 reproducers
```ts
describe('admin-login does not create AdminProfile silently', () => {
  it.each(['STUDENT', 'TEACHER', 'MANAGER'])('blocks privilege escalation for %s', async (role) => {
    const user = await createTestUser({ role });
    await request(app).post('/auth/admin/login').send({
      email: user.email, phone_number: user.phone, password: 'guess',
    }).expect(401);
    expect(await prisma.adminProfile.findUnique({ where: { user_id: user.id } })).toBeNull();
  });
});
```

### HIGH-22 reproducers
```ts
it('manager of academy A cannot promote students in academy B', async () => {
  const { manager } = await seedAcademy('A');
  const { studentB } = await seedAcademy('B');
  await request(app)
    .post('/auth/roles/promote-teacher')
    .set('Authorization', `Bearer ${manager.token}`)
    .send({ studentProfileId: studentB.id, academyId: studentB.academy_id })
    .expect(403);
});
```

### HIGH-25 reproducers
```ts
it('access token issued before role change is rejected', async () => {
  const { token, profile } = await loginAsManager();
  await prisma.profile.update({ where: { id: profile.id }, data: { tokens_invalidated_after: new Date() } });
  await request(app).get('/courses').set('Authorization', `Bearer ${token}`).expect(401);
});
```

### SUPPORT role reproducers
```ts
it('SUPPORT cannot access /financial', async () => {
  const { token } = await loginAsSupport();
  await request(app).get('/financial/platform/revenue').set('Authorization', `Bearer ${token}`).expect(403);
});
it('SUPPORT cannot create or modify ADMIN AdminProfiles', async () => { /* … */ });
it('SUPPORT can do everything else an ADMIN can', async () => { /* parametric over endpoints */ });
```

---

## SECTION 6 — Open Questions for Product / Eng

1. **Does the platform have any existing AdminProfiles in production?** If so, CRIT-21 may already have been exploited. Run:
   ```sql
   SELECT ap.id, u.email, u.phone_number, ap.created_at, ap.last_login
   FROM "AdminProfile" ap
   JOIN "User" u ON u.id = ap.user_id
   ORDER BY ap.created_at;
   ```
   Any row with `last_login IS NULL` and a `created_at` aligned with the user's signup is suspicious — it was likely created by the bug, not by a legitimate admin bootstrap.

2. **Is there a CLI / migration for creating the first ADMIN?** If yes, this audit confirms it's the only legitimate way and CRIT-21 is purely a bug. If no, that needs to be built as part of the CRIT-21 fix.

3. **Should SUPPORT be platform-scoped (sit in AdminProfile) or per-academy?** The spec reads platform-scoped (like a Teachable support agent who serves multiple academies). Confirm before schema changes.

4. **Do legitimate admins ever need an academy-scoped Profile** (e.g. admin masquerading as a teacher in Academy X for support)? If yes, design needs explicit "switch profile" UX that re-issues a JWT and tracks impersonation in an audit log. If no, enforce: `User` has *either* AdminProfile *or* Profiles, never both.

---

## Appendix — Files reviewed for this slice

- [auth.service.ts](Backend/src/auth/auth.service.ts) (1502 lines, key flows only)
- [auth.controller.ts](Backend/src/auth/auth.controller.ts) (login endpoints)
- [jwt.strategy.ts](Backend/src/auth/jwt.strategy.ts)
- [jwt-auth.guard.ts](Backend/src/auth/jwt-auth.guard.ts)
- [roles.guard.ts](Backend/src/auth/roles.guard.ts)
- [user-context.service.ts](Backend/src/auth/user-context.service.ts)
- [role-management.service.ts](Backend/src/auth/role-management.service.ts)
- [constants.ts](Backend/src/auth/constants.ts)
- [services/session.service.ts](Backend/src/auth/services/session.service.ts)
- [services/refresh-token.service.ts](Backend/src/auth/services/refresh-token.service.ts)
- [middleware/jwt-parser.middleware.ts](Backend/src/middleware/jwt-parser.middleware.ts)
- [middleware/store-header.middleware.ts](Backend/src/middleware/store-header.middleware.ts)
- [middleware/domain-resolver.middleware.ts](Backend/src/middleware/domain-resolver.middleware.ts)
- [middleware/StoreRequiredMiddleware.ts](Backend/src/middleware/StoreRequiredMiddleware.ts)

Not yet reviewed (deferred to later slices): `services/registration.service.ts`, `services/token-cleanup.service.ts`, `teacher-request.service.ts`, `services/user-profile.service.ts` (`createAdminProfile` body).
