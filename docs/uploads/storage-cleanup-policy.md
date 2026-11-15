# Storage Cleanup Policy

How objects leave the bucket, and what an operator must configure.

## 1. Per-file delete — immediate

`videos`, `images`, `audios`, `documents` services delete the S3 object on
`remove()`, then mark the row `deleted_at`. The bytes are gone at once, so the
row is a tombstone, not a restore point.

Consequence: **deleted media must never count against the plan quota.**
`PlanLimitsService.getUsedStorageBytes` filters `deleted_at: null` for exactly
this reason — without it the academy is capped early and billed storage overage
for bytes we no longer hold.

## 2. Daily reconciliation — 04:00

`StorageReconciliationService` compares the bucket to the DB, one prefix scope
at a time (`<prefix>/platform/`, then `<prefix>/academy-<id>/`).

- **Orphan** — object with no live row. Deleted only if older than 24h
  (protects in-flight uploads) **and** `STORAGE_RECONCILE_DELETE_ENABLED=true`.
  Default is report-only.
- **Phantom** — live row, missing object. Reported, never deleted. A transient
  list failure must not destroy a learning-record reference.

Watch `storage / reconciliation_completed` in Grafana. Read `orphansFound` for
a few weeks before arming deletion.

## 3. Academy wind-down — 03:00

`AcademyLifecycleService`, gated by `ACADEMY_PURGE_ENABLED=true`:

| Stage | When | What goes |
| --- | --- | --- |
| GRACE | expiry + 5d | nothing — daily warning only |
| FROZEN | after grace, former payer | account locked, data intact |
| Media purge | frozen + 30d | all media objects + rows; learning record kept |
| Full purge | frozen + 90d | academy, remaining objects, slug released |
| Unpaid trial | deadline passed | full purge |

Windows are overridable: `SUBSCRIPTION_GRACE_DAYS`, `FROZEN_MEDIA_PURGE_DAYS`,
`FROZEN_FULL_PURGE_DAYS`. An `AcademyPurgeAudit` row is written before deletion
and is never cascade-deleted.

## 4. Required bucket-side configuration

Two things the application cannot fix on its own.

**a) Abort incomplete multipart uploads.** Direct video upload starts a
multipart upload; the client aborts it only on an explicit cancel. A closed
browser tab leaves parts that are billed and are **invisible to
`ListObjectsV2`**, so reconciliation can never find them. Set a lifecycle rule
on the bucket:

```
AbortIncompleteMultipartUpload: DaysAfterInitiation = 2
```

**b) Pin `STORAGE_OBJECT_PREFIX`.** It defaults to `APP_ENV`/`NODE_ENV`. Object
keys are built from it and reconciliation only scans the current value — change
it and every older object becomes unreachable, unscanned, permanently billed.

## Known gap

If an academy row is deleted while its objects survive (bulk delete never
throws), that prefix is no longer in the scan list and those bytes are never
reclaimed. Check `storage / bulk_delete_partial_failure` and
`bulk_delete_failed` after any purge run.
