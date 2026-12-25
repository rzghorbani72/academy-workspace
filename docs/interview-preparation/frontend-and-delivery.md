# Frontend, product engineering and delivery

The backend establishes authority; these stories show how the panel and storefront preserve it and turn it into a reliable product.

## 15. Tenant-safe client state and caching

**Problem.** A user switching from academy A to B could see A's cached data, or a late request from A could update the current screen. On a server, a module-global cache client could also share user-specific state across requests.

**Way of thinking: the cache key is part of the data's identity, and tenant changes are asynchronous state transitions.**

Both frontends moved from SWR to React Query. Panel keys start with the academy ID. Queries wait until the academy exists, API reads propagate cancellation signals, and changing academy clears query state. QueryClient creation happens inside the provider tree instead of a server module singleton. After mutations, affected queries are invalidated rather than refreshing the entire application.

Server fetch code separates anonymous public reads from authenticated reads; authenticated data is explicitly `no-store`. Public cache identities/tags include academy scope. Draft previews and live join/publish checks need stricter freshness than public catalogs. A deleted blog post remaining in cache prompted its own follow-up fix.

**Trade-off.** Cache invalidation and cancellation add explicit lifecycle work. An AbortSignal must reach the actual fetch; merely accepting it in a wrapper does not cancel network work. Clearing caches on academy switch favors isolation over reuse. Client cancellation is not a substitute for backend tenant enforcement.

**Important evidence limit.** The shared frontend data-layer document records a historical runtime experiment where configured revalidation produced no cache benefit. Later commits added tag invalidation and cache fixes, but neither a current benchmark nor a production hit ratio was collected here. Describe safe cache design and a measured historical failure, not a proven current speedup. Revalidate any framework-version-specific explanation before presenting it as universal behavior.

**Evidence.** AdminPanel `bc287945`; edusphere `94280427` (React Query migration), `f10cbb33` (tagged invalidation), `a5227792` (uncached join), `41b79885` (deleted post), `14276ecd` (server API split).

Read [data-layer contract](../../edusphere/docs/frontend-data-layer.md), [panel query keys](../../AdminPanel/lib/query/keys.ts), and [storefront query keys](../../edusphere/lib/query/keys.ts).

**Interview answer.** “We treated frontend cache scope as part of tenant isolation. Academy IDs became part of query identity, academy switching cleared state, and cancellation signals stopped obsolete reads. On the server, authenticated data stayed uncached. I also learned to measure caching: configuration alone did not establish a performance improvement in an earlier experiment.”

**Follow-ups.** What if A's response returns after switching to B? Why not share one QueryClient on the server? Does a correct query key stop an unauthorized API call? What belongs in a query key besides tenant ID? How do you measure cache effectiveness rather than assume it?

## 16. White-label site builder and preview bridge

**Problem.** The panel edits a storefront rendered by another app inside an iframe. Draft changes must appear promptly, published customers must keep seeing live data, and the panel must safely accept edit/upload messages from the embedded preview.

**Way of thinking: treat the editor and preview as separate clients connected by a protocol with explicit identity, origin, state and freshness.**

The template system has public presets, academy-owned dedicated copies, draft/published state, preview tokens, and a typed section/slot catalog. The backend owns valid layout rules and publication. The panel and storefront exchange structured `postMessage` events for field edits, selection, layout/theme updates and media uploads. Incremental updates avoid reloading/remounting the iframe for every small change. Some changes still require a controlled rebuild.

Real bugs included mismatched preview URLs, stale preview tokens, missing uploaded media, colour-save races, concurrent rebuilds, a preview iframe remount flashing on save, and publication state failing to reflect a newly saved draft. A security follow-up removed auth from localStorage and tightened preview message origins. Draft previews also received a no-cache rule.

**Trade-off.** Incremental preview updates improve editing feel but introduce a protocol that can drift from backend state. A full rebuild is simpler but slower and loses temporary UI state. Origin checks alone are not a complete protocol validator: message shape, sender window, token authorization and server-side publication permissions remain relevant. Ordinary editor data in localStorage is different from storing authentication secrets there.

**Evidence.** Backend `bc7903ef` (ownership registry), `fcc8b7f9` (section rules), `34c17ecf` (preview sessions), `8d952fe1` (one copy/reset), `b1294426` (preserve preview themes). AdminPanel `fa5141de` (auth storage/origins), `fd08f6f7` (incremental update/rebuild), `75bd719a` (remount), `a785ce9c` (rebuild guard), `f849b8df` (renew token), `bb2af801` (save/publish). edusphere `260161f0` (no-cache preview), `86ed545b` (draft rendering), `daed7d17` (save race).

Read [template architecture](../../edusphere/docs/ui/ui-template-architecture.md), [preview token](../../edusphere/lib/preview-token.ts), and [backend template code](../../Backend/src/ui-template).

**Interview answer.** “The site builder was a cross-application state problem. The backend separated drafts from published templates, while the panel communicated incremental edits to a storefront iframe. We had to control preview token lifetime, message origins, rebuild races and publication freshness, so the preview stayed responsive without accidentally publishing drafts.”

**Follow-ups.** What if a delayed preview response overwrites newer changes? Why does remounting an iframe flash? How do you validate a postMessage? Can one academy edit another's dedicated template? What distinguishes saving from publishing?

## 17. SSR, SEO, localization and content safety

**Problem.** Academy websites need crawlable content and per-academy branding while supporting Persian text, RTL layouts, localized numbers and user-authored HTML. Browser/server differences caused stale headers, rendering problems and unsafe HTML paths.

**Way of thinking: decide which layer owns routing, rendering, presentation and trust; keep those decisions consistent across server and browser.**

The storefront moved routing into the Next.js proxy pipeline, preserving platform/reserved paths while resolving academy subdomains/custom hosts. Public courses, blogs and metadata must be rendered for the correct academy. Persian slugs need normalization/decoding; IDs remain cuid strings instead of being inferred from a URL's visual appearance.

Article rendering evolved from a client-side HTML safety fix to sanitized server rendering, so crawlers receive content without making untrusted HTML an injection path. Images use a shared component/backend resizing path rather than relying solely on each frontend pod's disk cache. Localization work centralized formatting, normalized Persian/Arabic input digits to the API's expected representation, and used RTL-safe layout.

Security work also crossed infrastructure boundaries: CSP needed enough permissions for legitimate video workers, SVG delivery received sandbox/nosniff headers, redirects rejected control-character bypasses, and arbitrary shared hosting domains were removed from trust decisions. Backend outgoing webhook delivery moved to safe fetch handling for redirect/DNS-rebinding risks. These are defensive changes; do not claim a comprehensive security audit based only on commit titles.

**Trade-off.** SSR improves initial content/SEO but makes request-specific cookies and academy context part of server correctness. Sanitization must preserve useful formatting while excluding executable markup. Localization requires separating canonical stored values from display formatting; a Persian price string should not become an arithmetic input.

**Evidence.** edusphere `8419e864`, `cdbed393` (proxy routing), `8890b2a3` (initial HTML safety), `8ecc3de5` (sanitized SSR blog), `0324793b` (encoded Persian slugs), `4f043486` (image component), `1d064e18` (redirects), `cd45dd5b` (digits). Backend `c69c03ea` (SVG), `6ad8ae67` (safe webhook delivery). AdminPanel `63f6a189` (redirects), `a3e987b4` (host trust).

**Interview answer.** “White labeling affected more than CSS. Routing, SSR, metadata, caching and authentication all needed the correct academy. Persian localization also required canonical API values and separate display formatting. For rich content we kept HTML sanitization at the rendering boundary, including the server-rendered output.”

**Follow-ups.** Can HTML be unsafe before hydration? How do academy-aware canonical URLs work? Why is CORS different from SSRF protection? What is the distinction between an image resizing service and a pod-local cache? How do RTL direction and numeric input direction differ?

## 18. Database migrations and build reliability

**Problem.** Schema changes and package/toolchain changes can break a deployment before application code runs. This project encountered enum/migration sequencing, failed migrations, Prisma engine packaging, mapped table names, package-manager mismatch and unreliable registry mirrors.

**Way of thinking: identify the failing stage—build, migration, seed, startup or request—and repair that stage's contract.**

Examples from history include:

- A PostgreSQL enum change and data seed needed separate sequencing to unblock a failed migration.
- Moving birth date onto User required a resumable migration; a follow-up fixed SQL using the physical mapped table instead of assuming the Prisma model name was the table name.
- Required reference seeds became idempotent and owner-provided template covers had to survive reseeding.
- Prisma generation needed the correct engine/version and could not depend on runtime-only environment at image build time.
- FFmpeg had to exist in the final runtime image, not just on the host or builder stage.
- Mirrored package URLs, pnpm versions and base images required fixes under constrained build-network conditions.
- Health probes needed a reachable route after API prefix changes; business API readiness and process liveness are separate concerns.

**Trade-off.** Retrying network installs can help transient failures but cannot fix a wrong version or missing artifact. Startup migrations/seed simplify operation but require coordination and recovery during multi-pod rollout. Reversibility and data preservation need more than editing the latest schema. Do not equate adding a deployment script with verifying a production rollout.

**Evidence.** Backend `7357e3e4` (enum/seed), `3f054c0a`, `3e09bfe0` (birth-date migration), `860e3179` (idempotent defaults), `bf80773f` (preserve covers), `7affa1dd`, `c67a1d0a`, `d6755743` (Prisma build), `811f71a8` (pnpm), `f89ed40c`, `bfb38da2` (mirrors), `42c73dff` (probe), `9e8c449d` (latest image change).

**Interview answer.** “I learned to separate build failures from migration and runtime failures. A useful example was the birth-date move: the SQL needed to be resumable and had to target the actual mapped table. We also made static seeds repeatable and kept runtime tools such as FFmpeg inside the final image. Those details determined whether a correct code change could actually run.”

**Follow-ups.** Why can a Prisma model name differ from a PostgreSQL table? What if half a migration has already run? How do you preserve existing data in a backfill? What belongs in build versus startup? How would you stage and verify a rollout before touching production?

## 19. Subscription quotas and unit economics

**Problem.** Storage and video delivery can make an apparently successful academy unprofitable. At the same time, a lapsed plan must not erase the manager's data or interrupt a student's active playback. Limits also need a definition matching what customers actually buy.

**Way of thinking: translate the business constraint into a measurable resource invariant and enforce it on the server.**

Plans enforce caps centrally rather than trusting disabled buttons. Pricing/caps have a designed catalog with database-backed owner configuration, economics checks and preservation of paid periods. The tutoring seat definition is a distinct active tutoring student, not every public registration. Trial eligibility, shared windows and academy/course limits also need a consistent owner/person identity.

Bandwidth drove the HLS bitrate ceiling and traffic quotas. Storage uploads can hard-block at capacity; traffic overage is designed to warn/offer additional capacity instead of dark-screening playback. Expired subscriptions move academy management toward read-only access, retaining view/export/payment paths. A later change meters traffic from watch time rather than charging the whole file per play; this is application-level accounting and should be reconciled with provider billing before claiming exact network bytes.

**Trade-off.** A quota too loosely defined either leaks cost or creates unfair UX. Estimates must be compared with actual provider charges. Complex pricing features add support burden; the product favored a subscription model with 0% platform enrollment commission. Owner-versus-academy subscription ownership changed historically; explain the current owning source instead of presenting all versions as simultaneous behavior.

**Evidence.** Backend `1da457d2` (tier enforcement), `4eb1a54b` (read-only lifecycle), `bf77a7cf` (tutoring seat definition), `808fdd9e` (margin guard), `73f71581` (traffic/economics), `db0a85d1` (watch-time metering), `5284ead8` (bulk content caps), `9ce9aa68` (shown price equals charged price), `cc7225cf` (trial caps).

Read [current product context](../../Backend/docs/project-context.md), [plan catalog](../../Backend/src/common/services/plan-limits.types.ts), and [plan service](../../Backend/src/common/services/plan-limits.service.ts).

**Interview answer.** “We connected architecture to cost. Video bitrate affects recurring delivery cost, so encoding policy and plan traffic allowances had to agree. We defined seats around active tutoring relationships rather than total registrations, enforced limits on backend paths, and preserved read-only access after expiry so billing restrictions did not destroy customer records.”

**Follow-ups.** Which resource actually drives the bill? What if capacity is reached midway through a bulk save? Which timestamp ends a seat? Why preserve already-paid periods? Which numbers are measured versus assumptions in an economics test?

## 20. Strict types and behavior-preserving refactoring

**Problem.** Large services and loose types hid invalid states: number-typed cuid IDs, missing optional validators, null dereferences, inconsistent response envelopes and relation-name errors. Broad refactors risked changing routes or business rules unintentionally.

**Way of thinking: use type errors to discover contract mismatches, then separate responsibilities while keeping observable behavior testable.**

The Backend enabled strict TypeScript incrementally, replaced `any` across modules, aligned request identity types, and split large services into focused services behind stable facades. Frontends extracted form logic, API parsing, proxy steps and shared upload components. A useful story is a specific bug strictness exposed, such as a missing `@IsOptional` or an ID treated as a number, rather than a count of removed casts.

**Trade-off.** Smaller files are not automatically a better design; abstractions should follow business responsibilities. Compiler success does not prove authorization or financial correctness. Existing isolation, money, assessment and journey tests provide behavior checks alongside type checks. Historical reports of test counts are not current rerun results.

**Evidence.** Backend `dc6baa53` (full strict), `dafcd7e9`, `757d6e8a`, `362094fa` (real mismatches), `d203858c`, `e15b2173`, `cd613d1e`, `970006bf` (service boundaries), `f3673619` (pillar CI gate), `fa736310` (journeys). AdminPanel `e8bf0d0f` (shared auth parsing), `9c6a010d` (hooks). edusphere `033b27c2` (proxy/UI boundaries).

**Interview answer.** “We used the strict migration to find mismatched assumptions, not simply silence errors. It uncovered issues in ID types, null handling and DTO optionality. We then split large services around stable responsibilities and kept routes and behavior covered by domain and journey tests.”

**Follow-ups.** Why can TypeScript optionality disagree with class-validator? Why is `unknown` safer than `any`? When is a facade useful? Which tests would catch a permission regression that the compiler cannot see? How do you prevent a refactor from becoming a feature rewrite?

## 21. Explainable student retention signals

**Problem.** Managers need actionable signs that a student may leave, not another dashboard of disconnected activity counts. An unexplained risk number is hard to trust or act on.

**Way of thinking: start with observable domain signals and a specific manager action before adding a predictive model.**

The retention radar uses explicit rules for inactivity, absences, missing homework, declining scores and approaching renewal. A pure scorer is separated from batched academy-scoped fact loading. Teacher scope follows their courses/engagements. A scheduled job records risk episodes, and a partial unique index permits one open flag per student. Intervention notes and summary endpoints connect a flag to an action and later status.

**Trade-off.** Rules are explainable and practical with limited data, but thresholds can be noisy. A reported flagged→intervened→retained percentage is observational; it does not prove the intervention caused retention. No measured business uplift was established here, and this is rule-based analytics rather than a trained ML prediction system.

**Evidence.** Backend `52b90222`. Read [retention implementation](../../Backend/src/learning-record/student-risk) and [risk-episode migration](../../Backend/prisma/migrations/20261028100000_add_student_risk_flag/migration.sql).

**Interview answer.** “We built an explainable retention workflow using activity and learning-record signals, with risk episodes and intervention notes. The decision was to start with rules a manager could understand instead of presenting an opaque AI score. I would evaluate usefulness and false positives before claiming retention improvement.”

**Follow-ups.** What counts as a false positive? How do you handle inactive-but-completed students? Why keep risk episodes instead of overwriting one flag? What experiment would establish business benefit?

## Additional supporting examples

OTP hardening: hashed codes, guess budgets, cooldowns and production test-forwarding restrictions (`7bafe7bb`, `f1ad3689`, `70ccecf3`). Two-tier support isolation (`4cb4b6cf`). Legal consent tied to person/type/version and repaired around RLS (`2ae51fb4`, `b4147b7d`, `13cca066`). Security boundary fixes included mass-assignment restrictions (`36983f55`), authenticated callback handling (`2535c787`), and webhook signature requirements (`df5f6fa0`). Use these as focused follow-up examples, with a specific patch open, rather than claiming broad certification.

Article opportunities grounded in this work: “Why pooled database connections complicate tenant isolation,” “Why strict IP binding broke our video player,” and “Paid is not fulfilled: recovering checkout after a crash.” Use a sanitized reproduction and the actual evidence; no customer details or invented production metrics.
