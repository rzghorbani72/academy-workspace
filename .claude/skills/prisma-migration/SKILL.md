---
name: prisma-migration
description: Safely create and apply a Prisma migration in Backend despite the broken `migrate dev` shadow DB. Use when changing prisma/schema.prisma, adding a model/column/index, or applying pending migrations. Avoids the misdated-migration trap and data loss.
---

# Prisma Migration (this repo's safe path)

`prisma migrate dev` is BROKEN here: a misdated migration breaks the shadow DB.
Do NOT run `migrate dev` expecting it to apply cleanly. Use the create-only +
deploy flow below.

Run everything from `Backend/`.

## Safe workflow

1. Edit `prisma/schema.prisma`.
2. Generate the migration SQL WITHOUT applying it:
   ```bash
   npx prisma migrate dev --create-only --name <descriptive_snake_case_name>
   ```
   This writes the SQL file but does not touch the DB (sidesteps the shadow-DB break).
3. REVIEW the generated SQL before applying:
   - Confirm no unintended `DROP` / data loss.
   - Preserve data when modifying/dropping columns (add column nullable + backfill
     + then constrain, rather than drop-and-recreate).
   - Avoid irreversible operations; plan a rollback path.
4. Apply it:
   ```bash
   npx prisma migrate deploy
   npx prisma generate
   ```
5. If you need custom/raw SQL, edit the create-only migration file directly before
   `deploy`.

## Naming

Descriptive snake_case: `add_user_email_index`, `add_academy_feature_toggles`.
Match the existing `prisma/migrations/<timestamp>_<name>` convention.

## Drift & verification

- Check drift with `prisma migrate diff` when unsure the DB matches the schema.
- New models still need module wiring + DTOs (see nest-feature skill).
- If the new/changed model has its own `academy_id` column, it needs
  `ENABLE ROW LEVEL SECURITY` + a `tenant_isolation` policy in the same
  migration (pattern: `prisma/migrations/20260920090000_enable_rls_tenant_policies`).
  Run `pnpm rls:check` — it fails if any `academy_id` table is missing RLS.

## Seed gotcha

Seeding has known pitfalls in this repo — verify the seed runs after applying a
migration that changes seeded models; don't assume `prisma db seed` is clean.

## After applying

Report the brief commit message (per commit-summary skill). Test on staging
before production.
