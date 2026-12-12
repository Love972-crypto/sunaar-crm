-- ============================================================================
-- Cleanup — remove ORPHAN DB-trigger automation machinery (Day 132 reconciliation).
--
-- An abandoned earlier iteration implemented automation/webhook fan-out at the DATABASE
-- level: AFTER triggers on customers/tasks/attendance/invoices/subscriptions that called
-- anvatrix.automation_emit_event(...), which INSERTed into anvatrix.webhook_deliveries
-- (with a BIGINT event_id) and anvatrix.automation_events. The SHIPPED design is entirely
-- APP-LEVEL instead: routes call services/eventBus.emit() → anvatrix.domain_events, and
-- jobs/automationDispatcher.js + jobs/webhookDispatcher.js consume it (UUID event ids).
--
-- These triggers/functions are in NO committed migration (pure dev-DB orphans) and CONFLICT
-- with the shipped design: they double-emit, bypass domain_events, and — after Day 132 morphed
-- webhook_deliveries.event_id to UUID — they 42804 on every customer/task/invoice/etc. write,
-- breaking core CRM writes. Drop them so the app-level dispatchers are the single fan-out path.
--
-- CONSERVATIVE: this drops only the triggers + their functions. The orphan anvatrix.automation_events
-- TABLE (holds abandoned dev rows) is intentionally LEFT IN PLACE — it is harmless once nothing
-- writes to it, and deleting data is a separate, explicit decision. All drops are IF EXISTS, so this
-- is a clean no-op on a fresh DB that never had the orphans.
--
-- 🚩 OWNER runs (idempotent):  node db/run-sql.js migrate-drop-orphan-automation-triggers.sql
--   Registered in db/migrate-all.js `afterRls` (no new table, no RLS change).
-- ============================================================================

BEGIN;

DROP TRIGGER IF EXISTS trg_automation_customers ON anvatrix.customers;
DROP TRIGGER IF EXISTS trg_automation_tasks ON anvatrix.tasks;
DROP TRIGGER IF EXISTS trg_automation_attendance_records ON anvatrix.attendance_records;
DROP TRIGGER IF EXISTS trg_automation_billing_invoices ON anvatrix.billing_invoices;
DROP TRIGGER IF EXISTS trg_automation_tenant_subscriptions ON anvatrix.tenant_subscriptions;

DROP FUNCTION IF EXISTS anvatrix.automation_customer_trigger();
DROP FUNCTION IF EXISTS anvatrix.automation_task_trigger();
DROP FUNCTION IF EXISTS anvatrix.automation_attendance_trigger();
DROP FUNCTION IF EXISTS anvatrix.automation_invoice_trigger();
DROP FUNCTION IF EXISTS anvatrix.automation_subscription_trigger();
DROP FUNCTION IF EXISTS anvatrix.automation_emit_event(uuid, text, text, text, jsonb, uuid, text);

COMMIT;
