# Prisma & Database Management Guide

A practical daily reference guide for managing, querying, and troubleshooting your PostgreSQL database using Prisma ORM without external GUI tools.

---

## Table of Contents
1. [Database Connection Setup](#setup)
2. [Schema & Migrations](#migrations)
3. [Query Operations (CRUD)](#crud)
4. [Relations & Joins](#relations)
5. [Advanced Queries](#advanced)
6. [Common Patterns](#patterns)
7. [Troubleshooting](#troubleshooting)

---

## 1. Setup - Database Connection

### Environment Configuration

**`.env` file setup:**
```env
# PostgreSQL connection
DATABASE_URL="postgresql://username:password@localhost:5432/database_name?schema=public"
```

### Connect to Database via CLI

**Check current database connection:**
```bash
npx prisma db execute --stdin < query.sql
```

**Test connection:**
```bash
npx prisma db execute --stdin
# Then type your SQL query and Ctrl+D
```

---

## 2. Schema & Migrations

### Understanding Prisma Schema Structure

**Basic schema example:**
```prisma
// prisma/schema.prisma
datasource db {
  provider = "postgresql"
  url      = env("DATABASE_URL")
}

model User {
  id    Int     @id @default(autoincrement())
  name  String
  email String  @unique
  posts Post[]  // relation
}

model Post {
  id   Int    @id @default(autoincrement())
  title String
  userId Int
  user  User   @relation(fields: [userId], references: [id])
}
```

### Migration Commands (Order of Execution)

**1. Create migration from schema changes:**
```bash
npx prisma migrate dev --name add_new_field
```
- Generates SQL migration file
- Applies to development database
- Generates Prisma Client
- **Use this daily** when changing schema

**2. Create migration without applying (review first):**
```bash
npx prisma migrate dev --create-only --name migration_name
```
- Only creates migration file without applying
- Good for reviewing generated SQL
- Then apply manually after review

**3. Apply pending migrations:**
```bash
npx prisma migrate deploy
```
- Applies all unapplied migrations
- **Use in staging/production**
- Safe operation - idempotent

**4. Check migration status:**
```bash
npx prisma migrate status
```
- Shows all migrations and their status
- Detects schema drift
- Identifies unapplied migrations

**5. Resolve migration conflicts:**
```bash
npx prisma migrate resolve --rolled-back "20240518120000_migration_name"
```
- Marks migration as rolled back
- Use when migration failed

**6. Reset database (⚠️ development only):**
```bash
npx prisma migrate reset --force
```
- ⚠️ **DANGEROUS** - deletes all data
- Only for development
- Resets schema & applies all migrations
- Runs seed script if exists

**7. Diff schema versions:**
```bash
npx prisma migrate diff --from-schema-datasource --to-schema-file ./schema_new.prisma
```
- Compare current vs new schema
- See generated SQL before applying

---

## 3. CRUD Operations

### Generate & Format Schema

**Format schema file:**
```bash
npx prisma format
```
- Auto-formats prisma schema
- Run before committing

**Generate Prisma Client:**
```bash
npx prisma generate
```
- Updates generated types
- Run after schema changes
- Usually auto-run with migrate

### Access Database via Prisma Studio

**Open interactive database UI:**
```bash
npx prisma studio
```
- Opens browser UI at `http://localhost:5555`
- View, create, edit records visually
- Export data

### TypeScript Query Examples

**CREATE (Insert):**
```typescript
// Single record
const user = await prisma.user.create({
  data: {
    name: "John Doe",
    email: "john@example.com",
  },
});

// Multiple records
const users = await prisma.user.createMany({
  data: [
    { name: "User1", email: "user1@example.com" },
    { name: "User2", email: "user2@example.com" },
  ],
  skipDuplicates: true, // skip if unique constraint exists
});
```

**READ (Query):**
```typescript
// Get single record
const user = await prisma.user.findUnique({
  where: { id: 1 },
});

// Get first matching record
const user = await prisma.user.findFirst({
  where: { email: "test@example.com" },
});

// Get all records
const users = await prisma.user.findMany();

// Get with filters
const users = await prisma.user.findMany({
  where: {
    email: { contains: "@gmail.com" },
    name: { startsWith: "John" },
  },
});

// Get with pagination
const users = await prisma.user.findMany({
  skip: 10,      // offset
  take: 20,      // limit
  orderBy: { createdAt: "desc" },
});

// Count records
const count = await prisma.user.count({
  where: { status: "active" },
});
```

**UPDATE (Modify):**
```typescript
// Update single record
const user = await prisma.user.update({
  where: { id: 1 },
  data: {
    name: "Jane Doe",
    email: "jane@example.com",
  },
});

// Update or create
const user = await prisma.user.upsert({
  where: { email: "user@example.com" },
  update: { name: "Updated Name" },
  create: { name: "New User", email: "user@example.com" },
});

// Update multiple records
const result = await prisma.user.updateMany({
  where: { status: "inactive" },
  data: { status: "active" },
});
```

**DELETE (Remove):**
```typescript
// Delete single record
const user = await prisma.user.delete({
  where: { id: 1 },
});

// Delete multiple records
const result = await prisma.user.deleteMany({
  where: { status: "archived" },
});
```

---

## 4. Relations & Joins

### Schema Definitions

**One-to-Many Relation:**
```prisma
// User has many Posts
model User {
  id    Int     @id @default(autoincrement())
  name  String
  posts Post[]  // implicit relation
}

model Post {
  id    Int     @id @default(autoincrement())
  title String
  userId Int
  user  User    @relation(fields: [userId], references: [id])
}
```

**Many-to-Many Relation:**
```prisma
// Students take many Courses, Courses have many Students
model Student {
  id      Int     @id @default(autoincrement())
  name    String
  courses StudentCourse[] // implicit join
}

model Course {
  id       Int     @id @default(autoincrement())
  title    String
  students StudentCourse[] // implicit join
}

// Explicit join table
model StudentCourse {
  id        Int     @id @default(autoincrement())
  studentId Int
  courseId  Int
  student   Student @relation(fields: [studentId], references: [id])
  course    Course  @relation(fields: [courseId], references: [id])
  enrolledAt DateTime @default(now())

  @@unique([studentId, courseId]) // prevent duplicates
}
```

**Self-Relation (Hierarchical):**
```prisma
model Category {
  id       Int        @id @default(autoincrement())
  name     String
  parentId Int?       // nullable for root categories
  parent   Category?  @relation("CategoryParent", fields: [parentId], references: [id])
  children Category[] @relation("CategoryParent")
}
```

### Query Relations

**Include related data:**
```typescript
// Get user with all posts
const user = await prisma.user.findUnique({
  where: { id: 1 },
  include: {
    posts: true,
  },
});

// Get user with specific fields from relation
const user = await prisma.user.findUnique({
  where: { id: 1 },
  include: {
    posts: {
      select: { id: true, title: true }, // only these fields
      where: { published: true },         // filter related
      orderBy: { createdAt: "desc" },
      take: 5,                            // limit
    },
  },
});
```

**Select specific fields (exclude relation):**
```typescript
// Only get specific fields
const user = await prisma.user.findUnique({
  where: { id: 1 },
  select: {
    id: true,
    name: true,
    email: true,
    // Posts relation not included
  },
});
```

**Query through relation (filter by related data):**
```typescript
// Get users with published posts
const users = await prisma.user.findMany({
  where: {
    posts: {
      some: { published: true }, // has at least one published post
    },
  },
  include: { posts: true },
});

// Get users with no posts
const users = await prisma.user.findMany({
  where: {
    posts: {
      none: {},
    },
  },
});

// Get users with all posts published
const users = await prisma.user.findMany({
  where: {
    posts: {
      every: { published: true }, // all posts are published
    },
  },
});
```

**Many-to-Many queries:**
```typescript
// Get student with all courses
const student = await prisma.student.findUnique({
  where: { id: 1 },
  include: {
    courses: {
      include: {
        course: true, // get course details
      },
    },
  },
});

// Get courses for a student
const courses = await prisma.studentCourse.findMany({
  where: { studentId: 1 },
  include: { course: true },
});

// Add student to course
await prisma.studentCourse.create({
  data: {
    studentId: 1,
    courseId: 5,
  },
});

// Remove student from course
await prisma.studentCourse.delete({
  where: {
    studentId_courseId: { // composite unique key
      studentId: 1,
      courseId: 5,
    },
  },
});
```

**Nested writes (create related data):**
```typescript
// Create user with posts
const user = await prisma.user.create({
  data: {
    name: "John",
    email: "john@example.com",
    posts: {
      create: [
        { title: "Post 1" },
        { title: "Post 2" },
      ],
    },
  },
  include: { posts: true },
});

// Connect existing relations
const user = await prisma.user.create({
  data: {
    name: "Jane",
    email: "jane@example.com",
    posts: {
      connect: [{ id: 1 }, { id: 2 }], // link existing posts
    },
  },
});
```

---

## 5. Advanced Queries

### Aggregations

**Count, sum, average:**
```typescript
// Count
const count = await prisma.user.count();
const activeUsers = await prisma.user.count({
  where: { status: "active" },
});

// Aggregate
const result = await prisma.post.aggregate({
  where: { published: true },
  _count: true,           // count records
  _avg: { views: true },  // average views
  _sum: { views: true },  // sum views
  _min: { views: true },  // minimum views
  _max: { views: true },  // maximum views
});
// Output: { _count: 10, _avg: { views: 150 }, _sum: { views: 1500 }, ... }

// Group aggregation
const stats = await prisma.post.groupBy({
  by: ["authorId"],
  _count: true,
  _avg: { views: true },
  where: { published: true },
});
// Shows stats per author
```

### Transactions

**Multiple operations as one unit:**
```typescript
// All succeed or all fail
const result = await prisma.$transaction(async (tx) => {
  // Deduct from account A
  const transfer = await tx.account.update({
    where: { id: 1 },
    data: { balance: { decrement: 100 } },
  });

  // Add to account B
  const receive = await tx.account.update({
    where: { id: 2 },
    data: { balance: { increment: 100 } },
  });

  return { transfer, receive };
});
```

**Batch operations:**
```typescript
// Optimized batch - one query
const promises = [
  prisma.user.findMany(),
  prisma.post.findMany(),
  prisma.comment.findMany(),
];
const [users, posts, comments] = await Promise.all(promises);

// Or use transaction
const results = await prisma.$transaction([
  prisma.user.findMany(),
  prisma.post.findMany(),
]);
```

### Raw SQL Queries

**Execute raw SQL:**
```typescript
// Query
const users = await prisma.$queryRaw`
  SELECT * FROM "User" WHERE email LIKE ${email + "%"}
`;

// Execute
await prisma.$executeRaw`
  UPDATE "User" SET status = 'active' WHERE id = ${userId}
`;

// Interpolated values are escaped (safe from SQL injection)
```

### Full-Text Search

```typescript
// Search users by name or email
const results = await prisma.user.findMany({
  where: {
    OR: [
      { name: { contains: "john", mode: "insensitive" } },
      { email: { contains: "john", mode: "insensitive" } },
    ],
  },
});
```

---

## 6. Common Patterns

### Pagination Helper

```typescript
async function paginate<T>(
  model: PrismaDelegate, // User, Post, etc
  where = {},
  page = 1,
  pageSize = 10
) {
  const skip = (page - 1) * pageSize;
  
  const [data, total] = await Promise.all([
    model.findMany({
      where,
      skip,
      take: pageSize,
      orderBy: { createdAt: "desc" },
    }),
    model.count({ where }),
  ]);

  return {
    data,
    pagination: {
      total,
      page,
      pageSize,
      pages: Math.ceil(total / pageSize),
    },
  };
}

// Usage
const result = await paginate(prisma.user, { status: "active" }, 2, 20);
```

### Soft Delete Pattern

**Schema:**
```prisma
model Post {
  id        Int     @id @default(autoincrement())
  title     String
  deletedAt DateTime? // null = not deleted
}
```

**Helper function:**
```typescript
async function softDelete(id: number) {
  return prisma.post.update({
    where: { id },
    data: { deletedAt: new Date() },
  });
}

async function getActivePosts() {
  return prisma.post.findMany({
    where: { deletedAt: null },
  });
}

async function permanently

Delete(id: number) {
  return prisma.post.delete({
    where: { id },
  });
}
```

### Conditional Queries

```typescript
// Build query dynamically
const whereClause = {
  ...(status && { status }),
  ...(email && { email: { contains: email, mode: "insensitive" } }),
  ...(createdAfter && { createdAt: { gte: createdAfter } }),
};

const users = await prisma.user.findMany({
  where: whereClause,
});
```

### Bulk Operations

```typescript
// Batch insert
const users = await prisma.user.createMany({
  data: [
    { name: "User1", email: "user1@example.com" },
    { name: "User2", email: "user2@example.com" },
    // ... more
  ],
  skipDuplicates: true,
});

// Batch update with condition
await prisma.user.updateMany({
  where: { lastLoginAt: { lt: new Date(Date.now() - 90 * 24 * 60 * 60 * 1000) } },
  data: { status: "inactive" },
});

// Batch delete
await prisma.user.deleteMany({
  where: { status: "archived" },
});
```

---

## 7. Troubleshooting

### Common Issues & Solutions

**Issue: "Prisma Client not generated"**
```bash
# Solution
npx prisma generate
# Or with migration
npx prisma migrate dev --name fix_schema
```

**Issue: "Migration pending"**
```bash
# Check status
npx prisma migrate status

# Apply all pending
npx prisma migrate deploy
```

**Issue: "Schema drift detected"**
```bash
# Check what changed
npx prisma migrate status

# Option 1: Create new migration (recommended)
npx prisma migrate dev --name fix_drift

# Option 2: Reset (⚠️ development only)
npx prisma migrate reset --force
```

**Issue: "Foreign key constraint failed"**
```typescript
// Ensure related record exists before creating
const user = await prisma.user.findUnique({
  where: { id: userId },
});
if (!user) throw new Error("User not found");

// Then create post
await prisma.post.create({
  data: { title: "...", userId },
});
```

**Issue: "Unique constraint violation"**
```typescript
// Use upsert instead
const user = await prisma.user.upsert({
  where: { email },
  update: { name },
  create: { email, name },
});
```

**Issue: "Too many database connections"**
```env
# Increase connection pool in .env
DATABASE_URL="postgresql://user:pass@localhost/db?pool_size=50"
```

**Issue: "Query too slow"**
```typescript
// 1. Add indexes to schema
model User {
  id    Int     @id
  email String  @unique // Creates index
  name  String
  @@index([name]) // Explicit index
}

// 2. Select only needed fields
await prisma.user.findMany({
  select: { id: true, name: true }, // not *
});

// 3. Pagination instead of fetching all
await prisma.user.findMany({
  take: 50,
  skip: (page - 1) * 50,
});

// 4. Use aggregation instead of fetching + counting
const stats = await prisma.post.aggregate({
  _count: true,
  _avg: { views: true },
});
```

### Database Inspection

**View all tables:**
```bash
npx prisma db execute --stdin
# Then: \dt (in PostgreSQL)
# Or: SELECT table_name FROM information_schema.tables WHERE table_schema = 'public';
```

**View table structure:**
```bash
npx prisma db execute --stdin
# Then: \d table_name (in PostgreSQL)
# Or: SELECT column_name, data_type FROM information_schema.columns WHERE table_name = 'table_name';
```

**Check migrations applied:**
```bash
npx prisma migrate status
```

**View schema in text format:**
```bash
npx prisma db pull # Syncs schema from actual DB
```

---

## Quick Reference - Daily Commands

```bash
# Morning - Start development
npx prisma migrate dev --name feature_name    # Schema change
npx prisma studio                              # Browse data

# Throughout day
npx prisma format                              # Format schema
npx prisma generate                            # Regenerate client

# Before commit
npx prisma migrate status                      # Check pending

# Production deployment
npx prisma migrate deploy                      # Apply migrations in prod

# Emergency reset (⚠️ dev only)
npx prisma migrate reset --force
```

---

## File Structure

```
Backend/
├── prisma/
│   ├── schema.prisma          # Your schema definition
│   └── migrations/            # All migrations
│       ├── migration_lock.toml
│       ├── 20240101120000_init/
│       │   └── migration.sql
│       └── 20240518120000_add_field/
│           └── migration.sql
├── src/
│   ├── prisma.service.ts      # Prisma client service
│   └── ...                     # Your code
└── .env                        # DATABASE_URL
```

---

## Connection Pool Tuning

For production, optimize connection pooling in `.env`:

```env
# Standard connection
DATABASE_URL="postgresql://user:pass@localhost:5432/db"

# With connection pooling optimizations
DATABASE_URL="postgresql://user:pass@localhost:5432/db?pool_size=20&schema=public"
```

---

## Best Practices Summary

✅ **DO:**
- Use `await` with async queries
- Include select/where filters for performance
- Use transactions for related writes
- Leverage aggregations for analytics
- Paginate large datasets
- Use indexes on frequently queried fields

❌ **DON'T:**
- Use `any` types - leverage generated types
- Fetch all records to filter in code
- Chain multiple DB calls without batching
- Manually write SQL unless necessary
- Skip migrations - always migrate in order
- Use raw SQL with string concatenation

---

## Resources

- [Prisma Docs](https://www.prisma.io/docs/)
- [Prisma Schema Reference](https://www.prisma.io/docs/reference/api-reference/prisma-schema-reference)
- [PostgreSQL Docs](https://www.postgresql.org/docs/)

