# Quiz, Assessment & Feedback Module — Technical Design (v1 MVP)

> Step 3 of the build workflow. Scenarios live in `docs/production/DEPLOY-READINESS-CHECKLIST.md` §5.19. §1–§7 describe the v1 MVP; **§8 (Quiz v2) supersedes the rules it changes**: question bank + random draw, retakes, pass-to-continue gates, final exam + auto-issued certificate, session quizzes, MCQ-only authoring. Still out of scope: AI grading, proctoring, timers.

## 1. What already exists (reused, not rebuilt)

- **Homework** — `Backend/src/assignments` + models `Assignment` (1:1 lesson) and `AssignmentSubmission` (score/feedback/`SubmissionStatus`, idempotent upsert, grading). Untouched except a new `DiscussionThread?` back-relation.
- **`feedback`** lives on the submission/attempt row — **no separate `Feedback` model** (locked decision).
- **Access** — canonical `LessonAccessService.canAccess(lessonId)` in `CommonModule`. Every student quiz action gates through it (enrollment / drip / `available_at` / soft-delete all reused).
- **Course Q&A** (`CourseQnA`) is course-level and unrelated to attempt-scoped discussion threads.

## 2. New data model (Prisma)

Conventions matched: `cuid` PK + `uuid` column, `created_at`/`updated_at`, cascade delete (no soft-delete on assessment rows), ownership via `Lesson → Course.academy_id` (direct `Course` relation).

```
enum QuizQuestionType { MULTIPLE_CHOICE  TRUE_FALSE  SHORT_TEXT }
enum QuizAttemptStatus { IN_PROGRESS  PENDING_REVIEW  GRADED }

Quiz             id, lesson_id @unique, title, description?, passing_score(Int=0),
                 is_published(Bool=false), Question[], Attempt[]
QuizQuestion     id, quiz_id, type, prompt, points(Int=1), order(Int),
                 correct_boolean(Bool?)  // TRUE_FALSE key only
                 Option[], Answer[]
QuizQuestionOption id, question_id, text, is_correct(Bool), order(Int)  // MCQ only
QuizAttempt      id, quiz_id, profile_id, status, score(Int=0), max_score(Int),
                 passed(Bool?), feedback?, submitted_at?, graded_at?, graded_by?
                 @@unique([quiz_id, profile_id])   // one attempt per student (no retakes v1)
QuizAnswer       id, attempt_id, question_id, selected_option_id?, answer_boolean?,
                 answer_text?, is_correct(Bool?), awarded_points(Int=0)
                 @@unique([attempt_id, question_id])
DiscussionThread id, attempt_id? @unique, submission_id? @unique, Message[]
                 // exactly one parent (CHECK + service guard)
DiscussionMessage id, thread_id, profile_id, body, created_at
```

Back-relations added: `Lesson.Quiz Quiz?`, `Profile` (attempts, graded-attempts, messages), `AssignmentSubmission.DiscussionThread DiscussionThread?`.

## 3. API

All under `JwtAuthGuard + RolesGuard`, response envelope `{ message, status, data }`, academy from token.

**Quiz authoring (TEACHER+)** — `POST /quizzes`, `PATCH /quizzes/:id`, `POST /quizzes/:id/questions`, `PATCH /questions/:id`, `PATCH /quizzes/:id/questions/reorder`, `DELETE /questions/:id`, `POST /quizzes/:id/publish` (+ unpublish).

**Quiz taking (STUDENT)** — `GET /lessons/:lessonId/quiz` (answer-key stripped), `POST /quizzes/:id/attempt` (start/resume), `PATCH /attempts/:id/answers` (save draft), `POST /attempts/:id/submit` (auto-grade), `GET /attempts/:id` (own result).

**Grading (TEACHER+)** — `GET /quizzes/:id/attempts`, `PATCH /attempts/:id/answers/:answerId/grade` (short-text manual), `POST /attempts/:id/review` (finalize).

**Discussion (contextual)** — `GET /threads/:id`, `POST /threads/message` (body carries `attempt_id` XOR `submission_id`), lazily creating the thread.

## 4. Grading logic (server-authoritative)

- On submit: MCQ → `is_correct = (selected_option.is_correct)`; T/F → `answer_boolean === correct_boolean`; `awarded_points = is_correct ? question.points : 0`. Short-text → `is_correct=null`, `awarded_points=0`, left for review.
- `max_score` = Σ question.points (snapshot at submit). Attempt `status = GRADED` if no short-text, else `PENDING_REVIEW`.
- On review: each short-text `awarded_points` set by teacher (≤ question.points); when none remain ungraded → `status=GRADED`, `score=Σ awarded`, `passed = score >= passing_score`.
- **Client never sends score/passed/answer-key** — all recomputed; student-facing question payload omits `is_correct`/`correct_boolean`.

## 5. UI (reuse shadcn/Radix/Tailwind; RTL-safe)

- **AdminPanel**: Quiz Builder (`/quizzes/...`), Grading/Review screen (attempt list → short-text scoring + `<DiscussionThread/>`).
- **edusphere**: Quiz Taking (one question per type renderer), Quiz Results (auto score now, short-text after review) + `<DiscussionThread/>`.
- **Reusable `DiscussionThread`** component (message list + composer) shared by both review and result screens; per-app copy (mirrors the logger convention).

## 6. Test plan

`Backend/test/quiz-assessment.e2e-spec.ts` (`pnpm test:e2e:quiz`) — self-seeding, two academies, scoped JWT cookies, asserts real outcomes. Implements every §5.19 card incl. the corner-case block (publish guards, idempotent submit, cross-tenant, answer-key leak, score recompute, thread one-parent invariant, XSS-encoding boundary).

## 7. Risks / future

- One attempt per quiz (no retakes) — revisit if academies ask for practice mode.
- Editing a published quiz with attempts is **blocked** for structural changes (avoids retroactive re-grade) — fork/version is phase 2.
- File upload on assignments stays `file_url` string — real media upload phase 2.

## 8. Quiz v2 — bank, retakes, gates, final exam (2026-09)

**Why:** an academy uses quizzes to control progress and to certify, not only to score. Migration `20260927120000_quiz_bank_gates_retakes_certificate_rule`.

**Model changes**

- `Quiz`: one parent — `lesson_id` **or** `tutoring_session_id` (DB CHECK) — plus `course_id`, `pass_percent` (replaces points-based `passing_score`, backfilled rounding up), `questions_per_attempt` (null = all), `max_attempts` (null = unlimited), `is_required`, `is_final` (one per course, partial unique index).
- `QuizAttempt`: `attempt_number` + `question_ids` (the draw). Unique `(quiz, profile, attempt_number)`; partial unique = one `IN_PROGRESS` attempt per student. **Every attempt is kept** — the learning record grows, it is never overwritten.
- `Course.certificate_rule`: `FINAL_QUIZ` (all lessons finished + final exam passed) or `ALL_QUIZZES` (the v1 rule: lessons + every quiz + required assignments; default).
- `Certificate`: partial unique = one valid certificate per student per course.

**Rules**

- **Bank & draw.** Each attempt draws `questions_per_attempt` questions at random (`quiz-draw.ts`, Fisher–Yates on `crypto.randomInt`) and stores them. Grading and display read only the draw; the student meta endpoint never returns the bank. Answer rows are created at start, so submit only updates.
- **Retakes.** A failed student starts a new attempt (fresh draw) until `max_attempts`; a passed quiz cannot be retaken. A quiz counts as passed when **any** attempt passed.
- **Pass mark.** `score * 100 >= pass_percent * max_score` — a percent, because the drawn total differs per student.
- **Gates.** One rule (`common/services/quiz-gate.service.ts`): a required, published **lesson** quiz locks every published lesson after it in course order (season order, then lesson order). A season quiz is a `QUIZ` lesson at the end of a season, so it locks the next season; the final exam is a `QUIZ` lesson with `is_final`. Applied inside `LessonAccessService` for group / enrollment / subscription / tutoring access only — staff, a teacher's `StudentLessonAccess` override (the escape hatch for a stuck student) and free previews are never gated. A locked lesson answers `403 { code: 'QUIZ_REQUIRED', quiz_id, quiz_lesson_id, quiz_title }`; `GET /courses/:id/quiz-gates` lists them for the player rail.
- **Submit is claimed atomically.** The first write flips `IN_PROGRESS` → graded with `updateMany`; a concurrent loser rewrites identical grades and skips the side effects (lesson completion, certificate).
- **Certificates auto-issue** (`certificate-auto-issue.service.ts`) when the course rule is met — after a passed quiz, a graded lesson assignment, or the enrollment reaching 100%. Manual issue by the teacher shares the same writer and remains as a fallback.
- **Session quiz.** A quiz on one live-class meeting opens at `starts_at`, only for that class's members (or the 1:1 student). It does not count toward the certificate (different class groups have different meetings).
- **MCQ only for new questions.** Existing TRUE_FALSE / SHORT_TEXT rows still render and grade. A question that appears in any attempt is frozen; adding questions to the bank is always allowed.

**API added:** `GET /tutoring-sessions/:sessionId/quiz`, `GET /courses/:courseId/quiz-gates`; `POST /quizzes` accepts `tutoring_session_id` and the new settings.

**Tests:** `test/quiz-gating-bank.e2e-spec.ts` (bank draw, key stripping, gates, retakes + cap, override, season gate, final exam + concurrent submit → one certificate, session quiz window + membership, cross-tenant, MCQ-only) — `pnpm test:e2e:quiz` runs both quiz suites. Browser journeys: edusphere `e2e/journeys/student-quiz-gate.spec.ts`, AdminPanel `e2e/journeys/teacher-quiz-builder.spec.ts` (seeded by `pnpm e2e:seed`).

