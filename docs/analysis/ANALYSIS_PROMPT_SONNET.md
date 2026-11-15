# Teachable.com Clone - Backend & Admin Architecture Analysis & Refactoring Prompt
**Model:** Claude Sonnet 3.5 (Good for defined scope tasks)

---

## CONTEXT

You are analyzing a **Teachable.com clone** built with:
- **Backend:** NestJS + Prisma + PostgreSQL  
- **Admin Panel:** Next.js App Router + React 19 + TypeScript  
- **Monorepo:** Turborepo  

The platform is a **multi-academy** SaaS where:
- **Platform Admin** (AdminProfile): Manages entire platform, all academies, revenues, support roles
- **Academy Manager**: Owns/manages their academy, its users, teachers, content, academy revenue
- **Teachers**: Create content in academy, cannot see revenues (manager-only view)
- **Students**: Browse, buy, and consume courses
- **Support Role** (to be implemented): Same as Admin but cannot see revenues or affect admins
- Each academy has **private slug** (`/edusphere/academy-slug`) and **public domain** (both resolve to same academy)

---

## CURRENT STATE ANALYSIS

### Database Schema (Prisma)
- **User**: Central identity (email/phone unique)
- **AdminProfile**: Platform-level admin (belongs to User)
- **Profile**: Academy-level profiles (belongs to User + Academy)
- **Role**: ADMIN, MANAGER, TEACHER, STUDENT, USER
- **Academy**: Represents an academy/store with domain binding
- **RolePermission**: Granular permission model
- Supporting tables: Course, Lesson, Video, Product, Cart, Order, Payment, Enrollment, TeacherRequest, DiscountCode, etc.

### Current Architecture Issues to Address

1. **Authentication Complexity:**
   - Dual profile system (AdminProfile vs Profile) causing confusing logic
   - Different auth flows mixed together in services
   - adminProfile detection scattered across codebase
   - Inconsistent token payload handling

2. **Access Control Problems:**
   - Academy-level access control incomplete
   - Support role not implemented
   - Revenue access not properly gated
   - Teacher cannot see revenues - currently relies on frontend checks (brittle)
   - Scattered role checks across 30+ services

3. **Financial Access Control:**
   - Admin sees: All academies revenue + platform revenue
   - Manager sees: Own academy revenue + teacher earnings (but not platform total)
   - Teacher sees: Nothing (should not access financial endpoints)
   - Student sees: Nothing
   - **Support role missing:** Should have ADMIN permissions but no revenue/admin access

4. **Admin Panel Logic Issues:**
   - useAccessControl hook has complex permission resolution
   - AccessControlGuard mixes frontend + backend permission checks
   - User management lacks support for support role
   - Manager role editing is incomplete

5. **User Management Gaps:**
   - Cannot upgrade student → teacher (manager partial support)
   - Cannot create support role users
   - Downgrade logic incomplete
   - Password reset crosses academy boundaries
   - No audit trail for role changes

---

## REQUIREMENTS & FEATURES TO IMPLEMENT

### 1. Platform-Level Features (Admin Only)
- ✅ View all academies with activity metrics
- ✅ View all users across all academies with filtering
- ✅ Deactivate/archive content globally
- ✅ Manage profile data and roles (create/upgrade/downgrade)
- ✅ View platform-level revenue & analytics
- ⚠️ **Support Role** management (NEW) - able to do admin tasks except:
  - Cannot see revenues
  - Cannot affect admin accounts
  - Cannot access platform settings
  - Cannot promote users to admin

### 2. Academy Manager Features
- ✅ Manage academy data and settings
- ✅ Upgrade/downgrade students to teachers in own academy
- ⚠️ Set voucher codes for discounts (verify discount code logic)
- ✅ View own academy revenue
- ✅ View teacher earnings (teachers cannot see)
- ❌ Create announcement for academy
- ❌ Manage category/course visibility per student

### 3. Financial Access Control (Critical)
- **Admin:** Full platform + all academies
- **Support:** NO access to any financial endpoints
- **Manager:** Own academy only
- **Teacher:** NO access (verify endpoints reject)
- **Student:** NO access

### 4. Content Deactivation (NEW Feature)
- Deactivate courses without deleting
- Deactivate lessons without deleting
- Deactivate products without deleting
- Propagate visibility to frontend (is_published check)

### 5. Multi-Academy Domain Resolution
- Private slug: `/edusphere/academy-slug`
- Public domain: `academy.com`
- Both resolve same content (verify routing logic)

---

## ANALYSIS TASKS

### Task A: Schema & Data Model Review
1. **Partition analysis:**
   - Identify platform-level tables (AdminProfile, Platform settings)
   - Identify academy-scoped tables (Course, Lesson, Category - must have academy_id)
   - Identify user-scoped tables (Cart, Order, Enrollment - must have profile_id)

2. **Access control modeling:**
   - Map current RolePermission usage
   - Identify missing constraints (e.g., academy_id checks)
   - Suggest indexes for multi-tenant queries

3. **Financial tables review:**
   - PlatformFinancialRecord structure
   - SchoolFinancialRecord structure
   - Transaction tracking completeness
   - Suggest audit logging additions

### Task B: Backend Service Architecture Review
**Scope:** Analyze these 12+ services:
- `users.service.ts` - User/profile management
- `auth.service.ts` - Authentication, token generation
- `enrollments.service.ts` - Course enrollment logic
- `courses.service.ts` - Course CRUD + publishing
- `lessons.service.ts` - Lesson management
- `financial.service.ts` - Revenue calculations
- `payments.service.ts` - Payment processing
- `discounts.service.ts` - Discount code/voucher logic
- `categories.service.ts` - Category management
- `products.service.ts` - Product management
- `orders.service.ts` - Order processing
- `videos.service.ts` - Video upload/management

**For each service, provide:**

1. **Current access control logic:**
   - How does it check user role/academy?
   - What's the query scope (platform vs academy)?
   - Are there bugs in restrictions?

2. **Issues identified:**
   - Cross-academy data leaks possible?
   - Insufficient role checks?
   - Missing academy_id filtering?
   - Scattered permission logic?

3. **Refactoring suggestions:**
   - Centralize academy filtering
   - Move permission checks to middleware/decorator
   - Simplify role hierarchy usage

### Task C: Admin Panel Component Logic Review
**Scope:** Analyze these 8+ component families:
- `access-control/AccessControlGuard.tsx` - Permission enforcement
- `users/` - User management CRUD
- `dashboard/` - Analytics & overview
- `course/` - Course management
- `lesson/` - Lesson management
- `category/` - Category management
- `product/` - Product management
- `modal/` - Form modals

**For each component, evaluate:**

1. **Permission logic correctness:**
   - Are role checks complete?
   - Can manager edit student/teacher in other academies?
   - Can support role see financial features?
   - Is deactivation vs deletion clear?

2. **API call safety:**
   - Are query parameters sanitized?
   - Are filters applied before fetch?
   - Can user access resources outside their scope?

3. **Frontend-backend sync:**
   - Does frontend trust backend?
   - Are there duplicate permission checks?
   - What happens if backend rejects action?

### Task D: Implementation Roadmap
1. **Phase 1 (Stability):**
   - Implement Support role with proper restrictions
   - Audit financial access in all services
   - Add academy_id checks to all scoped queries
   - Implement audit logging for sensitive actions

2. **Phase 2 (Features):**
   - Content deactivation (not deletion)
   - Teacher earnings dashboard
   - Voucher code management
   - Academy analytics dashboard

3. **Phase 3 (Polish):**
   - Caching strategy for access checks
   - Performance optimization
   - Documentation

---

## DELIVERABLES REQUIRED

### 1. Architecture Analysis Document
- Current access control flow diagram
- Security gaps identified with severity levels
- Data partitioning analysis (platform vs academy vs user)
- Role permission matrix (table: role vs resource vs action)

### 2. Refactoring Plan
- Concrete code changes with before/after
- New guard/decorator patterns to implement
- Service consolidation suggestions
- Prioritized bug fixes with estimated effort

### 3. Implementation Guide for Each Feature
For **Support Role**, **Content Deactivation**, **Voucher Codes**, **Manager Earnings View**:
- SQL/Prisma migrations needed
- Service method signatures and logic
- API endpoint specifications
- Admin panel component updates
- Test scenarios

### 4. Code Review Checklist
- Security checklist (role access, data isolation)
- Performance checklist (N+1 queries, indexes)
- Maintainability checklist (code organization, naming)
- Testing checklist (unit, integration, e2e scenarios)

### 5. Database Audit Questions
- Which tables are missing academy_id that should have it?
- Which queries could leak cross-academy data?
- What indexes are missing for multi-tenant queries?
- Should we add soft-delete for content (is_active)?

---

## CONSTRAINTS & GUIDELINES

1. **Code Philosophy:**
   - Simplicity first: minimize abstractions
   - Stability: reduce bugs not add features
   - Clarity: self-documenting code over comments
   - Reusability: share access control logic across services

2. **No Breaking Changes:**
   - Must support existing auth tokens
   - Current API signatures stay compatible
   - Database backward compatibility required

3. **Focus Areas:**
   - Security: prevent cross-academy data leaks
   - Maintainability: reduce code duplication
   - Clarity: obvious who can do what

---

## TESTING SCENARIOS TO VALIDATE

### Access Control Tests
- [ ] Admin can view all users/academies
- [ ] Admin creates support role (cannot see revenues)
- [ ] Support role cannot create/edit admin users
- [ ] Manager cannot see other academy users
- [ ] Manager cannot see platform revenues
- [ ] Teacher sees own courses only
- [ ] Student cannot access admin endpoints
- [ ] Deactivate course hides from student listings

### Financial Access Tests
- [ ] Admin sees platform revenue + academy breakdowns
- [ ] Manager sees own academy revenue only
- [ ] Support role gets 403 on any /financial endpoint
- [ ] Teacher cannot access /financial endpoints

### Domain/Routing Tests
- [ ] Private slug `/edusphere/{slug}/*` routes to academy
- [ ] Public domain `*.com/*` routes to same academy
- [ ] Both show same content/permissions

---

## ROLE PERMISSION MATRIX (Reference)

| Feature | Admin | Support | Manager | Teacher | Student |
|---------|:-----:|:-------:|:-------:|:-------:|:-------:|
| View all users | ✅ | ❌ | ❌* | ❌ | ❌ |
| View platform revenue | ✅ | ❌ | ❌ | ❌ | ❌ |
| View academy revenue | ✅ | ❌ | ✅* | ❌ | ❌ |
| View teacher earnings | ✅ | ❌ | ✅* | ❌ | ❌ |
| Create courses | ✅ | ❌ | ✅* | ✅* | ❌ |
| Publish courses | ✅ | ❌ | ✅* | ❌ | ❌ |
| Create support users | ✅ | ❌ | ❌ | ❌ | ❌ |
| Create/edit admin | ✅ | ❌ | ❌ | ❌ | ❌ |
| Deactivate content | ✅ | ❌ | ✅* | ❌ | ❌ |

*Only for own academy scope

---

## PROMPTING STRATEGY FOR AI MODEL

1. **Start with schema understanding** - ensure AI grasps multi-tenant structure
2. **Define role hierarchy clearly** - reference matrix above
3. **Show concrete examples** - "Manager should only see_profile_id` for academy 5, not 7"
4. **Highlight gaps** - "Currently support role not implemented"
5. **Request prioritized output** - security issues first, then features
6. **Ask for code diffs** - before/after specific functions
7. **Validate assumptions** - "Is teacher earnings only visible to manager of that teacher's academy?"

---

## MODEL RECOMMENDATION: **Claude Sonnet 3.5**

**Why Sonnet for this task:**
- ✅ Excellent at code analysis and refactoring
- ✅ Great with TypeScript/NestJS patterns
- ✅ Fast enough for large codebase reviews (your Backend is ~5000+ LOC)
- ✅ Strong at identifying access control issues
- ✅ Good at writing SQL/Prisma migration plans
- ✅ Cost-effective for iterative refinement
- ✅ Fast feedback loop for implementation

**When to use Opus instead:**
- If you want production-grade security audit (add 30% confidence)
- If you want deep architectural redesign (current codebase restructuring)
- If you need complex dependency injection refactoring

**For your case:** **Start with Sonnet**, escalate to Opus only if findings reveal major architecture flaws.

---

## NEXT STEPS

1. Provide Sonnet with:
   - This prompt
   - Your actual code files (Backend/src/* and AdminPanel/components/*)
   - Specific pain points you've encountered

2. Ask Sonnet to:
   - Identify security gaps (return priority list)
   - Create support role implementation guide
   - Provide financial access control audit
   - Suggest architecture improvements

3. Iterate on:
   - Specific endpoints/services causing issues
   - Test scenarios for verification

---

**Estimated Analysis Time:** 5-10 minutes (with code reading)  
**Implementation Time:** 2-4 weeks (depending on scope and team size)
