-- ============================================================================
-- Company-defined Asset Management + versioned lifecycle schemas (V1).
-- ============================================================================
-- Owner-run, idempotent SQL. The agent MUST NOT execute this migration.
-- Run this file before db/rls.sql, after the core tenant/users/branches/import/FnF
-- tables exist. Every table below is tenant-scoped and must be registered in the
-- tenant-table loop in db/rls.sql in the same release.
--
-- This migration intentionally does not seed tenant rows. Starter templates are
-- copied only by an explicit POST /v1/asset-types request.
-- ============================================================================

BEGIN;

-- Asset imports reuse the existing import_runs lifecycle/history table.
ALTER TABLE anvatrix.import_runs
  ADD COLUMN IF NOT EXISTS metadata JSONB NOT NULL DEFAULT '{}'::jsonb;
ALTER TABLE anvatrix.import_runs
  ADD COLUMN IF NOT EXISTS run_type TEXT NOT NULL DEFAULT 'customer_data';

CREATE TABLE IF NOT EXISTS anvatrix.asset_types (
  id                           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id                    UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  name                         TEXT NOT NULL,
  type_code                    TEXT NOT NULL,
  tracking_mode                TEXT NOT NULL,
  return_policy                TEXT NOT NULL,
  code_prefix                  TEXT NOT NULL,
  acknowledgement_policy       TEXT NOT NULL DEFAULT 'required',
  is_active                    BOOLEAN NOT NULL DEFAULT TRUE,
  current_published_version_id UUID,
  revision                     INTEGER NOT NULL DEFAULT 1,
  created_by                   UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  updated_by                   UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  created_at                   TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at                   TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT asset_types_tracking_mode_chk
    CHECK (tracking_mode IN ('serialized','quantity')),
  CONSTRAINT asset_types_return_policy_chk
    CHECK (return_policy IN ('required','optional','non_returnable')),
  CONSTRAINT asset_types_ack_policy_chk
    CHECK (acknowledgement_policy IN ('required','optional','not_required')),
  CONSTRAINT asset_types_type_code_chk
    CHECK (type_code ~ '^[A-Z][A-Z0-9_]{0,39}$'),
  CONSTRAINT asset_types_code_prefix_chk
    CHECK (code_prefix ~ '^[A-Z0-9][A-Z0-9_-]{0,15}$'),
  CONSTRAINT asset_types_revision_chk CHECK (revision > 0),
  CONSTRAINT asset_types_tenant_code_uq UNIQUE (tenant_id, type_code)
);
CREATE UNIQUE INDEX IF NOT EXISTS uq_asset_types_tenant_name_ci
  ON anvatrix.asset_types (tenant_id, lower(name));
CREATE INDEX IF NOT EXISTS ix_asset_types_tenant_active
  ON anvatrix.asset_types (tenant_id, is_active, name, id);

CREATE TABLE IF NOT EXISTS anvatrix.asset_schema_versions (
  id                 UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id          UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  asset_type_id      UUID NOT NULL REFERENCES anvatrix.asset_types(id) ON DELETE CASCADE,
  status             TEXT NOT NULL DEFAULT 'draft',
  version_number     INTEGER,
  revision           INTEGER NOT NULL,
  -- Versioned together with fields: edits to return/ack/tracking policy stay
  -- draft-only until Publish applies this snapshot to the live asset_types row.
  type_config        JSONB NOT NULL DEFAULT '{}'::jsonb,
  change_note        TEXT,
  published_checksum TEXT,
  created_by         UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  published_by       UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  created_at         TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at         TIMESTAMPTZ NOT NULL DEFAULT now(),
  published_at       TIMESTAMPTZ,
  CONSTRAINT asset_schema_versions_status_chk
    CHECK (status IN ('draft','published')),
  CONSTRAINT asset_schema_versions_revision_chk CHECK (revision > 0),
  CONSTRAINT asset_schema_versions_type_config_chk
    CHECK (jsonb_typeof(type_config) = 'object'),
  CONSTRAINT asset_schema_versions_number_chk CHECK (
    (status = 'draft' AND version_number IS NULL AND published_at IS NULL)
    OR
    (status = 'published' AND version_number IS NOT NULL AND version_number > 0
      AND published_at IS NOT NULL)
  )
);
CREATE UNIQUE INDEX IF NOT EXISTS uq_asset_schema_one_draft
  ON anvatrix.asset_schema_versions (tenant_id, asset_type_id)
  WHERE status = 'draft';
CREATE UNIQUE INDEX IF NOT EXISTS uq_asset_schema_published_number
  ON anvatrix.asset_schema_versions (tenant_id, asset_type_id, version_number)
  WHERE status = 'published';
CREATE INDEX IF NOT EXISTS ix_asset_schema_type_status
  ON anvatrix.asset_schema_versions (tenant_id, asset_type_id, status, version_number DESC);

ALTER TABLE anvatrix.asset_types
  DROP CONSTRAINT IF EXISTS asset_types_current_published_version_id_fkey;
ALTER TABLE anvatrix.asset_types
  ADD CONSTRAINT asset_types_current_published_version_id_fkey
  FOREIGN KEY (current_published_version_id)
  REFERENCES anvatrix.asset_schema_versions(id) ON DELETE SET NULL;

CREATE TABLE IF NOT EXISTS anvatrix.asset_field_definitions (
  id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id         UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  schema_version_id UUID NOT NULL REFERENCES anvatrix.asset_schema_versions(id) ON DELETE CASCADE,
  stable_field_id   UUID NOT NULL,
  field_key         TEXT NOT NULL,
  scope             TEXT NOT NULL,
  field_type        TEXT NOT NULL,
  label             TEXT NOT NULL,
  help_text         TEXT,
  placeholder       TEXT,
  validation        JSONB NOT NULL DEFAULT '{}'::jsonb,
  visibility        TEXT NOT NULL DEFAULT 'manager_admin',
  conditional_rule  JSONB,
  employee_input    BOOLEAN NOT NULL DEFAULT FALSE,
  is_active         BOOLEAN NOT NULL DEFAULT TRUE,
  sort_order        INTEGER NOT NULL DEFAULT 0,
  show_in_list      BOOLEAN NOT NULL DEFAULT FALSE,
  is_filterable     BOOLEAN NOT NULL DEFAULT FALSE,
  is_searchable     BOOLEAN NOT NULL DEFAULT FALSE,
  is_exportable     BOOLEAN NOT NULL DEFAULT TRUE,
  created_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT asset_field_scope_chk CHECK (scope IN (
    'asset_details','issue_handover','return_inspection','incident_replacement'
  )),
  CONSTRAINT asset_field_type_chk CHECK (field_type IN (
    'short_text','long_text','integer','decimal','currency_inr','boolean',
    'date','datetime','single_select','multi_select','image','private_document'
  )),
  CONSTRAINT asset_field_visibility_chk CHECK (visibility IN (
    'admin_only','manager_admin','assigned_employee_manager_admin'
  )),
  CONSTRAINT asset_field_key_chk
    CHECK (field_key ~ '^[a-z][a-z0-9_]{0,59}$'),
  CONSTRAINT asset_field_order_chk CHECK (sort_order BETWEEN 0 AND 9999),
  CONSTRAINT asset_field_employee_input_chk
    CHECK (NOT employee_input OR scope <> 'asset_details'),
  CONSTRAINT asset_field_version_stable_uq
    UNIQUE (schema_version_id, stable_field_id),
  CONSTRAINT asset_field_version_key_uq
    UNIQUE (schema_version_id, field_key)
);
CREATE INDEX IF NOT EXISTS ix_asset_fields_version_scope_order
  ON anvatrix.asset_field_definitions
  (tenant_id, schema_version_id, scope, sort_order, id);
CREATE INDEX IF NOT EXISTS ix_asset_fields_stable
  ON anvatrix.asset_field_definitions (tenant_id, stable_field_id, schema_version_id);

CREATE TABLE IF NOT EXISTS anvatrix.asset_field_options (
  id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id           UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  schema_version_id   UUID NOT NULL REFERENCES anvatrix.asset_schema_versions(id) ON DELETE CASCADE,
  field_definition_id UUID NOT NULL REFERENCES anvatrix.asset_field_definitions(id) ON DELETE CASCADE,
  stable_option_id    UUID NOT NULL,
  option_key          TEXT NOT NULL,
  label               TEXT NOT NULL,
  sort_order          INTEGER NOT NULL DEFAULT 0,
  is_active           BOOLEAN NOT NULL DEFAULT TRUE,
  retired_at          TIMESTAMPTZ,
  created_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT asset_option_key_chk
    CHECK (option_key ~ '^[a-z0-9][a-z0-9_-]{0,59}$'),
  CONSTRAINT asset_option_active_retired_chk CHECK (
    (is_active AND retired_at IS NULL) OR (NOT is_active AND retired_at IS NOT NULL)
  ),
  CONSTRAINT asset_option_field_stable_uq
    UNIQUE (field_definition_id, stable_option_id),
  CONSTRAINT asset_option_field_key_uq
    UNIQUE (field_definition_id, option_key)
);
CREATE INDEX IF NOT EXISTS ix_asset_options_version_field
  ON anvatrix.asset_field_options
  (tenant_id, schema_version_id, field_definition_id, sort_order, id);

-- Published schema rows are immutable. The one allowed version UPDATE is the
-- atomic draft -> published transition itself. Cascaded tenant/type deletion is
-- allowed for owner-run tenant purge (pg_trigger_depth > 1).
CREATE OR REPLACE FUNCTION anvatrix.guard_published_asset_schema_version()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF pg_trigger_depth() > 1 THEN
    IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
  END IF;
  IF TG_OP = 'DELETE' AND OLD.status = 'published' THEN
    RAISE EXCEPTION 'published asset schema versions are immutable'
      USING ERRCODE = '55000';
  END IF;
  IF TG_OP = 'UPDATE' AND OLD.status = 'published' THEN
    RAISE EXCEPTION 'published asset schema versions are immutable'
      USING ERRCODE = '55000';
  END IF;
  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS trg_guard_published_asset_schema_version
  ON anvatrix.asset_schema_versions;
CREATE TRIGGER trg_guard_published_asset_schema_version
  BEFORE UPDATE OR DELETE ON anvatrix.asset_schema_versions
  FOR EACH ROW EXECUTE FUNCTION anvatrix.guard_published_asset_schema_version();

CREATE OR REPLACE FUNCTION anvatrix.guard_published_asset_schema_child()
RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
  v_version_id UUID;
  v_status TEXT;
BEGIN
  IF pg_trigger_depth() > 1 THEN
    IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
  END IF;
  v_version_id := CASE WHEN TG_OP = 'DELETE' THEN OLD.schema_version_id ELSE NEW.schema_version_id END;
  SELECT status INTO v_status
    FROM anvatrix.asset_schema_versions WHERE id = v_version_id;
  IF v_status = 'published' THEN
    RAISE EXCEPTION 'published asset schema definitions are immutable'
      USING ERRCODE = '55000';
  END IF;
  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS trg_guard_published_asset_field
  ON anvatrix.asset_field_definitions;
CREATE TRIGGER trg_guard_published_asset_field
  BEFORE INSERT OR UPDATE OR DELETE ON anvatrix.asset_field_definitions
  FOR EACH ROW EXECUTE FUNCTION anvatrix.guard_published_asset_schema_child();
DROP TRIGGER IF EXISTS trg_guard_published_asset_option
  ON anvatrix.asset_field_options;
CREATE TRIGGER trg_guard_published_asset_option
  BEFORE INSERT OR UPDATE OR DELETE ON anvatrix.asset_field_options
  FOR EACH ROW EXECUTE FUNCTION anvatrix.guard_published_asset_schema_child();

CREATE TABLE IF NOT EXISTS anvatrix.asset_records (
  id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id           UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  asset_type_id       UUID NOT NULL REFERENCES anvatrix.asset_types(id) ON DELETE RESTRICT,
  schema_version_id   UUID NOT NULL REFERENCES anvatrix.asset_schema_versions(id) ON DELETE RESTRICT,
  asset_code          TEXT NOT NULL,
  branch_id           UUID REFERENCES anvatrix.branches(id) ON DELETE SET NULL,
  location            TEXT,
  operational_status  TEXT NOT NULL DEFAULT 'available',
  revision            INTEGER NOT NULL DEFAULT 1,
  on_hand_quantity    NUMERIC(14,3) NOT NULL DEFAULT 0,
  import_run_id       UUID REFERENCES anvatrix.import_runs(id) ON DELETE SET NULL,
  created_by          UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  updated_by          UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  created_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  retired_at          TIMESTAMPTZ,
  CONSTRAINT asset_records_status_chk CHECK (operational_status IN (
    'available','partially_assigned','fully_assigned','assigned','return_pending',
    'in_repair','lost','written_off','retired'
  )),
  CONSTRAINT asset_records_quantity_chk CHECK (on_hand_quantity >= 0),
  CONSTRAINT asset_records_revision_chk CHECK (revision > 0),
  CONSTRAINT asset_records_code_uq UNIQUE (tenant_id, asset_code)
);
CREATE INDEX IF NOT EXISTS ix_asset_records_tenant_type_status
  ON anvatrix.asset_records
  (tenant_id, asset_type_id, operational_status, updated_at DESC, id);
CREATE INDEX IF NOT EXISTS ix_asset_records_tenant_branch_status
  ON anvatrix.asset_records
  (tenant_id, branch_id, operational_status, updated_at DESC, id);
CREATE INDEX IF NOT EXISTS ix_asset_records_import_run
  ON anvatrix.asset_records (tenant_id, import_run_id)
  WHERE import_run_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS anvatrix.asset_assignments (
  id                              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id                       UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  asset_record_id                 UUID NOT NULL REFERENCES anvatrix.asset_records(id) ON DELETE RESTRICT,
  schema_version_id               UUID NOT NULL REFERENCES anvatrix.asset_schema_versions(id) ON DELETE RESTRICT,
  employee_id                     UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  employee_code_snapshot          TEXT NOT NULL,
  employee_name_snapshot          TEXT NOT NULL,
  branch_id                       UUID REFERENCES anvatrix.branches(id) ON DELETE SET NULL,
  branch_name_snapshot            TEXT,
  quantity                        NUMERIC(14,3) NOT NULL,
  issue_date                      DATE NOT NULL,
  expected_return_date            DATE,
  acknowledgement_state           TEXT NOT NULL DEFAULT 'pending',
  acknowledged_at                 TIMESTAMPTZ,
  status                          TEXT NOT NULL DEFAULT 'pending_acknowledgement',
  closure_reason                  TEXT,
  closed_at                       TIMESTAMPTZ,
  replaces_assignment_id          UUID REFERENCES anvatrix.asset_assignments(id) ON DELETE SET NULL,
  transferred_from_assignment_id  UUID REFERENCES anvatrix.asset_assignments(id) ON DELETE SET NULL,
  revision                        INTEGER NOT NULL DEFAULT 1,
  serialized_open_guard           UUID,
  created_by                      UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  updated_by                      UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  created_at                      TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at                      TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT asset_assignments_quantity_chk CHECK (quantity > 0),
  CONSTRAINT asset_assignments_ack_chk CHECK (acknowledgement_state IN (
    'pending','acknowledged','disputed','not_required'
  )),
  CONSTRAINT asset_assignments_status_chk CHECK (status IN (
    'pending_acknowledgement','active','return_pending','replacement_pending','closed'
  )),
  CONSTRAINT asset_assignments_closure_chk CHECK (closure_reason IS NULL OR closure_reason IN (
    'returned','replaced','transferred','lost','written_off','waived'
  )),
  CONSTRAINT asset_assignments_closed_coherence_chk CHECK (
    (status = 'closed' AND closure_reason IS NOT NULL AND closed_at IS NOT NULL)
    OR (status <> 'closed' AND closure_reason IS NULL AND closed_at IS NULL)
  ),
  CONSTRAINT asset_assignments_revision_chk CHECK (revision > 0)
);
CREATE INDEX IF NOT EXISTS ix_asset_assignments_tenant_employee_status
  ON anvatrix.asset_assignments (tenant_id, employee_id, status, created_at DESC, id);
CREATE INDEX IF NOT EXISTS ix_asset_assignments_tenant_branch_status
  ON anvatrix.asset_assignments (tenant_id, branch_id, status, created_at DESC, id);
CREATE INDEX IF NOT EXISTS ix_asset_assignments_tenant_asset_history
  ON anvatrix.asset_assignments (tenant_id, asset_record_id, created_at DESC, id);
CREATE UNIQUE INDEX IF NOT EXISTS uq_asset_assignments_serialized_open
  ON anvatrix.asset_assignments (tenant_id, serialized_open_guard)
  WHERE serialized_open_guard IS NOT NULL;

-- A nullable guard populated from the type's tracking mode makes a true partial
-- uniqueness fence possible without incorrectly limiting quantity/SKU records.
CREATE OR REPLACE FUNCTION anvatrix.set_asset_serialized_open_guard()
RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
  v_tracking_mode TEXT;
BEGIN
  IF NEW.status = 'closed' THEN
    NEW.serialized_open_guard := NULL;
    RETURN NEW;
  END IF;
  SELECT t.tracking_mode INTO v_tracking_mode
    FROM anvatrix.asset_records r
    JOIN anvatrix.asset_types t ON t.id = r.asset_type_id AND t.tenant_id = r.tenant_id
   WHERE r.id = NEW.asset_record_id AND r.tenant_id = NEW.tenant_id;
  IF v_tracking_mode IS NULL THEN
    RAISE EXCEPTION 'asset record is outside tenant scope' USING ERRCODE = '23503';
  END IF;
  NEW.serialized_open_guard := CASE
    WHEN v_tracking_mode = 'serialized' THEN NEW.asset_record_id ELSE NULL END;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS trg_set_asset_serialized_open_guard
  ON anvatrix.asset_assignments;
CREATE TRIGGER trg_set_asset_serialized_open_guard
  BEFORE INSERT OR UPDATE OF asset_record_id, status
  ON anvatrix.asset_assignments
  FOR EACH ROW EXECUTE FUNCTION anvatrix.set_asset_serialized_open_guard();

CREATE TABLE IF NOT EXISTS anvatrix.asset_requests (
  id                      UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id               UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  assignment_id           UUID REFERENCES anvatrix.asset_assignments(id) ON DELETE SET NULL,
  asset_record_id         UUID REFERENCES anvatrix.asset_records(id) ON DELETE SET NULL,
  schema_version_id       UUID NOT NULL REFERENCES anvatrix.asset_schema_versions(id) ON DELETE RESTRICT,
  employee_id             UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  employee_code_snapshot  TEXT NOT NULL,
  employee_name_snapshot  TEXT NOT NULL,
  branch_id               UUID REFERENCES anvatrix.branches(id) ON DELETE SET NULL,
  branch_name_snapshot    TEXT,
  request_type            TEXT NOT NULL,
  status                  TEXT NOT NULL DEFAULT 'pending',
  decision_reason         TEXT,
  fulfilment_note         TEXT,
  revision                INTEGER NOT NULL DEFAULT 1,
  created_by              UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  decided_by              UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  fulfilled_by            UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  created_at              TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at              TIMESTAMPTZ NOT NULL DEFAULT now(),
  decided_at              TIMESTAMPTZ,
  fulfilled_at            TIMESTAMPTZ,
  cancelled_at            TIMESTAMPTZ,
  CONSTRAINT asset_requests_target_chk
    CHECK (assignment_id IS NOT NULL OR asset_record_id IS NOT NULL),
  CONSTRAINT asset_requests_type_chk
    CHECK (request_type IN ('return','repair','incident','replacement')),
  CONSTRAINT asset_requests_status_chk
    CHECK (status IN ('pending','approved','rejected','fulfilled','cancelled')),
  CONSTRAINT asset_requests_revision_chk CHECK (revision > 0)
);
CREATE INDEX IF NOT EXISTS ix_asset_requests_tenant_status_type
  ON anvatrix.asset_requests (tenant_id, status, request_type, created_at DESC, id);
CREATE INDEX IF NOT EXISTS ix_asset_requests_tenant_employee
  ON anvatrix.asset_requests (tenant_id, employee_id, created_at DESC, id);
CREATE INDEX IF NOT EXISTS ix_asset_requests_tenant_branch_status
  ON anvatrix.asset_requests (tenant_id, branch_id, status, created_at DESC, id);

CREATE TABLE IF NOT EXISTS anvatrix.asset_stock_movements (
  id                      UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id               UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  asset_record_id         UUID NOT NULL REFERENCES anvatrix.asset_records(id) ON DELETE CASCADE,
  assignment_id           UUID REFERENCES anvatrix.asset_assignments(id) ON DELETE SET NULL,
  movement_type           TEXT NOT NULL,
  quantity_delta          NUMERIC(14,3) NOT NULL,
  balance_after           NUMERIC(14,3) NOT NULL,
  reason                  TEXT,
  related_asset_record_id UUID REFERENCES anvatrix.asset_records(id) ON DELETE SET NULL,
  actor_user_id           UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  created_at              TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT asset_stock_movement_type_chk CHECK (movement_type IN (
    'opening_balance','stock_in','adjustment','issue','return','transfer',
    'write_off','replacement'
  )),
  CONSTRAINT asset_stock_movement_balance_chk CHECK (balance_after >= 0),
  -- Transfer and assigned-item write-off/loss may be custody-only ledger entries:
  -- on-hand was already zero, but the append-only history still needs the event.
  CONSTRAINT asset_stock_movement_delta_chk CHECK (
    quantity_delta <> 0 OR movement_type IN ('transfer','write_off')
  )
);
CREATE INDEX IF NOT EXISTS ix_asset_stock_movements_tenant_asset
  ON anvatrix.asset_stock_movements (tenant_id, asset_record_id, created_at DESC, id);
CREATE INDEX IF NOT EXISTS ix_asset_stock_movements_tenant_assignment
  ON anvatrix.asset_stock_movements (tenant_id, assignment_id, created_at DESC, id)
  WHERE assignment_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS anvatrix.asset_recoveries (
  id                        UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id                 UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  assignment_id             UUID NOT NULL REFERENCES anvatrix.asset_assignments(id) ON DELETE RESTRICT,
  employee_id               UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  user_id                   UUID GENERATED ALWAYS AS (employee_id) STORED,
  employee_code_snapshot    TEXT NOT NULL,
  employee_name_snapshot    TEXT NOT NULL,
  branch_id                 UUID REFERENCES anvatrix.branches(id) ON DELETE SET NULL,
  branch_name_snapshot      TEXT,
  amount                    NUMERIC(15,2) NOT NULL,
  proposed_amount           NUMERIC(15,2) GENERATED ALWAYS AS (amount) STORED,
  outstanding_amount        NUMERIC(15,2) NOT NULL,
  status                    TEXT NOT NULL DEFAULT 'proposed',
  reason                    TEXT NOT NULL,
  employee_response         TEXT,
  employee_response_note    TEXT,
  admin_reason              TEXT,
  revision                  INTEGER NOT NULL DEFAULT 1,
  proposed_by               UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  approved_by               UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  override_by               UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  employee_responded_at     TIMESTAMPTZ,
  employee_acknowledged_at  TIMESTAMPTZ,
  approved_at               TIMESTAMPTZ,
  waived_at                 TIMESTAMPTZ,
  created_at                TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at                TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT asset_recoveries_amount_chk CHECK (
    amount >= 0 AND outstanding_amount >= 0 AND outstanding_amount <= amount
  ),
  CONSTRAINT asset_recoveries_status_chk CHECK (status IN (
    'proposed','acknowledged','disputed','approved','waived',
    'partially_applied','settled','cancelled'
  )),
  CONSTRAINT asset_recoveries_response_chk CHECK (
    employee_response IS NULL OR employee_response IN ('acknowledged','disputed')
  ),
  CONSTRAINT asset_recoveries_approval_chk CHECK (
    status NOT IN ('approved','partially_applied','settled')
    OR employee_response = 'acknowledged'
    OR (override_by IS NOT NULL AND char_length(btrim(COALESCE(admin_reason,''))) > 0)
  ),
  CONSTRAINT asset_recoveries_revision_chk CHECK (revision > 0)
);
CREATE INDEX IF NOT EXISTS ix_asset_recoveries_tenant_employee_status
  ON anvatrix.asset_recoveries (tenant_id, employee_id, status, created_at DESC, id);
CREATE INDEX IF NOT EXISTS ix_asset_recoveries_tenant_assignment
  ON anvatrix.asset_recoveries (tenant_id, assignment_id, created_at DESC, id);
CREATE INDEX IF NOT EXISTS ix_asset_recoveries_clearance
  ON anvatrix.asset_recoveries (tenant_id, employee_id, outstanding_amount, status)
  WHERE outstanding_amount > 0;

CREATE TABLE IF NOT EXISTS anvatrix.asset_recovery_applications (
  id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id           UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  recovery_id         UUID NOT NULL REFERENCES anvatrix.asset_recoveries(id) ON DELETE RESTRICT,
  fnf_settlement_id   UUID REFERENCES anvatrix.fnf_settlements(id) ON DELETE SET NULL,
  amount              NUMERIC(15,2) NOT NULL,
  idempotency_key     TEXT,
  applied_by          UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  applied_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT asset_recovery_applications_amount_chk CHECK (amount > 0),
  CONSTRAINT asset_recovery_application_fnf_uq
    UNIQUE (tenant_id, recovery_id, fnf_settlement_id)
);
CREATE UNIQUE INDEX IF NOT EXISTS uq_asset_recovery_application_without_fnf
  ON anvatrix.asset_recovery_applications (tenant_id, recovery_id)
  WHERE fnf_settlement_id IS NULL;
CREATE UNIQUE INDEX IF NOT EXISTS uq_asset_recovery_application_idempotency
  ON anvatrix.asset_recovery_applications (tenant_id, idempotency_key)
  WHERE idempotency_key IS NOT NULL;
CREATE INDEX IF NOT EXISTS ix_asset_recovery_applications_tenant_recovery
  ON anvatrix.asset_recovery_applications (tenant_id, recovery_id, applied_at DESC, id);

CREATE TABLE IF NOT EXISTS anvatrix.asset_events (
  id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id         UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  asset_type_id     UUID REFERENCES anvatrix.asset_types(id) ON DELETE SET NULL,
  schema_version_id UUID REFERENCES anvatrix.asset_schema_versions(id) ON DELETE SET NULL,
  asset_record_id   UUID REFERENCES anvatrix.asset_records(id) ON DELETE CASCADE,
  assignment_id     UUID REFERENCES anvatrix.asset_assignments(id) ON DELETE SET NULL,
  request_id        UUID REFERENCES anvatrix.asset_requests(id) ON DELETE SET NULL,
  recovery_id       UUID REFERENCES anvatrix.asset_recoveries(id) ON DELETE SET NULL,
  event_type        TEXT NOT NULL,
  actor_user_id     UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  payload           JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT asset_events_target_chk CHECK (
    num_nonnulls(asset_type_id, asset_record_id, assignment_id, request_id, recovery_id) >= 1
  )
);
CREATE INDEX IF NOT EXISTS ix_asset_events_tenant_asset
  ON anvatrix.asset_events (tenant_id, asset_record_id, created_at DESC, id)
  WHERE asset_record_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS ix_asset_events_tenant_assignment
  ON anvatrix.asset_events (tenant_id, assignment_id, created_at DESC, id)
  WHERE assignment_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS ix_asset_events_tenant_created
  ON anvatrix.asset_events (tenant_id, created_at DESC, id);

-- Custody, stock and recovery-application ledgers are append-only. Cascaded
-- owner-run tenant purge / guarded import undo remains possible at trigger depth
-- > 1; request handlers cannot rewrite or erase history directly.
CREATE OR REPLACE FUNCTION anvatrix.guard_asset_append_only_ledger()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF pg_trigger_depth() > 1 THEN
    IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
  END IF;
  -- Guarded import undo sets this transaction-local flag only after proving the
  -- imported assets have no assignment or post-opening movement. It is never a
  -- session-level switch (tenantContext uses set_config(..., true)).
  IF TG_OP = 'DELETE'
     AND current_setting('app.asset_import_undo', true) = 'true' THEN
    RETURN OLD;
  END IF;
  RAISE EXCEPTION '% is append-only', TG_TABLE_NAME USING ERRCODE = '55000';
END;
$$;
DROP TRIGGER IF EXISTS trg_asset_events_append_only ON anvatrix.asset_events;
CREATE TRIGGER trg_asset_events_append_only
  BEFORE UPDATE OR DELETE ON anvatrix.asset_events
  FOR EACH ROW EXECUTE FUNCTION anvatrix.guard_asset_append_only_ledger();
DROP TRIGGER IF EXISTS trg_asset_stock_movements_append_only
  ON anvatrix.asset_stock_movements;
CREATE TRIGGER trg_asset_stock_movements_append_only
  BEFORE UPDATE OR DELETE ON anvatrix.asset_stock_movements
  FOR EACH ROW EXECUTE FUNCTION anvatrix.guard_asset_append_only_ledger();
DROP TRIGGER IF EXISTS trg_asset_recovery_applications_append_only
  ON anvatrix.asset_recovery_applications;
CREATE TRIGGER trg_asset_recovery_applications_append_only
  BEFORE UPDATE OR DELETE ON anvatrix.asset_recovery_applications
  FOR EACH ROW EXECUTE FUNCTION anvatrix.guard_asset_append_only_ledger();

CREATE TABLE IF NOT EXISTS anvatrix.asset_field_values (
  id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id           UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  asset_type_id       UUID NOT NULL REFERENCES anvatrix.asset_types(id) ON DELETE RESTRICT,
  schema_version_id   UUID NOT NULL REFERENCES anvatrix.asset_schema_versions(id) ON DELETE RESTRICT,
  field_definition_id UUID NOT NULL REFERENCES anvatrix.asset_field_definitions(id) ON DELETE RESTRICT,
  stable_field_id     UUID NOT NULL,
  asset_record_id     UUID REFERENCES anvatrix.asset_records(id) ON DELETE CASCADE,
  assignment_id       UUID REFERENCES anvatrix.asset_assignments(id) ON DELETE CASCADE,
  request_id          UUID REFERENCES anvatrix.asset_requests(id) ON DELETE CASCADE,
  event_id            UUID REFERENCES anvatrix.asset_events(id) ON DELETE CASCADE,
  text_value          TEXT,
  numeric_value       NUMERIC(30,10),
  boolean_value       BOOLEAN,
  date_value          DATE,
  timestamp_value     TIMESTAMPTZ,
  option_value_ids    UUID[],
  json_value          JSONB,
  uniqueness_scope    TEXT,
  unique_value_hash   TEXT,
  created_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT asset_field_values_one_owner_chk CHECK (
    num_nonnulls(asset_record_id, assignment_id, request_id, event_id) = 1
  ),
  CONSTRAINT asset_field_values_one_value_chk CHECK (
    num_nonnulls(text_value, numeric_value, boolean_value, date_value,
      timestamp_value, option_value_ids, json_value) = 1
  ),
  CONSTRAINT asset_field_values_unique_scope_chk CHECK (
    (uniqueness_scope IS NULL AND unique_value_hash IS NULL)
    OR (uniqueness_scope IN ('asset_type','company') AND unique_value_hash IS NOT NULL)
  )
);
CREATE UNIQUE INDEX IF NOT EXISTS uq_asset_field_values_asset
  ON anvatrix.asset_field_values (tenant_id, asset_record_id, stable_field_id)
  WHERE asset_record_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS uq_asset_field_values_assignment
  ON anvatrix.asset_field_values (tenant_id, assignment_id, stable_field_id)
  WHERE assignment_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS uq_asset_field_values_request
  ON anvatrix.asset_field_values (tenant_id, request_id, stable_field_id)
  WHERE request_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS uq_asset_field_values_event
  ON anvatrix.asset_field_values (tenant_id, event_id, stable_field_id)
  WHERE event_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS uq_asset_field_values_company_value
  ON anvatrix.asset_field_values (tenant_id, stable_field_id, unique_value_hash)
  WHERE uniqueness_scope = 'company';
CREATE UNIQUE INDEX IF NOT EXISTS uq_asset_field_values_type_value
  ON anvatrix.asset_field_values
  (tenant_id, asset_type_id, stable_field_id, unique_value_hash)
  WHERE uniqueness_scope = 'asset_type';
CREATE INDEX IF NOT EXISTS ix_asset_field_values_text
  ON anvatrix.asset_field_values (tenant_id, stable_field_id, text_value)
  WHERE text_value IS NOT NULL;
CREATE INDEX IF NOT EXISTS ix_asset_field_values_numeric
  ON anvatrix.asset_field_values (tenant_id, stable_field_id, numeric_value)
  WHERE numeric_value IS NOT NULL;
CREATE INDEX IF NOT EXISTS ix_asset_field_values_date
  ON anvatrix.asset_field_values (tenant_id, stable_field_id, date_value)
  WHERE date_value IS NOT NULL;

CREATE TABLE IF NOT EXISTS anvatrix.asset_attachments (
  id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id           UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  field_definition_id UUID REFERENCES anvatrix.asset_field_definitions(id) ON DELETE SET NULL,
  owner_type          TEXT,
  owner_id            UUID,
  r2_key              TEXT NOT NULL,
  file_name           TEXT NOT NULL,
  content_type        TEXT NOT NULL,
  byte_size           BIGINT NOT NULL,
  uploaded_by         UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  status              TEXT NOT NULL DEFAULT 'pending',
  etag                TEXT,
  claimed_at          TIMESTAMPTZ,
  created_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT asset_attachments_owner_chk CHECK (
    (owner_type IS NULL AND owner_id IS NULL)
    OR (owner_type IN ('asset','assignment','request','event') AND owner_id IS NOT NULL)
  ),
  CONSTRAINT asset_attachments_status_chk
    CHECK (status IN ('pending','confirmed','deleted')),
  CONSTRAINT asset_attachments_size_chk CHECK (byte_size > 0),
  CONSTRAINT asset_attachments_claim_chk CHECK (
    (owner_id IS NULL AND claimed_at IS NULL)
    OR (owner_id IS NOT NULL AND claimed_at IS NOT NULL)
  ),
  CONSTRAINT asset_attachments_r2_key_uq UNIQUE (tenant_id, r2_key)
);
CREATE INDEX IF NOT EXISTS ix_asset_attachments_tenant_owner
  ON anvatrix.asset_attachments (tenant_id, owner_type, owner_id, created_at, id)
  WHERE owner_id IS NOT NULL AND status = 'confirmed';
CREATE INDEX IF NOT EXISTS ix_asset_attachments_unclaimed
  ON anvatrix.asset_attachments (tenant_id, uploaded_by, created_at, id)
  WHERE owner_id IS NULL AND status = 'confirmed';

COMMIT;
