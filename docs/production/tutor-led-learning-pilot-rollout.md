# Tutor-led learning — pilot rollout

## Goal

Release tutor-led learning (private tutoring, learning record, intervention ops) to selected academies on **mentoma.ir** first, with an explicit academy gate. Existing enrollments and assessments stay intact; the gate only controls **new** tutoring/ops staff tools.

## Pre-deploy checklist

1. Apply migration `20260710010000_add_tutor_led_learning` with `npx prisma migrate deploy` (local Postgres must be up).
2. Run `npx prisma generate`.
3. Confirm structured log events appear in Grafana filters:
   - `app=backend`, `category=learning_record`, `type=video_heartbeat`
   - `app=backend`, `category=ops`, `type=intervention_queue_built`
   - `app=backend`, `category=ops`, `type=intervention_note_created`
   - `app=backend`, `category=tutoring`, `type=engagement_activated` / `session_scheduled`
   - `app=backend`, `category=content_policy`, `type=download_policy_updated`
4. Confirm live-class reminder job still emits its heartbeat on every run.

## Academy gate

- Column: `Store.tutor_led_learning_enabled` (default **true**, same as enrollment / subscription / live).
- Toggle via existing academy features API (`GET/PATCH` academy features) with field `tutor_led_learning_enabled`.
- When OFF: staff tutoring create/schedule/ops-queue/intervention-note endpoints return 403. Student video heartbeats and student timeline/summary remain available so learning evidence is never blocked by the flag.
- When ON: managers/teachers can use AdminPanel `/learning/ops-queue` and `/tutoring`.

## Backfill (optional, idempotent)

Historical progress and graded work already live in `Progress`, `AssignmentSubmission`, and `QuizAttempt`. The learning timeline is append-only going forward (heartbeats, tutoring activation, intervention notes).

If a pilot academy needs a one-time timeline seed, insert `LearningActivity` rows with:

- `activity_type = PROGRESS_UPDATE` from existing `Progress` (one per profile/lesson, payload: `status`, `watch_time`, `source=backfill`)
- `activity_type = ASSIGNMENT_GRADE` / `QUIZ_ATTEMPT` from graded submissions/attempts (`source=backfill`)

Do **not** delete or rewrite source tables. Prefer a scripted insert with a unique payload marker so re-runs skip already-backfilled rows.

## Pilot success metrics

Track per pilot academy for 2–4 weeks:

| Metric | Why it matters |
| --- | --- |
| Tutor response time on unanswered threads | Ops queue usefulness |
| Grading turnaround (submit → grade) | Overdue queue pressure |
| Assignment completion rate | Learning ops impact |
| Tutoring attendance / no-show rate | Session quality |
| Private tutoring renewal / re-engagement | Revenue + retention |
| Intervention notes with follow-up completed | Manager discipline |

## Smoke test (per pilot academy)

1. Confirm `tutor_led_learning_enabled` is on (default); turn off only to smoke-test the gate.
2. Create engagement → schedule session → mark attendance.
3. Open ops queue: confirm overdue / inactive / low-score / missed / unanswered buckets load.
4. Save an intervention note with follow-up date; confirm it appears on the student timeline.
5. Student plays a video lesson; confirm heartbeat increments summary `video_heartbeats`.
6. Disable the gate; confirm staff tutoring/ops create paths return 403 while existing enrollments still work.

## Rollback

1. Set `tutor_led_learning_enabled = false` for the academy (stops new staff ops/tutoring writes).
2. Do **not** drop learning tables — learning evidence must remain durable.
3. If a bad migration deploy is the issue, restore from DB backup; the migration is additive only (no DROP of existing product data).
