# Student & teacher journey tests

Module specs prove each part works alone. **Journey specs prove the parts work
together**: a student buys, learns, is graded, and keeps the record; a teacher
runs the class and grades. There are two layers.

## 1. API journeys (Backend, Jest)

`Backend/test/journeys/` — each file is one person's full path through the API.

| Spec | What it walks through |
| --- | --- |
| `offline-course` | catalog → checkout (stub bank) → owns course → lesson + video ticket → drip lock/unlock → watch → progress → review gate → other academy blocked |
| `offline-assessment` | quiz (no answer keys, one attempt) → homework (fix before grading) → teacher grade + feedback → submission chat + notification → lesson Q&A → certificate + public verify → learning record |
| `subscription-student` | academy subscription → lessons + video → progress + homework saved → expiry closes lessons, grade kept |
| `group-class` | public class list → hold + pay → waits for minimum → starts → room: no link before window, Skyroom login inside (only teacher moderates) → class / session / private chat → topic + attendance + recording → late homework graded → term ends: link gone, history kept |
| `one-to-one` | pay 1:1 → tutor books (no double booking) → reschedule → signed link in window → private chat → attendance + topic → class request → lifecycle tick completes it |
| `live-lesson` | lesson live class: link only in window → join redirect to signed room → attendance once → teacher roster → recording-only purchase can't join |

Shared helpers: `test/helpers/academy-fixtures.ts` (cast, courses, lessons,
quiz, cleanup), `payment-fixtures.ts` (stub BitPay rail + `buy`),
`live-fixtures.ts` (group classes, meeting window).
`closeCast` removes every row of the test academies.

```bash
cd Backend
pnpm test:e2e:journeys      # writes to DATABASE_URL — make sure it is local
```

## 2. Browser journeys (Playwright)

Real UI, real API. They run against one fixed academy made by a seed.

| App | Spec | Covers |
| --- | --- | --- |
| edusphere | `e2e/journeys/student-offline.spec.ts` | login → my courses → lesson → pass quiz → hand in homework → my assignments |
| edusphere | `e2e/journeys/student-live-class.spec.ts` | login → my classes → live room shows the Skyroom join link → class chat message |
| AdminPanel | `e2e/journeys/teacher-classroom.spec.ts` | teacher grades a submission → class page shows roster + join link |

```bash
# 1. API on :3000, edusphere on :5000, AdminPanel on :4000
# 2. Seed (safe to re-run; resets the quiz, homework and meeting time)
cd Backend && pnpm -s e2e:seed | grep '^E2E_' > /tmp/e2e.env
set -a && . /tmp/e2e.env && set +a
# 3. Run
cd ../edusphere  && E2E_BACKEND=1 pnpm exec playwright test e2e/journeys
cd ../AdminPanel && E2E_BACKEND=1 pnpm exec playwright test e2e/journeys
```

Re-seed before every browser run: the specs use up the open quiz, and the class
meeting is only joinable for about an hour after seeding.

### Gotchas

- The site finds the academy from the **URL path** (`/e2e-journeys/…`). The
  helper also sets the academy cookie, or the first page may load another academy.
- The platform keeps **2 sessions per person**. Each spec file uses its own
  person, and the teacher file runs its tests one after another.
- A profile with `phone_confirmed = false` is sent to the SMS-code step even
  with the right password. The seed confirms the phones.
- Course pages are cached for 60 s in edusphere; seed before starting it, or wait.

## Known gaps (found while writing these, not fixed)

- The learning timeline (`/learning-record/timeline`) only holds video
  heartbeats. Quiz attempts, submissions, grades and certificates are saved in
  their own tables but never appear in the timeline.
- Drip (`drip_days_after_enrollment`) is not applied to subscription students.
- A student whose term ended can still post in class chat until the nightly
  tick marks them COMPLETED (reading history stays open on purpose).
- `GET /courses/public/:id` with only `X-Academy-Slug` runs without a tenant
  context (500 in strict RLS mode); the site sends `X-Academy-ID` too.
- AdminPanel `/assignments` shows a "not enough access" toast for teachers, and
  the raw key `learningOperations.status.PENDING` for PENDING submissions.
