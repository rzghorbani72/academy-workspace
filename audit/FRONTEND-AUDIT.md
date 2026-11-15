# AdminPanel Frontend Audit

**Scope:** `/AdminPanel/components/guards`, `/AdminPanel/components/access-control`, `/AdminPanel/lib/api-proxy.ts`, `/AdminPanel/lib/auth.ts`
**Date:** 2026-05-19
**Severity scale:** CRITICAL → HIGH → MEDIUM → LOW
**Companion docs:** [MULTI-TENANT-DATA-LEAKS.md](./MULTI-TENANT-DATA-LEAKS.md), [AUTH-RBAC-REDESIGN.md](./AUTH-RBAC-REDESIGN.md), [PATCHES.md](./PATCHES.md)

---

## TL;DR

**The frontend guards are UI affordances, not security boundaries.** Every finding below is a UX or race-condition issue; none are exploitable in isolation because the backend is the authoritative line and all backend leaks are addressed in the prior reports. After the **backend CRIT-1/2/3 patches landed in this sprint**, one frontend behavior **breaks**: the admin panel relies on the `X-Academy-ID` header to switch tenant context (`api-proxy.ts:40-43`), but the backend now ignores this header for non-admin users. Admins still see broken academy-switching UX in production; a real fix needs a `POST /auth/switch-academy` endpoint that re-issues the JWT with the chosen `academyId`.

| Severity | Count |
|---|---|
| HIGH (breaks after backend patches) | 1 |
| MEDIUM | 4 |
| LOW | 2 |

---

## SECTION 1 — Behaviour broken by today's backend patches

### FE-1 — `X-Academy-ID` proxy header no longer effective for tenant switching
**Severity:** HIGH (compat / UX)
**File:** [api-proxy.ts:40-43](AdminPanel/lib/api-proxy.ts#L40-L43)

The proxy forwards `X-Academy-ID` from the browser to the backend on every request. The backend's `StoreHeaderMiddleware` previously honored this and set `req.academyId`, allowing admins/managers in the AdminPanel to "switch academy" from a dropdown and have subsequent API calls be scoped to that academy.

**After the CRIT-1 backend patch in this sprint**, that middleware no longer writes `req.academyId`. For non-admin users, this is intentional (it was the cross-tenant breach). For ADMIN users (JWT `academyId === 0`), `JwtAuthGuard` skips overwriting `req.academyId`, leaving it whatever `DomainResolverMiddleware` resolved from the `Host` header — which on the AdminPanel's single-host deployment is `null`.

**Net effect:** admins on the AdminPanel can no longer scope queries to a specific academy via the dropdown. They will see platform-wide data or get 403/400 depending on the endpoint.

**Patch path (recommended):**
1. Add `POST /auth/switch-academy { academy_id }` on the backend that validates the caller is an active admin and re-issues a JWT with `academyId = <chosen>` and `isAdminProfile = true`.
2. Update `lib/auth.ts` and the academy dropdown UI to call this endpoint on selection, refresh the JWT cookie, then reload.
3. Drop the `X-Academy-ID` header forwarding in `api-proxy.ts` once the new flow ships.

Until then, the AdminPanel academy-switching dropdown is non-functional. Users see a stale "current academy" pill but every API call returns platform-wide or scope-restricted results.

---

## SECTION 2 — UX / Race issues

### FE-2 — `AccessControlGuard` grants access when `userState` hasn't loaded yet
**Severity:** MEDIUM (UX, mitigated by backend authoritativeness)
**File:** [AccessControlGuard.tsx:107-120](AdminPanel/components/access-control/AccessControlGuard.tsx#L107-L120)

```tsx
const hasBackendAccess =
  !userState &&
  resourceAccess &&
  (resourceAccess.canModify ||
   resourceAccess.canView ||
   resourceAccess.canDelete ||
   isOwner ||
   roleAllowsCourseManagement);
if (hasBackendAccess) {
  setHasAccess(true);
  setAccessError(null);
  return;
}
```

Before `userState` loads, the guard short-circuits to "granted" if the **resource itself** carries an `access_control` block. The intent (trust backend stamps) is right; the implementation lets a stale or wrong access_control block leak resource content for the first paint. The backend authoritatively rejects subsequent mutations, so this is UX-only.

**Patch sketch:** Don't render children until `userState` is loaded. The current behaviour favors snappy first paint at the cost of correctness.

---

### FE-3 — `AccessControlGuard` falls back to `is_manager || is_admin` from JWT state
**Severity:** MEDIUM
**File:** [AccessControlGuard.tsx:97-105](AdminPanel/components/access-control/AccessControlGuard.tsx#L97-L105)

`roleAllowsCourseManagement` falls back to `userState?.is_manager || userState?.is_admin` from the JWT-derived state. The JWT can be stale (per backend HIGH-25 — 5h access tokens with no revocation). A demoted user keeps their UI affordances for up to 5h.

This will be resolved once the backend `tokens_invalidated_after` revocation lands (HIGH-25 patch deferred until schema migration). Until then: in the UI, treat `userState.role` as advisory; never base destructive action affordances on it without a server confirmation.

---

### FE-4 — `StoreGuard` only checks "user has any academy"; doesn't verify the currently-selected one is still active
**Severity:** LOW
**File:** [StoreGuard.tsx:24](AdminPanel/components/guards/StoreGuard.tsx#L24)

`if (academies.length === 0)` is the only emptiness check. If the user previously selected academy 7 and it has since been deactivated, the dropdown still shows it and operations route to it (backend will 403). Track selected-academy validity against the live `academies` list.

---

### FE-5 — `useAccessControl.checkResourceAccess` is keyed on per-resource `access_control` stamps; new endpoints that don't stamp grants `null` → guard fails open in some branches
**Severity:** MEDIUM
**File:** [AccessControlGuard.tsx:73-84, 144-165](AdminPanel/components/access-control/AccessControlGuard.tsx#L73-L84)

When a resource has neither `access_control` nor a backend lookup, `resourceAccess` is `null`. The default branch at line 159 (`else if (!canManageCourses())`) is the fall-through, which uses `canManageCourses()`. That function reads from `userState.permissions` — a list also derived from the JWT (so subject to staleness).

The risk: any **new** backend endpoint that returns resources without populating `access_control` will be guarded entirely by the stale JWT permission list on the frontend. Add a "no access_control → require explicit `requiredPermission`/`requiredRole` prop" lint rule, or have a server-rendered guard.

---

### FE-6 — `useEffect` dependency array omits `accessError` writes; stale message can flash
**Severity:** LOW
**File:** [AccessControlGuard.tsx:235-251](AdminPanel/components/access-control/AccessControlGuard.tsx#L235-L251)

The effect writes `accessError` via `setAccessError` and then reads it from `accessError` outside the effect. The `setX` is the wrong ordering — calling `setAccessError(x)` doesn't make `x` visible in the same render. Cosmetic only.

---

## SECTION 3 — Security model for the frontend

A few principles to wire into future work, since the current code occasionally treats the frontend as a security boundary:

1. **Never make security decisions on JWT-derived state alone.** A 5h access token outlives role changes. Every destructive action must be backend-validated (which they are, after this sprint's patches).
2. **Never use the frontend as the gate.** Frontend guards are UI affordances. A user with DevTools can flip `hasAccess` to `true` in 5 seconds. The backend `@Roles` decorator + service-level checks are the only enforcement that matters.
3. **Don't trust resource `access_control` stamps that arrive from generic backend endpoints.** Those stamps are produced by `AccessControlService.addAccessControlToResponse`, which itself reads `this.request.academyId` (was poisoned; now token-authoritative). After this sprint they're correct, but a future regression could break them silently.
4. **Treat the dropdown-driven "current academy" as a *user preference*, not a security context.** The backend ignores anything not in the JWT. The dropdown's job is to drive `Host` selection (per-academy subdomains) or trigger a JWT-re-issue endpoint, not to send a tainted header.

---

## SECTION 4 — Recommended next steps

| # | Item | Effort | Priority |
|---|---|---|---|
| 1 | Build `POST /auth/switch-academy` (backend) + wire `lib/auth.ts` to call it from the academy dropdown | 1 day | HIGH — restores admin-panel UX broken by today's CRIT-1 patch |
| 2 | Block child render in `AccessControlGuard` until `userState` is loaded | 30 min | MEDIUM |
| 3 | Add "selected academy still valid" check to `StoreGuard` and selected-academy `useEffect` | 1 hour | MEDIUM |
| 4 | Lint rule: any component using `AccessControlGuard` without `requiredPermission` or `requiredRole` must also provide a `resource` with `access_control` | 2 hours | MEDIUM |
| 5 | Add `forbidNonWhitelisted: true` to backend ValidationPipe (covers FE→BE in depth — see USR-19) | 15 min | LOW |

---

## Appendix — Files reviewed

- [components/guards/StoreGuard.tsx](AdminPanel/components/guards/StoreGuard.tsx) (69 lines)
- [components/access-control/AccessControlGuard.tsx](AdminPanel/components/access-control/AccessControlGuard.tsx) (341 lines)
- [lib/api-proxy.ts](AdminPanel/lib/api-proxy.ts) (X-Academy-ID forwarding)
- [lib/auth.ts](AdminPanel/lib/auth.ts) (academy_id usage in auth flow)
- [hooks/useAccessControl.ts](AdminPanel/hooks/useAccessControl.ts) (referenced; not deep-dived — JWT-driven role state)

Deferred:
- Per-component XSS audit of user-rendered HTML in articles/qna preview components.
- CSP / SRI policy review.
- Cookie / CSRF handling end-to-end (the CSRF token is generated server-side already; frontend handling at `/lib/api-proxy.ts` reads `X-CSRF-Token` correctly).
