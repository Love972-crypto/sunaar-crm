-- ============================================================================
-- Anvatrix AI CRM — Row-Level Security (apply DELIBERATELY, never in default migrate)
-- ============================================================================
-- Run with:  npm run migrate:rls
--
-- PREREQUISITES (do these ONCE per database, manually, before applying RLS):
--   CREATE ROLE anvatrix_app          LOGIN PASSWORD '...' NOINHERIT;
--   CREATE ROLE anvatrix_platform_app LOGIN PASSWORD '...' NOINHERIT;
-- and point the app's connection at anvatrix_app so the policies actually engage.
--
-- NOTE on the platform role: it is deliberately NOT created with BYPASSRLS. On Neon
-- the owner (neondb_owner) is NOT a superuser, and only a superuser can set BYPASSRLS.
-- Instead the loop below grants anvatrix_platform_app a permissive `USING(true)` policy
-- on every tenant table — cross-tenant visibility via policy, the Neon-compatible
-- equivalent of BYPASSRLS. (neondb_owner itself has rolbypassrls=true, so the on-demand
-- owner pool used by migrate/seed still bypasses RLS for DDL/bootstrap.)
--
-- HOW RLS ENGAGES: policies below are scoped `TO anvatrix_app`. While the app
-- connects as the database owner (Day-1), these policies don't apply and the app
-- keeps working. RLS only takes effect once the app connects AS anvatrix_app —
-- at which point every tenant query MUST run inside tenantContext (which issues
-- `SET LOCAL app.tenant_id`) or current_tenant_id() RAISEs (loud-fail, §6.4).
--
-- Every tenant-scoped table (one with a tenant_id column) MUST be listed in the
-- loop below — a tenant_id table left out is a SILENT cross-tenant isolation gap.
-- As new tenant-scoped tables are added, append them here.
-- ============================================================================

SET search_path = anvatrix, public;

-- Fail early with a clear message if the app role hasn't been created yet.
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anvatrix_app') THEN
    RAISE EXCEPTION 'Role "anvatrix_app" does not exist. Create it first (see header of db/rls.sql) before applying RLS.';
  END IF;
END $$;

-- Loud-fail tenant resolver — RAISE if context not set, never silently filter to
-- zero rows (a silent-empty-result is the worst possible debugging UX). §6.4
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

-- Apply RLS to every tenant-scoped table (idempotent: safe to re-run). Each
-- table gets up to two role-scoped policies:
--   tenant_iso_<t>   TO anvatrix_app          → filters every row to the request tenant.
--   platform_all_<t> TO anvatrix_platform_app → USING(true): full cross-tenant access
--     for the platform/admin identity (created only if that role exists). This is the
--     Neon-safe stand-in for BYPASSRLS, which a non-superuser owner cannot grant.
DO $$
DECLARE
  t TEXT;
  has_platform BOOLEAN;
BEGIN
  has_platform := EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anvatrix_platform_app');
  FOREACH t IN ARRAY ARRAY[
    'branches','departments','designations','shifts','users',
    'refresh_tokens','email_verification_tokens','password_reset_tokens',
    'device_tokens','notifications','notification_preferences','file_access_log',
    -- CRM core (Sprint 2, Day 6)
    'customers','customer_sources','call_logs','call_recordings','pipelines','pipeline_stages','customer_stage_transitions',
    -- Quick agent notes attached to a call (§7.7 · Day 94) — per-tenant; omitting it = a SILENT cross-tenant leak.
    'call_notes',
    -- Custom field definitions (§7.23 Approach B) — per-tenant, admin-editable.
    'custom_field_definitions',
    -- Tasks (Sprint 2, Day 9) + task reminders (Day 17)
    'tasks','task_reminders',
    -- API infrastructure (Sprint 2, Day 8)
    'idempotency_keys',
    -- Imports (Sprint 5, Day 21)
    'import_runs',
    -- Subscriptions & Billing (Sprint 7, Day 31) — tenant_subscriptions is per-tenant.
    -- (subscription_plans is a GLOBAL catalog → stays RLS-FREE, like tenants/platform_users.)
    'tenant_subscriptions',
    -- GST invoices (Sprint 7, Day 34) — both per-tenant. invoice_line_items carries a
    -- denormalised tenant_id so the standard tenant_iso policy applies. (gst_settings +
    -- invoice_counters stay RLS-FREE: system/admin-managed, like subscription_plans.)
    'billing_invoices','invoice_line_items',
    -- Self-serve onboarding tour progress (Sprint 8, Day 40) — per-tenant.
    'tenant_onboarding_progress',
    -- GPS attendance (Sprint 11, Day 51) — per-tenant punch-in/out records.
    'attendance_records',
    -- Punch reminder dedup (Sprint 11, Day 55) — per-tenant fire-once reminder state.
    'attendance_reminders',
    -- Attendance corrections (Sprint 12, Day 56) — per-tenant 2-tier correction workflow.
    'attendance_corrections',
    -- Break tracking (HRMS) — per-tenant break/punch-out-recovery audit child of attendance_records.
    -- Omitting it = a SILENT cross-tenant leak of one tenant's break audit (GPS + timestamps). Created
    -- by migrate-attendance-breaks.sql in migrate-all.js's beforeRls (a name here for a non-existent
    -- table aborts `npm run migrate:rls`, so the table MUST be created before this step).
    'attendance_breaks',
    -- Leave management (Sprint 13, Day 61) — ALL tenant-scoped; omitting any = a SILENT cross-tenant leak.
    'holidays','leave_types','leave_balances','leave_requests','leave_accrual_runs',
    -- Effective-dated employee leave eligibility. Omitting it leaks individual benefit policy.
    'employee_leave_assignments','leave_assignment_monthly_credits',
    -- Communication layer (§7.6 · Phase 2, Day 71) — both per-tenant. customer_communications
    -- is PARTITIONED; a policy on the parent applies to every partition automatically.
    'tenant_comms_config','customer_communications',
    -- BSP failover audit (§7.6 · Day 72) — per-tenant flip log.
    'bsp_failover_log',
    -- WhatsApp templates (§7.6 · Day 73) — per-tenant submitted templates + Meta status.
    'whatsapp_templates',
    -- WhatsApp per-conversation cost ledger (§7.6 · Day 77) — per-tenant; omitting it = a SILENT leak.
    'communication_costs',
    -- Consent capture (§10.3 DPDP · Day 78) — per-tenant consent change audit + phone-keyed
    -- WhatsApp suppression (STOP). BOTH are tenant-scoped; omitting either = a SILENT cross-tenant leak.
    'consent_audit_log','whatsapp_phone_suppressions',
    -- WhatsApp bulk-send queue (V1) — selected contacts, approved templates, per-recipient status.
    'wa_broadcast_jobs','wa_broadcast_recipients',
    -- Call-sync heartbeats (Sprint 19, Day 93) — per-tenant agent/device sync presence.
    -- Tenant-scoped; omitting it = a SILENT cross-tenant leak of one tenant's agent sync health.
    'call_sync_heartbeats',
    -- Shared Meta App channel connections (Phase 3 · Day 111) — per-tenant social account links
    -- (FB Page / IG / WA) with ENCRYPTED page tokens. Tenant-scoped; omitting it = a SILENT
    -- cross-tenant leak of one tenant's page access tokens. Written by adminPool on the (pre-auth)
    -- shared webhook AND by the tenant's authenticated Connect page (req.db) — both need a policy.
    'channel_connections',
    -- Facebook OAuth callback -> CRM complete handoff. Short-lived encrypted Page choices;
    -- tenant-scoped so app-pool reads remain isolated if this ever gets a tenant endpoint.
    'facebook_oauth_sessions',
    -- Shared Meta App inbound queue (Day 111 · leadgen sweeper) — per-tenant durable jobs holding a
    -- leadgen_id awaiting Graph-fetch+create. Written by adminPool (webhook enqueue + sweeper);
    -- RLS-listed so adminPool gets platform_all_ AND any future req.db read is tenant-isolated.
    'ai_inbound_jobs',
    -- Facebook/Instagram social inbox: public webhook queue + tenant-visible identities,
    -- conversations/messages + the at-most-once provider-send ledger. All require both
    -- tenant isolation and platform-worker access.
    'social_inbound_events','social_identities','social_threads','social_messages',
    'social_outbound_operations',
    -- Website form embed (Day 113) — per-tenant lead-capture forms (opaque public_key). Resolved by
    -- adminPool on the public submit + admin CRUD (explicit tenant_id filter). RLS-listed so the
    -- platform role gets platform_all_ and any future req.db read is tenant-isolated.
    'lead_forms',
    -- Google Sheets lead sync (Day 116) — per-tenant sheet↔CRM bindings + per-row identity map +
    -- the OAuth callback handoff. sheet_sync_bindings holds the column mapping; the ENCRYPTED Google
    -- refresh token lives on channel_connections (already listed). Written by adminPool on the polling
    -- sweeper + the authenticated Connect page. Omitting any of these = a SILENT cross-tenant leak of
    -- one tenant's sheet bindings / customer mappings.
    'sheet_sync_bindings','sheet_sync_rows','google_oauth_sessions',
    -- Generic inbound lead webhook (Day 118) — per-tenant endpoints holding ENCRYPTED HMAC signing
    -- secrets. Written by adminPool on the public submit + the authenticated admin CRUD. Omitting it
    -- = a SILENT cross-tenant leak of one tenant's signing secrets.
    'lead_webhooks',
    -- Workflow automation domain-event ledger (Day 121 · §7.11) — tenant-scoped, carries
    -- tenant_id + the full event payload. Written IN-TXN by routes on req.db (needs tenant_iso_)
    -- AND drained CROSS-TENANT by the dispatcher on adminPool (needs platform_all_). Omitting it
    -- = a SILENT cross-tenant leak of one tenant's domain events.
    'domain_events',
    -- Durable projection of the ledger above (D-344 · Q-AUDIT) — tenant-scoped, carries tenant_id
    -- and the full payload. Read on req.db by the audit screen (needs tenant_iso_) and written
    -- alongside each emit. PARTITIONED; a policy on the parent applies to every partition
    -- automatically, as for customer_communications above. Omitting it = a SILENT cross-tenant
    -- leak of one tenant's entire audit trail.
    'tenant_audit_log',
    -- Workflow automation RULE STORE (Day 123 · §6.2/§7.11) — tenant-scoped rules read CROSS-TENANT
    -- by the dispatcher on adminPool (needs platform_all_) AND written by the tenant CRUD route on
    -- req.db (needs tenant_iso_). Omitting it = a SILENT cross-tenant leak of automation rules.
    'automations',
    -- Action-execution idempotency fence + outcome trace (Day 124 · §7.11) — tenant-scoped,
    -- written by the dispatcher on adminPool (platform_all_) AND inside withTenant DB-action
    -- txns (tenant_iso_). Omitting it = a SILENT cross-tenant leak of automation outcomes.
    'automation_action_log',
    -- Outbound tenant webhooks (Day 131/132 · Sprint 27) — BOTH tenant-scoped. tenant_webhooks holds
    -- ENCRYPTED per-tenant signing secrets; webhook_deliveries holds per-tenant delivery history +
    -- response bodies. Read by the admin route on req.db (tenant_iso_) AND written by the webhook
    -- dispatcher on adminPool (platform_all_). Omitting either = a SILENT cross-tenant leak of one
    -- tenant's signing secrets / delivery payloads.
    'tenant_webhooks','webhook_deliveries',
    -- Automation RUN history (Day 129 · §7.11 ops dashboard) — tenant-scoped per-event execution
    -- rollup. WRITTEN by the dispatcher on adminPool (needs platform_all_) AND READ by the admin ops
    -- dashboard on req.db (needs tenant_iso_). Omitting it = a SILENT cross-tenant leak of run history.
    'automation_runs',
    -- Scheduled email reports (Day 177) — per-tenant report-email schedules. READ/WRITTEN by the admin
    -- CRUD route on req.db (needs tenant_iso_) AND drained CROSS-TENANT by the reportScheduleSweeper on
    -- adminPool (needs platform_all_). Omitting it = a SILENT cross-tenant leak of one tenant's schedules.
    'report_schedules',
    -- Custom saved lead reports (Day 176) — per-tenant report definitions. READ/WRITTEN by the admin
    -- CRUD/run route on req.db (tenant_iso_). Omitting it = a SILENT cross-tenant leak of one tenant's
    -- saved report definitions.
    'saved_reports',
    -- Day 179 — public embed tokens. READ/WRITTEN by the admin CRUD on req.db (tenant_iso_) AND looked up
    -- CROSS-TENANT by the un-authed public GET on adminPool (platform_all_). Omitting it = a SILENT
    -- cross-tenant leak of one tenant's embed tokens (each grants public read of that tenant's aggregates).
    'embed_tokens',
    -- Day 181 — SAML SSO per-tenant IdP config. READ/WRITTEN by the admin config route on req.db
    -- (tenant_iso_) AND read CROSS-TENANT by the public SSO endpoints on adminPool (platform_all_ — the
    -- ACS is hit by the IdP with no session). Omitting it = a SILENT cross-tenant leak of IdP config/certs.
    'tenant_sso_config',
    -- Day 182 — SCIM 2.0 provisioning config. READ/WRITTEN by the admin config route on req.db
    -- (tenant_iso_) AND read CROSS-TENANT by the public /scim/v2 endpoints on adminPool (platform_all_ —
    -- the IdP calls with a bearer token, no session). Omitting it = a SILENT cross-tenant leak of the
    -- SCIM bearer-token hashes (each grants full user provisioning into that tenant).
    'tenant_scim_config',
    -- Day 189 — per-tenant custom legal documents (DPA / contract addenda). Tenant-scoped: each row
    -- points at a PRIVATE R2 object holding a tenant's signed DPA / contract addendum. READ/WRITTEN by
    -- the admin tenantDocuments route on req.db (needs tenant_iso_). Omitting it = a SILENT cross-tenant
    -- leak of one tenant's legal-document pointers (r2_key → a presignable download of the contract).
    -- Created by migrate-tenant-documents.sql (beforeRls); a name here for a non-existent table aborts
    -- `npm run migrate:rls`, so the table MUST be created before this step.
    'tenant_documents',
    -- DPDP Data Subject Request register (Day 141 · Sprint 29) — tenant-scoped DSR intake. READ/WRITTEN
    -- by the admin DSR route on req.db (tenant_iso_) AND drained CROSS-TENANT by the Day-147 erasure
    -- sweeper on adminPool (platform_all_). Omitting it = a SILENT cross-tenant leak of one tenant's
    -- data-subject requests (which carry principal name/email/phone PII).
    'dpdp_requests',
    -- Tenant data export job queue (Day 146 · Sprint 30) — tenant-scoped. WRITTEN by the admin export
    -- route on req.db (tenant_iso_) AND drained CROSS-TENANT by the export sweeper on adminPool
    -- (platform_all_). Holds a presigned download URL to the tenant's FULL data archive — omitting it
    -- = a SILENT cross-tenant leak of one tenant's export link.
    'tenant_data_exports',
    -- Payroll: wage component master (Day 151 · Sprint 31) — per-tenant pay-line definitions with the
    -- statutory wage-base flags. Read/written by the admin master CRUD on req.db (tenant_iso_).
    -- Omitting it = a SILENT cross-tenant leak of one tenant's compensation configuration.
    'wage_components',
    -- Salary structures (Day 152 · Sprint 31) — per-EMPLOYEE versioned CTC breakup + its line items.
    -- BOTH tenant-scoped, read/written by the admin salary route on req.db (tenant_iso_). Omitting
    -- either = a SILENT cross-tenant leak of individual compensation (highly sensitive PII).
    'salary_structures','salary_structure_components',
    -- HRMS Phase 1 (Day 1) — employee document KYC. document_types is the per-tenant catalog
    -- (seeded from documentTypeDefaults.js); employee_documents holds the per-employee uploaded-file
    -- rows (private R2 keys + uploaded_by). BOTH tenant-scoped, read/written by the userDocuments
    -- route on req.db (tenant_iso_). Omitting either = a SILENT cross-tenant leak of sensitive
    -- KYC/identity PII (Aadhaar/PAN/bank docs). Created by migrate-employee-documents.sql, which
    -- runs in migrate-all.js's beforeRls (a name in this FOREACH for a non-existent table aborts
    -- `npm run migrate:rls`).
    'document_types','employee_documents',
    -- HRMS Phase 3 (Payroll · Sprint 31-32 · Day 1) — ALL FOUR are tenant-scoped and carry SENSITIVE
    -- COMPENSATION PII (group templates, per-employee net-pay lines, payslip PDF pointers). OMITTING
    -- ANY ONE = a SILENT CROSS-TENANT LEAK of one tenant's payroll. Read/written by the admin payroll
    -- routes on req.db (tenant_iso_). Created by migrate-payroll-{groups,runs,payslips}.sql, which run
    -- in migrate-all.js's beforeRls (a name here for a non-existent table aborts `npm run migrate:rls`,
    -- so the FOUR tables MUST be created before this RLS step). payroll_group_id columns on
    -- branches/users are additive ALTERs on already-RLS tables and need no entry here.
    'payroll_groups','payroll_runs','payroll_run_lines','payslips',
    -- Payroll V2: canonical employee rate history + audited draft-run adjustments.
    -- All carry sensitive per-employee compensation and must never be visible
    -- without the request tenant context.
    'employee_compensation_versions','payroll_run_adjustments','payroll_run_adjustment_events',
    -- HRMS Phase 4 (Day 1) — per-employee attendance permissions. Tenant-scoped: one optional
    -- override row per employee (mobile/geofencing/auto-punch-out flags). Read by the punch flow on
    -- req.db AND read/written by the admin permissions matrix route on req.db (both tenant_iso_).
    -- Omitting it = a SILENT cross-tenant leak of who may punch from where. Created by
    -- migrate-attendance-permissions.sql, which runs in migrate-all.js's beforeRls (a name here for a
    -- non-existent table aborts `npm run migrate:rls`, so the table MUST be created before this step).
    'employee_attendance_settings',
    -- HRMS Attendance Register shift history. Tenant-scoped effective-dated employee shift
    -- assignments; omitting it would leak who worked which shift in another tenant.
    'user_shift_assignments',
    -- HRMS Phase 4 (Day 7 · ⚠ MONEY) — employee loans/advances + recovery. ALL THREE are tenant-scoped
    -- and carry SENSITIVE COMPENSATION PII (one tenant's outstanding employee debts + the recovery
    -- ledger). OMITTING ANY ONE = a SILENT CROSS-TENANT LEAK. Read/written by the admin loan routes on
    -- req.db (tenant_iso_) AND the recovery ledger is debited inside the run `pay` txn on req.db.
    -- Created by migrate-employee-loans.sql, which runs in migrate-all.js's beforeRls (a name here for a
    -- non-existent table aborts `npm run migrate:rls`, so the tables MUST be created before this step).
    -- payroll_run_lines.loan_recovery/.arrears_paid are additive ALTERs on the already-listed
    -- payroll_run_lines and need no entry here.
    'employee_loans','loan_recovery_schedule','loan_recovery_applications',
    -- HRMS Phase 4 (Day 7 · ⚠ MONEY) — employee_arrears (back-pay owed). Tenant-scoped compensation PII.
    -- Omitting it = a SILENT cross-tenant leak. Created by migrate-employee-arrears.sql (beforeRls).
    'employee_arrears',
    -- HRMS Phase 4 (Day 8 · ⚠ MONEY) — fnf_settlements (Full-&-Final exit settlement). Tenant-scoped,
    -- carrying the MOST-CONTESTED COMPENSATION PII (an exiting employee's full exit settlement: earned
    -- salary, leave encashment, arrears, loan/notice recovery, statutory). Read/written by the admin FnF
    -- routes on req.db (tenant_iso_) AND its `paid` transition debits the loan ledger inside the same txn.
    -- OMITTING IT = a SILENT CROSS-TENANT LEAK. Created by migrate-fnf-settlements.sql (beforeRls, AFTER
    -- loans/arrears); a name here for a non-existent table aborts `npm run migrate:rls`.
    'fnf_settlements',
    -- Company-defined asset types + immutable schemas, inventory/custody history,
    -- typed values/private-file metadata and recovery money are all tenant data.
    -- Omitting any child table would expose asset serials, employee custody or debt.
    'asset_types','asset_schema_versions','asset_field_definitions','asset_field_options',
    'asset_records','asset_assignments','asset_requests','asset_stock_movements',
    'asset_recoveries','asset_recovery_applications','asset_events',
    'asset_field_values','asset_attachments',
    -- GPStacking Phase 0 — Employee out-of-branch Movement Tracking. ALL SEVEN are tenant-scoped and
    -- carry SENSITIVE LOCATION PII (an employee's field-trip GPS trail). OMITTING ANY ONE = a SILENT
    -- CROSS-TENANT LEAK. movement_points denormalizes tenant_id (RLS does not inherit across the session
    -- FK). Created by migrate-movement.sql in migrate-all.js's beforeRls (a name here for a non-existent
    -- table aborts `npm run migrate:rls`, so the tables MUST be created before this step).
    'movement_requests','movement_sessions','movement_points','movement_stops',
    'movement_activity_log','movement_access_log','movement_settings',
    -- Installation-bound rotating Android credentials + PII-free per-pipeline
    -- worker health. Both are tenant data and are also used through the explicit
    -- platform policy by credential renewal/health ingestion before tenantContext.
    'mobile_device_credentials','mobile_pipeline_health',
    -- 22-Aug-2026 — AI agents: provider keys (encrypted), per-thread bot state, the reply queue and
    -- the token/cost ledger are all tenant data; the sweeper writes through the platform policy.
    'ai_agents','ai_agent_channels','ai_conversations','ai_reply_jobs','ai_usage_events',
    'ai_knowledge_docs','ai_knowledge_chunks',
    -- 26-Aug-2026 (audit P0-2) - in-flight spend claims, tenant data like the ledger they guard.
    'ai_budget_reservations',
    -- 20-Dec-2026 — Conversion Details of a Won lead (what was sold: invoice / kitty numbers and
    -- amounts, the showroom's customer id + mobile). Tenant sales data, read/written by
    -- routes/leadConversions.js on req.db (tenant_iso_). Omitting it = a SILENT cross-tenant leak
    -- of one company's sales. Created by migrate-lead-conversions.sql (beforeRls).
    'lead_conversions',
    -- 23-Dec-2026 — ERP link. The mirror of the showroom ERP holds every customer's name, mobile,
    -- birthday and every bill's value; the calling tables hold who was rung and what was said.
    -- All tenant data: read on req.db by routes/erp.js + routes/calling.js, written by
    -- jobs/erpSyncSweeper.js through the platform policy. Created by migrate-erp-link.sql (beforeRls).
    'erp_customers','erp_bills','erp_kitty_accounts','erp_sync_state',
    'calling_duties','calling_tasks'
  ] LOOP
    EXECUTE format('ALTER TABLE anvatrix.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('ALTER TABLE anvatrix.%I FORCE  ROW LEVEL SECURITY', t);
    EXECUTE format('DROP POLICY IF EXISTS tenant_iso_%I ON anvatrix.%I', t, t);
    EXECUTE format($f$CREATE POLICY tenant_iso_%I ON anvatrix.%I FOR ALL TO anvatrix_app
        USING (tenant_id = anvatrix.current_tenant_id())
        WITH CHECK (tenant_id = anvatrix.current_tenant_id())$f$, t, t);
    IF has_platform THEN
      EXECUTE format('DROP POLICY IF EXISTS platform_all_%I ON anvatrix.%I', t, t);
      EXECUTE format($f$CREATE POLICY platform_all_%I ON anvatrix.%I FOR ALL TO anvatrix_platform_app
          USING (true) WITH CHECK (true)$f$, t, t);
    END IF;
  END LOOP;
END $$;

-- ── RLS IS NOT INHERITED BY PARTITIONS ────────────────────────────────────────
-- ENABLE/FORCE ROW LEVEL SECURITY is not recursive, and a parent policy applies only when the
-- scan is routed THROUGH the parent. A query naming a partition directly - anvatrix.foo_default
-- rather than anvatrix.foo - sees every tenant's rows.
--
-- The comment above on customer_communications said "a policy on the parent applies to every
-- partition automatically". That is true of the first case and false of the second, and the gap
-- was real: measured on the live catalogue, customer_communications_default has carried
-- relrowsecurity = false with ZERO policies since Day 71 (it is partitioned), and
-- tenant_audit_log_default (D-344) inherited the same shape the day it was created.
--
-- This pass closes it for every partition of every already-protected parent, and keeps closing it:
-- a partition added later is covered on the next run with no edit here. Driven off the catalogue
-- rather than a name list, so it cannot fall behind the way a hand-maintained array does.
-- Restricted to partitions that actually carry tenant_id, so a future non-tenant partitioned table
-- cannot acquire a policy referencing a column it does not have.
-- ONE DEFINITION, THREE CALLERS. This pass is no longer the only thing that creates a partition of
-- an RLS-protected parent. migrate-tenant-audit-log-partitions.sql creates ~20 in one go, and
-- src/jobs/tenantAuditRetentionSweeper.js creates next month's at RUNTIME, months after this file
-- last ran. For those two, "covered on the next run" is not enough: the grants section below carries
-- ALTER DEFAULT PRIVILEGES, so a brand-new partition is SELECTable by anvatrix_app the instant it
-- exists, while carrying no tenant_iso policy at all - privileges arrive on their own, policies do
-- not. So the policy TEXT lives in one function that all three callers share (the anti-divergence
-- shape D-352 used for audit_payload_key_is_pii), and it stays HERE, in the file that owns the
-- policy vocabulary, so `npm run migrate:rls` alone still defines everything it uses. D-357.
CREATE OR REPLACE FUNCTION anvatrix.apply_partition_rls(part_oid regclass)
RETURNS void
LANGUAGE plpgsql
AS $fn$
DECLARE
  p RECORD;
  has_platform BOOLEAN;
BEGIN
  SELECT c.relname AS part INTO p
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE c.oid = part_oid AND n.nspname = 'anvatrix';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'apply_partition_rls: % is not a relation in schema anvatrix', part_oid;
  END IF;
  -- Restricted to partitions that actually carry tenant_id, so a future non-tenant partitioned
  -- table cannot acquire a policy referencing a column it does not have (which would make every
  -- statement against it ERROR rather than filter).
  IF NOT EXISTS (SELECT 1 FROM pg_attribute a
                  WHERE a.attrelid = part_oid AND a.attname = 'tenant_id'
                    AND a.attnum > 0 AND NOT a.attisdropped) THEN
    RETURN;
  END IF;
  has_platform := EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anvatrix_platform_app');
  EXECUTE format('ALTER TABLE anvatrix.%I ENABLE ROW LEVEL SECURITY', p.part);
  EXECUTE format('ALTER TABLE anvatrix.%I FORCE  ROW LEVEL SECURITY', p.part);
  EXECUTE format('DROP POLICY IF EXISTS tenant_iso_part_%I ON anvatrix.%I', p.part, p.part);
  EXECUTE format($f$CREATE POLICY tenant_iso_part_%I ON anvatrix.%I FOR ALL TO anvatrix_app
      USING (tenant_id = anvatrix.current_tenant_id())
      WITH CHECK (tenant_id = anvatrix.current_tenant_id())$f$, p.part, p.part);
  IF has_platform THEN
    EXECUTE format('DROP POLICY IF EXISTS platform_all_part_%I ON anvatrix.%I', p.part, p.part);
    EXECUTE format($f$CREATE POLICY platform_all_part_%I ON anvatrix.%I FOR ALL TO anvatrix_platform_app
        USING (true) WITH CHECK (true)$f$, p.part, p.part);
  END IF;
END;
$fn$;

COMMENT ON FUNCTION anvatrix.apply_partition_rls(regclass) IS
  'The single definition of the per-partition RLS treatment (ENABLE + FORCE + tenant_iso_part_ / platform_all_part_). Shared by the pass in rls.sql, by migrate-tenant-audit-log-partitions.sql and by the runtime partition maintenance the audit retention sweeper drives, so a partition created between migration runs can never carry different policy text - or none (D-357).';

-- It is DDL, so no runtime role may call it directly. CREATE FUNCTION grants EXECUTE to PUBLIC by
-- default; the SECURITY DEFINER wrappers in migrate-tenant-audit-log-partitions.sql are the only
-- sanctioned runtime entry point, and they take no relation name.
REVOKE ALL ON FUNCTION anvatrix.apply_partition_rls(regclass) FROM PUBLIC;

DO $part$
DECLARE
  p RECORD;
BEGIN
  FOR p IN
    SELECT c.oid AS part_oid
      FROM pg_inherits i
      JOIN pg_class c    ON c.oid = i.inhrelid
      JOIN pg_class par  ON par.oid = i.inhparent
      JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'anvatrix'
       AND par.relrowsecurity
       AND EXISTS (SELECT 1 FROM pg_attribute a
                    WHERE a.attrelid = c.oid AND a.attname = 'tenant_id' AND a.attnum > 0 AND NOT a.attisdropped)
  LOOP
    PERFORM anvatrix.apply_partition_rls(p.part_oid);
  END LOOP;
END $part$;

-- Platform-level tables stay RLS-free (queried by the platform role + the owner):
--   tenants, platform_users, platform_audit_log, subscription_plans (global plan catalog),
--   messaging_rate_cards (global WhatsApp rate card · Day 77),
--   email_suppression, email_events (Day 106 — Resend bounce/complaint suppression + webhook
--     idempotency ledger; a hard bounce is a GLOBAL fact and the webhook has NO tenant context,
--     so these are written via adminPool ONLY and must NEVER be added to the FOREACH array above —
--     doing so would FORCE RLS + a current_tenant_id() policy that 500s every webhook INSERT).

-- ── Grants (§6.5) ──────────────────────────────────────────────────────────────
GRANT USAGE ON SCHEMA anvatrix TO anvatrix_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES    IN SCHEMA anvatrix TO anvatrix_app;
GRANT USAGE, SELECT                  ON ALL SEQUENCES IN SCHEMA anvatrix TO anvatrix_app;
ALTER DEFAULT PRIVILEGES IN SCHEMA anvatrix GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES    TO anvatrix_app;
ALTER DEFAULT PRIVILEGES IN SCHEMA anvatrix GRANT USAGE, SELECT                  ON SEQUENCES TO anvatrix_app;
GRANT EXECUTE ON FUNCTION anvatrix.current_tenant_id() TO anvatrix_app;

-- Mixed-tenant encrypted Meta overflow envelopes are platform-worker-only. The
-- migration revokes tenant access when it creates the table after this RLS pass;
-- this guard makes a later `npm run migrate:rls` preserve that denial instead of
-- re-granting access through the blanket tenant-table grant above.
DO $$
BEGIN
  IF to_regclass('anvatrix.meta_webhook_spool') IS NOT NULL THEN
    REVOKE ALL PRIVILEGES ON TABLE anvatrix.meta_webhook_spool FROM anvatrix_app;
  END IF;
END $$;

-- Platform role — only granted if it exists; used ONLY by platform / pre-auth /
-- cross-tenant work, NEVER by tenant request handlers. Its cross-tenant row
-- visibility comes from the platform_all_* policies above (NOT a BYPASSRLS attribute).
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anvatrix_platform_app') THEN
    GRANT USAGE ON SCHEMA anvatrix TO anvatrix_platform_app;
    GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES    IN SCHEMA anvatrix TO anvatrix_platform_app;
    GRANT USAGE, SELECT                  ON ALL SEQUENCES IN SCHEMA anvatrix TO anvatrix_platform_app;
    ALTER DEFAULT PRIVILEGES IN SCHEMA anvatrix GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES    TO anvatrix_platform_app;
    ALTER DEFAULT PRIVILEGES IN SCHEMA anvatrix GRANT USAGE, SELECT                  ON SEQUENCES TO anvatrix_platform_app;
  END IF;
END $$;
