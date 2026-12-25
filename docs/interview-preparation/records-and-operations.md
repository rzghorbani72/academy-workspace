# Learning records, consistency and operations

Commit IDs belong to Backend unless another repository is named.

## 9. Learning-record durability

**Problem.** Deleting a lesson, season or live session could cascade into quiz attempts, submitted homework or attendance. Technically valid deletion can violate the product's most valuable data contract: a student's history must remain retrievable.

**Way of thinking: start with the record that must survive, then work backward through every deletion path.**

`assertNoStudentWork` checks quiz attempts, submissions and attendance before destructive curriculum actions. `assertNoAttendance` protects a live session students have joined. The content save flow checks student work before applying explicit deletions inside its transaction. The intended alternative is unpublishing instead of deleting historical work. Financial deletion has its own separate protection rules.

Assessment data includes attempts and submitted answers, not only a mutable final score. Private homework images are served through submission-specific access routes rather than ordinary public image delivery. Quiz editing also received locking after attempts, protecting the relationship between an assessment and its recorded results.

**Trade-off and limit.** Restricting destructive changes makes content management less flexible. Keeping records has retention/storage obligations. Some Prisma relations still have `onDelete: Cascade`; application guards, route coverage and direct database access therefore matter. A check before deletion also needs concurrency review if a submission can appear simultaneously. Do not claim universal database-level deletion prevention, complete backup recovery, or elimination of every race based solely on these guards.

**Evidence.** `614f518a` (student-work protection and durability suite), `fa736310` (attendance protection on live-session deletion), `1f10cf54` (private image answers), `7813a24b` (retakes/question bank), AdminPanel `990983e7` (quiz edit locking).

Read [student-work guards](../../Backend/src/learning-record/student-work-guard.ts), [course content save](../../Backend/src/courses/course-content.service.ts), and [durability e2e](../../Backend/test/learning-record-durability.e2e-spec.ts).

**Interview answer.** “A cascade delete was consistent with the schema but wrong for the business. We traced which parent deletes could erase student work and blocked those operations when attempts, submissions or attendance existed. Managers could unpublish content while preserving its historical record. The key lesson was to test data survival, not just whether DELETE returned success.”

**Follow-ups.** Which paths can still delete the parent? What about raw SQL? What happens if a submission arrives between the check and delete? How would you test restore from backup? Be clear that backup operation and restoration were not verified in this review.

## 10. One course-access decision for the whole product

**Problem.** Access came from paid/free enrollment, manual grants, subscriptions, groups and tutoring engagements. Separate implementations let “My Courses,” lesson playback, reviews, teacher chat and live rosters disagree. A copied entitlement table also risked drifting from the true purchase/grant records.

**Way of thinking: identify the authoritative facts, and give every consumer one decision boundary.**

The project introduced an entitlement read model historically, then replaced it with a shared live `CourseAccessService`. It collects the relevant grant sources and resolves access consistently. Consumers use the common decision rather than inventing their own “paid” or “enrolled” checks. Related helpers define teacher course scope and seat-holding statuses.

A subtle repeat-purchase bug involved `enrolled_at`: it anchors the drip schedule, meaning when lessons progressively unlock. Re-buying should extend/reactivate access without moving the first enrollment date and relocking lessons already opened. The fix preserved that initial timestamp.

**Trade-off.** Live reads reduce synchronization problems but can add query cost. Batched loading/explicit aggregate queries are preferable to reproducing the rule in clients. A materialized read model might be useful later with a reliable update/rebuild contract; the historical entitlement table should not be presented as the current source of truth.

**Evidence.** `1e3ab2db` (historical entitlement model), `801a12e6` (shared live service), `fc4eb412` (remove unused table), `c62b8e47` (shared audience/teacher rules), `11f3f36c` (first enrollment date). edusphere: `3f898394` (backend access decision), `92806de3` (live entry).

Read [course access service](../../Backend/src/common/services/course-access/course-access.service.ts), [grant sources](../../Backend/src/common/services/course-access/grant-sources.ts), and [parity tests](../../Backend/test/course-access-parity.e2e-spec.ts).

**Interview answer.** “We had several valid ways to get access, but different screens had copied subsets of the rules. We replaced those copies with one server-side service reading the live grant sources and added parity coverage. We also preserved the original enrollment date on repurchase because it controlled drip access, not just reporting.”

**Follow-ups.** Can a user have multiple overlapping grants? Which expiry should be displayed? What happens when one expires but another remains? Why not derive access from a frontend payment badge? When would a read model be worth reintroducing?

## 11. Atomic course-editor saves and reordering

**Problem.** Editing a curriculum changes seasons, lessons, relationships, positions and sometimes course fields together. Sequential independent calls can leave half a tree saved. Reordering `[A:1, B:2]` to `[B:1, A:2]` can violate a unique position constraint before the final valid order exists. New client rows also lack database IDs.

**Way of thinking: define one coherent save boundary, and distinguish temporary editor identity from persisted identity.**

The backend has a transactional content save. It checks course/teacher scope, saves the tree, returns `client_key → database ID` maps, and checks plan growth within the transaction. Existing positions are first parked at temporary negative values before assigning final positive positions. This avoids transient uniqueness collisions during a swap. Explicit deletes remain scoped to the current course and check student work.

Returning stable IDs prevents a later autosave from treating the same new row as another create. The editor must keep user input after errors and must not apply an older successful response over newer edits. Download defaults also need careful precedence: an explicit lesson choice should survive applying a course-wide default.

**Trade-off.** One tree save gives a useful atomic boundary but can hold locks longer for large curricula. Transactions do not automatically prevent two teachers' concurrent edits from overwriting each other; a version/conflict check would be a separate feature. Temporary negative positions are an implementation detail that must stay internal.

**Evidence.** `671a7179` (atomic endpoint), `c74140c9` (park orders and isolate offer sync), `dc809c29` (real IDs/client keys), `a9f8e834` (download override). AdminPanel: `1b46aa07` (autosave), `3af9ca34` (manual/smart save), `8764effa` (draft hook dependencies), `1eb67d49` (staged choices survive failures).

Read [content service](../../Backend/src/courses/course-content.service.ts), [season sync](../../Backend/src/courses/course-content-seasons.ts), [lesson sync](../../Backend/src/courses/course-content-lessons.ts), and [content e2e](../../Backend/test/courses-content.e2e-spec.ts).

**Interview answer.** “We made a curriculum save transactional because the tree had to remain coherent. We solved position swaps by moving rows temporarily out of the final index range, and returned client-key mappings so autosave reused persisted IDs. We also preserved per-lesson policy overrides instead of blindly overwriting them with course defaults.”

**Follow-ups.** Why does swapping two unique positions fail despite a valid final state? What if two editors save concurrently? Which changes belong in one transaction? How do you preserve unsaved input when a request fails?

## 12. Background jobs and chat across pods

**Problem.** A cron method runs in every application replica. Two pods could both send reminders or process lifecycle work. An in-memory chat event bus only reaches subscribers attached to the same pod.

**Way of thinking: once there are two processes, “once in memory” no longer means once for the service.**

Scheduled work uses an `ExclusiveJob` wrapper combining explicit platform context with a PostgreSQL advisory lock. It obtains a dedicated pooled client, tries a stable job-key lock, skips when another worker holds it, and unlocks/releases afterward. A minimum hold window reduces duplicate work when cron ticks arrive slightly apart. Some row-level work also has conditional claims and repeat-safe operations.

Live discussions persist messages in the database, then fan out small events via PostgreSQL LISTEN/NOTIFY so every listening pod can notify its local SSE subscribers. SSE is a server-to-browser event stream; message creation still uses ordinary authenticated HTTP writes. Client streams include cleanup and reconnect backoff with jitter. Events prompt refreshing persisted messages rather than replacing durable message storage.

**Trade-off.** Reusing PostgreSQL avoids adding a broker at the present scale. Advisory locks coordinate execution but are not a durable job queue or an exactly-once guarantee. The helper has an unlocked fallback if its lock pool is not configured. LISTEN/NOTIFY does not replay missed messages after disconnect; the database and refetch are the durable recovery path. During notification outages, the hub can degrade to local delivery.

**Evidence.** `1c4e2862`, `b4861238` (earlier multi-pod cron work), `da44c84f` (shared lock), `a8f7838d` (SSE), `108657cf` (cross-pod notifications), AdminPanel `2708d7dc` (teacher stream), edusphere `c4d4f88a` (backoff/polling behavior).

Read [job locking](../../Backend/src/common/jobs/exclusive-job.ts), [lock tests](../../Backend/src/common/jobs/exclusive-job.spec.ts), [discussion hub](../../Backend/src/discussions/discussion-events.hub.ts), [panel stream](../../AdminPanel/lib/discussion-stream.ts), and [student stream](../../edusphere/lib/api/client/discussion-stream.ts).

**Interview answer.** “Multiple pods exposed assumptions in our cron jobs and chat. We used database advisory locks for shared scheduled work and PostgreSQL notifications to fan out persisted discussion events across replicas. That met the current scale without a separate broker, while keeping messages durable in the database and treating notifications as refresh hints.”

**Follow-ups.** What if the worker crashes? Why keep the same connection for the advisory lock? Can a late pod run after unlock? How do you recover missed notifications? What requirements would justify a durable queue or separate message broker?

## 13. Scheduling, time zones and seat lifecycles

**Problem.** One-to-one tutoring, groups and legacy live lessons could book the same teacher. Weekly meetings must preserve local class time across clock changes. Checkout also reserves limited capacity before a payment finishes, so abandoned purchases cannot hold seats forever.

**Way of thinking: model time intervals and seat states explicitly; an upcoming proposal, a held seat and a completed class are different facts.**

The project centralized availability checks across meeting types. Interval overlap uses `newStart < existingEnd && newEnd > existingStart`, allowing adjacent meetings. Editing excludes the meeting itself. Weekly recurrence expansion and timezone-aware timetable generation handle local schedules; the history includes a fix for clock changes. Draft classes should not own a teacher's hour like published classes do.

Seats have temporary checkout holds, expiry/release jobs and consistent seat-holding statuses. Teacher participation must not accidentally count as a student seat. Tutoring plan caps count distinct active students, and term expiry frees the seat at read time instead of waiting for a cron tick. Removing a student must also release their held capacity and associated free access appropriately.

**Trade-off.** Timezone/recurrence logic is more complex than adding fixed milliseconds. A preflight availability check improves correctness/UX but does not by itself prove race-free booking under concurrent requests. Seat holds need idempotent payment transitions and expiry recovery; do not promise absence of overselling without checking the actual transaction/constraint boundary.

**Evidence.** `f473ac9e` (shared check), `ba8961a5` (local clock change), `566ded4c`, `2a0d855e` (holds/credit), `aa7ea0bc` (expiry frees seat), `55875307`, `8bea33e1` (teacher seat count), `972f8867` (release seat).

Read [availability service](../../Backend/src/common/services/teacher-availability.service.ts), [recurrence helpers](../../Backend/src/common/services/weekly-recurrence.ts), [hold service](../../Backend/src/tutoring-groups/tutoring-group-hold.service.ts), and [seat tests](../../Backend/src/tutoring-groups/tutoring-group-seats.service.spec.ts).

**Interview answer.** “We unified availability across different class types and treated weekly schedules as local calendar events. We also modeled checkout holds separately from active teaching seats, with expiry and release behavior. A graduated student stopped consuming a paid seat immediately at read time, even before background lifecycle updates.”

**Follow-ups.** Why is seven times 24 hours not always the same local time next week? What happens at a hold's exact expiry? What if payment confirmation and hold cleanup race? Does a read-time conflict check guarantee exclusive booking?

## 14. Structured observability

**Problem.** Debugging a login, payment or media issue across three applications requires matching the same request/actor/academy across browser, frontend server and backend. Free-form logs are difficult to query; per-user labels create too many Loki streams; a silent scheduled job can fail without an exception.

**Way of thinking: design the question you need to answer, then make the necessary event and context consistently queryable.**

The shared logger emits flat JSON with a controlled envelope, request/academy/user context, and typed domain event/action names. A generated catalog defines permitted events and fields. Browser logs pass through an app-owned validation route; backend context comes from CLS. Loki labels remain bounded domain fields; request/user IDs are JSON fields for queries. Slow-query/request events and Sentry error capture complement domain events. Scheduled completion events provide heartbeat signals.

**Trade-off.** Typed catalogs create maintenance/regeneration work but turn logging shape drift into a build-time failure. A best-effort log transport is not the same thing as a transactional financial audit trail. Heartbeat alerts need an appropriate interval and a distinction between expected skipped locks and missing work. Deployment and Grafana alert health were not verified here.

**Evidence.** `1da26847` (canonical logger), `2cb541db` (compiler-enforced event naming), `79fe027c` (catalog), `2c05090a` (flat shape/context), `4c376cd9` (analytics/slow paths). AdminPanel `88b77224`; edusphere `73adcc21`.

Read [logger](../../Backend/src/common/logging/logger.ts), [catalog](../../Backend/src/common/logging/log-catalog.ts), and [log index](../../Backend/docs/logging/log-index.md).

**Interview answer.** “We made observability a shared contract across all three apps: flat structured events, correlated context, and a typed event catalog. We kept high-cardinality IDs out of Loki labels and added job completion heartbeats, so operations could distinguish no work from a job that had stopped running.”

**Follow-ups.** Why not make request ID a Loki label? How does async context avoid interleaving users? How would you trace a paid-but-unsettled payment? Which data should never enter logs? How do operational logs differ from durable business audit records?
