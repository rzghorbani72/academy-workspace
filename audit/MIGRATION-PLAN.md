# Migration Plan — New Platform Features

**Date:** 2026-05-19
**Status:** PLAN (no DDL applied yet — awaiting product/eng review)
**Scope:** Five product requirements that each need schema + service changes.
**Convention:** every migration is **additive first, switch later, drop last** — never edit a populated column in place; never drop a column in the same release as a code switch.

---

## Goal — what the user asked for

| # | Requirement | Affects |
|---|---|---|
| R1 | Every user (incl. STUDENT) sees their own payments and statuses | Code only |
| R2 | ADMIN/SUPPORT/MANAGER share **one email + one password** globally. TEACHER/STUDENT keep per-academy passwords. | Schema + auth |
| R3 | Student/teacher **groups** within an academy. Group → bulk-unlock courses/lessons. Per-student lesson unlocks. Buyers (package) keep access regardless. | Schema + access-check |
| R4 | Two plan kinds — **SUBSCRIPTION** (teacher-managed group) and **PACKAGE** (per-course purchase). Manager sets prices and can deactivate either. | Schema + enrollment logic |
| R5 | Multi-academy MANAGER picks a **default academy** to land on after login; can change later. | Schema + login flow |

Plus: introduce the **SUPPORT** role from the AUTH-RBAC report. R2 forces it (SUPPORT must exist before we can say "ADMIN/SUPPORT/MANAGER share one password").

---

## Migration 0 — Add `Role.SUPPORT` (prerequisite for R2)

**Why first:** R2 names SUPPORT but the role doesn't exist yet.

```sql
-- prisma migrate dev --name add_support_role
INSERT INTO "Role" (name, description, created_at, updated_at)
VALUES ('SUPPORT', 'Platform support staff — admin-like minus finance + admin user management', NOW(), NOW())
ON CONFLICT (name) DO NOTHING;
```

```prisma
// auth/entity/auth.entity.ts — Roles enum
export enum Roles {
  ADMIN = 'ADMIN',
  SUPPORT = 'SUPPORT', // NEW
  MANAGER = 'MANAGER',
  TEACHER = 'TEACHER',
  STUDENT = 'STUDENT',
  USER = 'USER',
}
```

Code changes:
- `auth/constants.ts` — add `ROLES.SUPPORT`, `ROLE_HIERARCHY[ROLES.SUPPORT] = 4` (between ADMIN=5 and MANAGER=3); promote ADMIN to 5. **Backwards-compat: bump every existing `ROLE_HIERARCHY[ROLES.ADMIN] = 4` reference to 5**.
- `ROLE_PERMISSIONS[ROLES.SUPPORT]` = ADMIN's list minus `manage_financial*`, `manage_platform_financial_records`, `create_admin_users`, `disconnect_users_from_stores`, `manage_platform`, `manage_settings`.
- `@OnlyExactRole()` decorator (new) — used on `financial.controller.ts` so `@Roles(ADMIN)` doesn't quietly let SUPPORT through. Implementation: stores exact-role metadata, `RolesGuard` reads it and bypasses `hasRoleLevel`.

**Risk:** ADMIN bumps from 4 → 5. Any code doing literal numeric comparisons against `4` (search `=== 4`, `>= 4`, `< 4`) breaks silently. **Audit before applying.**

**Rollback:** delete the Role row; revert `ROLE_HIERARCHY`.

---

## Migration 1 — `User.default_academy_id` (R5)

**Smallest, safest, ship first.** Pure additive.

```prisma
model User {
  // existing fields
  default_academy_id Int?
  DefaultAcademy     Academy? @relation("UserDefaultAcademy", fields: [default_academy_id], references: [id], onDelete: SetNull)

  @@index([default_academy_id])
}
```

```sql
-- Backfill: for each User, pick their most-recent active Profile's academy.
UPDATE "User" u
SET default_academy_id = (
  SELECT p.academy_id FROM "Profile" p
  WHERE p.user_id = u.id AND p.is_active = TRUE AND p.academy_id IS NOT NULL
  ORDER BY p.last_login DESC NULLS LAST, p.created_at DESC
  LIMIT 1
)
WHERE u.default_academy_id IS NULL;
```

**New endpoint:** `PATCH /auth/me/default-academy { academy_id }` — verify the caller has a Profile in that academy (or is admin); update `User.default_academy_id`.

**Login flow change:** after issuing JWT, if the caller has multiple Profiles, redirect to `User.default_academy_id` if it points to an active Profile they own; else fall back to most-recent profile (current behaviour).

Closes the gap from FE-1 too: the AdminPanel academy-switching dropdown calls this endpoint + the new `/auth/switch-academy` JWT-reissue endpoint together.

**Risk:** none material. Onerow per User.

---

## Migration 2 — Unified staff password (R2)

**The big one.** Three sub-steps. Run sub-step 1 in one release, 2 in the next, 3 in the release after.

### 2a — Additive: add `User.staff_password`

```prisma
model User {
  // existing
  staff_password String? @db.VarChar(255)
}
```

```sql
-- Backfill: copy the most-recent active staff Profile's password to User.
-- Staff = MANAGER, TEACHER per current data (SUPPORT is created in Migration 0
-- but has no rows yet). ADMIN already lives in AdminProfile and is unaffected.
UPDATE "User" u
SET staff_password = (
  SELECT p.password FROM "Profile" p
  JOIN "Role" r ON r.id = p.role_id
  WHERE p.user_id = u.id
    AND r.name IN ('MANAGER')   -- TEACHER stays per-academy per spec
    AND p.password IS NOT NULL
    AND p.is_active = TRUE
  ORDER BY p.last_login DESC NULLS LAST, p.created_at DESC
  LIMIT 1
)
WHERE u.staff_password IS NULL;
```

**Decision point:** Should TEACHER also unify? User's wording was "manager and support and admin should only have one pass". TEACHER is *not* in that list. **Plan keeps TEACHER per-academy** unless product confirms otherwise. (Rationale: a teacher who teaches at two unrelated academies — one selling Python, one selling cooking — may want different credentials.)

### 2b — Auth flow switches to `User.staff_password` for the three staff roles

Code changes:
- `auth.service.publicLogin` / `staffLogin`: when the resolved Profile's role is `MANAGER` or `SUPPORT`, verify against `user.staff_password` and **fall back** to `profile.password` for legacy rows (which the backfill missed for new managers added between migration deploy and code switch).
- `auth.service.changeProfilePassword` (and the manager/support paths): write to `user.staff_password`, mirror to *all* MANAGER/SUPPORT profiles of the same user during the migration window.
- `auth.service.adminForgetPassword` — keep `AdminProfile.password`.
- New `auth.service.staffForgetPassword` — same OTP flow, but writes to `User.staff_password`.

The fall-back logic in 2b is the bridge: existing logins keep working with the per-academy password; new password changes flow into `User.staff_password`. Run 2b for a full release cycle.

### 2c — Cleanup: drop `Profile.password` for staff rows; keep for STUDENT

```sql
-- Set all staff Profile.password to null; their password lives on User now.
UPDATE "Profile" p
SET password = NULL
FROM "Role" r
WHERE p.role_id = r.id AND r.name IN ('MANAGER', 'SUPPORT');
```

No column drop; just data cleanup. `Profile.password` stays nullable and serves only STUDENT and TEACHER.

**Risk:** if a manager is mid-session during 2b deploy and changes password on Academy A, the old per-academy password on Academy B will be stale — until they log in again. Acceptable for short release window.

**Rollback for 2a:** drop column (no data loss). **Rollback for 2b:** revert code; `staff_password` data sits unused. **Rollback for 2c:** none — `Profile.password` was nulled. Mitigation: a 30-day backup of pre-2c Profile passwords.

---

## Migration 3 — Student groups + access grants (R3)

```prisma
model StudentGroup {
  id          Int      @id @default(autoincrement())
  uuid        String   @unique @default(dbgenerated("gen_random_uuid()")) @db.Uuid
  academy_id  Int
  name        String   @db.VarChar(255)
  description String?
  created_by  Int      // Profile id of teacher or manager
  is_active   Boolean  @default(true)
  created_at  DateTime @default(now())
  updated_at  DateTime @updatedAt
  deleted_at  DateTime?

  Academy        Academy                       @relation(fields: [academy_id], references: [id], onDelete: Cascade)
  Creator        Profile                       @relation("StudentGroupCreator", fields: [created_by], references: [id])
  Members        StudentGroupMember[]
  CourseGrants   StudentGroupCourseAccess[]
  LessonGrants   StudentGroupLessonAccess[]

  @@unique([academy_id, name])
  @@index([academy_id, is_active])
}

model StudentGroupMember {
  id         Int      @id @default(autoincrement())
  group_id   Int
  profile_id Int      // The student
  added_by   Int      // Profile of teacher/manager
  added_at   DateTime @default(now())

  Group   StudentGroup @relation(fields: [group_id], references: [id], onDelete: Cascade)
  Profile Profile      @relation("StudentGroupMemberProfile", fields: [profile_id], references: [id], onDelete: Cascade)

  @@unique([group_id, profile_id])
  @@index([profile_id])
}

model StudentGroupCourseAccess {
  id         Int      @id @default(autoincrement())
  group_id   Int
  course_id  Int
  granted_at DateTime @default(now())

  Group  StudentGroup @relation(fields: [group_id], references: [id], onDelete: Cascade)
  Course Course       @relation(fields: [course_id], references: [id], onDelete: Cascade)

  @@unique([group_id, course_id])
}

model StudentGroupLessonAccess {
  id         Int      @id @default(autoincrement())
  group_id   Int
  lesson_id  Int
  granted_at DateTime @default(now())

  Group  StudentGroup @relation(fields: [group_id], references: [id], onDelete: Cascade)
  Lesson Lesson       @relation(fields: [lesson_id], references: [id], onDelete: Cascade)

  @@unique([group_id, lesson_id])
}
```

**Why both course-grant and lesson-grant tables?** R3 says "unlock all lessons" (group-wide) and "unlock each lesson individually". Two grant tables let the manager mix granularity: a group can have whole-course grants (cheaper to query) plus override lessons (e.g. "lesson 3 is bonus material — only group X gets it").

**Existing `StudentLessonAccess` model** already handles per-student per-lesson grants ([schema.prisma:1043-1046](Backend/prisma/schema.prisma#L1043-L1046)). Keep it — it covers the "teacher unlocks one lesson for one student" case directly, with no group needed.

### Access-check rewrite

The single canonical resolver — used by `lessons.service.canAccessLessonMedia` (patched today), the new student dashboard, etc.:

```ts
async function canAccessLesson(profileId: number, lessonId: number): Promise<boolean> {
  // 1. Admin / in-academy staff / free preview / course-level enrollment
  //    — already covered by today's patch.
  // 2. Per-student per-lesson grant (existing)
  const direct = await prisma.studentLessonAccess.findFirst({
    where: { profile_id: profileId, lesson_id: lessonId, is_active: true },
    select: { id: true },
  });
  if (direct) return true;
  // 3. Group-level lesson grant
  // 4. Group-level course grant covering the parent course
  const groupGranted = await prisma.studentGroupMember.findFirst({
    where: {
      profile_id: profileId,
      Group: {
        is_active: true,
        OR: [
          { LessonGrants: { some: { lesson_id: lessonId } } },
          { CourseGrants: { some: { Course: { Season: { some: { Lesson: { some: { id: lessonId } } } } } } } },
        ],
      },
    },
    select: { id: true },
  });
  return !!groupGranted;
}
```

(The nested-relation OR in step 4 is two paths to the same lesson — pick whichever Prisma plans better at query time; consider denormalizing `course_id` onto Lesson if performance suffers.)

**Backfill:** none (new tables empty).

**Code changes:**
- New controllers/services: `student-groups.controller.ts` + service. CRUD: create/list/update/delete group; add/remove member; grant/revoke course; grant/revoke lesson.
- `lessons.service.canAccessLessonMedia` extends to call the new resolver after the existing checks.
- `student-lesson-access` service already exists for per-student unlocks — keep as-is.

**Risk:** none additive. Watch for N+1 in the lesson list endpoint; consider eager-loading group memberships once per request.

---

## Migration 4 — Academy plans (R4)

```prisma
model AcademyPlan {
  id            Int             @id @default(autoincrement())
  academy_id    Int
  kind          AcademyPlanKind
  name          String          @db.VarChar(255)
  description   String?
  price         Int             // smallest currency unit (Rial / cent)
  currency      String          @default("IRR") @db.VarChar(3)
  duration_days Int?            // SUBSCRIPTION: validity window; PACKAGE: ignored
  is_active     Boolean         @default(true)
  created_at    DateTime        @default(now())
  updated_at    DateTime        @updatedAt
  deleted_at    DateTime?

  Academy Academy @relation(fields: [academy_id], references: [id], onDelete: Cascade)

  @@unique([academy_id, kind, name])
  @@index([academy_id, kind, is_active])
}

enum AcademyPlanKind {
  SUBSCRIPTION
  PACKAGE
}
```

**What this entity is — and is not:**

- An `AcademyPlan` is a **template** the manager configures. Activating SUBSCRIPTION with price = 500k IRR/month means "for this academy, the subscription tier costs that much". Activating PACKAGE means "this academy sells per-course".
- It is **not** a per-student subscription. Student subscriptions need their own model — see below.

### Companion: `StudentSubscription` (for SUBSCRIPTION-plan members)

```prisma
model StudentSubscription {
  id          Int       @id @default(autoincrement())
  profile_id  Int       // The student
  plan_id     Int       // FK to AcademyPlan (kind=SUBSCRIPTION)
  status      SubscriptionStatus  @default(ACTIVE)
  starts_at   DateTime  @default(now())
  expires_at  DateTime?
  payment_id  Int?      // The Payment that activated this (manager or auto-enroll)
  created_at  DateTime  @default(now())
  updated_at  DateTime  @updatedAt

  Profile Profile     @relation(fields: [profile_id], references: [id], onDelete: Cascade)
  Plan    AcademyPlan @relation(fields: [plan_id], references: [id])
  Payment Payment?    @relation(fields: [payment_id], references: [id])

  @@index([profile_id, status])
  @@index([plan_id])
}

enum SubscriptionStatus {
  ACTIVE
  EXPIRED
  CANCELLED
}
```

### Access-check extension (rewritten across migrations 3 + 4)

The final rule for "may this student see this lesson?", in priority order:

1. **Admin / in-academy staff** — yes.
2. **Free preview** — `lesson.is_free && course.is_published` — yes.
3. **Course owned via PACKAGE / order** — yes (existing `Enrollment.payment_id → PAID Payment`). **Per the spec, this always wins, even if the student also has an active subscription.**
4. **Per-student per-lesson grant** — `StudentLessonAccess` — yes.
5. **Group grant** (Migration 3) — yes.
6. **Active subscription** — yes if `lesson` belongs to a course inside the SUBSCRIPTION plan's academy AND `StudentSubscription.status === ACTIVE` AND `expires_at > now()`.
7. Otherwise — no.

This is the resolver every lesson-detail / streaming endpoint must use. Centralize as `LessonAccessService.canAccess(profileId, lessonId)`. Only this service does the check; controllers never duplicate it.

**Manager toggling plans:** simply flips `AcademyPlan.is_active`. Deactivated SUBSCRIPTION = no new sign-ups; existing subscriptions honored until expiry (or admin-cancelled).

**Backfill:** none for the plan table (managers create rows on demand). For `StudentSubscription`, none — no historical data.

**Risk:** the lesson-access query gets one more join. Use Prisma `select`+`include` carefully and EXPLAIN-ANALYZE the worst case (a power user in 50 groups, with an active subscription, hitting a paywalled lesson).

---

## Migration order (dependencies)

```
Mig 0 (SUPPORT role)        ← prerequisite for R2 (Mig 2)
   ↓
Mig 1 (default_academy_id)  ← independent; ship first as a confidence-builder
   ↓
Mig 2a (staff_password column)  ← additive; safe
   ↓
Mig 2b (auth-flow switch)       ← code release; data in 2a is the foundation
   ↓
Mig 3 (groups)              ← independent of 2; can ship in parallel
   ↓
Mig 4 (plans)               ← references Profile (existing) and Payment (existing); can ship in parallel with 3, or just after
   ↓
Mig 2c (Profile.password staff nullify)  ← clean-up; defer one full release after 2b
```

Recommended ordering as a 5-PR sprint:
1. Mig 0 + R1 (payments-self-view code change — tiny, no schema)
2. Mig 1
3. Mig 2a + 2b
4. Mig 3
5. Mig 4
6. Mig 2c (after Mig 2b has soaked for ≥ 1 week in prod)

---

## R1 — payments self-view (code-only, no migration)

Currently `GET /payments` is `@Roles(ROLES.TEACHER)` (per [payments.controller.ts:66](Backend/src/payments/payments.controller.ts#L66) before today's patches). After this sprint, the service-level filter is on `profile_id` for non-admin callers, which is correct — but the controller decorator still blocks STUDENT.

Fix:
```ts
// payments.controller.ts
@Get()
@Roles(ROLES.STUDENT)   // lowest level + service-level profile_id filter handles scoping
async getPayments(...) { ... }

@Get(':id')
@Roles(ROLES.STUDENT)
async getPaymentById(@Param('id') id: number) { ... }
```

Service must continue to filter by `profile_id === currentProfileId` for non-admin/non-manager. Already does via `paymentTouchesAcademy` for managers + the `profile_id` predicate for self.

Add a status-only shortcut for client polling:
```ts
@Get(':id/status')
@Roles(ROLES.STUDENT)
async getStatus(@Param('id') id: number): Promise<{ status: PaymentStatus }> {
  // Returns only the status field — minimal payload for polling.
}
```

No schema change.

---

## Open questions to resolve before applying

1. **TEACHER password scope** — keep per-academy (current spec interpretation) or unify like MANAGER? Confirm with product.
2. **MANAGER multi-academy** — when a MANAGER promotes to a *new* academy, do they pick a fresh password (current) or inherit `User.staff_password` automatically (Mig 2 implies the latter)? Recommend: inherit automatically — that's the whole point of unified credentials.
3. **SUBSCRIPTION expiry handling** — daily cron that flips `StudentSubscription.status` to `EXPIRED`, or on-the-fly check (`expires_at > now()`)? Recommend on-the-fly to avoid scheduler complexity.
4. **Plan deactivation semantics** — "deactivate SUBSCRIPTION" = (a) no new sign-ups but existing keep access, or (b) revoke immediately? Recommend (a) — predictable and student-friendly. Manager can revoke individual subscriptions for (b).
5. **Group ownership** — can any TEACHER create a group, or MANAGER only? Spec said "teacher invites his students to website ans group them" → suggests TEACHER. Recommend: TEACHER can create groups, MANAGER can manage all groups in the academy.
6. **Group → course grant scope** — does a `StudentGroupCourseAccess` row imply "all current AND future lessons in this course"? Recommend yes; cheaper and matches "unlock all lessons" wording.
7. **Default-academy for ADMIN** — an admin has no Profile; do they get a `default_academy_id`? Recommend yes, optional. Reuse the same column.
8. **Per-academy currency** vs **plan currency** — `AcademyPlan.currency` defaults to IRR but `Academy.currency` already exists. Should the plan inherit? Recommend the plan column wins (per-plan override) but defaults from the academy.

---

## Test plan (must land alongside the migrations)

Per migration, one integration test per acceptance criterion:

- **Mig 1:** PATCH default-academy as a manager-with-two-academies; verify subsequent `/auth/me` resolves to the chosen academy.
- **Mig 2:** Manager changes password on Academy A → password works on Academy B for the same user (single staff password).
- **Mig 3:** Student in a group with a course-grant can view all that course's lessons; remove from group → access revoked.
- **Mig 4:** Student bought a PACKAGE for Course X + has expired SUBSCRIPTION → still has access to Course X's lessons. Student bought nothing + has active SUBSCRIPTION → can see academy-wide lessons; cannot see lessons of courses NOT in the subscription plan.
- **Mig 0 + R2:** Create a SUPPORT user via `users.controller.createAdminUser` with `kind=SUPPORT`. Verify the user cannot reach `/financial/*` (returns 403) but can reach `/users/*` (returns 200).

---

## What this plan does *not* cover

- **Migrating from Profile-per-academy to a true platform `StaffProfile` model for MANAGER.** That's the cleaner long-term architecture but requires moving a lot of FK references (Profile.id is widely used). Mig 2 takes the pragmatic shortcut (password-on-User), preserving the existing FK shape.
- **Group billing** — if SUBSCRIPTION billing is per-group rather than per-academy-or-per-student, the schema needs another join model. Confirm billing model with product.
- **Refund interaction with subscriptions** — refunding a SUBSCRIPTION Payment must cancel the `StudentSubscription`. Coordinate with the deferred PAY-7 work.
- **Audit log for plan changes** — manager toggling plan prices should be logged for revenue reporting. Out of scope here; consider a `PlanChangeLog` table when implementing.
