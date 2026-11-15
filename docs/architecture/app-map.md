# Academy OS — Whole-App Map (Solo-Founder Debug Guide)

> Goal of this file: when a customer reports a bug, find **which page → which API → which backend module** in under a minute, then jump straight to the file.
> Three apps, one backend:
> - **Backend** (NestJS API) — the only source of truth.
> - **AdminPanel** (Next.js) — the academy manager / teacher dashboard (`panel-academy.darkube.ir`).
> - **edusphere** (Next.js) — the public student-facing white-label site (the academy's own domain).

---

## 1. Big picture — how a request flows

```mermaid
flowchart LR
  subgraph Browser
    AP["AdminPanel pages\n(app/(protected)/*)"]
    ED["edusphere pages\n(app/*)"]
  end

  subgraph NextEdge["Next.js (same-origin /api rewrite)"]
    PX["proxy.ts middleware\n(JWT check + redirects)"]
  end

  subgraph API["Backend (NestJS) — global prefix /api"]
    G["JwtAuthGuard\n(re-reads role + is_active from DB each request)"]
    T["Tenant scope\n(X-Academy-ID header + JWT academy)"]
    C["Controllers → Services → Prisma → PostgreSQL"]
  end

  AP -->|"fetch '/api/...' credentials:include\n(HttpOnly JWT cookie)"| PX
  ED -->|"fetch backendApiBaseUrl + X-Academy-ID"| API
  PX -->|rewrite /api → backend| API
  API --> G --> T --> C
```

**Key facts to remember when debugging:**
- Backend mounts **everything under `/api`** (`app.setGlobalPrefix('api')` in [main.ts](../../Backend/src/main.ts#L118)). So controller `@Controller('courses')` = real URL `/api/courses`.
- Auth is an **HttpOnly cookie JWT**, sent automatically via `credentials: 'include'`. There is no Authorization header in the browser. ([api.ts request helper](../../AdminPanel/lib/api.ts#L105))
- **Tenant (which academy)** is resolved from the JWT, but staff/support and edusphere also pass **`X-Academy-ID`** header. If data "belongs to the wrong academy" → look here first. ([client.ts](../../edusphere/lib/api/client.ts#L44), [api.ts](../../AdminPanel/lib/api.ts#L191))
- `JwtAuthGuard` **re-reads `role` + `is_active` from the DB on every request** — demote/disable takes effect on the next request (see memory `rbac-token-staleness-gap`).
- AdminPanel browser calls go to **same-origin `/api`** (so cookies stick to the panel host), then Next rewrites to the backend. edusphere calls the backend origin directly with `X-Academy-ID`. ([api-base-url.ts](../../AdminPanel/lib/api-base-url.ts), [env.ts](../../edusphere/lib/env.ts#L42))

---

## 2. Where the wiring lives (the 4 files you open most)

| Layer | AdminPanel | edusphere | Backend |
| --- | --- | --- | --- |
| API client (all endpoint calls) | [lib/api.ts](../../AdminPanel/lib/api.ts) (~4.3k lines, grouped by domain) | [lib/api/client.ts](../../edusphere/lib/api/client.ts) + [server.ts](../../edusphere/lib/api/server.ts) | — |
| Base URL / tenant | [lib/api-base-url.ts](../../AdminPanel/lib/api-base-url.ts) | [lib/env.ts](../../edusphere/lib/env.ts) | — |
| Route guard | [proxy.ts](../../AdminPanel/proxy.ts) | [proxy.ts](../../edusphere/proxy.ts) | `auth/` guards |
| Pages | `app/(protected)/<domain>/page.tsx` | `app/<domain>/page.tsx` | `src/<domain>/<domain>.controller.ts` |

**Naming is consistent** — this is the shortcut. A domain almost always uses the same word across all layers:
`courses` page → `api.getCourses()` group → `/api/courses` → `Backend/src/courses/courses.controller.ts`.

---

## 3. Domain map (page → API → backend module)

Priority order matches `project-context.md`: Academy ops → Teachers → Live teaching → Students → Growth → Billing → Infra.

### Academy management
| Feature | AdminPanel page | edusphere page | API base path | Backend module |
| --- | --- | --- | --- | --- |
| Academy profile/settings | `settings/academy`, `settings` | `[slug]`, home `/` | `/academies`, `/academies/current` | `academies` |
| Create / onboard academy | `onboarding/create-academy` | — | `POST /academies` | `academies` |
| Platform (super-admin) view | `platform`, `platform/academies`, `platform/pricing` | — | `/academies`, `/platform-settings` | `academies`, `platform-settings` |
| UI template / white-label builder | `settings/ui-template`, `settings/template-covers` | renders `/[slug]` | `/ui-template/*`, `/theme/*` | `ui-template`, `theme` |
| Custom domain | `settings/academy` | — | `/domain/*` | `domain` |
| Support access audit | `support-access-logs` | — | `/support-access-logs` | `support-audit` |
| Webhooks | `academies/[id]/webhooks` | — | `/webhooks/payment`, `/payments/zarinpal` | `payment-providers/webhooks`, `webhooks` |

### Teacher management
| Feature | AdminPanel page | API base path | Backend module |
| --- | --- | --- | --- |
| Teachers list | `users/teachers` | `/users` (role filter) | `users` |
| Teacher join requests | `users/teacher-requests` | `/teacher-requests`, `/teacher-requests/:id/review` | `auth/teacher-request` |
| Teacher payouts / wallet | `teacher-payouts`, `withdrawals` | `/teacher-wallet/payout-requests/*` | `teacher-wallet` |
| Admins / managers | `users/admins`, `users/managers` | `/users` | `users` |

### Live teaching workflows
| Feature | AdminPanel page | edusphere page | API base path | Backend module |
| --- | --- | --- | --- | --- |
| Live session on a lesson | lesson edit pages | course/lesson view | `/lessons/:id/live-session` | `lessons` (+ SMS/attendance, see memory `live-class-sms-and-attendance`) |

### Course & content
| Feature | AdminPanel page | edusphere page | API base path | Backend module |
| --- | --- | --- | --- | --- |
| Courses | `courses`, `courses/create`, `courses/[id]/edit` | `courses`, `courses/[id]` | `/courses`, `/courses/public` | `courses` |
| Seasons (sections) | `courses/[id]/seasons/*` | (inside course) | `/seasons` | `seasons` |
| Lessons | `courses/[id]/seasons/[sid]/lessons/*` | (inside course) | `/lessons` | `lessons` |
| Course Q&A | (course pages) | course page | `/courses/:id/qna/*` | `qna` |
| Bundles | `bundles` | `bundles` | `/bundles` | `bundles` |
| Categories | `categories` | `categories` | `/categories` | `categories` |
| Articles / blog | (none yet) | `articles`, `articles/[id]` | `/articles` | `articles` |
| Media: images / videos / audio / docs | `images`, `videos`, `audios`, `documents` | (consumed in player) | `/images`, `/videos`, `/audios`, `/files` | `images`, `videos`, `Audio`, `Files` |

### Assessment workflows (core per product context)
| Feature | AdminPanel page | edusphere page | API base path | Backend module |
| --- | --- | --- | --- | --- |
| Quizzes (author) | `assignments` + lesson editor | — | `/quizzes/*`, `/quiz-questions/*` | `quiz` |
| Quiz attempts (take/grade) | grade via `assignments` | `/quizzes/:id/attempt`, `/quiz-attempts/:id/*` | `/quiz-attempts/*`, `/quiz-answers/:id/grade` | `quiz` |
| Assignments & submissions | `assignments` | course page | `/assignments/*`, `/assignments/submissions/*` | `assignments` |
| Discussions (attached to attempt/submission) | inline | inline | `/discussions/messages`, `/discussions/threads/:id` | `discussions` |
| Progress / learning record | `students/progress` | account | `/progress` | `progress` |

### Student operations
| Feature | AdminPanel page | edusphere page | API base path | Backend module |
| --- | --- | --- | --- | --- |
| Students list | `students`, `users/students` | — | `/users` | `users` |
| Enrollments | `students/enrollments`, `students/manual-enroll` | `/enrollments` (on buy) | `/enrollments/*`, `/enrollments/manual` | `enrollments` |
| Per-student lesson access overrides | `students/lesson-access` | — | `/student-lesson-access` | `student-lesson-access` (see skill `feature-toggle`) |
| Student groups | (users pages) | — | `/student-groups` | `student-groups` |
| Profiles | `settings/profile`, `user/profile` | `account` | `/profiles`, `/auth/profiles` | `profiles` |

### Growth & monetization
| Feature | AdminPanel page | edusphere page | API base path | Backend module |
| --- | --- | --- | --- | --- |
| Coupons / discounts | `coupons`, `vouchers`, `discounts` | applied at `checkout` | `/discounts/*`, `/discounts/validate` | `discounts` |
| Affiliates | `affiliates`, `my-affiliate` | — | `/affiliates/*` | `affiliates` |
| Analytics | `analytics`, `analytics/{courses,revenue,engagement}` | — | `/analytics`, `/dashboard` | `analytics` |
| Products (physical/digital) | `products`, `products/create`, `products/[id]/edit` | — | `/products` | `products` |

### Billing, payments, money
| Feature | AdminPanel page | edusphere page | API base path | Backend module |
| --- | --- | --- | --- | --- |
| Cart | — | `checkout` (+ `cart-hybrid.ts`) | `/cart/*` | `cart` |
| Checkout / pay | `payments` | `checkout`, `payment/*` | `/payments/checkout`, `/payments` | `payments` |
| Payment callback (gateway return) | `payment/callback` | `payment/{callback,success,failure,bank-redirect}` | `/payments/zarinpal`, `/webhooks/payment` | `payment-providers/webhooks` |
| Payment gateways config | `settings/payment-gateway`, `payments/methods` | — | `/payments/gateways/*` | `payments` |
| Invoices / transactions | `payments/invoices` | — | `/transactions`, `/payments/transactions` | `transactions`, `payments` |
| Refunds | `refunds` | — | `/refunds/payments/:id` | `refunds` |
| Subscriptions (academy's own plan) | `subscriptions`, `plans` | `pricing` | `/academies/current/subscription/*`, `/subscriptions/*` | `subscriptions`, `academy-plans` |
| Plan catalog / pricing | `platform/pricing`, `settings/pricing` | `pricing` | `/platform-settings/plans/*`, `/academy-plans` | `platform-settings`, `academy-plans` |
| Financial back-office | `financial`, `financial/academy/*`, `financial/platform` | — | `/financial/*` | `financial` |
| Shipping (physical products) | (products flow) | — | `/shipping/*` | `shipping` |

### Auth (shared by all apps)
| Feature | AdminPanel page | edusphere page | API base path | Backend module |
| --- | --- | --- | --- | --- |
| Login (password or OTP) | `login`, `admin-login` | `auth/login` | `/auth/login`, `/auth/login-by-{phone,email}-otp`, `/auth/staff/login` | `auth`, `otp` |
| Register | `register` | `auth/register` | `/auth/register` | `auth` |
| Forgot password | `forget-password`, `admin-forget-password` | `auth/forgot-password` | `/auth/forget-password`, `/auth/admin/forget-password` | `auth` |
| OTP send/verify | inline | inline | `/auth/otp/*` | `otp` |
| Pick academy / school | `select-school` | — | `/auth/select-academy`, `/academies/public` | `auth`, `academies` |
| Session / me / refresh | (all) | `account` | `/auth/me`, `/auth/refresh`, `/auth/sessions/*` | `auth` |

### Infra / platform-internal
| Feature | AdminPanel page | API base path | Backend module |
| --- | --- | --- | --- |
| Generic DB admin (model/record CRUD) | `database` | `/database/models/*` | `database` |
| Platform settings | `platform-settings` | `/platform-settings` | `platform-settings` |
| Payment simulator (dev/test) | — | `/payment-simulator` | `payment-simulator` |

> Backend modules with **no direct page** (called indirectly or background): `bootstrap`, `cli`, `common`, `middleware`, `prisma`, `types`, `utils`, `orders`, `payment-plans`, `gateway-responses`, `refunds` is surfaced via `refunds` page.

---

## 4. Debug playbook — "a customer reports X"

```mermaid
flowchart TD
  A[Customer reports a bug] --> B{Which app?\nPanel = staff, edusphere = student}
  B -->|Panel| C[Find page in app/(protected)/DOMAIN]
  B -->|edusphere| D[Find page in app/DOMAIN]
  C --> E[Open lib/api.ts, find the getDOMAIN/ method]
  D --> F[Open lib/api/client.ts, find the call]
  E --> G[Read the path string e.g. '/courses/:id']
  F --> G
  G --> H[Real URL = /api + that path]
  H --> I[Open Backend/src/DOMAIN/DOMAIN.controller.ts]
  I --> J{Bug type?}
  J -->|400 validation| K[Check the DTO — esp. id fields\nsee memory dto-isnumber-cuid-bug]
  J -->|401 everywhere| L[JwtAuthGuard / module missing JwtModule\nsee memory progress-module-jwt-scope-bug]
  J -->|wrong academy data| M[Check X-Academy-ID + tenant scope]
  J -->|access/visibility| N[LessonAccessService / plan limits\nuse feature-toggle skill]
  J -->|money wrong| O[payments/financial + webhooks]
  K & L & M & N & O --> P[Reproduce, fix, add log via structured-logging skill]
```

**Fast triage rules:**
1. **Network tab first.** The failing request's URL already tells you the backend module (`/api/<module>/...`).
2. **400 Bad Request** → it's a DTO. The recurring trap here is cuid string ids validated as `@IsNumber/@IsInt` (memory `dto-isnumber-cuid-bug`). Open `Backend/src/<module>/dto/`.
3. **401 on a whole module** → that module's request-scoped service forces guard re-resolution; the module must import `JwtModule` (memory `progress-module-jwt-scope-bug`).
4. **"I see another academy's data" / "my data is gone"** → tenant scoping. Check `X-Academy-ID` header on the request and the `where: { academy_id }` in the service.
5. **"Student can't open a lesson"** → not a CRUD bug; it's access resolution. Use the `feature-toggle` skill — there is ONE canonical resolver (individual override > drip > available_at), live links are time-gated (memory `lesson-access-and-feature-toggles`).
6. **"Hit a limit / can't add teacher/course"** → `Backend/src/common/services/plan-limits.service.ts` enforces tier caps (memory `v1-iran-first-and-plan-limits`).
7. **Payment didn't credit** → the callback/webhook path, not checkout. Note: `payment-providers` runs **parallel** to the live `PaymentsService`; don't double-credit (memory `payment-providers-abstraction`).
8. **Can't reproduce / silent failure** → add a structured log with the `structured-logging` skill (`logger.event(category, type, fields)`), then read it in Grafana. Background jobs must emit a heartbeat.

---

## 5. Quick reference — full backend route surface

All paths below are prefixed with `/api`.

```
auth            /auth/* , /auth/otp/* , /teacher-requests/*
academies       /academies , /academies/current , /academies/public , /academies/:id/settings
ui-template     /ui-template/* (current, draft, sections, presets, templates, publish)
theme           /theme/current/config(/draft|/publish) , /theme/public/:id/config
domain          /domain/generate-unique-name , /domain/is-valid-private-domain
courses         /courses , /courses/:id , /courses/public(/:id)
seasons         /seasons , /seasons/:id
lessons         /lessons , /lessons/:id , /lessons/:id/live-session , /lessons/:id/quiz
qna             /courses/:courseId/qna/*
quiz            /quizzes/* , /quiz-questions/* , /quiz-attempts/* , /quiz-answers/:id/grade
assignments     /assignments , /assignments/submissions(/:id/grade)
discussions     /discussions/messages , /discussions/threads/:id
progress        /progress
enrollments     /enrollments , /enrollments/manual , /enrollments/recent
student-lesson-access  /student-lesson-access
student-groups  /student-groups
users           /users (+ student/teacher/manager filters)
profiles        /profiles , /profiles/current , /auth/profiles
teacher-wallet  /teacher-wallet/payout-requests/*
affiliates      /affiliates/* (accounts, candidates, my, withdrawals, :id/stats)
analytics       /analytics , /dashboard
products        /products , /shipping/* , /orders
categories      /categories
articles        /articles(/categories|/tags|/:id)
bundles         /bundles
discounts       /discounts , /discounts/validate
cart            /cart , /cart/items , /cart/sync , /baskets
payments        /payments , /payments/checkout , /payments/gateways/* , /payments/transactions/*
payment hooks   /webhooks/payment , /payments/zarinpal
payment-sim     /payment-simulator
transactions    /transactions
refunds         /refunds/payments/:id
subscriptions   /subscriptions/* , /academies/current/subscription/*
academy-plans   /academy-plans , /academy-plans/public
platform-settings  /platform-settings , /platform-settings/plans/*
financial       /financial/* (academy-records, platform-records, formulas, settlement, withdrawals, wallet)
media           /images , /videos , /audios , /files
database        /database/models/* (generic admin CRUD)
support-audit   /support-access-logs
```

---

_Generated from the live codebase on 2026-06-15. Naming convention `page == api group == controller` holds for ~95% of features; the tables above flag the exceptions (e.g. `qna` nested under courses, `quiz` controller has no base path, financial split into academy/platform records)._
