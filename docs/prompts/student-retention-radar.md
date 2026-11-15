# Prompt — Student Retention Radar ("We stop academies from losing students")

> Paste everything below the line into a new Claude Code session at the repo root (`/home/rayan/Develope/Academy`).
> Suggested start: `/orchestrate` then this prompt.

---

## Role

You are a senior fullstack engineer and startup co-founder for Mentoma (Academy Operating System).
Read `CLAUDE.md`, `Backend/CLAUDE.md`, `Backend/docs/project-context.md` and
`docs/business/mentoma-strategy-and-positioning.md` before you write code. Follow every rule in them
(strict TS, class-validator DTOs, cuid string ids, shared logger + log catalog, i18n, files < 200 lines,
changelog + version bump per touched repo, commit message per repo, no AI attribution in commits).

## Why we build this (business goal)

Pitch line: **"Mentoma tells the academy manager which students are about to quit — before they quit."**

- Every student who leaves = lost money for the academy. The manager is the buyer, so this speaks in their language.
- Only a system that runs the **operations** (attendance + homework + quizzes + payments + teachers in one place)
  can do this. Thinkific/Teachable can't. This makes the learning-data moat **visible**.
- The one number we need for investors: **3-month student retention** of academies that use the radar,
  and **"flagged → retained after action"** rate. The feature must produce this number, not just a screen.

Time box: **max ~2 weeks of work.** Rule-based, explainable. **No AI/ML, no auto-messages to students.**
If you feel the urge to add more signals, config flags or charts: stop, it's polish. Ship v1.

## What already exists — REUSE it, do not rebuild

- `Backend/src/learning-record/learning-record-ops.service.ts` → `getOpsQueue()` returns **separate lists**
  (overdue grading, inactivity, low assignment scores, missed tutoring classes, unanswered threads).
  It is a teacher work-queue, not a per-student risk view. It also calls `assertTutorLedEnabled`, so academies
  without tutor-led mode can't see it.
- `createInterventionNote()` in the same file stores a staff note as
  `LearningActivity` with `activity_type = INTERVENTION_NOTE`. Reuse this as the "manager took action" record.
- AdminPanel page: `AdminPanel/app/(protected)/learning/ops-queue/` (`ops-queue-view.tsx`,
  `ops-queue-intervention-form.tsx`). Reuse the intervention form.
- Data sources (check fields in `Backend/prisma/schema.prisma` before using them):
  - Inactivity: `Enrollment.last_accessed`, `Enrollment.progress_percent` (status `ACTIVE`)
  - Live attendance: `LiveSessionAttendance` (per occurrence) and `TutoringSessionAttendance` (`status = ABSENT`)
  - Homework: `AssignmentSubmission` (missing / late / low `score`)
  - Quizzes: `QuizAttempt.score / max_score`, `passed`
  - Money / renewal: `StudentSubscription.expires_at`, `PaymentPlanEnrollment.next_charge_at` + `status`,
    `TutoringEngagement.ends_at`
- Scoping helpers: `assignmentInCourse`, `profileRoleKind`, `LearningRecordSupportService.actor()/assertStaff()`.
- Cron rules: two pods run → use `@ExclusiveJob` (pg lock), and emit a heartbeat log on every run.

Run `graphify query "learning record ops queue intervention"` first to confirm this map is current.

## Scope v1

### 1. Pure risk scorer (Backend)

`Backend/src/learning-record/student-risk/student-risk.scorer.ts`: a **pure function**, no Prisma.
Input = one student's signal facts. Output = `{ score: 0–100, level: 'HIGH' | 'MEDIUM' | 'LOW', reasons: RiskReason[] }`.

`RiskReason` is a discriminated union (one variant per signal, carrying its facts for UI text), e.g.:

| Reason                | Rule (starting values, keep as `as const` constants in one file) | Weight |
| --------------------- | ---------------------------------------------------------------- | ------ |
| `INACTIVE`            | no access for ≥ 14 days                                          | 25     |
| `MISSED_CLASSES`      | ≥ 2 absences in the last 30 days (live + tutoring)               | 25     |
| `MISSING_HOMEWORK`    | ≥ 2 assignments past due with no submission (last 30 days)       | 15     |
| `FALLING_SCORES`      | last 2 graded results avg < 50% **or** dropped ≥ 20 points       | 15     |
| `RENEWAL_DUE`         | subscription / installment / engagement ends in ≤ 14 days        | 20     |

- `RENEWAL_DUE` alone is not risk; it **multiplies urgency**: only count it when at least one other reason exists.
- Level: HIGH ≥ 50, MEDIUM ≥ 30, else LOW (LOW is not shown).
- Unit-test the scorer with table-driven cases (each reason alone, combinations, renewal-only = no flag, boundaries).

### 2. Query service + endpoint (Backend)

- `student-risk.service.ts`: loads facts for students of the current academy in **a few batched queries**
  (group by `profile_id`, no N+1), calls the scorer, returns students sorted by score, top 100.
- Endpoint: `GET /learning-record/at-risk?course_id=&level=` with a validated DTO.
  Response row: student name, phone (staff-only), course(s), score, level, reasons, last intervention date.
  **Never return raw ids as labels**; ids only as keys.
- **Tenant isolation (Pillar 1):** every query filtered by `academy_id` from the JWT/CLS — never from the client.
- **Access control (Pillar 4):** manager/academy-admin see all students; TEACHER sees only students in their
  own courses / own tutoring engagements (mirror the `courseFilter` / `engagementScope` logic in `getOpsQueue`).
  Students → 403. Wire the RBAC permission grid like the other learning-record controllers
  (`@RequirePermission`), reseed after catalog edit, keep `rbac-wiring.spec` green.
- Do **not** gate this behind `assertTutorLedEnabled` — every academy needs it.
- Log `logger.ok('StudentRisk', 'RadarBuilt', { high, medium, total_scanned, duration_ms })`, run `pnpm log:catalog`.

### 3. Outcome tracking — the investor number

New table `StudentRiskFlag` (use the `prisma-migration` skill; `migrate dev` is broken):
`id, academy_id, profile_id, first_flagged_at, last_score, last_level, reasons (Json), intervened_at?,
resolved_at?, outcome ('RETAINED' | 'CHURNED' | null)`, unique open flag per `(academy_id, profile_id)`.

- Daily cron `student-risk-snapshot` (`@ExclusiveJob`): open/update flags for HIGH/MEDIUM students; when a student
  is no longer at risk for 14 days → `resolved_at` + `RETAINED`; when their enrollment/subscription/engagement
  ends and is not renewed within 14 days → `CHURNED`. Emit heartbeat `StudentRisk.SnapshotCompleted` every run.
- When an intervention note is created for a flagged student, set `intervened_at` (if empty).
- Endpoint `GET /learning-record/at-risk/summary`: last 90 days → flagged, intervened, retained, churned,
  retention-after-intervention %. This is the number for the manager **and** the pitch deck.
- Never delete flags (learning record = moat, Pillar 2).

### 4. AdminPanel UI

- **Dashboard card** "students at risk": count of HIGH + top 3 names with their main reason, link to the full page.
  Empty state when nobody is at risk ("all your students are on track") — this is also a reassurance moment.
- **Page** `app/(protected)/learning/at-risk/`: table (> 4 rows = table rule, use `components/shared/data-list`),
  columns: student, course, level badge, reasons as short badges, renewal date, last action.
  Row action: "log action" → reuse `ops-queue-intervention-form`. Filter by course and level.
- Summary strip at top: retained-after-action % for last 90 days.
- All text via i18n keys (fa first, also en/ar/tr files), RTL logical classes (start/end), one Persian number
  formatter, shadcn primitives, existing design-system components (SectionCard, Badge, Note).
- Locked fa vocabulary: student = دانشجو.
- Add a sidebar entry under the learning section for managers and teachers.

### 5. Tests (must pass before done)

- Unit: scorer table tests; service fact-mapping test with a mocked Prisma.
- E2E (shared `Backend/test/helpers/harness.ts`; actors must accept legal docs):
  - Academy A manager never sees academy B students (tenant isolation).
  - Teacher sees only own-course students; student gets 403.
  - A student with 2 absences + 15 days inactive appears as HIGH with both reasons.
  - Snapshot job: flag opens → intervention sets `intervened_at` → recovery marks `RETAINED`.
- Run `pnpm test:e2e:pillars` at the end.

## Out of scope (say no)

AI predictions, auto SMS/email to students, parent reports, per-academy weight settings, charts/history graphs,
edusphere (student-side) changes. Put ideas in the backlog section of the PR summary, don't build them.

## Done checklist

- [ ] Scorer + service + endpoints + snapshot cron + migration reviewed (SQL read before deploy)
- [ ] Tenant + role e2e tests green, `rbac-wiring.spec` green, `pnpm test:e2e:pillars` green
- [ ] `pnpm log:catalog:check` green, heartbeat present
- [ ] AdminPanel card + page, fa/en/ar/tr keys, RTL checked in browser
- [ ] `Backend/docs/ARCHITECTURE.md` + `docs/ONBOARDING.md` updated (schema + new module part)
- [ ] CHANGELOG + **minor** version bump in Backend and AdminPanel
- [ ] `graphify update .`
- [ ] Final reply: what was built in simple English, the thinking in **bold**, and one brief commit message per repo
