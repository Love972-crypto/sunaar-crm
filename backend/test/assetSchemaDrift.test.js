'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const assets = require('../src/services/assets');
const assetSchemas = require('../src/services/assetSchemas');
const assetsRoute = require('../src/routes/assets');
const assignmentsRoute = require('../src/routes/assetAssignments');
const requestsRoute = require('../src/routes/assetRequests');

const TENANT = '10000000-0000-4000-8000-000000000001';
const USER = '10000000-0000-4000-8000-000000000002';
const TYPE = '10000000-0000-4000-8000-000000000003';
const ASSET = '10000000-0000-4000-8000-000000000004';
const NEW_ASSET = '10000000-0000-4000-8000-000000000005';
const ASSIGNMENT = '10000000-0000-4000-8000-000000000006';
const FIELD = '10000000-0000-4000-8000-000000000007';
const CURRENT_SCHEMA = '20000000-0000-4000-8000-000000000001';
const FROZEN_SCHEMA = '20000000-0000-4000-8000-000000000002';
const STALE_SCHEMA = '20000000-0000-4000-8000-000000000003';

const auth = Object.freeze({
  tenantId: TENANT,
  userId: USER,
  branchId: null,
  role: 'admin',
});

function captureDb(resolve) {
  const calls = [];
  return {
    calls,
    async query(sql, params) {
      calls.push({ sql, params });
      if (/^\s*(SAVEPOINT|ROLLBACK TO SAVEPOINT|RELEASE SAVEPOINT)\b/i.test(sql)) {
        return { rows: [] };
      }
      return resolve(sql, params);
    },
  };
}

function assertNoDataMutation(db) {
  const writes = db.calls.filter(({ sql }) => /^\s*(INSERT|UPDATE|DELETE)\b/i.test(sql));
  assert.deepEqual(writes, []);
  assert.match(db.calls.at(-1).sql, /^ROLLBACK TO SAVEPOINT\b/);
}

function assignmentRow(overrides = {}) {
  return {
    id: ASSIGNMENT,
    tenant_id: TENANT,
    asset_record_id: ASSET,
    asset_type_id: TYPE,
    schema_version_id: FROZEN_SCHEMA,
    asset_schema_version_id: FROZEN_SCHEMA,
    current_published_version_id: CURRENT_SCHEMA,
    employee_id: USER,
    employee_code_snapshot: 'EMP-1',
    employee_name_snapshot: 'Employee',
    branch_id: null,
    branch_name_snapshot: null,
    revision: 1,
    asset_revision: 1,
    quantity: '1',
    on_hand_quantity: '0',
    status: 'active',
    tracking_mode: 'serialized',
    acknowledgement_policy: 'required',
    ...overrides,
  };
}

function assetRow(id, schemaVersionId, overrides = {}) {
  return {
    id,
    tenant_id: TENANT,
    asset_type_id: TYPE,
    schema_version_id: schemaVersionId,
    current_published_version_id: CURRENT_SCHEMA,
    revision: 1,
    retired_at: null,
    tracking_mode: 'serialized',
    return_policy: 'required',
    acknowledgement_policy: 'required',
    on_hand_quantity: id === NEW_ASSET ? '1' : '0',
    operational_status: id === NEW_ASSET ? 'available' : 'assigned',
    ...overrides,
  };
}

describe('runtime schema-version request contracts', () => {
  it('requires the rendered version whenever asset master fields are submitted', () => {
    const create = { asset_type_id: TYPE, field_values: {} };
    assert.equal(assetsRoute.__assetTest.createSchema.safeParse(create).success, false);
    assert.equal(assetsRoute.__assetTest.createSchema.safeParse({
      ...create, schema_version_id: CURRENT_SCHEMA,
    }).success, true);

    const patch = { expected_revision: 1, field_values: { [FIELD]: 'ABC' } };
    assert.equal(assetsRoute.__assetTest.patchSchema.safeParse(patch).success, false);
    assert.equal(assetsRoute.__assetTest.patchSchema.safeParse({
      ...patch, schema_version_id: CURRENT_SCHEMA,
    }).success, true);
    assert.equal(assetsRoute.__assetTest.patchSchema.safeParse({
      expected_revision: 1, location: 'Store room',
    }).success, true, 'metadata-only edits do not pretend to render a schema');
  });

  it('requires a per-line rendered version for issue custom fields', () => {
    const batch = {
      employee_id: USER,
      issue_date: '2026-07-13',
      lines: [{ asset_record_id: ASSET, expected_revision: 1, field_values: {} }],
    };
    assert.equal(assignmentsRoute.__assetTest.batchSchema.safeParse(batch).success, false);
    assert.equal(assignmentsRoute.__assetTest.batchSchema.safeParse({
      ...batch,
      lines: [{ ...batch.lines[0], schema_version_id: CURRENT_SCHEMA }],
    }).success, true);
  });

  it('uses the frozen assignment version key for requests and direct returns', () => {
    const request = {
      assignment_id: ASSIGNMENT,
      expected_assignment_revision: 1,
      request_type: 'return',
      field_values: {},
    };
    assert.equal(requestsRoute.__assetTest.createSchema.safeParse(request).success, false);
    assert.equal(requestsRoute.__assetTest.createSchema.safeParse({
      ...request, schema_version_id: FROZEN_SCHEMA,
    }).success, true);
    assert.equal(requestsRoute.__assetTest.createSchema.safeParse({
      assignment_id: ASSIGNMENT,
      expected_assignment_revision: 1,
      request_type: 'return',
    }).success, true, 'a historical flow with no configured inputs remains valid');

    const returned = {
      expected_revision: 1,
      expected_asset_revision: 1,
      outcome: 'lost',
      field_values: {},
    };
    assert.equal(assignmentsRoute.__assetTest.returnSchema.safeParse(returned).success, false);
    assert.equal(assignmentsRoute.__assetTest.returnSchema.safeParse({
      ...returned, schema_version_id: FROZEN_SCHEMA,
    }).success, true);
    assert.equal(assignmentsRoute.__assetTest.returnSchema.safeParse({
      expected_revision: 1,
      expected_asset_revision: 1,
      outcome: 'lost',
    }).success, true);
  });

  it('requires separate old-return and new-replacement renderer versions', () => {
    const replacement = {
      old_asset_record_id: ASSET,
      new_asset_record_id: NEW_ASSET,
      expected_revision: 1,
      expected_old_asset_revision: 1,
      expected_new_asset_revision: 1,
      old_item_outcome: 'lost',
      return_field_values: {},
      replacement_field_values: {},
    };
    assert.equal(assignmentsRoute.__assetTest.replaceSchema.safeParse(replacement).success, false);
    assert.equal(assignmentsRoute.__assetTest.replaceSchema.safeParse({
      ...replacement,
      return_schema_version_id: FROZEN_SCHEMA,
    }).success, false);
    assert.equal(assignmentsRoute.__assetTest.replaceSchema.safeParse({
      ...replacement,
      return_schema_version_id: FROZEN_SCHEMA,
      replacement_schema_version_id: CURRENT_SCHEMA,
    }).success, true);
  });
});

describe('runtime schema conflict guards', () => {
  it('returns a stable 409 conflict payload and supports a non-schema fallback', () => {
    assert.equal(assets.assertRenderedSchemaVersion({}, {
      expected: CURRENT_SCHEMA,
      fallback: FROZEN_SCHEMA,
    }), FROZEN_SCHEMA);
    assert.throws(
      () => assets.assertRenderedSchemaVersion({ field_values: {} }, {
        expected: CURRENT_SCHEMA,
      }),
      (error) => error.status === 400 && error.code === 'schema_version_id_required',
    );
    assert.throws(
      () => assets.assertRenderedSchemaVersion({
        schema_version_id: STALE_SCHEMA,
        field_values: { [FIELD]: 'keep me in the client' },
      }, {
        expected: CURRENT_SCHEMA,
        context: 'asset_details',
      }),
      (error) => error.status === 409
        && error.code === 'schema_version_conflict'
        && error.details.schema_version_id === STALE_SCHEMA
        && error.details.expected_schema_version_id === CURRENT_SCHEMA
        && error.details.schema_context === 'asset_details',
    );
  });

  it('rejects stale asset create/edit versions before any data mutation', async () => {
    const createDb = captureDb(async (sql) => {
      if (sql.includes('FROM anvatrix.asset_types')) {
        return { rows: [{
          id: TYPE,
          is_active: true,
          tracking_mode: 'serialized',
          current_published_version_id: CURRENT_SCHEMA,
        }] };
      }
      throw new Error(`Unexpected query: ${sql}`);
    });
    await assert.rejects(
      () => assets.createAsset(createDb, auth, {
        asset_type_id: TYPE,
        schema_version_id: STALE_SCHEMA,
        field_values: {},
      }),
      (error) => error.status === 409 && error.code === 'schema_version_conflict',
    );
    assertNoDataMutation(createDb);

    const patchDb = captureDb(async (sql) => {
      if (sql.includes('FROM anvatrix.asset_records ar')) {
        return { rows: [assetRow(ASSET, FROZEN_SCHEMA)] };
      }
      throw new Error(`Unexpected query: ${sql}`);
    });
    await assert.rejects(
      () => assets.patchAsset(patchDb, auth, ASSET, {
        expected_revision: 1,
        schema_version_id: STALE_SCHEMA,
        field_values: {},
      }),
      (error) => error.status === 409 && error.code === 'schema_version_conflict',
    );
    assert.match(
      patchDb.calls.find(({ sql }) => sql.includes('FROM anvatrix.asset_records ar')).sql,
      /FOR UPDATE OF ar, at/,
    );
    assertNoDataMutation(patchDb);
  });

  it('rejects a stale per-line issue version before creating custody or stock rows', async () => {
    const db = captureDb(async (sql) => {
      if (sql.includes('FROM anvatrix.asset_records ar')) {
        return { rows: [assetRow(ASSET, FROZEN_SCHEMA)] };
      }
      if (sql.includes('FROM anvatrix.users u')) {
        return { rows: [{
          id: USER, name: 'Employee', emp_code: 'EMP-1', branch_id: null, branch_name: null,
        }] };
      }
      throw new Error(`Unexpected query: ${sql}`);
    });
    await assert.rejects(
      () => assets.issueBatch(db, auth, {
        employee_id: USER,
        issue_date: '2026-07-13',
        lines: [{
          asset_record_id: ASSET,
          expected_revision: 1,
          schema_version_id: STALE_SCHEMA,
          field_values: {},
        }],
      }),
      (error) => error.status === 409
        && error.code === 'schema_version_conflict'
        && error.details.asset_id === ASSET,
    );
    assert.match(
      db.calls.find(({ sql }) => sql.includes('FROM anvatrix.asset_records ar')).sql,
      /FOR UPDATE OF ar, at/,
    );
    assertNoDataMutation(db);
  });

  it('rejects stale frozen request/return versions before lifecycle writes', async () => {
    for (const operation of ['request', 'return']) {
      const db = captureDb(async (sql) => {
        if (sql.includes('FROM anvatrix.asset_assignments aa')) {
          return { rows: [assignmentRow()] };
        }
        throw new Error(`Unexpected query: ${sql}`);
      });
      const invoke = operation === 'request'
        ? () => assets.createRequest(db, auth, {
          assignment_id: ASSIGNMENT,
          expected_assignment_revision: 1,
          request_type: 'return',
          schema_version_id: STALE_SCHEMA,
          field_values: {},
        })
        : () => assets.returnAssignment(db, auth, ASSIGNMENT, {
          expected_revision: 1,
          expected_asset_revision: 1,
          outcome: 'lost',
          schema_version_id: STALE_SCHEMA,
          field_values: {},
        });
      // eslint-disable-next-line no-await-in-loop
      await assert.rejects(
        invoke,
        (error) => error.status === 409
          && error.code === 'schema_version_conflict'
          && error.details.expected_schema_version_id === FROZEN_SCHEMA,
      );
      assertNoDataMutation(db);
    }
  });

  it('guards both replacement schema contexts before closing the old assignment', async () => {
    const staleReturnDb = captureDb(async (sql) => {
      if (sql.includes('FROM anvatrix.asset_assignments aa')) {
        return { rows: [assignmentRow()] };
      }
      throw new Error(`Unexpected query: ${sql}`);
    });
    await assert.rejects(
      () => assets.replaceAssignment(staleReturnDb, auth, ASSIGNMENT, {
        old_asset_record_id: ASSET,
        new_asset_record_id: NEW_ASSET,
        expected_revision: 1,
        expected_old_asset_revision: 1,
        expected_new_asset_revision: 1,
        old_item_outcome: 'lost',
        return_schema_version_id: STALE_SCHEMA,
        return_field_values: {},
      }),
      (error) => error.status === 409
        && error.code === 'schema_version_conflict'
        && error.details.schema_context === 'return_inspection',
    );
    assertNoDataMutation(staleReturnDb);

    const staleReplacementDb = captureDb(async (sql) => {
      if (sql.includes('FROM anvatrix.asset_assignments aa')) {
        return { rows: [assignmentRow()] };
      }
      if (sql.includes('FROM anvatrix.asset_records ar')) {
        return { rows: [
          assetRow(ASSET, FROZEN_SCHEMA),
          assetRow(NEW_ASSET, FROZEN_SCHEMA),
        ] };
      }
      throw new Error(`Unexpected query: ${sql}`);
    });
    await assert.rejects(
      () => assets.replaceAssignment(staleReplacementDb, auth, ASSIGNMENT, {
        old_asset_record_id: ASSET,
        new_asset_record_id: NEW_ASSET,
        expected_revision: 1,
        expected_old_asset_revision: 1,
        expected_new_asset_revision: 1,
        old_item_outcome: 'lost',
        return_schema_version_id: FROZEN_SCHEMA,
        return_field_values: {},
        replacement_schema_version_id: STALE_SCHEMA,
        replacement_field_values: {},
      }),
      (error) => error.status === 409
        && error.code === 'schema_version_conflict'
        && error.details.schema_context === 'incident_replacement',
    );
    assert.match(
      staleReplacementDb.calls
        .find(({ sql }) => sql.includes('FROM anvatrix.asset_records ar')).sql,
      /FOR UPDATE OF ar, at/,
    );
    assertNoDataMutation(staleReplacementDb);
  });

  it('allows frozen published schemas for historical return and incident scopes', async () => {
    function frozenDb() {
      return {
        async query(sql) {
          if (sql.includes('JOIN anvatrix.asset_types t')) {
            return { rows: [{
              id: FROZEN_SCHEMA,
              status: 'published',
              asset_type_id: TYPE,
              current_published_version_id: CURRENT_SCHEMA,
            }] };
          }
          if (sql.includes('FROM anvatrix.asset_schema_versions v')) {
            return { rows: [{
              id: FROZEN_SCHEMA,
              tenant_id: TENANT,
              asset_type_id: TYPE,
              status: 'published',
              version_number: 1,
              revision: 1,
            }] };
          }
          if (sql.includes('FROM anvatrix.asset_field_definitions')) return { rows: [] };
          if (sql.includes('FROM anvatrix.asset_field_options')) return { rows: [] };
          throw new Error(`Unexpected query: ${sql}`);
        },
      };
    }
    const returned = await assetSchemas.validateRuntimeValues(frozenDb(), {
      tenantId: TENANT,
      assetTypeId: TYPE,
      schemaVersionId: FROZEN_SCHEMA,
      scope: 'return_inspection',
      values: {},
    });
    assert.equal(returned.length, 0);
    const incident = await assetSchemas.validateRuntimeValues(frozenDb(), {
      tenantId: TENANT,
      assetTypeId: TYPE,
      schemaVersionId: FROZEN_SCHEMA,
      scope: 'incident_replacement',
      values: {},
    });
    assert.equal(incident.length, 0);
    await assert.rejects(
      () => assetSchemas.validateRuntimeValues(frozenDb(), {
        tenantId: TENANT,
        assetTypeId: TYPE,
        schemaVersionId: FROZEN_SCHEMA,
        scope: 'issue_handover',
        values: {},
      }),
      (error) => error.status === 409 && error.code === 'schema_version_conflict',
    );
  });
});
