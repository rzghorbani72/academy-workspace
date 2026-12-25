# Mentoma engineering interview guide

Reviewed: 2026-12-25. Start with Backend, then connect it to AdminPanel and edusphere.

## What was reviewed

| Repository | Commits across all local refs | Reachable from current HEAD | Available history |
| --- | ---: | ---: | --- |
| Backend | 1,276 | 1,246 | 2024-08-24–2026-12-25 |
| AdminPanel | 1,457 | 1,419 | 2023-11-02–2026-12-25 |
| edusphere | 857 | 828 | 2025-11-13–2026-12-25 |
| Workspace wrapper | 4 | 4 | 2026-11-15–2026-11-21 |

Every commit's metadata and full subject were indexed from `git log --all`. Significant commit chains, selected patches, current source, migration SQL, and test files were inspected. This is not a line-by-line audit of every historical patch. No remotes were fetched; unreachable objects and reflog-only history are outside this review. Nested AdminPanel worktrees share its repository and are not separate projects.

[Searchable complete commit inventory](commit-inventory.tsv) · [Exact reviewed HEADs](review-scope.json)

The inventory includes merge commits, branch-only commits and stash refs. `reachable_from_HEAD` distinguishes current ancestry; automatic topic hints are search aids, not proof of implementation. Commit counts include earlier scaffolding and do not measure engineering impact.

Tests named below were located, not executed for this documentation review. Repository history does not prove deployment, production adoption, incident frequency, or personal ownership. First-person scripts are practice templates: use “I” for your actual contributions and “we” for shared work.

## Best interview stories, in priority order

| # | Challenge | What it demonstrates | Detailed explanation |
| --- | --- | --- | --- |
| 1 | Tenant isolation from browser to PostgreSQL | Trust boundaries, request context, database isolation | [Tenancy and auth](tenancy-and-auth.md#1-multi-tenant-isolation-beyond-a-where-clause) |
| 2 | Login across academy domains, cookies, proxies and CSRF | Browser/server debugging and protocol understanding | [Tenancy and auth](tenancy-and-auth.md#2-cookies-custom-domains-and-middleware-order) |
| 3 | Protected HLS that still works on slow/mobile networks | Media architecture, security and performance trade-offs | [Video and money](video-and-money.md#5-protected-hls-video-delivery) |
| 4 | Duplicate payment callbacks and incomplete fulfillment | Concurrency, idempotency, recovery | [Video and money](video-and-money.md#6-payment-callback-races-and-recoverable-fulfillment) |
| 5 | Immediate permission changes and custom academy roles | Authorization modeling and revocation | [Tenancy and auth](tenancy-and-auth.md#3-live-authorization-custom-roles-and-session-revocation) |
| 6 | Preserving grades, homework and attendance during deletion | Data lifecycle and business invariants | [Records and operations](records-and-operations.md#9-learning-record-durability) |
| 7 | One definition of course access across many purchase paths | Domain modeling and consistency | [Records and operations](records-and-operations.md#10-one-course-access-decision-for-the-whole-product) |
| 8 | Atomic curriculum saves and safe ordering | Transactions, constraints and client/server identity | [Records and operations](records-and-operations.md#11-atomic-course-editor-saves-and-reordering) |
| 9 | Scheduled jobs and live events across multiple pods | Distributed coordination with restrained complexity | [Records and operations](records-and-operations.md#12-background-jobs-and-chat-across-pods) |
| 10 | Money units, payout races and payment return routing | Financial correctness and integration boundaries | [Video and money](video-and-money.md#7-money-units-settlements-and-return-routing) |
| 11 | Storage drift, temporary URLs and large uploads | Resource lifecycle, reconciliation and memory | [Video and money](video-and-money.md#8-object-storage-consistency-and-large-file-uploads) |
| 12 | Tenant-safe frontend caching and stale responses | Client isolation and async correctness | [Frontend and delivery](frontend-and-delivery.md#15-tenant-safe-client-state-and-caching) |
| 13 | Time zones, timetable conflicts and temporary seat holds | Time modeling and capacity lifecycle | [Records and operations](records-and-operations.md#13-scheduling-time-zones-and-seat-lifecycles) |
| 14 | Typed, correlated logs across three applications | Observability as an engineering contract | [Records and operations](records-and-operations.md#14-structured-observability) |
| 15 | Draft/published website state and iframe editing | Cross-app state and browser trust boundaries | [Frontend and delivery](frontend-and-delivery.md#16-white-label-site-builder-and-preview-bridge) |
| 16 | SEO, SSR, Persian slugs, RTL and HTML safety | Rendering boundaries and localization | [Frontend and delivery](frontend-and-delivery.md#17-ssr-seo-localization-and-content-safety) |
| 17 | Migrations, mapped tables and constrained build networks | Operational diagnosis and deployment discipline | [Frontend and delivery](frontend-and-delivery.md#18-database-migrations-and-build-reliability) |
| 18 | Plan quotas, read-only expiry and video economics | Product engineering and cost-aware architecture | [Frontend and delivery](frontend-and-delivery.md#19-subscription-quotas-and-unit-economics) |
| 19 | Strict TypeScript and focused service refactoring | Safe maintenance and explicit contracts | [Frontend and delivery](frontend-and-delivery.md#20-strict-types-and-behavior-preserving-refactoring) |
| 20 | Refresh rotation and concurrent tabs | Session lifecycle, controlled replay tolerance | [Tenancy and auth](tenancy-and-auth.md#4-refresh-token-rotation-and-concurrent-tabs) |
| 21 | Explainable student retention signals | Domain analytics and accountable product decisions | [Frontend and delivery](frontend-and-delivery.md#21-explainable-student-retention-signals) |

## Your 60-second introduction

> “Mentoma is a multi-tenant Academy Operating System. It has a NestJS and PostgreSQL backend, a Next.js management panel, and white-label academy websites. The difficult work was keeping academy data isolated across domains, sessions, database queries and frontend caches; delivering protected video reliably; and making payments and learning records safe when requests repeat or processes fail. We evolved the architecture through concrete bugs: transaction-local row-level security, live permission checks, recoverable payment fulfillment, and preservation rules for grades and attendance. I can walk through one of those decisions and the trade-offs behind it.”

Choose three primary stories: tenant isolation, HLS playback, and payment recovery. Add learning-record durability for a backend/data role; add client cache isolation and the site builder for a fullstack/frontend role.

## How to explain each story

**Problem → invariant → failure mechanism → change → evidence → trade-off → remaining limit.**

An invariant is a rule that must stay true: “a tenant cannot see another tenant's rows,” “a repeated callback cannot credit twice,” or “deleting content cannot erase submitted homework.” Start there, then explain the technology.

A strong five-minute answer spends roughly 30 seconds on context, one minute on the failure, two minutes on the mechanism, one minute on verification, and 30 seconds on the trade-off. Do not spend most of the answer naming libraries.

Useful follow-up practice: draw the request flow; simulate two concurrent callbacks; explain a server crash between payment confirmation and course activation; explain why an expired cookie and a temporary backend outage require different handling.

## Claims that need careful wording

- HLS is encrypted delivery and access control, not DRM or prevention of screen recording.
- RLS is present in code and migrations. Effective production isolation depends on the deployed DB role, applied policies, context wiring and privileged paths. It is not proof that no isolation bug remains.
- The current backend cookie constant is `SameSite=Lax`; the June `SameSite=None` fix is historical. A cookie cannot be shared across unrelated customer domains just by changing `SameSite`.
- Access JWTs are configured for 5 hours in the refresh service. Do not call them “very short-lived”; immediate revocation relies on live server checks for sessions carrying `sid`.
- Some schema relations still cascade. Learning-record protection includes application guards and should not be described as a universal database prohibition.
- Payment delivery has repeat-safe steps and a repair job. This does not establish exactly-once execution of every notification or external side effect.
- A historical HLS sample measured 19.6 MB → 6.1 MB. It is one documented sample, not a platform-wide benchmark verified in this review.
- Frontend docs record an earlier cache experiment with no runtime improvement. Current runtime behavior needs fresh measurement before claiming a caching speedup.
- Historical refund, entitlement-table and Jitsi work was later removed/replaced. Online classes are now gated for the MVP; quizzes/certificates also have feature switches.
- No production load, uptime, customer counts, business retention uplift, or deployment success was established by this review.

## Reproduce the evidence

From the Academy workspace:

```bash
git -C Backend show 68d624b0
git -C Backend show 825297b9
git -C Backend show 801a12e6
git -C Backend show 614f518a
git -C AdminPanel show fa5141de
git -C edusphere show 03ffbc0d
```

Each detailed topic gives additional commits, source paths and existing tests. The wrapper repository has coordination/setup commits; the three application repositories contain the implementation stories. No application source or package version was changed for this guide.
