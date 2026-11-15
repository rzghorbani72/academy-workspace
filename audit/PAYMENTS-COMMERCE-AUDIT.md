# Payments & Commerce Audit — Backend (NestJS)

**Scope:** Payment gateway webhooks, payment state machine, cart/order/checkout flow, discount-code application, refund flow, race conditions, amount-tampering
**Date:** 2026-05-19
**Format:** Finding ID `PAY-N`, severity, file:line, brief patch sketch
**Companion documents:** [MULTI-TENANT-DATA-LEAKS.md](./MULTI-TENANT-DATA-LEAKS.md), [AUTH-RBAC-REDESIGN.md](./AUTH-RBAC-REDESIGN.md)

---

## TL;DR

Payments has **three critical paths to "mark any Payment PAID"**: unauth webhooks with no HMAC (PAY-1), an authenticated-but-unrestricted gateway-response endpoint (PAY-3), and `POST /payments` accepting `status: 'PAID'` from the request DTO (PAY-6). The proper `WebhookGuard` at [common/guards/webhook.guard.ts:44-186](Backend/src/common/guards/webhook.guard.ts#L44-L186) is provided in `CommonModule` but never `@UseGuards()`-applied — dead code, same pattern as CRIT-5.

Refund flow is **entirely unimplemented** (PAY-7), but the schema columns exist with no aggregate, so any future partial-refund route will trivially over-refund. The cart→order transition is **non-transactional** (PAY-9). Discount `used_count` increment **races** (PAY-8). Combined with CRIT-13 (no `Order.academy_id`), cross-academy cart contents flow through unchallenged into Payment + Enrollment grant — a student on Academy A can enroll in Academy B courses (PAY-10 + PAY-12).

**Treat PAY-1, PAY-3, PAY-6 as P0** — exploitable today without authentication or with the lowest-privilege authenticated session.

---

## SECTION 1 — Webhook Vulnerabilities (HIGHEST PRIORITY)

### PAY-1 — 10 of 12 webhook endpoints accept ANY POST body, mark Payment PAID
**Severity:** CRITICAL (CVSS ~9.8 — unauthenticated, network-reachable, financial integrity)
**Files:** [gateway-response.controller.ts:216-239 (ZarinPal), 311-334 (Mellat), 336-359 (Parsian), 362-385 (Iyzico), 387-410 (PayTR), 412-435 (Garanti), 437-460 (Akbank), 462-485 (YapiKredi), 487-510 (VakifBank)](Backend/src/payments/gateway-response.controller.ts#L216-L510)

Each `@Public()` POST receives `paymentId` from the URL and a body, then calls `processGatewayResponse(paymentId, '<Gateway>', body, WEBHOOK)`. **No signature check, no source-IP allowlist, no replay protection, no correlation to internal session.** `processGatewayResponse` ([gateway-response.service.ts:308-433](Backend/src/payments/gateway-response.service.ts#L308-L433)) selects a processor by gateway name (line 315), reads `status` from the body (e.g. `rawResponse.Status === 100` for ZarinPal at line 639), and **lines 406-422 update the Payment to `status: 'PAID'`** with the attacker-supplied transaction_id.

**Attack:** `curl -X POST .../webhook/zarinpal/<victimPaymentId> -d '{"Status":100,"RefID":"FAKE"}'`. The Throttler at 10/min/IP is trivially defeated by rotation; `paymentId` is a predictable auto-increment.

Stripe/PayPal DO verify signatures (lines 254, 289) **but** with a dev-mode bypass (lines 44-48, 82-87) that returns `true` when `NODE_ENV !== 'production'` or the secret is missing. Verify production env actually sets `STRIPE_WEBHOOK_SECRET`/`PAYPAL_WEBHOOK_SECRET`.

**Patch:** Apply existing `WebhookGuard` with per-gateway `@WebhookSecret(...)` decorators to every webhook route. For correlation-only gateways like ZarinPal, do not call `processGatewayResponse` from the webhook at all — require the browser-redirect path through `verifyPayPingPayment` (which checks the stored `authority`). Reject the `NODE_ENV` bypass; gate it on an explicit `WEBHOOK_DEV_BYPASS=true` flag.

---

### PAY-2 — `WebhookGuard` is dead code
**Severity:** HIGH (root cause of PAY-1)
**Files:** [common/guards/webhook.guard.ts:44-186](Backend/src/common/guards/webhook.guard.ts#L44-L186), [common/common.module.ts:9-30](Backend/src/common/common.module.ts)

A complete `WebhookGuard` with HMAC-SHA256 verification (4 signature formats), timing-safe compare, 5-min replay window. Exported in `CommonModule`, re-exported via `security/index.ts`. **`grep -rn '@UseGuards.*WebhookGuard'` returns zero hits.** Same anti-pattern as `ResourceAccessGuard` (CRIT-5). Patch: actually use it per PAY-1, plus a CI lint that fails on `@Public()` paths matching `/webhook/`.

---

### PAY-3 — `POST /gateway-responses/process/:paymentId/:gatewayName` has no role decorator
**Severity:** CRITICAL (any authenticated user → mark any Payment PAID)
**File:** [gateway-response.controller.ts:138-164](Backend/src/payments/gateway-response.controller.ts#L138-L164)

No `@Public()` (so JWT required) **and no `@Roles(...)`**. `RolesGuard` returns true when no `@Roles` decorator is present on method or class. So any JWT-bearer — a freshly-registered STUDENT — can `POST /gateway-responses/process/<paymentId>/PayPing -d '{"code":1}'` and `processGatewayResponse` flips the Payment to PAID exactly as in PAY-1. The attacker can pick the gateway whose success-condition is most permissive ("PayPing" needs only `{"code":1}`).

**Patch:** Delete the endpoint (no frontend uses it; webhooks already invoke `processGatewayResponse`), or restrict to ADMIN with `@OnlyExactRole()`.

---

### PAY-4 — Webhook amount not reconciled against Payment.amount
**Severity:** HIGH
**File:** [gateway-response.service.ts:406-422](Backend/src/payments/gateway-response.service.ts#L406-L422)

When flipping to PAID, the gateway-reported `amount` is stored on `PaymentGatewayResponse.amount` but never compared to `Payment.amount`. Webhook claiming "paid 1 IRR" for a 1,000,000-IRR payment is accepted; enrollment is granted. PayPing verify path ([payments.service.ts:786-836](Backend/src/payments/payments.service.ts#L786-L836)) doesn't compare amounts either — it trusts `result.ok` from the gateway adapter.

**Patch:** Reject when `processedData.amount != null && processedData.amount !== payment.amount`; mark FAILED with `failure_reason: 'amount mismatch'`. Same in PayPing verify.

---

### PAY-5 — No webhook replay protection
**Severity:** MEDIUM
**File:** [gateway-response.service.ts:199-247](Backend/src/payments/gateway-response.service.ts#L199-L247), [schema.prisma:831-856](Backend/prisma/schema.prisma#L831-L856)

`PaymentGatewayResponse.transaction_id` has only `@@index`, not `@@unique`. A replayed webhook produces a second response row and a second `payment.update` — idempotent on `status` but **overwrites `gateway_id`, `platform_fee`, `instructor_fee`, `notes`** with the replay's values. Patch: `@@unique([payment_id, gateway_id, transaction_id])`; in `processGatewayResponse` catch the constraint violation and return 200 OK without re-running the transition.

---

## SECTION 2 — Payment State Machine

### PAY-6 — `POST /payments` accepts `status` from client DTO (auth'd users can self-mint PAID rows)
**Severity:** CRITICAL
**Files:** [payments.controller.ts:44-63](Backend/src/payments/payments.controller.ts#L44-L63), [payments.service.ts:39-158](Backend/src/payments/payments.service.ts#L39-L158), [payment.dto.ts:32-35](Backend/src/payments/dto/payment.dto.ts#L32-L35)

`CreatePaymentDto.status` is an optional, validated `PaymentStatus` enum field with a default of PENDING. `createPayment()` writes it straight to the row at line 117: `status: createDto.status || PaymentStatus.PENDING`. The route is `@Roles(ROLES.TEACHER)`, which (per HIGH-8) means TEACHER, MANAGER, ADMIN all pass. The role check at service line 60 is the same set.

**Attack (TEACHER in Academy A):**
```bash
curl -X POST https://api.../payments \
  -H "Authorization: Bearer <TEACHER_JWT>" \
  -d '{
    "course_id": <any-course-in-A>,
    "profile_id": <attacker-or-friend-profile_id>,
    "amount": 0,
    "payment_method": "OFFLINE",
    "status": "PAID"
  }'
```
The course-existence check at line 65 confirms the course belongs to the teacher's academy (good for ADMIN bypass — but a TEACHER's own academy is fine for the exploit). Result: a PAID Payment row for `amount: 0`. The next `verifyPayPingPayment` (or any consumer that reads `status === 'PAID'`) treats it as legitimate — including the enrollment-grant path at `payments.service.ts:839-852`.

The `updatePayment` method does correctly reject status changes at line 621-623, but **`createPayment` set the initial status freely**, so the gate is bypassable. This is a stronger version of CRIT-9 (cross-academy course create): it lets a teacher hand out paid enrollments for free.

**Patch sketch:**
```ts
// payments.service.ts:39 — createPayment
// Strip status from createDto; force PENDING.
// Any "mark as paid" path must go through the verify/webhook flow.
data: { ...createDto, status: PaymentStatus.PENDING, ... }
```
Better: split into two routes. `POST /payments/manual-record` for the rare offline-payment workflow (admin only, audit-logged). `POST /payments/checkout` for the gateway-initiated flow (already exists). Delete `CreatePaymentDto.status` from the DTO.

---

### PAY-7 — Refund flow does not exist; schema has `refund_amount` but no validator
**Severity:** HIGH (when implemented as currently designed, will be exploitable)
**Files:** [schema.prisma:776-777](Backend/prisma/schema.prisma#L776-L777), grep confirms no `refund` method exists in `payments.service.ts` or `orders.service.ts`

`Payment.refund_amount` and `Payment.refund_reason` columns exist but no service method writes them. There is no `PUT /payments/:id/refund` route. When this is built (the schema implies it's planned), the design must:

1. Verify caller is ADMIN, or MANAGER scoped to the academy that received the payment (CRIT-13 again — the academy of a payment is currently ambiguous when `order_id` spans multiple academies).
2. Validate `refund_amount <= payment.amount - existing_refund_total`. The `refund_amount` column is a single Int, so partial refunds need a separate `Refund` table or a `total_refunded` aggregate. As specified, a partial refund can be **re-issued by overwriting** `refund_amount` with a new value and re-issuing through the gateway — extracting more than the original payment over multiple calls.
3. Use a serializable transaction or row-level lock when computing eligible refund amount.

**Patch sketch:** Add a `Refund` model:
```prisma
model Refund {
  id          Int      @id @default(autoincrement())
  payment_id  Int
  amount      Int
  reason      String?
  status      RefundStatus  @default(PENDING)
  gateway_ref String?
  created_at  DateTime @default(now())
  Payment     Payment  @relation(fields: [payment_id], references: [id])
  @@index([payment_id])
}
```
The refund service must `SELECT … FOR UPDATE` the parent Payment, sum existing refund amounts in the same transaction, and reject if the new amount overflows.

---

## SECTION 3 — Cart, Discount, and Order Flow

### PAY-8 — Discount `used_count` increment is not atomic; usage_limit bypassable under concurrency
**Severity:** HIGH
**File:** [payments.service.ts:1117-1161](Backend/src/payments/payments.service.ts#L1117-L1161)

`validateAndApplyDiscount` reads `discount.used_count` (line 1118), compares to `usage_limit`, and then `update`s with `increment: 1` (line 1154-1161). The read-then-write is not in a transaction and uses no row lock. Two concurrent checkouts with `used_count = 9, usage_limit = 10` both pass the gate at line 1118, both increment to 10 and 11 → 11 redemptions of a 10-use coupon.

Worse, the increment happens during `validateAndApplyDiscount` (called from `initiateCheckout` line 705), **before payment is captured**. If the user abandons checkout at the bank page, `used_count` is permanently elevated. There is no decrement-on-failure. A malicious user can burn the entire `usage_limit` of any code by initiating then abandoning checkouts.

**Patch sketch:**
```ts
// Use a transaction with serializable isolation OR a conditional update:
const updated = await this.prisma.discountCode.updateMany({
  where: { id: discount.id, used_count: { lt: discount.usage_limit ?? Number.MAX_SAFE_INTEGER } },
  data: { used_count: { increment: 1 } },
});
if (updated.count === 0) return null; // raced; treat as exhausted
```
Defer the increment until the payment is verified PAID; on FAILED/abandoned, no increment occurred. This requires moving the increment out of `validateAndApplyDiscount` and into `verifyPayPingPayment`. The `DiscountUsage` table already exists (line 400-415 schema) and is the right place to track redemptions; derive `used_count` as a view rather than denormalize it.

---

### PAY-9 — `createOrder` is not transactional; cart can be drained twice
**Severity:** HIGH
**File:** [orders.service.ts:21-185](Backend/src/orders/orders.service.ts#L21-L185)

The flow is ~6 separate Prisma calls:
1. `findUnique` cart with items (line 33)
2. `findFirst` shipping address (line 59)
3. `findUnique` academy currency (line 111)
4. `create` Order (line 120)
5. `createMany` OrderItem (line 136)
6. `findUnique` Order with items (line 148)
7. `deleteMany` CartItem (line 176)

None of this is wrapped in `prisma.$transaction`. Failure modes:
- Concurrent `POST /orders` from two tabs: both reads see the same cart (step 1), both create separate Orders with duplicated items, then both delete cart items (step 7 idempotent). User pays twice.
- Item deleted/unpublished after step 1 but before step 4: Order persists with stale price snapshot.
- Stock check at line 94 is read-only; no decrement, no lock. Inventory oversell on concurrent buyers.
- If `OrderItem.createMany` succeeds but `cartItem.deleteMany` (step 7) fails, the user keeps the cart populated and may re-order.

**Patch sketch:**
```ts
return this.prisma.$transaction(async (tx) => {
  const cart = await tx.cart.findUnique({ where: { profile_id: profileId }, include: {...} });
  // ... all reads + writes use `tx` ...
  // For physical products, decrement stock_quantity in the same tx with conditional update.
}, { isolationLevel: 'Serializable' });
```

---

### PAY-10 — `addToCart` / `syncCart` do not check `course.academy_id === current academy`
**Severity:** CRITICAL (extends CRIT-13)
**Files:** [cart.service.ts:277-422](Backend/src/cart/cart.service.ts#L277-L422), [cart.service.ts:152-272](Backend/src/cart/cart.service.ts#L152-L272)

`addToCart`'s course-existence check at line 293-299 filters only by `id`, `is_published: true`, `deleted_at: null`. No academy filter. A student in Academy A can `POST /cart/items {course_id: <Academy-B-id>, item_type: 'COURSE'}` and the item lands in their cart. `syncCart` is identical (line 175-181). `createOrder` then accepts the cross-academy cart.

CRIT-13 already noted that orders can mix academies; this finding pins down the entry point and shows it's reachable from the lowest-privilege endpoint. A STUDENT-on-Academy-A subdomain can use this to:
1. Discover Academy B course IDs (enumerate `/courses/<id>` with the multi-tenant header bypass from CRIT-1, or just guess sequentially).
2. Add them to cart on Academy A.
3. Checkout — the payment goes to Academy A's gateway config (or fails for missing course), but the OrderItem references Academy B's Course.
4. After payment, `payments.service.ts:839-852` upserts an Enrollment for `course_id` (the Academy B course). The student now has free access to Academy B's content.

**Patch sketch:** Two-layer fix:
```ts
// cart.service.ts:293 — add academy filter using token's academyId
const course = await this.prisma.course.findFirst({
  where: { id: addDto.course_id, is_published: true, deleted_at: null, academy_id: this.request.academyId },
});
```
Same for Product at line 356. And at order-creation (CRIT-13), reject the entire cart if `cart.CartItem.some(item => item.Course?.academy_id !== currentAcademyId)`.

---

### PAY-11 — Order `total_amount` is computed server-side (good) but doesn't honor discount
**Severity:** MEDIUM
**File:** [orders.service.ts:70-107](Backend/src/orders/orders.service.ts#L70-L107)

`totalAmount` is summed from `Course.price` and `Product.price` server-side (lines 82, 98). The client cannot tamper. **But:** there is no discount-code parameter on `CreateOrderDto`, no per-OrderItem discount allocation, and no shipping calculation (always 0 at line 126). Discount codes are applied only on the payment side (`initiateCheckout` line 704), not in `createOrder`. This means:
- Order.total_amount stores the full pre-discount amount.
- Payment.amount stores the post-discount amount.
- The two diverge with no audit trail in Order. Financial reconciliation needs to track this delta.

**Patch sketch:** Either (a) compute discount in `createOrder` and store the breakdown in OrderItem, or (b) on payment-PAID, write `Order.total_amount = payment.amount` so the two are reconciled. Document which is canonical.

---

### PAY-12 — Discount-code application does NOT scope to cart items' academy
**Severity:** HIGH
**Files:** [payments.service.ts:1084-1168](Backend/src/payments/payments.service.ts#L1084-L1168), [discounts.service.ts:398-483](Backend/src/discounts/discounts.service.ts#L398-L483)

`validateAndApplyDiscount` looks up the discount by `code` only (line 1093). It does **not** verify `discount.academy_id === course.academy_id` or `discount.academy_id === currentAcademyId`. A 50%-off code created by Academy B (its `academy_id = 2`) can be applied to a checkout for an Academy A course. `validateDiscount` in `discounts.service.ts:398` (the public-facing preview route) has the same gap. Combined with PAY-10, the academy boundary on coupons is non-existent.

`discounts.service.ts:validateDiscount` is invoked from the discounts controller as a preview; it doesn't even require the caller to specify `academy_id`. An attacker can iterate code strings and discover any academy's promo codes (the response says "Discount code is valid" vs "not found").

**Patch sketch:**
```ts
// payments.service.ts:1093 — validateAndApplyDiscount(code, amount, profileId, academyId)
const discount = await this.prisma.discountCode.findFirst({
  where: { code: discountCode, academy_id: academyId },
});
```
Pass `academyId` from `initiateCheckout` (derive from `course.academy_id`, NOT from `this.request.academyId` until CRIT-1 is fixed). In `discounts.service.ts:validateDiscount`, require the caller to pass a `course_id`; resolve `course.academy_id` server-side; filter the discount by that.

Add enumeration protection on the validateDiscount endpoint: rate-limit aggressively, and return identical responses for "code not found" and "code not active" (i.e. don't leak existence).

---

### PAY-13 — Discount min/max/limit enforcement is sound at the DB level but bypassable via stale read
**Severity:** MEDIUM (works correctly under happy path; degrades under concurrency or stale data)
**File:** [payments.service.ts:1111-1132](Backend/src/payments/payments.service.ts#L1111-L1132)

`min_purchase_amount`, `max_discount_amount`, `usage_limit`, `start_date`, `end_date`, `is_active` are all checked server-side. Good. But:
- `usage_type === ONE_TIME` check (line 1121-1131) queries `DiscountUsage` separately, then the parent function writes a new usage row in `recordDiscountUsage`. A second concurrent checkout from the same profile passes the gate. Should be `SELECT … FOR UPDATE` on the discount row.
- `min_purchase_amount` is checked against the per-payment `amount`, not the cart total. For a cart with one course, this is fine. But if/when the cart flow is extended to discount entire orders, the check needs to move to `createOrder`.

---

## SECTION 4 — Order Ownership & Cross-Academy Reporting

### PAY-14 — `GET /orders/:id` filters by `profile_id` only — no admin/manager view
**Severity:** MEDIUM (functional gap rather than vulnerability, but reveals model confusion)
**File:** [orders.service.ts:228-289](Backend/src/orders/orders.service.ts#L228-L289)

`getOrder(id)` filters on `id` AND `profile_id: currentProfileId`. ADMIN and MANAGER cannot view another user's order. There is no `/admin/orders/:id` or `/managers/orders` route. Either:
- This is the intended scope and the orders module has no admin oversight (operationally fragile; refunds and dispute resolution need it), or
- It was an oversight; admins must currently use the `/payments` listing to see orders, which is awkward because the academy filter there is the broken `this.request.academyId`-chain.

**Combined with CRIT-13:** even if you add an admin/manager `getOrder`, "the manager's academy's orders" cannot be defined coherently because `Order` has no `academy_id`. Fix CRIT-13 first (add the column, backfill, validate at create time). Then add admin/manager endpoints that filter `Order.academy_id === currentAcademyId` (manager) or all (admin).

**Patch sketch (after CRIT-13):**
```ts
async getOrdersForAdminOrManager(query) {
  if (currentRole === 'ADMIN') return this.prisma.order.findMany({ where: query, ... });
  if (currentRole === 'MANAGER') return this.prisma.order.findMany({ where: { ...query, academy_id: currentProfile.academy_id } });
  throw new ForbiddenException();
}
```

---

### PAY-15 — `paymentTouchesAcademy` correctly handles cross-academy orders but `getPaymentById` falls back to `profile_id === currentProfileId`
**Severity:** LOW (informational — defensive code that works, but inconsistent semantics)
**File:** [payments.service.ts:1057-1079, 532-550](Backend/src/payments/payments.service.ts#L1057-L1079)

`paymentTouchesAcademy` correctly checks whether any of the payment's OrderItems references a Course or Product in the academy. This is a defensive shim around CRIT-13. The `canView` check at line 543-547 also lets a user view a payment if `payment.profile_id === currentProfileId`. Once CRIT-13 is fixed and `Order.academy_id` is a single value, this shim should be deleted and replaced with `payment.academy_id === currentAcademyId`.

---

## SECTION 5 — Other Issues

### PAY-16 — Stripe webhook signature uses non-raw body (signature will be invalid on a real Stripe webhook)
**Severity:** MEDIUM (functional bug that masks the security one)
**File:** [gateway-response.controller.ts:58-59](Backend/src/payments/gateway-response.controller.ts#L58-L59)

```ts
const payload = typeof body === 'string' ? body : JSON.stringify(body);
const isValid = verifyStripeWebhook(payload, signature, secret);
```

Nest's JSON body parser has already deserialized the body. `JSON.stringify(body)` does NOT recreate Stripe's exact wire bytes (key order may differ, whitespace differs). HMAC over re-serialized JSON will not match Stripe's signature. To verify Stripe webhooks correctly, the **raw body bytes** must be retained — typically via a `bodyParser: false` config on the route plus a raw-body middleware (`express.raw({type: 'application/json'})`) that stores `req.rawBody` for that path.

The `WebhookGuard` at line 86 also tries `(request as any).rawBody`, then falls back to `JSON.stringify(request.body)` — same bug.

Net effect: **even when the Stripe secret is set, signatures will never verify on real-world traffic.** Production webhooks return 403, payment never flips to PAID, customers are charged but not enrolled.

**Patch sketch:** Register a per-path raw-body middleware in `main.ts`:
```ts
app.use('/gateway-responses/webhook/stripe', express.raw({ type: 'application/json' }));
// then in the controller, JSON.parse(req.rawBody) for application logic
```

---

### PAY-17 — `getPaymentMethods` filters by `this.request.academyId` (poisoned by CRIT-1/2/3)
**Severity:** LOW (already covered transitively by CRIT-1; flagged for completeness)
**File:** [payments.service.ts:1300-1359](Backend/src/payments/payments.service.ts#L1300-L1359)

Line 1302 reads `this.request.academyId`, line 1324 uses it as the filter. Once CRIT-1/2/3 is fixed this becomes safe. Note: PaymentGateway in the schema has no `academy_id` column (it's platform-global), so this filter is currently a no-op anyway — `whereConditions.academy_id` is silently ignored by Prisma at runtime. Verify by inspecting actual DB queries.

---

### PAY-18 — `gatewayName` in webhook URL is trusted to select processor
**Severity:** LOW (defense-in-depth)
**File:** [gateway-response.service.ts:315, 630-767](Backend/src/payments/gateway-response.service.ts#L315)

`processGatewayResponse(paymentId, gatewayName, ...)` accepts the gateway name as a string from the URL parameter. The processor map at line 636-758 is hardcoded, so unknown names fall through to a generic INVALID handler — safe. But `assertGatewayAllowed` at line 86-93 only checks "is it PayPing in IRAN_PAYPING_ONLY phase"; for other phases, any string passes. Combine with PAY-1: an attacker can pick "ZarinPal" to get the most permissive success condition even when the actual gateway used for the payment was Stripe.

**Patch sketch:** Cross-reference `Payment.provider` against the URL-supplied `gatewayName`. If they disagree, reject with 400.

---

## SECTION 6 — Recommended Remediation Order

| # | Item | Effort | Risk if skipped |
|---|---|---|---|
| 1 | **PAY-3** — Add `@Roles(ROLES.ADMIN) @OnlyExactRole()` to `process/:paymentId/:gatewayName` (or delete the route) | 0.5 h | Any authenticated user marks any Payment PAID |
| 2 | **PAY-6** — Strip `status` from `CreatePaymentDto`; force PENDING | 1 h | TEACHER mints PAID rows for free |
| 3 | **PAY-1/2** — Wire `WebhookGuard` to all `/webhook/*` routes; provision per-gateway secrets | 1 day | Unauth webhook spoofing flips Payments to PAID |
| 4 | **PAY-16** — Fix Stripe raw-body handling | 0.5 day | Real Stripe webhooks silently fail; symptom masks #3 |
| 5 | **PAY-4** — Reject webhooks where reported amount ≠ Payment.amount | 0.5 day | Pay 1 IRR, receive 1,000,000-IRR course |
| 6 | **PAY-10** — Add `academy_id` filter to `addToCart`/`syncCart` (also fixes CRIT-13 entry point) | 0.5 day | Cross-academy enrollment via cart manipulation |
| 7 | **PAY-12** — Scope discount-code lookup by `course.academy_id` | 0.5 day | Discounts cross academy boundaries |
| 8 | **PAY-9** — Wrap `createOrder` in `prisma.$transaction({ isolationLevel: 'Serializable' })` | 1 day | Double-billing, oversell, stale prices |
| 9 | **PAY-8** — Conditional-update discount `used_count`; move increment to PAID event | 1 day | `usage_limit` bypass; coupon burn |
| 10 | **PAY-5** — Add `@@unique([payment_id, gateway_id, transaction_id])`; idempotency-key column | 0.5 day | Webhook replay overwrites settlement |
| 11 | **PAY-7** — Design + implement Refund model and validator before any refund route ships | 2-3 days | Overrefund vulnerability when shipped |
| 12 | **PAY-14** — Build admin/manager `getOrder` (depends on CRIT-13 done first) | 1 day | Ops cannot resolve disputes |

---

## SECTION 7 — Reproducer One-liners

```bash
# PAY-1 — unauth webhook flips any payment to PAID (ZarinPal example)
curl -X POST https://api.../gateway-responses/webhook/zarinpal/123 \
  -H 'Content-Type: application/json' \
  -d '{"Status":100,"RefID":"FAKE-001"}'

# PAY-3 — auth'd user with any JWT flips any payment to PAID
curl -X POST https://api.../gateway-responses/process/123/PayPing \
  -H "Authorization: Bearer <ANY_USER_JWT>" \
  -d '{"code":1,"refid":"FAKE-002"}'

# PAY-6 — TEACHER self-mints a PAID Payment row
curl -X POST https://api.../payments \
  -H "Authorization: Bearer <TEACHER_JWT>" \
  -d '{"course_id":1,"profile_id":42,"amount":0,"payment_method":"OFFLINE","status":"PAID"}'

# PAY-10 — STUDENT in Academy A adds Academy B course to cart
curl -X POST https://api.../cart/items \
  -H "Authorization: Bearer <STUDENT_A_JWT>" \
  -d '{"course_id":<academy-B-course-id>,"item_type":"COURSE"}'

# PAY-12 — apply Academy B's coupon code to an Academy A checkout
curl -X POST https://api.../payments/checkout \
  -H "Authorization: Bearer <STUDENT_A_JWT>" \
  -d '{"course_id":<A-course>,"amount":100000,"coupon_code":"<B-coupon>","callback_url":"https://x"}'
```

---

## Appendix — Files reviewed for this slice

- [payments/payments.service.ts](Backend/src/payments/payments.service.ts) (1498 lines)
- [payments/payments.controller.ts](Backend/src/payments/payments.controller.ts)
- [payments/gateway-response.controller.ts](Backend/src/payments/gateway-response.controller.ts) (12 `@Public()` webhooks)
- [payments/gateway-response.service.ts](Backend/src/payments/gateway-response.service.ts)
- [payments/dto/payment.dto.ts](Backend/src/payments/dto/payment.dto.ts)
- [orders/orders.service.ts](Backend/src/orders/orders.service.ts)
- [orders/orders.controller.ts](Backend/src/orders/orders.controller.ts)
- [cart/cart.service.ts](Backend/src/cart/cart.service.ts)
- [cart/cart.controller.ts](Backend/src/cart/cart.controller.ts)
- [discounts/discounts.service.ts](Backend/src/discounts/discounts.service.ts) (deepened from HIGH-14/15)
- [common/guards/webhook.guard.ts](Backend/src/common/guards/webhook.guard.ts) — dead code, see PAY-2
- [prisma/schema.prisma](Backend/prisma/schema.prisma) — models Payment, Order, OrderItem, Cart, DiscountCode, DiscountUsage, PaymentGatewayResponse

**Deferred to later slices:** `gateways/` adapters (PayPing, Saman SEP, Mellat BP) — actual HTTP signing; `financial.service.ts` revenue settlement; frontend payment flows; PCI scope of the gateway-config token storage.
