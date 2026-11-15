# Users & Profiles Subsystem Audit — Backend (NestJS)

**Scope:** `users/*`, `profiles/*`, `auth/services/registration.service.ts`, `auth/services/user-profile.service.ts`, `auth/teacher-request.service.ts`, password-reset / change-password flows
**Date:** 2026-05-19
**Companion docs:** [MULTI-TENANT-DATA-LEAKS.md](./MULTI-TENANT-DATA-LEAKS.md), [AUTH-RBAC-REDESIGN.md](./AUTH-RBAC-REDESIGN.md)
**Format:** Finding ID `USR-N` + severity + file:line + brief patch sketch
**Note:** Foundational CRITs (CRIT-1/2/3 header spoof, CRIT-21 admin auto-create, HIGH-22 cross-academy roles, HIGH-23 structural-typing, HIGH-7 ADMIN trigger) are **assumed** and not re-flagged.

---

## TL;DR

The user/profile surface adds **three new CRITICALs and four HIGHs** on top of the foundational set:

1. **USR-1 (CRIT):** `/users/students`, `/users/teachers`, `/users/managers` have **no `@Roles` decorator** — any authenticated user (STUDENT, USER) gets a paginated dump of **every staff/student profile across every academy** with email, phone, and last_login. The service path (`findAllByRoleUnfiltered`) explicitly skips all scope checks.
2. **USR-2 (CRIT):** `/users?group_by_role=true` → `findAllGroupedByRole` accepts `academy_id` as a query param and applies it **without checking the caller's role**. A MANAGER of Academy A sees every Profile in Academy B grouped by role.
3. **USR-3 (CRIT):** Public registration (`/auth/register`) reads `role` and `academy_id` from the request DTO **with no authorization**. A guest can self-register as `MANAGER` (auto-creates an academy) or, when an existing student profile exists in the target academy, escalate via the teacher-request shortcut at [registration.service.ts:719-758](Backend/src/auth/services/registration.service.ts#L719-L758).
4. **USR-4 (HIGH):** `/auth/change-password` accepts `profile_id` from the request body with **no check that the caller owns that profile**. Authorization is "knows current password," not "is the session owner."
5. **USR-5 (HIGH):** `/profiles/change-role/:id` (MANAGER) writes `role_id` against `where: { id, academy_id: this.request.academyId }`. Combined with CRIT-1/2/3, a MANAGER of Academy A spoofs `X-Academy-ID: B` and sets any role (including ADMIN, blocked only by HIGH-7's hypothetical trigger) on any profile in Academy B.
6. **USR-6 (HIGH):** Password-reset OTP is **never re-marked or invalidated** after a successful reset. A consumed OTP (already `is_used: true`) keeps satisfying `forgetPassword` until it expires.
7. **USR-7 (HIGH):** `forgetPassword` lets a caller resolve a profile by OTP and then **switch to a different profile of the same User** via `(role, academy_id)` overrides at [auth.service.ts:1158-1170](Backend/src/auth/auth.service.ts#L1158-L1170), without a fresh OTP for that profile.

Detail follows.

---

## SECTION 1 — Cross-tenant listing leaks

### USR-1 — Unguarded listings expose all academies' users to any authenticated caller
**Severity:** CRITICAL (CVSS ~8.6 — auth-only, full PII dump)
**Files:** [users.controller.ts:110-180, 220-254](Backend/src/users/users.controller.ts#L110-L180), [users.service.ts:571-669](Backend/src/users/users.service.ts#L571-L669)

The controller has `@UseGuards(JwtAuthGuard, RolesGuard)` at class level but **no `@Roles(...)` decorator** on `findStudents`, `findTeachers`, `findManagers`, `findAll`, `findOne`, `findOneDetails`, `update`, `remove`. `RolesGuard.canActivate` returns `true` when no `ROLES_KEY` metadata is present ([roles.guard.ts:30-33](Backend/src/auth/roles.guard.ts#L30-L33)). Every authenticated user (including STUDENT/USER) can call these.

The endpoints call `findByRole(role, query, /* skipRoleBasedFiltering */ true)` which routes to `findAllByRoleUnfiltered`. That method does **no role check** ([users.service.ts:577-583](Backend/src/users/users.service.ts#L577-L583)) and applies `academy_id` only if the caller provides one ([line 621-624](Backend/src/users/users.service.ts#L621-L624)). Net effect: any logged-in user gets every staff and student profile across every academy with `User.email`, `User.phone_number`, `last_login`, `email_confirmed`.

**Patch sketch:**
```ts
// users.controller.ts — add to every list endpoint
@Get('students') @Roles(ROLES.MANAGER) ...
@Get('teachers') @Roles(ROLES.MANAGER) ...
@Get('managers') @Roles(ROLES.ADMIN)   ...
// users.service.ts — delete findAllByRoleUnfiltered entirely; route every caller
// through findAll() so role-based scoping is mandatory.
```

---

### USR-2 — `findAllGroupedByRole` honors caller-supplied `academy_id` with no role check
**Severity:** CRITICAL
**Files:** [users.controller.ts:54-90](Backend/src/users/users.controller.ts#L54-L90), [users.service.ts:437-564](Backend/src/users/users.service.ts#L437-L564) (key: line 518-520)

```ts
// users.service.ts:518-520
if (academy_id) {
  whereConditions.academy_id = academy_id;  // applied unconditionally
}
```

Compare with the non-grouped branch ([line 267-269](Backend/src/users/users.service.ts#L267-L269)) which gates this on `currentRole === ADMIN`. The grouped path forgot the gate. MANAGER, TEACHER, or even STUDENT can call `GET /users?group_by_role=true&academy_id=<other>` and read every Profile in that academy, including emails/phones via `mapProfileToUserCard`.

**Patch sketch:**
```ts
// users.service.ts:517-520 — replace
if (academy_id && currentRole === UserRole.ADMIN) {
  whereConditions.academy_id = academy_id;
} else if (currentRole !== UserRole.ADMIN) {
  whereConditions.academy_id = currentAcademyId;  // pin to caller's academy
}
```

---

### USR-3 — `findAll` non-admin path: own-academy pin works only because `academy_id` is silently ignored
**Severity:** MEDIUM (defense-in-depth; CRIT-1/2/3 make `request.academyId` already untrustworthy elsewhere)
**File:** [users.service.ts:205-269](Backend/src/users/users.service.ts#L205-L269)

For MANAGER/TEACHER the academy pin uses `currentProfile.academy_id` (DB-loaded from `profileId` in the token), which is correct in isolation. The query-string `academy_id` is honored only for ADMIN. **But** the schema permits a Profile with `academy_id: null` (HIGH-24 from the auth report) — such a profile's `currentAcademyId` would be `null`, which Prisma treats as a no-op filter, returning everything in `findAll`. Pair with HIGH-24 to read all academies.

**Patch sketch:** Reject `currentAcademyId == null` for non-admin role branches with a 403.

---

### USR-4 — `profiles.service.findAll` and `findOne` rely on `request.academyId` (poisoned by CRIT-1/2/3)
**Severity:** HIGH (inherited)
**Files:** [profiles.service.ts:133-160, 162-197](Backend/src/profiles/profiles.service.ts#L133-L197)

```ts
const academy_id = this.request.academyId;  // header/query/path-tainted
this.prisma.profile.findMany({ where: { academy_id }, ... });
```

Controller is `@Roles(ROLES.MANAGER)` for `findAll`. Manager of Academy A sends `X-Academy-ID: 2` → lists every Profile in Academy B. Already covered structurally by CRIT-1/2/3 but listed here for completeness — the fix is the foundational one (remove header/query/path overrides), not a local change.

---

## SECTION 2 — Cross-tenant CRUD

### USR-5 — `profiles.service.changeRole` uses tainted `request.academyId` and writes `role_id`
**Severity:** HIGH (cross-tenant write + role escalation surface)
**File:** [profiles.service.ts:243-281](Backend/src/profiles/profiles.service.ts#L243-L281)

```ts
const academy_id = this.request.academyId;  // tainted
await this.prisma.profile.update({
  where: { id, academy_id },
  data: { role_id: roleRecord.id },
});
```

Controller `PATCH /profiles/change-role/:id` is `@Roles(ROLES.MANAGER)`. Combined with CRIT-1, a manager spoofs the header and rewrites any profile's `role_id` in any academy — including to ADMIN (only the database trigger from HIGH-7 prevents the elevation reaching auth; verify the trigger exists). `ChangeRoleDto.role` is an enum but **includes ADMIN** ([change-role.dto.ts:13](Backend/src/profiles/dto/change-role.dto.ts#L13)).

**Patch sketch:**
- Move this endpoint to the users-service `changeUserRole` flow (which uses DB-derived `currentAcademyId`).
- Drop ADMIN from `Roles` enum exposed to the DTO, or `@IsIn([MANAGER,TEACHER,STUDENT,USER])` explicitly.
- Delete this controller method.

---

### USR-6 — `profiles.service.update` writes under tainted `academy_id` (defense-in-depth only)
**Severity:** LOW (caller can only mutate their own `profileId`)
**File:** [profiles.service.ts:199-241](Backend/src/profiles/profiles.service.ts#L199-L241)

Has a `id !== currentProfileId → 403` guard at line 204, so only self-update is allowed. But the Prisma `update` still uses `where: { id, academy_id: this.request.academyId }` — if a caller spoofs `X-Academy-ID` to a different number, the row is not found and the update silently fails (no error surface). Functional bug more than security.

---

### USR-7 — `users.service.update`: pre-check covers cross-tenant, but `Profile.update` is unscoped
**Severity:** LOW (mitigated by pre-check, but fragile)
**File:** [users.service.ts:858-862](Backend/src/users/users.service.ts#L858-L862)

```ts
const updatedProfile = await this.prisma.profile.update({
  where: { id },                       // no academy filter
  data: updateUserDto,
  ...
});
```

The earlier `findFirst` with scoped `whereConditions` ([line 829-836](Backend/src/users/users.service.ts#L829-L836)) prevents the obvious bypass. But the pattern is the same shape as CRIT-11 in the lessons report. If a refactor ever removes the pre-check, this becomes a direct cross-academy write. Tighten now: `prisma.profile.update({ where: { id, academy_id: scopedAcademyId } })` and let Prisma throw `P2025` on miss.

---

### USR-8 — `users.service.remove`: same unscoped `update` shape
**Severity:** LOW (mitigated by pre-check)
**File:** [users.service.ts:946-952](Backend/src/users/users.service.ts#L946-L952)

Soft-delete via `update({ where: { id }, ... })` after a scoped pre-check. Same fragility as USR-7.

---

## SECTION 3 — Password-reset / change-password flows

### USR-9 — `forgetPassword` allows mid-flow profile switch
**Severity:** HIGH
**File:** [auth.service.ts:1131-1179](Backend/src/auth/auth.service.ts#L1131-L1179)

1. OTP resolves a `profileId` via `resolvePasswordResetAfterOtpVerification(identifier, otp)`.
2. If the caller supplies a different `role` or `academy_id` in the DTO, the code **looks up a different profile of the same user** ([line 1158-1170](Backend/src/auth/auth.service.ts#L1158-L1170)) and sets the password on that one.

The intended use is "I'm Bob the STUDENT but also Bob the TEACHER in Academy X — reset the TEACHER password using my own OTP." Two issues:
- A user with a STUDENT profile in Academy A and a TEACHER profile in Academy B can reset the Academy-B TEACHER password by OTP-verifying the Academy-A STUDENT profile's identifier. As long as the User row is shared, there's no per-profile OTP binding. The OTP row's `profile_id` (if set) is silently ignored once the caller passes a `role`/`academy_id` override.
- If the user ever loses control of an Academy-A inbox but still controls an Academy-B Profile, the leaked Academy-A inbox is enough to reset the Academy-B password.

**Patch sketch:**
```ts
// auth.service.ts:1158 — require OTP profile_id to match
if (role && profile.Role?.name !== role) {
  throw new BadRequestException('OTP does not match requested role');
}
if (academy_id !== undefined && profile.academy_id !== academy_id) {
  throw new BadRequestException('OTP does not match requested academy');
}
// no fallback findFirst — the OTP itself binds the profile.
```

---

### USR-10 — OTP not re-invalidated after password reset (replay-until-expiry)
**Severity:** HIGH
**Files:** [auth.service.ts:1185-1188](Backend/src/auth/auth.service.ts#L1185-L1188), [otp.service.ts:680-714](Backend/src/otp/otp.service.ts#L680-L714)

`resolvePasswordResetAfterOtpVerification` matches OTPs with `is_used: true` ([otp.service.ts:611](Backend/src/otp/otp.service.ts#L611), `expectConsumed: true`) — the OTP is already consumed by the prior `verifyOtp` call, but the row stays in the DB with `is_used: true` until `expires_at`. After `forgetPassword` succeeds, the row is **not deleted, not stamped with a "used-for-reset" flag, not pushed past `expires_at`** ([line 1185-1188](Backend/src/auth/auth.service.ts#L1185-L1188)). The same OTP code keeps resolving for the entire OTP lifetime (typically 10-30 minutes).

If an attacker intercepts the OTP once (e.g., SMS forwarding, shoulder-surf), they can reset the password again any number of times within the window. Worse, combined with USR-9, they can reset multiple profiles of the same user using one OTP.

**Patch sketch:**
```ts
// auth.service.ts:1187 — wrap in transaction, invalidate OTP row
await this.prisma.$transaction([
  this.prisma.profile.update({ where: { id: profile.id }, data: { password: hashedPassword } }),
  this.prisma.otp.updateMany({
    where: { id: otpRecordId },
    data: { expires_at: new Date(0) },  // or delete
  }),
]);
```
Return `otpRecordId` from `resolvePasswordResetAfterOtpVerification`.

---

### USR-11 — `changeProfilePassword` accepts `profile_id` from body with no session-owner check
**Severity:** HIGH (defense-in-depth — current password still required, but the binding is wrong)
**Files:** [auth.controller.ts:279-307](Backend/src/auth/auth.controller.ts#L279-L307), [auth.service.ts:984-1043](Backend/src/auth/auth.service.ts#L984-L1043), [change-password.dto.ts:25-28](Backend/src/auth/dto/change-password.dto.ts#L25-L28)

Endpoint is not on `JwtAuthGuard` (the controller relies on `JwtParserMiddleware` to set `userId`; check is `if (!userId) 401`). The DTO carries `profile_id`. Service loads `prisma.profile.findUnique({ where: { id: profile_id } })` — no check that `profile.user_id === authenticated userId`.

Auth is enforced by `verifyPassword(current_password, profile.password, ...)`. Functionally this means: anyone who knows another user's *current* profile password can rotate it (and the legitimate owner cannot, having lost access). That's a real concern in password-stuffing or shared-credential scenarios, and it doesn't match the principle of "session owner can change own password."

**Patch sketch:**
```ts
// auth.service.ts:1001 — bind to the session
const profile = await this.prisma.profile.findFirst({
  where: { id: profile_id, user_id: authenticatedUserId },
});
if (!profile) throw new ForbiddenException('Profile does not belong to current user');
```
Drop `profile_id` from the DTO if the active session has a single profile in scope; require it (with the binding) only if multi-profile rotation is a real feature.

---

### USR-12 — No password side-effects on Profile creation; admin path verified
**Severity:** INFORMATIONAL
**File:** [users.service.ts:972-1211](Backend/src/users/users.service.ts#L972-L1211)

`createAdminUser` is `@Roles(ROLES.ADMIN)` and re-checks `currentRole === ADMIN` inside the service ([line 993-995](Backend/src/users/users.service.ts#L993-L995)). It does not auto-create AdminProfile for non-admin callers. Unlike CRIT-21, this path is correctly gated. **However,** the OTP verification accepts `is_used: true` rows (`if (!phoneOtpRecord.is_used) { verify }`, line 1044) — so the same replay-until-expiry pattern as USR-10 applies for admin creation by an attacker who has somehow obtained an admin session. Limited blast radius.

---

## SECTION 4 — Profile creation / registration

### USR-13 — Public registration accepts `role` from DTO; MANAGER self-registration auto-creates an academy
**Severity:** CRITICAL
**Files:** [registration.service.ts:119-181, 392-616](Backend/src/auth/services/registration.service.ts#L119-L181), [registration.service.ts:519-535](Backend/src/auth/services/registration.service.ts#L519-L535)

The `register()` entry point destructures `role` from the DTO and applies it directly. The MANAGER branch creates a brand-new Academy row, makes a Domain, and creates a MANAGER Profile bound to it — no human approval, no anti-abuse rate limit, no email/domain check beyond uniqueness.

Combined with the OTP replay primitive (USR-10), an attacker can spin up arbitrary academies under arbitrary subdomains as MANAGER and immediately call MANAGER-scoped endpoints. Even setting aside the abuse vector, the new MANAGER Profile inherits all MANAGER-level permissions across the platform's `@Roles(ROLES.MANAGER)` endpoints — `findAll`, the user-management surface, discount creation, etc.

For TEACHER, the path at [line 355-369](Backend/src/auth/services/registration.service.ts#L355-L369) and the shortcut in `handleTeacherRegistration` at [line 719-758](Backend/src/auth/services/registration.service.ts#L719-L758) (existing student → upsert TeacherRequest, status PENDING) require approval. But the same `register()` call where `role === Roles.TEACHER` returning `success: true` for an already-confirmed Profile-as-TEACHER at [line 702-717](Backend/src/auth/services/registration.service.ts#L702-L717) means the service treats existing TEACHER as a no-op login redirect, not an error. Acceptable.

**Patch sketch:**
- Remove `role` from `RegisterDto`. Public registration is always STUDENT.
- Move MANAGER self-registration behind a separate `/academies/onboard` endpoint with stricter checks (rate-limit, captcha, email-domain validation, manual review queue), or require an existing ADMIN to invite-only.
- Make TEACHER assignment go exclusively through `TeacherRequestService.reviewTeacherRequest` (approval by MANAGER/ADMIN).

---

### USR-14 — `createStoreProfile` trusts the caller-supplied `academy_id`
**Severity:** HIGH (called transitively from `register()` with user-supplied DTO `academy_id`)
**File:** [user-profile.service.ts:151-222](Backend/src/users/services/user-profile.service.ts#L151-L222)

The helper takes `academyId` as an int parameter and creates a Profile bound to it. The only validation is the duplicate-role check ([line 167-180](Backend/src/users/services/user-profile.service.ts#L167-L180)). Registration callers pass `academy_id` from the DTO directly — so a public user can claim any academy by id, and the Profile is created against that academy.

The OTP-verification flow gates "did you prove ownership of email/phone," but does **not** gate "are you allowed to enroll in this academy." If an academy's public-signup is meant to be closed, that intent is not enforced server-side.

**Patch sketch:**
- Verify the target academy permits public signup (`academy.allow_public_signup` flag, or equivalent).
- For TEACHER/MANAGER roles, refuse and force the approval path.
- Optionally: in `createStoreProfile`, refuse roles not in `[STUDENT, USER]` and require a separate authenticated promotion flow for everything else.

---

### USR-15 — `findOrCreateUserForRegistration` creates User with one-channel-only verification
**Severity:** MEDIUM
**File:** [user-profile.service.ts:55-92](Backend/src/users/services/user-profile.service.ts#L55-L92)

If only `phone_number` is given, a User row is created with `phone_number` and `email: null`. If only `email` is given, a User is created with `email` and `phone_number: null`. This breaks the User table's `email_phone_number` composite-unique invariant assumed elsewhere ([user-profile.service.ts:34-39](Backend/src/users/services/user-profile.service.ts#L34-L39)) and at [auth.service.ts:1225-1231](Backend/src/auth/auth.service.ts#L1225-L1231) (`findUnique` by composite key requires both).

If two registrations happen with `(email=null, phone=X)` and later `(email=Y, phone=X)`, the second `findOrCreateUser` `findUnique` lookup will not find the first row (composite mismatch) and may create a duplicate User with the same phone. Identity confusion downstream.

**Patch sketch:** Require both fields at User creation. Reject single-channel registration at the controller; the `register()` DTO already requires `phone_number` + email for primary verification anyway ([registration.service.ts:925-928](Backend/src/auth/services/registration.service.ts#L925-L928)).

---

## SECTION 5 — Admin user-management

### USR-16 — MANAGER `changeUserRole` permits STUDENT→MANAGER within own academy
**Severity:** MEDIUM (business-logic vs security ambiguity)
**File:** [users.service.ts:1261-1264](Backend/src/users/users.service.ts#L1261-L1264)

```ts
if (changeRoleDto.role !== UserRole.TEACHER && changeRoleDto.role !== UserRole.MANAGER) {
  throw new BadRequestException('Managers can only change students to teacher or manager role');
}
```

A MANAGER can clone themselves: promote any student in their academy to MANAGER. That's both: (a) easier than expected — MANAGER role usually goes through admin approval; (b) hard to undo by a peer manager. Confirm with product whether MANAGER→MANAGER promotion is intentional.

**Patch sketch:** Restrict to TEACHER. MANAGER promotion stays an admin-only operation.

---

### USR-17 — MANAGER `changeUserRole` cannot demote/modify an ADMIN profile (good); ADMIN can set role=ADMIN on a Profile (relies on HIGH-7 trigger)
**Severity:** MEDIUM
**File:** [users.service.ts:1216-1294](Backend/src/users/users.service.ts#L1216-L1294)

- MANAGER path is correctly scoped to `currentAcademyId` ([line 1246](Backend/src/users/users.service.ts#L1246)) and only permits target with `Role.name === STUDENT` ([line 1257](Backend/src/users/users.service.ts#L1257)). MANAGER cannot demote an ADMIN-on-Profile row (good).
- ADMIN path: `changeRoleDto.role` is the enum `UserRole` and **includes `ADMIN`**. Service does `prisma.profile.update({ data: { role_id: adminRole.id } })` at [line 1276-1280](Backend/src/users/users.service.ts#L1276-L1280). The ONLY thing blocking ADMIN-as-Profile is the DB trigger from HIGH-7. **If that trigger is absent, this is a one-call privilege escalation.**

**Patch sketch:** Server-side enum check, regardless of trigger:
```ts
if (changeRoleDto.role === UserRole.ADMIN) {
  throw new BadRequestException('ADMIN role belongs in AdminProfile, not Profile');
}
```
Add to both ADMIN and MANAGER branches.

---

### USR-18 — `disconnectFromStore` ordering-by-creation rule is brittle
**Severity:** LOW
**File:** [users.service.ts:1697-1707](Backend/src/users/users.service.ts#L1697-L1707)

"You can only disconnect admins created after you." The `created_at` ordering is mutable (DB restores, manual edits) and not a real security boundary. Worse, two admins created in the same second compare as `>=` and lock each other out. The `users.service.update` ADMIN-vs-ADMIN modification check at [line 840-855](Backend/src/users/users.service.ts#L840-L855) has the same shape.

**Patch sketch:** Track an explicit `granted_by_admin_id` foreign key and use it for "can-modify" decisions. Or drop the rule entirely — any ADMIN can modify any non-self ADMIN.

---

## SECTION 6 — Self-modification

### USR-19 — TEACHER cannot self-promote via `PATCH /users/:id` — confirmed safe
**Severity:** N/A (verification)
**Files:** [users.controller.ts:325-334](Backend/src/users/users.controller.ts#L325-L334), [update-user.dto.ts:1-21](Backend/src/users/dto/update-user.dto.ts#L1-L21), [main.ts:178-186](Backend/src/main.ts#L178-L186)

`UpdateUserDto extends PartialType(CreateUserDto)` where `CreateUserDto = {}`. The DTO only declares `is_active`, `email_confirmed`, `phone_confirmed`. Global ValidationPipe has `whitelist: true` (silently strips unknown fields). So `PATCH /users/:id { role_id: <manager> }` has `role_id` stripped before reaching the service, and the Prisma `update` only receives the whitelisted fields. **Not exploitable today** — but the configuration is one `forbidNonWhitelisted: false` flip away from breaking. Add `forbidNonWhitelisted: true` so attempts surface as 400 in CI.

Same for `UpdateProfileDto` (display_name, image_id only).

---

### USR-20 — `PATCH /users/:id` permits self-confirmation of email/phone
**Severity:** MEDIUM
**File:** [users.service.ts:858-862](Backend/src/users/users.service.ts#L858-L862)

`UpdateUserDto` allows `email_confirmed: true` and `phone_confirmed: true`. The update is gated by `currentRole === MANAGER/TEACHER` scoping, so a STUDENT can't call it on themselves (default → `canUpdate=false`). But a TEACHER can set `email_confirmed: true` on any STUDENT in their academy without OTP. A MANAGER can do the same on STUDENT or TEACHER. Bypasses the entire OTP verification path.

**Patch sketch:** Strip `email_confirmed` and `phone_confirmed` from `UpdateUserDto`. Confirmation must always go through `confirmEmailForStore` / `confirmPhoneForStore` ([user-profile.service.ts:275-356](Backend/src/users/services/user-profile.service.ts#L275-L356)) with a real OTP. ADMIN-only override can stay as a separate endpoint.

---

## SECTION 7 — Sensitive-field exposure

### USR-21 — Listings expose `last_login`, `email`, `phone_number`, confirmation flags to all roles
**Severity:** MEDIUM (PII)
**File:** [users.service.ts:54-92, 94-117, 119-154](Backend/src/users/users.service.ts#L54-L154)

`minimalProfileSelect` returns `User.email`, `User.phone_number`, `last_login`, `email_confirmed`, `phone_confirmed` for every Profile, used by `findAll`, `findAllGroupedByRole`, `findAllByRoleUnfiltered`, and `findOne`. Combined with USR-1, USR-2, USR-3, that's a full PII enumeration primitive.

TEACHERs viewing students get email + phone. Per privacy norms, students' contact info should be **revealed only when the teacher has an enrollment relationship** with that student, not for every student in the academy.

**Patch sketch:**
- Define `publicProfileSelect` (id, uuid, display_name, role, academy) and `staffProfileSelect` (adds confirmation flags + last_login) and `adminProfileSelect` (adds email + phone + login_count).
- Pick based on `currentRole`. TEACHER → `publicProfileSelect`. MANAGER → `staffProfileSelect`. ADMIN → `adminProfileSelect`.
- For `findOneDetails`, gate per-field rather than per-record.

---

### USR-22 — `Profile.password` field is correctly excluded from all `select` clauses — confirmed safe
**Severity:** N/A (verification)
**File:** [users.service.ts:54-92](Backend/src/users/users.service.ts#L54-L92), [profiles.service.ts:29-63](Backend/src/profiles/profiles.service.ts#L29-L63)

Searched for `password` in select clauses across `users.service.ts`, `profiles.service.ts`, `auth.service.ts` listings — no leak. `User` and `Profile` schemas both have a `password` column but neither service includes it in selects. The `User` include in `getUserManagementDetails` uses `include: { ... User: { include: { AdminProfile: true, Profile: { include: { Role, Academy } } } } }` — `User`'s default `include` returns all User scalar columns including `User.password` if present. Verify the User table has no `password` column (per [user-profile.service.ts:11](Backend/src/users/services/user-profile.service.ts#L11) it should not — passwords live on Profile/AdminProfile). If `User.password` exists historically, switch to `select: { id, uuid, email, phone_number, ... }`.

---

## SECTION 8 — Remediation order

| # | Item | Effort | Notes |
|---|---|---|---|
| 1 | **USR-1** — add `@Roles` to `/users/students,teachers,managers`; delete `findAllByRoleUnfiltered` | 0.5 day | Stops universal PII dump |
| 2 | **USR-2** — gate `academy_id` query in `findAllGroupedByRole` on ADMIN | 0.5 day | Stops cross-academy listing |
| 3 | **USR-13** — strip `role` from `RegisterDto`; move MANAGER signup to invite-only | 1 day | Stops self-promotion |
| 4 | **USR-9 + USR-10** — bind OTP to profile + invalidate after reset | 0.5 day | Closes replay + profile-switch |
| 5 | **USR-11** — require `profile.user_id === session.userId` in `changeProfilePassword` | 0.5 day | Closes cross-user reset |
| 6 | **USR-5** — replace `profiles.changeRole` with the users-service equivalent, or delete | 0.5 day | Closes header-spoof role write |
| 7 | **USR-17** — server-side reject `role=ADMIN` regardless of HIGH-7 trigger | 15 min | Defense in depth |
| 8 | **USR-20** — strip `email_confirmed`/`phone_confirmed` from `UpdateUserDto` | 15 min | Force OTP path |
| 9 | **USR-21** — per-role `select` clauses for listings | 1 day | PII hygiene |
| 10 | **USR-7/8** — tighten Prisma `update/delete` `where` to include `academy_id` | 0.5 day | Defense in depth |

Items 1-4 should land in the same release as the foundational CRIT-1/2/3 fixes.

---

## Appendix — Files reviewed

- [users.controller.ts](Backend/src/users/users.controller.ts) (362 lines, all endpoints)
- [users.service.ts](Backend/src/users/users.service.ts) (1785 lines — list, create, update, delete, password-reset, voucher, course-grant paths)
- [users/services/user-profile.service.ts](Backend/src/users/services/user-profile.service.ts)
- [users/dto/*](Backend/src/users/dto/) (create, update, change-role, reset-password, create-admin)
- [profiles.controller.ts](Backend/src/profiles/profiles.controller.ts)
- [profiles.service.ts](Backend/src/profiles/profiles.service.ts)
- [profiles/dto/*](Backend/src/profiles/dto/)
- [auth/services/registration.service.ts](Backend/src/auth/services/registration.service.ts)
- [auth/teacher-request.service.ts](Backend/src/auth/teacher-request.service.ts)
- [auth/auth.service.ts forgetPassword/changeProfilePassword](Backend/src/auth/auth.service.ts) (lines 984-1292)
- [otp/otp.service.ts findOtpRow/resolvePasswordResetAfterOtpVerification](Backend/src/otp/otp.service.ts) (lines 595-715)
- [auth/roles.guard.ts](Backend/src/auth/roles.guard.ts) — confirms no-`@Roles`-decorator → allow
- [main.ts ValidationPipe](Backend/src/main.ts#L175-L186) — confirms `whitelist: true`, no `forbidNonWhitelisted`
- [prisma/schema.prisma Profile](Backend/prisma/schema.prisma#L985-L1054)

## Appendix — Out of scope

- Voucher and course-grant flows ([users.service.ts:1500-1607](Backend/src/users/services/)) — only smoke-checked; recommended as a follow-up slice (a MANAGER granting course-access can choose any Profile in their academy but the course must be in the same academy — looks correct, but worth a dedicated review).
- ProfileAnalytics / ProfilePreference services — not reviewed.
- Notification subsystem — not reviewed.
- AdminPanel frontend — explicitly deferred (per prior slices).
