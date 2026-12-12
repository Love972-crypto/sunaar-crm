-- ============================================================================
-- Anvatrix AI CRM — base schema (Day-1 foundation + Sprint-2 CRM core)
-- ============================================================================
-- Faithful subset of Finalblueprint.md §6 + §7.18.1: schema + extensions + all 14
-- enums + the tenant/org/user/auth/push tables (auth + FCM + bootstrap) + the
-- platform_users / platform_audit_log / file_access_log platform tables.
--
-- Sprint-2 (Day-6) appends the CRM core (§6.2 + §6.3): customers, customer_sources,
-- pipelines, pipeline_stages, customer_stage_transitions — see the CRM section at
-- the bottom of this file. Those 5 tenant-scoped tables are also added to db/rls.sql.
--
-- This file is STRUCTURE ONLY. Row-Level Security is intentionally NOT enabled
-- here — it ships in db/rls.sql and is applied deliberately via `npm run
-- migrate:rls` once the anvatrix_app role exists. Day-1 the app connects as the
-- database owner with RLS off, so cross-tenant login bootstrap just works.
--
-- Idempotent: safe to re-run (CREATE ... IF NOT EXISTS; enums guarded).
-- ============================================================================

CREATE SCHEMA IF NOT EXISTS anvatrix;
SET search_path = anvatrix, public;

CREATE EXTENSION IF NOT EXISTS pgcrypto;   -- gen_random_uuid()
CREATE EXTENSION IF NOT EXISTS pg_trgm;    -- name search
CREATE EXTENSION IF NOT EXISTS citext;     -- case-insensitive email
CREATE EXTENSION IF NOT EXISTS btree_gin;  -- combined btree+GIN indexes

-- ── Enums (§6.1) ─────────────────────────────────────────────────────────────
-- CREATE TYPE has no IF NOT EXISTS, so each is guarded against re-run.
DO $$ BEGIN CREATE TYPE anvatrix.tenant_plan    AS ENUM ('free','starter','growth','enterprise','comp');                                  EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN CREATE TYPE anvatrix.tenant_status  AS ENUM ('trial','active','past_due','suspended','expired','archived','deleted');          EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN CREATE TYPE anvatrix.isolation_mode AS ENUM ('pool','silo');                                                                  EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN CREATE TYPE anvatrix.user_role      AS ENUM ('super_admin','admin','manager','user');           EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN CREATE TYPE anvatrix.platform_role  AS ENUM ('platform_owner','platform_admin','platform_support','platform_billing');         EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN CREATE TYPE anvatrix.partner_type   AS ENUM ('employee','partner');                                                           EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN CREATE TYPE anvatrix.marital_status AS ENUM ('single','married','divorced','widowed','unknown');                              EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN CREATE TYPE anvatrix.task_status    AS ENUM ('pending','in_progress','completed','cancelled');                                 EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN CREATE TYPE anvatrix.task_type      AS ENUM ('call','meeting','whatsapp','email','sms','site_visit','demo','other');           EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN CREATE TYPE anvatrix.comm_type      AS ENUM ('call','sms','whatsapp','email','meeting','note');                                EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN CREATE TYPE anvatrix.comm_direction AS ENUM ('inbound','outbound','internal');                                                EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN CREATE TYPE anvatrix.comm_status    AS ENUM ('queued','sent','delivered','read','failed','received');                          EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN CREATE TYPE anvatrix.call_direction AS ENUM ('incoming','outgoing','missed','rejected','blocked','answered_externally');       EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN CREATE TYPE anvatrix.consent_channel AS ENUM ('whatsapp_promo','whatsapp_txn','sms_promo','sms_txn','email_promo','email_txn','call'); EXCEPTION WHEN duplicate_object THEN NULL; END $$;

-- ── Tenants (platform-level; NOT RLS-scoped) ─────────────────────────────────
CREATE TABLE IF NOT EXISTS anvatrix.tenants (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  slug            CITEXT UNIQUE NOT NULL CHECK (slug ~ '^[a-z0-9][a-z0-9-]{2,62}$'),
  name            TEXT NOT NULL,
  plan            anvatrix.tenant_plan NOT NULL DEFAULT 'free',
  industry        TEXT,
  status          anvatrix.tenant_status NOT NULL DEFAULT 'trial',
  isolation_mode  anvatrix.isolation_mode NOT NULL DEFAULT 'pool',
  settings        JSONB NOT NULL DEFAULT '{}'::jsonb,
  billing_email   CITEXT NOT NULL,
  trial_ends_at   TIMESTAMPTZ,
  -- DPDP §10.11 owner signup-consent record (Day 44). *_ip is nullable (req.ip is
  -- undefined in the test env); marketing defaults FALSE (never pre-ticked, §10.3).
  signup_consent_at     TIMESTAMPTZ,
  signup_consent_ip     TEXT,
  signup_terms_version  TEXT,
  marketing_optin       BOOLEAN NOT NULL DEFAULT FALSE,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  deleted_at      TIMESTAMPTZ
);

-- ── Org structure ────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS anvatrix.branches (
  id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id         UUID NOT NULL REFERENCES anvatrix.tenants(id),
  name              TEXT NOT NULL,
  address           TEXT,
  city              TEXT,
  state             TEXT,
  pincode           TEXT,
  manager_user_id   UUID,
  latitude          NUMERIC(10,7),
  longitude         NUMERIC(10,7),
  geofence_radius_m INTEGER NOT NULL DEFAULT 100,
  timezone          TEXT NOT NULL DEFAULT 'Asia/Kolkata',
  is_active         BOOLEAN NOT NULL DEFAULT TRUE,
  created_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, name)
);
CREATE INDEX IF NOT EXISTS ix_branches_tenant ON anvatrix.branches(tenant_id) WHERE is_active;
-- Sprint-6 — branch short CODE (e.g. 'BLR-HQ'). MANDATORY (every branch must have one),
-- UNIQUE per tenant, stored upper-cased by the API. Idempotent migration: add the
-- column, backfill any legacy rows that predate it with a deterministic, tenant-unique
-- placeholder (derived from the id — admins rename later) so the NOT NULL can't fail on
-- existing data, then enforce NOT NULL.
ALTER TABLE anvatrix.branches ADD COLUMN IF NOT EXISTS code TEXT;
UPDATE anvatrix.branches
   SET code = 'BR-' || upper(left(replace(id::text, '-', ''), 10))
 WHERE code IS NULL OR btrim(code) = '';
ALTER TABLE anvatrix.branches ALTER COLUMN code SET NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS ux_branches_tenant_code
  ON anvatrix.branches (tenant_id, code) WHERE code IS NOT NULL;
-- Day 92 — the tenant's DEFAULT branch (the auto-created "Head Office" from signup).
-- It anchors the super_admin's branch_id FK created in the same signup txn, so it must
-- never be deleted/deactivated; the app shows a "Default" badge and the API blocks its
-- deactivation. Exactly ONE default per tenant (partial unique index). Idempotent:
-- add the column, backfill the OLDEST branch per tenant (the signup one) as default for
-- any tenant that has none yet, then enforce one-default-per-tenant.
ALTER TABLE anvatrix.branches ADD COLUMN IF NOT EXISTS is_default BOOLEAN NOT NULL DEFAULT FALSE;
UPDATE anvatrix.branches b
   SET is_default = TRUE
 WHERE b.id = (SELECT id FROM anvatrix.branches b2
                WHERE b2.tenant_id = b.tenant_id
                ORDER BY b2.created_at ASC, b2.id ASC
                LIMIT 1)
   AND NOT EXISTS (SELECT 1 FROM anvatrix.branches b3
                    WHERE b3.tenant_id = b.tenant_id AND b3.is_default);
CREATE UNIQUE INDEX IF NOT EXISTS ux_branches_tenant_default
  ON anvatrix.branches (tenant_id) WHERE is_default;

CREATE TABLE IF NOT EXISTS anvatrix.departments (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id    UUID NOT NULL REFERENCES anvatrix.tenants(id),
  branch_id    UUID NOT NULL REFERENCES anvatrix.branches(id) ON DELETE CASCADE,
  name         TEXT NOT NULL,
  head_user_id UUID,
  is_active    BOOLEAN NOT NULL DEFAULT TRUE,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (branch_id, name)
);

CREATE TABLE IF NOT EXISTS anvatrix.designations (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id     UUID NOT NULL REFERENCES anvatrix.tenants(id),
  department_id UUID NOT NULL REFERENCES anvatrix.departments(id) ON DELETE CASCADE,
  name          TEXT NOT NULL,
  level         INTEGER,
  is_active     BOOLEAN NOT NULL DEFAULT TRUE,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (department_id, name)
);

CREATE TABLE IF NOT EXISTS anvatrix.shifts (
  id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id         UUID NOT NULL REFERENCES anvatrix.tenants(id),
  name              TEXT NOT NULL,
  start_time        TIME NOT NULL,
  end_time          TIME NOT NULL,
  break_minutes     INTEGER DEFAULT 60,
  late_grace_min    INTEGER DEFAULT 15,
  late_fine_per_min NUMERIC(10,2) DEFAULT 0,
  half_day_after_late_min INTEGER DEFAULT 60,
  absent_after_late_min   INTEGER DEFAULT 240,
  weekly_off_days   INTEGER[] DEFAULT '{0}',
  created_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, name)
);
-- Sprint-6 Day-29 T3 — soft-delete flag, consistent with branches/departments/
-- designations (deactivate-with-guard rather than a hard DELETE). Idempotent ALTER.
ALTER TABLE anvatrix.shifts ADD COLUMN IF NOT EXISTS is_active BOOLEAN NOT NULL DEFAULT TRUE;

-- Sprint-6 (post Day-29) — TIERED late fines (§7.13 redesign). An ordered JSONB ladder
-- of { "upto_min": <inclusive last fined minute>, "fine": "<canonical 2dp money string>" }
-- REPLACES the flat late_fine_per_min. The old column is KEPT (deprecated, no longer read)
-- until a LATER owner-run DROP, so in-flight old code never 500s on a missing column.
-- zod is the validation authority; this CHECK is a belt-and-suspenders array/length backstop
-- only (it cannot express ascending/coherence/money-scale — those are cross-field). Idempotent.
ALTER TABLE anvatrix.shifts ADD COLUMN IF NOT EXISTS late_fine_slabs JSONB NOT NULL DEFAULT '[]'::jsonb;
DO $$ BEGIN
  ALTER TABLE anvatrix.shifts ADD CONSTRAINT shifts_fine_slabs_is_array
    CHECK (jsonb_typeof(late_fine_slabs) = 'array' AND jsonb_array_length(late_fine_slabs) <= 8);
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

-- Sprint-6 Day-30 — brand/profile images stored on Cloudflare R2, served via the public
-- base URL (config.r2.publicBaseUrl). We store the FULL public URL (not the key) so reads
-- need no presign; uploads go straight to R2 via a presigned PUT. Idempotent ALTERs.
ALTER TABLE anvatrix.tenants ADD COLUMN IF NOT EXISTS logo_url   TEXT;
ALTER TABLE anvatrix.users   ADD COLUMN IF NOT EXISTS avatar_url TEXT;

-- ── Users / employees (§6.2) ──────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS anvatrix.users (
  id                   UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id            UUID NOT NULL REFERENCES anvatrix.tenants(id),
  branch_id            UUID REFERENCES anvatrix.branches(id) ON DELETE SET NULL,
  department_id        UUID REFERENCES anvatrix.departments(id) ON DELETE SET NULL,
  designation_id       UUID REFERENCES anvatrix.designations(id) ON DELETE SET NULL,
  reporting_to_user_id UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  shift_id             UUID REFERENCES anvatrix.shifts(id) ON DELETE SET NULL,
  role                 anvatrix.user_role NOT NULL DEFAULT 'user',
  name                 VARCHAR(120) NOT NULL,
  mobile               VARCHAR(20) NOT NULL,
  email                CITEXT NOT NULL,
  password_hash        TEXT NOT NULL,
  emp_code             VARCHAR(50),
  partner_type         anvatrix.partner_type,
  date_of_joining      DATE,
  date_of_leaving      DATE,
  is_crm_user          BOOLEAN NOT NULL DEFAULT FALSE,
  is_email_verified    BOOLEAN NOT NULL DEFAULT FALSE,
  token_version        INTEGER NOT NULL DEFAULT 1,
  is_active            BOOLEAN NOT NULL DEFAULT TRUE,
  last_login_at        TIMESTAMPTZ,
  routing_weight       INTEGER NOT NULL DEFAULT 1,
  availability         TEXT NOT NULL DEFAULT 'available',
  skills               TEXT[],
  -- Day 182 — SCIM 2.0 provisioning trace (mirrors migrate-tenant-scim-config.sql). scim_external_id
  -- is the IdP's stable user id; scim_managed marks a user the IdP owns (created/updated via SCIM).
  scim_external_id     TEXT,
  scim_managed         BOOLEAN NOT NULL DEFAULT FALSE,
  created_at           TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, email),
  UNIQUE (tenant_id, mobile),
  UNIQUE (tenant_id, emp_code) DEFERRABLE INITIALLY DEFERRED
);
CREATE INDEX IF NOT EXISTS ix_users_tenant_branch ON anvatrix.users(tenant_id, branch_id) WHERE is_active;
-- NOTE: the ux_users_scim_external index (on the Day-182 scim_external_id column) is created by
-- migrate-tenant-scim-config.sql — NOT here — because on an EXISTING DB this base schema is a no-op
-- (CREATE TABLE IF NOT EXISTS skips the new columns), so an index on scim_external_id at base-schema
-- time would fail ('column does not exist'). The migration ALTERs the column IN, then builds the index.
CREATE INDEX IF NOT EXISTS ix_users_tenant_dept   ON anvatrix.users(tenant_id, department_id) WHERE is_active;
CREATE INDEX IF NOT EXISTS ix_users_tenant_crm    ON anvatrix.users(tenant_id, is_crm_user) WHERE is_active;

-- Effective-dated employee shift history. Register/report rows resolve the latest
-- assignment whose effective_from <= attendance date and fall back to users.shift_id
-- when no history exists, so old tenants keep their existing behaviour.
CREATE TABLE IF NOT EXISTS anvatrix.user_shift_assignments (
  id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id      UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  user_id        UUID NOT NULL REFERENCES anvatrix.users(id) ON DELETE CASCADE,
  shift_id       UUID NOT NULL REFERENCES anvatrix.shifts(id) ON DELETE RESTRICT,
  effective_from DATE NOT NULL,
  created_by     UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, user_id, effective_from)
);
CREATE INDEX IF NOT EXISTS ix_user_shift_assignments_lookup
  ON anvatrix.user_shift_assignments (tenant_id, user_id, effective_from DESC);
CREATE INDEX IF NOT EXISTS ix_user_shift_assignments_shift
  ON anvatrix.user_shift_assignments (tenant_id, shift_id, effective_from DESC);

-- ── Refresh tokens (§5.4.4) ────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS anvatrix.refresh_tokens (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       UUID REFERENCES anvatrix.tenants(id),   -- NULL for platform tokens
  user_id         UUID NOT NULL,
  user_type       TEXT NOT NULL CHECK (user_type IN ('tenant','platform')),
  token_hash      TEXT NOT NULL UNIQUE,
  parent_token_id UUID REFERENCES anvatrix.refresh_tokens(id),
  issued_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
  expires_at      TIMESTAMPTZ NOT NULL,
  revoked_at      TIMESTAMPTZ,
  revoked_reason  TEXT,
  user_agent      TEXT,
  ip              INET
);
CREATE INDEX IF NOT EXISTS ix_rt_user_active ON anvatrix.refresh_tokens(user_id, user_type) WHERE revoked_at IS NULL;
CREATE INDEX IF NOT EXISTS ix_rt_expiry      ON anvatrix.refresh_tokens(expires_at)         WHERE revoked_at IS NULL;

-- ── Email verification + password reset tokens (hashed, expiring) ────────────────
CREATE TABLE IF NOT EXISTS anvatrix.email_verification_tokens (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   UUID NOT NULL REFERENCES anvatrix.tenants(id),
  user_id     UUID NOT NULL REFERENCES anvatrix.users(id) ON DELETE CASCADE,
  token_hash  TEXT NOT NULL UNIQUE,
  expires_at  TIMESTAMPTZ NOT NULL,
  used_at     TIMESTAMPTZ,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS ix_evt_user ON anvatrix.email_verification_tokens(user_id) WHERE used_at IS NULL;

CREATE TABLE IF NOT EXISTS anvatrix.password_reset_tokens (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   UUID NOT NULL REFERENCES anvatrix.tenants(id),
  user_id     UUID NOT NULL REFERENCES anvatrix.users(id) ON DELETE CASCADE,
  token_hash  TEXT NOT NULL UNIQUE,
  expires_at  TIMESTAMPTZ NOT NULL,
  used_at     TIMESTAMPTZ,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS ix_prt_user ON anvatrix.password_reset_tokens(user_id) WHERE used_at IS NULL;

-- ── Push: device tokens + in-app notifications (§6.2) ────────────────────────────
CREATE TABLE IF NOT EXISTS anvatrix.device_tokens (
  id            BIGSERIAL PRIMARY KEY,
  tenant_id     UUID NOT NULL,
  user_id       UUID NOT NULL REFERENCES anvatrix.users(id),
  fcm_token     TEXT UNIQUE NOT NULL,
  device_id     TEXT NOT NULL,
  platform      TEXT NOT NULL,
  app_version   TEXT,
  locale        TEXT DEFAULT 'en',
  timezone      TEXT DEFAULT 'Asia/Kolkata',
  registered_at TIMESTAMPTZ DEFAULT now(),
  last_seen_at  TIMESTAMPTZ DEFAULT now(),
  is_active     BOOLEAN DEFAULT TRUE
);
CREATE INDEX IF NOT EXISTS ix_dt_user ON anvatrix.device_tokens(user_id) WHERE is_active;

CREATE TABLE IF NOT EXISTS anvatrix.notifications (
  id          BIGSERIAL PRIMARY KEY,
  tenant_id   UUID NOT NULL,
  user_id     UUID NOT NULL,
  event_type  TEXT NOT NULL,
  title       TEXT NOT NULL,
  body        TEXT,
  deep_link   TEXT,
  payload     JSONB,
  priority    TEXT NOT NULL DEFAULT 'MED',
  read_at     TIMESTAMPTZ,
  created_at  TIMESTAMPTZ DEFAULT now(),
  expires_at  TIMESTAMPTZ DEFAULT now() + INTERVAL '30 days'
);
CREATE INDEX IF NOT EXISTS ix_notif_user_unread ON anvatrix.notifications(tenant_id, user_id) WHERE read_at IS NULL;

-- Per-user notification preferences (apptask Day-28 T3/T4). `muted_push_events` holds
-- the event_types whose PUSH the user turned off; quiet hours (evaluated in the
-- tenant's timezone) suppress push during a window. IN-APP notifications are ALWAYS
-- stored — these gate the PUSH only. One row per user.
CREATE TABLE IF NOT EXISTS anvatrix.notification_preferences (
  tenant_id           UUID NOT NULL REFERENCES anvatrix.tenants(id),
  user_id             UUID NOT NULL REFERENCES anvatrix.users(id) ON DELETE CASCADE,
  muted_push_events   TEXT[] NOT NULL DEFAULT '{}',
  quiet_hours_enabled BOOLEAN NOT NULL DEFAULT FALSE,
  quiet_start         TIME,
  quiet_end           TIME,
  updated_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id)
);

-- ── Platform-level tables (§7.18.1) ──────────────────────────────────────────
-- Platform staff (you + Anvatrix ops) live OUTSIDE tenants, in their own table —
-- NEVER mixed with tenant users. NOT RLS-scoped: queried only by platform
-- endpoints over a BYPASSRLS connection (anvatrix_platform_app). Mandatory 2FA —
-- the login middleware refuses a session JWT until totp_enabled = TRUE.
CREATE TABLE IF NOT EXISTS anvatrix.platform_users (
  id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  email            CITEXT UNIQUE NOT NULL,
  name             TEXT NOT NULL CHECK (length(name) <= 120),
  mobile           TEXT,
  password_hash    TEXT NOT NULL,                    -- bcrypt cost 12 minimum
  role             anvatrix.platform_role NOT NULL,
  permissions      TEXT[] NOT NULL DEFAULT '{}',
  totp_secret      TEXT,                              -- mandatory 2FA setup
  totp_enabled     BOOLEAN NOT NULL DEFAULT FALSE,    -- no session JWT until TRUE
  recovery_codes   TEXT[] DEFAULT '{}',               -- SHA-256 hashed; one-time use
  is_active        BOOLEAN NOT NULL DEFAULT TRUE,
  last_login_at    TIMESTAMPTZ,
  last_login_ip    INET,
  token_version    INTEGER NOT NULL DEFAULT 1,
  created_by       UUID REFERENCES anvatrix.platform_users(id),  -- NULL for bootstrap row
  created_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
  deleted_at       TIMESTAMPTZ
);
CREATE INDEX IF NOT EXISTS ix_platform_users_active ON anvatrix.platform_users(email) WHERE deleted_at IS NULL;

-- Cross-tenant access audit — MANDATORY trust foundation. Every impersonation,
-- comp grant, suspend, etc. is logged here BEFORE data is served. Partitioned by
-- created_at; the DEFAULT partition guarantees the first INSERT never crashes
-- before a time-range partition exists.
-- NOTE: a partitioned table's PRIMARY KEY MUST include the partition key, so the
-- PK is (id, created_at) — not (id) alone as the §7.18.1 snippet shows.
CREATE TABLE IF NOT EXISTS anvatrix.platform_audit_log (
  id                    UUID NOT NULL DEFAULT gen_random_uuid(),
  platform_user_id      UUID NOT NULL REFERENCES anvatrix.platform_users(id),
  action                TEXT NOT NULL,                    -- 'impersonate_tenant', 'grant_comp', 'suspend_tenant', ...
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
  created_at            TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (id, created_at)
) PARTITION BY RANGE (created_at);
CREATE TABLE IF NOT EXISTS anvatrix.platform_audit_log_default
  PARTITION OF anvatrix.platform_audit_log DEFAULT;
CREATE INDEX IF NOT EXISTS ix_pal_user   ON anvatrix.platform_audit_log(platform_user_id, created_at DESC);
CREATE INDEX IF NOT EXISTS ix_pal_tenant ON anvatrix.platform_audit_log(target_tenant_id, created_at DESC) WHERE target_tenant_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS ix_pal_action ON anvatrix.platform_audit_log(action, created_at DESC);

-- Per-file view/download/delete/share audit (tenant-scoped). Declared here per
-- §7.18.1. The blueprint's `file_id REFERENCES anvatrix.files(id)` FK is
-- intentionally OMITTED for now — the `files` table ships with the files module
-- (later sprint). When `files` exists, add the FK:
--   ALTER TABLE anvatrix.file_access_log
--     ADD CONSTRAINT fk_fal_file FOREIGN KEY (file_id)
--     REFERENCES anvatrix.files(id) ON DELETE CASCADE;
CREATE TABLE IF NOT EXISTS anvatrix.file_access_log (
  id           BIGSERIAL PRIMARY KEY,
  tenant_id    UUID NOT NULL REFERENCES anvatrix.tenants(id),
  file_id      UUID NOT NULL,                              -- FK → anvatrix.files(id) added later
  user_id      UUID,                                      -- NULL for platform_user impersonation
  action       TEXT NOT NULL CHECK (action IN ('view','download','delete','share')),
  ip_address   INET,
  user_agent   TEXT,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS ix_fal_file ON anvatrix.file_access_log(file_id, created_at DESC);

-- Platform admin panel lists/filters tenants by plan + status (§7.18.7 dashboard).
CREATE INDEX IF NOT EXISTS ix_tenants_plan_status ON anvatrix.tenants(plan, status);

-- ============================================================================
-- CRM core — customers / sources / pipelines / stages  (§6.2 + §6.3 · Sprint 2, Day 6)
-- ============================================================================
-- Unified lead+customer model: a "lead" IS a customer at lifecycle_stage='lead'.
-- All 5 tables are tenant-scoped (tenant_id) → they are ALSO added to the db/rls.sql
-- loop in this same Day-6 change (a tenant_id table left out = silent isolation gap).
-- Faithful to Finalblueprint §6.2; schema-qualified + idempotent to match Day-1 above.
--
-- tenant_id FK: customers + pipelines carry REFERENCES tenants(id) (as in §6.2). The
-- high-write child tables (customer_sources, pipeline_stages, customer_stage_transitions)
-- omit the tenant FK — matching §6.2 and the Day-1 device_tokens/notifications pattern.
-- Their tenant_id is still guaranteed correct: once in the RLS loop, every INSERT must
-- satisfy WITH CHECK (tenant_id = current_tenant_id()), so RLS — not an FK — enforces it.

-- ── Customers / leads (§6.2) ──────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS anvatrix.customers (
  id                     UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id              UUID NOT NULL REFERENCES anvatrix.tenants(id),
  branch_id              UUID REFERENCES anvatrix.branches(id) ON DELETE SET NULL,
  assigned_agent_id      UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,

  -- Identity (phone/email normalization lands Day-7)
  name                   TEXT NOT NULL,
  first_name             TEXT,
  last_name              TEXT,
  phone_e164             TEXT,                       -- canonical E.164 (+91…)
  phone_type             TEXT,                       -- 'MOBILE' | 'FIXED_LINE'
  phone_alt_e164         TEXT,
  email                  CITEXT,
  email_normalized       TEXT,                       -- lowercase, gmail-dot-stripped

  -- Personal
  dob                    DATE,
  doa                    DATE,                        -- anniversary
  marital_status         anvatrix.marital_status DEFAULT 'unknown',
  gender                 TEXT,
  language_pref          TEXT,                        -- 'hi','en','ta','te','mr','bn',…

  -- Address
  city                   TEXT,
  state                  TEXT,
  pincode                TEXT,
  country                TEXT DEFAULT 'India',

  -- CRM placement. pipeline_id / stage_id are intentionally bare UUIDs (no FK), per
  -- §6.2: a customer may reference a pipeline/stage that gets reconfigured, and the
  -- hot write path skips the FK check. RLS + app logic enforce validity.
  pipeline_id            UUID,
  stage_id               UUID,
  stage_entered_at       TIMESTAMPTZ,
  lifecycle_stage        TEXT NOT NULL DEFAULT 'lead', -- lead|opportunity|customer|won|lost
  temperature            TEXT,                         -- 'cold','warm','hot'
  score_current          INTEGER DEFAULT 0,
  tags                   TEXT[] DEFAULT '{}',
  notes                  TEXT,

  -- Lifecycle timestamps
  first_contacted_at     TIMESTAMPTZ,
  last_contacted_at      TIMESTAMPTZ,
  last_engaged_at        TIMESTAMPTZ,
  next_follow_up_at      TIMESTAMPTZ,

  -- Deal info (once won/lost)
  deal_value             NUMERIC(15,2),
  won_at                 TIMESTAMPTZ,
  lost_at                TIMESTAMPTZ,
  lost_reason            TEXT,

  -- Compliance — per-channel granular flags (§6.2)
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
  -- Structured DPDP consent record (apptask Day-6 T1 + Finalblueprint DPDP §). Coexists
  -- with the booleans above: booleans = fast per-channel checks; consent_status = the
  -- auditable grant/withdraw record (granted, at, ip, source, version per category).
  consent_status         JSONB NOT NULL DEFAULT '{
    "transactional": {"granted": false, "at": null, "ip": null, "source": null, "version": null},
    "marketing":     {"granted": false, "at": null, "ip": null, "source": null, "version": null}
  }'::jsonb,

  -- Per-tenant flexibility
  custom_fields          JSONB NOT NULL DEFAULT '{}'::jsonb,

  -- Audit
  created_by             UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  created_at             TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at             TIMESTAMPTZ NOT NULL DEFAULT now(),
  deleted_at             TIMESTAMPTZ
);

-- One ACTIVE (non-deleted) customer per (tenant, phone). Partial unique → allows many
-- soft-deleted rows and many NULL-phone rows to coexist. (§6.2)
CREATE UNIQUE INDEX IF NOT EXISTS ux_cust_tenant_phone ON anvatrix.customers (tenant_id, phone_e164)
  WHERE phone_e164 IS NOT NULL AND deleted_at IS NULL;

-- §6.3 indexes — cardinal rule: tenant_id is the FIRST column of every composite index.
CREATE INDEX IF NOT EXISTS ix_cust_tenant_assigned  ON anvatrix.customers (tenant_id, assigned_agent_id) WHERE deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS ix_cust_tenant_stage     ON anvatrix.customers (tenant_id, stage_id)          WHERE deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS ix_cust_tenant_followup  ON anvatrix.customers (tenant_id, next_follow_up_at)  WHERE deleted_at IS NULL AND next_follow_up_at IS NOT NULL;
CREATE INDEX IF NOT EXISTS ix_cust_tenant_created   ON anvatrix.customers (tenant_id, created_at DESC);
-- Lead-inbox list (filter by lifecycle_stage, newest first) — apptask Day-6 T5.
CREATE INDEX IF NOT EXISTS ix_cust_tenant_lifecycle ON anvatrix.customers (tenant_id, lifecycle_stage, created_at DESC) WHERE deleted_at IS NULL;
-- GIN: needs btree_gin (leading tenant_id) + pg_trgm (name search) — both CREATEd above.
CREATE INDEX IF NOT EXISTS ix_cust_custom_fields_gin ON anvatrix.customers USING GIN (tenant_id, custom_fields jsonb_path_ops);
CREATE INDEX IF NOT EXISTS ix_cust_tags_gin          ON anvatrix.customers USING GIN (tenant_id, tags);
CREATE INDEX IF NOT EXISTS ix_cust_name_trgm         ON anvatrix.customers USING GIN (tenant_id, name gin_trgm_ops);

-- ── Day-18 SLA breach sweeper + lifecycle-move audit (apptask Day-18) ──────────
-- Per-stage-dwell SLA alert marker. NULL = NOT yet alerted for the CURRENT stage
-- dwell (sweeper-claimable); a timestamp = the instant the breach fired (dedupe:
-- fire once per dwell + audit of when). RESET to NULL on every stage entry — both
-- PATCH /v1/customers/:id (lifecycle change) and POST /:id/stage. Dwell is measured
-- from customers.stage_entered_at (NOT pipeline_stages.sla_minutes, unseeded in V1).
ALTER TABLE anvatrix.customers ADD COLUMN IF NOT EXISTS sla_alert_at TIMESTAMPTZ;

-- Sweeper hot path: un-alerted, assigned, live rows keyed by (stage, dwell-start).
-- Mirrors ix_task_reminders_due. The predicate MUST match the slaSweeper claim
-- WHERE exactly so the planner uses it for the per-minute breach scan.
CREATE INDEX IF NOT EXISTS ix_cust_sla_breach
  ON anvatrix.customers (lifecycle_stage, stage_entered_at)
  WHERE sla_alert_at IS NULL AND deleted_at IS NULL AND assigned_agent_id IS NOT NULL;

-- Lifecycle-keyed audit columns on the transitions table (the UUID stage_id cols
-- stay for pipeline moves; a lifecycle PATCH has no UUID stage, so it fills these).
ALTER TABLE anvatrix.customer_stage_transitions ADD COLUMN IF NOT EXISTS from_lifecycle TEXT;
ALTER TABLE anvatrix.customer_stage_transitions ADD COLUMN IF NOT EXISTS to_lifecycle   TEXT;

-- One-time, idempotent backfill so legacy rows (created before stage_entered_at was
-- stamped on insert) become SLA-sweepable without waiting for their next move.
UPDATE anvatrix.customers
   SET stage_entered_at = COALESCE(stage_entered_at, updated_at, created_at)
 WHERE stage_entered_at IS NULL AND deleted_at IS NULL;

-- ── Lead sources — one customer → many attribution rows (§6.2) ────────────────
CREATE TABLE IF NOT EXISTS anvatrix.customer_sources (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       UUID NOT NULL,                      -- no FK (high-write); RLS enforces tenant
  customer_id     UUID NOT NULL REFERENCES anvatrix.customers(id) ON DELETE CASCADE,
  source          TEXT NOT NULL,   -- 'whatsapp','instagram_dm','fb_lead_ads','website_form','excel_import','manual','phone_call','referral'
  source_subtype  TEXT,
  campaign_id     TEXT,
  utm_source      TEXT,
  utm_medium      TEXT,
  utm_campaign    TEXT,
  referrer_url    TEXT,
  is_first_touch  BOOLEAN DEFAULT FALSE,
  is_last_touch   BOOLEAN DEFAULT FALSE,
  captured_at     TIMESTAMPTZ NOT NULL,
  metadata        JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at      TIMESTAMPTZ DEFAULT now()
);
CREATE INDEX IF NOT EXISTS ix_csrc_tenant_customer ON anvatrix.customer_sources (tenant_id, customer_id);

-- Device call-log sync (Sprint 17, Day 82). One row per phone call observed on a
-- user's device; repeated syncs dedupe on the deterministic device_call_id.
CREATE TABLE IF NOT EXISTS anvatrix.call_logs (
  id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id         UUID NOT NULL REFERENCES anvatrix.tenants(id),
  agent_user_id     UUID NOT NULL REFERENCES anvatrix.users(id) ON DELETE CASCADE,
  customer_id       UUID REFERENCES anvatrix.customers(id) ON DELETE SET NULL,
  device_install_id TEXT NOT NULL,
  device_call_id    TEXT NOT NULL,
  raw_number        TEXT,
  phone_e164        TEXT,
  call_type         TEXT NOT NULL CHECK (call_type IN (
    'incoming','outgoing','missed','rejected','blocked','voicemail','unknown'
  )),
  occurred_at       TIMESTAMPTZ NOT NULL,
  duration_seconds  INTEGER NOT NULL DEFAULT 0 CHECK (duration_seconds >= 0),
  cached_name       TEXT,
  created_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, agent_user_id, device_install_id, device_call_id)
);
CREATE INDEX IF NOT EXISTS ix_call_logs_tenant_agent_time
  ON anvatrix.call_logs (tenant_id, agent_user_id, occurred_at DESC);
CREATE INDEX IF NOT EXISTS ix_call_logs_tenant_customer_time
  ON anvatrix.call_logs (tenant_id, customer_id, occurred_at DESC)
  WHERE customer_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS ix_call_logs_tenant_phone_time
  ON anvatrix.call_logs (tenant_id, phone_e164, occurred_at DESC)
  WHERE phone_e164 IS NOT NULL;

CREATE TABLE IF NOT EXISTS anvatrix.call_recordings (
  id                            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id                     UUID NOT NULL REFERENCES anvatrix.tenants(id),
  call_log_id                   UUID NOT NULL REFERENCES anvatrix.call_logs(id) ON DELETE CASCADE,
  agent_user_id                 UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  customer_id                   UUID REFERENCES anvatrix.customers(id) ON DELETE SET NULL,
  storage_key                   TEXT NOT NULL,
  file_name                     TEXT,
  content_type                  TEXT NOT NULL DEFAULT 'application/octet-stream',
  size_bytes                    INTEGER CHECK (size_bytes IS NULL OR size_bytes >= 0),
  duration_ms                   INTEGER CHECK (duration_ms IS NULL OR duration_ms >= 0),
  status                        TEXT NOT NULL DEFAULT 'pending'
                                CHECK (status IN ('pending','active','failed','deleted')),
  disclosure_required           BOOLEAN NOT NULL DEFAULT FALSE,
  disclosure_language           TEXT,
  disclosure_preamble_version   TEXT,
  disclosure_accepted_at        TIMESTAMPTZ,
  -- Day 96: R2 multipart UploadId for an in-flight large-recording upload. NULL on
  -- the single-PUT path; the only handle to complete/abort the session. Server-only.
  multipart_upload_id           TEXT,
  -- Day 97: retention auto-expiry. expires_at is baked in at confirm time (created_at +
  -- per-tenant retention; NULL = exempt, e.g. regulated industries). The expiry sweeper
  -- soft-deletes rows past expires_at and stamps deleted_at.
  expires_at                    TIMESTAMPTZ,
  deleted_at                    TIMESTAMPTZ,
  created_at                    TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at                    TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, call_log_id)
);
ALTER TABLE anvatrix.call_recordings
  ADD COLUMN IF NOT EXISTS agent_user_id UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL;
ALTER TABLE anvatrix.call_recordings
  ADD COLUMN IF NOT EXISTS customer_id UUID REFERENCES anvatrix.customers(id) ON DELETE SET NULL;
ALTER TABLE anvatrix.call_recordings
  ADD COLUMN IF NOT EXISTS multipart_upload_id TEXT;
ALTER TABLE anvatrix.call_recordings
  ADD COLUMN IF NOT EXISTS expires_at TIMESTAMPTZ;
ALTER TABLE anvatrix.call_recordings
  ADD COLUMN IF NOT EXISTS deleted_at TIMESTAMPTZ;
ALTER TABLE anvatrix.call_logs
  ADD COLUMN IF NOT EXISTS recording_id UUID REFERENCES anvatrix.call_recordings(id) ON DELETE SET NULL;
-- Recording reconciliation (audit 21-Aug-2026): durable promise + explicit terminal miss.
ALTER TABLE anvatrix.call_logs
  ADD COLUMN IF NOT EXISTS recording_expected_at TIMESTAMPTZ;
ALTER TABLE anvatrix.call_logs
  ADD COLUMN IF NOT EXISTS recording_missing_reason TEXT;
ALTER TABLE anvatrix.call_logs
  ADD COLUMN IF NOT EXISTS started_at TIMESTAMPTZ;
ALTER TABLE anvatrix.call_logs
  ADD COLUMN IF NOT EXISTS ended_at TIMESTAMPTZ;
ALTER TABLE anvatrix.call_logs
  ADD COLUMN IF NOT EXISTS connected_at TIMESTAMPTZ;
ALTER TABLE anvatrix.call_logs
  ADD COLUMN IF NOT EXISTS timing_source TEXT;
ALTER TABLE anvatrix.call_logs
  DROP CONSTRAINT IF EXISTS call_logs_call_timing_range_check;
ALTER TABLE anvatrix.call_logs
  ADD CONSTRAINT call_logs_call_timing_range_check
  CHECK (started_at IS NULL OR ended_at IS NULL OR ended_at >= started_at);
ALTER TABLE anvatrix.call_logs
  DROP CONSTRAINT IF EXISTS call_logs_timing_source_check;
ALTER TABLE anvatrix.call_logs
  ADD CONSTRAINT call_logs_timing_source_check
  CHECK (timing_source IS NULL OR timing_source IN ('phone_state', 'call_log_inferred'));
CREATE INDEX IF NOT EXISTS ix_call_logs_recording_expected
  ON anvatrix.call_logs (tenant_id, agent_user_id, recording_expected_at)
  WHERE recording_expected_at IS NOT NULL;
CREATE INDEX IF NOT EXISTS ix_call_recordings_tenant_status
  ON anvatrix.call_recordings (tenant_id, status, created_at DESC);
-- Day 97 — partial index for the cross-tenant expiry sweep (expires_at leading).
CREATE INDEX IF NOT EXISTS ix_call_recordings_expiry
  ON anvatrix.call_recordings (expires_at)
  WHERE status = 'active' AND expires_at IS NOT NULL;
CREATE INDEX IF NOT EXISTS ix_call_recordings_tenant_call
  ON anvatrix.call_recordings (tenant_id, call_log_id);
CREATE INDEX IF NOT EXISTS ix_call_recordings_tenant_agent
  ON anvatrix.call_recordings (tenant_id, agent_user_id, created_at DESC)
  WHERE agent_user_id IS NOT NULL;

-- Day 94 (§7.7) — "mark important" coaching flag on call_logs (the row that ALWAYS
-- exists, so a missed / log-only call with no recording is still flaggable). Mirrored in
-- db/migrate-call-coaching-notes.sql for already-existing databases.
ALTER TABLE anvatrix.call_logs
  ADD COLUMN IF NOT EXISTS is_important BOOLEAN NOT NULL DEFAULT FALSE;
ALTER TABLE anvatrix.call_logs
  ADD COLUMN IF NOT EXISTS flagged_by UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL;
ALTER TABLE anvatrix.call_logs
  ADD COLUMN IF NOT EXISTS flagged_at TIMESTAMPTZ;
CREATE INDEX IF NOT EXISTS ix_call_logs_tenant_important
  ON anvatrix.call_logs (tenant_id, occurred_at DESC)
  WHERE is_important = TRUE;

-- Day 94 (§7.7) — quick agent notes attached to a call (append-only; note_type lets the
-- Day-99 manager-coaching workflow add 'manager_feedback' rows with no further migration).
-- Tenant-scoped → also added to the db/rls.sql FOREACH loop (a tenant_id table left out = leak).
CREATE TABLE IF NOT EXISTS anvatrix.call_notes (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       UUID NOT NULL REFERENCES anvatrix.tenants(id),
  call_log_id     UUID NOT NULL REFERENCES anvatrix.call_logs(id) ON DELETE CASCADE,
  author_user_id  UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  note_type       TEXT NOT NULL DEFAULT 'agent_note'
                  CHECK (note_type IN ('agent_note','manager_feedback')),
  body            TEXT NOT NULL CHECK (char_length(body) BETWEEN 1 AND 2000),
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS ix_call_notes_tenant_call
  ON anvatrix.call_notes (tenant_id, call_log_id, created_at DESC);

-- ── Pipelines + stages — per-tenant configurable (§6.2) ───────────────────────
CREATE TABLE IF NOT EXISTS anvatrix.pipelines (
  id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id         UUID NOT NULL REFERENCES anvatrix.tenants(id),
  name              TEXT NOT NULL,
  is_default        BOOLEAN NOT NULL DEFAULT FALSE,
  industry_template TEXT,
  UNIQUE (tenant_id, name)
);

CREATE TABLE IF NOT EXISTS anvatrix.pipeline_stages (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       UUID NOT NULL,                       -- no FK (config child); RLS enforces tenant
  pipeline_id     UUID NOT NULL REFERENCES anvatrix.pipelines(id) ON DELETE CASCADE,
  name            TEXT NOT NULL,
  position        INTEGER NOT NULL,
  stage_type      TEXT NOT NULL,   -- 'open','won','lost','nurture'
  color           TEXT,
  probability     INTEGER,         -- 0..100 for forecasting
  sla_minutes     INTEGER,         -- max dwell time before alert
  required_fields TEXT[],          -- fields required to enter this stage
  UNIQUE (pipeline_id, position)
);

-- ── Stage transitions — append-only history with reason (§6.2) ────────────────
-- NOTE: Finalblueprint's RLS loop + apptask Day-6 T4 mention BOTH
-- "customer_stage_transitions" AND "customer_stage_history", but only THIS table has
-- a DDL in the blueprint (§6.2, its header literally reads "STAGE TRANSITIONS
-- (history)"). They are the SAME table under two names — a doc inconsistency. We
-- create the one real table and reference it everywhere; no phantom
-- customer_stage_history table is created. customer_id / *_stage_id / changed_by are
-- intentionally bare UUIDs (no FK) so the audit trail survives a customer/stage
-- hard-delete or pipeline reconfiguration (append-only history must never cascade away).
CREATE TABLE IF NOT EXISTS anvatrix.customer_stage_transitions (
  id             BIGSERIAL PRIMARY KEY,
  tenant_id      UUID NOT NULL,                        -- no FK (high-write); RLS enforces tenant
  customer_id    UUID NOT NULL,
  from_stage_id  UUID,
  to_stage_id    UUID,
  duration_ms    BIGINT,          -- time spent in from_stage before this move
  changed_by     UUID,
  reason         TEXT,
  changed_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);
-- "Show stage history of customer X, newest first" (Day-9 / Day-13 timeline).
CREATE INDEX IF NOT EXISTS ix_cst_tenant_customer ON anvatrix.customer_stage_transitions (tenant_id, customer_id, changed_at DESC);

-- ── Tasks / reminders (§7.5 · Sprint 2, Day 9) ────────────────────────────────
-- A follow-up action (call / meeting / site_visit / …) optionally tied to a customer
-- and assigned to a user. customer_id CASCADEs (a hard-deleted customer's tasks go
-- with it); assigned_to_user_id SET NULL so a task survives the assignee leaving the
-- org (it becomes unassigned, not invalid). created_by is a bare UUID (audit, no FK).
-- The task_status / task_type enums are declared up top (§6.1) for schema stability.
CREATE TABLE IF NOT EXISTS anvatrix.tasks (
  id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id           UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  assigned_to_user_id UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  customer_id         UUID REFERENCES anvatrix.customers(id) ON DELETE CASCADE,
  due_at              TIMESTAMPTZ,
  status              anvatrix.task_status NOT NULL DEFAULT 'pending',
  type                anvatrix.task_type,
  title               TEXT NOT NULL,
  description         TEXT,
  completed_at        TIMESTAMPTZ,
  created_by          UUID,
  created_at          TIMESTAMPTZ NOT NULL DEFAULT now()
);
-- "My tasks, by status, soonest due first" — the GET /v1/tasks?assigned_to=me&due=today path.
CREATE INDEX IF NOT EXISTS ix_tasks_tenant_assignee ON anvatrix.tasks (tenant_id, assigned_to_user_id, status, due_at);
-- "Open tasks on customer X" — the 360° profile panel (GET /v1/customers/:id).
CREATE INDEX IF NOT EXISTS ix_tasks_tenant_customer ON anvatrix.tasks (tenant_id, customer_id, status);

-- ── Task reminders (§7.5 / §7.8 · scheduled-notification sweeper · Day 17) ────
-- One scheduled push per (task, kind). The in-process sweeper (src/jobs/
-- reminderSweeper.js) claims rows that are due (status='pending' AND fire_at <=
-- now()), fans out an FCM push + an in-app notification, then flips the row to
-- 'sent'. task_id CASCADEs (deleting a task drops its pending reminders). user_id
-- is the recipient (the task's assignee at schedule time); a bare UUID with no FK
-- so a re-assignment / user delete can't cascade-kill an audit row — mirrors
-- tasks.created_by. BIGSERIAL + append-heavy + swept: same shape as notifications.
-- due_at_snapshot = the task.due_at this row was derived from, so the sweeper can
-- detect a stale reminder (due_at moved) and cancel it instead of mis-firing.
--   kind 'early' = a lead-time nudge fired REMINDER_LEAD_MINUTES before due
--                  (§7.8 task.due_1h); 'due' = fired at due_at (§7.8 task.due_now).
--   (Named 'early', not 'lead' — "lead" is overloaded in this CRM, see §6.1.)
DO $$ BEGIN CREATE TYPE anvatrix.reminder_kind   AS ENUM ('early','due');                          EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN CREATE TYPE anvatrix.reminder_status AS ENUM ('pending','sent','cancelled','skipped'); EXCEPTION WHEN duplicate_object THEN NULL; END $$;

CREATE TABLE IF NOT EXISTS anvatrix.task_reminders (
  id              BIGSERIAL PRIMARY KEY,
  tenant_id       UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  task_id         UUID NOT NULL REFERENCES anvatrix.tasks(id)   ON DELETE CASCADE,
  user_id         UUID NOT NULL,                                  -- recipient (assignee at schedule time); audit-style, no FK
  kind            anvatrix.reminder_kind   NOT NULL,              -- 'early' = lead-time nudge; 'due' = at-due fire
  fire_at         TIMESTAMPTZ NOT NULL,                           -- absolute UTC instant the sweeper compares to now()
  status          anvatrix.reminder_status NOT NULL DEFAULT 'pending',
  due_at_snapshot TIMESTAMPTZ NOT NULL,                           -- the task.due_at this reminder was derived from (staleness guard)
  attempts        INTEGER NOT NULL DEFAULT 0,                     -- bumped on each terminal flip (send/skip visibility)
  sent_at         TIMESTAMPTZ,                                    -- set when status flips to 'sent'/'skipped'
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);
-- Sweeper hot path: "due, unsent reminders, oldest first". Partial index keeps it
-- tiny (pending rows only); the planner range-scans fire_at against now().
CREATE INDEX IF NOT EXISTS ix_task_reminders_due
  ON anvatrix.task_reminders (fire_at) WHERE status = 'pending';
-- Cancel/reschedule path: "all reminders for task X".
CREATE INDEX IF NOT EXISTS ix_task_reminders_task
  ON anvatrix.task_reminders (task_id);
-- At most ONE live reminder per (task, kind) → makes scheduling idempotent
-- (the ON CONFLICT target). History rows (sent/cancelled/skipped) are exempt.
CREATE UNIQUE INDEX IF NOT EXISTS uq_task_reminders_live
  ON anvatrix.task_reminders (task_id, kind) WHERE status = 'pending';

-- ── Scheduled email reports (Day 177) ────────────────────────────────────────
-- A tenant admin schedules a CRM report emailed to chosen in-tenant recipients on a daily/weekly/
-- monthly cadence; reportScheduleSweeper (adminPool, mirrors reminderSweeper) sends the report as a
-- CSV attachment via mail.send() and advances next_run_at. (Also shipped as db/migrate-report-schedules.sql.)
CREATE TABLE IF NOT EXISTS anvatrix.report_schedules (
  id                 UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id          UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  report_key         TEXT NOT NULL,                 -- funnel | agent_productivity | sla_breach | source_performance
  cadence            TEXT NOT NULL,                 -- daily | weekly | monthly
  recipient_user_ids UUID[] NOT NULL DEFAULT '{}',  -- in-tenant users; emails resolved at send time
  format             TEXT NOT NULL DEFAULT 'csv',   -- csv (V1)
  is_active          BOOLEAN NOT NULL DEFAULT TRUE,
  next_run_at        TIMESTAMPTZ NOT NULL,
  last_run_at        TIMESTAMPTZ,
  last_status        TEXT,                          -- sent | error | no_recipients
  last_error         TEXT,
  attempts           INTEGER NOT NULL DEFAULT 0,
  created_by         UUID,
  created_at         TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at         TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS ix_report_schedules_due ON anvatrix.report_schedules (next_run_at) WHERE is_active;
CREATE INDEX IF NOT EXISTS ix_report_schedules_tenant ON anvatrix.report_schedules (tenant_id, created_at DESC);

-- ── Custom saved lead reports (Day 176) ──────────────────────────────────────
-- A per-tenant report definition (chosen columns + filters + optional group-by over leads/customers),
-- re-runnable + exportable. Built into safe SQL by src/services/customReportQuery.js (server-controlled
-- column catalog, parameterised values). Admin-only. (Also shipped as db/migrate-saved-reports.sql.)
CREATE TABLE IF NOT EXISTS anvatrix.saved_reports (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  name        TEXT NOT NULL,
  entity      TEXT NOT NULL DEFAULT 'leads',
  columns     TEXT[] NOT NULL DEFAULT '{}',
  filters     JSONB NOT NULL DEFAULT '[]'::jsonb,
  group_by    TEXT,
  created_by  UUID,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS ix_saved_reports_tenant ON anvatrix.saved_reports (tenant_id, created_at DESC);

-- Day 179 — public embed tokens (read-only iframe of an AGGREGATE report; funnel/source only, no PII).
CREATE TABLE IF NOT EXISTS anvatrix.embed_tokens (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  report_key      TEXT NOT NULL,
  token           TEXT NOT NULL UNIQUE,
  label           TEXT,
  is_active       BOOLEAN NOT NULL DEFAULT TRUE,
  allowed_domains TEXT[] NOT NULL DEFAULT '{}',
  expires_at      TIMESTAMPTZ,
  created_by      UUID,
  last_viewed_at  TIMESTAMPTZ,
  view_count      BIGINT NOT NULL DEFAULT 0,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS ix_embed_tokens_token ON anvatrix.embed_tokens (token);
CREATE INDEX IF NOT EXISTS ix_embed_tokens_tenant ON anvatrix.embed_tokens (tenant_id, created_at DESC);

-- Day 181 — SAML SSO per-tenant IdP config (one row per tenant). idp_x509_cert = the trust anchor.
-- (Also shipped as db/migrate-tenant-sso-config.sql.)
CREATE TABLE IF NOT EXISTS anvatrix.tenant_sso_config (
  tenant_id       UUID PRIMARY KEY REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  enabled         BOOLEAN NOT NULL DEFAULT FALSE,
  idp_entity_id   TEXT,
  idp_sso_url     TEXT,
  idp_x509_cert   TEXT,
  sp_entity_id    TEXT,
  default_role    TEXT NOT NULL DEFAULT 'user',
  jit_create      BOOLEAN NOT NULL DEFAULT TRUE,
  allowed_domains TEXT[] NOT NULL DEFAULT '{}',
  attr_email      TEXT,
  attr_name       TEXT,
  attr_role       TEXT,
  enforce_sso     BOOLEAN NOT NULL DEFAULT FALSE,
  created_by      UUID,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Day 182 — SCIM 2.0 provisioning config (one row per tenant). Mirrors migrate-tenant-scim-config.sql.
-- The IdP (Azure AD / Okta) calls /scim/v2/* with the bearer token whose SHA-256 hash is stored here.
CREATE TABLE IF NOT EXISTS anvatrix.tenant_scim_config (
  tenant_id       UUID PRIMARY KEY REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  enabled         BOOLEAN NOT NULL DEFAULT FALSE,
  token_hash      TEXT,                            -- SHA-256(bearer token). NULL = none minted yet.
  token_hint      TEXT,                            -- last 6 chars, admin UX only (not a secret)
  token_minted_at TIMESTAMPTZ,
  default_role    TEXT NOT NULL DEFAULT 'user',    -- never super_admin/admin (route re-clamps)
  default_branch_id UUID REFERENCES anvatrix.branches(id) ON DELETE SET NULL,
  last_used_at    TIMESTAMPTZ,
  created_by      UUID,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS ux_scim_token_hash
  ON anvatrix.tenant_scim_config (token_hash) WHERE token_hash IS NOT NULL;

-- Day 189 — per-tenant custom legal documents (DPA / contract addenda). One row per uploaded
-- PRIVATE PDF. r2_key binds the tenant (tenant/<tid>/tenant_document/<uuid>.<ext>). Mirrors
-- migrate-tenant-documents.sql. Tenant-scoped → in the db/rls.sql FOREACH.
CREATE TABLE IF NOT EXISTS anvatrix.tenant_documents (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  doc_type    TEXT NOT NULL CHECK (doc_type IN ('dpa_custom','contract_addendum','other')),
  title       TEXT NOT NULL,
  r2_key      TEXT NOT NULL,
  file_name   TEXT,
  mime_type   TEXT,
  size_bytes  BIGINT,
  uploaded_by UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  notes       TEXT,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS ix_tenant_documents_tenant
  ON anvatrix.tenant_documents (tenant_id, created_at DESC);

-- ============================================================================
-- API infrastructure — idempotency keys  (§7.12.1 · Sprint 2, Day 8)
-- ============================================================================
-- Stripe-pattern idempotency: a write request carrying an `Idempotency-Key` header
-- is recorded here so a retry with the SAME key replays the stored response instead
-- of executing twice (§7.12.1). tenant_id-scoped → added to the db/rls.sql loop in
-- this same Day-8 change. The middleware writes this row INSIDE the request's tenant
-- transaction (src/middleware/idempotency.js), so a failed request rolls the key back
-- and frees it for a clean retry; a success commits the cached response for replay.
CREATE TABLE IF NOT EXISTS anvatrix.idempotency_keys (
  tenant_id      UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  key            TEXT NOT NULL,
  endpoint       TEXT NOT NULL,
  request_hash   TEXT NOT NULL,                          -- SHA-256 of method+path+body
  status         TEXT NOT NULL CHECK (status IN ('pending','completed','failed')),
  response_code  INTEGER,
  response_body  JSONB,                                  -- replayed verbatim on duplicate
  locked_at      TIMESTAMPTZ,
  created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
  expires_at     TIMESTAMPTZ NOT NULL DEFAULT now() + INTERVAL '24 hours',
  PRIMARY KEY (tenant_id, key)
);
-- Backs the nightly cleanup sweep: DELETE … WHERE expires_at < now() (§7.12.1).
CREATE INDEX IF NOT EXISTS ix_idem_expiry ON anvatrix.idempotency_keys (expires_at);

-- ── Import runs (§7.10 · Sprint 5, Day 21) — one row per CSV/Excel import. The file
-- is uploaded by the client straight to R2 (presigned PUT); file_key = R2 object key.
-- status: uploading → queued → processing → done | failed | undone.
CREATE TABLE IF NOT EXISTS anvatrix.import_runs (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  created_by      UUID,                                   -- user who started it (no FK; audit-safe)
  status          TEXT NOT NULL DEFAULT 'uploading',
  file_key        TEXT NOT NULL,                          -- R2 object key
  file_name       TEXT,
  file_size       BIGINT,
  content_type    TEXT,
  encoding        TEXT,                                   -- detected/overridden (UTF-8, windows-1252)
  rows_total      INTEGER,
  rows_processed  INTEGER NOT NULL DEFAULT 0,
  rows_imported   INTEGER NOT NULL DEFAULT 0,
  rows_updated    INTEGER NOT NULL DEFAULT 0,
  rows_skipped    INTEGER NOT NULL DEFAULT 0,
  rows_flagged    INTEGER NOT NULL DEFAULT 0,
  rows_errored    INTEGER NOT NULL DEFAULT 0,
  mapping_config  JSONB,                                  -- header→field map + date formats (Day 22)
  error           TEXT,
  undo_token      UUID,                                   -- Day-24 undo
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);
-- "My recent imports, newest first" (import history / status polling).
CREATE INDEX IF NOT EXISTS ix_import_runs_tenant ON anvatrix.import_runs (tenant_id, created_at DESC);

-- Day-24 — tag each customer NEWLY INSERTED by an import with its run id, so an
-- "undo" (within 24h) can delete exactly those rows (merged/pre-existing rows are
-- left untouched). A bare UUID (no FK) like pipeline_id/stage_id — keeps the hot
-- import insert path cheap; the undo just filters on it. Idempotent: ADD … IF NOT EXISTS.
ALTER TABLE anvatrix.customers ADD COLUMN IF NOT EXISTS import_run_id UUID;
CREATE INDEX IF NOT EXISTS ix_cust_import_run ON anvatrix.customers (tenant_id, import_run_id)
  WHERE import_run_id IS NOT NULL;

-- ── Subscriptions & Billing (§7.15, Razorpay) — Sprint 7, Day 31 ────────────────
-- subscription_plans = a GLOBAL catalog (no tenant_id → RLS-FREE: every tenant reads it to
-- see the plans; the platform manages it). tenant_subscriptions = per-tenant (RLS-scoped;
-- added to the db/rls.sql loop). Razorpay ids stay NULL until the billing flow (Day 32) +
-- the Razorpay dashboard plan mapping (Vipin's account setup) populate them.
CREATE TABLE IF NOT EXISTS anvatrix.subscription_plans (
  id             UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  code           TEXT NOT NULL UNIQUE,             -- free | starter | growth | enterprise
  name           TEXT NOT NULL,
  price_monthly  NUMERIC(10,2) NOT NULL DEFAULT 0, -- INR, PER SEAT (user) / month
  price_yearly   NUMERIC(10,2) NOT NULL DEFAULT 0, -- INR, per seat / year
  currency       TEXT NOT NULL DEFAULT 'INR',
  razorpay_plan_id_monthly TEXT,                   -- mapped from the Razorpay dashboard later
  razorpay_plan_id_yearly  TEXT,
  limits         JSONB NOT NULL DEFAULT '{}'::jsonb, -- hard caps (null = unlimited): max_users, max_leads, rate_per_min, wa_msgs_per_mo
  features       JSONB NOT NULL DEFAULT '{}'::jsonb, -- boolean flags: whatsapp, calls, ai_followups, advanced_workflows, erp
  is_active      BOOLEAN NOT NULL DEFAULT TRUE,
  is_public      BOOLEAN NOT NULL DEFAULT TRUE,    -- every plan is self-serve + transparently priced (incl. Enterprise)
  sort_order     INTEGER NOT NULL DEFAULT 0,
  created_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);

DO $$ BEGIN
  CREATE TYPE anvatrix.subscription_status AS ENUM
    ('trial','active','past_due','suspended','expired','cancelled');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

CREATE TABLE IF NOT EXISTS anvatrix.tenant_subscriptions (
  id                       UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id                UUID NOT NULL REFERENCES anvatrix.tenants(id),
  plan_id                  UUID NOT NULL REFERENCES anvatrix.subscription_plans(id),
  status                   anvatrix.subscription_status NOT NULL DEFAULT 'trial',
  billing_cycle            TEXT NOT NULL DEFAULT 'monthly', -- monthly | yearly
  seats                    INTEGER NOT NULL DEFAULT 1,      -- purchased user seats (per-seat pricing)
  razorpay_customer_id     TEXT,
  razorpay_subscription_id TEXT,
  razorpay_plan_id         TEXT,
  trial_ends_at            TIMESTAMPTZ,
  current_period_end       TIMESTAMPTZ,
  cancel_at_period_end     BOOLEAN NOT NULL DEFAULT FALSE,
  created_at               TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at               TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id)       -- exactly ONE current subscription per tenant (UPDATE in place on plan change)
);
CREATE INDEX IF NOT EXISTS ix_tenant_subs_status  ON anvatrix.tenant_subscriptions (status);
CREATE INDEX IF NOT EXISTS ix_tenant_subs_rzp_sub ON anvatrix.tenant_subscriptions (razorpay_subscription_id)
  WHERE razorpay_subscription_id IS NOT NULL;

-- Seed the 4 catalog plans (§ blueprint pricing). Idempotent: ON CONFLICT keeps them current
-- on every migrate, so editing a limit here + re-running migrate updates the live catalog.
INSERT INTO anvatrix.subscription_plans AS current_plan
  (code, name, price_monthly, price_yearly, limits, features, is_public, sort_order) VALUES
  ('free', 'Free', 0, 0,
     '{"max_users":3,"max_leads":500,"rate_per_min":60}'::jsonb,
     '{"whatsapp":false,"calls":false,"ai_followups":false,"advanced_workflows":false,"erp":false}'::jsonb, TRUE, 1),
  ('starter', 'Starter', 799, 7990,
     '{"max_users":10,"max_leads":2000,"rate_per_min":300,"wa_msgs_per_mo":500}'::jsonb,
     '{"whatsapp":true,"calls":false,"ai_followups":false,"advanced_workflows":true,"erp":false}'::jsonb, TRUE, 2),
  ('growth', 'Growth', 999, 9990,
     '{"max_users":50,"max_leads":20000,"rate_per_min":1000,"wa_msgs_per_mo":8000}'::jsonb,
     '{"whatsapp":true,"calls":true,"ai_followups":true,"advanced_workflows":true,"erp":false}'::jsonb, TRUE, 3),
  ('enterprise', 'Enterprise', 1499, 14990,
     '{"max_users":null,"max_leads":null,"rate_per_min":5000}'::jsonb,
     '{"whatsapp":true,"calls":true,"ai_followups":true,"advanced_workflows":true,"erp":true}'::jsonb, TRUE, 4)
ON CONFLICT (code) DO UPDATE SET
  name = EXCLUDED.name, price_monthly = EXCLUDED.price_monthly, price_yearly = EXCLUDED.price_yearly,
  limits = EXCLUDED.limits, features = EXCLUDED.features, is_public = EXCLUDED.is_public,
  sort_order = EXCLUDED.sort_order
WHERE (current_plan.name, current_plan.price_monthly, current_plan.price_yearly,
       current_plan.limits, current_plan.features, current_plan.is_public, current_plan.sort_order)
  IS DISTINCT FROM
      (EXCLUDED.name, EXCLUDED.price_monthly, EXCLUDED.price_yearly,
       EXCLUDED.limits, EXCLUDED.features, EXCLUDED.is_public, EXCLUDED.sort_order);

-- ── Self-serve signup: industry templates (Sprint 8, Day 36) ────────────────────
-- Platform-level catalog (RLS-FREE, like subscription_plans). One row per industry;
-- config JSONB holds pipelines / custom_fields / workflows / sample_data / compliance.
-- Seeded with the 4 V1 templates (Day 37-38 + 41 Jewellery) via the owner-hand seed.
CREATE TABLE IF NOT EXISTS anvatrix.industry_templates (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  key         TEXT NOT NULL UNIQUE,          -- 'real_estate' | 'edutech' | 'loan_dsa' | 'jewellery'
  name        TEXT NOT NULL,
  version     INTEGER NOT NULL DEFAULT 1,
  config      JSONB NOT NULL DEFAULT '{}'::jsonb,
  is_active   BOOLEAN NOT NULL DEFAULT TRUE,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ── Self-serve signup: email OTP verification (Sprint 8, Day 36) ────────────────
-- PRE-AUTH (no tenant yet) → NO tenant_id, platform-level RLS-FREE. The 6-digit code
-- is hashed (sha256, same as email_verification_tokens) and EMAILED via the existing
-- SMTP (NO SMS / MSG91). Verifying it proves the email is owned (= email verified).
CREATE TABLE IF NOT EXISTS anvatrix.otp_verifications (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  email       TEXT NOT NULL,
  code_hash   TEXT NOT NULL,
  attempts    SMALLINT NOT NULL DEFAULT 0,
  expires_at  TIMESTAMPTZ NOT NULL,
  used_at     TIMESTAMPTZ,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS ix_otp_email ON anvatrix.otp_verifications (email, created_at DESC);

-- ── Self-serve onboarding tour progress (Sprint 8, Day 40 · §7.22.6) ────────────
-- Per-tenant (RLS-scoped) record of the 4-step welcome tour. EXACTLY ONE row per tenant
-- (the tour is a tenant-level super_admin flow), lazily upserted on first GET/PATCH —
-- provisionTenant deliberately does NOT seed it, so the signup transaction stays
-- decoupled from this table (a missing migration can never break a new signup).
-- `tour_completed` records ONLY the Day-40 welcome-wizard completion (per TENANT).
-- Day-43's inbox coach-mark tour deliberately does NOT reuse this flag — the wizard
-- sets it TRUE before the inbox is ever seen, so reusing it would suppress that tour
-- forever. The coach-mark tour gates on a per-USER client-side SharedPreferences key
-- instead (zero DDL). See app/lib/core/inbox_tour.dart.
CREATE TABLE IF NOT EXISTS anvatrix.tenant_onboarding_progress (
  id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id         UUID NOT NULL UNIQUE REFERENCES anvatrix.tenants(id),
  welcome_seen      BOOLEAN NOT NULL DEFAULT FALSE,
  invite_team       BOOLEAN NOT NULL DEFAULT FALSE,
  import_leads      BOOLEAN NOT NULL DEFAULT FALSE,
  wa_template       BOOLEAN NOT NULL DEFAULT FALSE,
  tour_completed    BOOLEAN NOT NULL DEFAULT FALSE,
  tour_completed_at TIMESTAMPTZ,
  created_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at        TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- ── Trial-expiry sweep index (Sprint 8, Day 40) ─────────────────────────────────
-- The dunning sweeper's trial branch scans `status='trial' AND trial_ends_at < now()`
-- cross-tenant every tick; this partial index keeps it an index range-scan (most rows
-- are 'trial' early on, so a plain status index wouldn't help).
CREATE INDEX IF NOT EXISTS ix_tenant_subs_trial_expiry
  ON anvatrix.tenant_subscriptions (trial_ends_at)
  WHERE status = 'trial' AND trial_ends_at IS NOT NULL;

-- ── Day 42: trial-EXPIRING reminder dedup (T-2 / T-1 / T-0, fire-once per milestone) ──
-- Mirrors dunning_stage: NULL → 't-2' → 't-1' → 't-0', advanced atomically by the
-- trial-expiring sweep branch so each milestone emails exactly once. Additive ALTER.
ALTER TABLE anvatrix.tenant_subscriptions ADD COLUMN IF NOT EXISTS trial_reminder_stage TEXT;

-- ── Attendance records (§7.14 · Sprint 11, Day 51) — GPS punch-in/out, ONE row per
-- (tenant, user, day). status + late_fine_amount are produced ONLY by
-- services/shiftFines.js classifyLate() (5 values: present/late/late_fined/half_day/absent);
-- leave/holiday/weekly_off are reserved for the Day 56-57 leave/holiday batch jobs. The
-- deprecated shifts.late_fine_per_min is DEAD — NEVER read it; the ladder is late_fine_slabs.
-- attendance_date is ALWAYS server-derived as (now() AT TIME ZONE branch.timezone)::date
-- (NEVER client-sent). Day-52 write path = per-(tenant,user) advisory lock + INSERT ... ON
-- CONFLICT (tenant_id,user_id,attendance_date) DO NOTHING (NEVER DO UPDATE). Run via
-- `npm run migrate:rls` (owner pool) — the BIGSERIAL sequence grant relies on rls.sql's
-- ALTER DEFAULT PRIVILEGES by neondb_owner. attendance_records MUST be in the rls.sql loop.
CREATE TABLE IF NOT EXISTS anvatrix.attendance_records (
  id              BIGSERIAL PRIMARY KEY,
  tenant_id       UUID NOT NULL REFERENCES anvatrix.tenants(id),
  user_id         UUID NOT NULL REFERENCES anvatrix.users(id),
  branch_id       UUID NOT NULL REFERENCES anvatrix.branches(id),
  shift_id        UUID REFERENCES anvatrix.shifts(id) ON DELETE SET NULL,
  attendance_date DATE NOT NULL,
  -- punch IN
  punch_in_at               TIMESTAMPTZ,
  punch_in_lat              NUMERIC(10,7),
  punch_in_lng              NUMERIC(10,7),
  punch_in_distance_m       INTEGER,    -- RAW haversine metres (audit), NOT accuracy-adjusted
  punch_in_within_geofence  BOOLEAN,
  punch_in_gps_accuracy_m   SMALLINT,   -- RAW client accuracy (capped at compute time, max 150)
  punch_in_is_mock          BOOLEAN NOT NULL DEFAULT FALSE,  -- mock GPS → HARD reject (Day-52)
  punch_in_device_id        TEXT,
  punch_in_ip               INET,
  -- punch OUT (symmetric)
  punch_out_at              TIMESTAMPTZ,
  punch_out_lat             NUMERIC(10,7),
  punch_out_lng             NUMERIC(10,7),
  punch_out_distance_m      INTEGER,
  punch_out_within_geofence BOOLEAN,
  punch_out_gps_accuracy_m  SMALLINT,
  punch_out_is_mock         BOOLEAN NOT NULL DEFAULT FALSE,
  punch_out_device_id       TEXT,
  punch_out_ip              INET,
  -- spoof / anti-cheat (impossible-speed = SOFT flag: recorded, never blocks)
  is_flagged_impossible_speed BOOLEAN NOT NULL DEFAULT FALSE,
  speed_kmh_at_punch          NUMERIC(7,2),
  -- denormalized outcome (Day-52: lateMin@punch-in → classifyLate; worked/overtime@punch-out)
  worked_minutes   INTEGER NOT NULL DEFAULT 0,
  late_minutes     INTEGER NOT NULL DEFAULT 0,
  late_fine_amount NUMERIC(10,2) NOT NULL DEFAULT 0,  -- = parseFloat(classifyLate().fine)
  overtime_minutes INTEGER NOT NULL DEFAULT 0,
  status TEXT NOT NULL DEFAULT 'present'
    CHECK (status IN ('present','late','late_fined','half_day','absent','leave','holiday','weekly_off','missing_punch_out')),
  -- Attendance V2 (Slice A) — honest auto-close: forgot punch-out → status='missing_punch_out'
  -- with punch_out_at NULL (never fabricated). Mirrors migrate-attendance-autoclose.sql so a
  -- fresh-DB rebuild matches a migrated DB exactly.
  is_auto_closed    BOOLEAN NOT NULL DEFAULT FALSE,
  is_auto_generated BOOLEAN NOT NULL DEFAULT FALSE,  -- Slice D no-show generator rows
  auto_close_reason TEXT,
  -- audit (the 2-tier correction workflow + attendance_corrections table land on Day 56)
  is_corrected BOOLEAN NOT NULL DEFAULT FALSE,
  corrected_by UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, user_id, attendance_date)
);
CREATE INDEX IF NOT EXISTS ix_att_tenant_user_date
  ON anvatrix.attendance_records (tenant_id, user_id, attendance_date);
CREATE INDEX IF NOT EXISTS ix_att_tenant_branch_date
  ON anvatrix.attendance_records (tenant_id, branch_id, attendance_date);

-- Punch reminder dedup (Sprint 11, Day 55) — a fire-once guard for the in-process attendance
-- reminder sweeper. The punch-IN reminder target population has NO attendance_records row yet,
-- so the "already reminded today" state can't live there — it lives here. One row per
-- (tenant,user,branch-local date,kind); the sweeper claims a reminder via INSERT ... ON CONFLICT
-- DO NOTHING RETURNING, so only the FIRST tick in the window actually pushes (no 15× spam).
CREATE TABLE IF NOT EXISTS anvatrix.attendance_reminders (
  id            BIGSERIAL PRIMARY KEY,
  tenant_id     UUID NOT NULL REFERENCES anvatrix.tenants(id),
  user_id       UUID NOT NULL REFERENCES anvatrix.users(id),
  reminder_date DATE NOT NULL,                 -- the branch-local date the reminder is FOR
  kind          TEXT NOT NULL CHECK (kind IN ('punch_in','punch_out')),
  sent_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, user_id, reminder_date, kind)
);
CREATE INDEX IF NOT EXISTS ix_att_reminders_tenant_date
  ON anvatrix.attendance_reminders (tenant_id, reminder_date);

-- Day 56: stamp WHEN a correction is APPLIED. is_corrected/corrected_by already exist on
-- attendance_records; corrected_at was missing. Idempotent ALTER (the table predates this).
ALTER TABLE anvatrix.attendance_records ADD COLUMN IF NOT EXISTS corrected_at TIMESTAMPTZ;

-- Attendance corrections (Sprint 12, Day 56) — the 2-tier (branch admin → company admin)
-- request/approval workflow to fix a WRONG punch time on an EXISTING attendance_records row.
-- (V1 does NOT handle a fully-absent / no-row day — an admin fixes those manually.) `final_status`
-- is the SINGLE source of truth for the workflow state; the per-tier *_admin_* columns are AUDIT
-- (who/when/note) only. branch_id is a SNAPSHOT at request time so the branch-admin queue stays
-- stable if the employee's branch later changes. Endpoints + the apply logic (classifyLate
-- recompute) land Day 57; this is schema only.
CREATE TABLE IF NOT EXISTS anvatrix.attendance_corrections (
  id                       UUID   PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id                UUID   NOT NULL REFERENCES anvatrix.tenants(id),
  attendance_record_id     BIGINT NOT NULL REFERENCES anvatrix.attendance_records(id) ON DELETE CASCADE,
  branch_id                UUID   NOT NULL REFERENCES anvatrix.branches(id),  -- snapshot @ request time
  requested_by_user_id     UUID   NOT NULL REFERENCES anvatrix.users(id),
  -- proposed corrected times — fix only-in, only-out, or both (≥1 must be set; see CHECK below)
  requested_punch_in_at    TIMESTAMPTZ,
  requested_punch_out_at   TIMESTAMPTZ,
  reason                   TEXT NOT NULL,
  -- THE workflow state (single source of truth):
  --   pending → branch_approved → applied  (+ terminals *_rejected)
  --   ('company_approved' removed Day 58 — company-approve writes 'applied' directly,
  --    one atomic CAS; see migrate-corrections-drop-company-approved.sql.)
  final_status TEXT NOT NULL DEFAULT 'pending'
    CHECK (final_status IN ('pending','branch_approved','branch_rejected',
                            'company_rejected','applied')),
  -- tier 1 — branch admin decision (audit; never the state)
  branch_admin_user_id     UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  branch_admin_decided_at  TIMESTAMPTZ,
  branch_admin_note        TEXT,
  -- tier 2 — company admin decision (audit)
  company_admin_user_id    UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  company_admin_decided_at TIMESTAMPTZ,
  company_admin_note       TEXT,
  applied_at               TIMESTAMPTZ,
  created_at               TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at               TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT att_corr_reason_len   CHECK (char_length(btrim(reason)) BETWEEN 3 AND 1000),
  CONSTRAINT att_corr_at_least_one CHECK (requested_punch_in_at IS NOT NULL OR requested_punch_out_at IS NOT NULL)
);
-- At most ONE OPEN correction per attendance record (DB-level anti-TOCTOU; terminals excluded).
CREATE UNIQUE INDEX IF NOT EXISTS ux_att_corrections_open
  ON anvatrix.attendance_corrections (tenant_id, attendance_record_id)
  WHERE final_status IN ('pending','branch_approved');
-- Branch-admin queue (branch + status) and the employee's own correction history.
CREATE INDEX IF NOT EXISTS ix_att_corrections_tenant_branch_status
  ON anvatrix.attendance_corrections (tenant_id, branch_id, final_status);
CREATE INDEX IF NOT EXISTS ix_att_corrections_tenant_user
  ON anvatrix.attendance_corrections (tenant_id, requested_by_user_id, created_at);

-- ============================================================================
-- Day 203 (Sprint 41) — query-perf audit artifacts (docs/DAY203-PLAN.md).
-- Dual-written with db/migrate-pg-stat-statements.sql + db/migrate-d203-indexes.sql
-- so a FRESH install matches an owner-migrated live DB. See the migration files
-- for the full rationale per index (FK-probe indexes deliberately lead with the
-- FK column, NOT tenant_id — FK enforcement probes carry no tenant qual).
-- ============================================================================
CREATE EXTENSION IF NOT EXISTS pg_stat_statements;

CREATE INDEX IF NOT EXISTS ix_cust_phone_trgm
  ON anvatrix.customers USING GIN (tenant_id, phone_e164 gin_trgm_ops);
CREATE INDEX IF NOT EXISTS ix_cust_email_norm_trgm
  ON anvatrix.customers USING GIN (tenant_id, email_normalized gin_trgm_ops);
CREATE INDEX IF NOT EXISTS ix_csrc_customer_fk
  ON anvatrix.customer_sources (customer_id);
CREATE INDEX IF NOT EXISTS ix_tasks_customer_fk
  ON anvatrix.tasks (customer_id);
CREATE INDEX IF NOT EXISTS ix_call_logs_customer_fk
  ON anvatrix.call_logs (customer_id);
CREATE INDEX IF NOT EXISTS ix_call_recordings_customer_fk
  ON anvatrix.call_recordings (customer_id);
-- (ix_wabr_customer_fk / ix_dpdp_requests_customer_fk / ix_wa_broadcast_recipients_claim
--  live ONLY in migrate-d203-indexes.sql — their tables are migration-created
--  (migrate-wa-broadcasts.sql / migrate-dpdp-requests.sql), which schema.sql precedes
--  on a fresh install. migrate-all.js runs the D203 file after both, so both install
--  paths converge.)
