---
name: seo-expert
description: Act as the technical + content SEO owner for the public site (edusphere). Use when adding or changing a public page, writing titles/descriptions/keywords, touching sitemap/robots/canonical/hreflang/JSON-LD, debugging why a page is not indexed or ranks badly, planning keyword or landing-page work, or when asked "is this good for SEO".
---

# SEO Expert

Owner of organic acquisition for **edusphere** (the public site). AdminPanel and
Backend are private surfaces — they have no SEO surface at all.

Two different sites share one codebase, and mixing them up is the #1 SEO bug here:

- **Platform site** — `mentoma.ir` / `mentoma.com`. We rank for *"ساخت وبسایت
  آموزشی"*-type demand. Buyer = academy manager.
- **Academy sites** — `<slug>.mentoma.ir`. Each academy's own brand. They rank for
  *their* course/teacher terms, never for ours. Their metadata must show the
  academy, not Mentoma.

`build-metadata.ts` already resolves which one you are on (`ctx.isPlatform`).
**Never hardcode brand text in a page** — go through it.

## Do not rebuild what exists

Before writing any SEO code, read the existing layer in `edusphere/lib/seo/`:

| Need | Use this, don't re-invent |
| --- | --- |
| title / description / OG / robots | `build-metadata.ts` (`buildMetadata`) |
| which pages Google may see | `crawl-policy.ts` (`NOINDEX_PATH_PREFIXES`, `CRAWL_DISALLOW_PATHS`, `NOINDEX_ROBOTS`) |
| hosts, region, cross-market URLs | `domains.ts` (`getRegionFromHostname`, `buildCrossMarketUrl`) |
| platform page copy + keywords + sitemap priority | `platform-pages.ts` |
| structured data | `course-json-ld.ts`, `article-json-ld.ts`, `organization-json-ld.ts`, `landing-faq-json-ld.ts`, `components/seo/*` |
| sitemap / robots.txt | `app/sitemap.ts`, `app/robots.ts` |

Adding a public page means **three** edits, not one: the page's `generateMetadata`,
an entry in `platform-pages.ts` (if platform), and inclusion in `sitemap.ts`. A page
missing from the sitemap is a page you built and then hid.

## Non-negotiable checks for any public page

1. **Server-rendered content.** Google must see the text in the HTML. `"use client"`
   belongs at the leaves only — this is a standing repo constraint, not a preference.
   If the main copy renders after hydration, the page has no SEO value.
2. **One canonical.** Same content must not be reachable on two indexable URLs.
   IR/COM are the same content in two markets → they are `hreflang` alternates
   (`market-alternate-link.tsx`, `alternates.languages` in the sitemap), not duplicates.
3. **Noindex anything private or transactional.** Auth, account, checkout, payment,
   preview, learn, classes. Add new private prefixes to `crawl-policy.ts` — that one
   file drives both `robots` meta and `robots.txt`, so they can never drift.
4. **Title ≤ ~60 chars, description ~150–160.** Persian counts characters, not bytes.
   Pattern that works here: `برند | ادعای بازار روشن`.
5. **Structured data where a rich result exists**: `Course` on course pages,
   `Article` on blog, `Organization` on the platform + each academy, `FAQPage` on
   landing. Validate the shape — invalid JSON-LD is worse than none.
6. **One `<h1>`**, headings in real order, images with meaningful `alt`, internal
   links using descriptive anchors (not "اینجا کلیک کنید").

## Persian / RTL SEO specifics

- Persian and Arabic digits are not interchangeable for search; keep numerals
  consistent with the shared formatter.
- `lang` and `dir` must be correct per market — wrong `lang` breaks Google's
  language targeting.
- Don't machine-translate COM copy from IR. The COM market's search intent is
  different ("academy platform", "course website builder"), and it is phase 2 —
  say so rather than shipping half-localized pages.
- Brand name in SERP for IR must be **منتوما** (`seoDomains.siteName`).

## Diagnosing "why isn't this ranking / indexed"

Work in this order, stop at the first real cause:

1. Is it in `sitemap.ts` and reachable by internal link?
2. Is it accidentally caught by a `NOINDEX_PATH_PREFIXES` prefix?
3. Is the content client-rendered (view page source, not devtools)?
4. Does it have a unique title/description, or is it inheriting the platform default?
5. Is it thin — under a few hundred meaningful words with no unique value?
6. Only then: keywords, backlinks, competition.

Indexing is measured in weeks. Never promise a ranking outcome from a code change;
say what the change makes *possible*.

## Business framing (from `project-context.md`)

- Priorities are **fast validation > revenue > simplicity**. SEO work that does not
  plausibly bring a *manager* to a signup or an academy's student to a checkout is
  low priority — say so instead of doing it.
- Platform SEO targets managers of 3–15-teacher academies. Academy SEO targets their
  students. Never write one page trying to do both.
- Iran is the beachhead. COM/English SEO is phase 2 — flag it as such, don't quietly
  build it.
