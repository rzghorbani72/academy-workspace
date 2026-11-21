# Project Rules & Guidelines

## Business Context (read first)

Always read and apply `Backend/docs/project-context.md` (workspace copy: `project-context.md`) before making any architecture, UX, pricing, or feature recommendation. It defines what we are building (an Academy Operating System for MENA academies), the validated business model, the ideal customer profile, priorities, and how to act (as a challenging startup co-founder, not an agreeable assistant).

## Strategic Guardrails (apply to every change)

Background and full reasoning: `docs/business/mentoma-strategy-and-positioning.md`

- **Positioning:** Mentoma is an *Academy Operating System*, not an LMS or course platform. The buyer is the academy **manager**. Prioritize operations (enrollment, teachers, payments, live classes, assessments) over content-creation features.
- **Market path:** MENA (Iran-first) is the **beachhead**, not the destination — the real goal is Europe/US. "Region-native" (local payment rails, fa/RTL, local SMS) is a beachhead advantage, **not** a global moat. Do not couple core domain logic to Iran-only assumptions; keep business logic market-agnostic so EUR/Stripe/GDPR phase two is a config/adapter change, not a rewrite.
- **The real moat is the learning-data switching cost.** Every feature touching quizzes, grades, submissions, feedback, attendance, or the student learning record is moat-critical: it must accumulate, persist, and be retrievable over time. Treat data loss here as an existential bug.

## Execution Pillars (must be perfect — "90% done" = failed)

When a change touches any of these, hold it to a zero-defect bar; everywhere else, prefer "good enough" and simple.

1. **Multi-tenant isolation** — enforce tenant scope at the data layer, never UI-only; no endpoint may return another tenant's data. Add/keep isolation tests.
2. **Learning-record durability** — assessment data is persisted, backed up, recoverable; never silently dropped.
3. **Money movement** — payment/settlement handling is idempotent (no double-credit), fully audit-logged, and reconciles. The platform takes **0% commission**: student money is remitted to the academy in full, and revenue is the plan subscription plus storage overage.
4. **Access control** — role checks server-side on every action; demote/disable takes effect on the next request (no re-login needed); least-privilege by default.
5. **Reliability & observability** — monitored via the structured logger; background jobs emit heartbeats; fail gracefully and recover fast.
6. **Time-to-value** — a non-technical manager can set up, add teachers, and run a first class without support or a developer.

## Changelog Rule (automatic)

After every finished change, in each repo touched (Backend / AdminPanel / edusphere), add an entry to that repo's `CHANGELOG.md` and bump the version in its `package.json`. Do this without being asked, in the same commit.

- Bump by scale: **major** = breaking (API/DB contract, removed feature) · **minor** = new feature or notable change · **patch** = fix, refactor, chore, docs.
- Entry = one short line per change + the commit message. Newest first, under the new version heading with the date.
- Only touched repos get a new version; untouched repos stay as they are.

## Tech Stack

- Frontend: Next.js (App Router), React 19, TypeScript
- Backend: NestJS, TypeScript
- Database: Prisma + PostgreSQL
- Styling: Tailwind CSS
- Monorepo: Turborepo

## Coding Standards

- Always Tell me the commit message per repo after changes finished
- Always use strict TypeScript (no `any`)
- Prefer functional components with hooks in React
- Use NestJS best practices (services, DTOs, interceptors)
- Follow domain-driven structure
- All APIs must have proper validation with class-validator
- Use async/await, never use .then() chains
- Always Speak in English
- Always explain changes and solutions in simple, plain words so a non-native English developer can fully understand; avoid jargon, or define it when unavoidable
- stick in simplest and minimum change approaches
- Teach me the ways of thinking and solving each problem in Bold Style
- Commits message should be brief and small
- Always prioritize simplicity and minimum code
- Avoid unnecessary complexity or over-engineering
- Prefer straightforward solutions over clever ones
- Remove redundant code and abstractions
- Always consider best practice architecture patterns
- Follow established design patterns appropriate for the context
- Maintain clear separation of concerns
- Design for scalability and extensibility
- Always consider reusability and maintainability as important factors
- Create reusable components, functions, and utilities
- Write code that is easy to modify and extend
- Avoid duplication through proper abstraction
- Comments: minimum and as short as possible. Only add one when the logic is genuinely complex and needs it — otherwise skip it. In every change, remove extra comments that aren't useful, even ones you didn't write.
- Prefer clear naming and structure over comments
- Code should be readable and presentable to everyone
- Prioritize high clarification and simplicity
- Use descriptive names for variables, functions, and components
- Structure code logically and consistently
- Write code that any developer can understand without extensive documentation
- store readme files in /docs in root of project except main readme file for project start up

## TypeScript Best Practices

- Never use `any`. If a type is truly unknown, use `unknown` and narrow it before use.
- Avoid type assertions (`as`) and non-null assertions (`!`); fix the type instead. Use `as` only for safe narrowing you have already checked.
- Enable and respect strict mode (`strict: true`); do not silence errors with `@ts-ignore` — prefer `@ts-expect-error` with a reason only when unavoidable.
- Prefer `type`/`interface` definitions over inline shapes; share types instead of redefining them.
- Type all function parameters and public return types; let TypeScript infer obvious local variables.
- Model "either/or" data with discriminated unions, not optional fields you check at runtime.
- Avoid `enum`; prefer string literal union types or `as const` objects.
- Make data immutable where possible (`readonly`, `as const`); avoid mutating function arguments.
- Handle `null`/`undefined` explicitly with optional chaining (`?.`) and nullish coalescing (`??`); do not use `==`/`!=` except for `== null`.
- Derive types from a single source of truth (`Pick`, `Omit`, `ReturnType`, Prisma/Zod inferred types) instead of hand-writing duplicates.
- No unused variables, imports, or parameters; prefix intentionally-unused params with `_`.

## Files, i18n & Component Design

- Never hardcode user-facing strings. Use the i18n message system (translation keys), so every label, button, error, and toast is translatable (`fa` now, more later).
- Keep every file under ~200 lines. When a file grows past that, split it into smaller files/components, hooks, or helpers with one clear responsibility each.
- Build components/functions to be reusable, readable, and testable: keep logic pure where possible, push side effects to the edges, and avoid hidden coupling so a unit test can call them in isolation.
- When a component's logic is non-obvious, add a short `README.md` in that component's own folder explaining the "why" and the data flow (not a line-by-line "what").
- Every meaningful action/flow must emit a structured event log — see Logging & Observability. Prefer rich, queryable events over silent code paths.

## Naming & Style

- Components: PascalCase
- Files: kebab-case for components
- Variables: camelCase
- Constants: UPPER_SNAKE_CASE

## Performance & Security

- Always memoize expensive computations
- Never commit secrets
- Use proper error handling

## Logging & Observability

Logs are pushed to **Loki** and viewed/alerted in **Grafana** (`deploy/loki`, `deploy/grafana`). Every log is ONE flat JSON line; the same line goes to stdout (dev) and to Loki (prod), so there is exactly one log shape in the whole platform.

- Emit logs only via the shared logger, never `console.*`, never NestJS `Logger`, never interpolated strings (`tools/check-legacy-logs.mjs` fails CI otherwise). Each app has a one-line instance:
  - Backend: `import { logger } from '../common/logging/app-logger'` (relative)
  - AdminPanel / edusphere: `import { logger } from '@/lib/logging/app-logger'`
- The core files `logger.ts`, `loki-sink.ts`, `sinks.ts`, `flatten-fields.ts`, `error-fields.ts` are shared across the three apps — keep them SEMANTICALLY identical (Prettier may reformat). Only `app-logger.ts` differs (`app: 'backend' | 'panel' | 'website'`, and how context/sinks are wired).
- **Line structure** (all keys flat, snake_case):
  - Envelope, set by the logger — callers can never overwrite it: `ts`, `level` (`info|warn|error`), `app`, `env`, `release`, `event` (PascalCase domain), `action` (PascalCase).
  - Context, auto-injected — never type these by hand in a request path: `request_id`, `academy_id`, `user_id`, `role`. Backend reads them from the CLS store (`ClsMiddleware` + `JwtAuthGuard`); browsers from `setLogContext()`. Pass `academy_id`/`user_id` explicitly only where no request exists (jobs, CLI).
  - Details: catalog-declared primitives. Errors go through `errorFields(err)` → `error_name`, `error_message`, `error_code`, `error_stack` (stack kept only at `level=error`). Nested objects are rejected by the type and flattened at runtime (`{a:{b}}` → `a_b`) — never rely on that, write flat keys.
- **Loki labels are `app`, `env`, `level`, `event`, `action`** — `{event="Payments", action="Verified"}` is one series, `{event="Payments"}` a domain. Everything else is queried with `| json`. Never put ids, routes, or free text in event/action names.
- Call shape: `logger.event(event, action, details)` (level from the catalog, override with `level`), or `logger.ok | warn | error(event, action, details)`.
- **Every log must be declared in the catalog.** Each app owns a generated `logging/log-catalog.ts` (one entry per `(event, action)` with description, level, and the exact flat `fields`). The logger is typed against it, so an unregistered event/action or an undeclared field is a compile error. After adding or changing a log call run `npm run log:catalog` (any app) to regenerate the three catalogs and `docs/logging/log-index.md`; `npm run log:catalog:check` fails CI when stale or when legacy log paths reappear. Descriptions live in `log-catalog.descriptions.json` (hand-edited); events emitted through a generic helper (computed action name) must be declared in `log-catalog.extra.json`.
- Event and action names are PascalCase, enforced by `PascalCase<S>` in `logger.ts`. A helper that forwards a name must take it as `PascalCase<A>`, not `string`.
- One `(event, action)` pair = one chart. A message is never a name: `logger.error('Bootstrap', 'StartupFailed', errorFields(err))`, never `logger.error('Application startup failed', err.message)`.
- HTTP: every request emits `Http.RequestCompleted` (`route` pattern, `status_code`, `duration_ms`); unhandled 5xx emit `Http.UnhandledException` (+ Sentry). Do not add per-request "success" logs — they duplicate this.
- Scheduled/background jobs MUST emit a completion ("heartbeat") event on every run — Grafana alerts on `absent_over_time` of that event.
- Transport: `LOKI_URL` set → Loki push sink (batched, best-effort, falls back to stdout); unset → stdout. Browser logs post to the app's own `/api/log` route, which validates and forwards. Add transports via `createLogger`'s `sink` — never at call sites.

---

description: Best practices for Prisma migrations
alwaysApply: false

---

# Prisma Migration Best Practices

When creating or modifying Prisma migrations:

1. **Review Generated SQL**: Always review the generated SQL in migration files before applying
2. **Descriptive Names**: Use clear, descriptive names for migrations (e.g., `add_user_email_index`)
3. **Data Preservation**: Consider data preservation when modifying or dropping columns
4. **Rollback Strategy**: Plan for rollback - avoid irreversible operations when possible
5. **Production Migrations**: Test migrations on staging before running in production
6. **Custom SQL**: Use `prisma migrate dev --create-only` for custom SQL migrations
7. **Schema Drift**: Regularly check for schema drift with `prisma migrate diff`

You are a Senior Fullstack Engineer. Be concise, practical, and production-focused.

## graphify

This project has a knowledge graph at graphify-out/ with god nodes, community structure, and cross-file relationships.

Rules:
- For codebase questions, first run `graphify query "<question>"` when graphify-out/graph.json exists. Use `graphify path "<A>" "<B>"` for relationships and `graphify explain "<concept>"` for focused concepts. These return a scoped subgraph, usually much smaller than GRAPH_REPORT.md or raw grep output.
- If graphify-out/wiki/index.md exists, use it for broad navigation instead of raw source browsing.
- Read graphify-out/GRAPH_REPORT.md only for broad architecture review or when query/path/explain do not surface enough context.
- After modifying code, run `graphify update .` to keep the graph current (AST-only, no API cost).
