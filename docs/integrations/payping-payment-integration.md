# PayPing Payment Integration (v3)

## Architecture Overview

```
[edusphere checkout] → POST /api/payment/initiate
                     → Backend POST /payments/checkout
                     → PayPing API v3 POST /v3/pay
                     → Returns redirectUrl to bank page
                     ↓
[User at PayPing bank page] → pays
                            → PayPing GET callback to /payment/callback?refid=xxx&clientrefid={payment_id}
                            ↓
[edusphere /payment/callback] → POST /api/payment/verify
                              → Backend POST /payments/verify/payping
                              → PayPing API v3 POST /v3/pay/verify
                              → Updates payment to PAID, creates Enrollment
                              → Shows success/error to user
```

## Where to Store the PayPing Token

**Admin Panel → Settings → Payment Gateway**

- Token is stored in `PaymentGateway.config_schema.token` in the database
- Falls back to `PAYPING_TOKEN` env variable
- Never exposed in API responses (masked as `••••••••`)
- Changeable at any time without redeployment

## Setup Steps

### 1. Get your PayPing token

1. Log in at [payping.ir](https://payping.ir)
2. Go to API Settings → Generate Token
3. Copy the Bearer token

### 2. Initialize the gateway record (first time only)

```bash
# Admin Panel → Settings → Payment Gateway → "Initialize PayPing" button
# OR call:
POST /api/payments/gateways/payping/ensure
```

### 3. Set the token

- Admin Panel → Settings → Payment Gateway → paste token → Save

### 4. Configure edusphere env

```env
NEXT_PUBLIC_BACKEND_ORIGIN=https://api.mentoma.ir
NEXT_PUBLIC_BACKEND_API_PATH=/api
```

## API Endpoints

### Backend (NestJS)

| Method | Endpoint                            | Auth        | Description                            |
| ------ | ----------------------------------- | ----------- | -------------------------------------- |
| POST   | `/payments/checkout`                | STUDENT JWT | Initiate payment, returns redirect URL |
| POST   | `/payments/verify/payping`          | Public      | Verify after PayPing callback          |
| GET    | `/payments/gateways/configs`        | ADMIN       | List gateway configs                   |
| PATCH  | `/payments/gateways/:id/config`     | ADMIN       | Update token/active state              |
| POST   | `/payments/gateways/payping/ensure` | ADMIN       | Idempotent gateway row init            |

### Edusphere (Next.js API Routes)

| Method | Route                   | Description                        |
| ------ | ----------------------- | ---------------------------------- |
| POST   | `/api/payment/initiate` | Start checkout, proxies to backend |
| POST   | `/api/payment/verify`   | Verify after PayPing redirect      |
| GET    | `/api/payment/:id`      | Get payment details                |

## PayPing v3 API Reference

- Initiate: `POST https://api.payping.ir/v3/pay`
- Redirect: `GET https://api.payping.ir/v3/pay/gotoipg/{code}`
- Verify: `POST https://api.payping.ir/v3/pay/verify` with `{ refId, amount }`
- Callback: PayPing does GET to `returnUrl?refid=xxx&clientrefid=xxx`

## Security Notes

- `PAYPING_TOKEN` is never sent to frontend
- Verify endpoint is rate-limited (10 req/min per IP)
- Amount cross-checked: we store it at initiation and re-verify at callback
- Duplicate payment guard prevents double charges for same course
- Enrollment created atomically with payment verification (upsert)
