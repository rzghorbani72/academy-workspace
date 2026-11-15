# Patch Sprint — What Changed

**Date:** 2026-05-19
**Scope:** All hot-fix patches landed in this session against the findings in the 7 audit reports.
**Pre-existing typecheck baseline noise** (`*.spec.ts` mismatches, `bootstrap/startup-provisioning.service.ts` rootDir) was **not** introduced by these patches — confirmed via `tsc --noEmit` filtered output.

---

## Foundation (Wave 1)

| ID | File | Change |
|---|---|---|
| CRIT-21 | [auth.service.ts:904-913](Backend/src/auth/auth.service.ts#L904-L913) | Removed auto-create of AdminProfile in `adminLogin`. Missing AdminProfile → 401. Removes the trivial-platform-takeover chain. |
| CRIT-21 | [auth.service.ts:34-43](Backend/src/auth/auth.service.ts#L34-L43) | Dropped unused `UserProfileService` injection + import after the auto-create branch was removed. |
| CRIT-1/2/3 | [store-header.middleware.ts](Backend/src/middleware/store-header.middleware.ts) | Purged `X-Academy-ID` header, `?academy_id` query, and first-path-segment writes to `req.academyId`. Kept `academySlug` resolution only. |
| CRIT-1/2/3 | [jwt-auth.guard.ts:94-105](Backend/src/auth/jwt-auth.guard.ts#L94-L105) | Token-derived `academyId` is now authoritative for non-admin sessions — overwrites any middleware-set value. Admin tokens (`academyId === 0`) still allow `DomainResolverMiddleware` Host-based context. |
| CRIT-1/2/3 | [jwt-parser.middleware.ts:22-44](Backend/src/middleware/jwt-parser.middleware.ts#L22-L44) | Same token-authoritativeness applied to the parallel cookie-decode path. Also propagates `isAdminProfile` for `@Public()` routes. |

## User & Profile Surface (Wave 2)

| ID | File | Change |
|---|---|---|
| USR-1 | [users.controller.ts](Backend/src/users/users.controller.ts) | Added `@Roles(MANAGER)` to `findAll`, `findStudents`, `findTeachers`, `findOne`, `findOneDetails`, `update`; `@Roles(ADMIN)` to `findManagers` and `remove`. |
| USR-2 | [users.service.ts:437-528](Backend/src/users/users.service.ts#L437-L528) | `findAllGroupedByRole` now pins non-admin callers to their DB-resolved `academy_id`; admin can supply or omit. |
| USR-3 | [auth.service.ts:957-974](Backend/src/auth/auth.service.ts#L957-L974) | Public `register()` forces `role = STUDENT` and strips academy-creation fields (`store_name`/`store_slug`/`store_description`/`teacher_request*`). |
| USR-17 | [users.service.ts:1255-1259](Backend/src/users/users.service.ts#L1255-L1259) | `changeUserRole` rejects `role === ADMIN`; ADMIN identity stays in AdminProfile. |
| USR-5 | [profiles.service.ts:246-252](Backend/src/profiles/profiles.service.ts#L246-L252) | `profiles.changeRole` rejects `role === 'ADMIN'` server-side regardless of any DB trigger. |
| USR-20 | [users/dto/update-user.dto.ts](Backend/src/users/dto/update-user.dto.ts) | Stripped `email_confirmed` / `phone_confirmed` from `UpdateUserDto`. Confirmation now flows only via OTP-backed `UserProfileService` paths. |

## Payment Integrity (Wave 3)

| ID | File | Change |
|---|---|---|
| PAY-3 | [gateway-response.controller.ts:138-141](Backend/src/payments/gateway-response.controller.ts#L138-L141) | `POST /gateway-responses/process/:paymentId/:gatewayName` now requires `@Roles(ADMIN)`. Closes the auth-only "mark any Payment PAID" path. |
| PAY-6 | [payments/dto/payment.dto.ts](Backend/src/payments/dto/payment.dto.ts) | Removed `status` from `CreatePaymentDto`. Status transitions to PAID/FAILED must come from the gateway verify path. |
| PAY-6 | [payments.service.ts:117](Backend/src/payments/payments.service.ts#L117) | Service now forces `status: PENDING` regardless of input. |
| FIN-1 | [payments.controller.ts:44-47](Backend/src/payments/payments.controller.ts#L44-L47) | `POST /payments` tightened to `@Roles(ADMIN)`. Manual offline-payment recording is admin-only; gateway flows continue via `/payments/checkout`. |

## Content & Access (Wave 4)

| ID | File | Change |
|---|---|---|
| STU-30 | [lessons.controller.ts:36-50](Backend/src/lessons/lessons.controller.ts#L36-L50) | Dropped `@Public()` from `GET /lessons` and `GET /lessons/:id`. |
| STU-30 | [lessons.service.ts:94-145](Backend/src/lessons/lessons.service.ts#L94-L145) | Added `canAccessLessonMedia` — admin, in-academy staff, free-preview on published course, or active/completed enrollment. `findOne` now 404s for unauthorized callers. |
| STU-31 | [enrollments.service.ts:25-145](Backend/src/enrollments/enrollments.service.ts#L25-L145) | Students may only self-enroll. Paid courses require a `PAID` Payment row for `(profile_id, course_id)`. Client-supplied `status`/`progress_percent` ignored for STUDENT. |
| CNT-18 | [Files/files.service.ts:434-440](Backend/src/Files/files.service.ts#L434-L440), [videos.service.ts:486-495 & 508-520](Backend/src/videos/videos.service.ts#L486-L520), [Audio/audios.service.ts:424-433 & 447-462](Backend/src/Audio/audios.service.ts#L424-L462), [images.service.ts:367-390 & 496-518 & 591-606](Backend/src/images/images.service.ts) | Every media stream/fetch endpoint now requires `is_public: true` and `deleted_at: null`. Anonymous bulk content exfil closed. |

## Cross-Tenant Hardening (Wave 5)

| ID | File | Change |
|---|---|---|
| USR-11 | [auth.service.ts:990-1023](Backend/src/auth/auth.service.ts#L990-L1023) | `changeProfilePassword` now resolves the caller's `user_id` from their session profile and requires the target Profile to belong to the same User. |
| CRIT-11 | [lessons.service.ts:109-150](Backend/src/lessons/lessons.service.ts#L109-L150) | Added `loadLessonForMutation` (admin/in-academy-staff gate) + `assertSeasonWritable`. |
| CRIT-11 | [lessons.service.ts](Backend/src/lessons/lessons.service.ts) | `update`, `remove`, `publish`, `unpublish` now call `loadLessonForMutation(id)` before mutating. Closes the "any teacher can delete any lesson by ID" bug. |
| CRIT-12 | [lessons.service.ts:194](Backend/src/lessons/lessons.service.ts#L194) | `create` calls `assertSeasonWritable(season_id)`. Closes cross-academy season planting. |
| CNT-1 | [seasons.service.ts:20-37](Backend/src/seasons/seasons.service.ts#L20-L37) | `seasons.create` verifies parent course is in caller's academy / is admin. |
| CNT-7 | [products.service.ts:53-83](Backend/src/products/products.service.ts#L53-L83) | `products.create` verifies `category_id`, `cover_id`, and every `course_ids[i]` belong to caller's academy (categories may be platform-wide). |

## Dead Code (Wave 6)

| ID | File | Change |
|---|---|---|
| CRIT-5 | `Backend/src/common/guards/resource-access.guard.ts` | **Deleted.** Was imported nowhere and `canActivate` returned `true` regardless. |

---

## Verification

- `npx tsc --noEmit` produces zero errors from the patched files (only pre-existing baseline issues in `*.spec.ts` and `bootstrap/startup-provisioning.service.ts`, unrelated).
- No runtime / integration tests were executed in this sprint. Recommend running the existing test suite + adding the reproducer-derived tests from each report's "Test Scenarios" section before deploying.

---

## What's *not* fixed in this sprint (deferred)

These items require schema migrations, larger refactors, or product-side decisions and so were not landed:

| ID | Why deferred |
|---|---|
| CRIT-13 | `Order.academy_id` column add + backfill — schema migration; product decision on cross-academy orders. |
| HIGH-25 | `tokens_invalidated_after` column + 15-min access tokens — schema migration + frontend refresh-flow tweaks. |
| HIGH-22 | `role-management.service.ts` cross-academy manager check — partial: `users.service.changeUserRole` already correctly scoped via `currentAcademyId`; the separate `role-management.service.ts` endpoints (not currently wired to controllers per my grep) deferred. |
| FIN-3 / FIN-15 | `AcademySettlement` model + `prisma.$transaction` settle flow — schema work. |
| FIN-8 | `PaymentSettlement` model — schema work. |
| PAY-1 / PAY-2 | Wire `WebhookGuard` to every `/webhook/*` route + provision per-gateway HMAC secrets — needs ops/env coordination. |
| PAY-9 / PAY-8 | `prisma.$transaction({ isolationLevel: 'Serializable' })` for `createOrder` and discount usage_count — careful change; recommend a dedicated PR. |
| PAY-12 | Discount-code academy scoping — needs `course → academy` resolution at validate-time; one-day change. |
| STU-32 | Signed S3 URLs / private-ACL — storage-config + frontend coupling. |
| FE-1 | Frontend academy-switch UX — requires new `POST /auth/switch-academy` backend endpoint. |
| SUPPORT role | Schema change (`AdminProfile.kind` enum) + `@OnlyExactRole()` decorator + financial controller gates. |

Each deferred item has a dedicated section in its corresponding report.

---

## How to verify the most important patches in production

```bash
# CRIT-21 — admin auto-create blocked
curl -X POST -d '{"email":"student@example.com","phone_number":"+1...","password":"x"}' \
  https://api.../auth/admin/login
# Expect 401; then check no AdminProfile row was created.

# CRIT-1 — header spoof rejected
curl -H "Cookie: jwt=<STUDENT-TOKEN>" -H "X-Academy-ID: 999" \
  https://api.../courses
# Expect courses scoped to STUDENT's own academy, not academy 999.

# PAY-3 — auth'd non-admin cannot mark Payment PAID
curl -X POST -H "Cookie: jwt=<STUDENT-TOKEN>" -d '{"code":1}' \
  https://api.../gateway-responses/process/1/PayPing
# Expect 403.

# PAY-6 — TEACHER cannot mint PAID Payment via POST /payments
curl -X POST -H "Cookie: jwt=<TEACHER-TOKEN>" \
  -d '{"course_id":1,"profile_id":1,"amount":0,"payment_method":"OFFLINE","status":"PAID"}' \
  https://api.../payments
# Expect 403 (now ADMIN-only) — even if accepted, status field is stripped → PENDING.

# STU-30 — anonymous lesson read blocked
curl https://api.../lessons/1
# Expect 401 (was 200 with full media URLs).

# STU-31 — free-enrollment to paid course rejected
curl -X POST -H "Cookie: jwt=<STUDENT-TOKEN>" \
  -d '{"course_id":<paid-course>,"profile_id":<my-profile>}' \
  https://api.../enrollments
# Expect 403 "No completed payment found".

# USR-1 — student cannot dump all users
curl -H "Cookie: jwt=<STUDENT-TOKEN>" https://api.../users/students
# Expect 403 (was 200 with full PII dump across academies).
```
