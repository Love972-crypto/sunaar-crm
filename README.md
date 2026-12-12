# Sunaar CRM

**CRM + HR in one app, one login.** A multi-company (multi-tenant) platform for Indian businesses:
capture leads from Facebook, Instagram, WhatsApp and websites, follow them up with calls and
messages, and run the team itself — attendance, leave, payroll, assets — from the same place.
Works as a **web app** and an **Android app**, with a Node.js backend.

![Flutter](https://img.shields.io/badge/Flutter-Web_%2B_Android-02569B?logo=flutter&logoColor=white)
![Node.js](https://img.shields.io/badge/Node.js-Express-339933?logo=node.js&logoColor=white)
![PostgreSQL](https://img.shields.io/badge/PostgreSQL-Row--Level_Security-4169E1?logo=postgresql&logoColor=white)
![Kotlin](https://img.shields.io/badge/Kotlin-call_sync-7F52FF?logo=kotlin&logoColor=white)
![Cloudflare R2](https://img.shields.io/badge/Cloudflare-R2_storage-F38020?logo=cloudflare&logoColor=white)

> **Note on secrets.** This is the full source code. Passwords, keys and server addresses were
> replaced with `***REDACTED***` before publishing, and no real `.env` file is included. You must
> supply your own values (see [Setup](#6-run-it-locally)).

---

## Contents

1. [What it does](#1-what-it-does)
2. [Who uses it (roles)](#2-who-uses-it-roles)
3. [Features](#3-features)
4. [How it works](#4-how-it-works)
5. [Tech stack](#5-tech-stack)
6. [Run it locally](#6-run-it-locally)
7. [Configuration (.env)](#7-configuration-env)
8. [Tests and CI](#8-tests-and-ci)
9. [Deploying](#9-deploying)
10. [Folder map](#10-folder-map)
11. [Good to know](#11-good-to-know)

---

## 1. What it does

A typical small business uses one tool for leads, another for WhatsApp, a spreadsheet for
attendance and yet another for payroll. Sunaar CRM puts them together:

1. **Leads arrive automatically** — from Facebook / Instagram lead ads, WhatsApp, website forms,
   other systems (webhooks) or Google Sheets — and are **routed** to the right salesperson.
2. **Salespeople follow up** from the app: call (the Android app records and syncs the call log
   and recordings), WhatsApp, tasks and reminders. Managers see SLA breaches and a coaching queue.
3. **AI agents** can answer customers first and hand over to a human.
4. **The same staff** punch attendance with location, apply for leave, and get payroll and
   payslips calculated with Indian statutory rules (EPF, ESI, PT, TDS, bonus).
5. **Owners** see reports, funnels and productivity for the whole company or one branch.

Every company (tenant) has its own isolated data inside one shared database.

## 2. Who uses it (roles)

| Role | Sees |
|---|---|
| `super_admin` | The company owner (created at sign-up). Everything in the company. |
| `admin` | Selected branches. |
| `manager` | One branch. |
| `team_leader` | Their team. |
| `user` (agent) | Their own and assigned work. |

Data visibility follows the role: **ALL → BRANCHES → BRANCH → TEAM → SELF** (see `rolebase.md`).

Separately, a small **platform team** (`platform_owner`, `platform_admin`, `platform_support`,
`platform_billing`) manages all companies — usage, limits, custom domains, billing — through a
separate login with 2-factor authentication.

## 3. Features

| Area | What you get |
|---|---|
| **Leads & customers** | Lead inbox, pipeline stages, customer detail page, duplicate detection, routing / rotation, rule-based lead scoring, custom fields, tasks & reminders, SLA tracking. |
| **Lead capture** | Meta (Facebook / Instagram) lead ads via webhook, public website lead forms, inbound lead webhooks, two-way Google Sheets sync, CSV / XLSX import wizard (with consent). |
| **WhatsApp** | WhatsApp Cloud API with Embedded Signup, one-to-one chat, templates, broadcasts, delivery status, consent, quiet hours and frequency caps. |
| **Social inbox** | Facebook and Instagram direct messages in one inbox. |
| **AI agents** | Chatbots using your own LLM key (OpenAI-compatible, Anthropic, Gemini or a self-hosted Ollama), with knowledge base, human handover and spend caps. |
| **Calls** | The Android app reads the phone's call log and uploads recordings (resumable), the server converts them for playback; call reports, notes, CSV export, sync-health dashboard, coaching queue, "office SIM" filter. |
| **Attendance** | Punch in / out with location, register, correction requests, shifts with late fines, holidays, automatic closing of forgotten punches. |
| **Field movement** | Out-of-office movement requests, live GPS tracking and route history (Android background service). |
| **Leave** | Leave types, policies, monthly accrual, approvals, balances. |
| **Payroll** | Salary structures, payroll runs, PDF payslips, loans / advances, arrears, **Full & Final settlement**, EPF / ESI / PT / TDS / bonus, state minimum-wage tables. |
| **Organisation** | Branches, departments, designations, reporting hierarchy, bulk employee import, employee documents. |
| **Assets** | Asset register, assignment, requests, recovery (linked to Full & Final), labels, import. |
| **Automations** | "When this happens → do that" rule builder, time triggers, run log. |
| **Webhooks out** | Companies can subscribe their own systems to events; deliveries are signed and logged. |
| **Reports** | Dashboard, lead-source performance, funnel, agent productivity, SLA breaches, saved custom reports, scheduled email reports, HR reports, read-only embeddable reports. |
| **Enterprise** | SAML single sign-on, SCIM user provisioning, IP allow-list, session timeout, white-label (brand colour, custom domain), audit log. |
| **Compliance (India DPDP)** | Data-subject requests, data export, erasure, parental consent, DPA, terms consent, email suppression. |
| **Billing** | Razorpay subscriptions, plan limits, GST invoices (PDF), dunning. |
| **Notifications** | Push (Firebase Cloud Messaging), in-app notification panel, live updates over Server-Sent Events. |
| **Website** | Public landing page, legal pages, sign-up wizard, onboarding tour and drip emails. |

## 4. How it works

```mermaid
flowchart LR
    subgraph Clients
      WEB[Flutter web app]
      AND[Android app<br/>+ Kotlin call &amp; GPS sync]
    end
    subgraph "Backend (Node.js / Express)"
      API[REST API<br/>/v1 /v2 /platform /scim]
      JOBS[31 background sweepers<br/>reminders · SLA · broadcasts · payroll accrual …]
    end
    PG[(PostgreSQL<br/>one DB, Row-Level Security<br/>per company)]
    R2[(Cloudflare R2<br/>recordings · imports · invoices · logos)]
    META[Meta: Lead Ads,<br/>WhatsApp, Instagram]
    PAY[Razorpay]
    FCM[Firebase push]
    LLM[LLM providers]
    MAIL[SMTP / Resend]

    WEB & AND -- HTTPS + JWT --> API
    API -- SSE live updates --> WEB
    API <--> PG
    JOBS <--> PG
    API --> R2
    META -- signed webhooks --> API
    API --> META
    PAY -- webhook --> API
    JOBS --> FCM & MAIL & LLM
```

**One database, many companies.** Every table has a `tenant_id`. For each request the backend
opens a transaction and sets the current company (`set_config('app.tenant_id', …)`); PostgreSQL
**Row-Level Security** then makes it impossible for one company to read another company's rows,
even if application code has a bug. Three database users are used: a restricted runtime user
(RLS enforced), a platform user (for webhooks and the platform team) and the owner (migrations only).

**Logins.** Short-lived access tokens (~15 min) plus rotating refresh tokens (30 days, stored only
as hashes). Company users and platform staff use different secrets, so their tokens can never be
swapped. The Android call-sync and GPS services get their own narrowly scoped tokens.

**Background work.** There is no separate queue server: 31 "sweepers" run inside the API process on
timers (reminders, SLA checks, WhatsApp broadcasts, Meta lead fetch / repair, outbound webhooks,
automations, AI replies, leave accrual, dunning, data retention…). Each can be switched off with
an env variable.

**Secrets at rest.** Tokens a company connects (Meta, WhatsApp, Google) are stored encrypted with
AES-256-GCM.

## 5. Tech stack

| Part | Technology |
|---|---|
| Mobile / web app | Flutter (Dart ≥ 3.12, CI uses Flutter 3.47.1), provider, go_router (~127 routes), dio, shadcn_ui, fl_chart, Google Maps, geolocator, just_audio, Sentry |
| Native Android | Kotlin: call-log observer, recording finder & uploader, foreground GPS service, secure token store |
| Design system | Local Flutter package `packages/anvatrix_ds`, tokens generated from Figma by scripts in `tools/` |
| Backend | Node.js (≥ 20.6), Express 4, zod validation, pino logs, helmet, rate limits, OpenAPI docs, Sentry, OpenTelemetry |
| Database | PostgreSQL (hosted on Neon in production), plain SQL migrations, no ORM |
| Files | Cloudflare R2 (S3 API) with presigned URLs; ffmpeg for call recordings |
| Integrations | Meta Graph API (Lead Ads, WhatsApp Cloud, Instagram), Razorpay, Firebase Cloud Messaging, Google Sheets / Maps, SAML, SCIM, SMTP or Resend, Cloudflare Turnstile |

## 6. Run it locally

### What you need

- **Node.js 20.6+** and npm
- **Flutter** (stable, 3.47 or newer) with Chrome and / or an Android SDK
- **PostgreSQL** (local, or a free Neon database)
- For specific features only: a Firebase project (push), a Cloudflare R2 bucket (files),
  Meta / Razorpay / Google / SMTP keys.

### Backend

```bash
cd backend
npm install
cp ../deploy/hostinger/.env.production.example .env   # then fill in your own values
npm run migrate:all        # creates every table (safe to re-run)
npm run seed               # first company + super_admin (uses BOOTSTRAP_* variables)
npm run seed:platform      # optional: platform owner account
npm run dev                # API on http://localhost:3000  (health: /health)
```

### App

```bash
cd app
touch .env                 # required: pubspec.yaml lists .env as an asset (it can be empty)
flutter pub get
flutter run -d chrome      # web; talks to http://localhost:3000 automatically
# or: flutter run          # Android device / emulator
```

On Windows, `dev.ps1` in the root starts the backend in a new window and then runs the app in Chrome.

Release web build:

```bash
cd app
flutter build web --release --no-web-resources-cdn
```

## 7. Configuration (.env)

The full template is `deploy/hostinger/.env.production.example`. Main groups:

| Group | Variables |
|---|---|
| Server | `NODE_ENV`, `PORT` (3000), `APP_BASE_URL`, `API_BASE_URL`, `CORS_ORIGINS`, `LOG_LEVEL` |
| Database | `DATABASE_URL` (or `PGHOST`, `PGPORT`, `PGDATABASE`, `PGUSER`, `PGPASSWORD`, `PGSSLMODE`), runtime users `ANVATRIX_APP_DB_USER/PASSWORD` and `ANVATRIX_PLATFORM_DB_USER/PASSWORD`, pool sizes |
| Logins | `JWT_SECRET_TENANT`, `JWT_SECRET_PLATFORM`, `JWT_ISSUER`, token lifetimes |
| Encryption | `DB_ENCRYPTION_KEY` — encrypts stored Meta / WhatsApp / Google tokens. **Do not change it later**, or saved connections stop working. |
| Meta | `META_APP_ID`, `META_APP_SECRET`, `META_VERIFY_TOKEN`, login config IDs, `WA_EMBEDDED_SIGNUP_CONFIG_ID`, … |
| Email | `EMAIL_PROVIDER` (`smtp` or `resend`), `SMTP_*` or `RESEND_*`, `MAIL_FROM_NAME`, `MAIL_FROM_EMAIL` |
| Storage | `R2_ACCOUNT_ID`, `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY`, `R2_BUCKET`, `R2_PUBLIC_BUCKET`, `R2_ENDPOINT`, `R2_PUBLIC_BASE_URL` |
| Push | `FIREBASE_SERVICE_ACCOUNT_PATH`, `FIREBASE_PROJECT_ID` |
| Billing | `RAZORPAY_KEY_ID`, `RAZORPAY_KEY_SECRET`, `RAZORPAY_WEBHOOK_SECRET`, `GST_SELLER_*` |
| Google | `GOOGLE_MAPS_API_KEY`, `GOOGLE_OAUTH_CLIENT_ID/SECRET/REDIRECT_URI`, `GOOGLE_PICKER_API_KEY`, … |
| Monitoring | `SENTRY_DSN`, `OTEL_EXPORTER_OTLP_*`, `TRACING_SAMPLE_RATIO` |
| First accounts | `BOOTSTRAP_*` (first company), `PLATFORM_OWNER_*` (platform owner) |
| Feature switches | `AI_AGENTS_ENABLED`, every `*_SWEEPER_ENABLED` / `*_INTERVAL_MS` (all have safe defaults) |

App side: `app/.env` may contain `API_BASE_URL` and `FCM_VAPID_KEY`; the Android build needs
`MAPS_API_KEY` in `app/android/local.properties`.

## 8. Tests and CI

```bash
cd backend && npm test     # ~220 test files (node:test) – needs a real PostgreSQL
cd app && flutter test     # ~290 widget / golden tests
cd app && flutter analyze
npm run gates              # (repo root) design-system and navigation checks
```

GitHub Actions (`.github/workflows/gates.yml`) runs on every push: the design gates, then
`flutter analyze` + `flutter test` for the app and the design-system package. The analyzer is
strict, so style warnings (for example unused imports) fail the build — fix them or relax
`analysis_options.yaml`. A fresh clone also needs an `app/.env` file (see above) for CI to pass.

## 9. Deploying

**Linux VPS (current setup, `deploy/hostinger/`)**

- `server-setup.sh` — prepares a fresh Ubuntu server (Node 20, PM2, nginx, certbot, firewall).
- `deploy.sh` — `git pull` → `npm ci --omit=dev` → `pm2 reload` (process `anvatrix-backend`).
- Migrations are run by hand: take a database snapshot, then `npm run migrate:all`.
- nginx: the API sub-domain proxies to `127.0.0.1:3000`; the web sub-domain serves the Flutter build.
- `deploy-web.sh` builds the Flutter web app on your computer and uploads it to the server.
- Step-by-step (Hinglish) guide: `PUBLISH.md`.

**Render (alternative)** — `render.yaml` describes one always-on Docker service built from
`backend/Dockerfile`, health check `/health`; secrets are entered in the Render dashboard.

**Android release** — signing uses `key.properties` + a keystore (not in the repo); see
`docs/ANDROID-RELEASE-SIGNING.md` and `application.md`.

## 10. Folder map

```
sunaar-crm/
├── app/                      Flutter client (web + Android)
│   ├── lib/core/             router, env, theme, API base
│   ├── lib/pages/            screens (app/…, legal/, landing/, sign-up)
│   ├── lib/services/         API clients
│   ├── lib/state/            ChangeNotifier controllers
│   ├── lib/widgets/          shared widgets
│   ├── android/              Kotlin call-sync, recording upload, GPS service
│   ├── packages/             background-bridge plugin
│   └── test/                 widget and golden tests
├── backend/                  Node.js / Express API
│   ├── src/server.js         entry point (also starts the sweepers)
│   ├── src/routes/           REST endpoints
│   ├── src/services/         business logic, integrations, statutory payroll, LLM adapters
│   ├── src/middleware/       auth, tenant context, scope, plan limits, idempotency, rate limits
│   ├── src/jobs/             background sweepers
│   ├── db/                   schema.sql, rls.sql, ~130 migrations, seeds
│   ├── test/                 backend tests
│   ├── docs/openapi.json     API reference
│   └── postman/, loadtest/, scripts/
├── packages/anvatrix_ds/     design-system package (tokens, components)
├── tools/                    design-token generators and quality gates
├── deploy/hostinger/         VPS scripts, PM2 config, nginx, env template
├── deploy/ollama/            self-hosted LLM setup
├── docs/                     programme docs, AI agents, Android signing, reviews
├── web/                      a committed copy of the built Flutter web app
├── Finalblueprint.md         full product & architecture specification
├── rolebase.md               roles and permissions
├── PUBLISH.md                deployment guide
└── dev.ps1                   one-command local start (Windows)
```

## 11. Good to know

- **Internal name.** Packages, database schema and process names use an internal code name
  (`anvatrix_*`). Renaming them is optional and not needed to run the app.
- **Create `app/.env`** before building the app, even if empty.
- **There is no `backend/.env.example`**; use `deploy/hostinger/.env.production.example`.
- **Row-Level Security needs its own database users** (`db/create-rls-roles.js`, `db/rls.sql`).
  Until they exist everything runs as the owner user, which skips the isolation.
- **Firebase iOS is not configured**; web and Android are the supported targets.
- **Removed before publishing:** real `.env` files, passwords, keys and server addresses
  (shown as `***REDACTED***`). The committed Firebase / Google Maps configuration files are
  public client-side IDs, not secrets — replace them with your own project's files.
