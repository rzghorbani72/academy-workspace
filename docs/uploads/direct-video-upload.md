# Direct video upload (browser → object storage)

Large videos no longer travel through the API server. The browser uploads the
file to Hamravesh S3 in 10 MB chunks using presigned URLs, and the API is only
involved at the start and the end.

## Why

The old path (`POST /videos/upload`) sent the whole file through nginx and
NestJS:

- nginx `client_max_body_size` (100 MB) cut off anything larger;
- the file was held in Node memory, so two big uploads could OOM the API;
- the upload had to finish inside one HTTP request, which fails on slow lines.

The direct path removes all three limits and retries a failed chunk instead of
the whole file.

## Flow

| Step | Call                                           | What happens                                                                                                                                               |
| ---- | ---------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 1    | `POST /v1/videos/upload/init`                  | Checks the plan storage/video quota for the declared size, builds the storage key, starts a multipart upload, returns presigned URLs (one per 10 MB part). |
| 2    | `PUT <presigned part url>` (browser → storage) | The browser sends each chunk and keeps the `ETag` header of each part.                                                                                     |
| 3    | `POST /v1/videos/upload/complete`              | Assembles the parts, reads the **real** size from storage (`HeadObject`), re-checks the quota, creates the `Video` row.                                    |
| 4    | `POST /v1/videos/:id/poster`                   | Optional poster image (≤ 5 MB), still uploaded through the API.                                                                                            |
| —    | `POST /v1/videos/upload/abort`                 | Cancels a multipart upload so unfinished chunks are not billed.                                                                                            |

If storage cannot presign (`STORAGE_PROVIDER=local`, used in development),
`init` answers `{ "mode": "proxy" }` and the client automatically falls back to
the old `POST /videos/upload` route.

## Security

- The storage key encodes the academy and the uploader
  (`<env>/academy-<id>/video/video-<academyId>-<userId>-<ts>.mp4`).
- `complete` and `abort` rebuild that prefix from the caller's own token, so a
  key from another academy (or another teacher) is rejected with `403` — see
  `video-direct-upload.service.spec.ts`.
- Quota is charged from the size storage reports, never from the size the
  client declared. If the row cannot be written, the object is deleted so it
  cannot occupy quota invisibly.

## Required bucket setting (one-time, ops)

The browser now talks to the storage endpoint directly, so the bucket must
allow it and **expose the `ETag` header** — without `ETag` the upload fails at
step 2 with a clear error.

```json
[
  {
    "AllowedOrigins": ["https://panel.mentoma.ir"],
    "AllowedMethods": ["PUT", "GET", "HEAD"],
    "AllowedHeaders": ["*"],
    "ExposeHeaders": ["ETag"],
    "MaxAgeSeconds": 3000
  }
]
```

Apply it with the AWS CLI pointed at the Hamravesh endpoint:

```bash
aws --endpoint-url "$STORAGE_HAMRAVESH_ENDPOINT" \
  s3api put-bucket-cors \
  --bucket "$STORAGE_HAMRAVESH_BUCKET_NAME" \
  --cors-configuration file://cors.json
```

Add every panel origin you serve (staging and production).

## Limits

- Max video size: 500 MB (`MAX_FILE_SIZES.video`), also enforced client-side in
  `AdminPanel/constants/video-constraints.ts`.
- Part size: 10 MB, so a 500 MB file is 50 parts.
- Presigned URLs expire after 6 hours.
