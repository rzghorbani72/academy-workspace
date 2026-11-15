# Course Access Paths

> How a student comes to hold access to a course, which path to use for which
> product, and which one costs a plan seat. Read this before adding any new way
> to give course access — there are four, and four is enough.

## The four paths

| # | Product                          | Sell object                        | Access record                                     | Costs a seat? |
| - | -------------------------------- | ---------------------------------- | ------------------------------------------------- | ------------- |
| 1 | One-time purchase (or free)      | `Offer` `ONE_TIME` / `FREE`        | `Entitlement` `ENROLLMENT` (`BUNDLE` if multi)     | No            |
| 2 | Public subscription (many courses) | `AcademyPlan` kind `SUBSCRIPTION`  | `StudentSubscription` — live-resolved, no row      | No            |
| 3 | Private tutoring (1 student ↔ 1 tutor ↔ 1 course) | `TutoringOffer`   | `TutoringEngagement` → `Entitlement` `TUTORING`    | **Yes**       |
| 4 | Manual grant by staff            | none (deliberate exception)        | `Entitlement` `MANUAL_GRANT`, or `StudentGroupCourseAccess` for a group | No |

The one resolver that answers "can this student open this lesson" is
`LessonAccessService.resolveAccess` (`Backend/src/common/services/lesson-access.service.ts`).
It checks the paths in this order: staff → per-lesson override → free preview →
group grant → enrollment → public subscription → private tutoring. Never
re-implement this check anywhere else.

## Where a live group class belongs

A class of students taught live is **path 1 or 2, not path 3**.

Model it as a normal course whose lessons carry a `LiveSession`, and sell it
with a one-time offer or include it in a subscription plan. Every student
enrolls individually, `LiveSessionAttendance` records who joined each
occurrence, and quizzes, submissions and feedback hang off the course as usual.
The learning record is complete.

A class that meets on fixed weekdays is one `LiveSession` with a weekly repeat
rule, not one lesson per meeting. The stored rule is a narrow RRULE subset —
`FREQ=WEEKLY` (the start weekday) or `FREQ=WEEKLY;BYDAY=SA,MO` (several
weekdays) — and the term ends at `recurrence_until`. `weeklyOccurrences`
(`Backend/src/common/services/weekly-recurrence.ts`) is the only expander;
reminders, and anything else that needs "when does this class next meet",
must call it rather than re-parse the string. Managers pick the weekdays in the
panel's live-session editor.

`TutoringEngagement` is deliberately one row per student, per tutor, per course
(`@@unique([student_profile_id, tutor_profile_id, course_id])`). It exists for
the private teaching relationship — its own schedule, its own sessions, its own
term. Do not stretch it into a classroom object.

## Selling ways

### At least one way to enrol

A published course must keep at least one active selling way, or its storefront
page shows a student something they cannot buy. The count lives in
`Backend/src/common/services/selling-ways.ts`: the course's own price
(`Course.base_price_active`) + every extra active `Offer` + every active
`TutoringOffer`. It is enforced when an offer is deleted or switched off, when the
base price is switched off, and when a course is published. Drafts may have none.

`Course.base_price_active = false` stops selling at the course's own price — the
mirrored default offer goes inactive on the next sync — so an academy can sell a
course by subscription or tutoring only.

### What a price includes

A course can be sold as a **live cohort** and as a **self-paced recording** at
two different prices. The difference is one flag on the offer:
`Offer.includes_live` (default `true`). `false` sells the recorded course only.

- `LessonAccessService.canJoinLive` — the only answer to "may this caller open
  the meeting link". It calls `resolveAccess` first, then, when the source is
  `ENROLLMENT`, asks `EntitlementService.enrollmentIncludesLive`. Every caller
  that reveals a `meeting_url` must ask this, never `canAccess`.
- `LiveClassAudienceService` excludes recorded-only buyers, so they get no class
  reminder SMS and no roster row.
- Only a purchase can be recorded-only. Staff, group grants, individual
  overrides, public subscriptions and tutoring all carry the live class with
  them, because none of them is priced per offer.
- Anything not bought through an offer (free course, manual grant, legacy
  payment with no `offer_id`) counts as including the live class.

Covered by `test/lessons-access-control.e2e-spec.ts` §5a.

## Why only tutoring costs a seat

Plan caps count **distinct active private-tutoring students**
(`PlanLimitsService.countTutoringStudents`). Registration, public enrollment and
public subscriptions are unlimited on every plan, by design: selling a course to
a thousand people is one predictable, cacheable bandwidth cost, while a live
tutor-led relationship consumes teacher time, recurring live egress and SMS all
at once.

The seat frees itself at read time. Once an engagement passes `ends_at` the
student is graduated: content access stops and the seat is released immediately,
before the `tutoring-lifecycle` job flips the status to `COMPLETED`. The cap
prices the live relationship, never a historical roster.

## Rules for path 4 (manual grant)

`AccessGrantsService` is the only writer for "a human handed this access out".
It is bulk, idempotent, and audit-logged. Giving the course out again never
shortens access a student already holds; an explicit edit sets the end date the
manager chose. Two things to know:

- A group grant is **live**: whoever is in the `StudentGroup` right now holds
  the access, and it ends the moment `expires_at` passes. Removing a member
  removes their access with no other bookkeeping.
- A group grant **skips drip scheduling**. Paths 1–3 respect `available_at` and
  the course drip schedule; a group grant opens every lesson at once. That is
  intended — a manual grant is an explicit staff decision — but do not use it as
  a shortcut for a product you actually mean to sell.

**Known abuse path, accepted for v1:** a manager could run private tutoring by
group-granting a course instead of creating engagements, and pay no seats. They
would lose tutoring scheduling, sessions and the engagement history, so the
incentive is weak. If tutoring seats ever become a real revenue lever, the fix
is to count group members against the cap when the granted course has an active
`TutoringOffer` — not to remove the grant feature.

## Adding a fifth path

Don't. If a new product appears, express it as an `Offer` type or a
`TutoringOffer` variant so it lands in `Entitlement` and stays visible to the
one resolver. Any access source that bypasses `LessonAccessService` is a
tenant-isolation and learning-record risk.
