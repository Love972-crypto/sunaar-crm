'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const domain = require('../src/services/assets');

describe('asset domain pure invariants', () => {
  it('normalizes stock quantities to three decimals and rejects invalid values', () => {
    assert.equal(domain.quantity('2.125'), 2.125);
    assert.equal(domain.quantity(0, { allowZero: true }), 0);
    assert.throws(() => domain.quantity(0), (error) => {
      assert.equal(error.code, 'invalid_quantity');
      assert.equal(error.status, 422);
      return true;
    });
    assert.throws(() => domain.quantity(1.0009), (error) => {
      assert.equal(error.code, 'quantity_precision_exceeded');
      return true;
    });
  });

  it('keeps recovery money canonical at two decimals', () => {
    assert.equal(domain.money('99.9'), '99.90');
    assert.equal(domain.money(100.005), '100.01');
    assert.throws(() => domain.money(0), /invalid_amount/);
    assert.throws(() => domain.money(-10), /invalid_amount/);
  });

  it('returns explicit optimistic concurrency errors', () => {
    assert.doesNotThrow(() => domain.assertExpectedRevision(4, 4, 'asset_revision_conflict'));
    assert.throws(
      () => domain.assertExpectedRevision(5, 4, 'asset_revision_conflict'),
      (error) => {
        assert.equal(error.status, 409);
        assert.equal(error.code, 'asset_revision_conflict');
        assert.deepEqual(error.details, { expected_revision: 4, current_revision: 5 });
        return true;
      },
    );
    assert.throws(
      () => domain.assertExpectedRevision(1, undefined, 'asset_revision_conflict'),
      (error) => error.status === 400 && error.code === 'expected_revision_required',
    );
  });

  it('derives acknowledgement and assignment state from type policy', () => {
    assert.equal(domain.assignmentStatusAfterIssue('required'), 'pending_acknowledgement');
    assert.equal(domain.acknowledgementStateAfterIssue('required'), 'pending');
    assert.equal(domain.assignmentStatusAfterIssue('optional'), 'active');
    assert.equal(domain.acknowledgementStateAfterIssue('not_required'), 'not_required');
  });

  it('derives inventory availability without overriding terminal operational states', () => {
    assert.equal(domain.operationalStatus('serialized', 1, 'assigned', false), 'available');
    assert.equal(domain.operationalStatus('serialized', 0, 'available', true), 'assigned');
    assert.equal(domain.operationalStatus('quantity', 4, 'available', true), 'partially_assigned');
    assert.equal(domain.operationalStatus('quantity', 0, 'available', true), 'fully_assigned');
    assert.equal(domain.operationalStatus('serialized', 1, 'lost', false), 'lost');
  });

  it('maps requests to their versioned lifecycle field scope', () => {
    assert.equal(domain.lifecycleScopeForRequest('incident'), 'incident_replacement');
    assert.equal(domain.lifecycleScopeForRequest('replacement'), 'incident_replacement');
    assert.equal(domain.lifecycleScopeForRequest('return'), 'return_inspection');
    assert.equal(domain.lifecycleScopeForRequest('repair'), 'return_inspection');
  });

  it('requires employee acknowledgement unless a super-admin documents an override', () => {
    assert.equal(domain.recoveryApprovalMode('admin', 'acknowledged', 'approve'), false);
    assert.throws(
      () => domain.recoveryApprovalMode('admin', 'disputed', 'approve', 'reviewed'),
      (error) => error.status === 409 && error.code === 'employee_acknowledgement_required',
    );
    assert.throws(
      () => domain.recoveryApprovalMode('super_admin', 'disputed', 'approve'),
      (error) => error.status === 422 && error.code === 'override_reason_required',
    );
    assert.equal(
      domain.recoveryApprovalMode('super_admin', 'disputed', 'approve', 'Evidence reviewed'),
      true,
    );
  });

  it('requires a documented admin reason when custody is waived to the employee', () => {
    assert.doesNotThrow(() => domain.assertWaiverReason('returned_to_stock'));
    assert.doesNotThrow(() => domain.assertWaiverReason('employee_keeps', 'Approved waiver'));
    assert.throws(
      () => domain.assertWaiverReason('employee_keeps'),
      (error) => error.status === 422 && error.code === 'waiver_reason_required',
    );
    assert.throws(
      () => domain.assertWaiverReason('employee_keeps', 'x'),
      (error) => error.status === 422 && error.code === 'waiver_reason_required',
    );
  });
});

describe('asset transaction savepoint', () => {
  it('releases after a successful atomic operation', async () => {
    const sql = [];
    const db = { query: async (statement) => { sql.push(statement); return { rows: [] }; } };
    const result = await domain.withSavepoint(db, 'batch issue', async () => 'ok');
    assert.equal(result, 'ok');
    assert.deepEqual(sql, ['SAVEPOINT batch_issue', 'RELEASE SAVEPOINT batch_issue']);
  });

  it('rolls back the complete operation before surfacing a 4xx domain error', async () => {
    const sql = [];
    const db = { query: async (statement) => { sql.push(statement); return { rows: [] }; } };
    const conflict = new domain.AssetDomainError(409, 'insufficient_stock');
    await assert.rejects(
      domain.withSavepoint(db, 'replacement', async () => { throw conflict; }),
      (error) => error === conflict,
    );
    assert.deepEqual(sql, ['SAVEPOINT replacement', 'ROLLBACK TO SAVEPOINT replacement']);
  });
});

describe('asset list scope SQL', () => {
  function captureDb() {
    const calls = [];
    return {
      calls,
      query: async (sql, params) => {
        calls.push({ sql, params });
        return { rows: /count\(\*\)/i.test(sql) ? [{ total: 0 }] : [] };
      },
    };
  }

  const manager = {
    tenantId: '00000000-0000-4000-8000-000000000001',
    userId: '00000000-0000-4000-8000-000000000002',
    branchId: '00000000-0000-4000-8000-000000000003',
    role: 'manager',
  };

  it('uses the assignment alias for manager branch-scoped custody rows', async () => {
    const db = captureDb();
    await domain.listAssignments(db, manager, { page: 1, limit: 50 });
    assert.equal(db.calls.length, 2);
    assert.ok(db.calls.every((call) => call.sql.includes('aa.branch_id')));
    assert.ok(db.calls.every((call) => !call.sql.includes('rq.branch_id')));
  });

  it('uses request branch snapshots for the manager request queue', async () => {
    const db = captureDb();
    await domain.listRequests(db, manager, { page: 1, limit: 50 });
    assert.equal(db.calls.length, 2);
    assert.ok(db.calls.every((call) => call.sql.includes('rq.branch_id')));
  });

  it('applies the assignment asset-type filter to both the list and exact count', async () => {
    const db = captureDb();
    const assetTypeId = '00000000-0000-4000-8000-000000000004';
    await domain.listAssignments(db, manager, {
      page: 1, limit: 50, asset_type_id: assetTypeId,
    });
    assert.equal(db.calls.length, 2);
    assert.ok(db.calls.every((call) => call.sql.includes('ar.asset_type_id')));
    assert.ok(db.calls.every((call) => call.params.includes(assetTypeId)));
  });

  it('redacts manager recovery money and reason fields at the SELECT boundary', async () => {
    const db = captureDb();
    await domain.listRecoveries(db, manager, { page: 1, limit: 50 });
    const listSql = db.calls.find((call) => !/count\(\*\)/i.test(call.sql)).sql;
    assert.ok(listSql.includes('rc.branch_id'));
    assert.ok(!listSql.includes('rc.*'));
    assert.ok(!listSql.includes('rc.amount'));
    assert.ok(!listSql.includes('outstanding_amount'));
    assert.ok(!listSql.includes('admin_reason'));
  });
});

describe('asset metrics scope SQL', () => {
  const tenantId = '00000000-0000-4000-8000-000000000001';
  const userId = '00000000-0000-4000-8000-000000000002';
  const branchId = '00000000-0000-4000-8000-000000000003';

  function captureMetrics() {
    const calls = [];
    return {
      calls,
      query: async (sql, params) => {
        calls.push({ sql, params });
        return { rows: [{
          available_units: '2.000', active_assignments: 2,
          pending_acknowledgements: 1, open_requests: 1,
        }] };
      },
    };
  }

  it('forces employee metrics to their own custody even without a query flag', async () => {
    const db = captureMetrics();
    const result = await domain.assetMetrics(db, {
      tenantId, userId, branchId: null, role: 'user',
    });
    assert.equal(result.active_assignments, 2);
    const call = db.calls[0];
    assert.equal(call.params[0], tenantId);
    assert.equal(call.params[2], userId);
    assert.match(call.sql, /sum\(aa\.quantity\)/);
    assert.match(call.sql, /aa\.employee_id=\$3/);
    assert.match(call.sql, /rq\.employee_id=\$3/);
    assert.doesNotMatch(call.sql, /ar\.branch_id=/);
  });

  it('allows an admin or manager to request their own metrics', async () => {
    for (const role of ['admin', 'manager']) {
      const db = captureMetrics();
      await domain.assetMetrics(db, { tenantId, userId, branchId, role }, { own_only: true });
      assert.equal(db.calls[0].params[2], userId);
      assert.match(db.calls[0].sql, /aa\.employee_id=\$3/);
      assert.doesNotMatch(db.calls[0].sql, /ar\.branch_id=/);
    }
  });

  it('preserves manager branch overview and admin company overview semantics', async () => {
    const managerDb = captureMetrics();
    await domain.assetMetrics(managerDb, { tenantId, userId, branchId, role: 'manager' });
    assert.equal(managerDb.calls[0].params[2], branchId);
    assert.match(managerDb.calls[0].sql, /ar\.branch_id=\$3/);
    assert.doesNotMatch(managerDb.calls[0].sql, /employee_id=\$3/);

    const adminDb = captureMetrics();
    await domain.assetMetrics(adminDb, { tenantId, userId, branchId, role: 'admin' });
    assert.equal(adminDb.calls[0].params.length, 2);
    assert.doesNotMatch(adminDb.calls[0].sql, /employee_id=\$3|ar\.branch_id=/);
  });
});

describe('asset timeline lifecycle values', () => {
  it('attaches event values with manager/user visibility enforced in SQL', async () => {
    const tenantId = '00000000-0000-4000-8000-000000000001';
    const eventId = '00000000-0000-4000-8000-000000000002';
    for (const [role, visibilitySql] of [
      ['manager', "fd.visibility <> 'admin_only'"],
      ['user', "fd.visibility = 'assigned_employee_manager_admin'"],
    ]) {
      const calls = [];
      const db = {
        query: async (sql, params) => {
          calls.push({ sql, params });
          return { rows: [{
            stable_field_id: '00000000-0000-4000-8000-000000000003',
            field_definition_id: '00000000-0000-4000-8000-000000000004',
            field_key: 'inspection_note', scope: 'return_inspection',
            field_type: 'short_text', label: 'Inspection note', help_text: null,
            visibility: 'assigned_employee_manager_admin', sort_order: 1,
            text_value: 'Visible value', numeric_value: null, boolean_value: null,
            date_value: null, timestamp_value: null, option_value_ids: null, json_value: null,
          }] };
        },
      };
      const result = await domain.attachTimelineFieldValues(
        db,
        { tenantId, userId: 'actor', role },
        [{ id: eventId, event_type: 'asset.returned' }],
      );
      assert.equal(result[0].field_values[0].value, 'Visible value');
      assert.equal(calls.length, 1);
      assert.match(calls[0].sql, new RegExp(visibilitySql.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')));
      assert.deepEqual(calls[0].params, [tenantId, eventId]);
    }
  });
});

describe('frozen lifecycle schema details', () => {
  const tenantId = '00000000-0000-4000-8000-000000000011';
  const userId = '00000000-0000-4000-8000-000000000012';
  const branchId = '00000000-0000-4000-8000-000000000013';
  const assignmentId = '00000000-0000-4000-8000-000000000014';
  const requestId = '00000000-0000-4000-8000-000000000015';
  const versionId = '00000000-0000-4000-8000-000000000016';

  const definitions = [
    {
      id: '00000000-0000-4000-8000-000000000021',
      stable_field_id: '00000000-0000-4000-8000-000000000031',
      field_key: 'employee_incident', scope: 'incident_replacement',
      field_type: 'long_text', label: 'Employee incident', visibility: 'assigned_employee_manager_admin',
      employee_input: true, is_active: true, sort_order: 1,
    },
    {
      id: '00000000-0000-4000-8000-000000000022',
      stable_field_id: '00000000-0000-4000-8000-000000000032',
      field_key: 'manager_inspection', scope: 'return_inspection',
      field_type: 'long_text', label: 'Manager inspection', visibility: 'manager_admin',
      employee_input: false, is_active: true, sort_order: 2,
    },
    {
      id: '00000000-0000-4000-8000-000000000023',
      stable_field_id: '00000000-0000-4000-8000-000000000033',
      field_key: 'employee_read_only', scope: 'issue_handover',
      field_type: 'short_text', label: 'Employee read only', visibility: 'assigned_employee_manager_admin',
      employee_input: false, is_active: true, sort_order: 3,
    },
    {
      id: '00000000-0000-4000-8000-000000000024',
      stable_field_id: '00000000-0000-4000-8000-000000000034',
      field_key: 'admin_incident', scope: 'incident_replacement',
      field_type: 'long_text', label: 'Admin incident', visibility: 'admin_only',
      employee_input: false, is_active: true, sort_order: 4,
    },
    {
      id: '00000000-0000-4000-8000-000000000025',
      stable_field_id: '00000000-0000-4000-8000-000000000035',
      field_key: 'employee_asset_detail', scope: 'asset_details',
      field_type: 'short_text', label: 'Employee asset detail',
      visibility: 'assigned_employee_manager_admin',
      employee_input: false, is_active: true, sort_order: 5,
    },
    {
      id: '00000000-0000-4000-8000-000000000026',
      stable_field_id: '00000000-0000-4000-8000-000000000036',
      field_key: 'admin_asset_detail', scope: 'asset_details',
      field_type: 'short_text', label: 'Admin asset detail', visibility: 'admin_only',
      employee_input: false, is_active: true, sort_order: 6,
    },
  ];

  function detailDb() {
    const calls = [];
    return {
      calls,
      query: async (sql, params) => {
        calls.push({ sql, params });
        if (sql.includes('FROM anvatrix.asset_assignments aa')) {
          return { rows: [{
            id: assignmentId, tenant_id: tenantId, employee_id: userId,
            branch_id: branchId, asset_record_id: 'asset-1', schema_version_id: versionId,
            asset_type_id: 'type-1', status: 'active',
          }] };
        }
        if (sql.includes('FROM anvatrix.asset_records ar')) {
          return { rows: [{
            id: 'asset-1', tenant_id: tenantId, branch_id: branchId,
            asset_type_id: 'type-1', schema_version_id: versionId,
            asset_code: 'AST-1', operational_status: 'assigned',
          }] };
        }
        if (sql.includes('FROM anvatrix.asset_assignments\n')) return { rows: [] };
        if (sql.includes('FROM anvatrix.asset_requests rq')) {
          return { rows: [{
            id: requestId, tenant_id: tenantId, employee_id: userId,
            branch_id: branchId, asset_record_id: 'asset-1', schema_version_id: versionId,
            request_type: 'incident', status: 'pending',
          }] };
        }
        if (sql.includes('FROM anvatrix.asset_schema_versions v')) {
          return { rows: [{ id: versionId, status: 'published', revision: 2, version_number: 1 }] };
        }
        if (sql.includes('FROM anvatrix.asset_field_definitions')) return { rows: definitions };
        if (sql.includes('FROM anvatrix.asset_field_options')) return { rows: [] };
        if (sql.includes('FROM anvatrix.asset_field_values fv')) return { rows: [] };
        throw new Error(`Unexpected SQL: ${sql}`);
      },
    };
  }

  it('returns all employee-visible fields from the assignment saved version', async () => {
    const db = detailDb();
    const detail = await domain.getAssignmentDetail(db, {
      tenantId, userId, branchId: null, role: 'user',
    }, assignmentId);
    assert.equal(detail.schema.id, versionId);
    assert.deepEqual(detail.schema.fields.map((field) => field.field_key), [
      'employee_incident', 'employee_read_only', 'employee_asset_detail',
    ]);
    const assignmentRead = db.calls.find((call) => call.sql.includes('FROM anvatrix.asset_assignments aa'));
    assert.deepEqual(assignmentRead.params, [tenantId, assignmentId, userId]);
  });

  it('returns manager-visible frozen fields while excluding admin-only fields', async () => {
    const db = detailDb();
    const detail = await domain.getAssignmentDetail(db, {
      tenantId, userId: 'manager-id', branchId, role: 'manager',
    }, assignmentId);
    assert.deepEqual(detail.schema.fields.map((field) => field.field_key), [
      'employee_incident', 'manager_inspection', 'employee_read_only', 'employee_asset_detail',
    ]);
    assert.ok(!detail.schema.fields.some((field) => field.visibility === 'admin_only'));
  });

  it('returns only the request lifecycle scope from its frozen version', async () => {
    const db = detailDb();
    const detail = await domain.getRequestDetail(db, {
      tenantId, userId: 'admin-id', branchId, role: 'admin',
    }, requestId);
    assert.equal(detail.schema.id, versionId);
    assert.ok(detail.schema.fields.length > 0);
    assert.ok(detail.schema.fields.every((field) => field.scope === 'incident_replacement'));
    assert.deepEqual(detail.schema.fields.map((field) => field.field_key), [
      'employee_incident', 'admin_incident',
    ]);
  });

  it('returns the asset saved schema version scoped to visible master fields', async () => {
    const db = detailDb();
    const detail = await domain.getAssetDetail(db, {
      tenantId, userId: 'manager-id', branchId, role: 'manager',
    }, 'asset-1');
    assert.equal(detail.schema.id, versionId);
    assert.deepEqual(detail.schema.fields.map((field) => field.field_key), [
      'employee_asset_detail',
    ]);
    assert.ok(!detail.schema.fields.some((field) => field.visibility === 'admin_only'));
  });
});

describe('asset HTTP schemas', () => {
  it('enforces exact 50-row paging and revision-safe stock adjustments', () => {
    const route = require('../src/routes/assets');
    assert.equal(route.__assetTest.metricsSchema.parse({ mine: 'true' }).mine, true);
    assert.equal(route.__assetTest.metricsSchema.parse({ own_only: 'false' }).own_only, false);
    assert.equal(route.__assetTest.listSchema.safeParse({ limit: '51' }).success, false);
    assert.equal(route.__assetTest.listSchema.parse({ limit: '50' }).limit, 50);
    assert.equal(route.__assetTest.adjustmentSchema.safeParse({
      expected_revision: 1,
      movement_type: 'stock_in',
      quantity_delta: -1,
      reason: 'bad sign',
    }).success, false);
    assert.equal(route.__assetTest.adjustmentSchema.safeParse({
      expected_revision: 1,
      movement_type: 'stock_in',
      quantity_delta: 5,
      reason: 'received stock',
    }).success, true);
  });

  it('requires all three revisions for an atomic replacement', () => {
    const route = require('../src/routes/assetAssignments');
    const base = {
      old_asset_record_id: '00000000-0000-4000-8000-000000000001',
      new_asset_record_id: '00000000-0000-4000-8000-000000000002',
      expected_revision: 1,
      expected_old_asset_revision: 2,
      expected_new_asset_revision: 3,
      old_item_outcome: 'returned_to_stock',
    };
    assert.equal(route.__assetTest.replaceSchema.safeParse(base).success, true);
    const staleUnsafe = { ...base };
    delete staleUnsafe.expected_new_asset_revision;
    assert.equal(route.__assetTest.replaceSchema.safeParse(staleUnsafe).success, false);

    assert.equal(route.__assetTest.replaceSchema.safeParse({
      ...base, old_item_outcome: 'employee_keeps',
    }).success, false);
    assert.equal(route.__assetTest.replaceSchema.safeParse({
      ...base, old_item_outcome: 'employee_keeps', note: 'x',
    }).success, false);
    assert.equal(route.__assetTest.replaceSchema.safeParse({
      ...base, old_item_outcome: 'employee_keeps', note: 'Approved custody waiver',
    }).success, true);
  });

  it('requires the same waiver reason on a direct return', () => {
    const route = require('../src/routes/assetAssignments');
    const base = {
      expected_revision: 1,
      expected_asset_revision: 2,
      outcome: 'employee_keeps',
    };
    assert.equal(route.__assetTest.returnSchema.safeParse(base).success, false);
    assert.equal(route.__assetTest.returnSchema.safeParse({ ...base, note: 'x' }).success, false);
    assert.equal(route.__assetTest.returnSchema.safeParse({
      ...base, note: 'Approved custody waiver',
    }).success, true);
  });

  it('requires evidence text for employee disputes and admin waivers', () => {
    const route = require('../src/routes/assetRecoveries');
    assert.equal(route.__assetTest.respondSchema.safeParse({
      expected_revision: 1, response: 'dispute',
    }).success, false);
    assert.equal(route.__assetTest.respondSchema.safeParse({
      expected_revision: 1, response: 'dispute', note: 'Item condition is incorrect',
    }).success, true);
    assert.equal(route.__assetTest.decisionSchema.safeParse({
      expected_revision: 1, decision: 'waive',
    }).success, false);
  });
});
