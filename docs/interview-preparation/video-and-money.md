# Video, payments and object storage

Commit IDs belong to Backend unless another repository is named.

## 5. Protected HLS video delivery

**Problem.** A permanent MP4 URL could be copied and reused. A course platform also needs free previews, marketing videos, paid lessons, tutoring recordings and intentional downloads. Adding encryption is not enough if legitimate students cannot play the result.

**Way of thinking: separate permission to watch, permission to retrieve a key, delivery of immutable segments, and permission to download the original.**

HLS means HTTP Live Streaming. A playlist references small media segments rather than serving one large file. The implemented pipeline packages video with FFmpeg into encrypted segments and a playlist. The backend creates playback sessions after resolving lesson/tutoring access, issues signed purpose-specific tickets, rewrites playlists to point to a key endpoint and signed CDN URLs or a backend segment proxy, and checks session identity/revocation during delivery. Personalized playlists and keys use `private, no-store`.

The key is protected at rest and served through the controlled endpoint. The visible player can show the person's name and phone tail as a watermark. Download policy is separate: watching does not automatically grant access to the original file.

Three debugging stories make this more interesting than “we used HLS”:

1. **IP equality broke legitimate playback.** Session creation could pass through the web app while media requests went directly to the API. Mobile network changes also changed IP. Strict equality rejected valid viewers. The implementation retained signed ticket, purpose, user-agent and live playback-session checks, while making an IP change a logged signal.
2. **Buffering broke slow links.** Waiting for a complete segment in the backend before replying added buffering delay. Segments now stream from object storage to the response. A frontend player fix also addressed slow-link behavior.
3. **Deployment URLs and browser policies broke otherwise correct media.** Missing `/v1`, HTTP player URLs on HTTPS pages, and CSP restrictions on blob workers caused failures. The fixes crossed Backend, AdminPanel and edusphere.

The transcoder probes bitrate and re-encodes oversized sources rather than always copying them. Current source defaults are **1,500 kbps and 720p**, overridable by environment. An older operator guide still lists 2,500 kbps/1080p, so cite the source for current defaults. A historical 19-second sample is documented as 19.6 MB → 6.1 MB; this review did not rerun it.

**Trade-offs.** Copy/remux uses less CPU when the source fits policy; re-encoding costs compute once and reduces repeated storage/egress costs. Removing strict IP binding improves reliability but makes IP movement an observation rather than a hard access condition. CDN segments reduce origin load; keys/playlists have a different caching policy. User-agent matching is not a strong device identity.

**Limits to acknowledge.** Encrypted HLS is not DRM, and authorized playback requires a client to obtain a usable key. A watermark discourages leaks but cannot stop screen recording. Current key/playlist paths check ticket/session/video state; do not claim every segment request recomputes all current course entitlements. Legacy fallback exists for videos not READY. The content-key secret is a data-recovery dependency, so backup and rotation planning matter.

**Evidence.** `e7f950a5` (encrypted HLS), `7d212d72` (FFmpeg in image), `96e18989` (secret startup guard), `825297b9` (IP/streaming/bitrate), `e72a5893` (prefix), `eb2c0f95` (HTTPS), `8f0f6571` (current playback session validation). AdminPanel: `af21954f`, `390ddbc1`. edusphere: `a4151de3`, `3a9b5df7`, `f9653ca2`.

Read [delivery service](../../Backend/src/videos/hls/hls.service.ts), [controller and cache headers](../../Backend/src/videos/hls/hls.controller.ts), [transcoder](../../Backend/src/videos/hls/video-transcode.service.ts), and [player](../../edusphere/components/media/secure-video-player.tsx). Existing tests: [HLS service](../../Backend/src/videos/hls/hls.service.spec.ts), [transcoder](../../Backend/src/videos/hls/video-transcode.service.spec.ts), [playback e2e](../../Backend/test/video-secure-playback.e2e-spec.ts).

**Interview answer.** “We moved from reusable MP4 links to session-based encrypted HLS. The harder problem was maintaining playback through proxies and slow mobile networks. Strict IP binding was rejecting legitimate viewers, so we retained ticket and session checks and logged IP changes. We also streamed segments instead of buffering them and capped high-bitrate sources to control recurring egress cost. I would describe this as protected delivery, not DRM.”

**Follow-ups.** Why can a signed playlist alone be insufficient? Which responses can be cached? What happens on a network change? How do ticket lifetime and a long lesson interact? What happens if FFmpeg is unavailable? What if a content-key secret changes? Which measurements distinguish network delay, origin buffering and player timeout?

## 6. Payment callback races and recoverable fulfillment

**Problem.** Browser verification and gateway callbacks can arrive concurrently or repeatedly. A process can die after the bank confirms payment but before course activation or wallet credit finishes. One `paid` flag cannot represent both bank truth and completed product delivery.

**Way of thinking: make each money-changing transition atomic, then make unfinished delivery detectable and safe to retry.**

Two independent pieces of state matter:

- `status = PAID`: payment confirmation has been recorded.
- `settled_at != null`: the delivery sequence reached its completion marker.

Conditional updates claim the transition to PAID. A duplicate request that loses to an already-paid request returns the paid result; it must not mark the invoice failed or release a valid seat. Both browser and webhook paths are connected to fulfillment.

Wallet credit has its own repeat-safety boundary. `creditWalletOnce` conditionally claims an unset payment split marker and credits the academy wallet within the same database transaction. If the transaction rolls back, neither the marker nor wallet credit survives. Fulfillment paths handle course access, tutoring engagement and platform subscription delivery.

A repair job finds PAID, unsettled gateway payments and retries delivery. Current bounds matter: it runs every 10 minutes, considers payments older than 5 minutes within a 30-day lookback, takes batches of 50, and excludes manual-provider rows. It uses a row claim and an exclusive job lock.

**Concrete failure trace.** The bank confirms → API records PAID → wallet credit succeeds → process dies before access is delivered. On retry, the wallet marker prevents another credit; the remaining delivery can complete; only then does the payment receive its completion marker. This illustrates why recovery needs smaller idempotent steps rather than a blanket “already paid, return” rule.

**Trade-off.** A database transaction can coordinate database writes. It cannot atomically include an external bank or message service. The design accepts asynchronous recovery and requires reconciliation/alerts. Side effects after the completion claim include notifications and discount/installment recording with their own error handling; this is not proof of exactly-once or guaranteed-retry delivery for every external side effect. A durable outbox would be a possible future improvement, not something to claim was implemented here.

**Evidence.** `4e8d3e12` (duplicate callback loser), `d2d7ec8f` (webhook plan activation), `801a12e6` (shared settlement and repair), `c62b8e47` (verification race), `afbbbce1` (verification/routing).

Read [settlement service](../../Backend/src/payments/payment-settlement.service.ts), [wallet transaction](../../Backend/src/payments/payment-wallet-split.ts), [repair job](../../Backend/src/payments/payment-settlement-repair.job.ts), and [settlement tests](../../Backend/src/payments/payment-settlement.service.spec.ts). Existing money coverage includes [money e2e](../../Backend/test/payments-money.e2e-spec.ts) and [edge cases](../../Backend/test/payments-money-edges.e2e-spec.ts).

**Interview answer.** “We separated bank confirmation from successful fulfillment. A conditional update chooses one confirmation winner, and wallet credit has a transactional marker so retries cannot credit twice. If later delivery fails, the payment stays PAID with no settlement completion timestamp. A repair job retries the remaining work instead of losing the student's purchase or asking them to pay again.”

**Follow-ups.** Why is an application `if` before an update unsafe? What happens with two pods? Why not keep a transaction open during a bank call? What if a webhook arrives before the browser? Which effects are retryable, and which might be lost after the final marker? Which repair cases fall outside the configured lookback?

## 7. Money units, settlements and return routing

**Problem.** Iranian gateways and product prices used different monetary units; gateway flows also crossed platform and academy domains. Withdrawals can race against each other, and deleting an academy must not erase the financial history needed to reconcile balances.

**Way of thinking: make amount, unit, academy ownership and payment purpose explicit before passing data across a boundary.**

The current model has `Payment.amount_unit` and shared conversion helpers. Existing flows include student amounts in Toman and platform plan charges in Rial. A real bug sent a tenfold amount during upgrades. Reports should normalize through the explicit unit rather than infer it from relation shapes or notes. `Payment.academy_id` identifies whose sale it is, including when a course/offer relationship changes.

Return URLs are selected from the payment: platform plan invoices return to the panel, academy purchases to the academy storefront. The payer's current cookie or currently selected academy is not a reliable routing source. Gateways can also require the callback to use a registered host. Frontends preserve bank references in callback views so support can trace a transaction.

Settlement work includes conditional debits to close withdrawal balance races, reservation of pending payouts, KYC gates, and reconciliation snapshots. The product's stated platform commission is 0%; do not present historical commission/refund experiments as the current business model or assume every internal payout field represents platform commission.

Financial records outlive the academy: Payment→Academy/Course foreign keys use RESTRICT; purge logic distinguishes an academy with money history from one without. Retirement and hard deletion are different operations.

**Evidence.** `618b4859` (10× bug), `3a3cd3f5` and `c62b8e47` (unit rules), `74cf9d92` (conditional withdrawal debit), `aa7ea0bc` (pending payouts), `86a9ad0b` (snapshot), `d9a5d202` (purge), `afbbbce1`, `291436b2` (gateway returns). AdminPanel: `5cfbaba0`. edusphere: `ac2822fa`, `03d3b4bd`, `2f66c324`.

**Interview answer.** “The interesting payment integration bugs were in our boundaries: units, repeat requests, ownership and return routing. We made money units explicit, chose destinations from the persisted payment, and retained financial history even when an academy was retired. For payouts we used conditional database changes so concurrent approvals could not both spend the same available balance.”

**Follow-ups.** How would you represent money in TypeScript to prevent unit confusion? Why use integer smallest-unit values? What happens if the same user switches academy during payment? How do you reconcile a displayed balance with paid rows and pending withdrawals? Distinguish recommended stronger types from what this repository actually implements.

## 8. Object storage consistency and large-file uploads

**Problem.** S3 object writes and database writes are separate operations. Upload success followed by DB failure leaves orphaned bytes. A DB reference to a missing object creates a phantom record. Persisting a signed URL eventually leaves a broken link. Large browser uploads also stress memory, proxy limits and cancellation behavior.

**Way of thinking: store durable identity, issue temporary delivery credentials at read time, and reconcile resources that cannot share one transaction.**

The project moved to stable storage keys instead of persisted signed URLs, added compensation when upload persistence fails, and implemented a scheduled bucket-versus-database reconciliation. Reconciliation works academy by academy, recognizes HLS rendition prefixes, reports missing and orphaned objects, skips recent objects that may be in-flight uploads, and makes deletion opt-in. It bounds work to a scope rather than loading the entire platform's objects together; it is not constant-memory for arbitrarily large individual tenants.

On the frontend, lesson uploads received a shared session with progress/cancellation handling, lighter video memory usage, throttled progress updates and confirmation before aborting. The panel proxy's body limit also needed to match the large files allowed by the product. A server-side 413 with the real limit is more diagnosable than a generic upload failure.

**Trade-off.** Compensation and periodic reconciliation provide eventual cleanup, not a distributed transaction. An age threshold protects active uploads but delays cleanup. Deleting source video after transcode reduces storage, but later enabling downloads cannot restore bytes that no longer exist. Upload progress and final database persistence are different states.

**Evidence.** `76e225a5` (orphan cleanup), `f6bbc10e`, `9a095823` (reconciliation and memory scope), `763e885b` (HLS tracking), `982431f1` (stable keys), `f46c8cce` (413). AdminPanel: `2e4f04bc` (memory/progress), `54ce0210` (upload session), `a0b9d112` (proxy size). edusphere: `8e4a7f4a` (throttling).

Read [storage reconciliation](../../Backend/src/common/storage/storage-reconciliation.service.ts), [storage key utility](../../Backend/src/common/storage/storage-key.util.ts), and [panel upload session](../../AdminPanel/hooks/use-upload-session.tsx).

**Interview answer.** “We treated the database and object bucket as two systems that can drift. Stable object keys replaced expiring stored URLs; compensation handled immediate failures; and a scoped reconciliation job found orphaned objects and missing files. For large uploads, we also had to align browser memory, cancellation, progress updates and proxy size limits.”

**Follow-ups.** Why does a signed URL make a poor database identity? How do you avoid deleting an upload still in progress? How are HLS segments associated with a parent video? What happens if object deletion succeeds and database deletion fails? How would you measure peak browser/server memory before claiming a performance improvement?
