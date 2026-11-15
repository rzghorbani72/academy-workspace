---
name: journey-e2e
description: Write or extend user stories and P0/P1 e2e journey tests for Backend (Jest), AdminPanel and edusphere (Playwright). Use when adding a user journey, a pillar test, a Playwright spec, or when asked for "user stories", "journeys", "e2e", "reliable tests". Applies this repo's rules on top of the global playwright-e2e-tester and running-e2e-tests skills.
---

# Journey e2e (repo rules win)

Use the global skills `playwright-e2e-tester` and `running-e2e-tests` for general Playwright craft
(page objects, fixtures, web-first assertions, failure artifacts). **Where they clash, these rules win.**

## 1. Start from the story, not the screen

Stories live in `docs/testing/user-stories.md`. Every story has:

- As **[role] in [academy]**, I **[goal]**, so that **[outcome]**
- **Given / When / Then**: the visible result **and** the saved data
- **Must not happen**: the negative case (other academy, demoted role, double credit, lost record)
- **Covered by**: the spec path. A story without a spec is a gap; say so.

Tiers: **P0** = Execution Pillars (isolation, money, access control, learning record, lapse).
**P1** = core loop journeys (manager time-to-value, purchase → learn, assessment loop, live class,
tutoring). Everything else: smoke only.

## 2. Put the assertion at the cheapest layer that proves it

- Data rules, money, isolation, roles → **Backend Jest e2e** (`Backend/test/`). Fast and exact.
- What the person sees and clicks → **Playwright** (`e2e/journeys/`). Keep UI journeys few.
- Never test a pillar in the UI only.

## 3. Backend (Jest) rules

- Reuse helpers: `bootCast()` / `closeCast()` / `purgeAcademies()` / `makeCourse` / `makeLesson` /
  `publishQuiz` (`test/helpers/academy-fixtures.ts`), `buy` / `useBitPayRail` (`payment-fixtures.ts`),
  `makeLiveCourse` / `createGroupClass` (`live-fixtures.ts`), `E2EHarness` (`harness.ts`).
- `process.env.NODE_ENV = 'development'` is the first line of a spec (CSRF dev-bypass).
- RLS is strict in tests: wrap direct service calls in `runAsPlatform(...)`.
- Assert the saved rows, not only the status code. Count before = after for "nothing changed".
- Never hardcode prices, plan caps or ids — read them from the response or `PLAN_CATALOG`.
- No silent skips (`if (!x) return`): a test that can skip itself is a fake pass.
- P0 specs go into `test:e2e:pillars` (every push). Journeys run nightly (`journeys-nightly`).

## 4. Playwright rules (override the global skills)

- **Selectors:** `getByRole` / `getByLabel` first, `data-testid` only where no role fits. Not testid-first.
  UI copy is Persian (`fa-IR`) — match i18n strings; numbers render as Persian digits.
- **Browser:** Chrome only (`channel: 'chrome'`). No Firefox/WebKit/viewport matrix.
- **Waits:** never `waitForTimeout`; avoid `networkidle`. Wait on a locator, URL or response.
- **Sessions:** max 2 per person → one seeded person per serial spec file.
- **Data:** `pnpm --dir Backend e2e:seed` writes `Backend/.e2e-seed.env`; both configs load it.
  Re-seed before each run.
- **Tags in titles:** `@p0`, `@p1`, `@smoke`, `@backend` (needs a live API; guard with
  `test.skip(!process.env.E2E_BACKEND, ...)`). Run with `pnpm test:e2e:p0` / `test:e2e:p1`.
- **Failure artifacts** are on by config (screenshot, video, trace on failure). Don't add them per test.
- Golden path (`AdminPanel/e2e/golden-path`, cold start, fake S3 + fake Saman) runs by hand
  (`pnpm test:e2e:golden`) and nightly; it is excluded from the default run.

## 5. Before you call it done

- Run each new spec **3×** (`--repeat-each=3` for Playwright, a loop for Jest). Flaky = not done.
- If a test finds a real pillar bug, fix it in `src` and note it in the story doc.
- Update `docs/testing/user-stories.md` (Covered by) and `docs/testing/e2e-journeys.md`.

Known traps: [[e2e-stale-fixture-traps]], [[journey-e2e-suites]], `/api` vs `/v1` prefix,
quizzes are off by default (`enableQuizzes`), required text min 2 chars.
