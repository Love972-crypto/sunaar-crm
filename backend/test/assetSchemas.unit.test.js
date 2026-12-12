'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const assetSchemas = require('../src/services/assetSchemas');
const assetTypesRouter = require('../src/routes/assetTypes');

const F1 = '11111111-1111-4111-8111-111111111111';
const F2 = '22222222-2222-4222-8222-222222222222';
const F3 = '33333333-3333-4333-8333-333333333333';
const O1 = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const O2 = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const FILE1 = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';

function selectField(overrides = {}) {
  return {
    stable_field_id: F1,
    field_key: 'condition',
    scope: 'incident_replacement',
    field_type: 'single_select',
    label: 'Condition',
    sort_order: 0,
    visibility: 'assigned_employee_manager_admin',
    employee_input: true,
    validation: { required: true },
    options: [
      { stable_option_id: O1, option_key: 'good', label: 'Good', sort_order: 0 },
      { stable_option_id: O2, option_key: 'damaged', label: 'Damaged', sort_order: 1 },
    ],
    ...overrides,
  };
}

function dependentField(overrides = {}) {
  return {
    stable_field_id: F2,
    field_key: 'damage_notes',
    scope: 'incident_replacement',
    field_type: 'long_text',
    label: 'Damage notes',
    sort_order: 1,
    visibility: 'assigned_employee_manager_admin',
    employee_input: true,
    validation: { min_length: 3, max_length: 1000 },
    conditional_rule: {
      show_when: {
        combinator: 'all',
        conditions: [{ field_id: F1, operator: 'equals', value: O2 }],
      },
      require_when: {
        combinator: 'all',
        conditions: [{ field_id: F1, operator: 'equals', value: O2 }],
      },
    },
    ...overrides,
  };
}

function errorCodes(error) {
  return new Set((error.details?.fields || []).map((entry) => entry.code));
}

describe('asset schema definitions', () => {
  it('ships seven explicit starter templates without materialising tenant data', () => {
    const templates = assetSchemas.listStarterTemplates();
    assert.deepEqual(templates.map((item) => item.key), [
      'laptop', 'desktop', 'mobile', 'sim', 'access_card', 'uniform_ppe', 'tools_equipment',
    ]);
    assert.ok(templates.every((item) => item.field_count > 0));
    const laptop = assetSchemas.cloneTemplate('laptop');
    assert.equal(laptop.tracking_mode, 'serialized');
    assert.ok(laptop.fields.some((field) => field.field_key === 'serial_number'));
    assert.throws(
      () => assetSchemas.cloneTemplate('unknown'),
      (error) => error.status === 400 && error.code === 'unknown_starter_template',
    );
  });

  it('accepts earlier same-scope dependencies and gives every field/option a stable UUID', () => {
    const fields = assetSchemas.prepareDraftFields([
      { ...selectField(), stable_field_id: undefined,
        options: selectField().options.map((option) => ({ ...option, stable_option_id: undefined })) },
      { ...dependentField(), stable_field_id: undefined, conditional_rule: null },
    ]);
    assert.equal(fields.length, 2);
    assert.match(fields[0].stable_field_id, /^[0-9a-f-]{36}$/);
    assert.match(fields[0].options[0].stable_option_id, /^[0-9a-f-]{36}$/);

    const conditional = assetSchemas.prepareDraftFields([selectField(), dependentField()]);
    assert.equal(conditional[1].conditional_rule.show_when.conditions[0].field_id, F1);
  });

  it('rejects self, later, cross-scope, hidden and unsupported dependencies', () => {
    const cases = [
      [selectField(), dependentField({
        conditional_rule: { show_when: { combinator: 'all', conditions: [
          { field_id: F2, operator: 'equals', value: 'x' },
        ] } },
      })],
      [selectField({ sort_order: 2 }), dependentField({ sort_order: 1 })],
      [selectField({ scope: 'return_inspection' }), dependentField()],
      [selectField({ visibility: 'admin_only', employee_input: false }), dependentField()],
      [selectField(), dependentField({
        conditional_rule: { show_when: { combinator: 'all', conditions: [
          { field_id: F1, operator: 'greater_than', value: O2 },
        ] } },
      })],
    ];
    const expected = [
      'self_dependency', 'later_field_dependency', 'cross_scope_dependency',
      'hidden_field_dependency', 'operator_not_supported',
    ];
    cases.forEach((fields, index) => {
      assert.throws(
        () => assetSchemas.prepareDraftFields(fields),
        (error) => error.code === 'schema_validation_failed'
          && errorCodes(error).has(expected[index]),
      );
    });
  });

  it('enforces field-type-specific validation and employee-input visibility', () => {
    assert.throws(
      () => assetSchemas.prepareDraftFields([{
        stable_field_id: F1,
        field_key: 'bad', label: 'Bad', scope: 'asset_details', field_type: 'short_text',
        employee_input: true, visibility: 'assigned_employee_manager_admin',
        validation: { min_choices: 2, decimal_precision: 3 },
      }]),
      (error) => {
        const codes = errorCodes(error);
        return codes.has('employee_input_not_allowed')
          && codes.has('choice_count_not_supported')
          && codes.has('precision_not_supported');
      },
    );
    assert.throws(
      () => assetSchemas.prepareDraftFields([{
        ...dependentField(), conditional_rule: null, visibility: 'manager_admin',
      }]),
      (error) => errorCodes(error).has('employee_input_hidden'),
    );
  });

  it('requires published fields/options to be retired and keeps key/type/scope immutable', () => {
    const published = assetSchemas.prepareDraftFields([selectField(), dependentField()]);
    assert.throws(
      () => assetSchemas.prepareDraftFields([selectField()], { publishedFields: published }),
      (error) => errorCodes(error).has('published_field_must_be_retired'),
    );
    assert.throws(
      () => assetSchemas.prepareDraftFields([
        { ...selectField(), field_type: 'multi_select' },
        { ...dependentField(), is_active: false, conditional_rule: null },
      ], { publishedFields: published }),
      (error) => errorCodes(error).has('published_field_type_immutable'),
    );
    assert.throws(
      () => assetSchemas.prepareDraftFields([
        { ...selectField(), options: [selectField().options[0]] },
        dependentField(),
      ], { publishedFields: published }),
      (error) => errorCodes(error).has('published_option_must_be_retired'),
    );
    const retired = assetSchemas.prepareDraftFields([
      {
        ...selectField(),
        options: selectField().options.map((option, index) => ({
          ...option,
          is_active: index === 0,
        })),
      },
      { ...dependentField(), is_active: false, conditional_rule: null },
    ], { publishedFields: published });
    assert.equal(retired[0].options[1].is_active, false);
  });

  it('keeps draft type policy/config separate from the live published type until publish', () => {
    const live = {
      id: F1,
      type_code: 'LAPTOP',
      name: 'Laptop',
      tracking_mode: 'serialized',
      return_policy: 'required',
      code_prefix: 'LAP',
      acknowledgement_policy: 'required',
    };
    const draft = {
      type_config: {
        name: 'Laptop pool',
        tracking_mode: 'serialized',
        return_policy: 'optional',
        code_prefix: 'LP',
        acknowledgement_policy: 'optional',
      },
    };
    const view = assetSchemas._test.typeViewForSchema(live, draft, 'draft');
    assert.equal(view.return_policy, 'optional');
    assert.equal(view.acknowledgement_policy, 'optional');
    assert.equal(view.type_code, 'LAPTOP');
    assert.equal(live.return_policy, 'required', 'live config remains unchanged');
    assert.notEqual(
      assetSchemas.schemaChecksum([], assetSchemas._test.typeConfigFromBasics(live)),
      assetSchemas.schemaChecksum([], draft.type_config),
      'type policy participates in the immutable published checksum',
    );

    const source = fs.readFileSync(path.join(__dirname, '../src/services/assetSchemas.js'), 'utf8');
    const saveDraftBody = source.slice(
      source.indexOf('async function saveDraft'),
      source.indexOf('function stableJson'),
    );
    assert.match(saveDraftBody, /type_config/);
    assert.doesNotMatch(saveDraftBody, /SET name\s*=/,
      'saving a draft must not update live asset_types basics');
  });
});

describe('asset runtime value validation', () => {
  it('evaluates show+require rules after normalising a single-select dependency', () => {
    const fields = assetSchemas.prepareDraftFields([selectField(), dependentField()]);
    const missing = assetSchemas.validateFieldValues({
      fields,
      values: { [F1]: O2 },
      scope: 'incident',
      mode: 'employee',
      actorRole: 'user',
      employeeInput: true,
    });
    assert.equal(missing.ok, false);
    assert.equal(missing.fieldErrors[F2][0].code, 'required');

    const valid = assetSchemas.validateFieldValues({
      fields,
      values: { [F1]: O2, [F2]: 'Screen cracked' },
      scope: 'incident_replacement',
      mode: 'employee',
      actorRole: 'user',
      employeeInput: true,
    });
    assert.equal(valid.ok, true);
    assert.equal(valid.normalized.length, 2);
    assert.deepEqual(valid.normalized[0].value, [O2]);

    const hidden = assetSchemas.validateFieldValues({
      fields,
      values: { [F1]: O1, [F2]: 'Not applicable' },
      scope: 'incident_replacement',
      mode: 'employee',
      actorRole: 'user',
      employeeInput: true,
    });
    assert.equal(hidden.fieldErrors[F2][0].code, 'hidden_by_condition');
  });

  it('rejects unknown, retired, wrong-scope and employee-hidden field IDs', () => {
    const fields = assetSchemas.prepareDraftFields([
      selectField(),
      { ...dependentField(), conditional_rule: null, employee_input: false },
      {
        stable_field_id: F3, field_key: 'admin_note', label: 'Admin note',
        scope: 'incident_replacement', field_type: 'short_text', sort_order: 2,
        visibility: 'admin_only', is_active: false,
      },
    ]);
    const unknown = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
    const result = assetSchemas.validateFieldValues({
      fields,
      values: { [F1]: O1, [F2]: 'x', [F3]: 'x', [unknown]: 'x' },
      scope: 'incident_replacement', actorRole: 'user', employeeInput: true, mode: 'employee',
    });
    assert.equal(result.fieldErrors[unknown][0].code, 'unknown_field');
    assert.equal(result.fieldErrors[F2][0].code, 'field_not_visible');
    assert.equal(result.fieldErrors[F3][0].code, 'retired_field');
  });

  it('normalises every scalar family, canonical INR and import booleans', () => {
    const types = [
      ['short_text', '  ABC-12  ', 'ABC-12'],
      ['long_text', '  notes  ', 'notes'],
      ['integer', '0007', '7'],
      ['decimal', '12.3400', '12.34'],
      ['currency_inr', '42.5', '42.50'],
      ['boolean', 'yes', true],
      ['date', '2026-07-13', '2026-07-13'],
      ['datetime', '2026-07-13T10:00:00+05:30', '2026-07-13T04:30:00.000Z'],
    ];
    const fields = types.map(([type], index) => ({
      stable_field_id: `00000000-0000-4${String(index).padStart(3, '0')}-8000-00000000000${index}`,
      field_key: `field_${index}`, label: `Field ${index}`, scope: 'asset_details',
      field_type: type, sort_order: index,
      validation: type === 'currency_inr' ? { decimal_precision: 2 } : {},
    }));
    const prepared = assetSchemas.prepareDraftFields(fields);
    const values = Object.fromEntries(types.map(([, input], index) => [
      prepared[index].stable_field_id, input,
    ]));
    const result = assetSchemas.validateFieldValues({
      fields: prepared, values, scope: 'asset', mode: 'import', actorRole: 'admin',
    });
    assert.equal(result.ok, true);
    assert.deepEqual(result.normalized.map((item) => item.value), types.map(([, , expected]) => expected));
  });

  it('validates file attachment UUID count in the pure preview path', () => {
    const fields = assetSchemas.prepareDraftFields([{
      stable_field_id: F1, field_key: 'photos', label: 'Photos',
      scope: 'incident_replacement', field_type: 'image', sort_order: 0,
      visibility: 'assigned_employee_manager_admin', employee_input: true,
      validation: { max_files: 1 },
    }]);
    const valid = assetSchemas.validateFieldValues({
      fields, values: { [F1]: FILE1 }, scope: 'incident',
      mode: 'employee', actorRole: 'user', employeeInput: true,
    });
    assert.equal(valid.ok, true);
    assert.deepEqual(valid.normalized[0].value, [FILE1]);
    const invalid = assetSchemas.validateFieldValues({
      fields, values: { [F1]: ['not-a-uuid'] }, scope: 'incident',
      mode: 'employee', actorRole: 'user', employeeInput: true,
    });
    assert.equal(invalid.fieldErrors[F1][0].code, 'invalid_attachment');
  });

  it('allows an unclaimed attachment to be consumed only by its uploader', async () => {
    const normalized = [{
      fieldType: 'image',
      value: [FILE1],
      fieldDefinitionId: F1,
      fieldId: F2,
      validation: {},
    }];
    const attachment = {
      id: FILE1,
      field_definition_id: F1,
      content_type: 'image/png',
      byte_size: 128,
      status: 'confirmed',
      owner_type: null,
      owner_id: null,
      claimed_at: null,
      uploaded_by: F3,
    };
    const calls = [];
    const db = {
      async query(sql, params) {
        calls.push({ sql, params });
        return { rows: [attachment] };
      },
    };

    const otherActorErrors = {};
    await assetSchemas._test.validateRuntimeAttachments(
      db, F1, normalized, otherActorErrors, null, null, F2,
    );
    assert.equal(otherActorErrors[F2][0].code, 'attachment_unavailable');
    assert.match(calls[0].sql, /uploaded_by/);

    const uploaderErrors = {};
    await assetSchemas._test.validateRuntimeAttachments(
      db, F1, normalized, uploaderErrors, null, null, F3,
    );
    assert.deepEqual(uploaderErrors, {});

    const existingOwnerErrors = {};
    const ownerDb = {
      async query() {
        return { rows: [{
          ...attachment,
          owner_type: 'asset',
          owner_id: O1,
          claimed_at: new Date(),
        }] };
      },
    };
    await assetSchemas._test.validateRuntimeAttachments(
      ownerDb, F1, normalized, existingOwnerErrors, 'asset', O1, F2,
    );
    assert.deepEqual(existingOwnerErrors, {});
  });

  it('enforces uploader ownership again in the atomic attachment claim update', async () => {
    const values = [{
      fieldType: 'image',
      value: [FILE1],
      fieldDefinitionId: F1,
      fieldId: F2,
    }];
    const calls = [];
    const db = {
      async query(sql, params) {
        calls.push({ sql, params });
        return { rows: [{ id: FILE1 }] };
      },
    };
    await assetSchemas._test.claimRuntimeAttachments(db, F1, 'asset', O1, values, F3);
    assert.match(calls[0].sql, /uploaded_by = \$6/);
    assert.deepEqual(calls[0].params, [F1, [FILE1], F1, 'asset', O1, F3]);

    await assert.rejects(
      () => assetSchemas._test.claimRuntimeAttachments({
        query: async () => ({ rows: [] }),
      }, F1, 'asset', O1, values, F2),
      (error) => error.code === 'attachment_claim_conflict' && error.status === 409,
    );
  });

  it('distinguishes an explicit optional clear from an omitted value', async () => {
    const fields = assetSchemas.prepareDraftFields([{
      ...dependentField(),
      conditional_rule: null,
      validation: {},
    }]);
    const cleared = assetSchemas.validateFieldValues({
      fields,
      values: { [F2]: '   ' },
      scope: 'incident_replacement',
      actorRole: 'admin',
    });
    assert.equal(cleared.ok, true);
    assert.deepEqual(cleared.normalized, []);
    assert.deepEqual(cleared.clearFieldIds, [F2]);

    const omitted = assetSchemas.validateFieldValues({
      fields,
      values: {},
      scope: 'incident_replacement',
      actorRole: 'admin',
    });
    assert.deepEqual(omitted.clearFieldIds, []);

    const required = assetSchemas.validateFieldValues({
      fields: fields.map((field) => ({ ...field, validation: { required: true } })),
      values: { [F2]: null },
      scope: 'incident_replacement',
      actorRole: 'admin',
    });
    assert.equal(required.fieldErrors[F2][0].code, 'required');
    assert.deepEqual(required.clearFieldIds, []);

    const values = [];
    Object.defineProperty(values, 'clearFieldIds', { value: [F2] });
    const calls = [];
    const db = {
      async query(sql, params) {
        calls.push({ sql, params });
        return { rows: [] };
      },
    };
    const persisted = await assetSchemas.persistRuntimeValues(db, {
      tenantId: F3,
      ownerType: 'asset',
      ownerId: F1,
      values,
    });
    assert.deepEqual(persisted, { count: 0, cleared: 1 });
    assert.equal(calls.length, 1);
    assert.match(calls[0].sql, /^\s*DELETE FROM anvatrix\.asset_field_values/);
    assert.deepEqual(calls[0].params[2], [F2]);
  });

  it('loads only role-visible fields from a frozen published schema version', async () => {
    function frozenSchemaDb(status = 'published') {
      return {
        async query(sql) {
          if (sql.includes('FROM anvatrix.asset_schema_versions v')) {
            return { rows: [{
              id: F1,
              tenant_id: F2,
              asset_type_id: F3,
              status,
              version_number: 1,
              revision: 1,
            }] };
          }
          if (sql.includes('FROM anvatrix.asset_field_definitions')) {
            return { rows: [
              {
                id: F1, stable_field_id: F1, field_key: 'secret',
                scope: 'asset_details', field_type: 'short_text', label: 'Secret',
                visibility: 'admin_only', employee_input: false, is_active: true, sort_order: 0,
              },
              {
                id: F2, stable_field_id: F2, field_key: 'inspection',
                scope: 'return_inspection', field_type: 'short_text', label: 'Inspection',
                visibility: 'manager_admin', employee_input: false, is_active: true, sort_order: 0,
              },
              {
                id: F3, stable_field_id: F3, field_key: 'employee_note',
                scope: 'incident_replacement', field_type: 'long_text', label: 'Employee note',
                visibility: 'assigned_employee_manager_admin', employee_input: true,
                is_active: true, sort_order: 0,
              },
            ] };
          }
          if (sql.includes('FROM anvatrix.asset_field_options')) return { rows: [] };
          throw new Error(`Unexpected query: ${sql}`);
        },
      };
    }

    const admin = await assetSchemas.getSchemaByVersion(
      frozenSchemaDb(), F2, F1, 'admin',
    );
    assert.deepEqual(admin.fields.map((field) => field.stable_field_id), [F1, F2, F3]);

    const manager = await assetSchemas.getSchemaByVersion(
      frozenSchemaDb(), F2, F1, 'manager',
    );
    assert.deepEqual(manager.fields.map((field) => field.stable_field_id), [F2, F3]);

    const employeeInput = await assetSchemas.getSchemaByVersion(
      frozenSchemaDb(), F2, F1, 'user',
      { scope: 'incident', inputOnly: true },
    );
    assert.deepEqual(employeeInput.fields.map((field) => field.stable_field_id), [F3]);

    const draft = await assetSchemas.getSchemaByVersion(
      frozenSchemaDb('draft'), F2, F1, 'admin',
    );
    assert.equal(draft, null);
  });
});

describe('asset-types HTTP contracts and migration inventory', () => {
  it('keeps exact 50-row pagination and optimistic publish/draft inputs', () => {
    const list = assetTypesRouter._test.listSchema.parse({});
    assert.deepEqual(list, { page: 1, limit: 50 });
    assert.equal(assetTypesRouter._test.createSchema.safeParse({ starter_template: 'laptop' }).success, true);
    assert.equal(assetTypesRouter._test.createSchema.safeParse({ name: 'Incomplete' }).success, false);
    assert.equal(assetTypesRouter._test.publishSchemaInput.safeParse({ expected_revision: 2 }).success, true);
    assert.equal(assetTypesRouter._test.publishSchemaInput.safeParse({}).success, false);
    assert.equal(assetTypesRouter._test.draftSchema.safeParse({
      expected_revision: 2,
      fields: [],
    }).success, true);
  });

  it('migration declares every tenant table, immutable ledgers, import metadata and serialized guard', () => {
    const sql = fs.readFileSync(path.join(__dirname, '../db/migrate-asset-management.sql'), 'utf8');
    const tables = [
      'asset_types', 'asset_schema_versions', 'asset_field_definitions', 'asset_field_options',
      'asset_records', 'asset_field_values', 'asset_stock_movements', 'asset_assignments',
      'asset_requests', 'asset_events', 'asset_attachments', 'asset_recoveries',
      'asset_recovery_applications',
    ];
    for (const table of tables) {
      assert.match(sql, new RegExp(`CREATE TABLE IF NOT EXISTS anvatrix\\.${table}\\b`));
    }
    assert.match(sql, /ADD COLUMN IF NOT EXISTS metadata JSONB/);
    assert.match(sql, /ADD COLUMN IF NOT EXISTS run_type TEXT/);
    assert.match(sql, /type_config\s+JSONB NOT NULL/);
    assert.match(sql, /uq_asset_assignments_serialized_open/);
    assert.match(sql, /trg_guard_published_asset_schema_version/);
    assert.match(sql, /trg_asset_events_append_only/);
    assert.match(sql, /trg_asset_stock_movements_append_only/);
    assert.match(sql, /trg_asset_recovery_applications_append_only/);
    assert.match(sql, /quantity_delta <> 0 OR movement_type IN \('transfer','write_off'\)/);
  });
});
