# Anvatrix AI CRM — Backend

Multi-tenant CRM + HRMS API. **Node.js + Express + Postgres (Neon) + RLS.**
Plain JavaScript / CommonJS. Talks to the Flutter app (`../app`) over HTTP.

Source of truth for architecture: `../Finalblueprint.md`. Day plan: `../apptask.md`.

## Stack

- **Express 4** — HTTP, helmet, cors, rate limiting, pino logging
- **Postgres 18 (Neon, ap-southeast-1)** — pool model + Row-Level Security per `tenant_id`
- **Custom JWT (HS256)** — access 15 min + rotating refresh 30 days (SHA-256 hashed in DB)
- **Firebase Admin** — FCM push only (no Firebase Auth / Firestore / Storage)
- **Nodemailer** — transactional email (verify / reset)

## Layout

```
backend/
  src/
    config.js              env + SSL auto-detect + JWT secrets
    logger.js              pino
    db.js                  Neon pool (SSL) + withTenant() RLS helper
    mail.js                nodemailer (graceful if unconfigured)
    firebase.js            FCM admin SDK (lazy, graceful)
    server.js              app wiring + listen
    middleware/
      auth.js              access-JWT verify, requireRole
      tenantContext.js     BEGIN + SET LOCAL app.tenant_id (§5.3)
    services/
      tokens.js            refresh-token issue / rotate / revoke
    routes/
      health.js            GET /health, GET /health/db
      auth.js              login / signup / verify / reset / me / refresh / logout
      fcm.js               status / register / test-send
  db/
    schema.sql             anvatrix schema, enums, current_tenant_id(), core tables
    rls.sql                RLS enable + FORCE + policies (apply deliberately)
    migrate.js             apply schema.sql  (--rls also applies rls.sql)
    seed.js                first tenant + super_admin (idempotent)
    verify-layout.js       read-only: list schema objects + RLS status
  .env / .env.example      secrets (.env is gitignored)
  firebase-service-account.json   (gitignored)
```

## Setup

```powershell
cd "D:\Apps\Anvatrix AI CRM\backend"
npm install
# .env is already configured for Neon. Verify connectivity (read-only):
npm run verify
```

### Apply schema (state-changing — runs DDL on Neon)

```powershell
npm run migrate        # creates anvatrix schema, enums, core tables
npm run seed           # bootstraps first tenant + super_admin from BOOTSTRAP_* env
# Later, when dedicated DB roles are provisioned:
npm run migrate:rls    # enables Row-Level Security (see db/rls.sql header)
```

### Run

```powershell
npm run dev            # node --watch on PORT (default 3000)
```

Smoke test: `GET http://localhost:3000/health` → `{ "ok": true }`,
`GET http://localhost:3000/fcm/status` → `{ "ok": true }`.

## Endpoints

| Method | Path                     | Auth   | Purpose                                  |
|--------|--------------------------|--------|------------------------------------------|
| GET    | `/health`                | -      | Liveness                                 |
| GET    | `/health/db`             | -      | DB connectivity (read-only)              |
| POST   | `/auth/login`            | -      | Email + password → access + refresh JWT  |
| POST   | `/auth/refresh`          | -      | Rotate refresh token → new access token  |
| POST   | `/auth/logout`           | Bearer | Revoke current refresh token             |
| POST   | `/auth/signup`           | Bearer | Admin/super_admin creates a user         |
| GET    | `/auth/verify?token=`    | -      | HTML landing — set password              |
| POST   | `/auth/verify-confirm`   | -      | Confirm verification                     |
| POST   | `/auth/forgot-password`  | -      | Send reset link                          |
| GET    | `/auth/reset?token=`     | -      | HTML landing — choose password           |
| POST   | `/auth/reset-confirm`    | -      | Confirm reset                            |
| GET    | `/auth/me`               | Bearer | Current user                             |
| GET    | `/fcm/status`            | -      | Firebase Admin SDK init check            |
| POST   | `/fcm/register`          | Bearer | Register a device FCM token              |
| POST   | `/fcm/test-send`         | Bearer | Send a test push (admin only)            |

## Multi-tenancy & RLS

Pool model: one Postgres, `tenant_id` on every tenant-scoped table, isolated by
Row-Level Security. Each tenant request runs in a transaction that sets
`SET LOCAL app.tenant_id` (`middleware/tenantContext.js`); the loud-fail
`current_tenant_id()` function RAISEs if context is missing (never silently
returns zero rows).

**RLS is shipped in `db/rls.sql` and applied deliberately** (`npm run migrate:rls`),
not by the default migrate. It expects a dedicated, non-BYPASSRLS DB role
(`anvatrix_app`). Until that role is provisioned, run with RLS off — auth still
works. See `db/rls.sql` for the provisioning notes and `Finalblueprint.md` §5–§6.

## Security

- `.env` and `firebase-service-account.json` are gitignored — never commit them.
- JWT secrets and SMTP/DB passwords never leave the server; the Flutter app talks
  to this API over HTTPS, never directly to Postgres.
- Pre-launch credential rotation checklist: `PRE_LAUNCH_CHECKLIST.md`.
