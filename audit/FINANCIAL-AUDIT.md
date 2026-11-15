# Financial Subsystem Audit — Backend (NestJS)

**Scope:** `Backend/src/financial/*` plus surface area of `payments.service.ts` that the financial reports consume.
**Date:** 2026-05-19
**Format:** flag + brief patch sketch.
**Companion docs:** [MULTI-TENANT-DATA-LEAKS.md](./MULTI-TENANT-DATA-LEAKS.md) (CRIT-1/2/3 — `request.academyId` is user-controlled), [AUTH-RBAC-REDESIGN.md](./AUTH-RBAC-REDESIGN.md) (CRIT-21, HIGH-25 — admin auto-create, 5h tokens).

---

## TL;DR

The financial subsystem is poisoned by the multi-tenant foundation bugs (CRIT-1/2/3) and re-poisons itself with a layer of its own: teacher-faking via the Payment writer, no transactional integrity on settlement, instance-field caching of commission/VAT rates across requests, and a "settlement lock" that is written but never read. The single most damaging item in this slice is **FIN-1: any TEACHER can call `POST /payments` with `status: PAID` and a free-text `amount`** — every reporting and settlement path then aggregates those Payments as real revenue and pays out a corresponding `instructor_fee` share. Combined with CRIT-1 (header academy spoofing), a teacher in Academy A can fabricate paid "sales" attributable to courses they author, then call `/financial/monetization/summary` and (after a manager calls `settleAcademy`) be cut a real bank payment via the audit log. There is no `prisma.$transaction` around the settlement state machine, no idempotency key beyond the user-supplied `bank_transaction_code`, and the "settled" total is stored as a stringified number in `AcademySetting` — racing two managers (or one manager with two browser tabs) double-pays the academy.

**Severity summary:**

| | Count |
|---|---|
| CRITICAL | 4 |
| HIGH | 6 |
| MEDIUM | 5 |
| LOW | 2 |

---

## Findings

### FIN-1 — Teacher can inject paid Payment rows with arbitrary amount → inflate teacher payout
**Severity:** CRITICAL
**Files:** [payments.controller.ts:44-56](Backend/src/payments/payments.controller.ts#L44-L56), [payment.dto.ts:5-36](Backend/src/payments/dto/payment.dto.ts#L5-L36), [payments.service.ts:107-141](Backend/src/payments/payments.service.ts#L107-L141), [financial.service.ts:584-668](Backend/src/financial/financial.service.ts#L584-L668)

`POST /payments` is gated `@Roles(ROLES.TEACHER)` (`hasRoleLevel` → TEACHER+) and the DTO accepts `status: PaymentStatus.PAID`, `amount: number`, `course_id`, `profile_id` with **no validation** that the course belongs to the caller, no validation that the profile is a real buyer, no validation that the amount equals the course price, and no validation that the payment was actually authorized by a gateway. The service blindly creates the row.

The teacher monetization branch ([L584-L668](Backend/src/financial/financial.service.ts#L584-L668)) then sums `payment.amount` and `payment.instructor_fee` for `Course.author_id === currentProfileId, status: PAID`. The settlement statement ([L770-L795](Backend/src/financial/financial.service.ts#L770-L795)) treats those same rows as gross revenue and computes `school_net_revenue` and `teacher_payout` from them. `settleAcademy` ([L1088-L1170](Backend/src/financial/financial.service.ts#L1088-L1170)) then pays out the academy share *based on those numbers*.

**Attack path:**
1. Teacher logs in. They have at least one Course they authored.
2. `POST /payments` body: `{course_id: <their course>, profile_id: <their own>, amount: 100000000, payment_method: "CASH", status: "PAID"}`. Row inserted.
3. Manager (legitimate) views `/financial/academies/:id/settlement` — sees inflated `school_net_revenue`.
4. Manager (or admin) calls `POST /financial/academies/:id/settle` with a `bank_transaction_code`. The platform records a payout obligation; real money flows out.

**Patch sketch:**
```ts
// payments.controller.ts:44 — tighten role + add explicit "support" semantics
@Post()
@Roles(ROLES.ADMIN)             // not TEACHER
async createPayment(@Body() dto: CreatePaymentDto) { ... }

// payment.dto.ts — drop user-controllable status, drop amount on user-facing flow
// (real payments come through /payments/checkout + /payments/verify/payping only)
```
The only legitimate non-admin write path to Payment must be the gateway verify callback. Delete or admin-restrict `POST /payments`.

---

### FIN-2 — Instance-field rate caching + `OnModuleInit` on a REQUEST-scoped provider
**Severity:** MEDIUM (subtle correctness, version-dependent)
**File:** [financial.service.ts:38-58](Backend/src/financial/financial.service.ts#L38-L58)

`FinancialService` is `@Inject(REQUEST)`-scoped, so per-request instantiation makes `this.iranVatRate` *usually* request-local — the cross-request race the brief asked about is mitigated by Nest's scoping. **But**: `OnModuleInit` semantics on a REQUEST-scoped provider are Nest-version-dependent (undefined-behavior territory). And `refreshRates()` is only called in three methods; other consumers (`parsePaymentFormulaFactors` at [L216-L255](Backend/src/financial/financial.service.ts#L216-L255), `getStoreRevenueFromPayments`) read the stale boot-time rate.

**Patch sketch:** stop caching on `this`. Replace fields with `await this.getRates()` returning `{vat, commission}` locals at each use site. Drop `onModuleInit`/`refreshRates`.

---

### FIN-3 — `settleAcademy` is non-transactional → partial application, double-pay race
**Severity:** CRITICAL
**File:** [financial.service.ts:1088-1171](Backend/src/financial/financial.service.ts#L1088-L1171)

The flow performs four DB operations:
1. Compute `payableNow` by reading payments + `AcademySetting.settled_total_amount`.
2. Upsert `AcademySetting(settled_total_amount = old + amount)` ([L1112-L1129](Backend/src/financial/financial.service.ts#L1112-L1129)).
3. Upsert `AcademySetting(last_settlement_at)` ([L1132-L1149](Backend/src/financial/financial.service.ts#L1132-L1149)).
4. Append to JSON `settlement_log` via separate read-then-upsert ([L918-L951](Backend/src/financial/financial.service.ts#L918-L951)).

None of this is wrapped in `prisma.$transaction`. Failure between (2) and (3) leaves `settled_total_amount` advanced but no `last_settlement_at`. Failure between (3) and (4) leaves the academy "paid" with no audit-log entry — the bank transaction code is lost.

Worse, the read in step (1) and write in (2) are not atomic. Two concurrent calls (manager double-clicks, two admins, retry on timeout) both observe `settledTotal = 1000`, both compute `payableNow = 500`, both upsert `settled_total_amount = 1500`. Net effect: only one of the 500 increments persists, but the audit log records two bank transactions — the platform owes the academy 500 more than its books say. (Or, if both `amountToSettle` calls clamp to `payableNow`, the platform double-records the same 500 with two different bank codes.)

`AcademySetting.settled_total_amount` is stored as a **stringified number in a generic key/value table**, not in a column with a CHECK or numeric constraint — there's no DB-level protection against the value going negative or non-numeric either.

**Patch sketch:**
1. Move settled state to a real table: `model AcademySettlement { id, academy_id, amount, bank_transaction_code (unique), settled_at, settled_by_profile_id, note }`. Aggregate via `SUM(amount)`.
2. Wrap in `prisma.$transaction`:
```ts
await this.prisma.$transaction(async (tx) => {
  const settled = await tx.academySettlement.aggregate({ where: { academy_id }, _sum: { amount: true } });
  const payable = grossNet - (settled._sum.amount ?? 0);
  if (payable <= 0) throw new BadRequestException(...);
  await tx.academySettlement.create({ data: { academy_id, amount, bank_transaction_code, ... } });
});
```
3. Unique constraint on `(academy_id, bank_transaction_code)` is the idempotency primitive — a retry with the same code is a no-op instead of a double-pay.

---

### FIN-4 — `financial_lock_until` is written but never enforced
**Severity:** HIGH
**Files:** [financial.service.ts:1173-1207](Backend/src/financial/financial.service.ts#L1173-L1207), repo-wide grep

`lockIranFinancialPeriod` upserts `AcademySetting.financial_lock_until = <date>`. Repo grep for `financial_lock_until` finds three hits, **all** are this write path. Nothing reads it. `settleAcademy`, `applyFormulaApplication`, `updateStoreFinancialRecord`, `updatePlatformFinancialRecord` do not consult the lock. A locked period can still be settled, edited, and back-dated. The UI may show a green "locked" badge while the data is mutable.

**Patch sketch:**
```ts
private async assertNotLocked(academyId: number, periodEnd: Date) {
  const v = await this.getAcademySettingValue(academyId, 'financial_lock_until');
  if (!v) return;
  if (periodEnd < new Date(v)) throw new ForbiddenException('Financial period is locked');
}
```
Call from `settleAcademy`, every `update*FinancialRecord`, and `applyFormulaApplication`.

---

### FIN-5 — Settlement / monetization endpoints expose other academies' totals via CRIT-1 header spoofing
**Severity:** CRITICAL (inherits CRIT-1)
**File:** [financial.service.ts:95-114](Backend/src/financial/financial.service.ts#L95-L114), every method that calls `getCurrentAcademyId()`

`getCurrentAcademyId()` returns `this.request.academyId` first ([L100-L101](Backend/src/financial/financial.service.ts#L100-L101)) and only falls back to a DB lookup if the request value is unset. Per CRIT-1/2/3, `request.academyId` is user-controllable via the `X-Academy-ID` header, `?academy_id=` query, or first path segment. So when a MANAGER calls `GET /financial/monetization/summary`, the "their academy" lookup is whatever they put in the header.

**Endpoints with this issue (every method that calls `getCurrentAcademyId()` and uses the result as a tenant filter):**

- `getMonetizationSummary` ([L272](Backend/src/financial/financial.service.ts#L272)) — manager and teacher branches
- `getIranSettlementStatement` ([L679](Backend/src/financial/financial.service.ts#L679))
- `getAcademySettlementTable` ([L958](Backend/src/financial/financial.service.ts#L958)) — manager scope is set from this
- `getAcademySettlementDetail` ([L1046](Backend/src/financial/financial.service.ts#L1046)) — `academyId !== currentAcademyId` check is bypassable
- `settleAcademy` ([L1092](Backend/src/financial/financial.service.ts#L1092)) — **CRITICAL — manager can settle other academies**
- `lockIranFinancialPeriod` ([L1177](Backend/src/financial/financial.service.ts#L1177))
- `setTeacherRevenueVisibility` ([L1212](Backend/src/financial/financial.service.ts#L1212))
- `getStoreFinancialRecords` / `getStoreFinancialSummary` / `getStoreRevenueFromPayments` / `getStoreFinancialOverview` — all use `getCurrentAcademyId()` to gate the manager branch.

**Patch sketch:** in `getCurrentAcademyId`, drop the `request.academyId` fast-path. Always look up via `Profile.academy_id`:
```ts
private async getCurrentAcademyId(): Promise<number | null> {
  const profileId = this.request.user?.['profileId'];
  if (!profileId || this.request.user?.['isAdminProfile']) return null;
  const profile = await this.prisma.profile.findUnique({
    where: { id: profileId }, select: { academy_id: true },
  });
  return profile?.academy_id ?? null;
}
```
This is also blocked by CRIT-1's overall fix (purge request-academyId writes from middleware) — fix at both layers (defense in depth).

---

### FIN-6 — Settlement and monetization endpoints are `@Roles(ROLES.TEACHER)` — teachers see academy-wide and settlement data
**Severity:** HIGH
**File:** [financial.controller.ts:178-228](Backend/src/financial/financial.controller.ts#L178-L228)

`hasRoleLevel(TEACHER)` means **TEACHER, MANAGER, ADMIN** all pass. The following endpoints carry `@Roles(ROLES.TEACHER)`:

- `GET /financial/monetization/summary` ([L160](Backend/src/financial/financial.controller.ts#L160))
- `GET /financial/settlement` ([L178](Backend/src/financial/financial.controller.ts#L178))
- `GET /financial/settlement/export` ([L194](Backend/src/financial/financial.controller.ts#L194)) — CSV
- `GET /financial/settlement/reconciliation` ([L217](Backend/src/financial/financial.controller.ts#L217))

The service code for `getIranSettlementStatement` ([L674-L829](Backend/src/financial/financial.service.ts#L674-L829)) does scope to `Course.author_id === currentProfileId` for the TEACHER branch ([L730-L734](Backend/src/financial/financial.service.ts#L730-L734)), which limits the leak to *their own* course rows. But:

1. **The teacher branch returns gross `platform_fee` and `tax_vat_amount` figures** parsed from `payment.notes`. These are platform internals (commission rate × revenue) that teachers do not need.
2. **The CSV export endpoint also passes through teacher scope** — same data, different format.
3. **`getMonetizationSummary` teacher branch** ([L584](Backend/src/financial/financial.service.ts#L584)) does NOT call `checkTeacherManagerAdminAccess` — relies entirely on the role decorator. If the role decorator is misconfigured (`@Roles()` empty or stripped) the function will service STUDENT or USER without complaint.

**Patch sketch:**
1. Introduce `@RolesOnly()` (see HIGH-8 in MULTI-TENANT report) and apply `@RolesOnly(ROLES.TEACHER, ROLES.MANAGER, ROLES.ADMIN)` so that lower roles can't sneak through.
2. In the teacher branch, return only `teacher_*_revenue` fields. Strip `platform_fee`, `tax_vat_amount`, and platform commission rate from the response.

---

### FIN-7 — `getAcademySettlementTable` issues N+1 settlement statements per page → DoS + per-row CRIT-5 inheritance
**Severity:** MEDIUM (DoS), HIGH (combined with FIN-5)
**File:** [financial.service.ts:1000-1023](Backend/src/financial/financial.service.ts#L1000-L1023)

`getAcademySettlementTable` calls `getIranSettlementStatement(undefined, undefined, academy.id)` **once per academy in the page** (`Promise.all` over up to 100 academies). Each call does a `payment.findMany` with a 2-branch `OR` join on Course→Academy and Order→OrderItem→Course→Academy. A MANAGER calling this hits the rate limit at most pages, and an ADMIN can crash the DB by passing `limit=100&page=N` over many academies.

Also: the inner call to `getIranSettlementStatement` re-invokes `checkTeacherManagerAdminAccess` and `refreshRates` per academy, multiplying DB hits.

**Patch sketch:** rewrite as a single aggregate query:
```sql
SELECT a.id, a.name, COUNT(p.id), SUM(p.amount), SUM(p.platform_fee), SUM(p.instructor_fee)
FROM "Academy" a
LEFT JOIN "Course" c ON c.academy_id = a.id
LEFT JOIN "Payment" p ON p.course_id = c.id AND p.status = 'PAID'
WHERE a.id IN (...)
GROUP BY a.id
```
Use `prisma.$queryRaw` or a denormalized rollup table refreshed on payment write.

---

### FIN-8 — Settlement totals trust user-supplied `payment.notes` JSON
**Severity:** HIGH
**File:** [financial.service.ts:161-256](Backend/src/financial/financial.service.ts#L161-L256), [financial.service.ts:770-795](Backend/src/financial/financial.service.ts#L770-L795)

`parsePaymentSettlementNotes` and `parsePaymentFormulaFactors` read `vat_amount`, `platform_total_fee`, `school_net_revenue`, `teacher_payout` from `payment.notes` as JSON. `payment.notes` is a free-text column — `UpdatePaymentDto` accepts arbitrary `notes` from MANAGER ([payments.controller.ts:239](Backend/src/payments/payments.controller.ts#L239)). A manager can rewrite the JSON to e.g. `{"settlement_snapshot":{"payout":{"school_net_revenue": 99999999, "teacher_payout": 0}}}` and the settlement statement will use those figures verbatim ([L774-L780](Backend/src/financial/financial.service.ts#L774-L780)) — note that line 774 uses `settlement.schoolNetRevenue` *if truthy* in preference to recomputing.

**Attack:** manager bumps own academy's `school_net_revenue` snapshot via `PATCH /payments/:id { notes: "{...}" }`. Manager (or admin) calls `settleAcademy`. Platform pays out the inflated amount.

**Patch sketch:**
1. Move settlement snapshot into a dedicated `PaymentSettlement` model with column-typed numeric fields. Make it write-once (no update API).
2. `payment.notes` should be plain text, not JSON-parsed by financial code. Or, if JSON, validate the schema and **never** trust it as the source of truth for amounts — recompute server-side every time.

---

### FIN-9 — `executeFormula` produces unbounded integers / silently rounds to favor whoever sets the formula
**Severity:** MEDIUM
**File:** [financial.service.ts:2329-2433](Backend/src/financial/financial.service.ts#L2329-L2433)

Several math issues in the formula interpreter:

1. **No overflow protection.** `MULTIPLY` of two large IRR numbers (e.g. 100B Toman × 100B) exceeds `Number.MAX_SAFE_INTEGER` (2^53). Silent precision loss. ([L2369](Backend/src/financial/financial.service.ts#L2369))
2. **`Math.round(result)` at the end** ([L2404](Backend/src/financial/financial.service.ts#L2404)) and inside `FIXED` ([L2351](Backend/src/financial/financial.service.ts#L2351)) but **not after intermediate `PERCENTAGE`/`DIVIDE` steps**. Compounded fractional drift across multi-step formulas.
3. **`step.percentage` is unvalidated.** DTO has no `@Min(0) @Max(100)` ([create-financial-formula.dto.ts:39-41](Backend/src/financial/dto/create-financial-formula.dto.ts#L39-L41)). An admin can set `percentage: 1000000` and `executeFormula` returns 10000× the base value. Combined with `apply_immediately: true` ([create-formula-application.dto.ts:51](Backend/src/financial/dto/create-formula-application.dto.ts#L51)), one PUT mutates every applicable financial record.
4. **`getStepValue` falls back to `Number(step.value) || 0`** ([L2429](Backend/src/financial/financial.service.ts#L2429)) — `0` is silently returned for non-numeric strings; teaching the formula engine that bad input means "free money for nobody and an opaque audit trail".
5. **`PERCENTAGE` with `step.variable` ignores prior `result`** ([L2382-L2390](Backend/src/financial/financial.service.ts#L2382-L2390)) — `result` is *replaced*, not multiplied. A formula `[ADD PROFIT, ADD 50000, PERCENTAGE 10 of REVENUE]` discards the first two steps. Likely intentional but undocumented and hostile to non-programmer "formula builders" the helper file claims to serve.

**Patch sketch:** Use a fixed-point library (`bignumber.js` or store amounts in cents-as-BigInt). Validate `percentage` between 0 and 100 in the DTO. Add explicit step-result rounding policy with a documented rounding direction (always round-half-to-even). Throw on non-numeric inputs instead of coercing to 0.

---

### FIN-10 — `applyFormulaApplication` is non-transactional and not idempotent
**Severity:** HIGH
**File:** [financial.service.ts:2537-2644](Backend/src/financial/financial.service.ts#L2537-L2644), [financial.service.ts:2715-2799](Backend/src/financial/financial.service.ts#L2715-L2799)

`applyFormulaApplication` does:
1. Read application + formula.
2. Compute adjustment.
3. **Loop** ([L2730-L2756](Backend/src/financial/financial.service.ts#L2730-L2756) / [L2772-L2798](Backend/src/financial/financial.service.ts#L2772-L2798)) updating each `SchoolFinancialRecord` / `PlatformFinancialRecord` row individually with `prisma.update`.
4. Mark the application `is_applied = true`.

No `prisma.$transaction`. If the loop fails mid-way, half the records have the adjustment, half don't, and `is_applied` is still false — so a retry double-applies to the half that succeeded.

The "is_applied" check at [L2552](Backend/src/financial/financial.service.ts#L2552) is the only idempotency guard. Two concurrent `applyFormulaApplication(id)` calls both pass the check, both run the loop, both double-apply. There is no row-level lock.

**Patch sketch:**
```ts
await this.prisma.$transaction(async (tx) => {
  // 1. Acquire row lock on the application — use updateMany with is_applied=false → is_applied=true atomically as "claim".
  const claimed = await tx.formulaApplication.updateMany({
    where: { id: applicationId, is_applied: false },
    data: { is_applied: true, applied_at: new Date(), applied_by: currentProfileId },
  });
  if (claimed.count === 0) throw new BadRequestException('Already applied or not found');
  // 2. Compute adjustment.
  // 3. Apply adjustments inside this same tx.
});
```
The `updateMany` with the `is_applied: false` predicate is the claim primitive that serializes concurrent calls.

---

### FIN-11/12/13/14 — Smaller correctness items (consolidated)
**Severity:** MEDIUM
- **FIN-11** — `UpdateStoreFinancialRecordDto.academy_id` is mutable ([update-financial-record.dto.ts:7-10](Backend/src/financial/dto/update-financial-record.dto.ts#L7-L10), [financial.service.ts:1793-1801](Backend/src/financial/financial.service.ts#L1793-L1801)). Admin can retroactively move records between academies with no audit log. *Patch:* drop `academy_id` from the update DTO; force delete+create.
- **FIN-12** — `applyAdjustmentToStore` ([L2730-L2756](Backend/src/financial/financial.service.ts#L2730-L2756)) routes by `formula.type`. An admin formula named "Teacher bonus" with `type: REVENUE` will inflate `revenue` rather than `formula_adjustment`, breaking downstream `school_net_revenue`. *Patch:* require an explicit `target_column` field in `FinancialFormula`.
- **FIN-13** — `getStoreFinancialOverview` ([L1722-L1724](Backend/src/financial/financial.service.ts#L1722-L1724)) computes `revenue - cost + adjustments`, but COST-type adjustments are *already baked into* `record.cost` by `applyAdjustmentToStore`. Result is double-counted. *Patch:* use `record.final_profit` directly.
- **FIN-14** — `getMonetizationSummary` ([L269-L672](Backend/src/financial/financial.service.ts#L269-L672)) relies only on `@Roles(ROLES.TEACHER)` — no service-level `checkTeacherManagerAdminAccess()` defense-in-depth. *Patch:* call it as the first line of the method.

---

### FIN-15 — `settled_total_amount` and `settlement_log` stored as text in generic KV table → race + integrity
**Severity:** HIGH
**Files:** [financial.service.ts:913-916, 918-951, 1112-1129](Backend/src/financial/financial.service.ts#L913-L951)

`getAcademySettledTotal` reads a string from `AcademySetting.value` and `Number()`-coerces it. `appendAcademySettlementLog` reads, parses, mutates, and writes a JSON-string log. Both are full read-modify-write cycles with no row lock. Two concurrent writes lose updates silently (last writer wins → one settlement is erased from the log even though the money flowed). FIN-3's transactional fix solves the settled-total race; the log race is separate and equally bad — bank transfer audit trail can be lost.

**Patch sketch:** as in FIN-3, move to a real `AcademySettlement` table. Log entries are rows, not JSON blobs.

---

### FIN-16 — CSV export endpoint inherits all settlement-statement bugs
**Severity:** MEDIUM (inherits FIN-5/6/8)
**File:** [financial.controller.ts:191-212](Backend/src/financial/financial.controller.ts#L191-L212), [financial.service.ts:831-868](Backend/src/financial/financial.service.ts#L831-L868)

`getIranSettlementCsv` calls `getIranSettlementStatement` and serializes the lines. Gated `@Roles(ROLES.TEACHER)` — so teacher access, FIN-5 academy spoofing, FIN-6 over-disclosure, and FIN-8 notes-trust all apply to the CSV path as well. Exports are a common review-bypass vector — auditors check controllers but miss that an export is a re-skinned view.

**CSV-specific note:** `toCsvValue` ([L155-L159](Backend/src/financial/financial.service.ts#L155-L159)) escapes double quotes but does not prevent CSV injection via formulas (`=cmd|...`, `+CALL(...)`, leading `@`/`-`). The `course` field flows untrusted text directly into the CSV body. Opening the file in Excel can execute attacker-controlled formulas.

**Patch sketch:**
```ts
private toCsvValue(value: string | number | null | undefined): string {
  if (value === null || value === undefined) return '';
  let str = String(value).replace(/"/g, '""');
  if (/^[=+\-@\t\r]/.test(str)) str = `'${str}`;  // prefix with apostrophe to neutralize
  return `"${str}"`;
}
```

---

### FIN-17 — `currency` field is free-text and not validated against ISO 4217
**Severity:** LOW
**Files:** [create-store-financial-record.dto.ts:32-35](Backend/src/financial/dto/create-store-financial-record.dto.ts#L32-L35), DB schema

Records can mix `IRR`, `USD`, `irr`, `Toman`, or `<script>` strings. Summation across mixed currencies returns nonsense numbers. Frontend displays the first row's currency as the totals' currency ([L1543](Backend/src/financial/financial.service.ts#L1543)) — misleading.

**Patch sketch:** `@IsIn(['IRR', 'USD', 'EUR'])` and reject summations across mixed currencies (group-by instead).

---

### FIN-18 — `applied_by` not set when `apply_immediately` is true and the formula application throws
**Severity:** LOW
**File:** [financial.service.ts:2495-2497](Backend/src/financial/financial.service.ts#L2495-L2497)

`createFormulaApplication` creates the row, then if `apply_immediately` is true, calls `applyFormulaApplication(id)`. If apply throws (formula misconfigured, division by zero, etc.), the row stays with `is_applied: false`, no `applied_by`. A later admin can retry and the new `applied_by` is recorded — losing the original initiator. Not security-critical but undermines audit logs.

---

### FIN-19 — `deleteFormulaApplication` allows deleting unapplied applications that were partially applied
**Severity:** LOW (depends on FIN-10 fix)
**File:** [financial.service.ts:2801-2819](Backend/src/financial/financial.service.ts#L2801-L2819)

If FIN-10's mid-loop failure leaves `is_applied: false` and adjustments on half the records, an admin can `DELETE /formula-applications/:id` and erase the application from the audit trail while the partial adjustments persist on the records.

**Patch sketch:** fold into FIN-10's transactional claim. With proper transactionality, this finding is closed.

---

## Recommended Remediation Order

| Order | Item | Effort | Rationale |
|---|---|---|---|
| 1 | **FIN-1** — admin-only `POST /payments`; drop client-controlled `status`/`amount` | 0.5 day | Stops the most direct payout-faking primitive |
| 2 | **FIN-3 + FIN-15** — `AcademySettlement` table + `$transaction` settle flow + unique `bank_transaction_code` | 2 days | Prevents double-pay races and lost audit trails; foundation for FIN-19 |
| 3 | **FIN-5** — fix `getCurrentAcademyId` to look up Profile from DB; pair with CRIT-1/2/3 remediation | 0.5 day | Closes academy spoofing in every financial endpoint |
| 4 | **FIN-10** — transactional + atomic-claim `applyFormulaApplication` | 1 day | Prevents double-application; closes FIN-19 |
| 5 | **FIN-4** — enforce `financial_lock_until` in settle / update / apply paths | 0.5 day | Lock is currently cosmetic |
| 6 | **FIN-8** — typed `PaymentSettlement` table; stop parsing `payment.notes` JSON | 1-2 days | Removes manager-rewritable settlement snapshots |
| 7 | **FIN-6** — `@RolesOnly`; teacher branch returns only teacher-scoped fields | 0.5 day | Cuts over-disclosure of platform commission to teachers |
| 8 | **FIN-2** — drop instance-field rate caching; use locals | 0.25 day | Forward-compat with NestJS scope changes |
| 9 | **FIN-9** — formula DTO validation + bignumber + explicit rounding | 1 day | Prevents 10000% percentage and integer overflow |
| 10 | **FIN-7** — denormalized rollup or single-query settlement table | 1-2 days | DoS hardening |
| 11 | FIN-11/12/13/14/16/17/18 | 1 day total | Smaller correctness/hardening items |

---

## Test Scenarios

One assertion per finding; a green suite is a stronger guarantee than another round of review.

```ts
// FIN-1 — teacher cannot inject paid payment
it('teacher cannot POST /payments with status=PAID', async () => {
  const { teacher, course } = await seedTeacherWithCourse();
  await request(app).post('/payments').set('Cookie', `jwt=${teacher.token}`)
    .send({ course_id: course.id, profile_id: teacher.profileId, amount: 100_000_000, payment_method: 'CASH', status: 'PAID' })
    .expect(403);
});

// FIN-3 — two concurrent settleAcademy calls do not double-pay
it('concurrent settleAcademy serializes', async () => {
  const { manager, academy } = await seedPayable(1_000_000);
  const results = await Promise.allSettled([
    request(app).post(`/financial/academies/${academy.id}/settle`).set(...).send({ bank_transaction_code: 'TX-1' }),
    request(app).post(`/financial/academies/${academy.id}/settle`).set(...).send({ bank_transaction_code: 'TX-2' }),
  ]);
  expect(results.filter((r) => r.status === 'fulfilled' && r.value.status === 201)).toHaveLength(1);
});

// FIN-3 — idempotent retry on same bank_transaction_code
it('same bank_transaction_code is a no-op replay', async () => { /* ... */ });

// FIN-5 — manager cannot spoof another academy via X-Academy-ID header
it('header spoofing has no effect on /financial/settlement', async () => { /* ... */ });

// FIN-4 — locked period rejects settleAcademy and updateStoreFinancialRecord

// FIN-9 — formula DTO rejects percentage > 100 and NaN

// FIN-10 — concurrent applyFormulaApplication does not double-apply

// FIN-16 — CSV export apostrophe-prefixes course titles starting with =/+/-/@
```

---

## Out of Scope / Deferred

- Webhook signature verification on `/payments/verify/payping` (payments slice, not financial slice).
- Discount-code value drift between cart and Payment (touched in MULTI-TENANT HIGH-15).
- `Order.academy_id` missing column (MULTI-TENANT CRIT-13) makes academy-of-order reporting unreliable — financial reports work around it by joining through `OrderItem.Course.academy_id`, but cross-academy carts (CRIT-13) will produce a single payment that contributes to two academies' totals. Will be resolved when CRIT-13 is fixed.
- Performance / index audit for the heavy `payment.findMany` queries in monetization and settlement code paths.
