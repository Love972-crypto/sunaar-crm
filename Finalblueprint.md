# Anvatrix AI CRM — Final Blueprint

> **FINAL — locked for Sprint 1. Single source of truth for what we're building, why, and how.**
>
> Owner: **Vipin Panchal** (admin@anvatrix.org)
> Locked: 2026-05-28
> Synthesized from 9 specialist research reports + 8 parallel review agents + product strategy sessions.
>
> Every Phase 1+ sprint planning starts by re-reading this file. Treat as living document — update as decisions evolve, but change requires explicit owner sign-off.

---

## Table of Contents

1. [Vision & Strategy](#1-vision--strategy)
2. [The Product in 1 Page](#2-the-product-in-1-page)
3. [Architecture Overview](#3-architecture-overview)
4. [Tech Stack](#4-tech-stack)
5. [Multi-Tenancy Model](#5-multi-tenancy-model) — JWT shapes (5.4) + Active Roles V1 (5.5) + Platform Roles (5.6)
6. [Complete Data Model](#6-complete-data-model) — schema preamble, RLS loud-fail script, partition defaults, role grants
7. [Core Modules — Module-by-Module Spec](#7-core-modules)
   - 7.1 Auth & Multi-Tenancy · 7.2 Lead Capture · 7.3 Dedup · 7.4 Routing · 7.5 Pipeline · 7.6 Communication
   - 7.7 Phone-Sync Call Tracking · 7.8 Notifications · 7.9 Reports · 7.10 Bulk Import/Export · 7.11 Workflow Automation
   - 7.12 API Idempotency, Rate Limiting & Webhook Reliability · 7.13 HRMS Hierarchy · 7.14 Attendance · 7.15 Subscriptions & Billing
   - 7.16 Leave Management · 7.17 Payroll (Phase 2) · 7.18 Platform Owner & Admin Panel · 7.19 File Storage (R2)
   - 7.20 Firebase Scope (FCM only) · 7.21 Background Jobs & Scheduled Work · 7.22 World-Class Standards · 7.23 Custom Fields
8. [Industry Templates (10 Verticals)](#8-industry-templates)
9. [Subscription Plans & Pricing](#9-subscription-plans--pricing) — includes SLA commitments (9.5)
10. [Compliance & Legal](#10-compliance--legal) — DPDP dual role, children's consent §9
11. [Integrations](#11-integrations)
12. [Security & Operations](#12-security--operations)
13. [Build Phases (Sprint Plan)](#13-build-phases) — Phase 1 W1-14, Phase 2 W15-22, Phase 3 W23-30, Phase 4 W31+
14. [Top 30 Mistakes to Avoid](#14-top-30-mistakes-to-avoid)
15. [Open Decisions](#15-open-decisions) — 35 locked items
16. [Appendix A — Sources](#appendix-a-sources)
17. [Appendix B — File locations](#appendix-b-file-locations)
18. [Appendix C — Tables to add in Sprint 1-7](#appendix-c-missing-tables-added-by-2026-05-28-review)

---

## 30-second TL;DR

- **Product:** Multi-tenant SaaS combining CRM + HRMS + Payroll for Indian SMBs (5-500 employees). Web + Android.
- **Frontend:** Flutter. **Backend:** Node.js + Express. **DB:** Postgres 18 (Neon Singapore, schema `anvatrix`).
- **Auth:** Custom JWT (no Firebase Auth). **Files:** Cloudflare R2 (no MinIO, no S3). **Push:** FCM only (no Firestore, no Firebase Auth, no Firebase Storage).
- **Multi-tenancy:** Pool model + Postgres RLS with FORCE + `SET LOCAL app.tenant_id` per request + loud-fail `current_tenant_id()` function.
- **Roles V1:** 4 active (super_admin, admin, branch_manager, user) + 2 hidden (manager, team_leader) in tenant `users`. Platform users in SEPARATE `platform_users` table with mandatory 2FA, login at `admin.anvatrix.org`.
- **Billing:** Razorpay subscriptions (UPI Autopay primary, card fallback). GST invoices. 7-day trial → paid.
- **Communication:** WhatsApp via 360Dialog primary + AiSensy failover. SMS via MSG91. Email Gmail SMTP (Phase 0) → Resend (post-launch). Push via FCM.
- **V1 industry templates:** Real Estate, Edu-tech, Jewellery, Loan DSA.
- **Compliance:** DPDP Act 2023 (hard deadline May 13, 2027) — dual role (Fiduciary for own users, Processor for tenant data). TRAI 9 PM – 9 AM IST promo block. DLT for SMS. Children's consent (§9) gates Edu-tech go-live.
- **Phase 1 = 14 weeks** to first paying customer. Phase 2 = weeks 15-22. Phase 3 = weeks 23-30. Phase 4 = weeks 31+.

---

# 1. Vision & Strategy

## 1.1 One-line positioning

**"India ke fast-growing teams ke liye unified Workforce + Customer platform — HR (attendance, hierarchy, payroll) AUR CRM (leads, calls, WhatsApp) ek hi product me, ek hi login me."**

### Why combined (HRMS + CRM)

Indian SMBs need BOTH but can't afford 2 separate tools:
- Keka/GreytHR (HR only): ₹150-300/user/mo
- Zoho CRM / TeleCRM (CRM only): ₹500-1500/user/mo
- Combined separately: ₹650-1800/user/mo + 2 logins + duplicate employee data

**Anvatrix combined product:** ₹1,499-2,499/user/mo, single login, unified manager view.
*"Vipin ne 3 days leave liya AUR 5 deals close kiye"* — same screen.

## 1.2 What problem we solve

Indian SMBs (5-500 employees) outgrow Excel/WhatsApp but cannot afford Salesforce ($25-300/user/month USD-billed). They lose 30-40% of leads because:
- Multiple lead sources (WhatsApp, Insta, FB, website, walk-ins) — no unified inbox
- No follow-up tracking — agents forget
- No call recording/logging — managers can't coach
- Birthday/anniversary opportunities missed
- Reports invisible — owner flying blind

## 1.3 Target market

**Primary:** Indian SMB businesses, 5-100 employees, ₹50L-₹50Cr annual revenue.

**Vertical focus (in priority order):**
1. Real Estate brokers/builders
2. Jewellery / retail stores
3. Edu-tech / coaching institutes
4. Loan agents (DSA)
5. Insurance brokers
6. Healthcare clinics
7. Recruitment firms
8. Manufacturing / industrial sales
9. B2B SaaS sales
10. Collection / recovery NBFC

## 1.4 Differentiators (why us, not Zoho/HubSpot/LeadSquared)

| # | Differentiator | Why it matters |
|---|---|---|
| 1 | **WhatsApp-first** | 95% Indian leads come via WhatsApp; competitors treat it as add-on |
| 2 | **Pre-configured industry templates** | Onboarding = pick industry, get pipeline+fields+workflows in 60 seconds |
| 3 | **Phone-sync call tracking** (no virtual numbers) | Zero per-minute cost; works with agents' existing phones |
| 4 | **Indian pricing in INR + GST invoices** | No USD billing surprise; ₹500-2,500/user/month sweet spot |
| 5 | **Hindi/Hinglish UI option** | Agents prefer it; competitors are English-only |
| 6 | **Birthday/Anniversary/Festival baked in** | Universal Indian expectation; competitors don't ship these |
| 7 | **Per-message overage transparent** | No hidden costs; WhatsApp/SMS pass-through priced clearly |
| 8 | **DPDP-compliant from day 1** | Enterprise buyers ask; competitors retrofitting |

## 1.5 Business model

**SaaS subscription**, per-user/month or per-business (depending on tier).
Revenue mix at scale (Y3 target): 80% subscription, 15% comms overage (WhatsApp/SMS pass-through), 5% professional services (custom workflows, white-glove onboarding).

---

# 2. The Product in 1 Page

```
┌──────────────────────────────────────────────────────────────────────┐
│                  ANVATRIX AI CRM (Multi-tenant SaaS)                 │
├──────────────────────────────────────────────────────────────────────┤
│                                                                      │
│  LEAD INBOX           CUSTOMER 360°         WORKFLOWS               │
│  (all sources)   →   (unified profile)  ←  (per-industry           │
│   • WhatsApp         • Personal info        templates)              │
│   • Instagram        • All comms history    • Birthday auto-call   │
│   • FB Lead Ads      • Pipeline stage       • Collection chase     │
│   • Website          • Tasks pending        • Sales follow-up      │
│   • Excel import     • Notes                • Interview reminders  │
│   • Manual entry     • Call recordings                              │
│   • Phone CallLog                                                   │
│                                                                      │
│  ┌─────────────────────────────────────────────────────────────┐    │
│  │ Communication: WhatsApp + SMS + Email + Call (logged)       │    │
│  │ Calling: Phone-sync (built-in recorder + CallLog sync)      │    │
│  │ AI: Lead scoring, follow-up suggestions, call summaries     │    │
│  │ Reports: Funnel, agent productivity, source ROI, SLA breach │    │
│  │ Notifications: FCM push (Android/Web) + in-app feed         │    │
│  └─────────────────────────────────────────────────────────────┘    │
│                                                                      │
└──────────────────────────────────────────────────────────────────────┘
```

**The 10 product layers (HRMS + CRM):**

| # | Layer | What it does | Side |
|---|---|---|---|
| 1 | **Identity & Tenancy** | Multi-company, single tenant per user (auth done) | shared |
| 2 | **Hierarchy** | Company → Branches → Departments → Designations → Employees | HR |
| 3 | **Attendance** | GPS-geofenced punch in/out, shifts, late fines, 2-tier correction workflow | HR |
| 4 | **Lead Inbox** | Sab sources se aaye leads ek inbox me, assigned, status-tracked | CRM |
| 5 | **Customer 360°** | Unified profile — har lead ka full history | CRM |
| 6 | **Pipeline / Stages** | Drag-drop stages (New → Contacted → Qualified → Won/Lost) | CRM |
| 7 | **Communication** | WhatsApp, calls, emails, SMS — all logged on customer profile | CRM |
| 8 | **Workflow Automations** | "Agar lead 3 din me reply nahi kare, auto-call task" type rules | CRM |
| 9 | **Reports & AI** | Daily digest, conversion funnel, AI follow-up suggestions, attendance reports | shared |
| 10 | **Subscription & Billing** | Razorpay self-serve signup, plan management, GST invoicing | shared |

**`is_crm_user` BOOLEAN per employee** — toggle whether an employee sees CRM features OR sirf HR (punch in/out + own profile). Same login. Sales team = ON. Backend staff = OFF.

---

# 3. Architecture Overview

## 3.1 System diagram

```
                          USERS
              (Agents on Android, Admins on Web)
                            │
                            ▼
┌─────────────────────────────────────────────────────────────┐
│              FLUTTER APP (Flutter-built)                    │
│   ├─ LoginPage, HomePage, Customer pages, Reports          │
│   ├─ Native Android: CallLog reader, recording scanner     │
│   ├─ FCM (Firebase Messaging) — receives notifications     │
│   ├─ Local SQLite (Drift) — offline cache + sync queue     │
│   └─ Background sync (WorkManager) — every 15 min          │
└──────────────────────┬──────────────────────────────────────┘
                       │ HTTPS (TLS 1.3) + JWT
                       │
                       ▼
┌─────────────────────────────────────────────────────────────┐
│         NODE.JS + EXPRESS API (Render/Railway/AWS)          │
│   ├─ Auth (JWT custom — already built)                     │
│   ├─ Tenant context middleware (SET LOCAL app.tenant_id)   │
│   ├─ REST + Webhooks                                       │
│   ├─ BullMQ + Redis (queue jobs: notifications, comms)     │
│   └─ Firebase Admin SDK (send FCM)                         │
└──────────────────────┬──────────────────────────────────────┘
                       │
       ┌───────────────┼────────────────┬─────────────────┐
       ▼               ▼                ▼                 ▼
┌──────────────┐ ┌──────────┐ ┌──────────────┐  ┌──────────────┐
│  POSTGRES    │ │  REDIS   │ │ CLOUDFLARE R2│  │  External    │
│ (Neon SG)    │ │  (cache  │ │ (recordings, │  │  Services    │
│              │ │   queue) │ │  PDFs, docs) │  │              │
│ - tenants    │ └──────────┘ └──────────────┘  │ - 360Dialog  │
│ - platform_  │                                │   (WhatsApp  │
│   users      │                                │   primary)   │
│ - users      │                                │ - AiSensy    │
│ - customers  │                                │   (failover) │
│ - calls      │                                │ - MSG91 (SMS)│
│ - files (md) │                                │ - Resend     │
│ - audit_logs │                                │   (Email)    │
│ - RLS on all │                                │ - Firebase   │
│   tenant tbl │                                │   (FCM ONLY) │
└──────────────┘                                └──────────────┘
```

## 3.2 Hosting strategy

| Component | V1 (0-10 tenants) | V2 (50-500 tenants) | V3 (500+ tenants) |
|---|---|---|---|
| **Backend** | Render free → $7/mo (Singapore) | Railway / Render Pro ($25/mo) | AWS ECS Singapore + Mumbai replica |
| **Database** | Neon Launch ($19/mo, Singapore ap-southeast-1) | Neon Scale ($69/mo) | Neon Business ($700/mo) OR AWS RDS Mumbai |
| **Cache/Queue** | Upstash Redis free | Upstash Pro ($10/mo) | AWS ElastiCache |
| **File storage** | Cloudflare R2 ($0.015/GB, zero egress) | Cloudflare R2 + lifecycle rules | R2 + CDN |
| **CDN** | Cloudflare free | Cloudflare Pro | Cloudflare Enterprise |
| **Monitoring** | UptimeRobot + Sentry | Grafana Cloud + Sentry | Grafana Cloud / New Relic |
| **Region** | Singapore (Neon ap-southeast-1) | Singapore + Mumbai replica | Multi-region (Mumbai for RBI/IRDAI tenants) |

> **DATA RESIDENCY NOTE:** Neon's India region does not exist yet — primary DB is Singapore (ap-southeast-1, ~30-40ms latency to India). For RBI/IRDAI-regulated tenants (Loan DSA, Collection NBFC, Insurance), payment data must remain in India per RBI Master Direction on Outsourcing of IT Services (April 2023). For V1, these verticals are **deferred to Phase 2** when a Mumbai-hosted Postgres mirror is provisioned (AWS RDS / Supabase Mumbai). DPDP Act 2023 does NOT mandate India residency for SMB customer data, but DPA contracts must disclose Singapore hosting.

## 3.3 Hard truths about scaling

- **Single Postgres handles you to ~5,000-10,000 tenants** with proper indexing + partitioning
- **First scaling pain at ~500 tenants** — add pgBouncer + read replica
- **Sharding by tenant_id range at 3,000+ tenants** if hot tables grow
- **Indian SMB CRM scale: 100 tenants Y1, 1,000 Y3** — don't over-engineer

---

# 4. Tech Stack

## 4.1 Locked choices

| Layer | Choice | Why |
|---|---|---|
| **Frontend (mobile + web)** | Flutter (Web + Android V1; iOS deferred to Phase 5) | Single codebase; team comfortable; cross-platform |
| **Backend** | Node.js + Express | Already built; team comfortable; ecosystem rich |
| **Database** | Postgres 18 (Neon Singapore) | Multi-tenant RLS, JSONB, full-text search, time-series via partitioning |
| **Schema** | `anvatrix` (NOT `public`) | All app DDL lives in `anvatrix` schema; `public` is deliberately empty |
| **Cache + Queue** | Redis (Upstash) + BullMQ | Battle-tested; works for jobs, rate limiting, real-time counters |
| **File storage** | Cloudflare R2 | Zero egress fees; S3-compatible API; 10GB free tier |
| **Auth** | Custom JWT (HS256, access 15m + refresh 30d) | Already built; no vendor lock; refresh token rotation |
| **Email** | Gmail SMTP (Phase 0 dev) → Resend (post-launch) | Resend: 3k/mo free, modern API, India deliverability |
| **SMS** | MSG91 | Indian DLT-friendly, cheapest API |
| **WhatsApp** | 360Dialog (primary) + AiSensy (failover) | 360Dialog: 0% markup, direct Meta BSP. AiSensy: template approval fallback + redundancy |
| **Push (FCM)** | Firebase Cloud Messaging (push notifications ONLY) | NO Firebase Auth, NO Firestore, NO Storage, NO Functions |
| **AI** | Claude API (Anthropic) | Strong Hinglish handling; consistent JSON output; long-context for call summaries |
| **Analytics** | PostHog (free tier 1M events/mo; consider self-host at scale) | Product analytics |
| **Monitoring** | Sentry + UptimeRobot (V1) → Grafana Cloud (V2+) | Errors + uptime; Datadog only at $5k+ MRR scale |
| **Secrets** | `.env` (dev) → Doppler / AWS Secrets Manager (prod) | NO secrets in git; rotation tracked in `PRE_LAUNCH_CHECKLIST.md` |

## 4.2 Pub.dev packages (Flutter)

| Need | Package | Notes |
|---|---|---|
| Background tasks | `workmanager: ^0.5.x` | Periodic + one-off WorkManager wrapper |
| Permissions | `permission_handler: ^11.x` | All Android permission flows |
| Battery whitelist detection | `disable_battery_optimization: ^1.x` | Critical for India |
| Call log read | `call_log: ^6.x` | Or custom Kotlin channel for production |
| Device info | `device_info_plus: ^11.x` | OEM detection |
| HTTP + retry | `dio: ^5.x` + `dio_smart_retry` | Cert pinning, interceptors |
| FCM | `firebase_messaging: ^15.x` | Push notifications |
| Local DB | `drift: ^2.x` + `sqlcipher_flutter_libs` | Encrypted SQLite |
| Phone parser | `phone_numbers_parser` | E.164 normalization |
| Audio metadata | `audio_metadata_reader` | Duration check on recordings |

## 4.3 npm packages (Node backend)

| Need | Package |
|---|---|
| Web framework | `express` |
| Postgres driver | `pg` + `pg-pool` |
| Query builder (optional) | `kysely` (type-safe SQL) |
| Auth | `jsonwebtoken`, `bcryptjs` |
| Validation | `zod` |
| Firebase Admin | `firebase-admin` |
| WhatsApp (360Dialog SDK) | `axios` (direct HTTP) |
| SMS (MSG91) | `axios` (direct HTTP) |
| Email | `nodemailer` (Phase 0 Gmail SMTP) → `resend` (post-launch) |
| Queue | `bullmq` + `ioredis` |
| Excel/CSV parsing | `exceljs` (xlsx — drop `xlsx` package; has CVE-2023-30533) + `csv-parse` |
| Encoding | `chardet` + `iconv-lite` |
| Phone | `libphonenumber-js` |
| Dates | `date-fns` + `date-fns-tz` |
| Logging | `pino` (request_id middleware mandatory) |
| Tracing | `@sentry/node` |
| Rate limiting | `express-rate-limit` (per-tenant via custom keyGenerator) |
| R2 / S3 client | `@aws-sdk/client-s3` + `@aws-sdk/s3-request-presigner` (v3.x) |
| 2FA TOTP | `otplib` (for platform_users mandatory 2FA) |

---

# 5. Multi-Tenancy Model

## 5.1 Decision: Pool model + RLS

**Single Postgres + `tenant_id` column on every table + Row-Level Security (RLS).**

Why:
- **Cost-efficient** at our scale (0-5,000 tenants)
- **Migrations stay simple** (one DB, atomic)
- **RLS = defense-in-depth** against app-layer mistakes
- **Hybrid escape hatch:** `tenants.isolation_mode` enum lets us move premium customers to dedicated DBs later

## 5.2 RLS pattern (mandatory)

```sql
-- Enable on EVERY tenant-scoped table
ALTER TABLE anvatrix.customers ENABLE ROW LEVEL SECURITY;
ALTER TABLE anvatrix.customers FORCE ROW LEVEL SECURITY;  -- critical

CREATE POLICY tenant_isolation_customers ON anvatrix.customers
  USING (tenant_id = current_setting('app.tenant_id', true)::uuid)
  WITH CHECK (tenant_id = current_setting('app.tenant_id', true)::uuid);
```

## 5.3 Express middleware

```js
async function tenantContext(req, res, next) {
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    await client.query(`SET LOCAL app.tenant_id = $1`, [req.auth.tenant_id]);
    await client.query(`SET LOCAL app.user_id = $1`, [req.auth.user_id]);
    await client.query(`SET LOCAL app.role = $1`, [req.auth.role]);
    req.db = client;
    res.on('finish', async () => {
      try { await client.query('COMMIT'); } catch {}
      client.release();
    });
    next();
  } catch (e) { client.release(); next(e); }
}
```

⚠️ **`SET LOCAL` not `SET`** — pgBouncer transaction pooling multiplexes connections; `SET` leaks tenant context across tenants. This is THE single most common multi-tenant RLS leak.

## 5.4 JWT structure

**Two distinct JWT shapes — tenant tokens and platform tokens — must NEVER be confused.**

### 5.4.1 Tenant JWT (issued by `crm.anvatrix.org` login)

```json
{
  "iss": "https://crmapi.anvatrix.org",
  "aud": "anvatrix-tenant",
  "sub": "user_uuid",
  "tid": "tenant_uuid",
  "bid": "branch_uuid_or_null",
  "rol": "admin",
  "perms": ["customer:read", "customer:write", "lead:assign"],
  "plan": "growth",
  "is_platform_user": false,
  "iat": 1748419200,
  "exp": 1748420100,
  "jti": "token_uuid",
  "ver": 3
}
```

### 5.4.2 Platform JWT (issued by `admin.anvatrix.org` login)

```json
{
  "iss": "https://crmapi.anvatrix.org",
  "aud": "anvatrix-platform",
  "sub": "platform_user_uuid",
  "rol": "platform_owner",
  "is_platform_user": true,
  "mfa_verified": true,
  "impersonating_tid": null,
  "iat": 1748419200,
  "exp": 1748420100,
  "jti": "token_uuid",
  "ver": 1
}
```

### 5.4.3 Locked rules

- **Algorithm:** HS256 with `JWT_SECRET` (256-bit random hex, in `.env`)
- **Separate secrets per audience:** `JWT_SECRET_TENANT` ≠ `JWT_SECRET_PLATFORM` — prevents token confusion attacks
- **Access token TTL:** 15 minutes
- **Refresh token TTL:** 30 days, rotating, SHA-256 hashed in DB (`refresh_tokens` table), one-time use, parent-token chain for reuse detection
- **`ver`** matches `users.token_version` / `platform_users.token_version` — bump to invalidate all of that user's tokens (logout-everywhere, password change, suspend)
- **Verifier rule:** tenant routes MUST reject `aud != "anvatrix-tenant"`; platform routes MUST reject `aud != "anvatrix-platform"`. No middleware shortcut.
- **Impersonation:** when `is_platform_user=true` and `impersonating_tid` is set, the request is logged in `platform_audit_log` BEFORE serving any data, and a banner is rendered in the UI.

### 5.4.4 Refresh token table

```sql
CREATE TABLE anvatrix.refresh_tokens (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       UUID REFERENCES anvatrix.tenants(id),  -- NULL for platform tokens
  user_id         UUID NOT NULL,                          -- FK validated at insert time per user_type
  user_type       TEXT NOT NULL CHECK (user_type IN ('tenant','platform')),
  token_hash      TEXT NOT NULL UNIQUE,                   -- SHA-256 of plaintext refresh token
  parent_token_id UUID REFERENCES anvatrix.refresh_tokens(id),
  issued_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
  expires_at      TIMESTAMPTZ NOT NULL,
  revoked_at      TIMESTAMPTZ,
  revoked_reason  TEXT,
  user_agent      TEXT,
  ip              INET
);
CREATE INDEX ix_rt_user_active ON anvatrix.refresh_tokens(user_id, user_type) WHERE revoked_at IS NULL;
CREATE INDEX ix_rt_expiry      ON anvatrix.refresh_tokens(expires_at)         WHERE revoked_at IS NULL;
```

## 5.5 Active roles (V1)

| Role | Scope | Purpose | V1 Status |
|---|---|---|---|
| `super_admin` | tenant | Tenant owner (typically company founder) — full CRM + HR + billing access | ✅ ACTIVE |
| `admin` | tenant | Operations head — full CRM + HR access except billing | ✅ ACTIVE |
| `branch_manager` | tenant + branch | Multi-branch oversight, attendance approvals, branch reports | ✅ ACTIVE |
| `user` | tenant + assigned-to | Agent / employee — sees own leads, own attendance, own tasks | ✅ ACTIVE |
| `manager` | tenant | Reserved for V3 multi-layer org charts | 🚫 HIDDEN |
| `team_leader` | tenant | Reserved for V3 multi-layer org charts | 🚫 HIDDEN |

The `user_role` enum declares all 6 values for schema stability, but V1 UI/middleware only renders and permits the 4 ACTIVE roles. The 2 HIDDEN roles unlock in Phase 3 with the multi-layer reporting hierarchy.

## 5.6 Platform roles (separate `platform_users` table)

| Role | Purpose |
|---|---|
| `platform_owner` | Vipin Panchal — full control, 1-2 max |
| `platform_admin` | Manage tenants, plans, billing operations |
| `platform_support` | Read-only customer support access (impersonation logged) |
| `platform_billing` | Billing/finance-only view (invoices, comp grants, GST reports) |

Platform users live in a SEPARATE `platform_users` table, NEVER mixed with tenant `users`. Mandatory 2FA. Login URL `admin.anvatrix.org`. See §7.18 for full spec.

---

# 6. Complete Data Model

> **Critical contract for every transactional migration file:**
>
> ```sql
> BEGIN;
> SET LOCAL search_path = anvatrix, public;
>
> -- idempotent, schema-qualified DDL/DML here
>
> COMMIT;
> ```
>
> Schema creation, extensions, and DB roles belong to the base bootstrap
> (`backend/db/schema.sql`), not every additive migration. A PostgreSQL command that
> cannot run in a transaction is not accepted into `migrate:all`; use a transactional
> design or an explicit owner-approved maintenance procedure outside the normal chain.
> Every migration is registered in `backend/db/migrate-all.js`, converges from
> fresh/partial/current state, becomes a true no-op once correct, and ships with exact
> `backend/db/check-migrations.js` probes. The owner applies the chain with
> `cd backend && npm run migrate:all`; agents never execute DB-writing migrations.
>
> **Conventions applied to every table in §6.2:**
> - Schema-qualified: `CREATE TABLE anvatrix.<name>`
> - UUID PK: `id UUID PRIMARY KEY DEFAULT gen_random_uuid()` (NOT `gen_random_uuid()`)
> - Audit cols: `created_at TIMESTAMPTZ NOT NULL DEFAULT now()`, `updated_at TIMESTAMPTZ NOT NULL DEFAULT now()`, `deleted_at TIMESTAMPTZ` (soft delete)
> - Money: `BIGINT paise` (NOT `INTEGER` — INT overflows at ₹2.1 crore; NOT `DECIMAL` — float rounding bugs)
> - Tenant FK: every tenant-scoped table has `tenant_id UUID NOT NULL REFERENCES anvatrix.tenants(id)`
> - Unique constraints: composite with `tenant_id` (e.g., `UNIQUE (tenant_id, email)`)
> - Soft-delete + unique: partial unique INDEXES `WHERE deleted_at IS NULL`
> - FK ON DELETE: default to `RESTRICT` for `tenant_id`; `SET NULL` or `RESTRICT` for joins; reserve `CASCADE` for tight parent-child only (e.g., correction → record)

## 6.1 Enums

```sql
CREATE TYPE tenant_plan        AS ENUM ('free','starter','growth','enterprise','comp');
CREATE TYPE tenant_status      AS ENUM ('trial','active','past_due','suspended','expired','archived','deleted');
CREATE TYPE isolation_mode     AS ENUM ('pool','silo');
CREATE TYPE user_role          AS ENUM ('super_admin','admin','branch_manager','manager','team_leader','user');  -- 4 ACTIVE in V1, manager+team_leader hidden until Phase 3
CREATE TYPE platform_role      AS ENUM ('platform_owner','platform_admin','platform_support','platform_billing');
CREATE TYPE partner_type       AS ENUM ('employee','partner');
CREATE TYPE marital_status     AS ENUM ('single','married','divorced','widowed','unknown');
CREATE TYPE task_status        AS ENUM ('pending','in_progress','completed','cancelled');
CREATE TYPE task_type          AS ENUM ('call','meeting','whatsapp','email','sms','site_visit','demo','other');
CREATE TYPE comm_type          AS ENUM ('call','sms','whatsapp','email','meeting','note');
CREATE TYPE comm_direction     AS ENUM ('inbound','outbound','internal');
CREATE TYPE comm_status        AS ENUM ('queued','sent','delivered','read','failed','received');
CREATE TYPE call_direction     AS ENUM ('incoming','outgoing','missed','rejected','blocked','answered_externally');
CREATE TYPE consent_channel    AS ENUM ('whatsapp_promo','whatsapp_txn','sms_promo','sms_txn','email_promo','email_txn','call');
```

## 6.2 Core tables (abbreviated — full DDL in `db/schema.sql`)

```sql
-- TENANTS
CREATE TABLE tenants (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  slug            CITEXT UNIQUE NOT NULL CHECK (slug ~ '^[a-z0-9][a-z0-9-]{2,62}$'),
  name            TEXT NOT NULL,
  plan            tenant_plan NOT NULL DEFAULT 'free',
  industry        TEXT,  -- 'real_estate','jewellery','edutech',...
  status          tenant_status NOT NULL DEFAULT 'trial',
  isolation_mode  isolation_mode NOT NULL DEFAULT 'pool',
  settings        JSONB NOT NULL DEFAULT '{}'::jsonb,
  billing_email   CITEXT NOT NULL,
  trial_ends_at   TIMESTAMPTZ,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  deleted_at      TIMESTAMPTZ
);

-- BRANCHES (per-tenant offices/locations with GPS for attendance)
CREATE TABLE branches (
  id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id         UUID NOT NULL REFERENCES tenants(id),
  name              TEXT NOT NULL,
  address           TEXT,
  city              TEXT,
  state             TEXT,
  pincode           TEXT,
  manager_user_id   UUID,
  -- Geofence for attendance punch in/out
  latitude          NUMERIC(10,7),
  longitude         NUMERIC(10,7),
  geofence_radius_m INTEGER NOT NULL DEFAULT 100,  -- configurable per-branch
  timezone          TEXT NOT NULL DEFAULT 'Asia/Kolkata',
  is_active         BOOLEAN NOT NULL DEFAULT TRUE,
  created_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, name)
);
CREATE INDEX ix_branches_tenant ON branches(tenant_id) WHERE is_active;

-- DEPARTMENTS (per-branch)
CREATE TABLE departments (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   UUID NOT NULL REFERENCES tenants(id),
  branch_id   UUID NOT NULL REFERENCES branches(id) ON DELETE CASCADE,
  name        TEXT NOT NULL,  -- 'Sales', 'HR', 'Operations', 'Finance', ...
  head_user_id UUID,
  is_active   BOOLEAN NOT NULL DEFAULT TRUE,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (branch_id, name)
);

-- DESIGNATIONS (per-department)
CREATE TABLE designations (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       UUID NOT NULL REFERENCES tenants(id),
  department_id   UUID NOT NULL REFERENCES departments(id) ON DELETE CASCADE,
  name            TEXT NOT NULL,  -- 'Telecaller', 'Team Lead', 'Manager', 'Counsellor', ...
  level           INTEGER,        -- 1=junior, 5=senior (for hierarchy sorting)
  is_active       BOOLEAN NOT NULL DEFAULT TRUE,
  UNIQUE (department_id, name)
);

-- SHIFTS (per-tenant, attached to employees)
CREATE TABLE shifts (
  id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id         UUID NOT NULL REFERENCES tenants(id),
  name              TEXT NOT NULL,  -- 'Morning 10-8', 'Night 8-6', 'Flexi'
  start_time        TIME NOT NULL,  -- 10:00:00
  end_time          TIME NOT NULL,  -- 20:00:00 (overnight handled)
  break_minutes     INTEGER DEFAULT 60,
  late_grace_min    INTEGER DEFAULT 15,  -- grace period before "late"
  late_fine_per_min NUMERIC(10,2) DEFAULT 0,
  half_day_after_late_min  INTEGER DEFAULT 60,   -- 60 min late = half day
  absent_after_late_min    INTEGER DEFAULT 240,  -- 4 hrs late = absent
  weekly_off_days   INTEGER[] DEFAULT '{0}',  -- ISO weekday (0=Sun)
  created_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, name)
);

-- ATTENDANCE RECORDS (one row per employee per day)
CREATE TABLE attendance_records (
  id                BIGSERIAL PRIMARY KEY,
  tenant_id         UUID NOT NULL REFERENCES tenants(id),
  user_id           UUID NOT NULL REFERENCES users(id),
  branch_id         UUID NOT NULL REFERENCES branches(id),
  shift_id          UUID REFERENCES shifts(id),
  attendance_date   DATE NOT NULL,
  
  -- Punch in
  punch_in_at       TIMESTAMPTZ,
  punch_in_lat      NUMERIC(10,7),
  punch_in_lng      NUMERIC(10,7),
  punch_in_distance_m INTEGER,         -- distance from branch geofence center
  punch_in_within_geofence BOOLEAN,
  punch_in_device_id TEXT,
  punch_in_ip       INET,
  
  -- Punch out
  punch_out_at      TIMESTAMPTZ,
  punch_out_lat     NUMERIC(10,7),
  punch_out_lng     NUMERIC(10,7),
  punch_out_distance_m INTEGER,
  punch_out_within_geofence BOOLEAN,
  
  -- Computed
  status            TEXT NOT NULL DEFAULT 'present',  -- present|absent|half_day|leave|holiday|weekly_off
  worked_minutes    INTEGER DEFAULT 0,
  late_minutes      INTEGER DEFAULT 0,
  late_fine_amount  NUMERIC(10,2) DEFAULT 0,
  overtime_minutes  INTEGER DEFAULT 0,
  
  -- Audit
  is_corrected      BOOLEAN NOT NULL DEFAULT FALSE,
  corrected_by      UUID,
  corrected_at      TIMESTAMPTZ,
  notes             TEXT,
  
  created_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (user_id, attendance_date)
);
CREATE INDEX ix_att_tenant_date     ON attendance_records(tenant_id, attendance_date DESC);
CREATE INDEX ix_att_tenant_user     ON attendance_records(tenant_id, user_id, attendance_date DESC);
CREATE INDEX ix_att_tenant_branch   ON attendance_records(tenant_id, branch_id, attendance_date DESC);
CREATE INDEX ix_att_tenant_status   ON attendance_records(tenant_id, status, attendance_date DESC);

-- ATTENDANCE CORRECTION REQUESTS (2-tier approval workflow)
CREATE TABLE attendance_corrections (
  id                    UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id             UUID NOT NULL REFERENCES tenants(id),
  attendance_record_id  BIGINT NOT NULL REFERENCES attendance_records(id) ON DELETE CASCADE,
  requested_by_user_id  UUID NOT NULL REFERENCES users(id),
  
  -- What's being requested
  requested_punch_in_at  TIMESTAMPTZ,
  requested_punch_out_at TIMESTAMPTZ,
  requested_status       TEXT,           -- 'present', 'half_day' etc.
  reason                 TEXT NOT NULL,
  attachment_url         TEXT,           -- optional photo of issue
  
  -- Tier 1: Branch Admin
  branch_admin_status    TEXT NOT NULL DEFAULT 'pending',   -- pending|approved|rejected
  branch_admin_user_id   UUID,
  branch_admin_note      TEXT,
  branch_admin_at        TIMESTAMPTZ,
  
  -- Tier 2: Company Admin
  company_admin_status   TEXT NOT NULL DEFAULT 'pending',   -- pending|approved|rejected
  company_admin_user_id  UUID,
  company_admin_note     TEXT,
  company_admin_at       TIMESTAMPTZ,
  
  -- Final state
  final_status           TEXT NOT NULL DEFAULT 'pending',   -- pending|approved|rejected
  applied_at             TIMESTAMPTZ,                       -- when the actual correction was applied
  
  created_at             TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at             TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX ix_acr_tenant_status   ON attendance_corrections(tenant_id, final_status);
CREATE INDEX ix_acr_user            ON attendance_corrections(requested_by_user_id, created_at DESC);
CREATE INDEX ix_acr_branch_pending  ON attendance_corrections(tenant_id, branch_admin_status) WHERE branch_admin_status='pending';
CREATE INDEX ix_acr_company_pending ON attendance_corrections(tenant_id, company_admin_status) WHERE company_admin_status='pending';

-- USERS / EMPLOYEES (unified — users ARE employees with HR + CRM roles)
CREATE TABLE users (
  id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id         UUID NOT NULL REFERENCES tenants(id),
  
  -- HR hierarchy
  branch_id         UUID REFERENCES branches(id) ON DELETE SET NULL,
  department_id    UUID REFERENCES departments(id) ON DELETE SET NULL,
  designation_id   UUID REFERENCES designations(id) ON DELETE SET NULL,
  reporting_to_user_id UUID REFERENCES users(id) ON DELETE SET NULL,
  shift_id         UUID REFERENCES shifts(id) ON DELETE SET NULL,
  
  -- Role
  role              user_role NOT NULL DEFAULT 'user',
  
  -- Personal
  name              VARCHAR(120) NOT NULL,
  mobile            VARCHAR(20) NOT NULL,
  email             CITEXT NOT NULL,
  password_hash     TEXT NOT NULL,
  
  -- Employment
  emp_code          VARCHAR(50),         -- required for employees, not partners/super_admin
  partner_type      partner_type,
  date_of_joining   DATE,
  date_of_leaving   DATE,
  
  -- CRM toggle
  is_crm_user       BOOLEAN NOT NULL DEFAULT FALSE,  -- does this user see CRM features?
  
  -- Auth
  is_email_verified BOOLEAN NOT NULL DEFAULT FALSE,
  token_version     INTEGER NOT NULL DEFAULT 1,
  is_active         BOOLEAN NOT NULL DEFAULT TRUE,
  last_login_at     TIMESTAMPTZ,
  
  -- CRM routing (only used if is_crm_user = true)
  routing_weight    INTEGER NOT NULL DEFAULT 1,
  availability      TEXT NOT NULL DEFAULT 'available',
  skills            TEXT[],
  
  created_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, email),
  UNIQUE (tenant_id, mobile),
  UNIQUE (tenant_id, emp_code) DEFERRABLE INITIALLY DEFERRED
);
CREATE INDEX ix_users_tenant_branch   ON users(tenant_id, branch_id) WHERE is_active;
CREATE INDEX ix_users_tenant_dept     ON users(tenant_id, department_id) WHERE is_active;
CREATE INDEX ix_users_tenant_crm      ON users(tenant_id, is_crm_user) WHERE is_active;

-- CUSTOMERS / LEADS (unified — leads ARE customers at lifecycle_stage='lead')
CREATE TABLE customers (
  id                   UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id            UUID NOT NULL REFERENCES tenants(id),
  branch_id            UUID REFERENCES branches(id) ON DELETE SET NULL,
  assigned_agent_id    UUID REFERENCES users(id) ON DELETE SET NULL,
  
  -- Identity (normalized)
  name                 TEXT NOT NULL,
  first_name           TEXT,
  last_name            TEXT,
  phone_e164           TEXT,     -- canonical E.164
  phone_type           TEXT,     -- MOBILE | FIXED_LINE
  phone_alt_e164       TEXT,
  email                CITEXT,
  email_normalized     TEXT,     -- lowercase, gmail-dot-stripped
  
  -- Personal
  dob                  DATE,
  doa                  DATE,
  marital_status       marital_status DEFAULT 'unknown',
  gender               TEXT,
  language_pref        TEXT,     -- 'hi','en','ta','te','mr','bn',...
  
  -- Address
  city                 TEXT,
  state                TEXT,
  pincode              TEXT,
  country              TEXT DEFAULT 'India',
  
  -- CRM
  pipeline_id          UUID,
  stage_id             UUID,
  stage_entered_at     TIMESTAMPTZ,
  lifecycle_stage      TEXT NOT NULL DEFAULT 'lead',
  temperature          TEXT,     -- 'cold','warm','hot'
  score_current        INTEGER DEFAULT 0,
  tags                 TEXT[] DEFAULT '{}',
  notes                TEXT,
  
  -- Lifecycle timestamps
  first_contacted_at   TIMESTAMPTZ,
  last_contacted_at    TIMESTAMPTZ,
  last_engaged_at      TIMESTAMPTZ,
  next_follow_up_at    TIMESTAMPTZ,
  
  -- Deal info (once won)
  deal_value           NUMERIC(15,2),
  won_at               TIMESTAMPTZ,
  lost_at              TIMESTAMPTZ,
  lost_reason          TEXT,
  
  -- Compliance
  consent_whatsapp_promo BOOLEAN DEFAULT FALSE,
  consent_whatsapp_txn   BOOLEAN DEFAULT TRUE,
  consent_sms_promo      BOOLEAN DEFAULT FALSE,
  consent_sms_txn        BOOLEAN DEFAULT TRUE,
  consent_email_promo    BOOLEAN DEFAULT FALSE,
  consent_email_txn      BOOLEAN DEFAULT TRUE,
  consent_call           BOOLEAN DEFAULT TRUE,
  do_not_contact         BOOLEAN DEFAULT FALSE,
  consent_source         TEXT,
  consent_logged_at      TIMESTAMPTZ,
  
  -- Per-tenant flexibility
  custom_fields        JSONB NOT NULL DEFAULT '{}'::jsonb,
  
  -- Audit
  created_by           UUID REFERENCES users(id) ON DELETE SET NULL,
  created_at           TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at           TIMESTAMPTZ NOT NULL DEFAULT now(),
  deleted_at           TIMESTAMPTZ
);
CREATE UNIQUE INDEX ux_cust_tenant_phone ON customers (tenant_id, phone_e164)
  WHERE phone_e164 IS NOT NULL AND deleted_at IS NULL;

-- LEAD SOURCES (one customer → many sources)
CREATE TABLE customer_sources (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       UUID NOT NULL,
  customer_id     UUID NOT NULL REFERENCES customers(id) ON DELETE CASCADE,
  source          TEXT NOT NULL,  -- 'whatsapp','instagram_dm','fb_lead_ads','website_form','excel_import','manual','phone_call','referral'
  source_subtype  TEXT,
  campaign_id     TEXT,
  utm_source      TEXT,
  utm_medium      TEXT,
  utm_campaign    TEXT,
  referrer_url    TEXT,
  is_first_touch  BOOLEAN DEFAULT false,
  is_last_touch   BOOLEAN DEFAULT false,
  captured_at     TIMESTAMPTZ NOT NULL,
  metadata        JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at      TIMESTAMPTZ DEFAULT now()
);

-- PIPELINES + STAGES
CREATE TABLE pipelines (
  id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id         UUID NOT NULL REFERENCES tenants(id),
  name              TEXT NOT NULL,
  is_default        BOOLEAN NOT NULL DEFAULT FALSE,
  industry_template TEXT,
  UNIQUE (tenant_id, name)
);

CREATE TABLE pipeline_stages (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       UUID NOT NULL,
  pipeline_id     UUID NOT NULL REFERENCES pipelines(id) ON DELETE CASCADE,
  name            TEXT NOT NULL,
  position        INTEGER NOT NULL,
  stage_type      TEXT NOT NULL,  -- 'open','won','lost','nurture'
  color           TEXT,
  probability     INTEGER,        -- 0..100 for forecasting
  sla_minutes     INTEGER,        -- max dwell time before alert
  required_fields TEXT[],         -- fields required to enter
  UNIQUE (pipeline_id, position)
);

-- STAGE TRANSITIONS (history)
CREATE TABLE customer_stage_transitions (
  id             BIGSERIAL PRIMARY KEY,
  tenant_id      UUID NOT NULL,
  customer_id    UUID NOT NULL,
  from_stage_id  UUID,
  to_stage_id    UUID,
  duration_ms    BIGINT,
  changed_by     UUID,
  reason         TEXT,
  changed_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- TASKS / REMINDERS
CREATE TABLE tasks (
  id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id           UUID NOT NULL,
  assigned_to_user_id UUID REFERENCES users(id) ON DELETE SET NULL,
  customer_id         UUID REFERENCES customers(id) ON DELETE CASCADE,
  due_at              TIMESTAMPTZ,
  status              task_status NOT NULL DEFAULT 'pending',
  type                task_type,
  title               TEXT NOT NULL,
  description         TEXT,
  completed_at        TIMESTAMPTZ,
  created_by          UUID,
  created_at          TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- COMMUNICATIONS (WhatsApp, SMS, Email, Notes — call entries separate)
CREATE TABLE customer_communications (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       UUID NOT NULL,
  customer_id     UUID NOT NULL REFERENCES customers(id) ON DELETE CASCADE,
  user_id         UUID REFERENCES users(id) ON DELETE SET NULL,
  channel         comm_type NOT NULL,
  direction       comm_direction NOT NULL,
  content         TEXT,
  subject         TEXT,
  attachments     JSONB DEFAULT '[]',
  metadata        JSONB DEFAULT '{}',
  status          comm_status NOT NULL DEFAULT 'queued',
  external_id     TEXT,           -- BSP/SMS/Email provider message ID
  template_name   TEXT,
  cost_paise      INTEGER,        -- billable cost stored as paise
  error_code      TEXT,
  thread_id       UUID,
  created_at      TIMESTAMPTZ DEFAULT now()
) PARTITION BY RANGE (created_at);  -- monthly partitions

-- CALL LOGS (from phone sync — separate from communications for query perf)
CREATE TABLE call_logs (
  id                BIGSERIAL PRIMARY KEY,
  tenant_id         UUID NOT NULL,
  agent_user_id     UUID REFERENCES users(id),
  customer_id       UUID REFERENCES customers(id),
  phone_e164        TEXT NOT NULL,
  direction         call_direction NOT NULL,
  duration_sec      INTEGER NOT NULL DEFAULT 0,
  call_started_at   TIMESTAMPTZ NOT NULL,
  device_install_id TEXT,         -- our app's UUID per install (stable)
  device_call_id    TEXT,         -- sha256 dedup key
  sim_slot          INTEGER,
  carrier_hint      TEXT,
  cached_name       TEXT,         -- contact name at time of call
  is_spam_suspected BOOLEAN DEFAULT FALSE,
  recording_id      BIGINT,
  synced_at         TIMESTAMPTZ DEFAULT now(),
  UNIQUE (tenant_id, agent_user_id, device_install_id, device_call_id)
);

-- CALL RECORDINGS (audio file references, 6-month retention)
CREATE TABLE call_recordings (
  id              BIGSERIAL PRIMARY KEY,
  tenant_id       UUID NOT NULL,
  file_url        TEXT NOT NULL,     -- s3://bucket/tenant_id/yyyy/mm/file.amr
  file_size_bytes BIGINT NOT NULL,
  duration_sec    INTEGER NOT NULL,
  mime_type       TEXT NOT NULL,
  recorded_at     TIMESTAMPTZ NOT NULL,
  uploaded_at     TIMESTAMPTZ DEFAULT now(),
  expires_at      TIMESTAMPTZ NOT NULL  -- recorded_at + 6 months
);

-- DEVICE TOKENS (FCM)
CREATE TABLE device_tokens (
  id              BIGSERIAL PRIMARY KEY,
  tenant_id       UUID NOT NULL,
  user_id         UUID NOT NULL REFERENCES users(id),
  fcm_token       TEXT UNIQUE NOT NULL,
  device_id       TEXT NOT NULL,
  platform        TEXT NOT NULL,        -- 'android','ios','web'
  app_version     TEXT,
  locale          TEXT DEFAULT 'en',
  timezone        TEXT DEFAULT 'Asia/Kolkata',
  registered_at   TIMESTAMPTZ DEFAULT now(),
  last_seen_at    TIMESTAMPTZ DEFAULT now(),
  is_active       BOOLEAN DEFAULT TRUE
);

-- IN-APP NOTIFICATIONS
CREATE TABLE notifications (
  id              BIGSERIAL PRIMARY KEY,
  tenant_id       UUID NOT NULL,
  user_id         UUID NOT NULL,
  event_type      TEXT NOT NULL,
  title           TEXT NOT NULL,
  body            TEXT,
  deep_link       TEXT,
  payload         JSONB,
  priority        TEXT NOT NULL,        -- 'HIGH','MED','LOW'
  read_at         TIMESTAMPTZ,
  created_at      TIMESTAMPTZ DEFAULT now(),
  expires_at      TIMESTAMPTZ DEFAULT now() + INTERVAL '30 days'
);

-- AUDIT LOG (append-only, partitioned monthly)
CREATE TABLE audit_logs (
  id           BIGSERIAL,
  tenant_id    UUID NOT NULL,
  user_id      UUID,
  action       TEXT NOT NULL,
  target_table TEXT NOT NULL,
  target_id    UUID,
  before       JSONB,
  after        JSONB,
  ip           INET,
  user_agent   TEXT,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (created_at, id)
) PARTITION BY RANGE (created_at);

-- IMPORT RUNS (bulk import tracking)
CREATE TABLE import_runs (
  id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id           UUID NOT NULL,
  initiated_by        UUID,
  source_filename     TEXT,
  source_file_url     TEXT,
  rows_total          INTEGER,
  rows_processed      INTEGER DEFAULT 0,
  rows_imported       INTEGER DEFAULT 0,
  rows_updated        INTEGER DEFAULT 0,
  rows_skipped        INTEGER DEFAULT 0,
  rows_errored        INTEGER DEFAULT 0,
  duplicate_strategy  TEXT,
  status              TEXT NOT NULL DEFAULT 'queued',
  error_report_url    TEXT,
  started_at          TIMESTAMPTZ,
  completed_at        TIMESTAMPTZ,
  undo_available_until TIMESTAMPTZ
);

-- WORKFLOW AUTOMATIONS (Phase 3+)
CREATE TABLE automations (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id    UUID NOT NULL,
  name         TEXT NOT NULL,
  enabled      BOOLEAN DEFAULT TRUE,
  trigger      JSONB NOT NULL,   -- {event_type, conditions}
  actions      JSONB NOT NULL,   -- [{type, params}]
  priority     INTEGER DEFAULT 100,
  created_by   UUID,
  created_at   TIMESTAMPTZ DEFAULT now()
);
```

## 6.3 Indexing strategy

**Cardinal rule:** `tenant_id` is the first column of every composite index on tenant-scoped tables.

```sql
-- Customers (most queried)
CREATE INDEX ix_cust_tenant_assigned ON customers(tenant_id, assigned_agent_id)
  WHERE deleted_at IS NULL;
CREATE INDEX ix_cust_tenant_stage    ON customers(tenant_id, stage_id)
  WHERE deleted_at IS NULL;
CREATE INDEX ix_cust_tenant_followup ON customers(tenant_id, next_follow_up_at)
  WHERE deleted_at IS NULL AND next_follow_up_at IS NOT NULL;
CREATE INDEX ix_cust_tenant_created  ON customers(tenant_id, created_at DESC);
CREATE INDEX ix_cust_custom_fields_gin ON customers
  USING GIN (tenant_id, custom_fields jsonb_path_ops);
CREATE INDEX ix_cust_tags_gin ON customers USING GIN (tenant_id, tags);
CREATE INDEX ix_cust_name_trgm ON customers USING GIN (tenant_id, name gin_trgm_ops);

-- Calls (high write volume)
CREATE INDEX ix_calls_tenant_customer ON call_logs(tenant_id, customer_id, call_started_at DESC);
CREATE INDEX ix_calls_tenant_agent    ON call_logs(tenant_id, agent_user_id, call_started_at DESC);

-- Communications (PARTITIONED by month, BRIN on created_at)
-- Tasks
CREATE INDEX ix_tasks_tenant_assignee ON tasks(tenant_id, assigned_to_user_id, status, due_at);
```

## 6.4 RLS enable script (LOUD-FAIL pattern)

**Critical:** the policy uses a wrapper function that RAISES when `app.tenant_id` is unset, instead of silently returning zero rows. A silent-empty-result is the worst possible debugging UX.

```sql
-- Loud-fail tenant resolver — RAISE if context not set, never silently filter to zero.
CREATE OR REPLACE FUNCTION anvatrix.current_tenant_id()
RETURNS uuid LANGUAGE plpgsql STABLE AS $$
DECLARE v text := current_setting('app.tenant_id', true);
BEGIN
  IF v IS NULL OR v = '' THEN
    RAISE EXCEPTION 'anvatrix.current_tenant_id: app.tenant_id not set; missing SET LOCAL before query'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN v::uuid;
END $$;

-- Apply RLS to EVERY tenant-scoped table (idempotent: safe to re-run).
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY[
    -- HRMS
    'branches','departments','designations','shifts','shift_assignments',
    'holidays','leave_types','leave_balances','leave_requests',
    'attendance_records','attendance_corrections',
    -- Users + tenants users-of-tenant
    'users','user_devices','tenant_invitations','notification_preferences',
    -- CRM
    'customers','customer_sources','customer_stage_history',
    'pipelines','pipeline_stages','customer_stage_transitions','tasks',
    -- Communications
    'customer_communications','call_logs','call_recordings',
    'device_tokens','notifications','tenant_dlt_config',
    -- Files + audits (tenant-scoped audit only; platform_audit_log is separate)
    'files','file_access_log','audit_logs','import_runs','automations',
    -- Billing
    'tenant_subscriptions','billing_invoices','invoice_line_items',
    'invoice_counters','payments','gst_credit_notes','gst_settings',
    -- World-class
    'idempotency_keys','tenant_webhooks','webhook_deliveries',
    'tenant_health_scores','tenant_custom_field_definitions',
    'refresh_tokens','login_attempts','password_reset_tokens',
    'email_verification_tokens','dpdp_delete_requests',
    'tenant_api_keys','tenant_onboarding_progress'
  ] LOOP
    EXECUTE format('ALTER TABLE anvatrix.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('ALTER TABLE anvatrix.%I FORCE  ROW LEVEL SECURITY', t);
    EXECUTE format('DROP POLICY IF EXISTS tenant_iso_%I ON anvatrix.%I', t, t);
    EXECUTE format($f$CREATE POLICY tenant_iso_%I ON anvatrix.%I FOR ALL TO anvatrix_app
        USING (tenant_id = anvatrix.current_tenant_id())
        WITH CHECK (tenant_id = anvatrix.current_tenant_id())$f$, t, t);
  END LOOP;
END $$;

-- Platform-level tables — RLS NOT enabled (queried by platform_users via BYPASSRLS role
-- OR via impersonation middleware which sets app.tenant_id for tenant-scoped reads):
--   tenants, platform_users, platform_audit_log, plans (subscription_plans),
--   feature_flags, industry_templates, gst_state_codes (lookup), state_minimum_wages
```

### 6.5 Role grants

```sql
-- App role (used by all tenant requests, subject to RLS)
GRANT USAGE ON SCHEMA anvatrix TO anvatrix_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA anvatrix TO anvatrix_app;
ALTER DEFAULT PRIVILEGES IN SCHEMA anvatrix
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO anvatrix_app;
GRANT EXECUTE ON FUNCTION anvatrix.current_tenant_id() TO anvatrix_app;

-- Platform role (BYPASSRLS; used ONLY by platform_users endpoints — see §7.18.5 isolation
-- guarantees. Must NEVER be used by tenant request handlers.)
GRANT USAGE ON SCHEMA anvatrix TO anvatrix_platform_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA anvatrix TO anvatrix_platform_app;
```

### 6.6 Partition defaults (mandatory — otherwise first INSERT crashes)

```sql
-- Audit logs: monthly partitions + default catch-all
CREATE TABLE anvatrix.audit_logs_default
  PARTITION OF anvatrix.audit_logs DEFAULT;
-- (Rolling monthly partitions managed by pg_cron job or external scheduler.)

-- Customer communications: same pattern
CREATE TABLE anvatrix.customer_communications_default
  PARTITION OF anvatrix.customer_communications DEFAULT;
```

---

# 7. Core Modules

## 7.1 Module: Auth & Multi-Tenancy

**Status:** Phase 0 — single-tenant skeleton shipped. Phase 1 = multi-tenancy refactor.

### 7.1.1 Phase 0 — what's actually done

- Custom JWT (Node + Postgres + bcrypt) for tenant users (single-tenant, no `tid` claim yet)
- Email verification flow + password reset (link-based, no OTP yet)
- 6 `user_role` enum values declared (super_admin, admin, branch_manager, manager, team_leader, user) — **4 ACTIVE in V1 UI**, manager+team_leader hidden until Phase 3
- Role-based emp_code/partner_type logic
- One bootstrap user: Vipin Panchal as super_admin

### 7.1.2 Phase 1 Sprint 1 — multi-tenant refactor (extend)

- Add `tenant_id` column to `users` + every tenant-scoped table
- Create `tenants`, `branches`, `platform_users`, `platform_audit_log` tables
- Refactor tenant JWT to shape in §5.4.1 (`tid`, `bid`, `rol`, `perms`, `plan`, `is_platform_user`, `ver`)
- Refactor platform JWT to shape in §5.4.2 — separate secret, audience, verifier
- Add Express middleware for `SET LOCAL app.tenant_id` (see §5.3)
- RLS enable script (see §6.4) — loud-fail via `current_tenant_id()` function
- Migrate existing Vipin Panchal user to `platform_users.platform_owner` (NOT tenant `users.super_admin`)

### 7.1.3 Device & FCM token registration (was missing — added)

- `POST /auth/login` accepts `fcm_token`, `device_install_id`, `platform` in the body alongside credentials
- On login success, upsert into `user_devices` table with `(user_id, device_install_id) UNIQUE`
- On FCM token rotation (Google may reissue tokens for the same device), `PATCH /devices/me/fcm-token` updates the row
- On `POST /auth/logout`, mark device as inactive (`is_active = false`); on token reuse detection, revoke all devices via `users.token_version++`
- Multi-device per user supported by V1 (one row per `device_install_id`)

### 7.1.4 Password reset (link + optional OTP)

- Default: secure link sent via Resend (Phase 0 Gmail SMTP), 30-min TTL, one-time use, hashed in `password_reset_tokens` table
- Optional: SMS OTP via MSG91 (DLT-registered transactional template) — flag per-tenant (`tenants.reset_method = 'link'|'otp'|'both'`)
- OTP TTL: 5 min, 6-digit numeric, max 3 attempts, rate-limited per mobile (5/hour)
- Email verify: same `email_verification_tokens` table with `purpose = 'verify_email'` filter

### 7.1.5 Self-serve signup with industry template

```
POST /auth/signup (rate-limited 5/hour/IP)
1. email + mobile + password + company_name + industry_key
2. Server: create tenant (status='trial', trial_ends_at = now() + 7 days), super_admin user, send verification email + SMS OTP
3. Email verify (link click) OR Mobile OTP verify → tenant.is_email_verified = true
4. Industry template applied: pipelines, default fields, default workflows, sample data seeded
5. Bootstrap-grade: redirect to /onboarding (wizard: invite team → upload leads → first follow-up)
```

Self-serve signup ships in Phase 1 Sprint 8 after Razorpay (Sprint 7) so checkout works.

### 7.1.6 Login rate limiting

- `express-rate-limit` with custom keyGenerator: `${ip}:${identifier}` for `/auth/login`
- 5 attempts / 15 min per (IP + identifier) combo before lockout
- All attempts (success + fail) logged to `login_attempts` table for forensics + brute-force detection
- 2FA enforcement: `platform_users` MUST have `totp_enabled = true` to receive a session JWT; setup-mode token issued for first-time TOTP enrollment

## 7.2 Module: Lead Capture & Sources

**Sources to support (in priority order for Phase 1-2):**

| Source | Phase | Integration |
|---|---|---|
| Manual entry | 1 | Forms |
| Excel/CSV bulk upload | 1 | Phase 1 must-have |
| Website form embed | 2 | Embeddable JS snippet → webhook |
| WhatsApp inbound | 2 | 360Dialog webhook |
| Phone call inbound (from CallLog sync) | 2 | Auto-create lead if number unknown |
| Facebook Lead Ads | 3 | Meta webhook |
| Google Sheets sync | 3 | Sheets API + scheduled sync |
| Instagram DMs | 3 | Meta Graph API |
| 99acres / Magicbricks / Housing.com | 3 | Per-portal webhooks (real estate) |
| IndiaMART / TradeIndia | 3 | Per-portal webhooks (manufacturing) |
| Naukri / LinkedIn | 4 | Per-portal (recruitment) |
| Practo / Lybrate | 4 | Per-portal (healthcare) |
| Generic webhook (Zapier-compatible) | 3 | POST /webhook/leads/{tenant_slug} |
| ERP REST connector | 4 | Configurable |

**Phone normalization (mandatory at every ingest point):**

```js
function normalizePhone(raw, defaultRegion = 'IN') {
  if (!raw) return null;
  let cleaned = String(raw).replace(/[^\d+]/g, '');
  if (cleaned.startsWith('00')) cleaned = '+' + cleaned.slice(2);
  if (/^0\d{10}$/.test(cleaned)) cleaned = cleaned.slice(1);  // strip STD 0
  if (/^\d+\.0$/.test(cleaned)) cleaned = cleaned.replace(/\.0$/, '');  // Excel artifact
  
  const parsed = parsePhoneNumberFromString(cleaned, defaultRegion);
  if (!parsed || !parsed.isValid()) return null;
  if (parsed.getType() === 'TOLL_FREE') return null;  // reject 1800/1860
  
  return {
    e164: parsed.number,        // +919876543210
    type: parsed.getType(),     // MOBILE | FIXED_LINE
    is_mobile: ['MOBILE','FIXED_LINE_OR_MOBILE'].includes(parsed.getType())
  };
}
```

## 7.3 Module: Lead Lifecycle & Deduplication

### Match tiers

| Tier | Condition | Action |
|---|---|---|
| **Tier 1: Hard** | Same tenant + same phone_e164 | Auto-merge |
| **Tier 2: Strong** | Same tenant + same email AND (fuzzy name ≥ 0.85 OR same company) | Auto-merge, log `auto_merge_email` |
| **Tier 3: Soft** | Same email only, OR fuzzy name ≥ 0.92 + same city | Queue for agent review |
| **Tier 4: Weak** | Same name + same city, no contact match | Show as "similar leads" warning |

### Same-day re-engagement vs new lead

- **< 24h** → new touch on existing customer, append to `customer_sources`
- **24h – 30d** → merge to existing, reset `last_engaged_at`, trigger re-engagement automation
- **30d – 180d** → merge but mark `lifecycle_stage='re_engaged'`, optionally reassign
- **> 180d** → tenant-configurable (default: still merge, flag as `re_opened_after_dormancy`)

### Race condition handling

`UNIQUE (tenant_id, phone_e164)` constraint at DB layer. Whoever wins the insert keeps it; the other catches the unique-violation and falls into "existing customer found" branch.

## 7.4 Module: Routing

**Strategies to ship (priority order):**

1. **Round-robin** — simplest, atomically updated `rr_cursor` per rule
2. **Manager-claim / Grab-from-pool** — leads land in unassigned pool, agents click "take"
3. **Round-robin weighted** — `users.routing_weight` controls share
4. **Territory** — city/pincode → agent
5. **Skill-based** — `users.skills[]` match against lead attributes
6. **Source-based** — WhatsApp → agent_x, Instagram → agent_y
7. **Load-balanced** — assign to agent with fewest open leads
8. **Re-routing when agent unavailable** — sick/leave/after-hours fallback

### Atomic claim-from-pool pattern

```sql
UPDATE customers
SET assigned_agent_id = $1, claimed_at = now()
WHERE id = $2 AND assigned_agent_id IS NULL
RETURNING id;
-- 0 rows back = lead already taken, show "already claimed" to UI
```

## 7.5 Module: Pipeline & Stages

**Per-industry templates seed default pipelines** (see Industry Templates section).

**Stage transition rules:**
- Forward: allowed by default
- Skip forward: gated by `pipeline_stages.allow_skip`
- Backward: always allowed but requires `reason`, audit-logged
- Won/Lost: terminal, require `deal_value` / `lost_reason`
- Required fields: enforced at API layer, return structured 422

**Lost reason vocabulary** (per tenant, defaults):
`price`, `competitor`, `timing`, `no_budget`, `not_qualified`, `no_response`, `duplicate`, `wrong_number`, `other`.

**Stage aging** (materialized view, refreshed every 5 min):
- `fresh` (<1d) | `normal` (<7d) | `aging` (<14d) | `stale` (>14d)

## 7.6 Module: Communication Layer

### WhatsApp (via 360Dialog primary + AiSensy failover)

**Cost (Meta India per-message rates — verify against Meta's current rate card; last verified 2025-04):**
- Marketing: ₹0.7846/msg (FBA accounts; older accounts ₹0.8631 — rate card config-driven, not hardcoded)
- Utility: ₹0.115/msg
- Authentication: ₹0.1955/msg (separate Auth tier — NOT same as Utility)
- Service (in-window free-form): FREE
- Free-form reply in 24h customer service window: FREE

> ⚠️ Meta moved from conversation-based to per-message billing in July 2025. Rates change per region/category. Store the rate card in `whatsapp_rate_card` table with effective dates, not as hardcoded constants.

**Template management:**
- Submit via BSP API → Meta review (24-48 hr, ~30-40% first-pass rejection per Meta 2025 figures)
- Categories: Marketing | Utility | Authentication | Service
- Multi-language: each language = separate template entity
- Quality rating: HIGH → MEDIUM → LOW → **PAUSED** (track via webhook)

**360Dialog integration shape (locked):**
- Base URL: `https://waba-v2.360dialog.io/messages`
- Auth header: `D360-API-KEY: <tenant-specific>`
- Webhook URL pattern (we expose): `https://crmapi.anvatrix.org/v1/webhooks/whatsapp/360dialog/{tenant_id}`
- Inbound HMAC verification: `D360-Signature` header against tenant's webhook secret

**AiSensy failover trigger:**
- 360Dialog returns 5xx OR `>5s` response for 3 consecutive sends → automatically flip tenant's active BSP key to AiSensy for 15 min
- After 15 min: probe 360Dialog with a synthetic Service-tier send; if ok, flip back
- Failover events logged to `bsp_failover_log` for ops visibility
- AiSensy's role is **redundancy + template approval fallback** (some templates approved on AiSensy but rejected on 360Dialog and vice versa), NOT primary onboarding

**🔁 Update (2026-06-17 / Day 80 follow-up) — Meta Cloud API DIRECT added as a third provider:** in practice the product now connects via **Meta Cloud API directly** (own Meta App + Tech-Provider path — **no BSP monthly fee**, full control), stored as `wa_active_bsp='cloud_api'` in `tenant_comms_config` (Phone number ID + WABA ID + AES-256-GCM-encrypted System User token, webhook verify token, and Meta App Secret). 360Dialog + AiSensy remain in code only for legacy/fallback tenants; a `cloud_api` tenant sends to `https://graph.facebook.com/<ver>/<phone_number_id>/messages` with `Authorization: Bearer <token>` and bypasses the BSP failover breaker. **Settings → "Connect WhatsApp"** is the V1 concierge connect UI; admins paste Phone number ID, WABA ID, permanent token, webhook verify token, and App Secret. Cloud API inbound/receive is now wired at `GET/POST /v1/webhooks/whatsapp/cloud/:tenantId` with Meta `X-Hub-Signature-256`; Cloud template submission goes direct to Meta Graph `/message_templates`. **Self-serve embedded signup is V2** (pending Meta App Review `whatsapp_business_management`+`whatsapp_business_messaging` + Tech Provider verification). See `docs/SESSION-HANDOFF.md` §0.47–§0.48.

**Conversation model:**
```
Inbound msg → 24-hour Service Window opens (FREE outbound free-form)
  ├─ Free-form reply: FREE
  ├─ Utility template in-window: FREE
  └─ Marketing template in-window: PAID

Window expires → outbound REQUIRES template + charged per category
```

UI must show "Free window expires in 4h 32m" countdown. After expiry, compose box → template-picker only.

### SMS (via MSG91)

**Mandatory DLT registration** for every tenant:
1. Entity registration on DLT portal (Jio Trueconnect easiest)
2. Header (Sender ID) registration: 6-char alphanumeric, per category
3. Template registration: every variant pre-approved
4. PE-TM binding chain

**Compliance:**
- **9 PM – 9 AM IST**: no promotional sends (TRAI rule; server-side block)
- DND/NCPR scrub: automatic via DLT route
- Header categories: promotional (`-P`), transactional (`-T`), service (`-S`), implicit service (`-I`), government (`-G`) — May 2025 mandate (5 suffixes total)
- Header length: 3-6 chars depending on operator (Jio 6, Vi/Airtel/BSNL 3-6) — UI must NOT hardcode 6

**Cost:** ~₹0.15/transactional, ~₹0.22/promotional, ~₹0.13/OTP

### Email (Resend → AWS SES)

**Phase 1 (0-50k emails/day):** Resend
**Phase 2 (50k+/day):** AWS SES

**Domain setup:**
- `txn.anvatrix.org` — transactional (receipts, OTP, system mail)
- `mail.anvatrix.org` — marketing
- SPF + DKIM (2048-bit, rotate 6 months) + DMARC

### Communication log schema

Single `customer_communications` table with `channel`, `direction`, `content`, `status`, `external_id`, `metadata` JSONB. Partitioned monthly.

### Pre-send compliance gate (non-bypassable)

```js
function canSend(customer, channel, messageType) {
  if (customer.do_not_contact) return REJECT('do_not_contact');
  if (messageType === 'promo' && !customer[`consent_${channel}_promo`]) 
    return REJECT('no_promo_consent');
  if (channel === 'sms' && messageType === 'promo') {
    if (isInIndianNightHours()) return REJECT('trai_night_window');
    if (!hasDLTTemplate) return REJECT('no_dlt_template');
  }
  if (channel === 'whatsapp' && !isInServiceWindow(customer) && !templateId)
    return REJECT('whatsapp_window_expired');
  return ALLOW;
}
```

## 7.7 Module: Phone-Sync Call Tracking

**Status:** Plan locked, build in Phase 2.

### Architecture

```
Android Phone (sales agent)
   ├─ Built-in OEM recorder writes audio file
   ├─ Android CallLog ContentProvider has call entry
   │
   ├─ Anvatrix app (background WorkManager, every 15 min):
   │     1. Read CallLog (since last_synced)
   │     2. Scan OEM-specific recording folders
   │     3. Correlate by timestamp + duration
   │     4. Stage files to app-private dir (atomic)
   │     5. POST /sync/call-logs (batch of 100)
   │     6. POST /sync/recordings (multipart, file by file)
   │     7. Advance sync cursor
   │
   └─ Foreground service during initial backfill / manual sync

Backend Node + Postgres
   ├─ Upserts call_logs by (tenant_id, agent_user_id, device_install_id, device_call_id)
   ├─ Uploads recording to S3/R2, saves file_url + expires_at (recorded_at + 6mo)
   ├─ Matches customer by phone_e164 (auto-create lead if unknown)
   ├─ Triggers notifications (missed call alert)
   └─ Daily cron: DELETE expired recordings (file + DB row)
```

### OEM file paths (Phase 2 implementation)

```dart
const pathsByOem = {
  OemFamily.xiaomi: [
    '/storage/emulated/0/MIUI/sound_recorder/call_rec',
    '/storage/emulated/0/Recordings/Call',
    '/storage/emulated/0/MIUI/sound_recorder',
  ],
  OemFamily.samsung: [
    '/storage/emulated/0/Recordings/Call',
    '/storage/emulated/0/Sounds/Voices',
  ],
  OemFamily.realme: [
    '/storage/emulated/0/Recordings/Phone Recordings',
    '/storage/emulated/0/Music/Recordings',
    '/storage/emulated/0/MyRecorder/PhoneRecord',
  ],
  OemFamily.oneplus: ['/storage/emulated/0/Recordings/Call'],
  OemFamily.vivo: ['/storage/emulated/0/Record/Call', '/storage/emulated/0/Record'],
  OemFamily.iqoo: ['/storage/emulated/0/Record/Call'],
  OemFamily.oppo: [
    '/storage/emulated/0/Music/Recordings',
    '/storage/emulated/0/Recordings',
    '/storage/emulated/0/CallRecord',
  ],
  OemFamily.motorola: ['/storage/emulated/0/Recordings/Call'],
  // Pixel & Nothing: empty — metadata-only sync (no filesystem access)
};
```

### Realistic coverage

**Best-case filesystem-scan coverage: ~58% of Indian Android devices.**
**Realistic (after Play Store gates + denials): 35-45% for recordings.**
**CallLog metadata: ~95% (one permission grant works everywhere).**

### Permission flow (in order)

1. `READ_CALL_LOG` + `READ_PHONE_STATE` + `READ_PHONE_NUMBERS`
2. `READ_MEDIA_AUDIO` (API 33+) or `READ_EXTERNAL_STORAGE` (≤32)
3. `MANAGE_EXTERNAL_STORAGE` (only if step 2 yields nothing)
4. `POST_NOTIFICATIONS` (API 33+)
5. `FOREGROUND_SERVICE` + `foregroundServiceType="dataSync"`

### Non-recorder phone policy (Pixel, Nothing, stock Android)

**Decision: Log-only mode (B).** Recordings optional, call logs always.

### Storage cost projection

- 1 min AMR = ~500KB; M4A = ~950KB
- 100 agents × 50 calls/day × 5 min avg = 62-150 MB/day/agent
- 6-month retention = ~11 TB total for 100 agents
- Cloudflare R2: $15/TB-mo = ~$165/mo at 100 agents
- **Plan recording cap per agent per day** (e.g., 30 min/agent/day Starter, ₹0.10/min beyond)

## 7.8 Module: Notifications

### Event taxonomy (17 events)

| Event | Priority | Channels | Default Roles |
|---|---|---|---|
| `lead.assigned` | HIGH | push + in-app | agent |
| `call.missed` | HIGH | push + in-app | agent |
| `task.due_now` | HIGH | push + in-app | all |
| `task.overdue` | HIGH | push + in-app + email | assignee + manager |
| `whatsapp.reply` | HIGH | push + in-app | conversation owner |
| `sla.breach` | HIGH | push + email | manager, admin |
| `lead.temp_hot` | HIGH | push + in-app | owner |
| `customer.birthday` | MED | push + in-app (9am IST) | owner |
| `customer.anniversary` | MED | push + in-app (9am IST) | owner |
| `task.due_1h` | MED | push + in-app | assignee |
| `lead.bulk_assigned` (≥3) | MED | push + in-app | agent |
| `deal.won` | MED | push + in-app | tenant-wide |
| `note.mention` | MED | push + in-app | mentioned user |
| `followup.reminder` | MED | push + in-app | owner |
| `target.milestone` | LOW | push + in-app | user + manager |
| `email.bounce` | LOW | in-app | sender |
| `daily.digest` (8:30 IST) | LOW | push | all |

### Quiet hours / DND

- Default: 21:00–07:00 IST quiet for non-critical
- Critical override: `sla.breach`, `task.overdue` bypass
- DND timer: `dnd_until` (mute 1 hour); `vacation_until` (bulk)
- Per-event opt-out via `user_notification_prefs`

### Android channels (created on app start)

| Channel ID | Importance |
|---|---|
| `leads_high` | HIGH |
| `calls_high` | HIGH |
| `tasks` | DEFAULT |
| `messages` | HIGH |
| `occasions` | LOW |
| `digest` | MIN |
| `alerts` | HIGH |

### Deep linking

Format: `anvatrix://lead/{{id}}`, `anvatrix://customer/{{id}}/calls`, `anvatrix://home`

Routes requiring auth: stash in `appState.pendingDeepLink`, replay after login.

## 7.9 Module: Reports & Dashboards

**Phase 1 (basic):**
- Lead counts by stage
- Recent activity feed
- Tasks due today

**Phase 2 (per-industry):**
- Funnel: Inquiry → Won
- Agent productivity (calls/visits/conversions)
- Source ROI (cost per conversion)
- SLA breach %

**Phase 3 (advanced):**
- Cohort analysis (won customers by source/month)
- Pipeline forecast (probability-weighted)
- Time-to-close by stage
- Custom dashboard builder

**Phase 4 (AI):**
- AI follow-up suggestions
- Call summarization (Hindi STT via Whisper)
- Sentiment analysis on calls
- Lead scoring (ML)

## 7.10 Module: Bulk Import/Export

### Import flow (wizard)

```
Step 1: Upload file (.xlsx primary, .csv, .xls fallback)
Step 2: File type + encoding detection
        - chardet for encoding (UTF-8 / CP1252 detect)
        - file-type MIME sniff
        - Sheet selection if multi-sheet
Step 3: Column mapping
        - Auto-detect (header alias library: Naam→name, Mobile No→phone_e164, etc.)
        - User confirmation
        - Save template for reuse
Step 4: Date format confirmation (mandatory)
        - DD/MM (recommended for India) vs MM/DD vs YYYY-MM-DD
Step 5: Validation preview
        - Show all errors upfront ("47 rows have errors")
        - Download error CSV
Step 6: Duplicate strategy choice
        - Skip / Update / Overwrite / Create new / Merge
Step 7: Commit (sync or background job per size)
        - ≤500 rows: sync
        - 501-5,000: sync with batched insert
        - 5,000-50,000: background BullMQ
        - 50,000-500,000: chunked S3 upload + COPY FROM STDIN
Step 8: Post-import report + Undo (within 24h)
```

### Phone parsing — Excel-specific defensive code

```js
function parsePhoneFromExcel(raw) {
  let s = String(raw).trim();
  if (/^\d+\.0$/.test(s)) s = s.replace(/\.0$/, '');       // Excel-as-number
  if (/\d+(\.\d+)?[eE][+-]?\d+/.test(s))                   // Scientific
    s = Number(s).toFixed(0);
  return normalizePhone(s);
}
```

### Date format detection algorithm

For each date column, scan all values:
1. If any day part > 12 → MUST be DD/MM
2. If any value in MM/DD interpretation has month > 12 → DD/MM
3. If unambiguous (all day & month ≤ 12) → **ASK USER** (don't guess)
4. ISO YYYY-MM-DD → unambiguous

### Export options

- CSV (smallest, fastest)
- Excel .xlsx (Indian users want this for pivot tables)
- JSON / NDJSON (API integration)
- Streaming for large exports
- DPDP data portability: separate endpoint `/dpdp/portability` returns all data tied to a Data Principal

### Common Indian gotchas

| Gotcha | Mitigation |
|---|---|
| Excel strips leading zeros from phones | Treat phone columns as text; re-add `+91` |
| Excel scientific notation on long numbers | Detect `[eE]+` pre-coerce; warn user |
| `03/04/2026` ambiguity | Mandatory user confirmation |
| CP1252 garbles Devanagari names | Detect encoding; reject CP1252 if Hindi patterns |
| Hidden sheets / pivot caches | List all sheets; default to largest non-empty |
| Multiple phones in one cell | Split on `,;/` or `\bor\b` |
| Trailing `.0` artifact | Regex strip `\.0$` |
| Mixed date formats in same column | Validate each row; flag rows that don't fit |
| CSV injection on export | Prefix `=+-@` with `'` |
| Marketing list buys | Mandatory DPDP consent prompt before import |

## 7.11 Module: Workflow Automation (Phase 3)

### Architecture

```
Trigger (event):
  customer.created, customer.stage_changed, customer.message_received,
  customer.idle_for_minutes, customer.birthday_today, customer.sla_breach
       │
       ▼
Filter (JSONLogic / safe DSL — no raw code from tenants):
  { "and": [
    {"==": [{"var":"source"}, "whatsapp"]},
    {">":  [{"var":"score"}, 50]}
  ]}
       │
       ▼
Actions (idempotent, retried):
  assign_round_robin, send_whatsapp_template, create_task,
  add_to_pipeline, update_field, webhook, notify
```

### Examples

- "New WhatsApp lead → round-robin assign → welcome template → 4h follow-up task"
- "Lead untouched 24h → notify assigned agent + manager + lower temperature by 5"
- "Customer birthday → call task + WhatsApp greeting"
- "Stage = Site Visit Done for 3 days → auto-task: collect feedback"
- "Score crosses 70 → flag as hot + notify manager"

### Implementation

- Event bus: Postgres `LISTEN/NOTIFY` (V1, payload-limit 8000B → send `(rule_id, event_id)` and re-fetch) → Kafka (V3+)
- Rule store: Postgres rows with `enabled`, `priority`, `dedupe_key`
- Time-based triggers (`idle_for_minutes`, `birthday_today`) via per-minute cron scanning, NOT LISTEN/NOTIFY
- Per-tenant rate limit (100 automation executions/min/tenant, configurable) — prevent runaway loops
- `automation_runs` table for debugging

## 7.12 Module: API Idempotency, Rate Limiting & Webhook Reliability

### 7.12.1 Idempotency keys (Stripe pattern)

**Contract:** every POST/PATCH/DELETE may carry an `Idempotency-Key` header (UUID v4 or 64-char string). Required on these endpoints (V1):

- `POST /v1/customers`, `POST /v1/leads`, `POST /v1/deals`
- `POST /v1/payments/*`, `POST /v1/subscriptions/*`
- `POST /v1/payroll/run`, `POST /v1/payroll/disburse`
- `POST /v1/imports/start`
- `POST /v1/webhooks/test`
- `POST /v1/files/upload-url`

```sql
CREATE TABLE anvatrix.idempotency_keys (
  tenant_id      UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  key            TEXT NOT NULL,
  endpoint       TEXT NOT NULL,
  request_hash   TEXT NOT NULL,                 -- SHA-256 of method+path+body
  status         TEXT NOT NULL CHECK (status IN ('pending','completed','failed')),
  response_code  INTEGER,
  response_body  JSONB,                          -- replayed on duplicate
  locked_at      TIMESTAMPTZ,                    -- row-level lock for race-safe insert
  created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
  expires_at     TIMESTAMPTZ NOT NULL DEFAULT now() + INTERVAL '24 hours',
  PRIMARY KEY (tenant_id, key)
);
CREATE INDEX ix_idem_expiry ON anvatrix.idempotency_keys(expires_at);
```

**Race-safe middleware (Stripe pattern — fixes the `findOne-then-insert` race):**

```js
async function idempotency(req, res, next) {
  const key = req.header('Idempotency-Key');
  if (!key) return next();
  const tenantId = req.auth.tenant_id;
  const reqHash = sha256(req.method + req.path + JSON.stringify(req.body));

  // Race-safe: INSERT with ON CONFLICT acts as a row-lock advisory.
  const insert = await req.db.query(`
    INSERT INTO anvatrix.idempotency_keys
      (tenant_id, key, endpoint, request_hash, status)
    VALUES ($1, $2, $3, $4, 'pending')
    ON CONFLICT (tenant_id, key) DO NOTHING
    RETURNING *`, [tenantId, key, req.path, reqHash]);

  if (insert.rowCount === 0) {
    // Duplicate — fetch existing record
    const { rows } = await req.db.query(`
      SELECT * FROM anvatrix.idempotency_keys
      WHERE tenant_id=$1 AND key=$2`, [tenantId, key]);
    const existing = rows[0];
    if (existing.request_hash !== reqHash) {
      return res.status(422).json({ error: 'idempotency_key_reused_with_different_body' });
    }
    if (existing.status === 'completed') {
      return res.status(existing.response_code).json(existing.response_body);
    }
    if (existing.status === 'pending') {
      return res.status(409).json({ error: 'request_in_progress' });
    }
  }

  // First-time insert — process the request, then store result
  const origJson = res.json.bind(res);
  res.json = async (body) => {
    await req.db.query(`
      UPDATE anvatrix.idempotency_keys
      SET status='completed', response_code=$1, response_body=$2
      WHERE tenant_id=$3 AND key=$4`,
      [res.statusCode, body, tenantId, key]);
    return origJson(body);
  };
  next();
}
```

**Cleanup:** nightly cron `DELETE FROM anvatrix.idempotency_keys WHERE expires_at < NOW()`.

### 7.12.2 Per-tenant rate limiting (token bucket)

- Plan-stamped limits: Free 60 req/min, Starter 300/min, Growth 1,000/min, Enterprise 5,000/min
- ~~Implementation: Redis token bucket with `tenant:${tid}:${endpoint_class}` key~~
- **SUPERSEDED (Day 204, 2026-07-03 — pending Vipin sign-off):** production is a deliberately SINGLE PM2 fork (`instances:1` is load-bearing) and the realtime spine is code-only, so V1 ships NO Redis. Shipped instead: in-process Map+TTL+explicit-invalidate caches (planRateCache Day 67, whiteLabel Day 186, planCache Day 204) + express-rate-limit MemoryStore. The Redis/rate-limit-redis swap remains the documented upgrade path ONLY when a 2nd app instance is introduced — each cache module's header names that trigger.
- Endpoint classes: `auth`, `read`, `write`, `bulk`, `report`
- Response on exceed: `429` with `Retry-After: <seconds>` and `X-RateLimit-Remaining: 0`
- Per-tenant + global anti-abuse: if any tenant exceeds 10× their plan limit in 5 min, auto-page on-call
- Audit-log every 429 in `audit_logs` for noisy-neighbor reports (§12.4)

### 7.12.3 Outbound webhook reliability

See §7.22.4 for the full webhook system; the idempotency contract here means tenants can safely retry without double-execution.

## 7.13 Module: HRMS Hierarchy

### Concept

```
Tenant (Company)
  └── Branches (with GPS location + geofence radius)
       └── Departments (Sales, HR, Operations, ...)
            └── Designations (Telecaller, Manager, ...)
                 └── Employees (users with role + is_crm_user flag)
                      └── Shift (Morning, Night, Flexi)
```

### Role mapping

| Role | Scope | Default Capabilities |
|---|---|---|
| `super_admin` (Owner) | Company-wide | Everything including billing |
| `admin` (Company Admin) | Company-wide | Everything EXCEPT billing (rights given by owner) |
| `branch_manager` (Branch Admin) | One branch | Manage that branch's employees + attendance + branch CRM |
| `manager` (Department Head) | One department | Manage department employees + leads in dept |
| `team_leader` | Sub-team | Sub-team view + assign |
| `user` (Employee) | Self | Own profile + own attendance + (if `is_crm_user`) assigned leads |

**V1 active in UI:** super_admin (Owner), admin (Company Admin), branch_manager (Branch Admin), user (Employee). Hidden: manager, team_leader (Phase 3 unlock).

### Multi-role membership

Employee can be configured as:
- HR-only (e.g., production floor worker, accountant)
- CRM-only (e.g., outsourced caller without HR record)
- Both (most common — telecaller, sales agent)

Toggled via `users.is_crm_user` boolean.

## 7.14 Module: Attendance Management

### Punch in/out flow

```
1. Employee opens app at branch
       ↓
2. App requests location permission (one-time)
       ↓
3. AttendancePunchPage shows:
   - Today's shift: "Morning 10AM-8PM"
   - Branch: "Pune HQ"
   - Status: "Not punched in"
   - Distance from branch: "47m (within 100m geofence ✓)"
   - Big "Punch In" button
       ↓
4. Tap "Punch In":
   - GPS lat/lng captured client-side
   - POST /api/attendance/punch-in {lat, lng, device_id}
   - Server computes distance (Haversine)
   - If within geofence_radius_m → success, status=present
   - If outside → error "You must be within {{radius}}m of branch"
       ↓
5. At shift end, employee taps "Punch Out"
   - Worked minutes computed
   - Late minutes + fine computed (if applicable)
```

### Server-side distance check (Haversine)

```js
function haversineMeters(lat1, lng1, lat2, lng2) {
  const R = 6371000;
  const φ1 = lat1 * Math.PI / 180;
  const φ2 = lat2 * Math.PI / 180;
  const Δφ = (lat2 - lat1) * Math.PI / 180;
  const Δλ = (lng2 - lng1) * Math.PI / 180;
  const a = Math.sin(Δφ/2)**2 + Math.cos(φ1) * Math.cos(φ2) * Math.sin(Δλ/2)**2;
  return R * 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1-a));
}

async function punchIn({ userId, lat, lng }) {
  const user = await db.users.findById(userId);
  const branch = await db.branches.findById(user.branch_id);
  const distance = Math.round(haversineMeters(lat, lng, branch.latitude, branch.longitude));
  
  if (distance > branch.geofence_radius_m) {
    throw new Error(`Outside geofence: ${distance}m (max ${branch.geofence_radius_m}m)`);
  }
  
  // Determine shift, compute late if any
  const shift = await db.shifts.findById(user.shift_id);
  const now = DateTime.now().setZone(branch.timezone);
  const shiftStart = parseTimeToToday(shift.start_time, branch.timezone);
  const lateMin = Math.max(0, Math.round((now.toMillis() - shiftStart.toMillis()) / 60000) - shift.late_grace_min);
  const lateFine = lateMin * shift.late_fine_per_min;
  
  const status = lateMin >= shift.absent_after_late_min ? 'absent'
               : lateMin >= shift.half_day_after_late_min ? 'half_day'
               : 'present';
  
  await db.attendance_records.upsert({ /* ... */ });
}
```

### 2-tier correction workflow

```
Employee submits correction request
            ↓
   notification → Branch Admin
            ↓
Branch Admin reviews → Approves or Rejects
   |                          |
   ↓ approves                  ↓ rejects
                       Employee notified, done
            ↓
   notification → Company Admin
            ↓
Company Admin reviews → Approves or Rejects
   |                          |
   ↓ approves                  ↓ rejects
attendance_records UPDATED, marked is_corrected=true
            ↓
   notification → Employee: "Approved"
```

### Spam protection

- Max 3 correction requests per employee per month (configurable)
- Branch admin sees pattern flag if employee submits >2 in a week
- Audit log of every approval/rejection retains forever

### Late fine handling

- Computed per shift config (`late_fine_per_min`)
- Stored in `attendance_records.late_fine_amount`
- Aggregated monthly: `SUM(late_fine_amount)` shown on payslip (Phase 2 payroll)
- Branch admin can WAIVE individual fines (audit-logged)

### Reports (V1)

- Attendance summary per employee (calendar view + monthly counts)
- Branch daily attendance (real-time who's in/out)
- Late comers report
- Absent report
- Geofence breach attempts (anti-cheat tracking)

## 7.15 Module: Subscriptions & Billing (Razorpay)

### Plans (database-backed for flexibility)

```sql
CREATE TABLE subscription_plans (
  id                   UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  code                 TEXT UNIQUE NOT NULL,     -- 'free','starter','growth','enterprise'
  display_name         TEXT NOT NULL,
  monthly_price_inr    INTEGER NOT NULL,         -- ₹ in paise (149900 = ₹1,499)
  annual_price_inr     INTEGER,
  user_limit           INTEGER,                  -- NULL = unlimited
  customer_limit       INTEGER,
  wa_messages_included INTEGER,
  sms_messages_included INTEGER,
  features             JSONB NOT NULL,           -- { whatsapp: true, ai: false, ... }
  razorpay_plan_id     TEXT,                     -- Razorpay's plan_id
  is_active            BOOLEAN NOT NULL DEFAULT TRUE,
  sort_order           INTEGER
);

CREATE TABLE tenant_subscriptions (
  id                   UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id            UUID NOT NULL REFERENCES tenants(id),
  plan_id              UUID NOT NULL REFERENCES subscription_plans(id),
  razorpay_subscription_id TEXT,
  status               TEXT NOT NULL,            -- 'trial','active','past_due','cancelled','suspended'
  trial_ends_at        TIMESTAMPTZ,
  current_period_start TIMESTAMPTZ,
  current_period_end   TIMESTAMPTZ,
  next_billing_at      TIMESTAMPTZ,
  cancelled_at         TIMESTAMPTZ,
  retry_count          INTEGER DEFAULT 0,
  metadata             JSONB DEFAULT '{}'
);

CREATE TABLE billing_invoices (
  id                   UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id            UUID NOT NULL,
  invoice_number       TEXT UNIQUE NOT NULL,     -- ANVTRX-2026-000123
  amount_inr_paise     INTEGER NOT NULL,
  gst_paise            INTEGER NOT NULL,
  total_paise          INTEGER NOT NULL,
  razorpay_payment_id  TEXT,
  status               TEXT NOT NULL,            -- 'paid','pending','failed','refunded'
  pdf_url              TEXT,
  issued_at            TIMESTAMPTZ NOT NULL DEFAULT now(),
  paid_at              TIMESTAMPTZ
);
```

### Webhook events (Razorpay → backend)

| Event | Action |
|---|---|
| `subscription.activated` | Set tenant status='active' |
| `subscription.charged` | Generate invoice, send receipt email |
| `subscription.cancelled` | Set tenant status='cancelled', start grace period |
| `payment.failed` | Increment retry_count; after 3 → suspend tenant |
| `subscription.completed` | Subscription ended (one-off plans) |

### Plan limit enforcement (API middleware)

```js
function enforcePlanLimits(limitKey) {
  return async (req, res, next) => {
    const plan = await getPlanForTenant(req.auth.tenant_id);
    const limit = plan[limitKey];
    if (!limit) return next();
    const current = await getCurrentUsage(req.auth.tenant_id, limitKey);
    if (current >= limit) {
      return res.status(402).json({
        error: 'plan_limit_exceeded',
        message: `Your ${plan.display_name} plan allows max ${limit}. Upgrade to add more.`,
        upgrade_url: '/billing/upgrade',
      });
    }
    next();
  };
}

// Usage
app.post('/api/users', enforcePlanLimits('user_limit'), authRequired, createUser);
app.post('/api/customers', enforcePlanLimits('customer_limit'), authRequired, createCustomer);
```

### GST invoice generation

- Indian GST: 18% on SaaS (CGST 9% + SGST 9% for intra-state, IGST 18% for inter-state)
- Invoice number format: `ANVTRX-YYYY-NNNNNN` (sequential per FY)
- PDF generated via Puppeteer or PDFKit (Node)
- Stored on S3 with signed URL for tenant download
- Compliance: HSN/SAC code 998314 (Software publishing services)

### Self-serve signup flow

```
1. User visits anvatrix.org/signup
2. Form: company name, owner name, email, mobile, password
3. Email verification (OTP)
4. Industry picker: "Real Estate / Edu-tech / Jewellery / Loan DSA / Other"
5. Plan picker: "Free trial 7 days OR Starter ₹1,499/user/mo OR ..."
6. If paid: Razorpay checkout → webhook → activate
   If trial: tenant provisioned immediately, no card
7. Tenant + super_admin + default branch + industry template applied
8. Redirect to OnboardingTourPage
9. Email: "Welcome to Anvatrix CRM"
```

### Trial → paid conversion flow

```
Day 0:  Trial starts (no card needed)
Day 5:  Email: "Your trial ends in 2 days. Add payment to continue."
Day 7:  In-app banner: "Trial expired. Add payment now or data will be archived in 7 days."
Day 14: Tenant suspended (read-only mode), all data preserved
Day 30: Tenant archived (data still in DB but inaccessible)
Day 60: Hard delete (per DPDP timeline)
```

## 7.16 Module: Leave Management

### 7.16.1 Concept

Per-tenant configurable leave policy: leave types, balances, accrual, requests, approvals, calendars.

### 7.16.2 Tables

```sql
CREATE TABLE anvatrix.holidays (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id     UUID NOT NULL REFERENCES anvatrix.tenants(id),
  branch_id     UUID REFERENCES anvatrix.branches(id),  -- NULL = company-wide
  date          DATE NOT NULL,
  name          TEXT NOT NULL,                          -- "Diwali", "Republic Day"
  type          TEXT NOT NULL DEFAULT 'gazetted',       -- gazetted / restricted / optional
  is_paid       BOOLEAN NOT NULL DEFAULT TRUE,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, branch_id, date)
);

CREATE TABLE anvatrix.leave_types (
  id                       UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id                UUID NOT NULL REFERENCES anvatrix.tenants(id),
  key                      TEXT NOT NULL,                  -- 'EL', 'CL', 'SL', 'ML', 'PL', 'UL'
  name                     TEXT NOT NULL,                  -- 'Earned Leave', 'Casual Leave', ...
  is_paid                  BOOLEAN NOT NULL DEFAULT TRUE,
  default_annual_quota     NUMERIC(5,2) NOT NULL DEFAULT 0,
  accrual_pattern          TEXT NOT NULL DEFAULT 'monthly', -- monthly / quarterly / annual / on_join
  carry_forward_max        NUMERIC(5,2),                    -- NULL = no carry
  encashable_on_exit       BOOLEAN NOT NULL DEFAULT FALSE,
  requires_doc_above_days  NUMERIC(3,1),                    -- e.g., 2 days SL → doctor's note
  gender_restriction       TEXT,                            -- NULL/'female'/'male' (ML female-only)
  min_service_months       INTEGER NOT NULL DEFAULT 0,      -- waiting period
  created_at               TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at               TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, key)
);

CREATE TABLE anvatrix.leave_balances (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id     UUID NOT NULL REFERENCES anvatrix.tenants(id),
  user_id       UUID NOT NULL REFERENCES anvatrix.users(id) ON DELETE CASCADE,
  leave_type_id UUID NOT NULL REFERENCES anvatrix.leave_types(id),
  fy_start_date DATE NOT NULL,                      -- e.g., 2025-04-01
  opening       NUMERIC(5,2) NOT NULL DEFAULT 0,
  accrued       NUMERIC(5,2) NOT NULL DEFAULT 0,
  used          NUMERIC(5,2) NOT NULL DEFAULT 0,
  encashed      NUMERIC(5,2) NOT NULL DEFAULT 0,
  forfeited     NUMERIC(5,2) NOT NULL DEFAULT 0,
  closing       NUMERIC(5,2) GENERATED ALWAYS AS (opening + accrued - used - encashed - forfeited) STORED,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, user_id, leave_type_id, fy_start_date)
);

CREATE TABLE anvatrix.leave_requests (
  id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id           UUID NOT NULL REFERENCES anvatrix.tenants(id),
  user_id             UUID NOT NULL REFERENCES anvatrix.users(id),
  leave_type_id       UUID NOT NULL REFERENCES anvatrix.leave_types(id),
  from_date           DATE NOT NULL,
  to_date             DATE NOT NULL,
  is_half_day         BOOLEAN NOT NULL DEFAULT FALSE,
  half_day_session    TEXT,                                  -- 'AM' / 'PM' if half_day
  total_days          NUMERIC(5,2) NOT NULL,                 -- excludes weekly_offs + holidays
  reason              TEXT,
  status              TEXT NOT NULL DEFAULT 'pending',       -- pending / approved / rejected / cancelled / withdrawn
  approved_by_user_id UUID REFERENCES anvatrix.users(id),
  approved_at         TIMESTAMPTZ,
  rejected_reason     TEXT,
  doc_file_id         UUID REFERENCES anvatrix.files(id),    -- doctor's note etc.
  applied_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  CHECK (to_date >= from_date),
  CHECK (NOT is_half_day OR from_date = to_date)
);
CREATE INDEX ix_lr_user_status_date ON anvatrix.leave_requests(tenant_id, user_id, status, from_date);
CREATE INDEX ix_lr_pending_approval ON anvatrix.leave_requests(tenant_id, status) WHERE status = 'pending';
```

### 7.16.3 Accrual job (monthly cron)

For each `leave_type` with `accrual_pattern='monthly'`:
- Add `default_annual_quota / 12` to every active employee's `leave_balances.accrued`
- Trigger: 1st of every month at 02:00 IST per branch timezone
- Idempotent: re-running for same month is a no-op (tracked via `leave_accrual_runs(tenant_id, fy, month)`)

### 7.16.4 Approval workflow

- Single-tier: employee → reporting manager (or branch_manager if no reporting manager set)
- Auto-deduct on approval: `leave_balances.used += total_days`
- On reject/cancel/withdraw: no balance change
- Notification (FCM + email) to employee + manager on every state change
- Manager dashboard: "Pending approvals" widget with bulk-approve

### 7.16.5 Integration with attendance + payroll

- Attendance daily compute (§7.14): if `(date, user_id)` matches an approved leave, mark `attendance_records.status = 'leave'`, sub-type from `leave_types.key`
- Payroll LOP calc (§7.17.2): unpaid leave (`leave_types.is_paid = FALSE`) days reduce payable days; paid leave does not
- FNF (§7.17.8): unutilized encashable leave (typically EL) cashed at last basic+DA rate

### 7.16.6 Reports

- Leave balance per employee (current FY)
- Leave register (monthly export)
- Maternity / paternity tracker
- Branch-level absenteeism trend

## 7.17 Module: Payroll (Phase 2 — Comprehensive Indian SMB Payroll)

> **Synthesized from 8 specialist research agents**: Salary Structure, Attendance→Payroll, Incentives, Statutory Compliance, Bonuses, Documents, Bank Disbursement, Final Settlement.
>
> **Scope:** Full payroll for Indian SMB — multi-state, multi-branch, statutory-compliant, FY 2025-26+.
> **Phase 2 timeline:** +12-15 weeks after Phase 1 HRMS completion.

### 7.17.1 Salary Structure & CTC Components

**The 35+ Indian CTC component universe** — every payslip is assembled from this menu. Anvatrix ships pre-configured.

**Component categories:**
- **Earnings Fixed** (recurring monthly): Basic, HRA, DA, Special Allowance, Conveyance, Medical, LTA, CCA, Children Education, Hostel
- **Earnings Variable**: Performance Bonus, Sales Incentive, OT, Shift/Night Allowance, Festival Bonus
- **Reimbursements** (against bills): Mobile, Internet, Fuel, Food coupons, Books, Uniform, Driver, Telephone
- **Deductions Statutory**: Employee PF (12%), Employee ESI (0.75%), PT (state-wise), TDS, LWF
- **Deductions Voluntary**: VPF, NPS Employee, Insurance top-up
- **Deductions Recovery**: Loan EMI, Salary advance, Notice pay recovery, LOP, Late fine, Asset loss
- **Employer Costs (CTC but not in-hand)**: Employer PF (12%), Employer ESI (3.25%), Gratuity provision (4.81%), Group Medical Insurance, Group Term Life, Employer NPS (up to 14%)
- **Non-cash Benefits**: ESOPs, perquisites at notional value

**Critical formulas:**
```
CTC      = Σ(Earnings Fixed annual) + Σ(Earnings Variable annual)
         + Σ(Reimbursement annual) + Σ(Employer Costs)
         + Σ(Non-cash Benefits notional)

Gross    = Σ(Earnings Fixed for month) + Σ(Earnings Variable paid)
         + Σ(Reimbursements claimed)

Net      = Gross − Σ(Deductions all types)
```

**Salary structure templates per level:**
| Level | CTC | Basic % | Why basic % drops with CTC |
|---|---|---|---|
| Junior | ₹2-5L | 50% | Maximize PF base for retirement security |
| Mid | ₹5-15L | 45% | Balance HRA exemption + PF |
| Senior | ₹15-30L | 35% | Tax optimization — HRA cap, perks |
| Executive | ₹30L+ | 25-30% | Maximize perquisites, car lease, RSU |

**Reverse calculation (target net → CTC)** — goal-seek iterator. Sales recruiters use this when negotiating offers. API: `POST /api/payroll/structure/reverse-solve`.

**Code on Wages 2019 compliance flag** — when notified, Basic+DA must be ≥50% of gross. Build the toggle now.

### 7.17.2 Attendance → Payroll Integration

**Two pay-day models** (tenant chooses):
- **Calendar-day method**: `per_day = monthly / days_in_month`. White-collar / IT services default.
- **Fixed-30/26 method**: `per_day = monthly / 30 (or /26)`. Factory/manufacturing default (matches Payment of Wages Act).

**Payable days computation:**
```
present + half_day*0.5 + paid_leave + holiday + weekly_off = payable_days
absent + lop_leave = LOP_days
payable_salary = (monthly_gross / total_working_days) × payable_days
```

**Leave types (tenant-configurable):**
- CL (Casual): 6-12/year, monthly accrual, lapses
- SL (Sick): 6-12/year, often non-lapsing
- EL/PL (Earned/Privilege): 15-24/year, encashable (Basic+DA basis)
- ML (Maternity): 26 weeks paid (Maternity Benefit Act 2017)
- PtL (Paternity): 5-15 days
- MarL, BL, LOP, Comp-Off, Sabbatical, WFH

**Leave balance ledger** — every credit/debit is an immutable row. Critical for audit + retroactive adjustments + FNF.

**Overtime (Factories Act §59):**
- Eligibility: `users.ot_eligible` flag. Supervisory/managerial NOT entitled.
- Rate: **2× Basic+DA** for OT-eligible (statutory). Many SMBs pay 1.5× — warn if <2× for factory staff.
- Daily OT: hours > shift_standard + grace. Weekly OT: total > 48.
- Monthly cap: 50 hrs default, quarterly cap 75 hrs (statutory).

**Late fine cap (Payment of Wages Act §8)**: total fines ≤ 3% of monthly wages. Engine auto-caps + logs excess.

### 7.17.3 Incentives & Variable Pay (The Differentiator)

**THE moat** vs Zoho/Keka/GreytHR. Because CRM + HRMS + Payroll in same DB under same `tenant_id`, we compute incentives as single SQL query when deal hits `stage='won'`. Zero manual reconciliation.

**Industry-specific incentive models** (mapped to our industry templates):

| Industry | Trigger | Formula |
|---|---|---|
| Real Estate | Site visit done | ₹500/visit |
| Real Estate | Booking | 1% of deal_value held in escrow |
| Real Estate | Registration | Additional 1% (booking + registration both pay) |
| Real Estate | Cancelled within 30d | Clawback 100% |
| Edu-tech | Enrollment | Slab: ₹2k Foundation / ₹5k Premium / ₹8k Live |
| Edu-tech | Drop within 30d | Reverse 100% |
| Insurance | First-year premium | 10-30% (IRDAI-capped per product) |
| Insurance | Renewal premium | 5-10%, annual |
| Loan DSA | Disbursed | 0.5-2% PL, 0.25-1% HL (bank-specific) |
| Loan DSA | Prepayment ≤6mo | Partial clawback |
| Jewellery | Bill closed | 0.5-1% of bill |
| Jewellery | Festival spiff | Top 3 win ₹10k |
| Collection | Recovered amount | 5-15% slabbed |
| Activity-based | Any (visit, demo, call) | Flat ₹ per qualifying event |

**Formula DSL (event-source-aware):**
```
sum(deals_won, deal_value) * 0.01

slab(count(deals_won),
  [[0,10,0],[11,15,5000],[16,25,10000],[26,Infinity,20000]])

if(revenue <= target, 0,
  if(revenue <= stretch,
    (revenue - target) * 0.05,
    (stretch - target) * 0.05 + (revenue - stretch) * 0.07))
```

**Breakdown JSONB on every calculation** — agents distrust black-box numbers. Payslip shows "₹15,000 = (₹8L Mehta + ₹7L Singh) × 1%". Eliminates 80% of disputes.

**Versioned plans** — editing publishes new version, old preserved. Historical payouts ALWAYS reference version active when period closed.

**Negative net incentive (clawback > earned)** → carry forward as separate ledger. Never deduct from base salary (Payment of Wages Act §7 violation).

**Approval slab:**
| Override delta | Approval |
|---|---|
| Computed only | Auto |
| Manager override (any) | Reason mandatory, audit |
| > ₹50k OR >50% computed | HR + Manager |
| Bulk waiver | Finance + CEO |

### 7.17.4 Statutory Compliance (PF, ESI, PT, LWF, TDS)

**Most legally loaded module. Getting wrong = fines + criminal liability.**

#### EPF (Employees' Provident Fund) — EPF Act 1952

| Component | Rate | Base | Cap |
|---|---|---|---|
| EPF Employee | 12% | Basic + DA | None if "on actual" opted |
| EPS Employer carve | 8.33% | Basic + DA | **₹15,000 cap → max ₹1,250/mo** |
| EPF Employer | 3.67% (balance after EPS) | Basic + DA | — |
| EDLI | 0.50% | Basic + DA | Capped at ₹15k → max ₹75/mo |
| EPF Admin | 0.50% (min ₹500/mo) | Basic + DA | Employer pays |

⚠️ **Critical rule**: Employees joining post-Sep 2014 with Basic+DA > ₹15,000 at joining are **NOT eligible for EPS at all**. Entire 12% employer share → EPF.

**Filing:** ECR by **15th of next month**. Late: 12% interest + 5-25% damages + criminal prosecution Sec 14A.

#### ESI — ESI Act 1948
- Applicability: 10+ employees, gross ≤ **₹21,000/mo** (₹25k for disabled)
- Employee: 0.75% gross. Employer: 3.25% gross.
- Half-yearly periods: Apr-Sep / Oct-Mar.
- Filing 15th of next month.

#### Professional Tax (State-specific)

| State | Slab | Frequency |
|---|---|---|
| Maharashtra | ₹200 (₹300 in Feb) | Monthly |
| Karnataka | ₹200 if salary >₹25k | Monthly |
| Tamil Nadu | ₹135-₹1,250 slabs | Half-yearly |
| West Bengal | ₹110-₹200 slabs | Monthly |
| AP/Telangana/Gujarat/MP/Odisha | ₹125-₹208 | Monthly |
| Kerala | ₹120-₹1,250 | Half-yearly |

**No PT**: Delhi, UP, Haryana, Punjab, Rajasthan, Uttarakhand, HP, J&K.

⚠️ **Driver: employee's WORK STATE (not residential).** PT registration (PTEC + PTRC) per state per branch.

#### LWF (Labour Welfare Fund)

| State | Employee | Employer | Frequency |
|---|---|---|---|
| Maharashtra | ₹25 | ₹75 | Half-yearly (Jun, Dec) |
| Karnataka | ₹20 | ₹40 | Annual (Jan) |
| Tamil Nadu | ₹20 | ₹40 | Annual (Dec) |
| Kerala | ₹50 | ₹50 | Monthly |
| Gujarat | ₹6 | ₹12 | Half-yearly |

#### TDS on Salary (Section 192)

**FY 2025-26 NEW REGIME (default):**
| Income | Rate |
|---|---|
| Up to ₹4L | NIL |
| ₹4-8L | 5% |
| ₹8-12L | 10% |
| ₹12-16L | 15% |
| ₹16-20L | 20% |
| ₹20-24L | 25% |
| >₹24L | 30% |

- Standard Deduction: **₹75,000**
- Section 87A rebate: income ≤ ₹12L → **zero tax** (effective tax-free with std ded = ₹12.75L)
- Marginal relief above ₹12L
- Employer NPS u/s 80CCD(2): up to **14%** of Basic+DA deductible
- NO HRA, 80C, etc.

**FY 2025-26 OLD REGIME (opt-in):**
- Slabs: NIL up to 2.5L, 5% 2.5-5L, 20% 5-10L, 30% >10L
- Std Ded: ₹50,000
- 87A rebate up to ₹5L
- All Chapter VI-A available: 80C ₹1.5L, 80CCD(1B) ₹50k, 80D, 80E, etc.
- HRA exemption: min(actual HRA, rent-10%basic, 50%/40% basic)

**Surcharge:**
| Income | Surcharge |
|---|---|
| ₹50L-1Cr | 10% |
| ₹1-2Cr | 15% |
| ₹2-5Cr | 25% |
| >₹5Cr (old) / >₹2Cr (new) | 37% (old) / 25% capped (new) |

**Health & Education Cess: 4%** on (Tax + Surcharge).

**TDS deposit:** 7th of next month. Form 24Q quarterly. Form 16 by June 15.

#### Gratuity (Payment of Gratuity Act 1972)

```
Gratuity (covered) = (Last Basic + DA) × 15/26 × completed years
Gratuity (not covered) = (Last Basic + DA) × 15/30 × completed years
```

- Eligibility: ≥5 years (waived for death/disability)
- Tax exempt: ₹20 lakh lifetime
- Payment within 30 days else interest ~10% p.a.
- **Monthly provisioning**: `(Basic+DA × 15/26) / 12` per month per employee with ≥1 year service

#### Bonus (Payment of Bonus Act 1965)

- Applicability: 20+ employees, salary ≤ ₹21,000
- Min 8.33%, Max 20% of (Basic+DA)
- Calc ceiling: ₹7,000 OR state minimum wage, whichever higher
- Payable within 8 months of FY close (usually before Diwali)
- Forms A/B/C/D mandatory
- Set-on/Set-off accounting (4-year carry forward)

### 7.17.5 Bonuses, Ex-Gratia, Festival Pay

**Categories beyond statutory bonus:**

| Type | Tax | Notes |
|---|---|---|
| Statutory Bonus | Fully taxable | PoBA 1965 |
| Ex-Gratia | Fully taxable | Non-precedent clause critical |
| Diwali (cultural) | Fully taxable | 3+ years = "customary" enforceable |
| Onam (Kerala) | **Statutory** for some sectors | Auto-trigger for KL tenants Aug-Sep |
| Joining Bonus | Fully taxable | Clawback 12-24 months if voluntary exit |
| Retention Bonus | Fully taxable | Milestone-based |
| Referral Bonus | Fully taxable | 50/50 split: joining + 3-month complete |
| Performance Bonus | Fully taxable | Annual, rating-tier matrix |
| Spot Award | Fully taxable (cash) / ₹5k/FY exempt (voucher) | Aggregate vouchers per FY for threshold |
| Severance | ₹5L exempt (Sec 10(10B)) | ID Act formula |

**Clawback rules** (joining bonus example):
- Voluntary resignation < commitment period → recoverable (pro-rata)
- Termination without cause → waived
- Termination for cause → recoverable full
- Death/disability → waived

⚠️ **Joining bonus clawback unenforceable** if not in signed offer letter with clause. Block payment until signed offer URL attached.

⚠️ **Customary bonus warning**: 3+ consecutive years of Diwali bonus → withdrawing creates enforceable customary claim under Sec 17 PoBA. UI red warning.

**Festival calendar** ships with Hijri-aware Eid scheduling.

### 7.17.6 Documents & Letters

**Payslip — most critical monthly document**

Required sections:
- Header: Logo, company, address, GSTIN, PAN, **PF reg, ESI reg, LIN**
- Employee: name, code, designation, dept, branch, DOJ, PAN, UAN, ESI IP, bank (masked)
- Period: month/year, working days, paid days, LOP, leave taken
- Earnings table (itemized + YTD)
- Deductions table (itemized + YTD)
- Reimbursements (separate section)
- Net Pay (numeric + words: "Forty Two Thousand Five Hundred Only")
- Bank transfer date + UTR
- YTD Earnings, Deductions, Tax, Net
- Footer: "Generated on..." + PDF hash for tamper detection

**Number-to-words: Indian numbering** (Lakhs/Crores not Millions): `num-words` or custom helper.

**PDF Generation stack:**
- **Puppeteer** (HTML→PDF) for payslips + complex letters — designer-friendly, Devanagari support
- **PDFKit** for simple letters — 10× faster, no Chrome overhead

**Storage strategy:**
- Don't store payslip PDFs long-term — store **data snapshot + template version**, regenerate on demand
- Always-persist (legally evidentiary): Offer/Appointment, Signed FNF, Form 16, Relieving letter

**Letter library (25+ templates):**
- Offer, Appointment, Probation Confirmation
- Promotion, Transfer, Salary Revision, Increment
- Diwali Bonus, Joining Bonus, Performance Bonus, Retention, Referral, Spot Award
- Show Cause, Warning, Suspension
- LOA, Maternity Benefit, Reimbursement Approval
- Resignation Acceptance, Relieving, Experience, Service Certificate, NOC
- FNF Statement, Gratuity Letter
- Form 16, Form 12BA, Form 12B

**E-Sign tiered rollout:**
- **V1**: In-app click-to-sign (IP, geo, timestamp, audit JSONB) — valid under IT Act 2000 Sec 5
- **V2**: **Leegality / SignDesk** (Indian Aadhaar e-sign) for high-value: offer, FNF — ₹15-50/sign
- **V3**: **DocuSign** for enterprise tier

**Form 16 generation (annual):**
- Part A: TRACES download (CSV) → parse → match by PAN
- Part B: aggregate 12 months → tax computation
- Merge → single PDF per employee
- June 15 deadline + reminder cron
- Edge: mid-year joiner needs Form 12B from prev employer

### 7.17.7 Bank Disbursement

**V1: Manual bank file generation** (free, universally supported, zero KYC).
**V2: RazorpayX / Cashfree Payouts** (premium tier, ₹0.50-5/txn but automated).

**Routing rules (default):**
```
if amount > ₹2,00,000  → RTGS
elif urgent_flag       → IMPS
elif amount ≤ ₹10L     → NEFT (bulk file)
else                    → RTGS
```

**Bank file formats V1 (top 10 banks):**
HDFC ENet, ICICI CIB, SBI CMP, Axis iConnect, Kotak Net, YES Corp, IndusInd, IDBI/BoB/PNB/Canara, RBL, Federal Bank.

⚠️ **Bank formats change** — HDFC updated theirs twice in 2024. Version templates (`hdfc_corp_v1`, `v2`), support ops migrates tenants without code deploys.

**Pre-disbursement validations** (block bad, warn risky):
- Invalid account/IFSC → Block
- Name mismatch (Levenshtein <0.7) → Warn
- Net pay < state minimum wage → Block unless override
- Hold flag (disciplinary/FnF/exit interview pending) → Block
- Duplicate accounts across employees → Warn (could be married couple OR fraud)
- Total > approved budget → Block

**Bank account verification:**
- **Penny drop** (₹1 transfer + name match): ₹3.50/check, most reliable
- Razorpay/Cashfree `verify_account` API: ₹2-5, no debit
- Re-verify on every change + before failed-retry

**Multi-account splitting (V2):** Some employees want 80% savings + 20% SIP-linked. Schema supports; V1 ship single account only.

**Failed payout codes (normalized):**
| Code | Meaning |
|---|---|
| INVALID_ACCOUNT | Fix + re-queue |
| ACCOUNT_CLOSED | Employee provides new, mark old inactive |
| NAME_MISMATCH | Penny-drop re-verify |
| INSUFFICIENT_BALANCE | Finance funds, retry |
| BANK_ERROR | Auto-retry 4 hrs, then escalate |
| LIMIT_EXCEEDED | Auto-switch mode (IMPS→NEFT/RTGS) |

**Security:**
- Account no encrypted at rest (AES-256-GCM, tenant-scoped KMS)
- Display: `XXXXXXXX1234` everywhere except printed file
- **SoD enforcement**: HR can't both edit bank details AND initiate payout
- 2FA OTP for bank detail changes + before "Generate Payment File"
- Cool-down: bank changed <7 days ago → can't use without Finance approval

**Store amounts in PAISE (BIGINT)** — floating-point money is the #1 root-cause of payroll incidents.

### 7.17.8 Final Settlement (FNF)

**9 exit types** — each with own state machine variant:
1. Voluntary resignation
2. Termination with cause (potential gratuity forfeiture)
3. Termination without cause (retrenchment compensation)
4. Retirement
5. VRS (₹5L tax exempt u/s 10(10C))
6. Death (special FNF to nominee, KYC critical)
7. Abandonment (7-15 day no-show + show-cause)
8. End of contract (auto-trigger)
9. Mutual separation (settlement agreement)

**State machine:**
```
initiated → manager_acknowledged → lwd_confirmed →
notice_period_active → handover_in_progress →
clearances_pending → fnf_calculated → fnf_approved →
fnf_paid → relieved → archived
```

**Notice pay recovery:**
```
Mode A (Basic+DA, recommended): notice_pay = ((Basic+DA) × short_days) / 30
Mode B (Gross, aggressive): notice_pay = (Gross × short_days) / 30
```

**Tax: notice pay recovery REDUCES taxable salary** (CBDT clarification + ITAT rulings).

**FNF worked example (Vipin Panchal):**
```
Resigned 15-May, LWD 31-May, Notice 60d req, 30d served, 7yr service, Basic+DA ₹30k, Gross ₹50k

EARNINGS:                              ₹76,000
  Pro-rata salary May 1-31              50,000
  Leave encashment (12 EL × ₹1,500)     18,000 (exempt within ₹25L lifetime)
  Pending bonus                          5,000
  Reimbursement pending                  3,000

DEDUCTIONS:                            ₹51,200
  Notice recovery (30d short × ₹30k/30) 30,000
  Salary advance                        10,000
  Asset (laptop) not returned            5,000
  PF Employee                            3,600
  TDS                                    2,400
  PT                                       200

NET FNF (salary): ₹24,800

GRATUITY (separate): 30,000 × 15/26 × 7 = ₹1,21,153 (within ₹20L exempt)

TOTAL DISBURSEMENT: ₹1,45,953
```

**Approval slab:**
| Amount | Approval Chain |
|---|---|
| <₹50k | HR Executive |
| ₹50k-₹2L | HR + Finance Manager |
| ₹2L-₹10L | HR + Finance Head |
| >₹10L | + CFO/CEO |

**Asset return checklist** gates IT clearance gates relieving letter:
- Laptop, mobile, ID card, access cards, petty cash
- CRM data access revoked (handoff to access management)
- VPN/SSO revoked
- Email forwarding 30/60/90 days (configurable)

**4 mandatory clearances:** IT, Finance, HR, Manager. All must hit `cleared` before relieving letter issuance.

**Misconduct → Gratuity forfeiture** (Sec 4(6) Gratuity Act) — requires documented domestic enquiry. UI blocks "forfeit" toggle without enquiry record uploaded.

**Death FNF:**
- Nominee KYC mandatory (Aadhaar + PAN + bank pre-validation)
- HR Head + Finance Head joint approval regardless of amount
- Gratuity payable even if <5 years service

**Payment of Wages Act**: FNF must be paid within **2 working days of LWD**. SLA timer + escalations T+1, T+2.

### 7.17.9 Tax & Compliance Summary Table

| Item | Tax Exemption | Section | Cap |
|---|---|---|---|
| Statutory Bonus | None | — | Fully taxable |
| Ex-Gratia/Festival Bonus | None | — | Fully taxable |
| Joining/Retention/Spot | None | — | Fully taxable |
| Voucher (gift) | Exempt | Rule 3(7)(iv) | ₹5,000/FY aggregate |
| Gratuity | Partial exempt | Sec 10(10) | ₹20L lifetime |
| Leave Encashment (non-govt) | Partial exempt | Sec 10(10AA) | ₹25L lifetime (CBDT 2023) |
| Retrenchment | Partial exempt | Sec 10(10B) | ₹5L |
| VRS Ex-Gratia | Partial exempt | Sec 10(10C) | ₹5L |
| HRA (Old Regime) | Conditional | Sec 10(13A) | min(actual, rent-10%basic, 40/50%basic) |
| LTA (Old Regime) | 2 journeys/4-yr block | Sec 10(5) | Travel cost only |
| Std Deduction (New) | Auto | — | ₹75,000 |
| Std Deduction (Old) | Auto | — | ₹50,000 |
| 87A Rebate (New) | Full tax up to ₹12L | Sec 87A | — |
| 87A Rebate (Old) | Full tax up to ₹5L | Sec 87A | — |
| ESOP Perquisite | Taxable at exercise | Sec 17(2)(vi) | Startup deferral u/s 192(1C) |

### 7.17.10 Pricing Implications

**Anvatrix Combined (CRM + HRMS + Payroll)** vs separate competitors:

| Comparison | Cost/user/mo |
|---|---|
| Zoho People (HR) + Zoho CRM (CRM) | ₹500 + ₹400 = ₹900 |
| Keka HR + TeleCRM | ₹300 + ₹600 = ₹900 |
| GreytHR (HR) + Salesforce SMB | ₹250 + ₹2,500 = ₹2,750 |
| RazorpayX Payroll alone | ₹50/employee + per-payslip charge |
| **Anvatrix Combined** | **₹2,499/user/mo (Growth plan)** |

**Margin analysis:**
- BSP costs (WA/SMS overage) → pass-through with markup
- RazorpayX payout charge → ₹0.50-5/txn, can be Anvatrix's margin
- Payslip storage → minimal
- Net: combined platform commands premium AND saves customer the integration cost

### 7.17.11 Payroll Phase 2 Sprint Plan (12-15 weeks)

| Sprint | Week | Focus | Critical Path |
|---|---|---|---|
| 15 | 15 | Salary components master + structure templates | DB schema + formula engine |
| 16 | 16 | Employee salary structures + approval workflow | Revision flow + arrears |
| 17 | 17 | Pro-rata + LOP integration | Attendance handoff |
| 18 | 18 | Statutory: PF + ESI computation | EPFO compliance |
| 19 | 19 | Statutory: PT (state-wise) + LWF + TDS engine | Old vs New regime |
| 20 | 20 | Incentive plan engine + DSL | CRM integration |
| 21 | 21 | Bonus types + clawback + festival calendar | Letter generation |
| 22 | 22 | Payslip generation (Puppeteer + templates) | Multi-language |
| 23 | 23 | Bank file generators (top 10 banks) | Verification |
| 24 | 24 | Payout workflow + reconciliation | Failed-payout retry |
| 25 | 25 | Form 16 + Form 24Q | TRACES integration |
| 26 | 26 | FNF computation + workflow | Asset/clearance |
| 27 | 27 | FNF letters + e-sign integration | Leegality |
| 28 | 28 | Compliance dashboard + filing reminders | Production ready |

### 7.17.12 Open Decisions for Payroll Phase 2

| # | Decision | Recommended | Status |
|---|---|---|---|
| 19 | Pro-rata method default | Fixed-30 (modern SMB), Fixed-26 (factories) toggle per tenant | ⚪ |
| 20 | Leave cycle anchor | Calendar year default, FY option | ⚪ |
| 21 | PT/LWF rate refresh | Quarterly via admin upload OR API ingest | ⚪ |
| 22 | Bank file V1 vs V2 | V1 manual file (free), V2 RazorpayX (premium add-on) | ⚪ |
| 23 | E-sign provider | V1 in-app + V2 Leegality | ⚪ |
| 24 | Gratuity insurance | LIC Group Gratuity Scheme integration optional | ⚪ |
| 25 | Statutory bonus | Auto-pay 8.33% (minimum), CFO can bump to 20% | ⚪ |
| 26 | Incentive engine V1 | Single-source (deals_won), V2 multi-source + KPI-weighted | ⚪ |
| 27 | Tax regime declaration | Apr each FY, default new regime | ⚪ |
| 28 | Code on Wages compliance toggle | OFF by default, ON when notified | ⚪ |

---

## 7.18 Module: Platform Owner & Admin Panel

> **Aap = Platform Owner.** Separate from tenant-level roles. Lives ABOVE tenants, not inside.

### 7.18.1 Architecture: Separate platform_users table

```sql
CREATE TABLE anvatrix.platform_users (
  id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  email            CITEXT UNIQUE NOT NULL,
  name             TEXT NOT NULL CHECK (length(name) <= 120),
  mobile           TEXT,
  password_hash    TEXT NOT NULL,                    -- bcrypt cost 12 minimum
  role             platform_role NOT NULL,
  permissions      TEXT[] NOT NULL DEFAULT '{}',
  totp_secret      TEXT,                              -- mandatory 2FA setup
  totp_enabled     BOOLEAN NOT NULL DEFAULT FALSE,    -- login middleware refuses session JWT until TRUE
  recovery_codes   TEXT[] DEFAULT '{}',               -- SHA-256 hashed; one-time use
  is_active        BOOLEAN NOT NULL DEFAULT TRUE,
  last_login_at    TIMESTAMPTZ,
  last_login_ip    INET,
  token_version    INTEGER NOT NULL DEFAULT 1,
  created_by       UUID REFERENCES anvatrix.platform_users(id),  -- NULL allowed for bootstrap row
  created_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
  deleted_at       TIMESTAMPTZ
);
-- NOT under RLS — platform-level table queried by impersonation middleware or platform endpoints only.

-- Audit log for cross-tenant access — MANDATORY trust foundation
CREATE TABLE anvatrix.platform_audit_log (
  id                    UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  platform_user_id      UUID NOT NULL REFERENCES anvatrix.platform_users(id),
  action                TEXT NOT NULL,                    -- 'impersonate_tenant', 'grant_comp', 'suspend_tenant', etc.
  target_tenant_id      UUID REFERENCES anvatrix.tenants(id),
  target_resource_type  TEXT,                              -- 'tenant', 'subscription', 'user', 'file'
  target_resource_id    UUID,
  jwt_jti               UUID NOT NULL,                    -- token that authorized the action
  request_method        TEXT,
  request_path          TEXT,
  request_payload       JSONB,                            -- sanitized; no passwords / tokens
  response_status       INTEGER,
  ip_address            INET NOT NULL,
  user_agent            TEXT,
  reason                TEXT,                              -- required for impersonation, comp grants
  created_at            TIMESTAMPTZ NOT NULL DEFAULT now()
) PARTITION BY RANGE (created_at);
CREATE TABLE anvatrix.platform_audit_log_default PARTITION OF anvatrix.platform_audit_log DEFAULT;
CREATE INDEX ix_pal_user      ON anvatrix.platform_audit_log(platform_user_id, created_at DESC);
CREATE INDEX ix_pal_tenant    ON anvatrix.platform_audit_log(target_tenant_id, created_at DESC) WHERE target_tenant_id IS NOT NULL;
CREATE INDEX ix_pal_action    ON anvatrix.platform_audit_log(action, created_at DESC);

-- Tenant-side file access log (referenced by §7.19.9; declared here for completeness)
CREATE TABLE anvatrix.file_access_log (
  id           BIGSERIAL PRIMARY KEY,
  tenant_id    UUID NOT NULL REFERENCES anvatrix.tenants(id),
  file_id      UUID NOT NULL REFERENCES anvatrix.files(id) ON DELETE CASCADE,
  user_id      UUID,                                      -- NULL for platform_user impersonation
  action       TEXT NOT NULL CHECK (action IN ('view','download','delete','share')),
  ip_address   INET,
  user_agent   TEXT,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX ix_fal_file ON anvatrix.file_access_log(file_id, created_at DESC);
```

### 7.18.2 4 Platform Roles

| Role | Who | Access |
|---|---|---|
| **platform_owner** | Vipin (you) | God mode — everything, including billing, platform users, refunds |
| **platform_admin** | Ops team | Grant comp, suspend tenants, manage tenants, support |
| **platform_support** | CX team | View tenant data (with consent banner + audit log), respond to tickets, NO modify |
| **platform_billing** | Finance / CA | Invoices, refunds, comp grants, GST reports — NO tenant operational data |

### 7.18.3 Comp / Free Access mechanism

```sql
-- Extends tenant_subscriptions
ALTER TABLE tenant_subscriptions
  ADD COLUMN comp_granted_by         UUID REFERENCES platform_users(id),
  ADD COLUMN comp_granted_at         TIMESTAMPTZ,
  ADD COLUMN comp_reason             TEXT,
  ADD COLUMN comp_features_override  JSONB,
  ADD COLUMN comp_user_limit         INTEGER,
  ADD COLUMN comp_customer_limit     INTEGER,
  ADD COLUMN comp_wa_messages        INTEGER,
  ADD COLUMN comp_expires_at         TIMESTAMPTZ;

-- New plan code: 'comp'
ALTER TYPE tenant_plan ADD VALUE 'comp';
```

**UI flow:**
1. admin.anvatrix.org → Tenants → Find tenant (or "Create New Tenant")
2. "Change Plan" → "Comp Plan"
3. Configure features, limits, expiry, reason
4. Tenant gets full access — Razorpay bypassed
5. Optional: "Sponsored by Anvatrix" badge in tenant UI
6. Audit logged in `platform_audit_log` with reason

### 7.18.4 Separate login URLs (security best practice)

| URL | For | Auth |
|---|---|---|
| `crm.anvatrix.org` | Tenant employees + admins | Standard tenant JWT |
| `admin.anvatrix.org` | Platform users (you + ops team) | Separate JWT, mandatory 2FA, IP allowlist optional |

**Why separate:**
- Tenant breach can't escalate to platform breach
- Different security policies (2FA mandatory, session timeout 30 min vs 7 days)
- Cleaner audit trail
- Tenants physically can't reach platform admin UI

### 7.18.5 Cross-tenant data access pattern

Platform admins need to see/manage data ACROSS tenants. RLS bypass mechanism:

```sql
-- Platform admin connection uses BYPASSRLS role
CREATE ROLE anvatrix_platform_app LOGIN PASSWORD '...' BYPASSRLS;
-- App connects as this role ONLY for platform endpoints
-- All access logged to platform_audit_log
```

⚠️ **Every cross-tenant query MUST be logged.** Trust + auditability is the only thing standing between platform power and total compromise.

### 7.18.6 Bootstrap (Phase 1 Sprint 1)

```
.env additions:
  PLATFORM_OWNER_EMAIL=admin@anvatrix.org
  PLATFORM_OWNER_NAME=Vipin Panchal
  PLATFORM_OWNER_PASSWORD=<your secure password>
  PLATFORM_OWNER_MOBILE=9358402382
  
On first server boot: seed first platform_owner if table empty
First login at: https://admin.anvatrix.org/login (dev: http://localhost:3000/admin)
Force 2FA setup on first login
```

### 7.18.7 Platform Admin Panel UI (Phase 1 Sprint 14)

**Pages:**
- **Dashboard** — # tenants, MRR, active users, growth chart
- **Tenants** — list, filter, search, view detail
- **Tenant Detail** — info, plan, billing, employees, customers, audit log
- **Billing Overview** — Razorpay reconciliation, refunds, comp grants
- **Platform Users** — manage your team
- **Platform Audit Log** — every cross-tenant action, every login
- **System Health** — backend metrics, DB queries, queue depth
- **Compliance** — DPDP delete requests, breach log

Built as a separate Flutter project OR same Flutter project with route-guard. **Recommendation: separate Flutter project** (cleaner isolation, separate package name `org.anvatrix.admin`).

### 7.18.8 Phase 1 scope (V1 of platform_users)

✅ V1 sirf yeh ship karenge:
- `platform_users` table + `platform_owner` role
- Platform login on admin.anvatrix.org
- Tenant list + view + suspend + comp grant
- Billing reconciliation view
- Platform audit log

⏳ V2 (Phase 3+):
- `platform_admin`, `platform_support`, `platform_billing` roles
- Tenant data drill-down (with tenant consent flag)
- Refund workflow
- Bulk operations

---

## 7.19 Module: File Storage Architecture (Cloudflare R2)

> **Firebase Storage NAHI use karte.** Decision REVISED from MinIO → **Cloudflare R2**. Simpler, cheaper, zero maintenance, S3-compatible, free 10GB.

### 7.19.1 Stack

```
ANVATRIX BACKEND (Render / Railway / your VPS)
│
├── Postgres        ← Records, metadata, file URLs
├── Redis           ← Queue, cache
├── Node Express    ← API + S3 SDK pointing at R2
│
└── Cloudflare R2  ← Files (managed by Cloudflare)
    └── anvatrix-files (bucket)
        ├── tenants/{tenant_id}/
        │   ├── 2026/05/payslips/
        │   ├── 2026/05/recordings/
        │   ├── 2026/05/attachments/
        │   └── 2026/05/documents/
        └── tenants/{tenant_id_2}/...
```

### 7.19.2 Why Cloudflare R2 (Honest Comparison)

| Concern | R2 Answer |
|---|---|
| **Cost** | First 10 GB FREE. After: $0.015/GB/mo. **Egress FREE.** |
| **Setup time** | 15 minutes (sign up + bucket + API token) |
| **Maintenance** | ZERO (Cloudflare manages everything) |
| **Future stick?** | Cloudflare = $30B public company, 11 nines durability |
| **Vendor lock-in** | NONE — S3-compatible API. Migrate anywhere anytime. |
| **India data?** | Mumbai POP, fast access for Indian users |
| **Data sovereignty (DPDP)** | EU/US/APAC bucket region selection available |
| **Scalability** | Unlimited. Pay-per-use only. |

**Cost projection at scale:**
- 10 tenants × 1 GB = 10 GB → **FREE**
- 100 tenants × 2 GB = 200 GB → ₹250/mo
- 1000 tenants × 5 GB = 5 TB → ₹6,250/mo

vs MinIO self-hosted (REJECTED — kept here for historical context):
- VPS for storage: ~₹2,000-3,500/mo for 100 GB
- Backup VPS: ~₹500-800/mo
- Maintenance time: hours per month
- 3 AM disk failure: YOUR problem

**Bottom line:** R2 is cheaper AND easier AND more reliable AND zero maintenance.

### 7.19.3 vs Other Cloud Storage Options

| Service | Storage/GB | Egress | Verdict |
|---|---|---|---|
| **Cloudflare R2** ✅ | $0.015 | **FREE** | Winner |
| AWS S3 | $0.023 | $0.09 | Expensive egress |
| Backblaze B2 | $0.005 | $0.01 | Cheaper storage, slower |
| Firebase Storage | $0.026 | $0.12 | Most expensive |
| Wasabi | $0.006 | FREE | 30-day min storage, OK |
| DigitalOcean Spaces | $5/mo for 250GB | included | Simple but inflexible |

**Cloudflare R2 wins because zero egress fees.** When customers download their PDFs/recordings, we pay nothing. AWS would charge ~$80/TB egress.

### 7.19.4 Postgres role (metadata only)

```sql
-- Postgres stores ONLY metadata + URLs, never raw bytes
CREATE TABLE files (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       UUID NOT NULL REFERENCES tenants(id),
  category        TEXT NOT NULL,           -- 'payslip','recording','attachment','document','image','letter'
  subcategory     TEXT,                    -- 'offer_letter','relieving_letter','form_16','call_recording'
  
  -- File metadata
  original_filename TEXT,
  storage_key     TEXT NOT NULL UNIQUE,    -- 'tenant_1/2026/05/payslips/emp_42_may.pdf'
  storage_bucket  TEXT NOT NULL DEFAULT 'anvatrix-files',
  mime_type       TEXT NOT NULL,
  size_bytes      BIGINT NOT NULL,
  sha256_hash     TEXT NOT NULL,           -- tamper detection
  
  -- Optional encryption
  is_encrypted    BOOLEAN DEFAULT TRUE,
  encryption_key_id TEXT,                  -- KMS key reference
  
  -- Linked entity (polymorphic)
  related_type    TEXT,                    -- 'customer','employee','call','payroll_run','letter'
  related_id      UUID,
  
  -- Lifecycle
  uploaded_by     UUID,
  uploaded_at     TIMESTAMPTZ DEFAULT NOW(),
  expires_at      TIMESTAMPTZ,             -- for auto-delete (call recordings after 6 months)
  deleted_at     TIMESTAMPTZ,
  
  -- Access control
  visible_to_roles TEXT[] DEFAULT '{}',
  is_public_link   BOOLEAN DEFAULT FALSE
);

CREATE INDEX ix_files_tenant_category ON files(tenant_id, category, uploaded_at DESC) WHERE deleted_at IS NULL;
CREATE INDEX ix_files_tenant_related  ON files(tenant_id, related_type, related_id) WHERE deleted_at IS NULL;
CREATE INDEX ix_files_expiry          ON files(expires_at) WHERE expires_at IS NOT NULL AND deleted_at IS NULL;
```

### 7.19.5 Upload flow (presigned PUT — corrected)

**The previous version of this section proxied bytes through the backend (multer → buffer → putObject). That's wrong** — it defeats R2's zero-egress cost model, OOM-crashes the Node process on large files, and adds 2× bandwidth. The corrected pattern below uses presigned PUT URLs so the client uploads directly to R2.

**Two-step flow:**

```js
// STEP 1 — POST /v1/files/upload-url
// Client requests an upload URL with declared metadata.
async function getUploadUrl(req, res) {
  const { tenantId, userId } = req.auth;
  const { filename, mime, size_bytes, related_type, related_id, category } = req.body;

  // 1. Validate
  if (!ALLOWED_MIMES.includes(mime)) return res.status(422).json({ error: 'mime_not_allowed' });
  if (size_bytes > MAX_BYTES_FOR_PLAN[req.auth.plan]) return res.status(413).json({ error: 'too_large' });

  // 2. Pre-flight quota check
  const used = await getTenantStorageBytes(tenantId);
  if (used + size_bytes > planLimits[req.auth.plan].storage_bytes)
    return res.status(402).json({ error: 'storage_quota_exceeded' });

  // 3. Generate tenant-scoped storage key (server enforces tenants/{tid}/ prefix; client cannot override)
  const fileId = crypto.randomUUID();
  const ext = path.extname(filename).toLowerCase();
  const storageKey = `tenants/${tenantId}/${category}/${fileId}${ext}`;

  // 4. Create 'pending' metadata row (so confirm step has something to update)
  await req.db.query(`
    INSERT INTO anvatrix.files
      (id, tenant_id, storage_key, original_filename, mime_type, size_bytes,
       uploaded_by, related_type, related_id, status)
    VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,'pending')`,
    [fileId, tenantId, storageKey, filename, mime, size_bytes,
     userId, related_type, related_id]);

  // 5. Presigned PUT URL with strict conditions
  const command = new PutObjectCommand({
    Bucket: process.env.R2_BUCKET,
    Key: storageKey,
    ContentType: mime,                       // client MUST PUT with this Content-Type
    ContentLength: size_bytes,               // client MUST PUT with this size
    ChecksumAlgorithm: 'SHA256',             // R2 verifies object checksum server-side
    // NOTE: do NOT set ServerSideEncryption — R2 has server-side encryption on by default.
  });
  const uploadUrl = await getSignedUrl(s3Client, command, { expiresIn: 900 }); // 15 min

  return res.json({ file_id: fileId, upload_url: uploadUrl, storage_key: storageKey, expires_in: 900 });
}

// STEP 2 — POST /v1/files/:file_id/confirm
// After client PUTs to R2, it tells the backend the upload completed.
// Backend verifies the object exists in R2 + size matches + (optionally) checksum.
async function confirmUpload(req, res) {
  const { tenantId } = req.auth;
  const { file_id } = req.params;
  const { sha256_hash } = req.body; // client-computed; verified vs R2 metadata below

  // 1. Fetch the pending row (RLS scoped)
  const { rows } = await req.db.query(`
    SELECT * FROM anvatrix.files WHERE id=$1 AND status='pending'`, [file_id]);
  if (rows.length === 0) return res.status(404).json({ error: 'file_not_pending' });
  const meta = rows[0];

  // 2. HEAD the R2 object — verify it exists, size matches, checksum matches
  const head = await s3Client.send(new HeadObjectCommand({
    Bucket: process.env.R2_BUCKET, Key: meta.storage_key
  }));
  if (head.ContentLength !== meta.size_bytes) return res.status(422).json({ error: 'size_mismatch' });
  if (head.ChecksumSHA256 && sha256_hash && head.ChecksumSHA256 !== sha256_hash)
    return res.status(422).json({ error: 'checksum_mismatch' });

  // 3. Flip to 'active'
  await req.db.query(`
    UPDATE anvatrix.files
    SET status='active', sha256_hash=$2, confirmed_at=now()
    WHERE id=$1`, [file_id, head.ChecksumSHA256 || sha256_hash]);

  return res.json({ file_id, status: 'active' });
}
```

**Mandatory CORS configuration on the R2 bucket** (otherwise browser PUT will fail):

```json
[{
  "AllowedOrigins": [
    "https://crm.anvatrix.org",
    "https://admin.anvatrix.org"
  ],
  "AllowedMethods": ["PUT", "GET", "HEAD"],
  "AllowedHeaders": ["Content-Type", "Content-Length", "x-amz-checksum-sha256"],
  "ExposeHeaders": ["ETag"],
  "MaxAgeSeconds": 3600
}]
```

**V1 known gaps (acceptable for V1, planned V2):**
- No virus scanning at upload time (R2 doesn't have built-in AV; ClamAV gateway is V2)
- No automatic thumbnail generation (V2 via Cloudflare Images)
- No watermarking of recordings (V3 if regulated tenants ask)

### 7.19.6 Download flow (signed URLs)

```js
// GET /api/files/:id/download
async function downloadFile(req, res) {
  const file = await db.files.findById(req.params.id);
  
  // RLS already filtered by tenant_id; check role permission
  if (!canAccessFile(req.auth.role, file.visible_to_roles)) {
    return res.status(403).json({ error: 'forbidden' });
  }
  
  // Generate 15-minute signed URL
  const url = await s3Client.getSignedUrl('getObject', {
    Bucket: 'anvatrix-files',
    Key: file.storage_key,
    Expires: 900  // 15 min
  });
  
  // Audit log
  await logFileAccess(file.id, req.auth.user_id);
  
  // Direct redirect or return URL
  res.json({ url });
}
```

Client (Flutter) → Backend → signed URL → client fetches direct from Cloudflare R2. Backend doesn't proxy bytes (saves CPU + bandwidth + R2 has zero egress).

### 7.19.7 Retention & auto-deletion

Already in our 6-month call recording policy. Generalize:

```sql
-- Cron job (daily)
DELETE FROM files
WHERE expires_at < NOW()
AND deleted_at IS NULL;

-- Also delete from Cloudflare R2:
-- For each deleted row → s3Client.deleteObject(key)
```

Per category retention:
- Call recordings: 6 months
- Payslips: 8 years (IT Act audit)
- Form 16: 8 years
- Offer/Appointment letters: until exit + 7 years
- FNF/Relieving: forever
- Customer attachments: per tenant config (default 5 years)
- Lead chat attachments: 1 year

### 7.19.8 Backup strategy

```
Daily 02:00 UTC (per-tenant TZ where relevant):
  1. Postgres: Neon PITR (7-day window on Launch tier; 30-day on Scale)
     + nightly pg_dump → R2 (encrypted, AES-256, 30-day lifecycle)
  2. R2 files: built-in 11-nines durability via Cloudflare network replication
     + weekly rclone sync to Backblaze B2 (true off-site, different vendor)
  3. Both compressed + encrypted with restic
  4. Metadata backup includes file index, so recovery works

Weekly: restore drill (Neon branch from yesterday's PITR + restic restore from R2)
Monthly: end-to-end DR drill (full prod restore to staging environment)
Quarterly: third-party penetration test (Phase 2+)
```

**No WAL streaming to second VPS** — that's a self-hosted Postgres pattern; with Neon, PITR + branching replace it. See §7.22.12 for full DR plan.

### 7.19.9 Multi-tenant security

- **R2 prefix isolation (app-enforced):** R2 doesn't support S3-style bucket policies. Per-tenant prefix isolation is enforced in **application code** at presign time — every signed URL is generated with `tenants/{tenant_id}/` prefix; the R2 API token has full bucket access but app code refuses to sign URLs outside the caller's tenant. Leaked backend = all tenants exposed (mitigation: KMS per-tenant encryption in Phase 4)
- **Encryption at rest**: AES-256, per-tenant KMS keys (later, Phase 4)
- **Signed URLs**: 15-min expiry, can't be reused after that
- **Audit log**: every file access logged (`file_access_log` table)
- **Virus scanning**: ClamAV sidecar container
- **Max file size**: 100 MB default, configurable per plan
- **Allowed MIME types**: whitelist (PDF, images, docs, audio for recordings)

### 7.19.10 Phase 1 setup — Cloudflare R2 (15 minutes)

**Step-by-step:**

```
1. Sign up at cloudflare.com (free)
2. Cloudflare Dashboard → R2 (left sidebar)
3. Click "Create bucket" → name: "anvatrix-files"
   - Choose location: Asia-Pacific (closest to India)
4. Click "Manage R2 API Tokens" → Create API Token
   - Permission: Object Read + Write
   - Bucket: anvatrix-files
   - Copy: Account ID, Access Key ID, Secret Access Key
5. Add to backend .env:
   R2_ACCOUNT_ID=<your-account-id>
   R2_ACCESS_KEY_ID=<access-key>
   R2_SECRET_ACCESS_KEY=<secret>
   R2_ENDPOINT=https://<account-id>.r2.cloudflarestorage.com
   R2_BUCKET=anvatrix-files
6. Backend uses @aws-sdk/client-s3:
   const s3 = new S3Client({
     region: 'auto',
     endpoint: process.env.R2_ENDPOINT,
     credentials: {
       accessKeyId: process.env.R2_ACCESS_KEY_ID,
       secretAccessKey: process.env.R2_SECRET_ACCESS_KEY,
     },
   });
7. Test upload → done
```

**No Docker. No VPS for storage. No backups to manage. No 3AM alerts.**

### 7.19.11 Local development pattern

For local dev (no internet / fast iteration):

**Option A: Use real R2** with `anvatrix-files-dev` bucket (recommended)
- Same SDK, same code
- Free tier covers dev usage

**Option B: LocalStack** (free, S3-compatible local emulator)
```yaml
# docker-compose.dev.yml
services:
  localstack:
    image: localstack/localstack
    ports: ["4566:4566"]
    environment: { SERVICES: s3 }
```

**Option C: MinIO container** (recommended for offline dev only — NOT for production; production = R2 always)
```
Just for offline-only local dev (no internet), MinIO in Docker still useful — but prefer a real R2 dev bucket if internet is available, since prod is R2
But production = Cloudflare R2
```

### 7.19.12 Migration path (when scaling further)

When you scale to enterprise tier and want multi-region:

```
Day X: Migrate to AWS S3 (multi-region) or hybrid

Code change:
  Before: R2_ENDPOINT=https://<id>.r2.cloudflarestorage.com
  After:  endpoint removed, region: 'ap-south-1'
          AWS credentials added

One-time migration:
  rclone sync r2:anvatrix-files aws-s3:anvatrix-files-prod
```

Same S3 API = code unchanged. **This is the engineering brilliance of S3-compatible standard.**

---

## 7.20 Firebase — STRICTLY SCOPED (Reinforced)

> **Aap ne specifically clarify kiya. Document me ultra-clear rakhna.**

```
┌──────────────────────────────────────────────────────────┐
│              FIREBASE — ONLY FOR NOTIFICATIONS           │
├──────────────────────────────────────────────────────────┤
│                                                          │
│  ✅ USE FIREBASE FOR:                                     │
│    • FCM (Firebase Cloud Messaging)                     │
│      - Android push notifications                       │
│      - Web push notifications                           │
│      - iOS push notifications (Phase 4)                 │
│    • NOTHING ELSE                                        │
│                                                          │
│  ❌ DO NOT USE FIREBASE FOR:                              │
│    • Authentication       → JWT custom in Node          │
│    • User database        → Postgres                    │
│    • Firestore            → Postgres                    │
│    • Realtime Database    → Postgres LISTEN/NOTIFY      │
│    • Cloud Storage        → Cloudflare R2               │
│    • Cloud Functions      → Node backend                │
│    • Hosting              → Render/AWS/own VPS          │
│    • Analytics            → PostHog                     │
│    • Dynamic Links        → Deprecated by Google        │
│    • Remote Config        → Postgres + cache            │
│    • A/B Testing          → PostHog feature flags       │
│    • App Distribution     → Play Store directly         │
│    • Crashlytics          → Sentry (optional)           │
│                                                          │
│  FIREBASE SERVICES CONFIG:                               │
│    [✓] Firebase (project: anvatrix-crm)                 │
│    [✓] Push Notifications                                │
│    [ ] Firebase Auth          ← OFF                      │
│    [ ] Cloud Firestore        ← OFF                      │
│    [ ] Firebase Storage       ← OFF                      │
│    [ ] Cloud Functions        ← OFF                      │
│    [ ] Realtime Database      ← OFF                      │
│                                                          │
└──────────────────────────────────────────────────────────┘
```

**Architectural truth**:
- Backend sends FCM messages via firebase-admin SDK
- App receives FCM token, registers with backend
- App receives notifications, displays them
- All notification data + history stays in Postgres
- All user data NEVER touches Firebase

If at any point a Flutter widget or integration tries to use Firebase Auth or Firestore — **immediately disable**. Confusion here = data leak risk.

### Firebase env vars + setup checklist

- Backend `.env`:
  - `FIREBASE_SERVICE_ACCOUNT_PATH=./firebase-service-account.json` (gitignored)
  - `FIREBASE_PROJECT_ID=anvatrix-crm`
- Flutter project setup (Phase 1 Sprint 1):
  - Web config loaded from `firebase-web-config.json` (apiKey, authDomain, projectId, storageBucket, messagingSenderId, appId, vapidKey)
  - Android: `google-services.json` placed in `android/app/` directory (Flutter auto-handles on build)
  - VAPID public key required for web push (already in `firebase-web-config.json`)
  - iOS (deferred to Phase 5): `GoogleService-Info.plist` in `ios/Runner/`
- Rationale (why ONLY FCM): vendor lock-in risk, multi-tenant RLS impossible with Firestore, cost (Firestore reads/writes vs Postgres unlimited), audit ownership (Firebase logs are not exportable to our compliance pipeline).

---

## 7.21 Module: Background Jobs & Scheduled Work

### 7.21.1 Job framework

**Locked choice:** `BullMQ + ioredis` (V1) → Kafka + workers (V3+ at >10k jobs/min).

Why BullMQ:
- Redis-backed, durable, retry-aware
- Native priorities, delays, repeatable jobs (cron-equivalent)
- Per-tenant queues via `queue:${tid}:${type}` namespacing
- Bull Board UI for ops debugging

Alt considered: `pg-boss` (Postgres-only, no Redis dep). Trade-off: simpler ops but lower throughput. Re-evaluate at V3.

### 7.21.2 Job categories

| Category | Frequency | Examples |
|---|---|---|
| Communications | event-driven | WhatsApp/SMS/email send, FCM push, webhook delivery |
| Periodic | cron | Daily digest (8:30 IST per-tenant TZ), monthly leave accrual, weekly health score |
| Long-running | on-demand | Bulk import (10k+ rows), payroll run, report regen, R2 file cleanup |
| Retry chains | event-driven | Razorpay webhook idempotency, webhook delivery backoff |
| Cleanup | nightly | idempotency_keys expiry, audit_logs partition rotation, refresh_tokens revoke |

### 7.21.3 Per-tenant timezone

- Every periodic job that triggers a tenant-facing event MUST use the tenant's timezone (`tenants.timezone`, default `Asia/Kolkata`)
- Daily digest at 8:30 IST → expand to per-tenant 8:30 in their TZ; use `date-fns-tz`
- Quiet hours (§7.6, §7.8): per-tenant configurable, default 21:00–10:00 local

### 7.21.4 Job observability

- Every job logs `request_id`, `tenant_id`, `job_id`, `duration_ms`, `status` to structured log (pino → Sentry/Logflare)
- Per-tenant dashboard: jobs/min, p99 latency, failure rate
- Failed-job DLQ (dead-letter queue) with manual retry + replay endpoints

### 7.21.5 Scheduled-job table (audit + idempotency)

```sql
CREATE TABLE anvatrix.job_runs (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id    UUID REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,  -- NULL for platform jobs
  job_type     TEXT NOT NULL,
  job_key      TEXT NOT NULL,                -- e.g. 'leave_accrual_2026-05'
  status       TEXT NOT NULL CHECK (status IN ('queued','running','succeeded','failed','retrying')),
  attempt      INTEGER NOT NULL DEFAULT 1,
  error_msg    TEXT,
  started_at   TIMESTAMPTZ,
  finished_at  TIMESTAMPTZ,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, job_type, job_key)       -- idempotency
);
```

### 7.21.6 Cron-driven jobs (V1 set)

| Job | Cadence | Owner |
|---|---|---|
| `cleanup_idempotency_keys` | nightly 02:00 UTC | platform |
| `cleanup_expired_refresh_tokens` | nightly 02:30 UTC | platform |
| `rotate_audit_logs_partition` | 1st of month 01:00 UTC | platform |
| `leave_accrual_monthly` | 1st of month 02:00 local TZ | per-tenant |
| `daily_digest` | 08:30 local TZ | per-tenant |
| `attendance_close_yesterday` | 00:30 local TZ | per-tenant |
| `tenant_health_score_recompute` | weekly Sun 03:00 UTC | platform |
| `webhook_retry_scanner` | every 1 min | platform |
| `r2_cleanup_soft_deleted` | nightly 04:00 UTC | platform |
| `trial_expiry_reminder_emails` | hourly | platform |
| `dpdp_hard_delete_cron` | nightly 05:00 UTC | platform |

---

## 7.22 Module: World-Class Standards (Gap Closure)

> Plan audit me 10 critical gaps mile. Har ek ke liye duniya ki best companies ka tarika adopt kiya. Yeh sections Anvatrix ko **enterprise-grade** banate hain, hobby-project nahi.

### 7.22.1 Idempotency Keys (Stripe pattern)

**Gap:** Network glitch ke time client retry karega → duplicate customer create / duplicate payment. Indian rural connectivity poor — yeh real risk hai.

**How Stripe solves it:** Every write API accepts `Idempotency-Key: <uuid>` header. Server stores key + result for 24 hours. Retry with same key returns cached result, no double-write.

**Anvatrix adoption:**

```sql
CREATE TABLE idempotency_keys (
  key             TEXT PRIMARY KEY,
  tenant_id       UUID NOT NULL,
  user_id         UUID,
  request_hash    TEXT NOT NULL,        -- SHA-256 of request body
  response_status INTEGER,
  response_body   JSONB,
  created_at      TIMESTAMPTZ DEFAULT NOW(),
  expires_at      TIMESTAMPTZ DEFAULT NOW() + INTERVAL '24 hours'
);
CREATE INDEX ix_idem_expiry ON idempotency_keys(expires_at);
```

```js
// Middleware
async function idempotency(req, res, next) {
  if (!['POST','PUT','PATCH'].includes(req.method)) return next();
  const key = req.headers['idempotency-key'];
  if (!key) return next(); // optional but recommended
  
  const existing = await db.idempotency_keys.findOne({ key });
  if (existing) {
    if (existing.request_hash !== hash(req.body)) {
      return res.status(422).json({ error: 'idempotency_key_reused_with_different_payload' });
    }
    return res.status(existing.response_status).json(existing.response_body);
  }
  
  // Capture response and store
  const originalJson = res.json.bind(res);
  res.json = (body) => {
    db.idempotency_keys.insert({
      key, request_hash: hash(req.body),
      response_status: res.statusCode, response_body: body
    });
    return originalJson(body);
  };
  next();
}
```

Flutter client → generate UUID per action → retry safe.

### 7.22.2 Real-time Sync (Linear pattern)

**Gap:** Two agents work on same lead simultaneously. One updates stage, other doesn't see it until refresh. Conflicts. Confusion.

**How Linear solves it:** WebSocket + CRDT-based sync. Every change broadcast to connected clients. UI updates instantly across devices.

**Anvatrix adoption (simpler than Linear, sufficient for SMB):**

```
Postgres LISTEN/NOTIFY → backend → Server-Sent Events (SSE) → Flutter client
```

```sql
-- Trigger on customer changes
CREATE OR REPLACE FUNCTION notify_customer_change() RETURNS TRIGGER AS $$
BEGIN
  PERFORM pg_notify('customer_change', json_build_object(
    'tenant_id', NEW.tenant_id,
    'customer_id', NEW.id,
    'action', TG_OP,
    'changed_fields', to_jsonb(NEW) - to_jsonb(OLD)
  )::text);
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER customer_change_notify
  AFTER INSERT OR UPDATE OR DELETE ON customers
  FOR EACH ROW EXECUTE FUNCTION notify_customer_change();
```

```js
// Backend SSE endpoint
app.get('/api/realtime/subscribe', auth, (req, res) => {
  res.setHeader('Content-Type', 'text/event-stream');
  res.setHeader('Cache-Control', 'no-cache');
  
  const client = db.subscribe('customer_change');
  client.on('notification', (msg) => {
    const data = JSON.parse(msg.payload);
    if (data.tenant_id !== req.auth.tenant_id) return; // tenant-scoped
    res.write(`data: ${JSON.stringify(data)}\n\n`);
  });
  
  req.on('close', () => client.unsubscribe());
});
```

**Phase 2 add karenge** — Phase 1 me polling fine.

### 7.22.3 Command Palette (Linear / Notion pattern)

**Gap:** Power users want fast navigation. "Cmd+K" karke kuch bhi search/action.

**How Linear solves it:** Cmd+K opens fuzzy-search overlay. Type "create lead" → form opens. Type customer name → jump to detail. Type "change theme" → settings open.

**Anvatrix adoption:**

```
Mobile: Long-press app icon → quick actions
Web: Cmd+K (Mac) / Ctrl+K (Windows)

Searchable items (per user role):
- Pages (jump to Customer/Lead/Pipeline/Reports)
- Customers (by name, phone, email)
- Tasks (by title)
- Actions ("New Customer", "Import CSV", "Send WhatsApp")
- Settings ("Change Password", "Logout")
- Help articles
```

Phase 3+ implementation, but mention in V1 design so we don't paint ourselves into corner.

### 7.22.4 Webhooks for Tenants (Stripe / Slack pattern)

**Gap:** Tenant's developer wants to integrate Anvatrix with their existing software (Tally, ERP, custom dashboard). No webhook = polling, slow.

**How Stripe solves it:** Per-account webhook endpoints. Subscribe to events (`customer.created`, `payment.succeeded`). Stripe POSTs JSON to your URL. Signed with HMAC. Retries with exponential backoff. Full event history visible.

**Anvatrix adoption:**

```sql
CREATE TABLE tenant_webhooks (
  id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id         UUID NOT NULL REFERENCES tenants(id),
  url               TEXT NOT NULL,
  secret            TEXT NOT NULL,           -- HMAC signing key
  events            TEXT[] NOT NULL,         -- ['customer.created', 'deal.won', ...]
  is_active         BOOLEAN DEFAULT TRUE,
  last_success_at   TIMESTAMPTZ,
  last_failure_at   TIMESTAMPTZ,
  consecutive_failures INTEGER DEFAULT 0,
  created_at        TIMESTAMPTZ DEFAULT NOW()
);

CREATE TABLE webhook_deliveries (
  id              UUID PRIMARY KEY,
  tenant_id       UUID NOT NULL,
  webhook_id      UUID NOT NULL REFERENCES tenant_webhooks(id),
  event_type      TEXT NOT NULL,
  event_id        UUID NOT NULL,           -- idempotency
  payload         JSONB NOT NULL,
  attempt_count   INTEGER DEFAULT 0,
  http_status     INTEGER,
  response_body   TEXT,                    -- last 4KB
  delivered_at    TIMESTAMPTZ,
  next_retry_at   TIMESTAMPTZ,
  status          TEXT                      -- pending/delivered/failed/dead
);
```

**Events tenants can subscribe to:**
- `customer.created`, `customer.updated`, `customer.deleted`, `customer.assigned`
- `customer.stage_changed`
- `deal.won`, `deal.lost`
- `call.missed`, `call.completed`
- `employee.joined`, `employee.left`
- `payment.succeeded`, `payment.failed`
- `payroll.run.completed`

**Retry policy:** Exponential backoff 1m → 5m → 30m → 2h → 6h → 24h, then dead.

**HMAC signature:** `X-Anvatrix-Signature: t=<ts>,v1=<hmac_sha256(secret, ts + body)>`

Phase 3 ship karenge — opens integration ecosystem.

### 7.22.5 API Versioning (Stripe pattern)

**Gap:** Year 2 me CRM API change karna padega. Customers ke code break karenge.

**How Stripe solves it:** Every API request includes version date: `Stripe-Version: 2024-10-28`. Server maintains backward compat for years. New customers get latest, old customers stuck on their version until they migrate.

**Anvatrix adoption:**

```
Headers:
  Anvatrix-Api-Version: 2026-05-28  (date-based version)
  
Server-side:
  Versions stored as transformers
  Internal data always in latest schema
  Response transformed to requested version
  
Migration path:
  Customer can upgrade version via /api/account/api-version
  Changelog shows breaking changes per version
```

Phase 3+ implementation. Document approach now.

### 7.22.6 Onboarding & Empty States (Linear / Notion pattern)

**Gap:** Tenant signs up → blank screen → "Now what?" → churn.

**How Linear solves it:** 
- Step-by-step tour on first login (Welcome → Create project → Add issue → Invite team)
- "Try a demo" with seeded sample data
- Beautiful empty states ("No tasks yet. Here's how to add your first one.")
- Progress checklist ("3 of 8 setup steps complete")

**Anvatrix adoption (Phase 1 Sprint 14 deliverable):**

```
Onboarding Wizard (forced on first login, dismissible):
  Step 1: Welcome — Hi {{name}}, let's set up your CRM
  Step 2: Add your first branch (location, GPS, address)
  Step 3: Add your first employee
  Step 4: Set up your pipeline (industry template applied)
  Step 5: Add your first lead manually
  Step 6: (Optional) Import existing leads from Excel
  Step 7: Send first WhatsApp template
  Step 8: 🎉 You're ready!

Progress widget in sidebar: "5/8 setup complete"

Sample Data Mode (toggle in settings):
  - New tenant gets 25 sample customers (fake names like "Ravi Kumar")
  - 5 sample employees
  - 3 sample deals in different stages
  - Sample call logs
  - User can play with everything
  - One-click "Clear sample data" before going live
```

Empty states everywhere:
- "No leads yet. Add your first lead or import from Excel" + 2 CTA buttons
- "No tasks today. Time to chase some warm leads?" + leaderboard
- "No customers this week. Check your lead sources." + integration guide

### 7.22.7 In-App Help & Documentation (Intercom / Stripe pattern)

**Gap:** Users stuck → search Google → can't find Anvatrix docs → email support → 24h wait → churn.

**How Stripe solves it:** /docs is world-class. Inline help in dashboard. Code snippets for every action. AI-powered search. Community forum.

**How Intercom solves it:** In-app help widget. Articles searchable. Live chat fallback. Bot can answer FAQs.

**Anvatrix adoption:**

```
1. Built-in help widget (bottom-right corner):
   - Search articles
   - Chat with support (initially: founder email; later: dedicated team)
   - "Watch tutorial" videos
   
2. Inline help:
   - Tooltips on every complex field
   - "?" icons that open help articles
   - Context-aware: on Pipeline page, suggest "Pipeline best practices" article
   
3. Self-serve help center at help.anvatrix.org:
   - Articles organized by industry
   - Video tutorials (under 2 min each)
   - Step-by-step guides with screenshots
   - Tool: Notion published as public site (Free) OR docs.page (Markdown→site)
   
4. AI assistant (Phase 4):
   - "Anvatrix Copilot" — answers any question
   - Trained on docs + customer queries
   - Falls back to human if confused
```

Phase 1 ship krenge: help widget + basic articles. Phase 4: AI Copilot.

### 7.22.8 Audit Logs Visible to Tenant Admins (HubSpot / Salesforce pattern)

**Gap:** Customer asks "who changed this lead's stage yesterday?" — tenant admin has no answer. Internal mistrust.

**How HubSpot solves it:** Every change tracked. Tenant admin can view audit log per customer, per user, per action. Filter, search, export.

**Anvatrix adoption (already have `audit_logs` table, need UI):**

```
Phase 2 deliverable: AuditLogPage
- Tenant admin sees: who, what, when, before/after JSON
- Filter by: user, action, date range, target table
- Export to CSV
- Per-customer audit "View History" button
- Retention: 1 year for Starter, 3 years Growth, 7 years Enterprise (per plan)
```

### 7.22.9 Observability (Datadog / Honeycomb pattern)

**Gap:** Production bug → user complains → we have no idea why. No metrics, no logs, no traces.

**How Stripe solves it:** OpenTelemetry tracing throughout. Structured JSON logs. Custom metrics. SLOs with error budgets. PagerDuty for critical.

**Anvatrix adoption (cost-conscious for SMB stage):**

```
Layer 1 — Logging (Phase 1):
  - Structured logs via `pino` (JSON)
  - Log levels: trace/debug/info/warn/error/fatal
  - Per-request: request_id, tenant_id, user_id, method, path, status, latency
  - Sent to: Logflare (free 12k records/day) OR stdout (parsed by Render)
  - Production: Datadog when 100+ tenants ($)

Layer 2 — Error tracking (Phase 1):
  - Sentry (free tier: 5k events/month)
  - Backend: @sentry/node
  - Flutter: sentry_flutter
  - Auto-capture exceptions + breadcrumbs

Layer 3 — Metrics (Phase 2):
  - prom-client (Prometheus format)
  - Tracked: req/sec, p50/p95/p99 latency, error rate, queue depth, DB pool usage
  - Visualized: Grafana Cloud free tier (3 dashboards)

Layer 4 — Tracing (Phase 3+):
  - OpenTelemetry
  - Export to Honeycomb (free 20M events/mo) or Datadog
  - Trace per request through HTTP → DB → external API → response

Layer 5 — Alerts (Phase 1):
  - UptimeRobot free (50 monitors): backend down, payment fail
  - Sentry alerts: error rate >X
  - Critical → SMS + WhatsApp to founder
```

**SLOs (Service Level Objectives) for production:**
- Backend uptime: 99.9% (43 min/month downtime budget)
- API latency p95: <500ms
- Push notification delivery: 95% within 30s
- Error rate: <0.1%

### 7.22.10 Feature Flags & Gradual Rollouts (LaunchDarkly / GitHub pattern)

**Gap:** New feature ships → breaks production → impacts ALL tenants → emergency rollback.

**How GitHub solves it:** Feature flags everywhere. Roll out new features to:
- 1% of users (canary)
- Internal team only
- Specific tenant
- Specific plan tier

If broken: flip flag, instant rollback, no deploy needed.

**Anvatrix adoption:**

```sql
CREATE TABLE feature_flags (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  key             TEXT UNIQUE NOT NULL,        -- 'new_lead_inbox', 'ai_followup_suggestions'
  description     TEXT,
  enabled_globally BOOLEAN DEFAULT FALSE,
  enabled_for_plans TEXT[],                    -- ['growth','enterprise']
  enabled_for_tenants UUID[],                  -- specific tenants
  rollout_percentage INTEGER DEFAULT 0,        -- 0-100, gradual rollout
  created_at      TIMESTAMPTZ DEFAULT NOW()
);

-- Usage in code:
if (await isFlagEnabled('ai_followup_suggestions', req.auth)) {
  // show AI suggestions
}
```

**Pattern:**
1. Build feature behind flag (OFF)
2. Deploy to production (no user impact)
3. Enable for internal test tenant
4. Enable for 10% rollout
5. Monitor metrics
6. If good → 100% rollout
7. After 1 month stable → remove flag

This is **how every modern SaaS company ships safely.**

### 7.22.11 Customer Health Scoring (HubSpot / Pendo pattern)

**Gap:** Tenant cancels next month — we had no warning. Could have intervened.

**How HubSpot/Pendo solves it:** Per-tenant health score (0-100) based on:
- Login frequency (declining = red flag)
- Feature adoption (using core features?)
- Support tickets (high volume = unhappy)
- Plan limit utilization (overuse = upsell, underuse = churn risk)
- NPS responses
- Payment status

Customer success team gets daily list of "at risk" tenants → proactive outreach.

**Anvatrix adoption (Phase 4):**

```sql
CREATE TABLE tenant_health_scores (
  id                  UUID PRIMARY KEY,
  tenant_id           UUID NOT NULL UNIQUE REFERENCES tenants(id),
  score               INTEGER NOT NULL,        -- 0-100
  trend               TEXT,                    -- 'improving','stable','declining'
  signals             JSONB,                   -- per-signal breakdown
  risk_level          TEXT,                    -- 'green','yellow','red'
  last_calculated_at  TIMESTAMPTZ
);

-- Nightly cron computes from:
-- login_frequency, feature_adoption, support_tickets, usage_vs_limit,
-- last_billing_status, NPS_score, days_since_signup
```

**Phase 4 deliverable.** Drives customer success workflow.

### 7.22.12 Disaster Recovery & Backup Strategy (Stripe / AWS pattern)

**Gap:** VPS dies → all customer data lost → company over.

**How top companies solve it:** RTO (Recovery Time Objective) + RPO (Recovery Point Objective) defined. Multi-region. Automated DR drills.

**Anvatrix adoption (Neon-native, cost-aware):**

```
RTO target: 4 hours (V1) → 1 hour (V3)
RPO target: 1 hour (max 1 hour data loss)

Backup tiers — Neon Postgres (NOT self-hosted; WAL-to-VPS does not apply):
  Tier 1 (Hot): Neon PITR (Point-In-Time Recovery)
    - Built-in to Neon Launch tier ($19/mo) — 7 days PITR
    - Neon Scale tier — 30 days PITR
    - Restore via Neon branching: create new branch from any timestamp in window
    - RPO: ~1 minute (Neon WAL streams to S3 continuously)
    - Cost: included in Neon plan
  
  Tier 2 (Warm): Nightly pg_dump to Cloudflare R2
    - Encrypted (AES-256), tagged with date + DB version
    - 30-day retention via R2 lifecycle rule
    - Cost: ~$1/mo (R2 storage; zero egress for restore)
  
  Tier 3 (Cold): Weekly encrypted archive to Backblaze B2 (off-site)
    - 90-day retention
    - Compliance + worst-case "Neon goes down" recovery
    - Cost: ~$2/mo

Cloudflare R2 files:
  - R2 has built-in replication across Cloudflare's network (11 nines durability marketing claim)
  - Additional: weekly rclone sync to Backblaze B2 (different vendor — true off-site)
  - Tenant-deletion → R2 prefix purge job (queued worker walks tenants/{tid}/ in batches)

Monthly (NOT quarterly — billing-critical product): Test restore from backup. Update runbook.
```

**Production checklist Sprint 14 ke pehle:**
- ⬜ Neon PITR window verified (7 days minimum) — owner: Vipin (provision the prod Neon Launch tier)
- ⬜ Nightly pg_dump → R2 cron — SCRIPT AUTHORED (`backend/scripts/backup-db.sh`, Day 68); deploy/schedule/test = owner: Vipin
- ⬜ Weekly R2 → Backblaze rclone — SCRIPT AUTHORED (`backend/scripts/mirror-r2-b2.sh`, Day 68); Backblaze B2 account NOT yet provisioned (owner: Vipin)
- 🟡 Restore drill — DOCUMENTED in `RUNBOOK.md` (Day 68); the drill itself is owner-hand (a disposable Neon branch / `dr-drill/` R2 prefix) once prod infra exists
- 🟡 DR runbook — `RUNBOOK.md` at the REPO ROOT (single source of truth, NOT Notion); console screenshots = owner-hand
- ✅ On-call rotation defined (Vipin + 1 backup; PagerDuty free tier at V2)
- ⬜ Tenant deletion → R2 prefix purge worker — DEFERRED v1.1; interim = the manual two-bucket procedure in `RUNBOOK.md` (owner: Vipin)

**Note:** "WAL streaming to second VPS" was a self-hosted-Postgres pattern; with Neon, PITR + branching replace it entirely. Do NOT provision a "read replica VPS" — Neon's compute autoscaling handles read load.

---

## 7.23 Module: Custom Fields

**Decision for V1: Hardcoded per industry template** (option B from gap analysis).

Each industry template ships with pre-defined fields. Custom fields stored in `customers.custom_fields JSONB` for queryable flexibility.

**Phase 3:** Add tenant-configurable custom field definitions table:
```sql
CREATE TABLE tenant_custom_field_definitions (
  id              UUID PRIMARY KEY,
  tenant_id       UUID NOT NULL,
  field_key       TEXT NOT NULL,     -- 'gold_rate_pref'
  field_label     TEXT NOT NULL,     -- 'Gold Rate Preference'
  field_type      TEXT NOT NULL,     -- 'string','number','date','enum','multi_select'
  options         JSONB,             -- for enum/multi_select
  required        BOOLEAN DEFAULT FALSE,
  position        INTEGER,
  UNIQUE (tenant_id, field_key)
);
```

Dynamic form generation reads this table at runtime.

---

# 8. Industry Templates

## 8.1 Template structure (JSON config)

```json
{
  "template_id": "real_estate_broker_v1",
  "version": "1.0",
  "industry": "real_estate",
  "pipelines": [
    {
      "name": "Primary Sales",
      "stages": [
        { "key": "inquiry", "label": "Inquiry", "color": "#94A3B8", "sla_hours": 0.5 },
        { "key": "qualified", "label": "Qualified", "color": "#60A5FA", "sla_hours": 24 },
        { "key": "site_visit_booked", "label": "Site Visit Booked", "color": "#FBBF24", "sla_hours": 48 },
        { "key": "visited", "label": "Visited", "color": "#A78BFA", "sla_hours": 24 },
        { "key": "negotiation", "label": "Negotiation", "color": "#F472B6", "sla_hours": 72 },
        { "key": "token_paid", "label": "Token Paid", "color": "#34D399", "sla_hours": 168 },
        { "key": "booking", "label": "Booking", "color": "#10B981" },
        { "key": "registration", "label": "Registration", "is_won": true }
      ]
    }
  ],
  "custom_fields": [
    { "key": "budget_min", "label": "Budget Min", "type": "currency_inr", "required": true },
    { "key": "budget_max", "label": "Budget Max", "type": "currency_inr", "required": true },
    { "key": "locality_preference", "type": "multi_select" },
    { "key": "configuration", "type": "enum", "options": ["1BHK","2BHK","2.5BHK","3BHK","4BHK","Villa","Plot"] },
    { "key": "purpose", "type": "enum", "options": ["Investment","End-Use","Rental"] },
    { "key": "loan_required", "type": "boolean" },
    { "key": "rera_number_shown", "type": "string", "audit": true, "required_for_outbound": true }
  ],
  "default_tags": ["hot","warm","cold","NRI","investor","end_user","walk_in","loan_dependent","urgent","repeat_buyer","referral"],
  "workflows": [
    {
      "name": "Portal lead auto-ack",
      "trigger": { "event": "lead_created", "source_in": ["99acres","magicbricks","housing"] },
      "actions": [
        { "type": "assign_round_robin", "criteria": "locality_match" },
        { "type": "send_whatsapp_template", "template_id": "wa_re_ack_v1", "delay_seconds": 0 },
        { "type": "create_task", "title": "Call within 30 min", "due_in_minutes": 30 }
      ]
    }
  ],
  "reports": [
    { "key": "site_visit_conversion", "type": "funnel" },
    { "key": "builder_lead_distribution", "type": "matrix" },
    { "key": "source_roi", "type": "comparison" }
  ],
  "compliance": {
    "rera_disclosure_required": true,
    "outbound_window": "08:00-21:00 IST"
  },
  "notifications": {
    "birthday": { "enabled": true, "channel": "whatsapp", "time": "09:00" },
    "festivals": ["diwali","akshaya_tritiya","gudi_padwa","onam","pongal"]
  }
}
```

## 8.2 The 10 industry templates

### 1. Real Estate (₹1,499/user/mo)
- **Pipeline:** Inquiry → Qualified → Site Visit Booked → Visited → Negotiation → Token Paid → Booking → Registration
- **Fields:** budget_min/max, locality_preference, configuration (1BHK..Villa), purpose, loan_required, possession_timeline, RERA number
- **Workflows:** Portal auto-capture, site visit kit, post-visit follow-up
- **Reports:** Site visit conversion, builder distribution, source ROI, pipeline value
- **Compliance:** RERA Section 9, Maharashtra RERA fee disclosure

### 2. Edu-tech / Coaching (₹999/user/mo)
- **Pipeline:** Inquiry → Counselled → Demo Taken → Fee Discussion → Enrolled → Active → Renewed/Dropped
- **Fields:** student_name, parent_name, grade, course_interested, target_exam, fee_budget, batch_timing_pref, competitor
- **Workflows:** 5-min SLA WhatsApp ack, demo sequence, fee follow-up with scholarship offers
- **Reports:** Enrollment funnel, course conversion, counsellor leaderboard

### 3. Insurance Brokers (₹1,199/user/mo)
- **Pipeline:** Inquiry → Need Analysis → Quote Sent → Negotiation → Policy Issued → Renewal Pipeline
- **Fields:** policy_type, existing_policies, family_members, claim_history, renewal_due_date
- **Workflows:** Renewal cascade (90d/60d/30d/15d), cross-sell trigger, birthday upgrade pitch
- **Reports:** Renewal pipeline, cross-sell rate, commission tracking
- **Compliance:** IRDAI Brokers Regulations 2018

### 4. Jewellery / Retail (₹1,299/store/mo flat)
- **Pipeline:** Walked In → Showed Interest → Quote → Negotiation → Purchased → Repeat Cycle
- **Fields:** occasion, gold_preference, anniversary, spouse_birthday, lifetime_value, scheme_member
- **Workflows:** Walk-in capture (tablet at counter), Akshaya Tritiya muhurat campaign, anniversary triggers
- **Reports:** Festival analytics, top customers by LTV, repeat purchase rate
- **Compliance:** PMLA for cash >₹2L

### 5. Loan Agents / DSA (₹899/user/mo)
- **Pipeline:** Inquiry → Eligibility Check → Document Collection → Application → Sanction → Disbursement → Closure
- **Fields:** loan_type, loan_amount, CIBIL_score, monthly_income, employment_type, bank_preference, commission_amount
- **Workflows:** Doc collection sequence, sanction-to-disbursement reminders, 11-month refinance trigger
- **Reports:** Disbursement pipeline, drop-off per stage, commission tracking, bank approval rate
- **Compliance:** RBI Master Direction on Outsourcing, KYC norms

### 6. Hospital / Clinic (₹1,499/clinic/mo flat)
- **Pipeline:** Inquiry → Appointment Booked → Visited → Treatment Plan → Treatment Underway → Discharged → Follow-up
- **Fields:** chief_complaint, doctor_preference, urgency, insurance_provider, last_visit_date, treatment_plan_value
- **Workflows:** Confirmation cascade, no-show recovery, annual checkup reminder
- **Reports:** Appointment fill rate, no-show rate, repeat patient %, source CAC
- **Compliance:** DPDP health data, Clinical Establishments Act

### 7. Recruitment / Staffing (₹1,799/recruiter/mo)
- **Pipeline:** Requirement → Sourcing → Shortlisted → Submitted → Interview Scheduled → Offer → Joined → Retention
- **Fields:** role_title, client_company, skills_required, experience_min/max, notice_period_days, offer_amount, retention_milestones
- **Workflows:** Submission tracking, joining nurture (D-7/D-3/D-1), retention surveys (D+30/90/180)
- **Reports:** Time-to-hire, source ROI, recruiter productivity, drop-off post-offer

### 8. B2B SaaS Sales (₹2,499/user/mo)
- **Pipeline:** Lead → MQL → SQL → Demo → Trial → Negotiation → Won → Onboarded → Renewal
- **Fields:** company_size, decision_maker_title, current_tool, ACV_inr, contract_term, champion_email
- **Workflows:** MQL-to-SQL handoff, demo sequence, renewal cycle (T-90/60/30)
- **Reports:** Pipeline by stage + ACV, deal velocity, MRR/ARR growth, pipeline coverage

### 9. Manufacturing / Industrial (₹1,299/user/mo)
- **Pipeline:** Inquiry → RFQ Received → Quote Sent → Visit/Sample → Order Placed → Delivered → Payment Collected
- **Fields:** industry_segment, product_needed, quantity_uom, payment_terms, delivery_timeline, GSTIN, credit_limit
- **Workflows:** IndiaMART auto-capture, reorder predictor, payment chase (T+30/45/60)
- **Reports:** Order value pipeline, DSO, top customers by LTV, quote-to-order conversion
- **Compliance:** GST e-invoicing (>₹5Cr), e-way bills, MSME 45-day rule

### 10. Collection / Recovery NBFC (₹2,299/agent/mo)
- **Pipeline:** Assigned → Skip Traced → Contacted → Promise to Pay → Partial Payment → Full Recovery → Settled → Legal Notice
- **Fields:** principal_amount, outstanding_total, DPD, last_payment_date, reason_for_default, bucket (0-30/31-60/...)
- **Workflows:** Dialer + 7AM-7PM window guard, PTP cascade, settlement workflow
- **Reports:** Collection efficiency, aging buckets, recovery %, PTP fulfillment %, compliance audit
- **Compliance:** RBI Fair Practices Code 2024+, FACE Code, language restrictions

## 8.3 Universal patterns (apply to ALL templates)

- **Birthday/Anniversary** — auto-WhatsApp at 9 AM
- **Regional festivals** — Diwali, Holi, Eid, Pongal, Onam (segmented by city/religion)
- **Repeat customer recognition** — VIP tag auto-applied
- **Referral attribution** — `referred_by_customer_id` field
- **Re-engagement** — 60/90 day silence triggers "we miss you" sequence
- **DND scrub** — TRAI compliance
- **Family relationship graph** — Indian SMBs treat customers as families

---

# 9. Subscription Plans & Pricing

## 9.1 Pricing tiers

| Plan | Price | Users | Features |
|---|---|---|---|
| **Free (forever)** | ₹0 | 3 | Lead inbox (Excel + manual + webhook), basic CRM, 500 leads cap, no calls, no WhatsApp |
| **7-day Trial (of Starter)** | ₹0 for 7 days | 10 | Full Starter features for 7 days; trial → Free OR paid on day 8 |
| **Starter** | ₹799/user/mo | 10 | + WhatsApp BSP, 2,000 leads, basic automations, Excel import, 500 WA msgs/mo, 99.5% SLA |
| **Growth** | ₹999/user/mo | 50 | + Call recording sync, advanced workflows, AI follow-ups, reports, 8,000 WA msgs/mo, 99.9% SLA |
| **Enterprise** | ₹1,499/user/mo | Unlimited | + ERP integration, dedicated success manager, custom workflows, 99.95% SLA, India-resident DB option |

> **Free vs Trial:** Free is the forever-free plan with limited features. 7-day Trial is a time-limited evaluation of Starter — on day 8, tenant chooses Free (downgrade) or paid (Starter/Growth). They're two different things.

> **💰 Pricing (decided 2026-06-05, Vipin — supersedes the original table figures above):** Live plan prices are **per-seat/mo — Starter ₹799 · Growth ₹999 · Enterprise ₹1,499** (Razorpay subscription `quantity = seats`, capped at each plan's user limit; **source of truth = `backend/db/schema.sql` plan seed** + `seed-razorpay-plans.js` ×100→paise + `billing.js` `quantity: seats`). The earlier ₹1,499 / ₹2,999 / ₹4,999 figures are intentionally NOT used — deliberate low-entry positioning for Indian SMBs. ⚠️ **Two pricing frameworks coexist in this blueprint:** §9.1 plan-tiers (IMPLEMENTED + billed) vs §8.2 per-industry prices (Real Estate ₹1,499 / Edu ₹999 / Loan ₹899 / Jewellery ₹1,299·store — POSITIONING only, NOT billed). Reconcile the two before building a public pricing page. ⚠️ The signup wizard renders "₹799 /mo" (reads as flat) while billing is per-seat — verify the paid-conversion screen (`billing_page`) communicates per-seat clearly before charging real cards (Day 70).

## 9.2 Pricing principles

1. **INR-first**, GST invoice, no USD billing
2. **Comms overage transparent** — clear ₹/msg pricing beyond included quota
3. **Per-industry pricing where it makes sense** (jewellery per-store, clinic per-clinic)
4. **Free tier real** — not crippleware
5. **Annual discount: 20%** (revenue smoothing)
6. **Multi-year discount: 35%** (3-year)

## 9.3 Comms overage (after included quota)

> Rates are config-driven (`messaging_rate_card` table with `effective_from` / `effective_to`), NOT hardcoded. Meta + MSG91 update India rates every ~6 months.

| Type | Cost to us (last verified 2025-04) | Charged to customer | Margin |
|---|---|---|---|
| WhatsApp Utility | ₹0.115/msg | ₹0.20 | 74% |
| WhatsApp Marketing | ₹0.7846/msg (FBA) | ₹1.00 | 27% |
| WhatsApp Authentication | ₹0.1955/msg (separate tier from Utility!) | ₹0.30 | 53% |
| WhatsApp Service (in-window free-form) | FREE | FREE | — |
| SMS Transactional | ₹0.15 | ₹0.25 | 67% |
| SMS Promotional | ₹0.22 | ₹0.35 | 59% |
| SMS OTP | ₹0.13 | ₹0.20 | 54% |
| Call recording storage (R2) | ₹0.50/GB/mo | included up to plan limit | — |
| Recording beyond plan | — | ₹0.10/min | — |
| Storage overage (per GB/mo beyond plan) | ₹0.50 | ₹1.00 | 100% |

**DLT pass-through costs (tenant pays directly to operator, NOT through us):**
- DLT entity registration (one-time): ₹5,900 + GST (Jio Trueconnect typical)
- Header registration: ₹500–₹3,000 per operator (Jio/Vi/Airtel/BSNL — separate on each)
- Template registration: ~₹1,500 per operator per template (renewable)

## 9.4 Go-to-market motion (Phase 1)

- **Sales-led + Razorpay co-existing from Sprint 7:** Razorpay subscription wired in Sprint 7; first ~10 customers can be either self-serve via Razorpay (Sprint 8 signup wizard) or sales-led manual onboarding using the same plan/subscription rows
- **Manual invoicing** is the FALLBACK for first 2-3 enterprise deals where Razorpay can't model the contract (custom terms, NET-30 payment)
- **Pilot industry:** Real Estate (Sprint 8) — highest WhatsApp/lead volume per ARR
- **Reference customers + case studies** by month 6
- **Self-serve UPI AutoPay mandate** is mandatory for paid signup (cards are fallback)

## 9.5 SLA commitments

| Plan | Monthly uptime | Support response | Service credit on miss |
|---|---|---|---|
| Free | best-effort | community + docs | none |
| Starter | 99.5% (3.6 hr / mo) | 24h business hours | 10% of monthly fee |
| Growth | 99.9% (43 min / mo) | 4h business hours | 25% of monthly fee |
| Enterprise | 99.95% (22 min / mo) | 1h 24×7 | 50% of monthly fee + RCA |

Uptime measured externally via UptimeRobot probes on `/health`. Service credits applied as next-month discount, not refund.

---

# 10. Compliance & Legal

## 10.1 DPDP Act 2023 (timeline)

| Phase | Date | What kicks in |
|---|---|---|
| Phase 1 | 13 Nov 2025 | Data Protection Board established |
| Phase 2 | 13 Nov 2026 | Consent Manager framework |
| **Phase 3** | **13 May 2027** | **Full substantive enforcement** |

**Anvatrix must be production-ready for May 2027.**

## 10.2 Anvatrix's role (DUAL role)

Anvatrix wears two DPDP hats simultaneously — get this wrong and the DPA template, privacy policy, and breach notification chain are all incorrect:

| Data | Anvatrix's role | Tenant SMB's role | Implications |
|---|---|---|---|
| **Tenant's customer/lead/employee data** (what they put INTO our CRM) | Data Processor | **Data Fiduciary** | DPA contract, processor obligations, breach notification to tenant within 24h (contractual SLA) |
| **Anvatrix's own users (signup, billing, support tickets, telemetry)** | **Data Fiduciary** | n/a | Privacy policy on anvatrix.org, grievance officer published, consent capture at signup, direct breach notification to Data Protection Board (DPB) |

Both roles run in parallel. DPA contract with every tenant pre-signing. Privacy policy covers the Fiduciary half.

## 10.2.1 Children's data (DPDP §9 — STRICTLY ENFORCED)

DPDP §9 requires **verifiable parental consent** for processing personal data of children (under 18). The **Edu-tech industry template** captures `student_name`, `grade`, sometimes `date_of_birth` — these are child data. Without parental consent UX, the Edu-tech template ships **non-compliant**.

**MVP requirement (must ship before Edu-tech template goes live):**
- When industry_template = `edutech` AND lead has any child-data field set:
  - Parent/guardian phone + email captured at lead entry (required)
  - SMS/Email OTP-verified parental consent before any data processing beyond the initial capture
  - Consent record stored in `consent_status JSONB` with: `granted_by_parent_phone`, `granted_at`, `otp_jti`, `ip`, `consent_version`
  - Withdrawal flow: parent can revoke by replying STOP or via consent portal
- Behavioural ads / profiling on children: **prohibited** (DPDP §9(3))
- Tracking children's location: **prohibited** (DPDP §9(3))

Other templates that may touch child data (Healthcare, Recruitment internships): same rule applies.

## 10.3 Consent requirements

Consent must be: **free, specific, informed, unconditional, unambiguous** via affirmative action.

- ❌ Pre-ticked boxes — invalid
- ❌ Bundled consent — invalid ("by signing up you agree to marketing")
- ✅ Separate checkboxes for transactional vs marketing per channel
- ✅ Withdrawal as easy as giving (one-click)

### Lead-entry consent capture (mandatory fields)

```sql
ALTER TABLE customers ADD COLUMN consent_status JSONB DEFAULT '{
  "transactional": {"granted": false, "at": null, "ip": null, "source": null, "version": null},
  "marketing":     {"granted": false, "at": null, "ip": null, "source": null, "version": null}
}'::jsonb;
```

## 10.4 Recording disclosure (Indian Telegraph Act + DPDP)

**Pre-call audible disclosure non-negotiable.**

Implementation:
- Agent confirms disclosure given (in-app modal pre-call)
- ~~Optional: server-side TTS prepends recording with disclosure~~ — DROPPED (Day-109): not consent under DPDP §10.4; the implementation is live pre-call client-side attestation. See apptask.md D109.
- Disclosure timestamp logged alongside recording

### Sample disclosure (English + Hindi)

**EN:** "This call is being recorded for training, quality, and compliance purposes. By continuing, you consent to the recording."

**HI:** "यह कॉल प्रशिक्षण, गुणवत्ता और अनुपालन के उद्देश्य से रिकॉर्ड की जा रही है। जारी रखने पर आप रिकॉर्डिंग के लिए सहमति देते/देती हैं।"

## 10.5 TRAI compliance

- **DLT registration** — every tenant (Jio Trueconnect, ~₹5,900 + GST one-time)
- **Header registration** — 6-char alphanumeric, per category
- **Template registration** — every variant, 24-48hr approval
- **9 PM – 9 AM block** — promotional sends (TRAI mandate; locked window — earlier doc said 10 AM, that was wrong)
- **NCPR scrub** — automatic via DLT route + per-tenant DND list
- **Headers must have category suffix** (`-P`, `-T`, `-S`) — May 2025 mandate
- **Variable pre-tagging** — Nov 2025 direction (no misuse of `{#var#}`)

## 10.6 Sectoral overlays

| Tenant type | Additional compliance |
|---|---|
| Insurance | IRDAI Cyber Security 2023+March 2025 amendment, VAPT, data localization |
| Banking/NBFC | RBI Master Direction on Outsourcing, payment data in India only |
| Healthcare | DPDP health data DPIA, draft Digital Health Data Authority |
| Real Estate | RERA Section 9, Maharashtra fee disclosure, Unified RERA Portal 2025 |
| Collection | RBI Fair Practices Code 2024+, FACE Code, 7AM-7PM call window |

## 10.7 Data residency

- DPDP does NOT mandate Indian hosting **by default** (Rule 15 negative list, currently empty)
- BUT sectoral regs override: RBI payment data → India only
- **Anvatrix default posture: India hosting** (AWS ap-south-1 Mumbai)
- Per-tenant "stay-in-India" flag for regulated tenants

## 10.8 Customer-facing artifacts (priority order)

1. **Privacy Policy** (Anvatrix's own + per-tenant white-labeled template)
2. **Terms of Service**
3. **Data Processing Agreement (DPA)** with every tenant
4. **Sub-processor list** (Meta, MSG91, Resend, AWS, Firebase, etc.) — published, change-notice flow
5. **Consent capture text** (English + Hindi minimum, ideally 6 Eighth Schedule languages)
6. **Recording disclosure text**
7. **Opt-out / unsubscribe templates** per channel

## 10.9 Breach notification timeline

- **CERT-In: 6 hours** (cyber incident)
- **Tenant: 24 hours** (per DPA)
- **DPB (Data Protection Board of India): "without delay"** per DPDP Act; draft 2025 rules point toward 72 hours to the Board AND affected Data Principals. (NOTE: There is no body called "DPBI" — that was a doc error.)
- **Tenant notification: 24 hours** — this is a CONTRACTUAL DPA SLA, NOT a regulatory requirement. Be explicit in tenant-facing docs.
- **Affected Data Principals: per tenant SLA**

## 10.10 12-month compliance roadmap

| Month | Workstream |
|---|---|
| M1 | Privacy Policy, ToS, MSA/DPA. Designate grievance officer. Consent checkboxes. NCPR scrubbing. |
| M2 | DLT end-to-end. WhatsApp Cloud + opt-in. Recording disclosure. Audit logging. |
| M3 | India hosting hardened. Encryption review. RBAC + MFA. Cyber insurance ₹2 Cr. |
| M4-5 | Third-party VAPT. Remediate. ISO 27001 scoping. |
| M6 | Self-service DSR portal. Sub-processor change-notice flow. |
| M7-8 | SOC 2 Type 1. Multilingual policy. DPIA framework. |
| M9-10 | Sectoral addenda. DPO hire. CERT-In empanelled VAPT retainer. |
| M11 | Consent Manager integration testing. |
| M12 | SOC 2 Type 2 evidence. Pre-May-2027 readiness audit. |

## 10.11 MVP minimum (non-negotiable at launch)

- [ ] Privacy Policy + ToS (EN + HI)
- [ ] Lead-entry consent capture with timestamp, IP, source
- [ ] Separate transactional vs marketing consent
- [ ] Pre-call recording disclosure prompt
- [ ] DLT registration + WhatsApp Cloud opt-in flow
- [ ] STOP keyword unsubscribe across channels
- [ ] NCPR scrubbing before any bulk promotional
- [ ] 9 PM – 9 AM promotional block
- [ ] Encryption at rest (AES-256) + TLS 1.2+
- [ ] RBAC + MFA for admin/agent logins
- [ ] Audit log of PII access
- [ ] Grievance officer designated, email published
- [ ] Breach response playbook (6h/24h/72h)
- [ ] India hosting (AWS ap-south-1)
- [ ] Cookie consent (granular)
- [ ] Cyber insurance ≥ ₹2 Cr

---

# 11. Integrations

## 11.1 WhatsApp BSPs

**Primary: 360Dialog** (₹4,900/mo per number, 0% markup on Meta rates)
**Failover/SMB onboarding: AiSensy** (₹999-3,200/mo, ~5-10% markup, INR billing, 10-min setup)

Multi-BSP routing by tenant config. One BSP outage shouldn't kill all messaging.

## 11.2 SMS

**Primary: MSG91** (₹0.15/transactional, native DLT sync API)
**Failover: Gupshup SMS**

## 11.3 Email

**V1: Resend** (₹0–₹1,650/mo for 0-50k volume)
**V2 (50k+/day): AWS SES** ($10 for 100k/day)

Separate sending domains:
- `txn.anvatrix.org` — transactional
- `mail.anvatrix.org` — marketing

## 11.4 Push notifications

**Firebase Cloud Messaging (FCM)**
- Project ID: `anvatrix-crm`
- Android: `google-services.json` configured
- Web: VAPID key + Firebase config
- Backend: `firebase-admin` SDK wired

## 11.5 Lead source integrations

| Source | Integration | Phase |
|---|---|---|
| Website form | Embeddable JS → POST /webhook/leads/{tenant} | 2 |
| Facebook Lead Ads | Meta webhook subscription | 3 |
| Instagram DMs | Meta Graph API | 3 |
| Google Sheets | Sheets API + scheduled sync | 3 |
| 99acres | Webhook (Sell.do partnership) | 3 |
| Magicbricks | Webhook | 3 |
| Housing.com | Webhook | 3 |
| IndiaMART | Webhook (manufacturing tenants) | 3 |
| TradeIndia | Webhook | 3 |
| Naukri/LinkedIn | API + manual sync (recruitment) | 4 |
| Practo | API (healthcare) | 4 |
| Generic webhook (Zapier) | POST /webhook/leads | 3 |

## 11.6 Telephony (Phase 5+ optional)

Currently: phone-sync only. If Enterprise tier demands click-to-call:
- **Exotel** — ₹0.50-1.20/min, India-best, virtual numbers
- **MyOperator** — ₹0.50-1.00/min, India-focused
- **Knowlarity** — ₹0.80-1.50/min, premium

## 11.7 Payments

- **Razorpay** (subscription billing, Phase 4+)
- UPI / cards / netbanking
- GST invoicing baked in
- Recurring auto-debit

## 11.8 ERP / external systems

- **Generic REST webhook** — POST to tenant-configured URL on events
- **Zapier integration** — most flexible for tenants
- **Custom connectors** — Tally, Zoho Books, QuickBooks (Phase 4)

---

# 12. Security & Operations

## 12.1 Top 10 multi-tenant mistakes to avoid

1. **No RLS, trusting application filters** → one missing WHERE clause = TechCrunch headline
2. **`SET` instead of `SET LOCAL`** with pgBouncer → silent cross-tenant context leak
3. **Forgetting `FORCE ROW LEVEL SECURITY`** → table owner reads everything
4. **`tenant_id` not as leading index column** → query degrades to seq scan
5. **Auto-incrementing integer PKs** → easy to enumerate `/customers/123` across tenants → use UUIDs
6. **Trusting `tenant_id` from request body** → JWT is only source of truth
7. **Schema-per-tenant at 1,000 tenants** → migrations are misery
8. **No partitioning on append-only hot tables** → at 1B rows, index doesn't fit RAM
9. **Tenant deletion via app loops** → use `ON DELETE CASCADE`
10. **Background jobs without tenant context** → worker pulls job, queries without `SET LOCAL` → leaks

## 12.2 Operational checklist (pin to wall)

- [ ] All tenant tables have RLS enabled + FORCEd
- [ ] All tenant tables have `tenant_id` as leading index column
- [ ] App connects via pgBouncer, role = `anvatrix_app` (NOT BYPASSRLS)
- [ ] Middleware uses `SET LOCAL` inside a transaction per request
- [ ] JWT includes `tid`, `rol`, `ver`; refresh tokens hashed + rotating
- [ ] Per-endpoint cross-tenant leak test in CI
- [ ] CI greps for `SET app\.` without `LOCAL` and fails
- [ ] pgaudit logging shipped to SIEM
- [ ] Nightly per-tenant logical backups for Growth+
- [ ] Quarterly restore drill
- ~~`pg_stat_statements` tagged with `/* tid:... */`~~ — **STRUCK (Day 203):** pg_stat_statements computes queryid from the normalized parse tree and IGNORES comments — a tid tag would not split per-tenant entries and the stored exemplar text would show one arbitrary tenant's tid (actively misleading). Per-tenant attribution = Day-201 tracing (`tenant.id` span attribute); pg_stat_statements stays the FLEET-WIDE ranking source.
- [ ] Monthly partition created via `pg_partman` for hot tables
- [ ] Tenant suspension/deletion workflow documented + DPDP-compliant

## 12.3 Monitoring

- **Sentry** — errors backend + frontend (free tier)
- **UptimeRobot** — `/health` endpoint check every 5 min (free)
- **Logflare** or **Datadog** — log aggregation (Datadog from Y2+)
- **PostHog** — product analytics, funnels, retention (free tier)

## 12.4 Per-tenant metrics

- Storage usage (`pg_column_size` rollup nightly into `tenant_usage_stats`)
- Query performance (`pg_stat_statements` fleet-wide; per-tenant via Day-201 tracing spans — tid comment-tags struck, see §12.2)
- Comms cost (per channel per month)
- Active users / session count
- API call volume

## 12.5 Scaling thresholds

| Tenants | Action |
|---|---|
| 0-100 | Single Postgres `db.r6g.large`. Connection pool 50. |
| 100-500 | Add pgBouncer (transaction mode). Move to `db.r6g.xlarge`. |
| 500-1,000 | Read replica for reports. Range-partition `customer_communications`, `audit_logs`, `call_logs`. |
| 1,000-3,000 | Hash-partition `customers` + `tasks` by tenant_id (8-16 partitions). Consider Citus. |
| 3,000+ | Tenant-range sharding to multiple Postgres clusters via `tenants.shard_id`. |

---

# 13. Build Phases

## Phase 0 — Foundation ✅ DONE

- ✅ Node.js + Postgres backend
- ✅ Custom JWT auth with 6 roles
- ✅ Email verification + password reset
- ✅ Local Postgres (`anvatrix_ai_crm` DB, `anvatrix` schema, no public)
- ✅ Flutter LoginPage (split-screen, Royal Purple/Mint+Blue theme, Oswald font, Lottie)
- ✅ ForgotPasswordPage
- ✅ HomePage (basic)
- ✅ Firebase project (`anvatrix-crm`) created
- ✅ google-services.json + Web config + VAPID key saved
- ✅ Service account JSON in backend (gitignored)
- ✅ firebase-admin SDK wired (`/fcm/status` working)
- ✅ Pre-launch checklist documented
- ✅ App blueprint v1 (this document)

## Phase 1 — Combined HRMS + CRM + Self-Serve (Weeks 1-14)

> **Major revision:** HRMS module (attendance + hierarchy) added. Phase 1 now 13-14 weeks.
> Worth it because: (1) unique India SMB positioning, (2) HRMS retrofit later is expensive (employee data + attendance history conflict).

### Sprint 1 (Week 1): Multi-tenant refactor
- [ ] Add `tenants` + `branches` tables (with all sectoral fields)
- [ ] Migrate `users` to add `tenant_id`, `branch_id`, `routing_weight`, `availability`, `skills`
- [ ] Refactor JWT to include `tid`, `bid`, `rol`, `perms`
- [ ] Express middleware: `SET LOCAL app.tenant_id` per request
- [ ] Enable RLS + FORCE + tenant_iso policy on every existing table
- [ ] Update existing /auth endpoints to be tenant-aware
- [ ] Add `audit_logs` table (partitioned monthly)
- [ ] Pilot tenant created manually for testing

### Sprint 2 (Week 2): Customer data model + REST APIs
- [ ] `customers` table with all fields (phone_e164, custom_fields JSONB, consent fields)
- [ ] `customer_sources` table
- [ ] `pipelines` + `pipeline_stages` + `customer_stage_transitions`
- [ ] `tasks` + `customer_communications` (partitioned)
- [ ] REST endpoints (tenant-filtered):
  - `POST /api/customers` — create with phone normalization + dedup tier-1
  - `GET /api/customers?...` — list with filters + pagination
  - `GET /api/customers/:id` — detail
  - `PATCH /api/customers/:id` — update
  - `DELETE /api/customers/:id` — soft delete
  - `POST /api/customers/:id/stage-transition` — stage change
- [ ] Authorization middleware (role-based)
- [ ] Tests: backend integration tests covering tenant isolation

### Sprint 3 (Week 3): Flutter customer pages
- [ ] LeadInboxPage (list + filters + search)
- [ ] CustomerDetailPage (360° profile with all sections)
- [ ] AddCustomerPage (form with phone normalization preview)
- [ ] EditCustomerPage
- [ ] Pipeline view (Kanban-style)
- [ ] Tasks page
- [ ] Build + responsive design (all breakpoints)

### Sprint 4 (Week 4): Pipeline + tasks + workflow
- [ ] Drag-drop Kanban (Flutter custom widget)
- [ ] Tasks/reminders with due-date alerts (FCM)
- [ ] Stage transition rules enforcement
- [ ] SLA breach sweeper (cron every minute)
- [ ] Manager alerts on SLA breach

### Sprint 5 (Week 5): CSV/Excel import + basic reports
- [ ] Import wizard (file upload → encoding detect → column map → date format confirm → validate → preview)
- [ ] Bulk insert with phone dedup + ON CONFLICT UPDATE
- [ ] Background BullMQ job for 5k+ rows
- [ ] Import report + undo within 24h
- [ ] Basic dashboard (counts by stage, recent activity, tasks due today)
- [ ] Lead source tracking widgets

### Sprint 6 (Week 6): Branch + user management + settings
- [ ] Branch management UI
- [ ] User management (admin invites agents, role assignment, RBAC)
- [ ] Settings page (tenant + per-user)
- [ ] Quiet hours / DND config UI

### Sprint 7 (Week 7): Razorpay subscriptions + plan management

**NOTE:** Realistic 2-sprint scope (split into 7a core + 7b polish if running long). Razorpay Subscriptions + eMandate (UPI Autopay / card mandate) + GST + dunning is ~1.5 weeks of real work.

- [ ] Razorpay account setup (test + prod keys, webhook endpoint URL)
- [ ] `subscription_plans` table seeded (Free/Starter/Growth/Enterprise with feature flags + limits JSONB)
- [ ] `tenant_subscriptions`, `payments`, `billing_invoices`, `invoice_line_items`, `invoice_counters`, `gst_settings`, `gst_credit_notes` tables
- [ ] Razorpay Customer + Subscriptions API integration (`razorpay_customer_id`, `razorpay_plan_id`, `razorpay_subscription_id`)
- [ ] UPI AutoPay mandate flow (NPCI flow); card mandate as fallback
- [ ] **Webhook signature verification: HMAC-SHA256 with `X-Razorpay-Signature` against webhook secret — MANDATORY, P0 security**
- [ ] **Webhook idempotency: `webhook_events_raw` table stores raw body + Razorpay event.id; dedupe via `(razorpay_event_id) UNIQUE`**
- [ ] Webhook event handlers: `subscription.authenticated`, `subscription.activated`, `subscription.charged`, `subscription.completed`, `subscription.halted`, `subscription.paused`, `subscription.resumed`, `subscription.cancelled`, `subscription.pending`, `payment.failed`, `payment.captured`, `refund.processed`
- [ ] Plan upgrade/downgrade flow with proration (mid-cycle)
- [ ] Failed payment 3-strike retry → tenant suspension state machine (`trial → past_due → suspended → expired`)
- [ ] GST invoice generation: place-of-supply logic (Anvatrix-GSTIN-state vs tenant-state → CGST+SGST or IGST); `cgst_paise`/`sgst_paise`/`igst_paise` separate columns; HSN 998314
- [ ] Sequential invoice numbers per FY (April reset): `CREATE SEQUENCE invoice_seq_FY26` with `invoice_counters` audit table
- [ ] Refund flow with credit notes (same FY constraint)
- [ ] Billing dashboard (BillingPage in Flutter) for super_admin/admin
- [ ] Backend: plan limit enforcement middleware with row-lock (`FOR UPDATE` on tenant row to fix TOCTOU race)

### Sprint 8 (Week 8): Self-serve signup + 3 industry templates
- [ ] Public landing page `/signup` (LandingPage in Flutter)
- [ ] Signup wizard: company info → industry pick → plan pick → Razorpay checkout → tenant + super_admin provisioned
- [ ] Industry template JSON config schema
- [ ] Ship 3 templates: **Real Estate**, **Edu-tech**, **Loan DSA** (most-asked Indian SMB verticals)
- [ ] Industry-specific custom fields auto-applied
- [ ] Default pipelines + tags per template
- [ ] 7-day free trial flow (no card needed → upgrade prompt at day 7)
- [ ] Onboarding wizard: welcome → first lead → invite team → connect WhatsApp (placeholder)

### Sprint 9 (Week 9): Polish + 4 industry templates
- [ ] Jewellery template (4th template — high Indian SMB demand)
- [ ] Email notifications (welcome, trial expiring, payment receipt)
- [ ] In-app help / tour
- [ ] Compliance baseline: privacy policy + ToS pages, consent text, recording disclosure
- [ ] Performance audit (load test multi-tenant scenarios)

### Sprint 10 (Week 10): HRMS hierarchy — Branches, Departments, Designations, Shifts
- [ ] Tables: `departments`, `designations`, `shifts` (with geofence on branches already added)
- [ ] REST endpoints (tenant + role-filtered):
  - `POST/GET/PATCH/DELETE /api/branches` (with lat/lng + geofence radius)
  - `POST/GET/PATCH/DELETE /api/departments` (per-branch)
  - `POST/GET/PATCH/DELETE /api/designations` (per-department)
  - `POST/GET/PATCH/DELETE /api/shifts`
- [ ] Flutter pages:
  - BranchManagementPage (list + add + edit + geofence picker on map)
  - DepartmentManagementPage (per branch)
  - DesignationManagementPage (per department)
  - ShiftManagementPage (start/end time, late grace, fine config)
- [ ] User/Employee management refactor:
  - Add `department_id`, `designation_id`, `reporting_to_user_id`, `shift_id`, `is_crm_user`, `date_of_joining` to users
  - Employee onboarding form (branch → dept → designation → shift → role + CRM toggle)

### Sprint 11 (Week 11): Attendance — Punch in/out with GPS
- [ ] Table: `attendance_records`
- [ ] REST endpoints:
  - `POST /api/attendance/punch-in` (lat/lng required, computes distance from branch geofence)
  - `POST /api/attendance/punch-out`
  - `GET /api/attendance/me?from=&to=` (employee's own history)
  - `GET /api/attendance/branch/:branchId/today` (branch admin sees today's status)
- [ ] Geofence validation server-side (Haversine formula)
- [ ] Status computation: present / late / half_day / absent (based on shift + late thresholds)
- [ ] Late fine auto-calculation
- [ ] Flutter pages:
  - PunchInOutPage (huge button, current location + branch distance shown, success state)
  - MyAttendancePage (calendar view of own attendance, monthly summary)
  - BranchAttendanceTodayPage (real-time view of who's in/out — for branch admin)
- [ ] Push notification: "Punch in reminder" at shift start time (FCM)
- [ ] Push notification: "Punch out reminder" at shift end time

### Sprint 12 (Week 12): Attendance corrections — 2-tier workflow
- [ ] Table: `attendance_corrections`
- [ ] REST endpoints:
  - `POST /api/attendance/correction-request` (employee submits)
  - `GET /api/attendance/corrections?status=pending` (branch admin queue)
  - `POST /api/attendance/correction/:id/branch-decision` (approve/reject + note)
  - `POST /api/attendance/correction/:id/company-decision` (final approve/reject)
  - `GET /api/attendance/corrections/me` (employee tracks own requests)
- [ ] Workflow engine: branch_admin approves → company_admin queue → final approve → attendance updated
- [ ] Flutter pages:
  - AttendanceCorrectionRequestPage (employee form: date + requested punch in/out + reason)
  - PendingCorrectionsBranchPage (branch admin: list of pending, swipe to approve/reject)
  - PendingCorrectionsCompanyPage (company admin: final tier)
  - MyCorrectionsHistoryPage
- [ ] Push notifications:
  - Branch admin: "New correction request from {{employee}}"
  - Employee: "Your correction request was approved/rejected"
  - Company admin: "Branch approved correction, awaiting your decision"

### Sprint 13 (Week 13): Attendance corrections workflow + leave management
- [ ] (Was duplicated Razorpay sprint — deleted. Razorpay is Sprint 7. This slot is now leave + corrections wrap-up.)
- [ ] `leave_types`, `leave_balances`, `leave_requests`, `holidays` tables (per §7.16)
- [ ] Leave accrual monthly cron (§7.21.6)
- [ ] LeaveRequestPage (Flutter) — employee apply + balance view
- [ ] LeaveApprovalPage (Flutter) — manager approve/reject
- [ ] Holiday calendar config (branch-level)
- [ ] Integration with attendance: approved leave → attendance_records.status='leave'

### Sprint 14 (Week 14): Launch sprint — onboarding + first paying customer
- [ ] OnboardingTourPage: welcome → industry template → invite team → upload leads → first WhatsApp template
- [ ] Email notifications: welcome, trial-expiring (T-2, T-1, T-0), payment receipt, plan upgrade confirmation (Resend live)
- [ ] CORS hardening (tenant-domain allowlist)
- [ ] Per-tenant rate limiting live (§7.12.2)
- [ ] DR drill #1: restore from Neon PITR + R2 file restore
- [ ] DPDP MVP checklist (§10.11) all green
- [ ] On-call rotation set (Vipin + 1 backup)
- [ ] **Deliverable: First real paying self-serve customer in any of 4 V1 verticals (Real Estate / Edu-tech / Jewellery / Loan DSA)**
- [ ] Marketing landing page (anvatrix.org) — moved out of build sprint, runs in parallel
- [ ] In-app help / chat widget — DEFERRED to Phase 2

## Phase 2 — Communications + Telephony (Weeks 15-22)

> Phase 2 starts AFTER Phase 1 launches. Sprints renumbered to continue from Phase 1 (Sprint 15+) and weeks renumbered to start at 15 (no overlap with Phase 1's weeks 1-14).

### Sprint 15-16 (Weeks 15-16): WhatsApp integration
- [ ] 360Dialog BSP setup + webhook with HMAC verification (D360-Signature)
- [ ] AiSensy failover client + auto-flip on 360Dialog 5xx (§7.6)
- [ ] Template management UI (submit → review → approved/rejected flow)
- [ ] Inbound WhatsApp → auto-create lead (consent: implied for service window)
- [ ] Send template message from CRM (pre-send compliance gate runs: opt-out, frequency cap, quiet hours, consent expiry)
- [ ] 24h customer service window timer + UI countdown
- [ ] Consent capture (separate transactional vs marketing)
- [ ] Conversation logging into `customer_communications`
- [ ] Quick reply from customer detail page
- [ ] `messaging_rate_card` table seeded with Apr-2025 Meta India rates

### Sprint 17-20 (Weeks 17-20): Phone-sync call tracking (4 sprints, not 2 — OEM fragmentation = multi-week)
- [ ] **Sprint 17:** Android app native Kotlin module for CallLog read; permission flow (READ_CALL_LOG → MEDIA_AUDIO on API 33+ → MANAGE_EXTERNAL_STORAGE with Play Console allowlist)
- [ ] **Sprint 18:** OEM-specific recording folder scanning (Honor, Samsung, Xiaomi MIUI+HyperOS, OnePlus old+new, OPPO, Vivo/iQOO, Realme, Motorola); per-OEM unit tests
- [ ] **Sprint 19:** Background WorkManager sync every 15 min + Foreground service for backfill; battery whitelist onboarding per OEM (AutoStarter intents for Xiaomi/Oppo/Vivo)
- [ ] **Sprint 20:** Recording upload to R2 via presigned multipart PUT (resumable); pre-call disclosure enforcement (refuses upload <3s if `disclosure_required=true`); call timeline on customer detail page; daily cron deletes expired recordings (per-tenant retention)

### Sprint 21 (Week 21): SMS integration
- [ ] MSG91 integration
- [ ] DLT setup wizard for tenants (entity, header — variable 3-6 char, template registration)
- [ ] `tenant_dlt_config` table (PE ID, header categories with -P/-T/-S/-I/-G, template IDs)
- [ ] Sender ID config UI
- [ ] **9 PM – 9 AM IST** server-side promotional block
- [ ] SMS in `customer_communications`
- [ ] OTP send for password reset + parental consent (Edu-tech)

### Sprint 22 (Week 22): Email + Notifications + Recording disclosure UX
- [ ] Resend integration (replaces Phase 0 Gmail SMTP)
- [ ] Domain auth wizard (SPF/DKIM/DMARC) for anvatrix.org + tenant subdomains
- [ ] Suppression list management
- [ ] FCM notification dispatcher (all 17 event types from §7.8)
- [ ] Per-user notification prefs UI (`notification_preferences` table)
- [ ] In-app notification center
- [ ] Deep linking (`anvatrix://` scheme + FCM data payload contract per §7.8)
- [x] ~~**Server-side TTS recording disclosure**~~ — **SUPERSEDED by live pre-call attestation** (Day-109 review, 2026-06-22). DPDP §10.4 / Telegraph Act require consent heard LIVE pre-call; a post-hoc TTS prepend on a stored OEM recording is audio handling, not consent. The client-side per-call attestation (shipped 2026-06-20; backend `disclosureUploadError` enforces `disclosure_preamble_version` + `disclosure_accepted_at`) already satisfies the gate. **Do NOT rebuild.** Phase-4 enterprise-only if a contract demands audio-archived consent.

## Phase 3 — Social + Automation (Weeks 23-30)

> Note: **Industry templates rollout was moved entirely to Phase 1 Sprint 8-9**. Phase 3 does NOT re-ship templates.

### Sprint 23-24 (Weeks 23-24): Lead source integrations
- [ ] Facebook Lead Ads webhook
- [ ] Instagram DMs (Meta Graph API)
- [ ] Website form embeddable JS snippet (with consent checkbox)
- [ ] Google Sheets bi-directional sync
- [ ] Generic webhook (Zapier-compatible) with HMAC signature

### Sprint 25-26 (Weeks 25-26): Workflow automation builder
- [ ] Event bus (Postgres LISTEN/NOTIFY for events; cron scanner for time-based)
- [ ] Rule storage + execution engine
- [ ] JSONLogic filter DSL (sandboxed)
- [ ] Action library (assign, send_template, create_task, escalate, webhook, etc.)
- [ ] Visual rule builder UI
- [ ] Per-tenant rate limits + dedupe (§7.12.2)
- [ ] `automation_runs` table for debugging

### Sprint 27-28 (Weeks 27-28): Tenant webhooks + API versioning + audit log UI
- [ ] Outbound tenant webhooks (`tenant_webhooks`, `webhook_deliveries`) per §7.22.4
- [ ] HMAC signature header with 5-min replay window
- [ ] Webhook deliveries UI (HubSpot/Stripe parity) — replay + view attempts
- [ ] API v1 surface frozen; `Anvatrix-Api-Version: 2026-NN-DD` header for breaking changes (Stripe pattern)
- [ ] Audit log UI for tenant admins (`audit_logs` filtered view per §7.22.8)

### Sprint 29-30 (Weeks 29-30): Compliance hardening (DPDP enforcement countdown)
- [ ] Self-service DSR (Data Subject Request) portal — access, correction, erasure
- [ ] Tenant grievance officer field (mandatory at signup if Anvatrix Fiduciary obligation triggers)
- [ ] DPDP children's consent UX (Edu-tech go-live gate)
- [ ] ~~Recording disclosure UX — server-side TTS prepend live for all regulated verticals~~ — **SUPERSEDED by live attestation (Day-109); do NOT rebuild.** Regulated-vertical disclosure ships via the client-side per-call attestation gate, verified end-to-end on Day 144. See the Sprint-22 checklist note above + apptask.md D109/D144.
- [ ] Tenant data export (full backup ZIP, encrypted)
- [ ] Privacy policy v2 + DPA v2 published

## Phase 4 — AI + Enterprise (Weeks 31-42)

### Sprint 31-32: Payroll foundation (Phase 2 of payroll per §7.17.11)
- [ ] `wage_components` master table + per-component `is_pf_wage`, `is_esi_wage`, etc. flags
- [ ] Salary structure builder (CTC components, basic %)
- [ ] `state_minimum_wages` table + quarterly refresh job

### Sprint 33-34: AI features
- [ ] Call transcription (Whisper API + Hindi STT — data residency concern noted; consider on-prem Whisper for regulated tenants)
- [ ] AI follow-up suggestions per lead
- [ ] Smart lead scoring (rule-based → behavioral → ML)
- [ ] Sentiment analysis on call recordings

### Sprint 21-22: Advanced reports
- [ ] Cohort analysis
- [ ] Pipeline forecasting (probability-weighted)
- [ ] Custom dashboard builder
- [ ] Schedulable email reports

### Sprint 23-24: Enterprise features
- [ ] ERP REST connector framework
- [ ] Zapier integration
- [ ] White-label option (tenant subdomain + branding)
- [ ] SSO (SAML/OIDC for enterprise)
- [ ] Multi-language UI (Hindi switch)
- [ ] On-premise deployment option

### Sprint 25-26: Mobile apps
- [ ] iOS app (Flutter build, separate Firebase iOS app)
- [ ] Play Store submission (READ_CALL_LOG justification)
- [ ] App Store submission
- [ ] In-app subscription via Razorpay (Phase 4+)

## Phase 5 — Optional (Future)

- Click-to-call via Exotel for Enterprise
- WhatsApp Flows (Meta's native form widgets)
- AI Bot (auto-reply within service window)
- Native iOS calling integration (CallKit, where possible)
- Multi-region hosting (EU, US)

---

# 14. Top 30 Mistakes to Avoid

## Architecture

1. ❌ Trusting application-layer tenant filters without RLS
2. ❌ Using `SET` instead of `SET LOCAL` with pgBouncer
3. ❌ Auto-incrementing integer PKs (enumerable URLs)
4. ❌ Schema-per-tenant at 1,000+ tenants
5. ❌ Background workers without tenant context (`SET LOCAL` missing)

## Data Model

6. ❌ Phone numbers in raw form (no normalization) — dedup breaks
7. ❌ Excel strips leading zeros — `09876543210` becomes `9876543210` (lost STD prefix)
8. ❌ Lifecycle/stage in one column — separate `pipeline_stage_id` and `lifecycle_stage`
9. ❌ Mutating `customer.source` on every touch — append to `customer_sources` instead
10. ❌ Hardcoded pipelines — make them first-class data

## Communication

11. ❌ Silent call recording — DPDP + Telegraph Act violation
12. ❌ Pre-ticked consent boxes — explicitly invalid under DPDP
13. ❌ Bundled consent in ToS — marketing needs its own checkbox
14. ❌ No NCPR scrub before promotional — TRAI complaints → blacklisting
15. ❌ Sending SMS outside 9AM-9PM IST — penalty + blacklisting

## Telephony

16. ❌ Assuming all Android phones can record — Pixel/Nothing/stock can't
17. ❌ Hard-failing on missing recordings — fall back to metadata-only mode
18. ❌ Not handling OEM background kills — 30-40% sync gaps on Xiaomi/Vivo without battery whitelist
19. ❌ Storing call_id from CallLog._ID — not stable across factory reset
20. ❌ Forgetting WhatsApp/VoIP calls aren't in CallLog

## Bulk Import

21. ❌ Auto-detecting `03/04/2026` as MM/DD or DD/MM without asking
22. ❌ Decoding CSV as UTF-8 by default (Excel often saves CP1252)
23. ❌ Not handling Excel scientific notation in phone columns
24. ❌ Stopping at first validation error (show all errors upfront)
25. ❌ No "Undo last import" option within 24h

## Multi-tenant Operations

26. ❌ Tenant deletion via app loops instead of `ON DELETE CASCADE`
27. ❌ Forgetting `FORCE ROW LEVEL SECURITY` (owner bypasses RLS)
28. ❌ `tenant_id` not as leading index column (seq scans on customer search)
29. ❌ Marketing list buys imported without consent prompt — DPDP violation
30. ❌ Not partitioning `customer_communications` and `call_logs` (1B rows kills queries)

---

# 15. Open Decisions

These are decisions that need user confirmation before Phase 1 sprint 1 starts:

| # | Decision | Choice | Status |
|---|---|---|---|
| 1 | Industry focus | **Multi-industry from day 1** (4 templates V1: Real Estate, Edu-tech, Jewellery, Loan DSA) | ✅ |
| 2 | Multi-tenant from day 1 | YES | ✅ |
| 3 | Tenant onboarding | **Self-serve via Razorpay** | ✅ |
| 4 | Billing mode | **Razorpay subscriptions** (UPI/cards/netbanking, GST, auto-debit) | ✅ |
| 5 | Company Admin rights | Fixed full permissions (Owner has billing only) | ✅ |
| 6 | User-tenant | Single tenant per user (consultant case Phase 3+) | ✅ |
| 7 | Lead dedup | Tier 1 hard (phone) + 30-day re-engagement window | ⚪ default |
| 8 | Lead routing V1 | Manual + claim-from-pool → round-robin in V2 | ⚪ default |
| 9 | Custom fields V1 | Hardcoded per industry template (fully dynamic Phase 3) | ⚪ default |
| 10 | Roles V1 | 4 active (super_admin/Owner, admin/Co-Admin, branch_manager/Br-Admin, user/Employee). Hidden: manager, team_leader | ✅ |
| 11 | Phase 2 priority | WhatsApp first, phone-sync second | ✅ |
| 12 | Pixel policy | Log-only mode (recordings skip) | ✅ |
| 13 | Bulk upload | YES — everywhere | ✅ |
| 14 | Razorpay phasing | **Phase 1** (self-serve from day 1) | ✅ |
| 15 | HRMS scope V1 | **Attendance + Hierarchy only** (Payroll Phase 2) | ✅ |
| 16 | Geofence | **Per-branch configurable** (default 100m) | ✅ |
| 17 | Correction workflow | **2-tier** (Employee → Branch Admin → Company Admin) | ✅ |
| 18 | `is_crm_user` toggle | Per-employee boolean flag — controls CRM access | ✅ |
| 19 | **Platform Owner role** | Separate `platform_users` table, role=`platform_owner` (you), V1 single role | ✅ |
| 20 | **Platform login URL** | `admin.anvatrix.org` (separate JWT, mandatory 2FA) | ✅ |
| 21 | **Comp/free access grant** | Platform admin assigns `comp` plan with feature/limit overrides | ✅ |
| 22 | **Firebase scope** | FCM notifications ONLY. Auth, DB, Storage, Functions — all OFF | ✅ |
| 23 | **File storage** | **Cloudflare R2** (free 10GB, zero egress, S3-compatible). Postgres = metadata only. MinIO rejected as overkill. | ✅ |
| 24 | **Storage migration path** | Future-ready: same S3 SDK works for AWS S3 / Backblaze / wherever | ✅ |
| 25 | **Postgres provider V1** | **Neon Singapore (ap-southeast-1)**. Mumbai-hosted RDS for RBI/IRDAI tenants deferred to Phase 2. | ✅ |
| 26 | **Schema name** | `anvatrix` (NOT `public`) | ✅ |
| 27 | **UUID generation** | `gen_random_uuid()` from `pgcrypto` (Postgres 18 core) | ✅ |
| 28 | **Money columns** | `BIGINT paise` everywhere (no float, no INTEGER which overflows at ₹2.1 cr) | ✅ |
| 29 | **JWT audience separation** | Tenant JWTs `aud: anvatrix-tenant` vs Platform JWTs `aud: anvatrix-platform` (separate secrets) | ✅ |
| 30 | **Section 7 numbering gaps closed** | 7.12 = API Idempotency, 7.16 = Leave Management, 7.21 = Background Jobs | ✅ |
| 31 | **RLS loud-fail pattern** | `anvatrix.current_tenant_id()` function RAISEs if context not set (no silent zero rows) | ✅ |
| 32 | **iOS in V1** | NO — deferred to Phase 5. V1 = Web + Android only. | ✅ |
| 33 | **DPDP role** | Both Fiduciary (own SaaS users) AND Processor (tenant data); DPA + Privacy Policy cover both | ✅ |
| 34 | **TRAI promo block window** | **9 PM – 9 AM IST** (not 10 AM; locked) | ✅ |
| 35 | **WhatsApp Auth rate** | ₹0.1955/msg (separate tier from Utility ₹0.115; rate card in `messaging_rate_card` table) | ✅ |

⚪ = my default recommendation, override if needed. Sab confirmed = ready for Sprint 1.

---

## Appendix A: Sources

This blueprint synthesizes research from 9 specialist agents covering:
1. Android Call Recording — OEM Fragmentation Audit (Xiaomi, Samsung, Realme, OnePlus, Vivo, Oppo, Motorola, Pixel, Nothing, iQOO)
2. Android CallLog API & Background Sync Engineering
3. Indian Telephony Legal Compliance (DPDP 2023, Telegraph Act, TRAI, IRDAI, RBI, RERA)
4. Multi-tenant SaaS Architecture (Postgres RLS, JWT, schema, indexing, sharding)
5. Lead Lifecycle & Deduplication (phone normalization, dedup tiers, routing, scoring, SLA)
6. Bulk Import/Export Edge Cases (encoding, dates, phone parsing, Excel gotchas)
7. CRM Industry-Specific Patterns for India SMB (10 verticals deep-dive)
8. Customer Communication Layer (WhatsApp BSPs, SMS providers, Email infrastructure)
9. FCM + In-app Notifications Architecture

Plus product strategy decisions captured throughout the session.

---

## Appendix B: File locations

```
D:\Apps\Anvatrix AI CRM\
├── Finalblueprint.md               ← THIS FILE (canonical reference)
├── apptask.md                      ← Day-by-day task plan (210 days)
│
├── app\                            ← Flutter app (Web + Android; iOS scaffold)
│   ├── pubspec.yaml                ← Dart dependencies
│   ├── analysis_options.yaml
│   ├── firebase-web-config.json    ← Firebase Web config + VAPID
│   ├── lib/
│   │   └── main.dart               ← App entry
│   ├── android/app/google-services.json   ← Firebase Android config
│   ├── ios/                        ← iOS runner (Phase 5)
│   ├── web/                        ← Web entry (index.html, manifest)
│   └── test/                       ← Widget tests
│
└── backend\                        ← Node.js + Express + Postgres (Neon)
    ├── package.json
    ├── .env                        ← Secrets (gitignored)
    ├── firebase-service-account.json  ← Firebase Admin key (gitignored)
    ├── PRE_LAUNCH_CHECKLIST.md     ← Production readiness items
    ├── README.md
    ├── db/
    │   ├── schema.sql              ← Postgres schema (anvatrix)
    │   ├── rls.sql                 ← Row-level security policies
    │   ├── migrate.js
    │   ├── seed.js
    │   ├── verify-layout.js
    │   ├── inspect-schemas.js
    │   └── drop-unused-schemas.js
    └── src/
        ├── config.js               ← env config
        ├── logger.js               ← logger
        ├── server.js               ← Express app entry
        ├── db.js                   ← pg pool
        ├── mail.js                 ← Nodemailer/SMTP
        ├── firebase.js             ← Firebase Admin init + sendToToken
        ├── middleware/
        │   ├── auth.js             ← JWT verify + role guard
        │   └── tenantContext.js    ← tenant_id RLS context
        ├── services/
        │   └── tokens.js           ← refresh/verify/reset token helpers
        └── routes/
            ├── auth.js             ← /auth/login, signup, verify, reset, me
            ├── fcm.js              ← /fcm/status, /fcm/test-send
            └── health.js           ← /health, /health/db
```

---

## Appendix C: Missing tables added by 2026-05-28 review

Sprint 1 migration must add the following tables that were referenced throughout the doc but never declared. DDL snippets are in their respective sections; this is the index.

| Table | Owning section | Purpose |
|---|---|---|
| `anvatrix.refresh_tokens` | §5.4.4 | JWT refresh token storage with rotation chain (tenant + platform) |
| `anvatrix.platform_users` | §7.18.1 | Vipin + Anvatrix staff; separate from tenant users; mandatory 2FA |
| `anvatrix.platform_audit_log` | §7.18.1 | Cross-tenant access audit (impersonation, comp grants, suspensions) |
| `anvatrix.file_access_log` | §7.18.1 | Per-file view/download/delete audit for tenants |
| `anvatrix.payments` | Sprint 7 | Razorpay payment events (raw payload + signature for reconciliation) |
| `anvatrix.invoice_counters` | Sprint 7 | FY-resetting sequential invoice numbers (race-free) |
| `anvatrix.invoice_line_items` | Sprint 7 | Multi-line invoices (subscription + WA overage + SMS overage) |
| `anvatrix.gst_settings` | Sprint 7 | Tenant GSTIN, state code, PAN; Anvatrix's own GSTIN/state |
| `anvatrix.gst_credit_notes` | Sprint 7 | Refunds / cancellations (same-FY constraint per GST law) |
| `anvatrix.gst_state_codes` | platform | 2-digit state code → name lookup (intra/inter-state determination) |
| `anvatrix.state_minimum_wages` | platform | State + scheduled employment → min wage; quarterly refresh job |
| `anvatrix.messaging_rate_card` | §7.6 | WhatsApp/SMS rates with `effective_from` / `effective_to`; Meta updates ~6 months |
| `anvatrix.webhook_events_raw` | Sprint 7 | Raw Razorpay payloads + HMAC signature for replay / audit |
| `anvatrix.bsp_failover_log` | §7.6 | 360Dialog → AiSensy failover events for ops |
| `anvatrix.login_attempts` | §7.1.6 | Brute-force detection + forensics |
| `anvatrix.password_reset_tokens` | §7.1.4 | One-time hashed reset tokens |
| `anvatrix.email_verification_tokens` | §7.1.4 | Same shape; verify purpose |
| `anvatrix.user_devices` | §7.1.3 | FCM token + device install ID per user; multi-device |
| `anvatrix.tenant_invitations` | platform | Admin-invites-employee flow (pending invite tracking) |
| `anvatrix.notification_preferences` | Sprint 22 | Per-user, per-event opt-in/out |
| `anvatrix.tenant_api_keys` | Phase 3 | Tenant API access with scopes + rotation |
| `anvatrix.tenant_dlt_config` | Sprint 21 | PE ID, header IDs, template IDs per tenant |
| `anvatrix.tenant_onboarding_progress` | §7.22.6 | Onboarding wizard step state |
| `anvatrix.dpdp_delete_requests` | Sprint 29-30 | Right-to-erasure intake (DSR portal) |
| `anvatrix.wage_components` | §7.17.1 | Master with `is_pf_wage`, `is_esi_wage`, `is_bonus_wage`, etc. flags |
| `anvatrix.holidays` | §7.16.2 | Per-tenant per-branch holiday calendar |
| `anvatrix.leave_types` | §7.16.2 | EL/CL/SL/ML/PL/UL with accrual + gender restrictions |
| `anvatrix.leave_balances` | §7.16.2 | Per-user, per-FY, per-type running balance |
| `anvatrix.leave_requests` | §7.16.2 | Apply + approve workflow |
| `anvatrix.shifts` | §7.13 | Morning / Night / Flexi shift definitions |
| `anvatrix.shift_assignments` | §7.13 | User × shift × date range (for rotating shifts) |
| `anvatrix.branches` | §7.13 | Latitude, longitude, geofence_radius_m, timezone |
| `anvatrix.attendance_records` | §7.14 | Daily punch in/out + computed minutes + status |
| `anvatrix.attendance_corrections` | §7.14 | 2-tier correction workflow |
| `anvatrix.job_runs` | §7.21.5 | Background job audit + idempotency |

**Total new tables to add in Sprint 1-7:** ~35. Most are small; the migration runner should create them in dependency order using the schema preamble at the top of §6.

---

## Appendix D: Sprint 1 — Day-1 Coding Checklist

Use this as the first-morning checklist when coding starts. Every item ties back to a section above.

### Environment
- [ ] `.env` populated: Neon `DATABASE_URL`, R2 keys, JWT secrets (separate `JWT_SECRET_TENANT` and `JWT_SECRET_PLATFORM`), Firebase service account path, SMTP creds
- [ ] `.gitignore` confirmed: `.env`, `firebase-service-account.json`, `*.keystore`
- [ ] Backend boots locally: `npm run dev` on port 3000
- [ ] `/health` returns 200
- [ ] `/fcm/status` returns `{ ok: true }`

### Database (Neon Singapore)
- [ ] `CREATE SCHEMA anvatrix` + `SET search_path = anvatrix, public` (per §6 preamble)
- [ ] Extensions: `pgcrypto`, `pg_trgm`, `citext`, `btree_gin`
- [ ] Roles: `anvatrix_app` (RLS-subject), `anvatrix_platform_app` (BYPASSRLS)
- [ ] All enums from §6.1
- [ ] `current_tenant_id()` loud-fail function (§6.4)
- [ ] Core tables in dependency order: `tenants` → `branches` → `users` → `platform_users` → everything else
- [ ] Partition defaults: `audit_logs_default`, `customer_communications_default`, `platform_audit_log_default`
- [ ] RLS enabled + FORCE on every tenant-scoped table (loop in §6.4)
- [ ] Policy grants verified: `anvatrix_app` cannot see other tenants even with raw SQL

### Auth
- [ ] JWT shape matches §5.4.1 (tenant) and §5.4.2 (platform)
- [ ] `refresh_tokens` table created (§5.4.4)
- [ ] Login middleware accepts `fcm_token` + `device_install_id` (§7.1.3)
- [ ] Migrate Vipin Panchal from current `users` table to `platform_users` with role=`platform_owner`
- [ ] `admin.anvatrix.org` route prefix wired; refuses tenant JWTs and vice versa
- [ ] Rate limit on `/auth/login`: 5 attempts / 15 min per (IP + identifier)

### Multi-tenancy
- [ ] Express middleware `tenantContext` runs `BEGIN` + `SET LOCAL app.tenant_id` + (after response) `COMMIT` (§5.3)
- [ ] Idempotency middleware live for POST endpoints (§7.12.1)
- [ ] Test: 2 tenants, each creates a row, each tenant can only see own row even with raw SQL

### Storage
- [ ] R2 bucket `anvatrix-files` exists, CORS configured (§7.19.5)
- [ ] `POST /v1/files/upload-url` returns presigned PUT URL with 15-min TTL
- [ ] `POST /v1/files/:id/confirm` verifies size + checksum
- [ ] `files` table metadata-only (key, size, mime, owner_tenant_id, sha256_hash)

### Flutter
- [ ] Flutter web config injected from `firebase-web-config.json` (apiKey, authDomain, projectId, storageBucket, messagingSenderId, appId, vapidKey)
- [ ] Android `google-services.json` in `android/app/`
- [ ] FCM Push Notifications integration enabled
- [ ] API client `baseUrl` points to backend
- [ ] Authorization: Bearer header attached to authenticated requests

### Compliance baselines (don't ship without these)
- [ ] Privacy policy URL placeholder live on anvatrix.org
- [ ] T&C URL placeholder live
- [ ] Grievance officer name + email published
- [ ] DPA template drafted (dual role per §10.2)
- [ ] Recording disclosure tone clip ready (English + Hindi)
- [ ] Consent capture checkbox on signup form

---

## Appendix E: Quick Reference — Locked Stack at a Glance

```
┌─────────────────────────────────────────────────────────┐
│  FRONTEND      Flutter (Web + Android)                  │
│                iOS deferred to Phase 5                  │
├─────────────────────────────────────────────────────────┤
│  BACKEND       Node.js + Express                        │
│                Render (V1) → AWS ECS (V3)               │
├─────────────────────────────────────────────────────────┤
│  DATABASE      Postgres 18 (Neon, Singapore)            │
│                Schema: anvatrix                         │
│                Pool model + RLS + FORCE                 │
├─────────────────────────────────────────────────────────┤
│  CACHE/QUEUE   Upstash Redis + BullMQ                   │
├─────────────────────────────────────────────────────────┤
│  FILES         Cloudflare R2 (bucket: anvatrix-files)   │
│                Postgres = metadata only                 │
├─────────────────────────────────────────────────────────┤
│  AUTH          Custom JWT (HS256, separate secrets)     │
│                Tenant: crm.anvatrix.org                 │
│                Platform: admin.anvatrix.org (2FA)       │
├─────────────────────────────────────────────────────────┤
│  EMAIL         Gmail SMTP (dev) → Resend (prod)         │
│  SMS           MSG91 (DLT)                              │
│  WHATSAPP      360Dialog primary + AiSensy failover     │
│  PUSH          Firebase Cloud Messaging (FCM only)      │
│                NO Auth, NO Firestore, NO Storage        │
├─────────────────────────────────────────────────────────┤
│  PAYMENTS      Razorpay (UPI Autopay + cards)           │
│                GST invoices, HSN 998314                 │
├─────────────────────────────────────────────────────────┤
│  AI            Claude API (Anthropic)                   │
├─────────────────────────────────────────────────────────┤
│  MONITORING    Sentry + UptimeRobot (V1)                │
│                Grafana Cloud + Better Stack (V2+)       │
└─────────────────────────────────────────────────────────┘
```

---

**END OF BLUEPRINT.**

This is the locked spec. Phase 1 Sprint 1 starts from here. If something needs to change, update this file with owner sign-off + bump the "Locked" date at the top.

_Locked: 2026-05-28 · Owner: Vipin Panchal · Status: FINAL — ready for Sprint 1._
