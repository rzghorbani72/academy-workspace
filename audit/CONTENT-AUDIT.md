# Content Services Multi-Tenant Audit — Backend (NestJS)

**Scope:** `seasons`, `products`, `categories`, `articles`, `qna`, `videos`, `Audio`, `Files`, `images`, plus `theme` + `ui-template` spot-check
**Date:** 2026-05-19
**Format:** flag + brief patch sketch; same severity scale as prior slices (CRIT → HIGH → MED → LOW)
**Companion docs:** [MULTI-TENANT-DATA-LEAKS.md](./MULTI-TENANT-DATA-LEAKS.md), [AUTH-RBAC-REDESIGN.md](./AUTH-RBAC-REDESIGN.md)

---

## TL;DR

The pattern repeats. Every content service in scope reads `this.request.academyId` (poisoned by CRIT-1/2/3) and most then either (a) trust DTO foreign keys without verifying same-academy ownership (same class as CRIT-12), or (b) do raw `prisma.<model>.update({ where: { id } })` with no academy filter (same class as CRIT-11). The "public" endpoints on `articles`, `seasons`, `videos`, `audios`, `files`, `products`, `qna`, `images` are the worst of both worlds — `@Public()` skips auth, leaving `req.academyId` driven by subdomain/header alone, and most do not scope the lookup to that academy at all.

The **media services** (Videos, Audio, Files, Images) add a fourth class of bug: every public `stream`/`download`/`fetch-by-id` endpoint resolves the file by integer id with **no academy check** and serves the bytes. Any unauthenticated user who guesses or scrapes a numeric id pulls down the raw S3 object. The `is_public` flag is checked only on `findAll`/`findOne` — never on the streaming endpoints.

Categories are platform-wide-or-academy-scoped (`academy_id Int?`) and the service intentionally returns both via `OR: [{ academy_id: null }, { academy_id: <caller's> }]`. The `create` path lets a MANAGER create a platform-scoped category (`academy_id: null`) when they call without a tenant context, which then becomes visible to every other tenant — see CNT-4 below.

**Cumulative count of bugs in this slice: 4 CRITICAL, 9 HIGH, 5 MEDIUM.** Most resolve transitively once CRIT-1/2/3 are fixed in the foundation slice, but several are independently exploitable today.

---

## SECTION 1 — Seasons

### CNT-1 — Seasons `create()` does not verify `course_id` belongs to caller's academy
**Severity:** CRITICAL (same class as CRIT-12 lessons)
**File:** [seasons.service.ts:19-36](Backend/src/seasons/seasons.service.ts#L19-L36)

`create()` reads `course_id` from the DTO and connects to that course directly with no `Course.academy_id === request.academyId` check. A teacher in Academy A passes a `course_id` from Academy B → season lands inside Academy B's course tree. Combined with CRIT-11 (lessons mutators have no academy check), the season is then a usable handle to plant lessons in any academy.

The role gate `@Roles(ROLES.TEACHER)` at [seasons.controller.ts:29-33](Backend/src/seasons/seasons.controller.ts#L29-L33) does nothing tenant-wise.

**Patch sketch:**
```ts
const course = await this.prisma.course.findFirst({
  where: { id: course_id, academy_id: this.request.academyId, deleted_at: null },
  select: { id: true },
});
if (!course) throw new NotFoundException('Course not found');
```

---

### CNT-2 — Seasons `findAll`/`findOne` public + academy filter via `request.academyId`
**Severity:** HIGH (transitively CRIT once CRIT-1/2/3 fixed becomes MED)
**File:** [seasons.service.ts:38-129](Backend/src/seasons/seasons.service.ts#L38-L129), [seasons.controller.ts:35-45](Backend/src/seasons/seasons.controller.ts#L35-L45)

Both endpoints are `@Public()` and filter `Course: { academy_id }` from poisoned `request.academyId`. They also return **unpublished seasons** (no `is_published: true` filter) and the included `Lesson` array has no published-state filter either. A scraper sets `X-Academy-ID: 2`, hits `GET /seasons`, and enumerates every season + lesson id in Academy 2, including drafts.

**Patch sketch:** Add `is_published: true` to the season `where`; for `Lesson` include, scope to `is_published: true` too. Fix `req.academyId` source per CRIT-1.

---

### CNT-3 — Seasons `update`/`remove` would fail closed but rely on Prisma `where` injection
**Severity:** LOW (mostly correct, fragile)
**File:** [seasons.service.ts:131-209](Backend/src/seasons/seasons.service.ts#L131-L209)

`update({ where: { id, Course: { academy_id } } })` and `delete({ where: { id, Course: { academy_id } } })` use the relation filter inside `where`. Prisma supports this with `findFirst` and `updateMany`/`deleteMany` but **`update()` and `delete()` require a unique selector** — depending on the Prisma version this may error at runtime or silently drop the relational predicate. Re-test on the deployed Prisma version. Recommended pattern: load with `findFirst`, then `update({ where: { id } })`.

Also: `remove()` at [seasons.service.ts:194](Backend/src/seasons/seasons.service.ts#L194) does `if (!isEmpty(season.Lesson))` without first checking `if (!season)` — if the relation filter fails to match, `season` is null and the next line throws `TypeError: Cannot read properties of null`, leaking the existence-difference as a 500 vs 400. Add an explicit `if (!season) throw NotFoundException`.

---

## SECTION 2 — Categories

### CNT-4 — Anyone can pollute the **platform-wide** category list
**Severity:** HIGH (CVSS ~7.0 — cross-tenant data integrity + UX)
**File:** [categories.service.ts:18-112](Backend/src/categories/categories.service.ts#L18-L112), [categories.controller.ts:25-30](Backend/src/categories/categories.controller.ts#L25-L30)

`getAcademyId()` returns `null` when no header/request/user-context value is present. `create()` then writes `academy_id: null` — schema-allowed (`academy_id Int?` at [schema.prisma:146](Backend/prisma/schema.prisma#L146)) — which makes the category **platform-wide** (visible to every academy via the `OR: [{ academy_id: null }, ...]` filter at line 43-44).

So a MANAGER who calls `POST /categories` without any subdomain/header/token context — easy to engineer if the middleware doesn't set `req.academyId` (e.g. unrecognized Host header) — silently pollutes every academy's category dropdown.

Worse, MANAGER role is below ADMIN by spec, but per HIGH-8 `@Roles(MANAGER)` admits ADMIN and lower — but MANAGER itself is the *lowest* level allowed here, so any manager from any academy can call this.

**Patch sketch:**
```ts
async create(dto: CreateCategoryDto) {
  const academy_id = this.getAcademyId();
  if (academy_id == null && !this.request['isAdminProfile']) {
    throw new ForbiddenException('Only platform admins can create platform-wide categories');
  }
  // ...
}
```
Also reject CategoryType !== COURSE for non-admin if you want stronger tenant separation.

---

### CNT-5 — Categories `update`/`remove` use `prisma.category.update/delete({ where: { id } })` after a `findFirst` check, but the `findFirst` check uses **the caller's** scope, not the target row's scope
**Severity:** HIGH (CVSS ~7.5)
**File:** [categories.service.ts:215-326](Backend/src/categories/categories.service.ts#L215-L326)

`update()` loads `findFirst({ where: { id, OR: [{ academy_id: null }, { academy_id: callerAcademyId }] } })`. This means:
- A MANAGER of Academy A can fetch *any* row with `academy_id: null` (platform-wide), then update/delete it (line 282: `prisma.category.update({ where: { id } })` with no academy clause).
- Any manager can edit/delete the platform-wide category list. Combined with CNT-4, a malicious manager populates the platform with junk categories and then no other tenant can clean them up.

**Patch sketch:** Restrict mutation to rows owned by the caller's academy (no `OR null`), or require `isAdminProfile === true` for `academy_id: null` rows.

---

### CNT-6 — `findAll` exposes all platform-wide categories with no opt-out
**Severity:** LOW (UX/leak)
**File:** [categories.service.ts:114-164](Backend/src/categories/categories.service.ts#L114-L164)

Per spec this is "intentional" — but the included `Course` array under each Category does **not** filter by `academy_id`. So if a platform-wide category has Course rows in Academies A/B/C, the response leaks Course id+title from every other academy back to the caller. The `select` for Course doesn't disclose `academy_id`, so the caller may not realize the courses aren't theirs — they look like their own.

**Patch sketch:** Either scope `include.Course` to `{ academy_id: callerAcademyId }`, or drop the relation from the public list endpoint.

---

## SECTION 3 — Products

### CNT-7 — Products `create()` does not verify `category_id`, `cover_id`, `course_ids` belong to caller's academy
**Severity:** HIGH (data integrity + cross-tenant write)
**File:** [products.service.ts:25-152](Backend/src/products/products.service.ts#L25-L152) (lines 86-103)

DTO foreign keys `category_id`, `cover_id` (Image id), and each `course_ids[i]` are passed straight to Prisma `connect: { id }`. No verification that the Image, Course, or Category belongs to `request.academyId`. Effects:
- Connecting a foreign Course as a `ProductCourse` row exposes Academy B's course in Academy A's product listing.
- Connecting a foreign Image as cover means Academy A's product page renders Academy B's image (Image id is integer; URL is `/api/images/fetch-image-by-id/<id>` and per CNT-21 below, that endpoint serves any image to anyone).

**Patch sketch:** Before `prisma.product.create`, do:
```ts
if (category_id) await this.assertSameAcademy('category', category_id);
if (cover_id) await this.assertSameAcademy('image', cover_id);
if (course_ids?.length) await this.assertAllSameAcademy('course', course_ids);
```

---

### CNT-8 — Products `filter()` driven by poisoned `request.academyId`
**Severity:** CRITICAL (inherits CRIT-1/2/3)
**File:** [products.service.ts:154-310](Backend/src/products/products.service.ts#L154-L310) (line 155, 172)

`where: { academy_id, deleted_at: null }` with `academy_id` from `request.academyId`. Public endpoint at [products.controller.ts:44-48](Backend/src/products/products.controller.ts#L44-L48). Trivially exploitable via `X-Academy-ID` header — see foundation slice.

---

### CNT-9 — Products `update()` after `findFirst` check uses `prisma.product.update({ where: { id } })`
**Severity:** MEDIUM (mitigated by the prior `findFirst` but still fragile)
**File:** [products.service.ts:563-746](Backend/src/products/products.service.ts#L563-L746) (line 708)

The pattern is "load with academy filter, then update by id". This is correct *only* if `existingProduct.academy_id === request.academyId` at load time — which it is, after the filter. But `delete_at` on update is unchecked; a soft-deleted product can be revived by setting `is_published: true` (no soft-delete guard in update payload). And `category_id` / `cover_id` updates have the same DTO-FK problem as CNT-7.

**Patch sketch:** Add `deleted_at: null` to where; reject mutation of soft-deleted; validate FK ownership on update too.

---

### CNT-10 — `findPublicOne` returns any published product across academies
**Severity:** HIGH (cross-tenant content leak via SEO)
**File:** [products.service.ts:438-561](Backend/src/products/products.service.ts#L438-L561), [products.controller.ts:50-54](Backend/src/products/products.controller.ts#L50-L54)

`findFirst({ where: { id, is_published: true, deleted_at: null } })` — **no academy filter**. Academy A's storefront calling `GET /products/public/42` returns Academy B's product if id 42 is theirs. Same shape as HIGH-18 for courses.

**Patch sketch:** Add `academy_id: this.request.academyId` to the where. If the route is to be cross-academy by design, move it under `/admin/products/public/:id` and require ADMIN.

---

## SECTION 4 — Articles

### CNT-11 — Articles service: 8 endpoints all reading poisoned `request.academyId`
**Severity:** CRITICAL (inherits CRIT-1/2/3)
**File:** [articles.service.ts:18-414](Backend/src/articles/articles.service.ts) — every method

Every single method (`create`, `findDrafts`, `findAll`, `findOne`, `update`, `remove`, `publish`, `unpublish`) reads `const academy_id = this.request.academyId;` at the top. Once CRIT-1 is fixed in middleware, these become trustworthy. Until then, **eight endpoints** are spoofable.

**Tally for the audit brief Q7:** 8 endpoints in `articles.service.ts` need re-validation post-CRIT-1 fix.

---

### CNT-12 — Articles `create()` does not verify `category_id` / `featured_image_id` belong to caller's academy
**Severity:** HIGH
**File:** [articles.service.ts:18-75](Backend/src/articles/articles.service.ts#L18-L75) (lines 48-57)

Same class as CNT-7. DTO category_id + featured_image_id are connected without verification. Article can cross-reference Academy B's category/image.

---

### CNT-13 — Articles `update`, `remove`, `publish`, `unpublish` are author-scoped, not academy-scoped — but `findFirst` then `update({ where: { id } })`
**Severity:** MEDIUM (correct shape, fragile)
**Files:** [articles.service.ts:240-413](Backend/src/articles/articles.service.ts#L240-L413)

The pattern: `findFirst({ where: { id, academy_id, Profile: { id: profileId } } })`, then `prisma.article.update({ where: { id } })`. Once academy_id is trustworthy (CRIT-1 fix), the load-then-update is safe. **However**, a co-teacher in the same academy can't edit their colleague's article (which may be fine), but an ADMIN can't either via this path — the AdminProfile route has no override. If an ADMIN needs to moderate, they have no service method that bypasses author-ownership. Audit downstream admin tooling.

Also: `update()` accepts `is_published` in the DTO and silently transitions a draft → published without re-validating author entitlement. Combined with article being a teacher-creatable resource, this means anyone with the TEACHER role in your academy can publish anything they own at any time, including content that violates ToS — there is no moderation queue. Out of scope for this audit but worth noting.

---

### CNT-14 — `findOne` increments `view_count` with `prisma.article.update({ where: { id } })` — no academy filter
**Severity:** MEDIUM (write-without-check, but mitigated by upstream findFirst)
**File:** [articles.service.ts:220-223](Backend/src/articles/articles.service.ts#L220-L223)

`findFirst` returns null if the article doesn't match `academy_id` — but only because `findOne` short-circuits with "Article not found". If the early-return is skipped (e.g. via a code-path refactor), `prisma.article.update({ where: { id } })` would write to any article. Defense-in-depth: add `academy_id` to the update predicate too, or switch to `updateMany`.

Also: `findOne` is `@Public()`. View-count manipulation is a trivial DoS — script `GET /articles/1` in a loop to inflate the counter. Add rate-limiting on counter increments (e.g. `updated_at < now - 1h` guard).

---

## SECTION 5 — QnA

### CNT-15 — `getCourseQnAs` is `@Public()` and returns Q&A on ANY course belonging to caller's (spoofable) academy
**Severity:** HIGH (inherits CRIT-1/2/3)
**File:** [qna.service.ts:22-77](Backend/src/qna/qna.service.ts#L22-L77), [qna.controller.ts:27-32](Backend/src/qna/qna.controller.ts#L27-L32)

`prisma.course.findFirst({ where: { id, academy_id, deleted_at: null } })` validates academy ownership — but `academy_id` is poisoned. A student in Academy A sets `X-Academy-ID: 2` and reads all approved Q&A on any Academy B course. Q&A questioner display names + questions are exposed.

For an authenticated `currentProfileId`, `checkTeacherOrManagerRole` (line 247) loads the profile *by id only* and returns the role from any academy. So a TEACHER from Academy A spoofs `X-Academy-ID: 2` and now sees unapproved Q&A (the "isTeacherOrManager" branch at line 47-49). **Effective cross-academy moderation view.**

**Patch sketch:** In `checkTeacherOrManagerRole`, additionally require `profile.academy_id === academy_id`.

---

### CNT-16 — `answerQnA` / `approveQnA` verify `qna.Course.academy_id === request.academyId` — correct shape but poisoned by CRIT-1
**Severity:** HIGH
**File:** [qna.service.ts:121-245](Backend/src/qna/qna.service.ts#L121-L245)

The explicit `if (qna.Course.academy_id !== academy_id)` check (line 151, 215) is the *right* shape. But `academy_id = this.request.academyId` is user-controlled. Same fix as CRIT-1.

Additionally, `checkTeacherOrManagerRole` (CNT-15) means a TEACHER from Academy A can answer/approve questions on Academy B courses by spoofing the header — because the role check happens against the profile's row, not against profile.academy_id vs academy_id.

**Patch:** Make `checkTeacherOrManagerRole(profileId, academyId)` and require `profile.academy_id === academyId`.

---

### CNT-17 — `createQnA` does not validate that the questioner's profile is in the same academy
**Severity:** MEDIUM
**File:** [qna.service.ts:79-119](Backend/src/qna/qna.service.ts#L79-L119)

A student from Academy A spoofs `X-Academy-ID: 2`, calls `POST /courses/:id/qna` with their own `currentProfileId` (from a valid JWT). The course check passes (after header spoof), the QnA is written with `profile_id = <Academy A student>` against `course_id = <Academy B course>`. Now Academy B has Q&A rows authored by a Profile that doesn't belong to it. Reporting & moderation are corrupted.

**Patch:** After loading the course, also verify `await this.prisma.profile.findFirst({ where: { id: currentProfileId, academy_id, is_active: true } })`.

---

## SECTION 6 — Media (Videos, Audio, Files, Images)

The four media services share the same architecture: S3 (Liara) upload, `Document`/`Audio`/`Video`/`Image` Prisma row, `visibilityScope: PLATFORM | STORE`, `is_public` flag, `academy_id Int?`. Findings apply across all four unless noted.

### CNT-18 — Public stream/download/fetch-by-id endpoints serve any media by integer id with NO academy check
**Severity:** CRITICAL (CVSS ~8.5 — unauthenticated cross-tenant data exfil)
**Files:**
- [videos.controller.ts:92-120](Backend/src/videos/videos.controller.ts#L92-L120) → [videos.service.ts:486-584](Backend/src/videos/videos.service.ts#L486-L584)
- [audios.controller.ts:116-145](Backend/src/Audio/audios.controller.ts#L116-L145) → [audios.service.ts:424-525](Backend/src/Audio/audios.service.ts#L424-L525)
- [files.controller.ts:117-161](Backend/src/Files/files.controller.ts#L117-L161) → [files.service.ts:433-455](Backend/src/Files/files.service.ts#L433-L455)
- [images.controller.ts:75-123](Backend/src/images/images.controller.ts#L75-L123) → [images.service.ts:496-680](Backend/src/images/images.service.ts#L496-L680)

Every `@Public() Get('stream/:id' | 'fetch-*/:id' | 'download/:id' | 'preview/:id')` resolves the media by integer id and streams the bytes from S3 with no `academy_id` check, no `is_public` check, no `deleted_at` check. Specifically:

- `videos.service.ts:getVideoStream` (line 486-506): only selects `filename, mime_type`. Soft-deleted videos are still served.
- `videos.service.ts:fetchVideoById` (line 508-584): same, plus CORS `Access-Control-Allow-Origin: *` in dev.
- `audios.service.ts:getAudioStream` (line 424-445): same. `Cache-Control: public, max-age=3600, s-maxage=86400` on the public fetch wrapper means CDN caches it for 24h.
- `files.service.ts:getDocumentStream` (line 433-455): same. PDFs/spreadsheets exfiltrated by enumerating integer ids.
- `images.service.ts:fetchImageById` / `fetchImageByFilename` (line 591-680, 496-588): same.

**Worst case:** Academy A's "members-only" PDF (Document.is_public=false, academy_id=A) is downloadable by any internet user as `GET /api/files/download/<id>`. The is_public check at the find-list level is bypassed entirely.

**Patch sketch:**
```ts
// e.g. files.service.ts:getDocumentStream
const document = await this.prisma.document.findFirst({
  where: { id, is_public: true, deleted_at: null },
  select: { filename: true, mime_type: true, title: true, academy_id: true, visibilityScope: true },
});
if (!document) throw new NotFoundException();
// If scoped to STORE, require subdomain academy match:
if (document.visibilityScope === 'STORE' && document.academy_id !== this.request.academyId) {
  throw new NotFoundException();  // 404 not 403
}
```

For Documents specifically, consider dropping `@Public()` on `/files/download/:id` entirely and gating it behind a per-purchase entitlement check.

---

### CNT-19 — VisibilityScope spoofable: a TEACHER can upload PLATFORM-scoped media
**Severity:** HIGH
**Files:** [videos.service.ts:126-238](Backend/src/videos/videos.service.ts#L126-L238) (line 186-189), [audios.service.ts:131-203](Backend/src/Audio/audios.service.ts#L131-L203) (line 138-141), [files.service.ts:129-203](Backend/src/Files/files.service.ts#L129-L203) (line 136-139), [images.service.ts:272-365](Backend/src/images/images.service.ts#L272-L365) (line 348-351)

The "platform-vs-store" branch is `role === Roles.ADMIN ? PLATFORM : STORE`. Combined with HIGH-6 (role from JWT, not DB), if a teacher's JWT was issued before they were demoted (or if a stolen token from an ADMIN is replayed), the upload is tagged as PLATFORM, `academy_id: null`, visible to every academy.

More direct attack: HIGH-7 — if the Profile-role-ADMIN trigger isn't deployed, a non-admin profile with `role_id = ADMIN` is treated as admin everywhere, including here. They then upload videos with `visibilityScope: PLATFORM` and `academy_id: null`. These appear in every academy's `findAll` results (line 254-256).

**Patch:** Require `isAdminProfile === true` (not just `role === ADMIN`) before allowing PLATFORM scope.

---

### CNT-20 — Media `findAll` does not honor `visibilityScope`; uses `academy_id === request.academyId` only
**Severity:** MEDIUM (data leak)
**Files:** [videos.service.ts:246-302](Backend/src/videos/videos.service.ts#L246-L302), [audios.service.ts:205-246](Backend/src/Audio/audios.service.ts#L205-L246), [files.service.ts:205-250](Backend/src/Files/files.service.ts#L205-L250)

`where.academy_id = academyId` plus `is_public: true`. Rows with `academy_id: null` (PLATFORM scope) are excluded by the equality — which is correct. But rows where some other academy uploaded with `visibilityScope: STORE` *but `academy_id: <wrong number>`* would be excluded by the academy filter. Net result: PLATFORM uploads are *not* visible from any academy's list — which contradicts the intent. Inconsistent enforcement: streaming endpoints serve anything (CNT-18), list endpoints scope to one academy.

If the intent is "PLATFORM uploads should appear in every academy's gallery", change the `where` to `OR: [{ academy_id }, { visibilityScope: 'PLATFORM' }]`. If the intent is "STORE only", drop the visibilityScope field entirely.

---

### CNT-21 — Images: `publicUrl` is constructed as `/api/images/fetch-image-by-id/<id>` with no token
**Severity:** HIGH (links are permanent and trivially enumerable)
**File:** [images.service.ts:62-87](Backend/src/images/images.service.ts#L62-L87)

`sanitizeImageResponse` rewrites every image response's `publicUrl` to a backend route that serves the raw object from S3. There is no time-limited signature, no nonce, no academy check — just `/api/images/fetch-image-by-id/<id>`. Anyone with the URL has it forever. CDN/browser caches it for 24h (per the `Cache-Control` header at line 548).

This is essentially **a public S3 bucket fronted by your API.** Combined with CNT-18 it's also unauthenticated.

**Patch:** Generate short-lived signed S3 URLs and return *those* as `publicUrl`. Or proxy through `/api/images/fetch-image-by-id/<id>?sig=<hmac>&exp=<ts>`. For images that must remain publicly addressable (e.g. course cover used in OG meta tags on a marketing site), accept that limitation; for anything else, sign it.

---

### CNT-22 — Image `update` and `remove` use `prisma.image.update/delete({ where: { id } })` after a `findFirst` that includes `isOwner || canManage`
**Severity:** LOW (correct shape)
**File:** [images.service.ts:682-870](Backend/src/images/images.service.ts#L682-L870)

The check at `canManageByRole` correctly compares `userAcademyId === assetAcademyId` for MANAGER. ADMIN bypasses. This is the *cleanest* tenant check in the entire codebase reviewed in this slice — copy this pattern to other services.

One nit: a STUDENT or TEACHER who is the owner can update/delete an image even if it's been re-attached to another academy's content. Probably fine, but consider whether ownership transfers should be possible at all.

---

### CNT-23 — Video stream/fetch endpoints set `Access-Control-Allow-Origin: *` (in dev) and serve no CSP
**Severity:** LOW
**Files:** [videos.service.ts:559-567](Backend/src/videos/videos.service.ts#L559-L567), [audios.service.ts:498-506](Backend/src/Audio/audios.service.ts#L498-L506), [images.service.ts:557-564](Backend/src/images/images.service.ts#L557-L564)

`Access-Control-Allow-Origin: *` is gated to non-prod, which is correct. But the prod path also serves with `Content-Disposition: inline` and no `Content-Security-Policy`. For SVG uploads (allowed per `validateFile`: `image/svg+xml`), this is XSS via stored SVG — script tags inside an SVG run in the storage origin. If the bucket is served from a subdomain of the app, this is account takeover via SVG.

**Patch:** Either disallow SVG uploads, sanitize them, or serve `Content-Disposition: attachment` for SVG specifically.

---

### CNT-24 — File-size limit inconsistency
**Severity:** LOW (DoS surface)
**Files:**
- [audios.controller.ts:73](Backend/src/Audio/audios.controller.ts#L73) — 100 MB
- [audios.service via validator MAX_FILE_SIZES.audio](Backend/src/common/validators/file-validator.ts#L48) — 50 MB
- [files.controller.ts:74](Backend/src/Files/files.controller.ts#L74) — 5 MB
- [files.service via MAX_FILE_SIZES.document](Backend/src/common/validators/file-validator.ts#L49) — 20 MB
- [videos.controller.ts:62](Backend/src/videos/videos.controller.ts#L62) — 500 MB
- [images.controller.ts:39](Backend/src/images/images.controller.ts#L39) — **no limit** (relies on validator)

The Multer interceptor and the post-validator disagree on caps. Multer enforces the smaller one — and for images the limit is whatever Express/Nest defaults to (likely unbounded or 100KB depending on body-parser config). Fix: unify the constants.

Also: there is no per-academy storage quota check anywhere in the upload paths. A free-tier academy can upload terabytes.

---

## SECTION 7 — Theme & UI-Template (spot-check)

### CNT-25 — `theme.upsertCurrentThemeConfig` updates by `theme.id` without re-checking `academy_id`
**Severity:** MEDIUM
**File:** [theme.service.ts:200-275](Backend/src/theme/theme.service.ts#L200-L275) (line 215)

`ensureStoreTheme()` loads/creates the theme by `request.academyId` (poisoned). Then `prisma.theme.update({ where: { id: theme.id } })` writes by id only. Once academyId is trustworthy this is fine; today, a spoofed academyId means writing someone else's theme name. Same fragility class as CNT-13.

`update(id, dto)` at line 128-152 uses `where: { id, academy_id }` — correct shape per Prisma's compound-where (assuming a unique combo; otherwise see CNT-3 caveat).

### CNT-26 — `ui-template.service.update` uses `where: { academy_id }` — assumes academy_id is unique on UITemplate
**Severity:** LOW (verify schema constraint)
**File:** [ui-template.service.ts:277-285](Backend/src/ui-template/ui-template.service.ts#L277-L285)

This works only if `academy_id` is a `@unique` column on the `UITemplate` model. Verify in `schema.prisma`. If not, Prisma will reject at runtime — fail closed, but a footgun. Regardless, `academy_id` is poisoned per CRIT-1.

The public endpoint `getPublic(storeSlug)` at line 302-340 looks up by slug, which is correct (the slug is owned by the academy and is a unique identifier — not user-controllable cross-tenant). This is one of the few correctly-scoped public lookups in the codebase. Use it as a model.

---

## SECTION 8 — Smoke-Test Reproducers

```bash
# CNT-18 — unauthenticated download of any academy's file
curl https://api.../files/download/42

# CNT-18 — fetch any image by id, no auth
curl https://api.../api/images/fetch-image-by-id/100 -o stolen.jpg

# CNT-10 — fetch any product across academies
curl https://api.../products/public/<random-id>

# CNT-1 — plant a season in another academy's course
curl -X POST -H "Cookie: jwt=<TEACHER-TOKEN>" -d '{"title":"hax","course_id":<id-from-academy-2>}' \
  https://api.../seasons

# CNT-15 — read another academy's course Q&A (unauth)
curl -H "X-Academy-ID: 2" https://api.../courses/<id>/qna

# CNT-4 — create a platform-wide category by stripping context
curl -X POST -H "Cookie: jwt=<MANAGER-TOKEN>" -H "Host: unknown.example.com" \
  -d '{"name":"polluted","type":"COURSE"}' https://api.../categories
```

---

## SECTION 9 — Remediation Order (this slice)

| Order | Item | Effort | Notes |
|---|---|---|---|
| 1 | **CNT-18** — gate every `@Public()` media stream/download by `is_public + deleted_at + academy_id` (or signed URL) | 1 day | Single largest blast radius in this slice |
| 2 | **CNT-21** — replace `publicUrl` with signed S3 URLs (or token-proxied) | 1 day | Removes "permanent public" image links |
| 3 | **CNT-1**, **CNT-7**, **CNT-12** — write `assertSameAcademy(model, id)` helper, use in every `create`/`update` that accepts FK in DTO | 1 day | Generalises CRIT-12's lesson fix |
| 4 | **CNT-4** + **CNT-5** — categories: forbid `academy_id: null` writes for non-admin; restrict mutations to caller's academy | 0.5 day | Stops platform-list pollution |
| 5 | **CNT-15**, **CNT-16**, **CNT-17** — qna: require `profile.academy_id === academy_id` everywhere | 0.5 day | |
| 6 | **CNT-19** — gate `visibilityScope: PLATFORM` on `isAdminProfile === true` | 0.5 day | Defense in depth for HIGH-7 |
| 7 | **CNT-10** — `findPublicOne` for products needs academy filter | 0.25 day | Mirror HIGH-18 |
| 8 | Anything depending on `request.academyId` automatically resolves once foundation CRIT-1/2/3 are fixed | n/a | Tracked in foundation slice |

---

## Appendix A — Inventory of `this.request.academyId` reads in this slice

| Service | Methods touching it | Count |
|---|---|---|
| seasons | findAll, findOne, update, remove | 4 |
| products | create, filter, findOne, update, remove | 5 |
| categories | (via `getAcademyId()` helper) create, update, remove | 3 |
| articles | create, findDrafts, findAll, findOne, update, remove, publish, unpublish | 8 |
| qna | getCourseQnAs, createQnA, answerQnA, approveQnA | 4 |
| videos | uploadVideo, findAll, getUserContext (used by update/remove) | 3 |
| audios | (via `getUserContext`) uploadAudio, findAll, findOne, update, remove | 5 |
| files | (via `getUserContext`) uploadFile, findAll, findOne, update, remove | 5 |
| images | uploadImage, findAll, getCurrentUserContext (used by findOne/update/remove/disable) | 5 |
| theme | findAll, findOne, update, remove, getCurrentThemeConfig, upsertCurrentThemeConfig, ensureStoreTheme | 7 |
| ui-template | getCurrent, create, update, fix-orphaned (line 370+) | 4 |
| **TOTAL** | | **53+ poisoned reads** in this slice alone |

Every one of these is presumed exploitable via header/query/path spoofing per CRIT-1/2/3. Add an integration test per `(role × academy × endpoint)` cell.

---

## Appendix B — Out of scope

- **Order/cart interactions with products** — see CRIT-13 in foundation slice.
- **Per-academy storage quota / billing** — not implemented; relevant to financial slice.
- **SVG XSS deep-dive** — flagged at CNT-23 but full payload analysis deferred.
- **Image / Video lesson association** — `Lesson` relation is included in media `findAll`/`findOne` selects. A teacher can re-target a lesson_id to a foreign-academy lesson via the Video/Audio `update` payload (no DTO field validation). Verify the `UpdateVideoDto` shape; if it allows `lesson_id`, that's another CNT-7-class bug — flagging here for follow-up.
