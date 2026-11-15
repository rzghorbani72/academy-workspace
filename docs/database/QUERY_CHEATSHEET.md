# Database Query Cheatsheet

Quick, copy-paste SQL queries for this project's actual database. For general
Prisma commands (migrations, generate, studio) see
[PRISMA_DATABASE_GUIDE.md](./PRISMA_DATABASE_GUIDE.md). This file is about
**looking at real data fast** — debugging a support ticket, checking a
payment, checking tenant isolation.

## Connect

Local dev DB (from `Backend/.env`):

```bash
psql "postgres://postgres:1993@127.0.0.1:5432/skillforge_db"
```

Or pipe a query straight from the shell:

```bash
psql "$DATABASE_URL" -c "SELECT count(*) FROM \"Store\";"
```

Or through Prisma (no local `psql` needed):

```bash
cd Backend
npx prisma db execute --stdin <<< 'SELECT count(*) FROM "Store";'
```

**Table names are PascalCase and case-sensitive** — always double-quote them
(`"Store"`, `"User"`, `"Payment"`), or Postgres will look for the lowercase
version and fail. Column names are snake_case and do **not** need quoting
(`academy_id`, `created_at`).

## Naming you need to know

- **`Academy` model → `"Store"` table.** Historical name, only this one model is remapped. Everywhere else the table name matches the model name.
- **`Profile`, not `User`.** `User` is the login identity (email/phone). `Profile` is a user's role *inside one academy* (student, teacher, manager) and is what everything (enrollments, payments, submissions) actually links to via `profile_id`.
- A `User` can have many `Profile` rows (one per academy they belong to).

## Handy queries

### Find an academy

```sql
SELECT id, name, slug, is_active, subscription_plan, subscription_expires, frozen_at
FROM "Store"
WHERE slug = 'my-academy-slug';
```

### Find a user by email or phone

```sql
SELECT id, email, phone_number, is_active, created_at
FROM "User"
WHERE email = 'someone@example.com' OR phone_number = '09120000000';
```

### All profiles (roles) a user holds, across academies

```sql
SELECT p.id AS profile_id, p.display_name, r.name AS role, s.name AS academy_name, p.is_active
FROM "Profile" p
JOIN "Role" r ON r.id = p.role_id
LEFT JOIN "Store" s ON s.id = p.academy_id
WHERE p.user_id = '<user_id>';
```

### Everyone in one academy, by role

```sql
SELECT p.id, p.display_name, r.name AS role, p.is_active, p.created_at
FROM "Profile" p
JOIN "Role" r ON r.id = p.role_id
WHERE p.academy_id = '<academy_id>'
ORDER BY r.name, p.created_at;
```

### A student's course enrollments

```sql
SELECT e.id, c.title, e.status, e.progress_percent, e.enrolled_at, e.expires_at
FROM "Enrollment" e
JOIN "Course" c ON c.id = e.course_id
WHERE e.profile_id = '<profile_id>'
ORDER BY e.enrolled_at DESC;
```

### Payments for a given profile (student)

```sql
SELECT id, amount, currency, status, payment_method, gateway, paid_at, created_at
FROM "Payment"
WHERE profile_id = '<profile_id>'
ORDER BY created_at DESC;
```

### All payments for an academy (join through Profile)

```sql
SELECT pay.id, pay.amount, pay.status, pay.paid_at, pr.display_name AS student
FROM "Payment" pay
JOIN "Profile" pr ON pr.id = pay.profile_id
WHERE pr.academy_id = '<academy_id>'
ORDER BY pay.created_at DESC
LIMIT 50;
```

### Active tutoring seat count for an academy

This is the number the plan cap (`PlanLimitsService.countTutoringStudents`)
is enforced against — distinct students with a live (`PENDING`/`ACTIVE`)
engagement still within its term:

```sql
SELECT count(DISTINCT student_profile_id) AS active_tutoring_seats
FROM "TutoringEngagement"
WHERE academy_id = '<academy_id>'
  AND status IN ('PENDING', 'ACTIVE')
  AND (ends_at IS NULL OR ends_at > now());
```

### Academy subscription/plan status

```sql
SELECT id, name, subscription_plan, subscription_expires, frozen_at, trial_started_at
FROM "Store"
WHERE id = '<academy_id>';
```

### Ledger balance check for an academy (money movement audit)

```sql
SELECT type, settlement_status, sum(amount) AS total
FROM "LedgerEntry"
WHERE academy_id = '<academy_id>'
GROUP BY type, settlement_status
ORDER BY type;
```

### Open support tickets

```sql
SELECT id, subject, status, scope, created_at
FROM "Ticket"
WHERE status != 'CLOSED'
ORDER BY created_at ASC;
```

### Recent activity, quick pulse check

```sql
SELECT category, type, created_at
FROM "LearningActivity"
ORDER BY created_at DESC
LIMIT 20;
```

### Sanity check: no cross-tenant leak

Every row below should belong to the SAME academy — if this returns any
`academy_id` other than the one you expect, that's a tenant-isolation bug:

```sql
SELECT DISTINCT p.academy_id
FROM "Enrollment" e
JOIN "Profile" p ON p.id = e.profile_id
JOIN "Course" c ON c.id = e.course_id
WHERE c.academy_id != p.academy_id;
```

## Useful `psql` shortcuts

```
\dt               -- list all tables
\d "TableName"     -- describe a table's columns/indexes
\x                -- toggle expanded output (readable for wide rows)
\q                -- quit
```
