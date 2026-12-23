'use strict';
// ============================================================================
// Catch-up migration runner.
//
// Use this when the live DB may be behind and you do not remember which one-off
// migration was missed. Every listed SQL migration is written to be idempotent,
// so re-running this command is safe:
//
//   npm run migrate:all
//   npm run migrate:all -- --check-manifest   # filesystem-only; no DB writes
//
// Keep this list in dependency order whenever a new db/migrate-*.sql file is
// added. Tables referenced by rls.sql must be created before the RLS step.
// Every SQL child uses migration-executor.js via migrate.js/run-sql.js, which
// supplies the canonical search_path and retries only 40P01/40001 conflicts.
// ============================================================================
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const backendDir = path.resolve(__dirname, '..');

const beforeRls = [
  'migrate-gst-invoice-tables.sql',
  'migrate-leave-tables.sql',
  // Leave-policy columns must precede the effective-dated assignment backfill.
  // employee_leave_assignments is new and RLS-listed, so both run before the RLS pass.
  'migrate-leave-policy.sql',
  'migrate-leave-assignments.sql',
  'migrate-custom-field-defs.sql',
  'migrate-call-logs.sql',
  // Exact Android call-type fidelity: rejected/blocked/voicemail must not inflate Missed KPI.
  'migrate-call-type-fidelity.sql',
  'migrate-call-recordings.sql',
  // Day 96 — additive multipart_upload_id column for resumable large-recording upload.
  'migrate-call-recordings-multipart.sql',
  // Day 97 — expires_at/deleted_at + partial index + backfill for recording retention.
  'migrate-call-recordings-expiry.sql',
  'migrate-call-sync-heartbeats.sql',
  // Day 94 — coaching flag on call_logs + the new call_notes table. Must precede the
  // RLS step because call_notes is added to the rls.sql FOREACH loop in the same change.
  'migrate-call-coaching-notes.sql',
  'migrate-comms-tables.sql',
  'migrate-bsp-failover.sql',
  'migrate-whatsapp-templates.sql',
  'migrate-messaging-rate-cards.sql',
  'migrate-communication-costs.sql',
  'migrate-consent-day78.sql',
  'migrate-wa-broadcasts.sql',
  // Day 111 — shared Meta App channel_connections (new tenant-scoped table → added to the
  // rls.sql FOREACH loop, so it must be created BEFORE the RLS step).
  'migrate-channel-connections.sql',
  // Facebook OAuth callback → CRM complete handoff. Tenant-scoped + RLS-listed so a
  // process reload cannot lose Page choices mid-login.
  'migrate-facebook-oauth-sessions.sql',
  // Day 111 — leadgen sweeper queue (new tenant-scoped table → also in rls.sql FOREACH → beforeRls).
  'migrate-ai-inbound-jobs.sql',
  // Facebook/Instagram social inbox durable event queue + tenant threads/messages.
  'migrate-social-inbox.sql',
  // Day 113 — website form embed. lead_forms is in the rls.sql FOREACH, so it must be created
  // BEFORE the RLS step. Also drops+re-adds consent_audit_log_source_check to allow 'web_form'.
  'migrate-lead-forms.sql',
  // Day 116 — Google Sheets lead sync. Three new tenant-scoped tables (sheet_sync_bindings,
  // sheet_sync_rows, google_oauth_sessions) are in the rls.sql FOREACH → must be created before the
  // RLS step. Also extends channel_connections (platform 'google' + refresh-token columns) and
  // drops+re-adds consent_audit_log_source_check to allow 'google_sheets'.
  'migrate-google-sheets.sql',
  // Day 118 — generic inbound lead webhook. lead_webhooks is a NEW tenant-scoped table (encrypted
  // signing secrets) in the rls.sql FOREACH → must precede the RLS step. Also drops+re-adds
  // consent_audit_log_source_check to allow 'webhook'.
  'migrate-lead-webhooks.sql',
  // Day 121 — workflow automation domain-event ledger. domain_events is a NEW tenant-scoped
  // table appended to the db/rls.sql FOREACH array, so it MUST be created BEFORE the RLS step
  // (a name in the FOREACH for a non-existent table aborts `npm run migrate:rls`).
  'migrate-domain-events.sql',
  // Day 141 (D-344) — durable tenant audit trail. domain_events is a WORK QUEUE the schema
  // designates as purgeable (migrate-automation-runs.sql:21/:62), yet routes/auditLog.js reads
  // the audit screen straight off it. This projection gives that trail its own storage. NEW
  // tenant-scoped table appended to the rls.sql FOREACH → MUST precede the RLS step (D-340).
  // AFTER migrate-domain-events.sql: the backfill SELECTs from domain_events.
  'migrate-tenant-audit-log.sql',
  // 7-Sep-2026 (D-357) — the 400-day audit window, delivered as monthly RANGE partitions plus the
  // sweeper that DROPs what is past it. beforeRls is LOAD-BEARING, not habit: RLS is not inherited
  // by partitions, ALTER DEFAULT PRIVILEGES hands each new one arwd to anvatrix_app the instant it
  // exists, and rls.sql's catalogue-driven partition pass runs BETWEEN this list and afterRls. In
  // afterRls the ~20 partitions this creates would be readable across tenants until someone next
  // ran migrate:rls; here they are covered inside the same command. AFTER migrate-tenant-audit-log.sql,
  // which creates the table this one converts.
  // QUARANTINED 7-Sep-2026 — DO NOT RE-ENABLE UNTIL THE RLS DEPENDENCY IS RESOLVED.
  // This migration CALLS anvatrix.apply_partition_rls(regclass), which is defined in rls.sql —
  // and rls.sql runs BETWEEN beforeRls and afterRls. Verified on the live database: the function
  // does not exist (to_regprocedure returns NULL). Registered here it would raise 42883 and stop
  // the whole chain at this step, exactly as D-340 did. Adversarial review raised 28 issues on
  // this work, 5 high or critical, plus an owner decision about granting a runtime role a
  // primitive that drops audit partitions. The authored files are kept for review; the entry is
  // commented out so npm run migrate:all stays safe to run.
  // 'migrate-tenant-audit-log-partitions.sql',
  // Day 123 — workflow automation rule store. NEW tenant-scoped table appended to the rls.sql
  // FOREACH, so it MUST precede the RLS step. Placed AFTER migrate-domain-events.sql (its
  // matched_rule_ids ALTER targets domain_events, which that migration creates).
  'migrate-automations.sql',
  // Day 124 — action-execution idempotency fence + outcome trace. NEW tenant-scoped table
  // appended to the rls.sql FOREACH → must precede the RLS step. After migrate-automations.sql.
  'migrate-automation-action-log.sql',
  // Day 131 — outbound tenant webhooks: the SUBSCRIPTION store. NEW tenant-scoped table (encrypted
  // signing secrets) appended to the rls.sql FOREACH → must precede the RLS step.
  'migrate-tenant-webhooks.sql',
  // Day 132 — outbound tenant webhooks: the DELIVERY ledger (+ domain_events.webhook_fanned_at fan-out
  // marker). NEW tenant-scoped table in the rls.sql FOREACH → must precede the RLS step. AFTER
  // migrate-tenant-webhooks.sql (its tenant_webhook_id FK targets that table).
  'migrate-webhook-deliveries.sql',
  // Day 129 — automation RUN history (ops dashboard). NEW tenant-scoped table appended to the rls.sql
  // FOREACH → must precede the RLS step. event_id is a SOFT ref (no FK), so only `tenants` must precede it.
  'migrate-automation-runs.sql',
  // Day 141 — DPDP Data Subject Request (DSR) register (Sprint 29). NEW tenant-scoped table appended
  // to the rls.sql FOREACH → must precede the RLS step. customer_id is ON DELETE SET NULL, so only
  // `tenants` + `customers` must precede it (both in the base schema, well before here).
  'migrate-dpdp-requests.sql',
  // Day 146 — tenant data export job queue (Sprint 30). NEW tenant-scoped table appended to the
  // rls.sql FOREACH → must precede the RLS step. requested_by is ON DELETE SET NULL.
  'migrate-tenant-data-exports.sql',
  // Day 151 — payroll wage component master (Sprint 31). NEW tenant-scoped table appended to the
  // rls.sql FOREACH → must precede the RLS step.
  'migrate-wage-components.sql',
  // Day 152 — per-employee salary structures + line items (Sprint 31). TWO NEW tenant-scoped tables
  // in the rls.sql FOREACH → must precede the RLS step. salary_structure_components FKs
  // salary_structures + wage_components, so it follows migrate-wage-components.sql here.
  'migrate-salary-structures.sql',
  // HRMS Phase 1 (Day 1) — employee document KYC: document_types catalog + employee_documents.
  // BOTH are NEW tenant-scoped tables appended to the rls.sql FOREACH → must precede the RLS step.
  // employee_documents FKs document_types + users, so this single file creates both in order.
  'migrate-employee-documents.sql',
  // HRMS Phase 3 (Payroll · Sprint 31-32 · Day 1) — FOUR new tenant-scoped tables (payroll_groups,
  // payroll_runs, payroll_run_lines, payslips) appended to the rls.sql FOREACH → ALL must precede the
  // RLS step. ORDER IS FK-LOAD-BEARING: groups first; the assignment ALTERs add branches/users
  // .payroll_group_id (FK → payroll_groups); runs create payroll_runs + payroll_run_lines (the lines
  // FK the runs); payslips.run_line_id FKs payroll_run_lines last.
  'migrate-payroll-groups.sql',
  'migrate-payroll-group-assignment.sql',
  'migrate-payroll-runs.sql',
  // Payroll V2 canonical effective-dated compensation + draft-run adjustment
  // ledger. Both tables are tenant-scoped/RLS-listed; the adjustment FK needs
  // payroll_runs to exist first, and payslips may follow unchanged.
  'migrate-employee-compensation-payroll-adjustments.sql',
  'migrate-payslips.sql',
  // HRMS Phase 4 (Day 1) — per-employee attendance permissions. NEW tenant-scoped table appended
  // to the rls.sql FOREACH → MUST precede the RLS step (a name in that FOREACH for a non-existent
  // table aborts `npm run migrate:rls`). Defaults reproduce today's behaviour; absent rows = baseline.
  'migrate-attendance-permissions.sql',
  'migrate-user-shift-assignments.sql',
  // HRMS Phase 4 (Day 7 · ⚠ MONEY) — employee loans/advances + the recovery idempotency ledger.
  // THREE new tenant-scoped tables (employee_loans, loan_recovery_schedule, loan_recovery_applications)
  // appended to the rls.sql FOREACH → ALL must precede the RLS step (a name there for a non-existent
  // table aborts `npm run migrate:rls`). This file ALSO adds payroll_run_lines.loan_recovery/.arrears_paid
  // (additive ALTER on the already-RLS table → no FOREACH entry for those columns). RUN ORDER:
  // loans BEFORE arrears (the shared loan_recovery_applications ledger lives here) BEFORE FnF (Day 8).
  'migrate-employee-loans.sql',
  // HRMS Phase 4 (Day 7 · ⚠ MONEY) — employee_arrears (back-pay owed). NEW tenant-scoped table in the
  // rls.sql FOREACH → must precede the RLS step. Runs AFTER migrate-employee-loans.sql (which creates
  // the shared (arrears_id, run_id) idempotency ledger + the arrears_paid line column) and BEFORE FnF.
  'migrate-employee-arrears.sql',
  // HRMS Phase 4 (Day 8 · ⚠ MONEY) — fnf_settlements (Full-&-Final exit settlement). NEW tenant-scoped
  // table appended to the rls.sql FOREACH → must precede the RLS step (a name there for a non-existent
  // table aborts `npm run migrate:rls`). Runs AFTER loans/arrears: FnF accelerates the FULL outstanding
  // loan via the Day-7 loan_recovery_applications ledger at its `paid` transition. (The is_encashable /
  // is_compoff leave_types flags it reads ship in migrate-leave-types-encashable.sql, afterRls — an
  // additive ALTER on the already-RLS leave_types table, so no FOREACH entry needed for those columns.)
  'migrate-fnf-settlements.sql',
  // Company-defined Asset Management. All schema, inventory, custody, lifecycle,
  // private-file metadata and recovery-ledger tables are tenant-scoped/RLS-listed.
  // It follows FnF because asset_recovery_applications references fnf_settlements.
  'migrate-asset-management.sql',
  // HRMS — break tracking + accidental-punch-out recovery. NEW tenant-scoped table (attendance_breaks)
  // appended to the rls.sql FOREACH → MUST precede the RLS step (a name there for a non-existent table
  // aborts `npm run migrate:rls`). The file ALSO adds break_minutes_actual / current_break_started_at on
  // attendance_records (additive ALTER on the already-RLS table — harmless to run here, before the RLS step).
  'migrate-attendance-breaks.sql',
  // Day 176/177 — CRM Reports library: report_schedules (scheduled email) + saved_reports (custom report
  // builder). BOTH are NEW tenant-scoped tables appended to the rls.sql FOREACH → they MUST precede the
  // RLS step (a name there for a non-existent table aborts `npm run migrate:rls`). Additive (new tables
  // only); FK only tenants/users (base schema), so the order between them is free.
  'migrate-report-schedules.sql',
  'migrate-saved-reports.sql',
  // Day 179 — public embed tokens. NEW tenant-scoped table appended to the rls.sql FOREACH → it MUST
  // precede the RLS step (a name there for a non-existent table aborts `npm run migrate:rls`). Additive.
  'migrate-embed-tokens.sql',
  // Day 181 — SAML SSO per-tenant IdP config. NEW tenant-scoped table in the rls.sql FOREACH → must
  // precede the RLS step (a name there for a non-existent table aborts `npm run migrate:rls`). Additive.
  'migrate-tenant-sso-config.sql',
  // Day 182 — SCIM 2.0 provisioning config (tenant_scim_config) + users.scim_external_id/scim_managed.
  // NEW tenant-scoped table in the rls.sql FOREACH → beforeRls. Additive.
  'migrate-tenant-scim-config.sql',
  // Day 189 — per-tenant custom legal documents (DPA / contract addenda). NEW tenant-scoped table
  // (tenant_documents) appended to the rls.sql FOREACH → it MUST precede the RLS step (a name there
  // for a non-existent table aborts `npm run migrate:rls`). Additive (a new table only).
  'migrate-tenant-documents.sql',
  // GPStacking Phase 0 — Employee out-of-branch Movement Tracking. SEVEN new tenant-scoped tables
  // (movement_requests/sessions/points/stops/activity_log/access_log/settings) appended to the rls.sql
  // FOREACH → they MUST precede the RLS step (a name there for a non-existent table aborts
  // `npm run migrate:rls`). Additive (new tables only); FK only tenants/users/branches/attendance_records
  // (all base schema), so it can sit last in beforeRls.
  'migrate-movement.sql',
  // Android call/movement background reliability. Creates TWO tenant-scoped
  // device tables that are RLS-listed and additively extends call_logs +
  // movement_sessions, so it must run after both domains and before RLS.
  'migrate-mobile-reliability.sql',
  // 22-Aug-2026 — AI agents: FIVE tenant-scoped tables (ai_agents, ai_agent_channels, ai_conversations,
  // ai_reply_jobs, ai_usage_events) appended to the rls.sql FOREACH → must precede the RLS step.
  'migrate-ai-agents.sql',
  // 22-Aug-2026 — AI agents knowledge base (pgvector + FTS chunks). Two tenant tables, RLS-listed.
  'migrate-ai-knowledge.sql',
  // 26-Aug-2026 (audit P0-2) - in-flight spend claims so a cap check is atomic instead of a
  // read-then-write race. MOVED here from afterRls on 6-Sep-2026 (D-340): rls.sql:293 enables RLS
  // on ai_budget_reservations, and rls.sql runs BETWEEN the two lists — so registered after it the
  // table did not exist yet and the whole chain died with 42P01 "relation does not exist", taking
  // every afterRls migration with it. FK-safe here: it references tenants (base schema) and
  // ai_agents (the line above).
  'migrate-ai-budget-reservations.sql',
  // 20-Dec-2026 — Conversion Details for a Won lead (lead_conversions). NEW tenant-scoped table
  // appended to the rls.sql FOREACH → it MUST precede the RLS step (a name there for a
  // non-existent table aborts the RLS step). Additive (a new table only); FK only
  // tenants/customers/branches (base schema).
  'migrate-lead-conversions.sql',
  // 23-Dec-2026 — ERP link: the mirror of the showroom ERP (erp_customers / erp_bills /
  // erp_kitty_accounts / erp_sync_state), CRM-Lite calling (calling_duties / calling_tasks) and
  // the source / void columns on lead_conversions. Six NEW tenant-scoped tables appended to the
  // rls.sql FOREACH → MUST precede the RLS step. After migrate-lead-conversions.sql because it
  // ALTERs that table. Additive; FK only tenants/customers/users (base schema).
  'migrate-erp-link.sql',
];

const afterRls = [
  // Shared Meta webhook overflow spool. Platform-global/RLS-free because one
  // signed delivery can contain multiple tenant accounts; payload is encrypted
  // and only anvatrix_platform_app receives runtime access.
  'migrate-meta-webhook-spool.sql',
  'migrate-leave-halfday-check.sql',
  'migrate-onboarding-drip.sql',
  'migrate-dunning-state.sql',
  'migrate-tos-consent.sql',
  'migrate-users-hr-columns.sql',
  // HRMS Phase 1 (Day 1) — the 17 §6.1 statutory/bank/personal columns on users (ADD COLUMN IF
  // NOT EXISTS). Additive ALTER on the already-RLS-enabled users table → afterRls (no rls.sql change).
  'migrate-users-hr-profile-columns.sql',
  // HRMS Phase 1 (Day 1) — backfill the §5.6 document-type catalog for EXISTING tenants (idempotent,
  // guarded NOT EXISTS(tenant_id,name)). The document_types TABLE is created in beforeRls
  // (migrate-employee-documents.sql), so it exists by here; new tenants seed via provisionTenant +
  // documentTypeDefaults.js, and GET /document-types lazy-seeds on first access — this makes the
  // catalog EAGER for existing tenants too. Pure data seed → afterRls (no rls.sql change).
  'seed-document-types.sql',
  'migrate-users-import.sql',
  // Office-SIM-only call tracking: additive office_sim_label/office_sim_status
  // audit-mirror columns on users (device-side filter is authoritative).
  'migrate-office-sim.sql',
  'migrate-prevent-duplicate-names.sql',
  'migrate-corrections-drop-company-approved.sql',
  // HRMS Phase 4 (Day 5) — additive NULLABLE reason_category enum (+ value CHECK + legacy backfill)
  // on attendance_corrections. The table already exists + already has RLS (it is in the db/rls.sql
  // FOREACH), so this is a pure additive ALTER → afterRls, NO new rls.sql FOREACH entry. KEEPS the
  // free-text `reason` column (R6: enum is additive, not a replacement).
  'migrate-corrections-reason-category.sql',
  // HRMS Phase 4 (Day 8) — additive is_encashable + is_compoff BOOL flags on leave_types. The table
  // already exists + already has RLS (it is in the db/rls.sql FOREACH from Sprint 13), so this is a pure
  // additive ALTER → afterRls, NO new rls.sql FOREACH entry. is_encashable drives FnF leave encashment
  // (Day 8); is_compoff is seeded here for Day 9's comp-off leave type (inert until then).
  'migrate-leave-types-encashable.sql',
  // Leave lifecycle hardening runs after assignments + the encashable/compoff columns: it
  // catches up the inactive COMP_OFF identity and converges every history FK to exact
  // tenant-coherent ON DELETE RESTRICT semantics used by permanent-delete race safety.
  'migrate-leave-type-lifecycle.sql',
  'migrate-comms-blocked-status.sql',
  'migrate-whatsapp-template-components.sql',
  'migrate-whatsapp-template-variable-map.sql',
  'migrate-whatsapp-template-header-media.sql',
  'migrate-wa-overage-invoice.sql',
  'migrate-wa-cloud-api-creds.sql',
  'migrate-wa-cloud-embedded-signup.sql',
  // Day 92 one-offs that were never registered here — all additive + idempotent
  // ALTERs on already-RLS-enabled tables, so a fresh-DB rebuild via migrate:all
  // would otherwise silently omit these columns/constraints.
  'migrate-branch-default.sql',
  'migrate-wa-broadcast-name.sql',
  // Durable broadcast recipient outcomes + customer FK CASCADE -> SET NULL. Pure
  // additive ALTERs/indexes on the already-RLS-enabled broadcast tables.
  'migrate-wa-broadcast-outcomes.sql',
  'migrate-wa-cloud-only.sql',
  // Day 106 — Resend email suppression + webhook event ledger. PLATFORM-LEVEL / RLS-FREE
  // (no rls.sql change), so it sits in afterRls like the onboarding-drip migration.
  'migrate-resend-suppression.sql',
  // Day 107 — additive CHECK constraining notifications.priority to HIGH/MED/LOW (the
  // eventTypes.js catalogue). Idempotent ALTER on the already-RLS-enabled table; optional.
  'migrate-notif-priority-check.sql',
  // Day 117 — Google Sheets OUTBOUND status mirror. Additive columns on sheet_sync_bindings (created
  // in beforeRls's migrate-google-sheets.sql). No RLS change, so it sits in afterRls.
  'migrate-google-sheets-outbound.sql',
  // Day 116 v2 — multi-sheet: additive spreadsheet_title column on sheet_sync_bindings (the connect-page
  // card label "<File> — <Tab>"). Additive ALTER on the already-RLS table → afterRls (no rls.sql change).
  'migrate-google-sheets-multisheet.sql',
  // Day 122 — month-day expression indexes on customers.dob/doa so the per-minute time-trigger
  // cron scans by index, not a cross-tenant seq-scan. Pure additive index on an existing
  // (already-RLS) table → afterRls (no new table, no RLS change).
  'migrate-time-trigger-indexes.sql',
  // Day 143 — children's consent: additive guardian_name/email + parental_consent_verified_at
  // columns on the already-RLS-enabled customers table. No rls.sql change → afterRls.
  'migrate-parental-consent.sql',
  // Cleanup — drop ORPHAN DB-trigger automation machinery from an abandoned earlier iteration
  // (triggers on customers/tasks/etc. → automation_emit_event). NOT in any committed migration;
  // conflicts with the shipped app-level eventBus/domain_events design + breaks core writes after
  // the Day-132 event_id→UUID morph. All drops are IF EXISTS → a clean no-op on a fresh DB.
  'migrate-drop-orphan-automation-triggers.sql',
  // Day 124 hardening — widen automation_action_log.status CHECK to allow 'sending' (the at-most-once
  // claim for external actions). ALTER on the already-RLS table (created in beforeRls) → afterRls.
  'migrate-automation-action-log-sending.sql',
  // Day 154 — state minimum wages master + quarterly-refresh ledger (Sprint 31). PLATFORM-LEVEL /
  // RLS-FREE (government data, same for every tenant — like subscription_plans), so it sits in
  // afterRls and is NOT in the rls.sql FOREACH. Seeds a baseline dataset idempotently.
  'migrate-state-minimum-wages.sql',
  // Day 158 — Professional Tax slab master (Sprint 32). PLATFORM-LEVEL / RLS-FREE (state-government
  // data). afterRls, NOT in the rls.sql FOREACH. Seeds MH/KA/WB/TG/AP/GJ/MP slabs idempotently.
  // (TDS / income-tax slabs are NOT a DB table — they are FY-versioned statutory constants in
  // src/services/statutory/incomeTaxData.js, like the EPF/ESI rates.)
  'migrate-professional-tax-slabs.sql',
  // D166 — rule-based lead scoring: additive score_computed/_at/_breakdown/_model_version columns
  // + a claim index on the already-RLS-enabled customers table → afterRls, NO rls.sql change (no
  // new table). score_computed is machine-owned + DELIBERATELY separate from score_current.
  'migrate-lead-scoring.sql',
  // Attendance V2 (Slice A) — safe auto-close / missing-punch-out. Additive header flags
  // (missing_punch_out / is_auto_closed / is_auto_generated / auto_close_reason) + a WIDENED
  // status CHECK admitting 'missing_punch_out' on the already-RLS attendance_records table →
  // afterRls, NO rls.sql change (no new table). Replaces the fake-midnight punch-out with an
  // honest, unpaid-until-corrected state.
  'migrate-attendance-autoclose.sql',
  // Roles cleanup (2026-07-02) — the FINAL 4-role model: branch_manager → manager (rows moved,
  // enum rebuilt without the dead branch_manager/team_leader labels). users.role only; no new
  // table → afterRls, NO rls.sql change. Deploy the renamed code BEFORE running this.
  'migrate-roles-4tier.sql',
  // Retired direction heuristic. This filename is now an intentional no-op kept only for
  // migration-order compatibility; direction comes from Android CallLog.Calls.TYPE.
  'migrate-calllog-mistag-backfill.sql',
  // Merge duplicate call_logs rows (reinstall → new device_install_id dodges the 4-col key; and
  // call-type churn changes device_call_id). Idempotent + self-healing; merges by
  // (tenant, agent, occurred_at), keeping the recording-bearing row. Data-only DELETE/UPDATE on the
  // already-RLS call_logs → afterRls, NO rls.sql change.
  'migrate-dedupe-call-logs.sql',
  // STOP new reinstall duplicates: drop device_install_id from the call_logs dedupe IDENTITY →
  // new UNIQUE(tenant, agent, device_call_id). Self-merges any residual (tenant,agent,device_call_id)
  // dupes first, then ADDs the constraint. MUST run strictly AFTER migrate-dedupe-call-logs.sql and
  // BEFORE the matching backend code deploys (the new 3-col ON CONFLICT 500s without this constraint).
  'migrate-call-logs-install-independent-dedupe.sql',
  // Owner 22-Jul-2026 — jewellery preset trim: deactivate the five cut preset custom fields
  // (anniversary/spouse_birthday/lifetime_value/ring_size/family_member) on existing jewellery
  // tenants + filter them out of the industry_templates catalog config. Idempotent, reversible
  // (is_active=FALSE only; customer JSONB values untouched). Pairs with services/templates.js.
  'migrate-jewellery-preset-trim.sql',
  // Permission audit 23-Jul-2026 — two boolean flags on mobile_pipeline_health (Data Saver
  // blocking + App-Info background restriction) so admin views can explain silent phones.
  // Additive ADD COLUMN IF NOT EXISTS; run BEFORE restarting the paired backend.
  'migrate-mobile-health-restriction-flags.sql',
  // Day 203 — pg_stat_statements (fleet-wide hot-query ranking; Neon preloads the lib, no
  // restart; counters only meaningful on PROD — dev autosuspend resets them). afterRls.
  'migrate-pg-stat-statements.sql',
  // Day 203 — 9 additive perf indexes: customer-search trgm (phone/email_normalized),
  // FK-probe coverage for customers' 6 CASCADE/SET NULL children (erasure hard-delete path —
  // FK-column-leading BY DESIGN, see the file header), + the cross-tenant broadcast-claim
  // partial. Pure additive on already-RLS tables → afterRls, NO rls.sql change. Ordered LAST
  // so the migration-created tables it indexes (wa_broadcast_recipients, dpdp_requests) exist.
  'migrate-d203-indexes.sql',
  // GPStacking Phase 5 — DPDP movement consent: additive users.movement_tracking_consent_at column.
  // afterRls (users is already RLS-enabled → no rls.sql change).
  'migrate-movement-consent.sql',
  // GPStacking — segmented road-snap cache: legacy route_points plus authoritative
  // route_segments/source-max-point/computed-at columns. /trail probes each column and
  // falls back to factual timestamp-split raw segments before this owner-run migration.
  'migrate-movement-route.sql',
  // Live polyline cursor: additive (movement_id,id) point index + 5s DEFAULT
  // for newly created movement_settings rows. Existing tenant values stay untouched.
  'migrate-movement-live.sql',
  // Call-recording reliability audit 21-Aug-2026 — reconciliation primitive: persist the
  // device's /sync recording promise (recording_expected_at) + device-reported terminal
  // loss (recording_missing_reason) on call_logs, so the server can enumerate and
  // re-offer missing recordings (wanted_recordings). Additive on already-RLS call_logs →
  // afterRls, NO rls.sql change.
  'migrate-call-logs-recording-expected.sql',
  // Hangup clock: optional started_at/ended_at/connected_at/timing_source on already-RLS
  // call_logs. Identity (device_call_id / occurred_at) is unchanged. afterRls, no rls.sql change.
  'migrate-call-logs-call-timing.sql',
  // Owner 22-Aug-2026 — delete the residue leads the retired social auto-create rule made
  // from DMs/comments: still-'lead', single auto social source (no linked_from marker),
  // no notes, zero activity anywhere. Manually linked or worked leads are never touched;
  // inbox threads unlink via FK SET NULL and stay in the Social Inbox. Idempotent,
  // data-only DELETE on already-RLS tables → afterRls, NO rls.sql change.
  'migrate-social-dm-lead-cleanup.sql',
  // Owner 22-Aug-2026 — WhatsApp connect modes: own-Cloud-API (client's existing number +
  // token) alongside Embedded Signup, PIN-tolerant registration state, webhook override
  // state. Additive ADD COLUMN IF NOT EXISTS on tenant_comms_config; run BEFORE restarting
  // the paired backend.
  'migrate-wa-cloud-connect-mode.sql',
  'migrate-whatsapp-template-parameter-format.sql',
  'migrate-email-lowercase.sql',
  // 22-Aug-2026 — AI agents cost savings: FAQ direct answers (Q&A pairs on knowledge chunks, matched
  // exact/fuzzy/semantic and answered with NO model call) + prompt-cache bookkeeping. Additive ALTERs
  // on already-RLS ai_* tables → afterRls, no rls.sql change.
  'migrate-ai-savings.sql',
  // 23-Aug-2026 — AI agents: structured capture (name/city/… into the CRM record) + the approved
  // WhatsApp templates an agent may send. Additive ALTERs on already-RLS ai_* tables → afterRls.
  'migrate-ai-actions.sql',
  // 23-Aug-2026 — chat assignment: a social thread gets its own owner, so an assigned conversation
  // is private to that person while unassigned ones stay in the shared pool. Additive ALTER on an
  // already-RLS table → afterRls.
  'migrate-chat-assignment.sql',
  // 23-Aug-2026 — some CRM users must never be handed leads (managers, accounts, viewers) and the
  // workspace owner never should. Additive column on users → afterRls.
  'migrate-lead-rotation-optout.sql',
  // 23-Aug-2026 — a message that arrived while the agent was paused is now DEFERRED until the block
  // lifts instead of being dropped as 'skipped'. Additive column + index on ai_reply_jobs → afterRls.
  'migrate-ai-reply-defers.sql',
  // 23-Aug-2026 — a reply that was generated and then failed at the SEND is replayed on the retry
  // instead of being generated (and billed) again. Additive column on ai_reply_jobs → afterRls.
  'migrate-ai-reply-replay.sql',
  // 26-Aug-2026 (audit P0-5) - knowledge documents carry an EXPLICIT scope. Deleting an agent used
  // to NULL its documents' agent_id, which retrieval read as "shared with every agent"; the scope
  // column makes an orphaned private document unreachable instead. Additive column + backfill +
  // indexes on ai_knowledge_docs -> afterRls.
  'migrate-ai-knowledge-scope.sql',
  // 26-Aug-2026 (audit P0-1) - a durable lease on ai_conversations so only ONE job may generate and
  // send on a thread at a time. Additive columns + partial index -> afterRls.
  'migrate-ai-conversation-lease.sql',
  // 6-Sep-2026 (D-339) - a tracked response deadline on dpdp_requests, so a window can
  // be COMMITTED to only once it is measurable. Additive nullable column + guarded CHECK
  // + partial index on an already-RLS-enabled table -> afterRls, no rls.sql change.
  'migrate-dpdp-due-at.sql',
  // 7-Sep-2026 (D-352) — the audit projection stores IDs, not personal data. Redefines the
  // capture function in place and scrubs any row already carrying a PII-shaped payload key.
  // ADDITIVE work on an already-RLS-enabled table, so afterRls and rls.sql needs no change.
  // AFTER migrate-tenant-audit-log.sql, which creates the function this one replaces.
  'migrate-tenant-audit-log-scrub.sql',
];

const MIGRATION_FILE_RE = /^migrate-.+\.sql$/;
const SUPPORTING_SQL_FILES = new Set(['seed-document-types.sql']);

function discoverDbFiles(dbDir = __dirname) {
  return fs.readdirSync(dbDir, { withFileTypes: true })
    .filter((entry) => entry.isFile())
    .map((entry) => entry.name)
    .sort();
}

function duplicateNames(files) {
  const counts = new Map();
  for (const file of files) counts.set(file, (counts.get(file) || 0) + 1);
  return [...counts.entries()]
    .filter(([, count]) => count > 1)
    .map(([file]) => file)
    .sort();
}

// The dependency order must stay hand-curated, but discovery must not be manual:
// fail BEFORE the base-schema write if a migrate-*.sql file was added without being
// registered, if an entry is duplicated across phases, or if a listed file vanished.
function auditMigrationManifest({
  before = beforeRls,
  after = afterRls,
  availableFiles = discoverDbFiles(),
} = {}) {
  const plannedFiles = [...before, ...after];
  const available = [...new Set(availableFiles)].sort();
  const availableSet = new Set(available);
  const registeredMigrations = plannedFiles.filter((file) => MIGRATION_FILE_RE.test(file));
  const registeredSet = new Set(registeredMigrations);
  const discoveredMigrations = available.filter((file) => MIGRATION_FILE_RE.test(file));
  const invalidFiles = plannedFiles
    .filter((file) => typeof file !== 'string'
      || path.basename(file) !== file
      || (!MIGRATION_FILE_RE.test(file) && !SUPPORTING_SQL_FILES.has(file)))
    .map(String)
    .sort();
  const duplicates = duplicateNames(plannedFiles);
  const missingFiles = [...new Set(plannedFiles.filter(
    (file) => typeof file === 'string' && !availableSet.has(file),
  ))].sort();
  const unlistedFiles = discoveredMigrations
    .filter((file) => !registeredSet.has(file))
    .sort();

  return {
    ok: invalidFiles.length === 0
      && duplicates.length === 0
      && missingFiles.length === 0
      && unlistedFiles.length === 0,
    invalidFiles,
    duplicates,
    missingFiles,
    unlistedFiles,
    migrationCount: discoveredMigrations.length,
    registeredMigrationCount: registeredMigrations.length,
    plannedSqlCount: plannedFiles.length,
    supportingSqlCount: plannedFiles.length - registeredMigrations.length,
  };
}

function assertMigrationManifest(options) {
  const audit = auditMigrationManifest(options);
  if (audit.ok) return audit;

  const problems = [];
  if (audit.invalidFiles.length) problems.push(`invalid manifest entries: ${audit.invalidFiles.join(', ')}`);
  if (audit.duplicates.length) problems.push(`listed more than once: ${audit.duplicates.join(', ')}`);
  if (audit.missingFiles.length) problems.push(`listed files missing on disk: ${audit.missingFiles.join(', ')}`);
  if (audit.unlistedFiles.length) problems.push(`unlisted migration files: ${audit.unlistedFiles.join(', ')}`);
  const error = new Error(`migration manifest check failed:\n  - ${problems.join('\n  - ')}`);
  error.code = 'MIGRATION_MANIFEST_INVALID';
  error.audit = audit;
  throw error;
}

function buildMigrationPlan({ before = beforeRls, after = afterRls } = {}) {
  return [
    { label: 'base schema', args: ['db/migrate.js'] },
    ...before.map((file) => ({ label: `apply ${file}`, args: ['db/run-sql.js', file] })),
    // Base schema already ran above. Apply rls.sql directly so migrate-all does not
    // execute schema.sql a second time through `db/migrate.js --rls`.
    { label: 'RLS policies', args: ['db/run-sql.js', 'rls.sql'] },
    ...after.map((file) => ({ label: `apply ${file}`, args: ['db/run-sql.js', file] })),
    { label: 'custom field preset backfill', args: ['db/backfill-custom-field-defs.js'] },
    { label: 'wage component preset backfill', args: ['db/backfill-wage-components.js'] },
    // A report containing MISSING is a failed migration, not a successful catch-up.
    { label: 'migration sanity check', args: ['db/check-migrations.js', '--strict'] },
  ];
}

function runStep({ label, args }, spawnSyncImpl = spawnSync) {
  console.log(`\n[migrate-all] ${label}`);
  const result = spawnSyncImpl(process.execPath, args, {
    cwd: backendDir,
    stdio: 'inherit',
    env: process.env,
  });
  if (result.error) {
    const error = new Error(`failed to start ${label}: ${result.error.message}`, { cause: result.error });
    error.exitCode = 1;
    throw error;
  }
  if (result.status !== 0) {
    const signal = result.signal ? ` (signal ${result.signal})` : '';
    const error = new Error(`stopped at ${label}${signal}`);
    error.exitCode = result.status || 1;
    throw error;
  }
}

function executeMigrationPlan({
  availableFiles = discoverDbFiles(),
  spawnSyncImpl = spawnSync,
} = {}) {
  const audit = assertMigrationManifest({ availableFiles });
  console.log(
    `[migrate-all] manifest OK: ${audit.migrationCount} migrations + `
      + `${audit.supportingSqlCount} supporting SQL file(s)`,
  );
  for (const step of buildMigrationPlan()) runStep(step, spawnSyncImpl);
  console.log('\n[migrate-all] done');
  return audit;
}

function main(argv = process.argv.slice(2)) {
  const checkManifestOnly = argv.length === 1 && argv[0] === '--check-manifest';
  if (argv.length > 0 && !checkManifestOnly) {
    throw new Error('usage: node db/migrate-all.js [--check-manifest]');
  }

  if (checkManifestOnly) {
    const audit = assertMigrationManifest();
    console.log(
      `[migrate-all] manifest OK: ${audit.migrationCount} migrations + `
        + `${audit.supportingSqlCount} supporting SQL file(s); no database changes made`,
    );
    return audit;
  }
  return executeMigrationPlan();
}

if (require.main === module) {
  try {
    main();
  } catch (error) {
    console.error(`[migrate-all] ${error.message}`);
    process.exitCode = error.exitCode || 1;
  }
}

module.exports = {
  MIGRATION_FILE_RE,
  afterRls,
  assertMigrationManifest,
  auditMigrationManifest,
  beforeRls,
  buildMigrationPlan,
  discoverDbFiles,
  executeMigrationPlan,
  main,
  runStep,
};
