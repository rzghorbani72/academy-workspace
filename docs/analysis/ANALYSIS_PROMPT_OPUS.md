# Teachable.com Clone - Enterprise Architecture & Security Review Prompt
**Model:** Claude Opus 4 (For deep architectural analysis and comprehensive security audit)

---

## CODEBASE STRUCTURE & FILE REFERENCES

### Backend Services (NestJS) - Primary Analysis Targets
**Location:** `/Backend/src/`

**Critical Services to Audit:**
```
src/
├── auth/                          [HIGHEST PRIORITY]
│   ├── auth.service.ts            → JWT generation, user authentication
│   ├── jwt-auth.guard.ts          → Token validation
│   ├── jwt.strategy.ts            → Passport strategy
│   ├── roles.guard.ts             → Role-based access control
│   ├── roles.decorator.ts         → @Roles() annotation
│   ├── user-context.service.ts    → Current user context extraction
│   ├── role-management.service.ts → Role hierarchy logic
│   └── constants.ts               → Role definitions

├── financial/                     [CRITICAL - Revenue Logic]
│   ├── financial.service.ts       → Revenue calculations, splits, vulnerability zone
│   ├── financial.controller.ts    → Financial endpoints
│   └── formula-helpers.ts         → Commission formulas

├── users/                         [HIGH - Access Control Vulnerability]
│   ├── users.service.ts           → User CRUD, academy assignment
│   ├── users.controller.ts        → User endpoints
│   └── services/                  → Sub-services

├── courses/                       [HIGH - Content Access]
│   ├── courses.service.ts         → Course creation, publishing
│   └── courses.controller.ts

├── orders/                        [HIGH - Commerce Logic]
│   ├── orders.service.ts
│   └── orders.controller.ts

├── payments/                      [CRITICAL - Financial Integrity]
│   ├── payments.service.ts
│   └── payments.controller.ts

├── profiles/                      [HIGH - Multi-tenancy Core]
│   ├── profiles.service.ts        → Academy-level user data
│   └── profiles.controller.ts

├── common/                        [FOUNDATIONAL]
│   ├── guards/                    → Request-level authorization
│   ├── decorators/                → Custom annotations
│   ├── middleware/                → Request processing
│   ├── security/                  → Security utilities
│   └── validators/                → Data validation

└── [Other services]:
    ├── lessons/                   → Lesson management
    ├── products/                  → Product catalog
    ├── categories/                → Taxonomy
    ├── enrollments/               → Student enrollment
    ├── discounts/                 → Discount codes
    ├── cart/                      → Shopping cart
    ├── videos/                    → Media management
    ├── seasons/                   → Course seasons
    ├── platform-settings/         → System config
    └── transactions/              → Audit trail
```

### Frontend Admin Panel (Next.js) - Secondary Analysis Targets
**Location:** `/AdminPanel/components/`

**Key Components to Audit:**
```
components/
├── guards/
│   └── StoreGuard.tsx            → Access control wrapper
├── access-control/
│   └── AccessControlGuard.tsx    → Permission checking (frontend-level)
├── users/
│   ├── UserCard.tsx
│   ├── UserFilters.tsx           → User management UI
│   └── [user creation/edit forms]
├── auth/                         → Authentication UI
├── dashboard/                    → Admin dashboard
├── course/                       → Course management
├── category/                     → Category management
├── layout/                       → App structure
└── shared/                       → Reusable components
```

### Database Schema
**Location:** `/Backend/prisma/schema.prisma` (1936 lines)

**Critical Models:**
- `User` → Global identity, unique email/phone
- `AdminProfile` → Platform-level admin
- `Profile` → Academy-level user roles
- `Role` + `RolePermission` → RBAC system
- `Academy` → Multi-tenant container
- `Course`, `Lesson`, `Product` → Content models
- `Enrollment`, `Cart`, `Order`, `OrderItem` → Commerce
- `Payment`, `Transaction` → Financial records
- `PlatformFinancialRecord`, `SchoolFinancialRecord` → Revenue tracking
- `DiscountCode` → Promotion management

---

## EXECUTIVE SUMMARY

You are performing a **comprehensive security, architecture, and stability audit** of a Teachable.com clone built with NestJS + Next.js. The goal is to:

1. **Identify all security vulnerabilities** in multi-tenant access control
2. **Redesign architecture** for stability, scalability, and maintainability  
3. **Implement advanced features** (support role, content deactivation, financial controls)
4. **Create production-ready** refactoring roadmap with dependency analysis

This is an **enterprise-level analysis** - you'll need to think about:
- Data isolation guarantees (multi-tenant security)
- Race conditions in concurrent access
- Query performance optimization
- Audit logging for compliance
- Disaster recovery scenarios

---

## SYSTEM OVERVIEW

### Teachable.com Clone Architecture

**Business Model:**
```
Platform (Admin) 
├── Academy 1 (Manager)
│   ├── Teachers (create content)
│   ├── Students (consume content)
│   └── Courses, Products, Discounts
├── Academy 2 (Manager)
└── Academy N
```

**User Types:**
1. **Platform Admin** (AdminProfile) - manages platform, all academies, support team
2. **Support Staff** (new) - like Admin but no revenue access, cannot touch admins
3. **Academy Manager** - owns academy, manages users/content/pricing
4. **Teachers** - create and manage courses within academy
5. **Students** - buy and consume courses
6. **Guests** - browse public content

**Revenue Sharing:**
- Platform takes % of academy revenue
- Academy pays teachers based on course sales
- Manager views: own academy revenue + teacher earnings
- Teacher views: nothing (manager control)
- Platform sees: all academy revenue + costs + profit

**Domain Model:**
- Academy has PRIVATE SLUG: `edusphere.com/academy-slug`
- Academy has PUBLIC DOMAIN: `academy-domain.com`
- Both routes to same content

---

## DEEP CONTEXT: CURRENT DATABASE SCHEMA

### Core User Model (Critical for multi-tenancy)
```prisma
User {           // Global identity
  email          // Must be unique globally
  phone          // Must be unique globally
  is_active      // Platform-level active flag
  AdminProfile   // 0..1 (either admin or null)
  Profiles[]     // 0..N (one per academy where user active)
}

AdminProfile {   // Platform-level admin
  user_id        // FK to User (unique)
  role = ADMIN   // Always ADMIN
  is_active      // Platform-level activity
  permissions[]  // Inherited or custom
}

Profile {        // Academy-level roles
  user_id        // FK to User
  academy_id     // FK to Academy (NOT NULL)
  role_id        // FK to Role (ADMIN forbidden)
  is_active      // Academy-level activity
  password       // Store-specific password (legacy)
}

Role {
  name           // ADMIN, MANAGER, TEACHER, STUDENT, USER
  RolePermission[] // Granular permissions
}

Academy {
  id, slug, domain_id
  is_active      // Academy visibility
  subscription_plan
  subscription_expires
  // Financial fields
  monthly_revenue
  total_revenue
  student_count
  course_count
}
```

### Content & Commerce
```prisma
Course {
  academy_id     // Must scope to academy
  author_id      // FK to Profile (teacher)
  is_published   // Currently no deactivate
  price, discount_percent
  students_count, revenue
}

Lesson {
  course_id      // Inherit academy from course
  is_published
  content
}

Product {
  academy_id     // Scoped to academy
  is_published
  price
}

DiscountCode {
  academy_id
  code
  discount_type
  discount_value
}

Cart, Order, OrderItem {
  profile_id     // FK to Profile
  course_id, product_id
  total_price, discount_applied
}

Enrollment {
  profile_id     // FK to Profile (student)
  course_id
  status
  completed_at
}

Payment {
  profile_id, academy_id
  amount, status, method
  course_id (which course paid for)
}

TeacherRequest {
  academy_id
  profile_id     // Requestor (student wanting to be teacher)
  reviewed_by    // Manager approval
  status
}
```

### Financial Models
```prisma
PlatformFinancialRecord {
  // Platform-wide summaries
  period_start, period_end
  total_revenue, total_cost, profit
}

SchoolFinancialRecord {
  academy_id     // Per-academy
  period_start, period_end
  revenue        // From courses/products/orders
  cost           // Operating costs
  profit         // = revenue - cost
  formula_adjustment // Custom business logic
}

Transaction {
  // Individual financial events (if exists)
}

FormulaApplication {
  // Rules for commission, revenue splits
}
```

---

## ARCHITECTURE ANALYSIS REQUIRED

### 1. Multi-Tenant Data Isolation Audit

**Critical Question:** Can a user from Academy A access Academy B's data?

**Check these scenarios:**
- User has Profile in Academy A (MANAGER)
- User has AdminProfile (ADMIN) - should see all
- User has Profile in Academy B (STUDENT)

Then verify these operations:
```typescript
// Scenario 1: Manager of Academy A queries courses
GET /courses?academy_id=2  // Academy 2 (not theirs)
→ Should return 403 or empty

// Scenario 2: Teacher of Academy A tries to publish in Academy B
POST /courses/5/publish  // Course 5 is in Academy B
→ Should return 403

// Scenario 3: Admin user queries financial data
GET /financial/academy/2
→ Should return 200 (admin sees all)

// Scenario 4: Support role (new) queries financial
GET /financial/academy/2
→ Should return 403 (no financial access)
```

**Audit tasks:**
1. Review all 30+ services - find academy_id filtering
2. Identify missing filters (potential leaks)
3. Classify breaches by severity: CRITICAL (data leak) → HIGH → MEDIUM
4. Map the 10-20 most at-risk endpoints
5. Provide fix for each with code diff

### 2. Request Context & Authentication Flow

**Current flows to analyze:**

**Flow A: Profile-based (normal user)**
```
1. User login with email/password
2. Get Profile in latest Academy
3. Generate JWT with: profileId, academyId, role, permissions
4. Request middleware extracts profileId, role, academy_id
5. Services check: `this.request.user['role']` and `this.request.academyId`
```

**Flow B: AdminProfile-based (platform admin)**
```
1. Admin login
2. Get AdminProfile  
3. Generate JWT with: profileId (admin id), role=ADMIN, isAdminProfile=true
4. Request has NO academyId set
5. Services check: `isAdminProfile` flag
```

**Issues to identify:**
- What if JWT says ADMIN but isAdminProfile=false? (can happen?)
- Can ProfileId be both in AdminProfile and Profile?
- What if middleware doesn't set academyId? (silent failure)
- Is isAdminProfile correctly set in all JWTs?
- Token refresh - does it preserve isAdminProfile?

### 3. Role Hierarchy Problems

**Current hierarchy (from constants):**
```
ADMIN (4) > MANAGER (3) > TEACHER (2) > STUDENT (1) > USER (0)
```

**Issues to find:**
1. ADMIN vs Support role - need new tier
   ```
   ADMIN (5)    // Platform superuser
   SUPPORT (4)  // Like admin, but no revenue/admins
   MANAGER (3)  // Academy-specific superuser
   TEACHER (2)  // Content creator
   STUDENT (1)  // Consumer
   USER (0)     // Guest
   ```

2. Role inheritance - is each role a superset?
   - Does MANAGER automatically get all TEACHER permissions?
   - Does TEACHER automatically get all STUDENT permissions?
   - Should they? Or independent?

3. Permission explosion - 100+ permissions defined
   - Can simplify to 20 core permissions?
   - Can use resource-based ACL instead?

### 4. Service-by-Service Security Analysis

**Analyze these 15+ services in detail:**

#### Financial Services (HIGHEST RISK)
- `FinancialService` - revenue calculations, splits
  - Who can call `getPlatformRevenue()`? (should be ADMIN only)
  - Who can call `getAcademyRevenue(academyId)`?
  - Who can call `getTeacherEarnings(academyId)`?
  - Can a student call any financial endpoint?

- `PaymentService` - payment processing
  - Where are payments recorded?
  - Can payment be faked to inflate teacher earnings?
  - How is transaction order guaranteed?

#### Content Services (HIGH RISK)
- `CourseService` - CRUD operations
  - Can teacher create in other academy?
  - Can edit publish a course in other academy?
  - Is `is_published` check enough or need soft-delete?

- `LessonService` - lesson management
  - Can teacher access lessons outside their academy?
  - Are interdependencies checked (season→lesson→video)?

- `VideoService, AudioService` - media
  - Can upload media privately to academy or platform-wide?
  - Who can delete media?
  - Are bandwidth costs tracked?

#### User Management Services
- `UsersService` - user CRUD
  - Can manager edit another academy's student?
  - Password reset - can reset across academies?
  - Can downgrade admin to manager? (should be prevented)
  - Role change flow - is TeacherRequest required?

- `AuthService` - authentication
  - Can user switch between their multiple Profile accounts?
  - Session hijacking possible?
  - Token reuse across academies?

#### Order/Commerce Services
- `OrderService` - purchase flow
  - Can student buy products from other academies?
  - Discount validation - cross-academy codes used?
  - Refund logic - who can request?

#### Each Service Needs:
1. **Threat Model:**
   - List ways it could be abused
   - Rate severity
   - Current mitigation

2. **Data Flow Diagram:**
   - What data enters
   - What queries run
   - What's returned
   - What could leak

3. **Code Issues:**
   - Line-by-line review of permission checks
   - Missing academy_id filters
   - Trusting user input too much
   - N+1 query problems

4. **Test Cases:**
   - Positive cases (legitimate access)
   - Negative cases (unauthorized access should fail)
   - Edge cases (user in multiple academies)
   - Boundary cases (expired subscriptions, deactivated academy)

### 5. Frontend Admin Panel Security Issues

**Components to audit:**

1. **AccessControlGuard.tsx**
   - Does it accurately reflect backend permissions?
   - Can it be bypassed by direct API calls?
   - Does it handle async permission checks?

2. **User Management Components**
   - Can it create support role users?
   - Can it prevent admin→manager downgrade?
   - Can it handle multi-academy users?

3. **Financial Views**
   - Can support role access financial pages?
   - Can teacher see earnings if they visit URL directly?

4. **Course/Content Management**
   - Can create course across academies?
   - Can deactivate vs delete be confused?

**Security questions:**
- Is frontend permission check enough or also backend?
- Can API be called directly, bypassing UI?
- Are all actions logged/auditable?

### 6. Database Query Performance Issues

**Identify N+1 query problems:**
- Getting user + their roles + their permissions (3 queries?)
- Getting course + author + academy (3 queries?)
- Getting order + items + courses + academies (4+ queries?)

**Suggest:**
- Query optimization with proper `include`/`select` in Prisma
- Index recommendations
- Caching strategy for permissions
- View or materialized view recommendations

---

## FEATURE REQUIREMENTS & GAPS

### Support Role (NEW) - Detailed Spec

**Definition:** Admin-like user without:
- Access to any `/financial/*` endpoints
- Ability to create/edit/delete admin users
- Platform settings access

**Implementation approach:**
1. **Database:**
   - Create Role entry: `{ name: 'SUPPORT', description: '...' }`
   - Create RolePermissions for SUPPORT (copy ADMIN, remove financial)

2. **Backend changes:**
   - Update permission constants
   - Add `[ROLES.SUPPORT]` to ROLE_PERMISSIONS
   - Add service checks: `if (role === SUPPORT && resource === 'financial') throw 403`
   - Update role upgrade/downgrade logic to handle SUPPORT

3. **Admin Panel changes:**
   - Can create SUPPORT users
   - Can't edit SUPPORT→ADMIN (only ADMIN→SUPPORT downgrade)
   - Support dashboard hides revenue widgets

4. **Audit trail:**
   - Log when support role created
   - Log what actions they take

### Content Deactivation (NEW) - Detailed Spec

**Current:** Content is either published or not (boolean flag)
**Needed:** Content can be published but hidden (deactivated)

**Implementation:**
1. **Schema:** 
   - Course: add `is_deactivated: Boolean = false` (or use soft_delete with `deleted_at`)
   - Lesson: same
   - Product: same

2. **Business logic:**
   - `is_published AND NOT is_deactivated` = visible to students
   - Manager can deactivate course (hides from catalog)
   - Enrolled students still see it until course re-activated
   - Can't delete course with enrolled students

3. **Prisma migration:**
   - Safe: add column, default false
   - Set up views for "active" courses

4. **API changes:**
   - GET /courses: filter out deactivated
   - PATCH /courses/:id/deactivate: new endpoint
   - GET /admin/courses: show all (including deactivated)

### Voucher/Discount Code Management (Verify) - Detailed Spec

**Current:** DiscountCode exists, verify:
1. Can manager create codes limited to own academy?
2. Can code be applied without buying (vulnerability)?
3. Is % discount or flat amount clear?
4. Can code be reused unlimited times?
5. Expiration date handling?

**Missing:**
- Backend validations
- Limits (max uses, max discount)
- Usage tracking
- Audit trail

---

## IMPLEMENTATION ROADMAP WITH DEPENDENCIES

### Phase 1: Stabilization & Security (3-4 weeks)
**Goal:** Fix critical vulnerabilities, no new features yet

1. **Week 1: Audit & Documentation**
   - Security gap report (this analysis)
   - Data isolation test suite (identify leaks)
   - Role permission matrix (what role can do what)

2. **Week 2: Critical Fixes**
   - Add academy_id checks to all queries (highest severity)
   - Fix auth middleware (ensure academyId always set)
   - Support role RBAC foundation

3. **Week 3: Testing & Validation**
   - Integration tests for access control
   - Penetration testing scenarios
   - Database leak tests

4. **Week 4: Monitoring & Audit**
   - Add security event logging
   - Create monitoring dashboards
   - Document security decisions

### Phase 2: Features (4-5 weeks)
1. Support role UI + permissions
2. Content deactivation feature
3. Manager earnings dashboard
4. Voucher code improvements

### Phase 3: Optimization (2-3 weeks)
1. Query optimization
2. Caching layer
3. Search indexing
4. Performance testing

---

## SPECIFIC DELIVERABLES FROM THIS ANALYSIS

### 1. Security Audit Report
- [ ] All 15+ services analyzed
- [ ] Data isolation vulnerabilities identified (with severity)
- [ ] Missing authentication/authorization checks listed
- [ ] Recommendations prioritized
- [ ] CVSS scores for each vulnerability

### 2. Architecture Redesign Document
- [ ] Current architecture diagram (flows, components)
- [ ] Proposed architecture (improvements)
- [ ] Dependency graph (what needs to change together)
- [ ] Migration plan (backward compatibility)

### 3. Role & Permission Redesign
- [ ] New role hierarchy (including SUPPORT)
- [ ] Permission matrix (20 core permissions)
- [ ] Resource-based ACL design (if applicable)
- [ ] Implementation changes with code diffs

### 4. Database Schema Recommendations
- [ ] New columns/tables needed
- [ ] Soft-delete strategy (`deleted_at` vs `is_active`)
- [ ] Audit log table schema
- [ ] Index recommendations
- [ ] Migration SQL scripts

### 5. Service Refactoring Plan
- [ ] Shared access control service design
- [ ] Decorator/middleware improvements
- [ ] 5 highest-impact services to refactor (with code)
- [ ] Error handling standardization

### 6. Test Suite Plan
- [ ] Access control unit tests
- [ ] Integration tests (multi-academy scenarios)
- [ ] Security test scenarios
- [ ] Performance test cases

### 7. Implementation Guide Per Feature
For each feature (Support Role, Content Deactivation, etc.):
- [ ] Detailed requirements (testable)
- [ ] Database changes
- [ ] API contract changes
- [ ] Backend implementation (code example)
- [ ] Frontend implementation (code example)
- [ ] Test scenarios to validate
- [ ] Rollback plan
- [ ] Monitoring & metrics

### 8. Production Readiness Checklist
- [ ] Security checks (vulnerability assessment)
- [ ] Performance checks (load test scenarios)
- [ ] Data integrity checks
- [ ] Disaster recovery plan
- [ ] Monitoring & alerting setup
- [ ] Runbook for common issues

---

## ANALYTICAL FRAMEWORK FOR EXAMINING CODE

### For Each Service, Answer These Questions:

1. **Authentication:**
   - How does it get current user? (this.request.user?)
   - How does it determine role?
   - Is admin status correctly identified?

2. **Request Validation:**
   - What parameters can user provide?
   - Where is academy_id coming from? (URL, body, token?)
   - Is it validated against current user's academy?

3. **Data Fetching:**
   - Write out the WHERE clause
   - Should it include `academy_id = currentUser.academyId`?
   - Could a manager query another academy?

4. **Response:**
   - What data is returned?
   - Could sensitive data leak? (email, password hash, earnings?)
   - Should it be filtered/paginated?

5. **Side Effects:**
   - What state changes?
   - Are there transactions needed?
   - Could race condition occur?

6. **Error Cases:**
   - What happens if academy_id doesn't match?
   - What if user is deactivated?
   - What if subscription expired?

---

## QUESTIONS TO ASK CLAUDE OPUS

1. **"Review financial.service.ts - can a teacher or student call any endpoint? Where's the access control?"**

2. **"Analyze users.service.ts - can a manager change another manager's password? Walk through the code."**

3. **"Is there a way for Profile user in Academy A to access Course in Academy B? Trace a specific scenario."**

4. **"Compare current AdminProfile vs Profile authentication flows - what breaks if we try to unify them?"**

5. **"Design Support role implementation - what permission rule prevents them from seeing financial data? Should be one line in middleware."**

6. **"What's the simplest way to add content deactivation without deleting? Soft-delete or new flag?"**

7. **"Create a complete test suite that validates: manager can only edit their academy's users"**

8. **"Rate these 5 vulnerabilities by severity and provide patch code for top 3"**

---

## EXPECTED ARTIFACTS FROM OPUS ANALYSIS

```
Analysis Output/
├── 1-SECURITY-AUDIT.md           // Vulnerability report
├── 2-ARCHITECTURE-REDESIGN.md     // System redesign
├── 3-ROLE-PERMISSIONS.md          // New RBAC spec
├── 4-SERVICE-REFACTOR-PLAN.md     // Code changes by service
├── 5-DATABASE-MIGRATIONS.sql      // DDL changes
├── 6-IMPLEMENTATION-GUIDES/
│   ├── support-role.md
│   ├── content-deactivation.md
│   ├── financial-controls.md
│   └── manager-earnings-view.md
├── 7-TEST-SCENARIOS.md            // Security test cases
├── 8-DEPLOYMENT-PLAN.md           // Rollout strategy
└── CODE-DIFFS/
    ├── FinancialService.befre.ts
    ├── FinancialService.after.ts
    ├── UsersService.before.ts
    ├── UsersService.after.ts
    └── ... (5-10 key services)
```

---

## DETAILED CODE ANALYSIS CHECKLIST FOR OPUS

### Service-by-Service Analysis Template

When analyzing each service file, use this **exact checklist**:

#### For `auth.service.ts`:
- [ ] How is JWT payload constructed? (line-by-line)
- [ ] Does JWT include `isAdminProfile` flag?
- [ ] Does JWT include `academyId`?
- [ ] What happens if both are present?
- [ ] Is user.id verified to be unique globally?
- [ ] Can one user have multiple active sessions?
- [ ] Token refresh - does it regenerate `isAdminProfile`?
- [ ] Password reset flow - can reset across academies?
- [ ] Login validation - check email uniqueness enforcement

#### For `roles.guard.ts`:
- [ ] What does `@Roles(ADMIN)` actually check?
- [ ] Can ADMIN role be assigned at academy level (bug)?
- [ ] How is role hierarchy enforced?
- [ ] Is it trusting JWT role field directly?
- [ ] Database lookup for role verification (N+1 queries)?
- [ ] Can request bypass by manipulating token?

#### For `jwt-auth.guard.ts`:
- [ ] Is token validation complete?
- [ ] Is `req.user.academyId` always set?
- [ ] What if academyId is missing? (Silent failure?)
- [ ] Is user status (is_active) checked?
- [ ] Is academy status checked (subscription_expires)?

#### For `users.service.ts` - Specifically look for:
```typescript
// ANTI-PATTERN to find:
const user = await this.prisma.user.findUnique({ where: { id } })
// ✗ Missing academy_id check

// CORRECT pattern:
const currentAcademy = req.user.academyId
const user = await this.prisma.profile.findFirst({
  where: { user_id: id, academy_id: currentAcademy }
})
// ✓ Scoped to current academy
```

Key methods to audit:
- `createUser()` → Can create user in other academy?
- `updateUser()` → Can update user outside own academy?
- `deleteUser()` → Can delete other academy's users?
- `getUserProfile()` → Returns data across academies?
- `changeRole()` → Can promote self to ADMIN?

#### For `financial.service.ts` - CRITICAL:
```typescript
// Find all method signatures. For each, ask:

1. getAcademyRevenue(academyId)
   - Does it verify caller is MANAGER of academyId?
   - Or does it rely on frontend filtering?
   - Line showing academy_id WHERE clause?

2. getTeacherEarnings(teacherId, academyId)
   - Can teacher call with other teacher's ID?
   - Can student call to see earnings?
   - What's the permission check?

3. calculateCommission()
   - Is formula hard-coded or from DB?
   - Can admin modify formula per-academy?
   - Is formula drift documented?

4. getPlatformRevenue()
   - Only callable by ADMIN?
   - Shows all academies?

5. getPayoutReport()
   - Who can access?
   - Is it current-academy-only for managers?
```

#### For `courses.service.ts`:
- [ ] `createCourse()` - always scopes to req.user.academyId?
- [ ] `updateCourse()` - verifies course belongs to current academy?
- [ ] `publishCourse()` - checks author is in same academy?
- [ ] `getCourses()` - filters by academy_id automatically?
- [ ] `deleteCourse()` - prevents deletion if students enrolled? (soft-delete?)
- [ ] Course transfer between academies possible? (security bug)

#### For `orders.service.ts`:
- [ ] Can user buy course from other academy?
- [ ] Discount code validation - can use code from other academy?
- [ ] Order creation - is academy_id derived from course or user input?
- [ ] Order lookup - scoped to current academy?
- [ ] Refund logic - only manager can refund own academy?

#### For `payments.service.ts`:
- [ ] Payment recording - who can record payments?
- [ ] Can fake payment by calling endpoint?
- [ ] Transaction atomicity - is payment+order creation atomic?
- [ ] Double-payment protection implemented?
- [ ] Payment webhook - is academy_id verified?

#### For Frontend Components:

**AccessControlGuard.tsx:**
- [ ] Does it call backend to verify permissions or just checks token?
- [ ] Can it be bypassed by direct API call?
- [ ] Does it render for unauthorized users? (wrong but safe)
- [ ] Is it async-safe (doesn't show stale permissions)?

**UserCard.tsx / User Management:**
- [ ] Can create SUPPORT role users?
- [ ] Can prevent admin→manager downgrade?
- [ ] Can assign users across academies?
- [ ] Password fields - are they hashed before sending?

---

## MODEL RECOMMENDATION: **Claude Opus 4**

**Why Opus for enterprise-level audit:**
- ✅ Superior code comprehension across 30+ services
- ✅ Can hold entire architecture in context (100k+ LOC)
- ✅ Better at identifying subtle security issues
- ✅ Stronger design pattern recognition
- ✅ Excellent at creating production-ready security fixes
- ✅ Can reason about complex race conditions
- ✅ Better error case handling in implementation
- ✅ Produces enterprise-quality documentation

**Cost consideration:**
- Opus is ~2.5x cost of Sonnet
- For ~1-2 deep analysis passes = ~$20-50
- ROI: catching 1 security bug = $10k+ in potential breach cost

**Hybrid approach (recommended):**
1. **Start with Sonnet** for quick initial scan:
   - Find obvious issues
   - Identify top 10 vulnerabilities
   - Flag services needing review
   - 15-20 minutes, ~$2

2. **Escalate to Opus** for comprehensive fix:
   - Deep dive into flagged services
   - Production-ready implementations
   - Security test scenarios
   - Architecture redesign
   - 45-60 minutes, ~$30-40

3. **Use Sonnet again** for implementation:
   - Review Opus suggestions
   - Help with code integration
   - Ask for specific code examples
   - Iterate on unclear sections

**Total investment:** $40-60 for enterprise-grade security analysis

---

## NEXT STEPS

1. **Provide Opus with:**
   - This prompt
   - entire `/Backend/src` directory (attach key services)
   - entire `/AdminPanel/components` directory
   - Database schema (prisma/schema.prisma)
   - Authentication flow diagram (if exists)

2. **Ask Opus to prioritize by:**
   - CRITICAL vulnerabilities first (data leaks)
   - HIGH vulnerabilities (missing auth checks)
   - MEDIUM improvements (performance, maintainability)

3. **Iterate on:**
   - Specific services causing issues
   - Implementation details
   - Test scenarios

4. **Validate output against:**
   - Security requirements
   - Performance benchmarks
   - Backward compatibility

---

**This analysis framework ensures you get production-grade, enterprise-quality security improvements.**
