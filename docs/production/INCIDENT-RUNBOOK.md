# Incident Runbook — v1 (Iran-first)

> One page. When something breaks in production, start here. Keep it blunt and current.

## 0. Triage (first 5 minutes)

1. Confirm scope: which app is down — Backend API, AdminPanel, edusphere, or all?
   - Public site: `https://web-academy.darkube.ir` → loads?
   - Panel: `https://panel-academy.darkube.ir` → login screen?
   - API health: `GET https://api-academy.darkube.ir/api/health` → `200`?
2. If only one app is down, restart that service. If the API/DB is down, treat as a money/auth incident (payments + login affected).
3. Announce status to the team channel before deep-diving.

## 1. Read the logs

- Logs ship to Elasticsearch → **Grafana**. Filter by `app` (`backend` | `panel` | `website`), then `category` / `type`.
- Money path: `category=payments`. Auth: `category=sms` / `email` / look for `token_cleanup`. Webhooks: `category=…` outbound.
- **Scheduled-job heartbeats** (absence = the job did not run):
  - `subscription_reminder / completed` (daily 09:00)
  - `token_cleanup / full_completed` (daily 03:00), `token_cleanup / quick_completed` (hourly)
  - `live_class / reminders_completed` (every 30 min)
- Raw container logs: `docker compose -f docker-compose.prod.yml logs -f <service>`.

## 2. Roll back a bad deploy

1. Identify the last-good image tag.
2. `docker compose -f docker-compose.prod.yml pull <service>` (pin the previous tag) → `up -d <service>`.
3. If a DB migration shipped with the bad release, see §4 before rolling the schema back — **never** auto-revert a migration that may have written data.

## 3. Restart / scale a service

```
docker compose -f docker-compose.prod.yml restart <service>
docker compose -f docker-compose.prod.yml up -d --force-recreate <service>
```

## 4. Database: restore from backup

1. Backups: daily `pg_dump` (see LIST 3 / provider snapshots). Identify the most recent good dump.
2. Restore onto a **scratch** instance first, boot the API against it, sanity-check before touching prod.
3. Prod restore: stop the API (no writes), `pg_restore` / `psql < dump`, then bring the API back.
4. Migrations: apply with `prisma migrate deploy` (NOT `migrate dev` — the shadow DB is broken by a misdated migration; see team memory).

## 5. Rotate a leaked secret

1. Generate a fresh 32+ char `JWT_SECRET` and a strong DB password. (`COOKIE_SECRET` was removed — `cookieParser()` is called with no secret, so nothing in the codebase ever signs or reads a signed cookie.)
2. Update the prod `.env` / secret store; redeploy the API. Boot will **fail fast** if `JWT_SECRET` is missing/weak (`assertCriticalSecrets`).
3. Rotating `JWT_SECRET` invalidates all sessions → every user must re-login. Communicate it.
4. Rotate provider keys too if exposed: `SMS_IR_API_KEY`, `EMAIL_API_KEY`, PayPing token, S3 creds.

## 6. Payments incident (aggregator model — highest stakes)

- The platform is merchant-of-record and holds every academy's funds. A payment bug = real money loss.
- If callbacks look wrong: confirm `PAYMENT_RELEASE_PHASE=IRAN_PAYPING_ONLY`; check `payments` logs for double-credit / forged-callback patterns. Credit is idempotent (atomic PENDING→PAID claim) — a replay should log `already_paid`.
- If in doubt, **pause checkout** (take the gateway config offline) rather than risk mis-crediting wallets, and reconcile from `Payment` + `AcademyWallet` rows.

## 7. Escalation

- Owner / on-call: rzghorbani72@gmail.com
- Provider support: PayPing (gateway), Hamravesh/Liara (storage + DB host), sms.ir (SMS).
