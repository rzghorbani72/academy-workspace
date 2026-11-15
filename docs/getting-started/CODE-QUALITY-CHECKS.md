# 🔍 Code Quality Checks - Comprehensive Guide

Extended analysis of code quality beyond production readiness. These checks ensure maintainability, security, and scalability.

---

## 1. Clean Code Analysis

### What We Check

**File Sizes**
- ❌ **Large files (>500 lines):** Code smell, should be split
- ✅ **Optimal size (100-300 lines):** Easier to understand and test

```bash
# Find large files
find src -name "*.ts" -exec wc -l {} + | sort -rn | head -20
```

**Directory Depth**
- ❌ **Too deep (>6 levels):** Cognitive overload
- ✅ **Optimal depth (3-5 levels):** Clear organization

```
src/
├── modules/           (Level 1)
│   └── users/         (Level 2)
│       ├── dto/       (Level 3)
│       ├── services/  (Level 3)
│       └── controllers/ (Level 3)
```

**Code Smells**
- ❌ Commented-out code
- ❌ Multiple console.log statements
- ❌ Magic numbers without explanation
- ❌ Duplicate code blocks
- ✅ Single responsibility per function
- ✅ Clear naming
- ✅ DRY principle

**Example Issues Found**

```typescript
// ❌ BAD - Magic number, no comment
function validateAge(age: number) {
  if (age < 18) return false;  // Magic number 18
  if (age > 150) return false; // Magic number 150
}

// ✅ GOOD - Clear constants
const MIN_AGE = 18;
const MAX_AGE = 150;

function validateAge(age: number) {
  if (age < MIN_AGE || age > MAX_AGE) {
    return false;
  }
  return true;
}
```

---

## 2. Security Vulnerabilities

### OWASP Top 10 Checks

#### 1. SQL Injection
```typescript
// ❌ VULNERABLE
const query = `SELECT * FROM users WHERE email = '${email}'`;
db.query(query);

// ✅ SAFE
const users = await prisma.user.findUnique({
  where: { email: email }
});
```

**Check:**
```bash
grep -r "\$query\|\.query(" src/ | grep -v "prisma"
```

#### 2. XSS (Cross-Site Scripting)
```typescript
// ❌ VULNERABLE - Frontend only, but watch for API responses
<div dangerouslySetInnerHTML={{ __html: userData }} />
<div innerHTML={userInput} />

// ✅ SAFE
<div>{userData}</div>  // React escapes by default
```

**Check:**
```bash
grep -r "innerHTML\|dangerouslySetInnerHTML" src/
```

#### 3. Hardcoded Secrets
```typescript
// ❌ VULNERABLE
const API_KEY = 'sk_live_abc123';
const DB_PASSWORD = 'mypassword123';

// ✅ SAFE
const API_KEY = process.env.STRIPE_KEY;
const DB_PASSWORD = process.env.DATABASE_PASSWORD;
```

**Check:**
```bash
grep -r "password\|secret\|api_key\|token" src/ | grep -E "[:=]\s*['\"]"
```

#### 4. Outdated Dependencies
```bash
# Check for vulnerabilities
npm audit

# Check for outdated packages
npm outdated

# Fix automatically
npm audit fix
```

#### 5. Unvalidated Input
```typescript
// ❌ VULNERABLE
app.post('/users', (req, res) => {
  const user = req.body;  // No validation!
  db.saveUser(user);
});

// ✅ SAFE
@Post('/users')
async createUser(@Body() dto: CreateUserDto) {
  // CreateUserDto has @IsEmail, @MinLength, etc.
  return await this.userService.create(dto);
}
```

---

## 3. Test Coverage

### What to Measure

**Unit Test Coverage**
```bash
npm test -- --coverage
```

**Expected Coverage Targets**
- ❌ <40%: Critical - major gaps
- ⚠️ 40-70%: Warning - missing important paths
- ✅ 70-85%: Good - most logic covered
- ✅ 85%+: Excellent

**Coverage Reports**
```
Statements   : 78.5% ( 523/666 )
Branches     : 72.1% ( 201/279 )
Functions    : 85.2% ( 152/178 )
Lines        : 80.3% ( 498/620 )
```

**What to Test**
- ✅ Happy path (main functionality)
- ✅ Error cases (what happens when things break)
- ✅ Edge cases (boundary conditions)
- ✅ Integration (multiple components together)

**Example Test**
```typescript
describe('UserService', () => {
  it('should create user with valid email', async () => {
    const user = await service.create({
      email: 'test@example.com',
      name: 'Test User'
    });
    expect(user.id).toBeDefined();
  });

  it('should reject user with invalid email', async () => {
    expect(() =>
      service.create({
        email: 'invalid-email',
        name: 'Test'
      })
    ).toThrow();
  });
});
```

---

## 4. Logging Completeness

### What to Log

**Always Log**
- ✅ Errors and exceptions
- ✅ Important state changes
- ✅ External API calls
- ✅ Database queries (in development)
- ✅ Authentication/authorization events
- ✅ Business-critical operations

**Never Log**
- ❌ Passwords or API keys
- ❌ Personal data (unless required)
- ❌ PII (Personally Identifiable Information)
- ❌ Credit card numbers

**Logging Levels**

| Level | When to Use | Example |
|-------|-----------|---------|
| DEBUG | Development details | "Checking user permissions" |
| INFO | Important events | "User logged in successfully" |
| WARN | Something unusual | "Payment retry #3" |
| ERROR | Something broke | "Database connection failed" |

**Example Logging**
```typescript
// ❌ BAD - No logging
async function processPayment(orderId: string) {
  const order = await db.getOrder(orderId);
  const result = await stripe.charge(order.amount);
  await db.updateOrder(orderId, { status: 'paid' });
}

// ✅ GOOD - Comprehensive logging
async function processPayment(orderId: string) {
  logger.info('Processing payment', { orderId });
  
  try {
    const order = await db.getOrder(orderId);
    if (!order) {
      logger.warn('Order not found', { orderId });
      throw new NotFoundError('Order not found');
    }

    logger.info('Charging customer', { orderId, amount: order.amount });
    const result = await stripe.charge(order.amount);
    
    logger.info('Payment successful', { orderId, stripeId: result.id });
    await db.updateOrder(orderId, { status: 'paid' });
    
  } catch (error) {
    logger.error('Payment failed', { orderId, error: error.message });
    throw error;
  }
}
```

---

## 5. Architecture & Project Flow

### Proper NestJS Structure

```
src/
├── modules/              # Feature modules
│   ├── users/
│   │   ├── dto/          # Data transfer objects (validation)
│   │   ├── entities/     # Database entities
│   │   ├── services/     # Business logic
│   │   ├── controllers/  # HTTP endpoints
│   │   └── users.module.ts
│   ├── payments/
│   │   ├── dto/
│   │   ├── services/
│   │   └── payments.module.ts
│   └── ...
├── common/               # Shared utilities
│   ├── decorators/
│   ├── filters/          # Exception filters
│   ├── guards/           # Auth guards
│   ├── interceptors/     # Request/response interceptors
│   └── pipes/            # Validation pipes
├── config/               # Configuration
├── logger/               # Logging setup
├── app.module.ts         # Root module
└── main.ts               # Entry point
```

### Dependency Injection
```typescript
// ✅ GOOD - Loose coupling
@Controller('users')
export class UsersController {
  constructor(private readonly userService: UserService) {}

  @Get(':id')
  async getUser(@Param('id') id: string) {
    return this.userService.findById(id);
  }
}

// ❌ BAD - Tight coupling
export class UsersController {
  private userService = new UserService();  // Direct instantiation
}
```

### Module Organization
```typescript
// ✅ GOOD - Clear exports
@Module({
  imports: [AuthModule, DatabaseModule],
  controllers: [UsersController],
  providers: [UsersService],
  exports: [UsersService],  // Available to other modules
})
export class UsersModule {}
```

---

## 6. TypeScript Strictness

### Configuration

**tsconfig.json Best Practices**
```json
{
  "compilerOptions": {
    "strict": true,                    // Enable all strict checks
    "strictNullChecks": true,          // Prevent null/undefined errors
    "strictFunctionTypes": true,       // Strict function signatures
    "strictBindCallApply": true,       // Strict bind/call/apply
    "strictPropertyInitialization": true,  // Properties must be initialized
    "noImplicitAny": true,             // Error on implicit any
    "noImplicitThis": true,            // Error on implicit this
    "alwaysStrict": true,              // Use "use strict"
    "noUnusedLocals": true,            // Error on unused variables
    "noUnusedParameters": true,        // Error on unused parameters
    "noImplicitReturns": true,         // All code paths must return
    "noFallthroughCasesInSwitch": true // Error on switch fallthrough
  }
}
```

### Type Safety Examples

```typescript
// ❌ LOOSE - Using any
function process(data: any): any {
  return data.something;  // Could be anything
}

// ✅ STRICT - Proper types
interface User {
  id: string;
  name: string;
  email: string;
}

function processUser(user: User): string {
  return user.name.toUpperCase();
}

// ❌ LOOSE - Nullable without checking
function getUserName(user: User | null): string {
  return user.name;  // ERROR: user could be null
}

// ✅ STRICT - Proper null handling
function getUserName(user: User | null): string {
  if (!user) {
    return 'Unknown';
  }
  return user.name;
}
```

---

## 7. Dependency Management

### What to Check

**Dependency Bloat**
```bash
# See what's installed
npm ls

# Find duplicate dependencies
npm dedupe

# Audit disk usage
npm ls --depth=0
```

**Example Issues**

| Problem | Impact | Fix |
|---------|--------|-----|
| Too many dependencies | Larger bundle, more vulnerabilities | Remove unused packages |
| Outdated versions | Security vulnerabilities | `npm update` |
| Duplicate versions | Larger bundle | `npm dedupe` |
| Unused dependencies | Slower installation | Remove from package.json |

**Good Practices**
- ✅ Use exact versions for critical packages
- ✅ Review large new dependencies
- ✅ Keep dependencies updated
- ✅ Audit regularly (`npm audit`)
- ✅ Remove unused packages

---

## 8. Performance Checks

### Backend Performance

```bash
# Check startup time
time npm run start

# Monitor memory usage
node --max-old-space-size=512 dist/main.js

# Profile slow operations
node --prof dist/main.js
```

### Database Performance

```typescript
// ❌ SLOW - N+1 queries
const users = await db.user.findMany();
for (const user of users) {
  user.posts = await db.post.findMany({  // Query per user!
    where: { userId: user.id }
  });
}

// ✅ FAST - Single query
const users = await db.user.findMany({
  include: { posts: true }  // Join in one query
});
```

---

## Automated Checks

### Running All Checks

```bash
# Production readiness
npm run production-check

# Code quality
npm run production-check:quality

# Tests
npm test -- --coverage

# Linting
npm run lint

# Type checking
npx tsc --noEmit

# Security audit
npm audit
```

### Pre-commit Hook

```bash
# Install husky
npm install husky --save-dev

# Set up hook
npx husky install

# Add to pre-commit
npx husky add .husky/pre-commit "npm run lint && npm test"
```

---

## Summary Scorecard

Create a quality scorecard:

```
Backend Code Quality Scorecard
═════════════════════════════════════════════════════════════

Clean Code
  • File sizes              ✅ All < 400 lines
  • Directory depth         ✅ Max 5 levels  
  • Code duplication        ⚠️  3 duplicate blocks found
  • Magic numbers           ❌ 15+ magic numbers
  Score: 75%

Security
  • SQL injection           ✅ Using Prisma only
  • XSS prevention          ✅ No innerHTML
  • Hardcoded secrets       ❌ 8 secrets found
  • Dependency audit        ✅ 0 vulnerabilities
  Score: 80%

Testing
  • Unit test coverage      ⚠️  65% coverage
  • E2E tests               ✅ 20+ tests
  • Critical path covered   ✅ Yes
  Score: 80%

Logging
  • Error logging           ✅ All errors logged
  • Business event logging  ⚠️  Incomplete in 3 modules
  • Sensitive data logging  ✅ No secrets logged
  Score: 75%

Architecture
  • Module structure        ✅ Proper organization
  • Circular dependencies   ⚠️  2 potential cycles
  • Separation of concerns  ✅ Clear boundaries
  Score: 85%

TypeScript
  • Strict mode enabled     ✅ Yes
  • No 'any' types          ⚠️  12 'any' uses
  • Null checks             ✅ All checked
  Score: 85%

Dependencies
  • Outdated packages       ⚠️  5 packages outdated
  • Unused dependencies     ✅ None found
  • Vulnerability audit     ✅ 0 vulnerabilities
  Score: 80%

═════════════════════════════════════════════════════════════
OVERALL CODE QUALITY: 80% ✅

Recommended Actions:
  1. Remove 8 hardcoded secrets
  2. Add magic number constants
  3. Add 15% more unit test coverage
  4. Update 5 outdated packages
  5. Reduce 'any' type usage
```

---

## Next Steps

1. **Run checks:** `npm run production-check:quality`
2. **Address critical issues** (red)
3. **Improve warnings** (yellow)
4. **Maintain excellence** (green)

See [IMPLEMENTATION-GUIDES.md](./IMPLEMENTATION-GUIDES.md) for fixing specific issues.
