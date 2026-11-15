# Backend Services Map — the Solo Developer's Field Guide

> Purpose: understand the whole Backend (NestJS) — what each service does for the business, how services depend on each other, and how the main flows work end to end.
> Companion to [app-map.md](app-map.md) (page → API → module). This file goes **inside** the backend.
> Facts here come from reading `Backend/src` (module imports + constructor injection). If code changes a lot, re-check the sections marked **(verify)**.

**Size of the system:** 77 NestJS modules · ~357 services · 95 controllers · 150 Prisma models · 19 cron jobs · 1 internal event bus.

---

## 1. The 60-second mental model

1. **Everything is multi-tenant.** One database, many academies. Tenant = `academy_id`. It is enforced in the data layer (Prisma RLS extension), not only in the UI.
2. **One request = one pipeline** (section 2). Identity and tenant are resolved *before* any controller runs.
3. **Controllers are thin.** Each domain folder has `controller → service(s) → Prisma`. Big domains split one service into many small ones (e.g. `payments/` has ~10).
4. **`common/` is the shared brain.** Rules that must never disagree (lesson access, plan limits, entitlements, academy lifecycle) live there as *single canonical resolvers*. Domains call them; they never re-implement the rule.
5. **Money flows one way:** student pays → gateway → verify → settle → academy wallet → withdrawal. 0% commission.
6. **The moat is the learning record** (quiz, grades, submissions, progress, attendance). Treat any change there as zero-defect.

---

## 2. Request pipeline (what happens before your controller)

```mermaid
flowchart TD
  REQ["HTTP request  /api/..."] --> TH["ThrottlerGuard<br/>120 req / 60s / IP"]
  subgraph MW["Middleware chain (app.module.ts configure)"]
    direction TB
    M1["ClsMiddleware<br/>request_id + CLS store"] --> M2["RequestLogMiddleware<br/>Http.RequestCompleted"]
    M2 --> M3["DomainResolverMiddleware<br/>host → academy (slug.mentoma.ir or custom domain)"]
    M3 --> M4["JwtParserMiddleware<br/>cookie JWT → req.user"]
    M4 --> M5["StoreHeaderMiddleware<br/>X-Academy-ID"]
    M5 --> M6["StoreRequiredMiddleware<br/>academy lifecycle: expired → GET only"]
    M6 --> M7["CsrfMiddleware<br/>state-changing requests"]
  end
  REQ --> MW
  MW --> G1["JwtAuthGuard<br/>re-reads role + is_active from DB each request<br/>sets CLS: academy_id, tenant mode"]
  G1 --> G2["LegalConsentGuard<br/>403 until legal docs accepted"]
  G2 --> G3["Roles / @RequirePermission guards<br/>(per controller)"]
  G3 --> C["Controller + DTO validation (class-validator)"]
  C --> S["Service(s)"]
  S --> P["PrismaService + RLS extension<br/>every query scoped to CLS tenant"]
  P --> DB[("PostgreSQL")]
  C --> I["SupportAccessAuditInterceptor<br/>logs staff acting inside an academy"]
```

**Why it matters when debugging**

| Symptom | Look at |
| --- | --- |
| 401 right after a role change | `auth/jwt-auth.guard.ts` (live re-read) |
| 403 "accept legal terms" | `legal/legal-consent.guard.ts` |
| Write blocked with "academy expired" | `middleware/StoreRequiredMiddleware.ts` + `common/services/academy-lifecycle.ts` |
| Wrong academy's data / empty data | `common/tenant/tenant-context.ts`, `prisma/prisma-rls.extension.ts`, `X-Academy-ID` |
| Works in tests, dead in prod | `/api` (e2e) vs `/v1` (prod) prefix mismatch in a path check |

**Tenant modes.** A request runs `runAsTenant` (scoped) by default. Code that must cross academies (webhooks, pre-login, platform dashboards, cron jobs) is explicitly marked `runAsPlatform` / `PlatformJob`. If a query returns nothing in a cron job, the missing platform marker is the first suspect.

---

## 3. Module layers (who depends on whom)

Dependency direction is **top → bottom**. Lower layers never import upper layers (a few shown exceptions are noted).

```mermaid
flowchart TB
  subgraph L5["5 · Platform / owner layer (Mentoma staff)"]
    PA[platform-admin] --- PS[platform-settings<br/>plan pricing] --- PM[platform-metrics] --- PH[platform-health] --- PST[platform-storage] --- PB[platform-broadcasts]
    ROLES[roles / staff] --- SUP[support + support-audit] --- LEG[legal] --- COMP[compliance]
  end

  subgraph L4["4 · Academy business & money"]
    ACAD[academies<br/>subscription, lifecycle, KYC] --- AP[academy-plans<br/>student subscriptions]
    PAY[payments<br/>checkout / verify / settle] --- PP[payment-plans<br/>installments]
    PROV[payment-providers<br/>factory + ledger] --- AFF[affiliates]
    FIN[financial<br/>wallet, withdrawals] --- TW[teacher-wallet]
    REF[refunds] --- SC[student-credit] --- DISC[discounts]
    ORD[orders / cart / products / shipping]
  end

  subgraph L3["3 · Teaching & learning (the moat)"]
    CRS[courses / seasons / lessons / course-topics]
    QZ[quiz] --- ASG[assignments] --- DSC[discussions] --- QNA[qna / reviews]
    PRG[progress] --- CERT[certificates] --- LR[learning-record]
    TUT[tutoring 1:1] --- TG[tutoring-groups<br/>group classes]
    ENR[enrollments] --- AG[access-grants] --- SG[student-groups] --- SLA[student-lesson-access]
  end

  subgraph L2["2 · Media & site"]
    VID[videos + HLS] --- IMG[images] --- AUD[Audio / Files] --- STO[storage]
    UIT[ui-template / theme / academy-site / domain]
  end

  subgraph L1["1 · Identity"]
    AUTH[auth<br/>sessions, JWT] --- USR[users] --- PROF[profiles] --- OTP[otp] --- CAP[captcha]
  end

  subgraph L0["0 · Foundation (global)"]
    COMMON["common/<br/>canonical resolvers · notifications · sms/email · storage-s3 · logging · errors · tenant"]
    PRISMA[prisma + RLS extension]
    WH[webhooks<br/>outbound events]
  end

  L5 --> L4
  L4 --> L3
  L3 --> L2
  L3 --> L0
  L4 --> L0
  L2 --> L0
  L1 --> L0
  L4 --> L1
  L3 --> L1
  COMMON --> PRISMA
```

**Real hubs (from constructor-injection analysis):**

| Module | Depended on by | Role |
| --- | --- | --- |
| `prisma` | every module | Data access + tenant isolation |
| `common` | ~45 modules | Canonical rules (below) |
| `webhooks` | payments, progress, certificates, refunds | Outbound events to academy URLs |
| `platform-settings` | payments, academies, tutoring, financial, middleware | Prices, grace days, flags |
| `certificates` | progress, quiz, assignments | One certificate writer |
| `progress` | quiz, learning-record | Watch/completion truth |
| `access-grants` | users, student-groups | Free/teacher-granted access |
| `tutoring-groups` | payments, tutoring | Seats, holds, group sessions |

`payments` is the **widest** domain module: it reaches affiliates, payment-plans, platform-settings, support (system tickets), tutoring-groups, webhooks, and several `common` services. Changing payments touches the most things — test it hardest.

---

## 4. The `common/` services — the canonical resolvers

These are the "single source of truth" services. **If a rule is here, never copy it elsewhere.**

| Service | Answers | Used by |
| --- | --- | --- |
| `LessonAccessService` | "Can this person see / stream / download / join this lesson?" Order: platform staff → academy manager/teacher → individual override → entitlement/enrollment → subscription → free → drip/`available_at` → quiz gate | lessons, videos, images, Files, Audio, discussions, assignments, quiz, learning-record |
| `EntitlementService` | Single reader/writer of course access. Mirrors Enrollment (→ENROLLMENT) and TutoringEngagement (→TUTORING). Access = max expiry, `null` = forever. Idempotent, self-healing | payments, enrollments, refunds, access-grants, tutoring |
| `PlanLimitsService` (+Resolver, Usage, UsageCounts) | Teacher/course/season/lesson/manager caps, storage, tutoring-student seats, dedicated templates. Source: `plan-limits.types.ts` `PLAN_CATALOG` | courses, seasons, auth, dashboard, videos, images, roles, profiles |
| `AcademyFeaturesService` | Academy toggles (enrollment / subscription / live). Turning OFF = "stop selling", never "revoke" | courses, lessons, enrollments, tutoring, staff |
| `AcademySiteStatusService` | "Is the academy accepting new students?" | payments, compliance, academies |
| `academy-lifecycle.ts` | State machine: ACTIVE → GRACE → FROZEN / PURGE_ELIGIBLE (section 8) | middleware, reminder + purge jobs, UI |
| `AccountStatusService` | Is this identity banned / academy suspended? Checked on login, refresh **and** every request | auth, JwtAuthGuard |
| `AccessControlService` | Role/hierarchy helpers for the current request | courses, articles, offers, products |
| `QuizGateService` | "Pass to continue" locking of later lessons | LessonAccess |
| `OfferSyncService` | Course price → default Offer (money path reads Offer only) | courses |
| `SubscriptionEnrollmentService` | Subscription → Enrollment rows (never overwrites a paid enrollment) | academy-plans, payments |
| `TutoringEngagementService` | Paid tutoring offer → active engagement; renewals extend, never shorten | payments |
| `TeacherAvailabilityService` | One clash checker for 1:1, group, and course live sessions | tutoring, tutoring-groups, lessons |
| `MeetingLinkService` | Embeddable-host check + time-windowed join token (`withJoinToken`) — the one live-class gate | lessons, tutoring-groups |
| `Kyc*` services | Manager KYC (Shahkar + Sheba), attempt limiter | domain, financial, academies |
| `NotificationService` | One fan-out: in-app + SMS + email, with dedupe | almost everything |
| `SmsService` / `EmailService` | Provider switch by env (`SMS_PROVIDER`, log/SMTP/HTTP) | otp, notifications, academy-messages |
| `StorageS3` (cleanup, reconciliation, media-cleanup) | S3 delete + nightly reconcile of DB vs bucket | storage, platform-storage, videos |
| `logging/` | Structured logger → stdout / Loki | everything |
| `errors/` | Error catalog (fa/en messages by code) | everything |

---

## 5. Flow A — Student pays for a course (the money path)

```mermaid
sequenceDiagram
  autonumber
  actor S as Student (edusphere)
  participant PC as payments.controller
  participant Q as PaymentQuoteService
  participant CO as PaymentCheckoutService
  participant GW as Gateway (Saman / PayPing / Mellat / BitPay)
  participant V as PaymentVerifyService
  participant ST as PaymentSettlementService
  participant F as PaymentFulfillmentService
  participant E as EntitlementService
  participant W as Academy wallet / Financial
  participant N as Notifications + Webhooks

  S->>PC: quote (offer_id, discount code)
  PC->>Q: price, discount, affiliate, VAT preview
  S->>PC: checkout
  PC->>CO: assert academy accepting + feature enabled + plan caps
  CO->>CO: create Payment = PENDING (Toman) · hold group seat if group class
  CO->>GW: start (amount converted to Rial only here)
  GW-->>S: redirect to bank page
  S->>GW: pays
  GW-->>PC: callback / verify request
  PC->>V: verify (auth check on payer)
  V->>GW: server-to-server verify (gateway = source of truth)
  alt verified
    V->>ST: settleVerifiedPayment (claim PENDING/FAILED → PAID, idempotent)
    ST->>F: fulfil
    F->>F: Enrollment upsert · AcademyPlan · tutoring engagement · group seat
    F->>E: syncFromEnrollment / syncFromTutoring
    ST->>ST: revenue split (0% commission) · affiliate credit · payment-plan installment
    ST->>W: credit academy wallet · write settlement_snapshot in Payment.notes
    ST->>N: order-paid alert · payment.succeeded webhook · enrollment.created
  else failed
    V->>V: mark FAILED (a later confirmed callback may still claim it)
  end
  V-->>S: redirect back to the academy site
```

**Rules baked into this flow**

- `PAID` is **never claimable again** → no double credit. `PENDING` and `FAILED` are claimable (a losing duplicate callback must not block the real one).
- Prices are stored in **Toman**; converted to Rial **only at the gateway call**.
- `settlement_snapshot` in `Payment.notes` is read by refund, settlement and receipt — if it is missing, those break.
- Plan fees paid **by an academy to Mentoma** use the same `Payment` but `PlatformSubscriptionPaymentService` (`AcademySubscriptionInvoice`). It also heals "PAID but never settled" rows.
- Which gateway for which money: plan money = Mellat; student money = Saman / PayPing (selected by `PAYMENT_RELEASE_PHASE`, e.g. `IRAN_SAMAN_ONLY`). **(verify live values)**

### 5.1 The parallel `payment-providers` module (do not confuse)

`src/payment-providers` is the **new multi-region abstraction** (Stripe, Tap, Paymob, PayTabs, iyzico, ZarinPal, legacy). It runs **in parallel** with the live `payments/` checkout. Do not wire both as primary for the same payment → double credit.

```mermaid
flowchart LR
  F["PaymentProviderFactory<br/>PaymentRoute config rows"] -->|resolveCollection| CP["CollectionProvider<br/>createCheckoutSession"]
  CP -->|student pays| WHK["POST /webhooks/payment/:provider<br/>verify signature, store raw, idempotent"]
  WHK -->|EventEmitter| L["PaymentEventsListener"]
  L --> LED["LedgerService<br/>PaymentTransaction + 2 LedgerEntry<br/>(or native split settles at once)"]
  LED --> JOB["LedgerPayoutJob @Cron 2AM"]
  JOB -->|resolvePayout| PO["PayoutProvider<br/>PSP transfer or WithdrawalRequest"]
```

### 5.2 Money out: wallet → withdrawal

`AcademyWallet` is credited at settlement. Manager requests payout → `financial` / `teacher-wallet` (`payout-requests`, approve/reject/confirm) → `WithdrawalRequest` against a verified `AcademyBankAccount` (KYC Sheba). Platform staff approval is **tenant-checked** (a past pentest found cross-tenant approval — keep that test).

---

## 6. Flow B — Who can open a lesson (access resolution)

```mermaid
flowchart TD
  A[Student opens lesson / stream / download] --> B{Platform staff?}
  B -- yes --> OK[ALLOW]
  B -- no --> C{Manager / teacher of this academy?}
  C -- yes --> OK
  C -- no --> D{Individual override<br/>StudentLessonAccess / group grant?}
  D -- yes --> OK
  D -- no --> E{Entitlement for course?<br/>Enrollment, Tutoring, Offer, Bundle}
  E -- no --> F{Public subscription<br/>covers course?}
  F -- no --> G{Lesson is free?}
  G -- no --> NO[DENY]
  G -- yes --> OK
  F -- yes --> H
  E -- yes --> H{Drip / available_at reached?}
  H -- no --> NO
  H -- yes --> I{Blocked by required quiz<br/>not yet passed?}
  I -- yes --> LOCK[LOCKED — shows blocking quiz]
  I -- no --> J{Live lesson?}
  J -- yes --> K["Link time-window gate<br/>MeetingLinkService.withJoinToken<br/>JWT nbf/exp = class window"]
  J -- no --> OK
  K --> OK
```

Entry point is always `LessonAccessService.resolveAccess(lessonId)`. Videos, images, files, audio, discussions, quiz and assignments all call it. **Never add a second access check.**

---

## 7. Flow C — Learning record (the moat)

```mermaid
flowchart LR
  P["Student watches<br/>(heartbeat)"] --> PRG[progress]
  PRG -->|completion| CERT[certificates<br/>auto-issue]
  Q["Quiz attempt"] --> QZ[quiz]
  QZ -->|pass / fail| GATE[QuizGateService<br/>unlocks next lessons]
  QZ --> PRG
  QZ -->|course rule met| CERT
  A["Homework submission"] --> ASG[assignments]
  ASG -->|teacher feedback| REC
  ASG --> CERT
  D["Discussion on lesson / quiz"] --> DSC[discussions]
  ATT["Live attendance<br/>(link view)"] --> LA[LessonLiveAttendance]
  PRG --> REC[(learning-record<br/>LearningActivity + attention queue)]
  QZ --> REC
  LA --> REC
  CERT -->|events| WH[webhooks outbound]
  REC --> STAFF["Teacher / manager attention queue<br/>+ intervention notes"]
```

Durability rules: data here is never silently dropped; frozen academies keep it longest (media purged at 30 days, **full purge only at 90 days**, text record last). Assessment history is part of the product, not a log.

---

## 8. Flow D — Academy lifecycle & the plan (the business engine)

```mermaid
stateDiagram-v2
  [*] --> TRIAL: manager creates academy<br/>(14-day trial, once per person)
  TRIAL --> ACTIVE: first plan payment
  TRIAL --> GRACE: trial ends unpaid
  ACTIVE --> GRACE: subscription expired
  GRACE --> ACTIVE: pays (reactivation)
  GRACE --> PURGE_ELIGIBLE: unpaid trial, window closed
  GRACE --> FROZEN: former payer, window closed
  FROZEN --> ACTIVE: pays
  FROZEN --> MEDIA_PURGED: day 30
  MEDIA_PURGED --> FULL_PURGE: day 90
  PURGE_ELIGIBLE --> [*]: deleted
  note right of GRACE: read-only (GET only)<br/>manager can still view, export, pay
```

| Piece | Service / job |
| --- | --- |
| State resolver (single truth) | `common/services/academy-lifecycle.ts` |
| Read-only enforcement | `StoreRequiredMiddleware` |
| Reminders (9 AM) | `academies/subscription-reminder.service.ts` |
| Quota warning at 80% storage/traffic (10 AM) | `academies/quota-warning.service.ts` |
| Lifecycle sweep / purge (3 AM) | `academies/academy-lifecycle.service.ts` |
| Site reopen timer (every 10 min) | `academies/academy-site-reactivation.service.ts` |
| Plan prices / price-change notice (hourly) | `platform-settings/plan-pricing.service.ts` — 30 days' notice before a price rise |
| Plan caps | `PlanLimitsService` ← `PLAN_CATALOG` ← seed `plans.seed.ts` |

Upgrade triggers = **caps enforced in code** (teachers, courses, storage, tutoring seats). Traffic overage never stops playback; it warns and sells a bandwidth pack.

---

## 9. Flow E — Video upload → protected playback

```mermaid
flowchart LR
  U["Manager/teacher upload<br/>(direct-to-S3 or API)"] --> PL{PlanLimits<br/>storage OK?}
  PL -- no --> X[hard-block at 100%]
  PL -- yes --> MOD[ContentModerationPolicy]
  MOD --> S3[("S3 / Hamravesh<br/>original MP4")]
  S3 --> CR["video-transcode.service<br/>@Cron every minute, 1 video per tick<br/>(not a queue — by design)"]
  CR --> HLS[("HLS ladder ≤720p / 1500 kbps<br/>AES-128 if lesson-linked")]
  ST["Student plays"] --> AC["LessonAccessService<br/>+ VideoAccessGuards"]
  AC -->|ok| TOK["HLS token + content key<br/>hls.controller"]
  TOK --> HLS
  ST --> HB["watch heartbeat<br/>→ traffic metering = seconds × bitrate"]
  HB --> TU[(AcademyTrafficUsage)]
  TU --> QW[quota-warning job]
```

Why it matters: **delivered traffic, not storage, is the cost driver** — the 1,500 kbps cap makes the plan margins work. Raising it re-prices every tier.

---

## 10. Flow F — Live teaching: course live classes & tutoring

```mermaid
flowchart TD
  subgraph COURSE["Course live class (lessons/)"]
    LS[LessonLiveScheduleService] --> LSS[LessonLiveSessionService]
    LSS -->|"withJoinToken"| MLS[MeetingLinkService]
    LSS --> ATT[LessonLiveAttendanceService<br/>auto-recorded on link view]
    LCN[LiveClassNotificationsService<br/>@Cron 30 min] --> NOTIF[NotificationService]
  end
  subgraph ONE["1:1 tutoring (tutoring/)"]
    TO[TutoringOffersService] --> TENG[TutoringEngagementsService]
    TENG --> TS[TutoringSessionsService]
    TLC["TutoringLifecycleService @Cron 1AM<br/>graduates past ends_at"] --> TENG
  end
  subgraph GRP["Group classes (tutoring-groups/)"]
    GSV[TutoringGroupService + Scheduler] --> SEAT[Seats + Holds<br/>hold sweep @Cron 1 min]
    SEAT --> JOIN[GroupJoinService]
    GSV --> REM[SessionReminders @Cron 5 min]
    GSV --> CANCEL[Cancel → refund / student-credit]
  end
  AVAIL["TeacherAvailabilityService<br/>one clash checker"] --- LS
  AVAIL --- TS
  AVAIL --- GSV
  PAYF["PaymentFulfillmentService"] -->|activate| TENG
  PAYF -->|claim seat| SEAT
  TENG -->|"syncFromTutoring"| ENT[EntitlementService]
  MLS --> JT["JWT join token<br/>nbf/exp = class window · staff not exempt"]
```

Seat rule (business): the plan caps **distinct active private-tutoring students**. A student past `ends_at` is graduated at **read time** (loses content access and frees the seat immediately, before the cron flips status).

---

## 11. Event & notification wiring

```mermaid
flowchart LR
  subgraph INT["Internal (EventEmitter2) — only payment-providers"]
    WHS[PaymentWebhookService] -->|emit| EV[(PAYMENT_COMPLETED / FAILED / REFUND / PAYOUT / KYC)]
    EV --> LIS[PaymentEventsListener] --> LED[LedgerService]
  end
  subgraph OUT["Outbound webhooks (webhooks/)"]
    TRG["payments · progress · certificates · refunds"] --> WHD["WebhooksService.dispatch<br/>per-academy URL + signing secret<br/>(AcademySetting webhook_url / webhook_secret)"]
  end
  subgraph MSG["User messaging"]
    ANY[many services] --> NS["NotificationService<br/>notifyProfile / notifyRoles / notifyPlatformStaff"]
    NS --> IA[(Notification in-app)]
    NS --> SMS[SmsService → Kavenegar or log]
    NS --> EML[EmailService → SMTP / HTTP / log]
  end
```

Inbound payment webhooks must be **signed and verified** (`common/guards/webhook.guard.ts`, `webhook-signature.util.ts`). A past pentest found 9 unsigned payment webhooks — any new webhook endpoint needs a signature check on day one.

---

## 12. Background jobs (heartbeat map)

All run with `@nestjs/schedule`. **Production runs two pods, so every cron fires twice** — anything that sends SMS/email must claim `Notification.dedupe_key` first. Every job must emit a completion log (Grafana alerts on absence).

| When | Job | Module | What |
| --- | --- | --- | --- |
| every minute | Request counter flush | academy-health | In-memory counts → DB (`increment`, multi-pod safe) |
| every minute | Video transcode | videos/hls | One video → HLS per tick |
| every minute | Group hold sweep | tutoring-groups | Release unpaid seat holds |
| every 5 min | Session reminders | tutoring-groups | Class reminders |
| every 10 min | Site reactivation | academies | Reopen academy at timer |
| every 30 min | Live class notifications | lessons | Starting-soon notices |
| hourly | Token cleanup | auth | Expired refresh tokens |
| hourly | Plan price changes | platform-settings | Apply scheduled price changes |
| 1 AM | Tutoring lifecycle | tutoring | Graduate / complete engagements |
| 2 AM | Ledger payout | payment-providers | Batch due payouts |
| 2 AM | Support sweep | support | Auto-close stale tickets |
| 3 AM | Token cleanup (daily) · Lifecycle sweep · Support-audit retention | auth · academies · support-audit | |
| 4 AM | Request-counter prune · ErrorLog retention (short) · **TrafficLog retention (legal floor 6 months — never shorten)** · Storage reconciliation | academy-health · compliance · common/storage | |
| 9 AM | Subscription reminders | academies | Plan-expiry SMS |
| 10 AM | Quota warnings | academies | 80% storage / traffic |
| monthly | Metric snapshot | platform-metrics | Platform KPIs |

---

## 13. Business capability → backend modules

| Business capability | Modules |
| --- | --- |
| Sign up, login (password or OTP), sessions | auth, otp, captcha, users, profiles |
| Create/run an academy, domain, white-label site | academies, domain, academy-site, ui-template, theme, categories |
| Academy plan, trial, KYC, reactivation | academies, academy-plans*, common (lifecycle, kyc, plan-limits), platform-settings |
| Teachers, staff, roles, permissions | staff, roles, auth (`roles.guard`), common/access-control |
| Course content (course → season → lesson) | courses, seasons, lessons, course-topics, videos, images, Audio, Files, articles |
| Selling: offers, bundles, payment plans, discounts, affiliates | offers, payment-plans, discounts, affiliates, cart, orders, products, shipping |
| Taking payment, receipts, refunds, credit | payments, payment-providers, refunds, student-credit, transactions |
| Paying the academy / teachers | financial, teacher-wallet |
| Free / teacher-granted access, groups | access-grants, student-groups, student-lesson-access, enrollments |
| Live classes, 1:1 and group tutoring | lessons (live), tutoring, tutoring-groups |
| Quizzes, homework, feedback, discussion | quiz, assignments, discussions, qna, reviews |
| Progress, certificates, learning record | progress, certificates, learning-record |
| Communication | notifications, academy-messages, platform-broadcasts, dashboard-banners |
| Support & ticketing | support, support-audit (staff access log) |
| Legal & compliance | legal (consent), compliance (abuse reports, TrafficLog, e-Namad) |
| Monitoring & owner dashboards | platform-admin, platform-health, platform-metrics, platform-storage, academy-health, analytics, dashboard, database |
| Integrations | webhooks (outbound), payment-providers, storage (S3) |

\* `academy-plans` = the **student** subscription products an academy sells. The academy's own subscription to Mentoma is in `academies` + `payments/platform-subscription-payment`.

---

## 14. Data model clusters (150 Prisma models)

| Cluster | Key models |
| --- | --- |
| Identity | User, Profile (one per academy), AdminProfile, Role, RolePermission, Session, RefreshToken, Otp, LoginEvent |
| Tenant | Academy, AcademySetting, AcademySubscription, AcademySubscriptionInvoice, AcademyTrafficUsage, Domain, AcademyPage |
| Content | Course, Season, Lesson, LessonResource, Video, Image, Audio, Document, Article, Template/UITemplate, Theme |
| Selling | Offer, OfferCourse, PaymentPlan(+Enrollment), AcademyPlan(+Course), StudentSubscription, DiscountCode, AffiliateLink |
| Money | Payment, PaymentGateway(+Response), PaymentRoute, PaymentTransaction, LedgerEntry, PaymentWebhookEvent, AcademyWallet, WithdrawalRequest, AcademyBankAccount, RefundRequest, StudentCredit |
| Access | Enrollment, Entitlement, StudentLessonAccess, StudentGroup(+Member/Access) |
| Learning record | Progress, Quiz(+Question/Option/Attempt/Answer), Assignment(+Submission), DiscussionThread/Message, Certificate, LiveSession(+Attendance), LearningActivity, Achievement |
| Tutoring | TutoringOffer, TutoringEngagement, TutoringSession(+Attendance), TutoringGroup(+Slot/Hold), ClassRequest, SessionMaterial, SessionReminder |
| Governance | LegalDocument, LegalAcceptance, AbuseReport, TrafficLog (180 d), ErrorLog (7 d), SupportAccessLog, AcademyPurgeAudit |
| Support & comms | Ticket(+Message/Attachment/Event/Rating), Notification, AcademyMessage, PlatformBroadcast |

Soft-delete models (RLS extension): Profile, Academy, Course, Video, Image, Audio, Document, Article. Audit-logged models: media, Course, Article, Lesson, Product, Academy.

---

## 15. Cross-cutting infrastructure

| Concern | Where | Note |
| --- | --- | --- |
| Logging | `common/logging` | One flat JSON line → stdout (dev) / Loki (prod). Every `(event, action)` is in the generated catalog; run `npm run log:catalog` after adding a log |
| Errors | `common/errors` | Code-based catalog with fa/en messages; use `AppError`, not raw `HttpException` |
| Validation | DTOs + class-validator | Watch the `@IsNumber`-on-cuid trap (ids are strings) |
| Config | `ConfigModule` + `config/region.config.ts` | Region/market config; keep logic market-agnostic |
| Storage | `StorageS3Module`, `storage/` | S3-compatible; nightly reconcile |
| Observability | Sentry (`instrument.ts`), Grafana/Loki (`deploy/`) | `Http.RequestCompleted` per request; do not add per-request success logs |
| Deploy | `deploy/` (k8s, darkube, docker-compose, nginx) | 2 pods → cron duplication |
| Tests | `test/` e2e harness, `test/journeys`, multi-tenant isolation suite | A spec that does not compile reports "0 tests", not a failure |

---

## 16. Solo-developer cheat sheet

**"I need to change X — what else breaks?"**

| Change | Also check |
| --- | --- |
| Who can see a lesson | Only `LessonAccessService`. Then videos, files, quiz, discussions tests |
| A plan cap or price | `plan-limits.types.ts` → seed → `plan-economics.spec.ts` (margin ≤30%) |
| Payment step | verify → settle → fulfil → entitlement → wallet → webhook. Run `payments-money` e2e |
| New endpoint | Role guard server-side · tenant scope · DTO validation · logger event · isolation test |
| New cron | `PlatformJob` marker · heartbeat log · two-pod dedupe |
| New student-facing quiz/grade data | Durability: persisted, retrievable, not cascade-deleted |
| Add a payment provider | Config row + one file in `payment-providers/providers/`; never touch business logic |

**Known traps (from past incidents)**

1. Two RBAC systems: services hardcode role names **and** a DB permission grid; services can override the grid. Built-in roles are immutable. A new module that uses the grid must import `RolesModule`.
2. `payment-providers` is parallel to live `payments` — never both primary.
3. Settlement must write `settlement_snapshot`, or refunds/receipts break.
4. `prisma migrate dev` is broken (shadow DB); use the `prisma-migration` skill.
5. ErrorLog (7 days) and TrafficLog (180 days, legal) must never be merged or shortened.
6. Every cron runs twice (two pods): dedupe notifications.
7. Lesson duration = seconds; course duration = minutes.
8. Ids are cuid strings: never `parseInt` / `@IsNumber` them.

**Reading order for deep understanding (about one week)**

1. Day 1 — `app.module.ts`, `main.ts`, middleware, `JwtAuthGuard`, `prisma-rls.extension.ts`
2. Day 2 — `common/services`: LessonAccess, Entitlement, PlanLimits, academy-lifecycle
3. Day 3 — `payments/` (checkout → verify → settlement → fulfillment) + `financial/`
4. Day 4 — `payment-providers/README.md`, ledger, webhooks
5. Day 5 — courses/lessons/videos/HLS
6. Day 6 — quiz, assignments, progress, certificates, learning-record
7. Day 7 — tutoring, tutoring-groups, live (MeetingLinkService), crons

---

## 17. Refresh recipe

Re-generate the dependency data any time:

```bash
cd Backend/src
grep -rn "@Cron(" --include=*.ts . | grep -v spec          # job list
ls */*.module.ts | wc -l                                    # module count
graphify query "<question>"                                 # relationships from the knowledge graph
```

Update sections 3, 4 and 12 when you add a module, a canonical resolver, or a cron job.
