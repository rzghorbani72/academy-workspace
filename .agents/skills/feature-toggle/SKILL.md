---
name: feature-toggle
description: Reason about and modify lesson access, academy feature toggles, and plan-tier limits in Backend. Use when touching who-can-see-a-lesson logic, enrollment/subscription/live toggles, drip/availability gating, or plan caps. Routes all decisions through the canonical resolvers instead of re-implementing access rules.
---

# Feature Toggles & Access Control

Access decisions in this repo are subtle and must go through ONE canonical place
each. Do not re-implement these rules inline.

## Canonical sources (do not duplicate)

- **Lesson access resolver** — `Backend/src/common/services/lesson-access.service.ts`
  (the canonical 180-line resolver). `lessons/lesson-access.service.ts` is just a
  thin re-export — import from `common/services` for new code.
- **Academy feature toggles** — `Backend/src/common/services/academy-features.service.ts`
  + `academies/dto/academy-features.dto.ts`. Toggle CRUD lives in
  `academies/academies.service.ts`.
- **Plan-tier limits** — `Backend/src/common/services/plan-limits.service.ts`
  (teacher/course/video/storage caps per Starter/Growth/Pro; market-agnostic).

## Lesson access rules (resolver behavior — preserve these)

- An **individual per-student override wins** over everything else.
- Otherwise gating combines **drip** + **`available_at`** (time-based release).
- Live-class links are **time-gated** — only valid in their window.
- Resolve access here; callers ask the resolver, they do not re-derive it.

## Academy feature toggles

- Toggles: enrollment, subscription, live (per academy).
- Disabling a feature uses a **grandfather cascade**: existing access is preserved
  for already-enrolled/subscribed students; the toggle blocks NEW access. When you
  change toggle logic, keep the grandfather behavior — do not retroactively revoke.

## Plan limits

- Enforce caps via `PlanLimitsService`, never with hardcoded numbers.
- Limits are tied to plan tier and are the same across markets (Iran v1 / MENA
  phase 2). Pricing/markets differ; the caps do not.

## Workflow

1. Identify which decision it is: lesson access, academy toggle, or plan cap.
2. Read the matching canonical service first; extend it rather than branching
   logic into a controller or another service.
3. Preserve override-wins, drip+available_at, time-gated live links, and the
   grandfather cascade.
4. Add a structured log for the gate decision if it's operationally meaningful
   (see structured-logging skill).
5. Report the brief commit message (per commit-summary skill).
