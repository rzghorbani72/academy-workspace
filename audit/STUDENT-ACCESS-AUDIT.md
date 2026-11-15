# Student-Facing Access Subsystem Audit — Backend (NestJS)

**Scope:** enrollments, progress, student-lesson-access, assignments, lesson playback access
**Date:** 2026-05-19
**Severity scale:** CRITICAL → HIGH → MEDIUM → LOW
**Related:** [MULTI-TENANT-DATA-LEAKS.md](./MULTI-TENANT-DATA-LEAKS.md), [AUTH-RBAC-REDESIGN.md](./AUTH-RBAC-REDESIGN.md)
**Format:** flag + brief patch sketch. Findings prefixed `STU-N`.

---

## TL;DR

**The student-facing layer is the single worst-protected surface in the codebase.** Once `request.academyId` is poisoned (CRIT-1/2/3), every paywall on this layer collapses. But independently of that: `GET /lessons/:id` is `@Public()` and **has zero enrollment/paywall/academy check** before returning Video/Audio/Document objects with `publicUrl`. Any anonymous visitor can stream any lesson's media if they can guess (or enumerate) an integer ID. `POST /enrollments` lets a STUDENT enroll themselves in *any* course without a `Payment` row — `is_free` is never checked, and `payment_id` is optional. `POST /progress` accepts an arbitrary `enrollment_id`, only verifying ownership; combined with the free enrollment bug, a student can self-issue completion on a paid course they never bought. There is no Certificate-issuance service yet, so post-completion certificates aren't directly exploitable today — but the schema and `enrollment.status = COMPLETED` side-effect are already in place, so any future `/certificates` endpoint inherits all of these holes.

**Severity ladder for this slice:** STU-30 (lesson paywall bypass) and STU-31 (free self-enrollment) are CRITICAL. STU-32 (permanent media URLs) is HIGH. The rest are MEDIUM / LOW.

---

## SECTION 1 — Critical Findings

### STU-30 — `GET /lessons/:id` is `@Public()` and returns full media payload with no enrollment / paywall / academy check
**Severity:** CRITICAL (CVSS ~9.1 — anonymous content theft, scriptable)
**Files:** [lessons.controller.ts:47-51](Backend/src/lessons/lessons.controller.ts#L47-L51), [lessons.service.ts:265-324](Backend/src/lessons/lessons.service.ts#L265-L324)

`@Public() @Get(':id') findOne(id)` → `lessonsService.findOne(id)` does `prisma.lesson.findUnique({ where: { id }, include: { Video: { select: { publicUrl } }, Audio, Document, LiveSession } })`. There is **no** check that the caller is enrolled, that `lesson.is_free === true`, that `is_published === true`, that the parent course is published, or that the caller's `academyId` matches `Season.Course.academy_id`.

`accessControl.addAccessControlToResponse` only annotates `can_modify` / `can_view` flags — it does not filter the response. `canViewLiveSessionSecrets` only redacts `LiveSession.meeting_url` / `playback_url` / `notes`; it does nothing for `Video.publicUrl`, `Audio.publicUrl`, `Document.publicUrl`.

**Net result:** `curl https://api.../lessons/<any-id>` returns the media URLs of any lesson in any academy, even for paid courses, even unauthenticated. Combined with STU-32 (permanent URLs), the attacker doesn't need a session to keep watching.

**Patch sketch:** Drop `@Public()` from `findOne` and `findAll`. In the service, require auth, filter by `is_published` and parent-course published/not-deleted, enforce cross-academy isolation (`info.academyId !== course.academy_id` → 404), and null-out `Video`/`Audio`/`Document` unless the caller is `isAdmin`, the course author, an in-academy MANAGER, the lesson `is_free`, or has an `ACTIVE`/`COMPLETED` enrollment in the parent course.

---

### STU-31 — Student self-enrolls in any course with **no payment**; `is_free` not checked server-side
**Severity:** CRITICAL (CVSS ~8.7 — revenue bypass, full course content unlocked)
**Files:** [enrollments.controller.ts:29-48](Backend/src/enrollments/enrollments.controller.ts#L29-L48), [enrollments.service.ts:25-153](Backend/src/enrollments/enrollments.service.ts#L25-L153), [enrollment.dto.ts:6-29](Backend/src/enrollments/dto/enrollment.dto.ts#L6-L29)

`POST /enrollments` is gated only by `@Roles(ROLES.STUDENT)` and accepts:
```ts
{ course_id, profile_id, payment_id?, status?, progress_percent? }
```

Service flow:
1. Verifies course exists in caller's academy (line 51-60). OK as far as it goes — but `course.is_free`, `course.price`, `course.is_published` are **never inspected** (line 51-60). The course could be a $500 paid course.
2. **`payment_id` is optional** (line 87). If omitted, no payment is required at all.
3. If `payment_id` is provided, the service checks the payment exists for `(profile_id, course_id)` (line 88-99), but **does not check `payment.status === 'PAID'`**, nor `payment.amount >= course.price`, nor that the payment isn't already linked to a different enrollment (one-payment-many-enrollments is possible).
4. Inserts the enrollment with `status: ACTIVE` (line 102-109).

**Attack:** a STUDENT calls
```
POST /enrollments { "course_id": <paid-course-id-in-my-academy>, "profile_id": <my-own-id> }
```
→ ACTIVE enrollment, no payment. Then `GET /lessons/:id` (or even just enumeration in the lesson list) yields all the course media (and STU-30 makes it trivial even without the enrollment).

Also: `profile_id` is taken from the body, not the authenticated session. Combined with the absence of a `profile_id === currentProfileId` check for STUDENT, a student can enroll *another* student in any course (mostly nuisance, but generates spurious `ACTIVE` rows). The DTO check at line 63-68 only verifies the target profile exists in the caller's academy — it does not require self-enrollment.

**Patch sketch:** In `createEnrollment`, for STUDENT callers (a) force `createDto.profile_id === currentProfileId`; (b) load `course.is_free` from the DB; if not free, require a `payment.findFirst({ profile_id, course_id, status: PaymentStatus.PAID })` and force `payment_id` to that row; (c) reject client-supplied `progress_percent` and `status`. Long-term: drop `POST /enrollments` from the student surface entirely — enrollment should be a server-side side-effect of `orders.service.ts` once `payment.status === PAID`. Free courses get a dedicated `POST /enrollments/free` that reads `course.is_free` from the DB.

**Compounds with:** CRIT-13 (Order has no `academy_id`) — once orders span academies, even fixing this endpoint won't help unless cart enforces academy locality.

---

### STU-32 — Lesson media URLs are permanent / unsigned; sharing one URL gives free lifetime access
**Severity:** HIGH (CVSS ~7.4 — bulk content piracy via URL leak)
**Files:** [videos.service.ts:120-124](Backend/src/videos/videos.service.ts#L120-L124), [videos.service.ts:163-238](Backend/src/videos/videos.service.ts#L163-L238), [schema.prisma:1569](Backend/prisma/schema.prisma#L1569)

`getSignedUrl(s3, command)` is called once at **upload time** and the resulting URL is stored in `Video.url` and (presumably) `Video.publicUrl`. AWS SDK's `getSignedUrl` default expiry is 15 minutes; a longer custom expiry is not specified, but in either case the stored URL is **not regenerated per request** — every call to `GET /lessons/:id` returns the *same* URL row, indefinitely. (See `videos.service.ts:173` where the upload-time signed URL is persisted as `videoData.url`.)

Worse, `Video.is_public: true` is the default for every upload (line 183), and S3 objects appear to be public per `resolveStorageObjectAclParam()` ([storage-s3-client.factory.ts](Backend/src/common/storage/storage-s3-client.factory.ts)) — confirm. If objects are public-ACL, the URL is effectively immortal and signing is moot.

**Attacker model:**
- Legit student enrolls in a course, fetches `/lessons/123`, copies `Video.publicUrl`.
- Posts the URL to a public site / pirate channel.
- Non-paying users hit the S3/CDN URL directly. The backend is bypassed entirely.

**Patch sketch — two-line and a longer one:**
- (a) Don't store the URL at all. Drop `Video.url` and `Video.publicUrl`. Generate a fresh signed URL per `/lessons/:id` request at lesson-detail-time, with `expiresIn: 60 * 10`. Tie expiry to the JWT lifetime.
- (b) Switch objects to **private ACL** in `storage-s3-client.factory.ts`. Public ACL on educational content is rarely intended.
- (c) Add a `/videos/:id/stream` controller that issues a redirect to a freshly signed URL; never expose raw S3 URLs to clients. The `streaming_url` field at [videos.service.ts:282](Backend/src/videos/videos.service.ts#L282) already hints at this — but the field isn't gated by enrollment either.

This is HIGH not CRITICAL because exploitation requires either (1) a legit purchase first or (2) STU-30 (which we already flagged CRITICAL).

---

## SECTION 2 — High Findings

### STU-33 — `isAdminProfile` short-circuit in enrollments runs without `JwtAuthGuard` guarantee
**Severity:** HIGH
**File:** [enrollments.service.ts:160, 349, 496](Backend/src/enrollments/enrollments.service.ts#L160)

Per HIGH-23 in [AUTH-RBAC-REDESIGN.md](./AUTH-RBAC-REDESIGN.md), `isAdminProfile` is only stamped onto `req` by `JwtAuthGuard`. `JwtParserMiddleware` populates `req.user` from cookies **without** stamping `isAdminProfile`. Every enrollment controller currently does `@UseGuards(JwtAuthGuard, RolesGuard)` at the class level ([enrollments.controller.ts:25](Backend/src/enrollments/enrollments.controller.ts#L25)), so on paper the guard always runs. The risk is downstream: if a future controller adds `@Public()` to one route (e.g. "public enrollment count" widget) and that route reaches into `EnrollmentsService.getEnrollments`, the `isAdminProfile` branch (line 170-186) evaluates `undefined → falsy → else branch`, then loads the profile by `currentProfileId`. If `currentProfileId` is also undefined (no JWT cookie), `findFirst({ where: { id: undefined } })` returns the first matching profile arbitrarily, which is a profile-identity leak.

**Patch sketch:** Add a hard `currentProfileId` check before the `isAdminProfile` branch — already present at line 162-164 in `getEnrollments`. Verify the same guard exists in *every* method that reads `isAdminProfile` (line 351, 447, 542, 645 — confirmed). The flag itself is unsafe to consume in any code path that might run under `@Public()`; convert to an explicit DI'd `UserContextService.requireAdmin()` that re-checks the DB.

---

### STU-34 — `manualEnroll` runs financial settlement on an unverified `paid_amount` from the request body
**Severity:** HIGH (CVSS ~7.0 — revenue/reporting integrity)
**File:** [enrollments.service.ts:540-637](Backend/src/enrollments/enrollments.service.ts#L540-L637)

`paid_amount` is taken straight from the body and embedded into `settlement_snapshot.payout.school_net_revenue` and `withdraw.academy_withdrawable_amount` (line 594, 598). A malicious MANAGER (or, with CRIT-1, anyone who can spoof MANAGER + academy) can:
- Set `paid_amount` to an arbitrary number, inflating academy revenue in the financial report.
- Or set it to `0` and enrol students for free while still passing the "payment required" check downstream (since the Payment row exists with `status: PAID`).

Also: no check that `paid_amount >= course.price` and no upper bound. No idempotency key — repeated calls create duplicate Payment rows.

**Patch sketch:** Bound `paid_amount` to `[course.price, course.price * 2]` (reject below/above), add an idempotency key on `(course_id, profile_id, manager_id, day)` so retries don't duplicate Payment rows.

---

### STU-35 — `Progress.getProgress` uses `request.academyId` (poisoned by CRIT-1/2/3)
**Severity:** HIGH
**File:** [progress.service.ts:113, 138-144](Backend/src/progress/progress.service.ts#L113-L144)

```ts
const currentAcademyId = this.request.academyId;  // user-controllable, see CRIT-1
if (currentRole !== UserRole.ADMIN) {
  whereConditions.enrollment = { Course: { academy_id: currentAcademyId } };
}
```
Once CRIT-1 is in scope, a TEACHER/MANAGER from Academy A can read every student's progress in Academy B by setting `X-Academy-ID: 2`. STUDENT is fine here because the `profile_id === currentProfileId` filter at line 148 wins, but it still leaks row counts via pagination if the filter ever fails open.

**Patch sketch:** Derive `currentAcademyId` from `currentProfile.academy_id` (already loaded at line 119-122). Drop the `this.request.academyId` read entirely.

---

## SECTION 3 — Medium Findings

### STU-36 — Progress create / update verify ownership but not enrollment liveness
**Severity:** MEDIUM
**File:** [progress.service.ts:18-106](Backend/src/progress/progress.service.ts#L18-L106)

`createProgress` correctly checks `enrollment.profile_id !== currentProfileId` (line 35). But it does **not** check:
- `enrollment.status !== 'CANCELLED' / 'REFUNDED'` — a refunded student can still rack up progress and mark the course complete (the schema has `refunded_at`/`refund_amount` columns at [schema.prisma:473-474](Backend/prisma/schema.prisma#L473)).
- `lesson_id` belongs to `enrollment.course_id` — a student enrolled in Course A can write a Progress row pointing to Course B's lesson_id. The schema's `(enrollment_id, lesson_id)` doesn't have a referential-integrity constraint connecting them transitively, so this row will silently sit there, and `updateEnrollmentProgress` (line 357-404) will then mis-count "completed lessons" if it happens to match a lesson in Course A too.

**Patch sketch:**
```ts
if (enrollment.status !== 'ACTIVE' && enrollment.status !== 'COMPLETED') {
  throw new ForbiddenException('Enrollment is not active');
}
const lesson = await this.prisma.lesson.findFirst({
  where: { id: createDto.lesson_id, Season: { course_id: enrollment.course_id } },
  select: { id: true },
});
if (!lesson) throw new BadRequestException('Lesson does not belong to enrolled course');
```

---

### STU-37 — `updateEnrollmentProgress` auto-transitions to COMPLETED without integrity check
**Severity:** MEDIUM (becomes HIGH once a `/certificates` issuance endpoint exists)
**File:** [progress.service.ts:357-404](Backend/src/progress/progress.service.ts#L357-L404)

The helper sets `enrollment.status = COMPLETED` and `completed_at = now()` when `progressPercent === 100` (line 397-400). Combined with STU-31 (no-payment enrollment) and STU-36 (no enrollment-status check on progress writes), a student can:
1. Self-enrol in a $500 paid course (STU-31).
2. POST `/progress` for each lesson_id with `status: COMPLETED` (STU-36 — no cross-course check).
3. `Enrollment.status` becomes COMPLETED.

Today this is just a vanity badge. **However**, the schema has `Course.is_certificate Boolean` and a `Certificate` table; the moment someone wires `POST /certificates/issue` (or a cron job that auto-issues), this becomes counterfeit-credential issuance.

**Patch sketch:** Before transitioning `COMPLETED`, verify:
```ts
if (totalLessons > 0 && completedLessons === totalLessons) {
  // Re-verify each Progress.profile_id === enrollment.profile_id AND lesson belongs to course
  const valid = await this.prisma.progress.count({
    where: {
      enrollment_id: enrollmentId,
      profile_id: enrollment.profile_id,
      status: 'COMPLETED',
      Lesson: { Season: { course_id: enrollment.course_id } },
    },
  });
  if (valid !== totalLessons) return; // do not auto-complete
}
```
Also: when (if) the certificate service is built, it must re-verify a PAID payment exists for the course and that `enrollment.refunded_at === null`.

---

### STU-38 — Assignment submission allows re-submit after grading (silently resets to SUBMITTED)
**Severity:** MEDIUM
**File:** [assignments.service.ts:152-190](Backend/src/assignments/assignments.service.ts#L152-L190)

`submitAssignment` uses `prisma.assignmentSubmission.upsert` keyed on `(assignment_id, profile_id)`. If the submission was already `GRADED` (score set, graded_by set, graded_at set), the `update` branch overwrites `content` / `file_url` and sets `status = SUBMITTED`, `submitted_at = now()`. It does **not** clear `score` / `graded_at` / `graded_by` / `feedback`, so the row becomes an inconsistent mix: new content, old grade. A student can also submit work, get a poor grade, then overwrite with the rubric/answer key (if anything leaked via STU-39) to re-attempt — but without clearing the grade, the gradebook still shows the original score against the rewritten content, which is also bad for academic-integrity auditing.

**Patch sketch:** Block re-submit after grading:
```ts
const existing = await this.prisma.assignmentSubmission.findUnique({
  where: { assignment_id_profile_id: { assignment_id: dto.assignment_id, profile_id: profile.id } },
});
if (existing?.status === 'GRADED') {
  throw new ForbiddenException('Cannot edit a graded submission');
}
```
Or: keep submissions append-only (new row per attempt).

---

### STU-39 — `getAssignmentById` returns the full Assignment row, but Assignment has no separate "rubric / answer key" column — informational
**Severity:** LOW (informational)
**Files:** [assignments.service.ts:136-150](Backend/src/assignments/assignments.service.ts#L136-L150), [schema.prisma:1616-1630](Backend/prisma/schema.prisma#L1616-L1630)

The current `Assignment` schema only has `title`, `description`, `due_date`, `max_score`, `is_required`. There is no `answer_key` / `rubric` column, so the "answer key leak" question is moot today. **But the controller returns the entire row to STUDENTs** ([assignments.controller.ts:58-67](Backend/src/assignments/assignments.controller.ts#L58-L67)), and teachers can put rubric content in `description`. Be aware: any future migration that adds a `rubric` / `answer_key` field needs to be filtered out for STUDENT callers.

**Patch sketch (preventive):** Use a `Prisma.validator` to centralize the student-visible field list, e.g. `assignmentStudentSelect = { id, title, description, due_date, max_score, is_required }`. When the rubric column lands, exclude it from this select.

---

### STU-40 — Students can read other students' submission stats via `GET /assignments/:id` `_count`
**Severity:** LOW
**File:** [assignments.service.ts:141-143](Backend/src/assignments/assignments.service.ts#L141-L143)

`include: { _count: { select: { Submission: true } } }` returns to STUDENTs how many peers have submitted. Minor information leak. Strip `_count` from the student branch.

---

### STU-41 — `student-lesson-access.service.upsertAccess` accepts admin (cross-academy) for any lesson; `getAccessList` reads `request.academyId`
**Severity:** MEDIUM (inherits CRIT-1)
**File:** [student-lesson-access.service.ts:47-54, 84](Backend/src/student-lesson-access/student-lesson-access.service.ts#L47-L54)

The check `if (role !== UserRole.ADMIN && lesson.Season.Course.academy_id !== academyId)` is correct in shape, but `academyId` comes from `currentProfile.academy_id` (good — DB-driven, not header-driven). However `getAccessList` and friends still rely on the same `academyId`, which is safe here because it's loaded from the DB profile. **Exception:** the list-access query uses `where.Lesson = { Season: { Course: { academy_id: academyId } } }` (line 97), and `academyId` is again the DB-loaded value. This service is one of the few that actually does the right thing — flagged only for review-confirmation.

**Note:** the controller decorator `@Roles(ROLES.STUDENT)` on the LIST endpoint ([student-lesson-access.controller.ts:30](Backend/src/student-lesson-access/student-lesson-access.controller.ts#L30)) is fine because the service forces `where.profile_id = currentProfileId` for STUDENT (line 90-91). Good.

---

## SECTION 4 — Specific Question Answers

| # | Question | Verdict |
|---|---|---|
| 1 | Student cross-academy self-enroll via `course_id`? | The service does scope `course.academy_id === currentAcademyId` (line 53-54), so a *direct* cross-academy enrollment is blocked **at the service layer**. However, once CRIT-1 (header spoofing) is in play, `currentAcademyId` is wrong, and the check passes for any academy. Compounded with STU-31, this is exploitable. |
| 2 | Enrollment without payment? | **Yes — trivially.** `payment_id` is optional; `is_free` is never read from the Course row; payment status / amount never verified. See STU-31. |
| 3 | Cross-profile progress tampering? | `createProgress` / `updateProgress` *do* enforce `profile_id === currentProfileId` (line 35, 320). Direct progress tampering is blocked. **However** a student can self-issue Progress for any lesson belonging to *their own* enrollments, and via STU-31 they can manufacture an enrollment for free. So self-marking-complete on a paid course is reachable via the enrollment hole, not a progress hole. |
| 4 | Direct lesson-detail paywall bypass? | **Yes — anonymous.** STU-30. The `@Public()` decorator is the headline. No enrollment check, no `is_free` check, no academy check. |
| 5 | Are lesson media URLs signed/short-lived? | **No.** STU-32. `Video.publicUrl` is stored at upload time and reused per request. Default `getSignedUrl` expiry is 15 min, but the URL is *not regenerated*, so after 15m the stored URL is dead and AWS returns 403 — meaning either (a) the bucket is public-ACL (most likely, since `is_public: true` is the upload default and `resolveStorageObjectAclParam()` is the centralized ACL helper — verify it sets `public-read`) and the URL is effectively immortal, or (b) lesson playback is broken in production after 15m. Either is bad. |
| 6 | Assignment submission integrity | (a) Submit on behalf of another student: blocked — `profile_id` is forced to `profile.id` in the service (line 180). Good. (b) Edit after graded: **yes**, see STU-38. (c) View peer submissions: blocked — `where.profile_id = profile.id` for STUDENT (line 238-239). Good. (d) Read rubric / answer key: no separate field today; informational LOW (STU-39). |
| 7 | `isAdminProfile` short-circuit safety | Today every enrollments-controller route is behind `JwtAuthGuard`, so `isAdminProfile` is reliably set. Risk is operational, not current: if any future controller adds `@Public()` and reaches an `isAdminProfile`-reading service method, the flag is `undefined`, the code falls through to load by `currentProfileId` (which may also be undefined), and `findFirst({ id: undefined })` is a known Prisma footgun. STU-33. |
| 8 | Course-completion / Certificate side-effects | There is **no certificate-issuance service** in the codebase today (`grep -r Certificate Backend/src` returns only `courses.service.ts` `is_certificate` reads and the webhook guard). The schema is provisioned but no controller writes `Certificate` rows. So today, the worst that happens on auto-completion is `enrollment.status = COMPLETED` (STU-37) — a vanity flag. **The moment** a certificates endpoint is added, STU-31 + STU-36 + STU-37 chain into counterfeit-certificate issuance. |

---

## SECTION 5 — Smoke-Test Reproducers

```bash
# STU-30 — read any lesson's media, no auth
curl https://api.../lessons/<any-lesson-id>   # returns Video.publicUrl, Audio.publicUrl, ...

# STU-31 — self-enroll in a paid course with no payment
curl -X POST -H "Cookie: jwt=<STUDENT-TOKEN>" -H "Content-Type: application/json" \
  -d '{"course_id":<paid-course-id>,"profile_id":<my-profile-id>}' \
  https://api.../enrollments
# Expect 201 with enrollment.status=ACTIVE

# STU-31 chain — then mark complete and trigger COMPLETED status
for L in $(curl -s "https://api.../lessons?course_id=<paid-course-id>" | jq -r '.data[].id'); do
  curl -X POST -H "Cookie: jwt=<STUDENT-TOKEN>" -H "Content-Type: application/json" \
    -d "{\"enrollment_id\":<id>,\"lesson_id\":$L,\"status\":\"COMPLETED\"}" \
    https://api.../progress
done

# STU-32 — leak media URL, share with non-student
URL=$(curl -s -H "Cookie: jwt=<STUDENT>" https://api.../lessons/<id> | jq -r '.data.Video.publicUrl')
curl -o stolen.mp4 "$URL"   # no auth needed if ACL is public

# STU-34 — manager inflates academy revenue
curl -X POST -H "Cookie: jwt=<MANAGER>" -H "Content-Type: application/json" \
  -d '{"course_id":<id>,"profile_id":<student>,"paid_amount":99999999}' \
  https://api.../enrollments/manual

# STU-38 — edit graded submission
curl -X POST -H "Cookie: jwt=<STUDENT>" -d '{"assignment_id":<id>,"enrollment_id":<id>,"content":"new"}' \
  https://api.../assignments/submit
# Re-run after teacher grades; status resets to SUBMITTED, score stays
```

---

## SECTION 6 — Remediation Order

| Order | Item | Effort | Why first |
|---|---|---|---|
| 1 | **STU-30** — drop `@Public()` from `GET /lessons/:id`; add enrollment + is_free + is_published + academy gate | 0.5 day | Single biggest leak; anonymous |
| 2 | **STU-31** — require PAID payment unless `course.is_free`; force `profile_id = currentProfileId` for STUDENT | 0.5 day | Revenue bypass; chains into everything below |
| 3 | **STU-32** — switch to private S3 ACL + per-request signed URLs (or a `/stream/:id` redirect endpoint) | 1 day | Stored URL piracy survives session expiry |
| 4 | **STU-36/37** — cross-course progress check + non-trivial COMPLETED gating | 0.5 day | Pre-emptively closes the certificate-issuance attack |
| 5 | **STU-34** — bound and idempotency-key `manualEnroll.paid_amount` | 0.5 day | Financial-reporting integrity |
| 6 | **STU-38** — block re-submit after GRADED | 0.5 day | Academic integrity |
| 7 | **STU-33/35** — purge `request.academyId` reads in this slice; derive from DB profile | 0.5 day | Transitively closes once CRIT-1/2/3 land |
| 8 | **STU-39/40** — preventive `student-safe` select projections for assignments | 0.25 day | Cheap hardening |

Items 1, 2, 3 are independent and can ship in parallel as three small PRs.

---

## Appendix — Files reviewed for this slice

- [enrollments.service.ts](Backend/src/enrollments/enrollments.service.ts) (740 lines)
- [enrollments.controller.ts](Backend/src/enrollments/enrollments.controller.ts)
- [enrollments/dto/enrollment.dto.ts](Backend/src/enrollments/dto/enrollment.dto.ts)
- [progress.service.ts](Backend/src/progress/progress.service.ts)
- [progress.controller.ts](Backend/src/progress/progress.controller.ts)
- [progress/dto/progress.dto.ts](Backend/src/progress/dto/progress.dto.ts)
- [student-lesson-access.service.ts](Backend/src/student-lesson-access/student-lesson-access.service.ts)
- [student-lesson-access.controller.ts](Backend/src/student-lesson-access/student-lesson-access.controller.ts)
- [assignments.service.ts](Backend/src/assignments/assignments.service.ts)
- [assignments.controller.ts](Backend/src/assignments/assignments.controller.ts)
- [assignments/dto/assignment.dto.ts](Backend/src/assignments/dto/assignment.dto.ts)
- [lessons.service.ts](Backend/src/lessons/lessons.service.ts) lines 28-324 only
- [lessons.controller.ts](Backend/src/lessons/lessons.controller.ts)
- [videos.service.ts](Backend/src/videos/videos.service.ts) lines 1-240 (URL signing path only)
- [schema.prisma](Backend/prisma/schema.prisma) — Course, Enrollment, Progress, Assignment, AssignmentSubmission, Certificate, Video models

Out of scope (deferred): `videos.service.ts` stream endpoint, `courses.service.ts` (`is_certificate` read paths), order-to-enrollment side-effect in `orders.service.ts`, `cart.service.ts`.
