---
name: nest-feature
description: Scaffold a new NestJS domain module in Backend/src following this project's domain-driven structure. Use when adding a backend feature, entity, or resource (controller + service + DTOs + module wiring) with strict TypeScript and class-validator.
---

# NestJS Feature Module

Create backend features the way the rest of `Backend/src` is structured. One
folder per domain (e.g. `otp/`, `payments/`, `enrollments/`).

## Layout to produce

```
Backend/src/<feature>/
  <feature>.module.ts
  <feature>.controller.ts
  <feature>.service.ts
  dto/
    create-<feature>.dto.ts
    update-<feature>.dto.ts
  <feature>.service.spec.ts        # add tests if the feature has logic worth covering
```

## Rules (non-negotiable for this repo)

- Strict TypeScript — NEVER use `any`.
- async/await only — never `.then()` chains.
- All inputs validated with `class-validator` DTOs. Watch number fields: use
  `@IsNumber()` / `@Type(() => Number)` correctly (a past bug used the wrong
  validator on `academy_id`).
- Keep separation of concerns: controller = HTTP only, service = business logic,
  DTO = validation. No Prisma calls in controllers.
- Inject `PrismaService` via `PrismaModule` (import it in the module).
- Multi-tenant: tenant scope comes from the JWT only. Scope every query by the
  academy from the authenticated context — never trust an academy id from the body.
- Plan/feature gating lives in the canonical services — reuse
  `PlanLimitsService` (`common/services/plan-limits.service.ts`) and the lesson-access
  resolver instead of re-implementing limits.
- Add structured logs via the shared logger for anything operationally meaningful
  (see the structured-logging skill).
- Minimal code, minimal comments. Self-documenting names over comments.

## Module wiring pattern

Follow existing modules: declare `imports` (PrismaModule + any dependency
modules), `controllers`, `providers`, and `exports` (export the service if other
modules consume it). Register the new module in `app.module.ts`.

## Steps

1. Confirm the domain name and the entity fields with the user if unclear.
2. Check `prisma/schema.prisma` for the model — add a migration via the
   prisma-migration skill if a new model/column is needed.
3. Generate the folder + files above.
4. Wire the module into `app.module.ts`.
5. Report the brief commit message (per commit-summary skill).
