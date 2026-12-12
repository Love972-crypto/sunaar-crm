'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const assets = require('../src/services/assets');
const assetSchemas = require('../src/services/assetSchemas');
const assetsRouter = require('../src/routes/assets');
const assignmentsRouter = require('../src/routes/assetAssignments');
const requestsRouter = require('../src/routes/assetRequests');
const typesRouter = require('../src/routes/assetTypes');

const TENANT = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0001';
const USER = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbb0002';
const BRANCH = 'cccccccc-cccc-4ccc-8ccc-cccccccc0003';
const TYPE = 'dddddddd-dddd-4ddd-8ddd-dddddddd0004';

const admin = { tenantId: TENANT, userId: USER, role: 'admin', branchId: null };
const manager = { tenantId: TENANT, userId: USER, role: 'manager', branchId: BRANCH };

function listDb() {
  const calls = [];
  return {
    calls,
    async query(sql, params) {
      calls.push({ sql, params });
      return { rows: /count\(\*\)/i.test(sql) ? [{ total: 0 }] : [] };
    },
  };
}

function assertBeforePaging(sql, predicate) {
  const predicateIndex = sql.indexOf(predicate);
  const limitIndex = sql.indexOf('LIMIT');
  assert.ok(predicateIndex >= 0, `missing ${predicate}`);
  assert.ok(limitIndex < 0 || predicateIndex < limitIndex,
    `${predicate} must be evaluated before LIMIT`);
}

describe('asset filter query contracts', () => {
  it('accepts real register states and validated updated date ranges', () => {
    for (const operationalStatus of ['assigned', 'written_off']) {
      const parsed = assetsRouter.__assetTest.listSchema.safeParse({
        operational_status: operationalStatus,
        updated_from: '2026-07-01',
        updated_to: '2026-07-13',
      });
      assert.equal(parsed.success, true);
    }
    assert.equal(assetsRouter.__assetTest.listSchema.safeParse({
      updated_from: '2026-07-13', updated_to: '2026-07-01',
    }).success, false);
    assert.equal(assetsRouter.__assetTest.listSchema.safeParse({
      updated_on: '2026-07-13', updated_from: '2026-07-01',
    }).success, false);
    const available = assetsRouter.__assetTest.listSchema.safeParse({
      available_only: 'true',
    });
    assert.equal(available.success, true);
    assert.equal(available.data.available_only, true);
  });

  it('applies available-only stock and lifecycle predicates before count and paging', async () => {
    const db = listDb();
    await assets._registerTest.executeAssetRegisterRows(
      db,
      admin,
      { available_only: true, page: 2, limit: 50 },
      [],
    );
    const list = db.calls.find((call) => /\bLIMIT\b/.test(call.sql));
    const count = db.calls.find((call) => /count\(\*\)/i.test(call.sql));
    for (const call of [list, count]) {
      assertBeforePaging(call.sql, 'ar.on_hand_quantity > 0');
      assertBeforePaging(
        call.sql,
        "ar.operational_status IN ('available','partially_assigned')",
      );
    }
    assert.deepEqual(list.params.slice(0, count.params.length), count.params);
  });

  it('applies register updated dates before exact count, paging and all-row export', async () => {
    const query = {
      branch_id: BRANCH,
      asset_type_id: TYPE,
      tracking_mode: 'serialized',
      operational_status: 'written_off',
      updated_from: '2026-07-01',
      updated_to: '2026-07-13',
      page: 2,
      limit: 50,
    };
    const db = listDb();
    await assets._registerTest.executeAssetRegisterRows(db, admin, query, []);
    const list = db.calls.find((call) => /\bLIMIT\b/.test(call.sql));
    const count = db.calls.find((call) => /count\(\*\)/i.test(call.sql));
    for (const call of [list, count]) {
      assertBeforePaging(call.sql, 'ar.updated_at >=');
      assertBeforePaging(call.sql, 'ar.updated_at <');
      assert.ok(call.params.includes('2026-07-01'));
      assert.ok(call.params.includes('2026-07-13'));
      assert.ok(call.params.includes('written_off'));
    }
    assert.deepEqual(list.params.slice(0, count.params.length), count.params);

    const exportDb = listDb();
    await assets._registerTest.executeAssetRegisterRows(
      exportDb, admin, query, [], { all: true },
    );
    assert.equal(exportDb.calls.length, 1);
    assert.doesNotMatch(exportDb.calls[0].sql, /\bLIMIT\b|\bOFFSET\b/);
    assertBeforePaging(exportDb.calls[0].sql, 'ar.updated_at >=');
    assertBeforePaging(exportDb.calls[0].sql, 'ar.updated_at <');
  });

  it('keeps assignment type/branch/date/status/search predicates in list and exact count', async () => {
    const parsed = assignmentsRouter.__assetTest.listSchema.safeParse({
      asset_type_id: TYPE,
      branch_id: BRANCH,
      issue_from: '2026-07-01',
      issue_to: '2026-07-13',
      status: 'active',
      q: '%_employee',
    });
    assert.equal(parsed.success, true);
    assert.equal(assignmentsRouter.__assetTest.listSchema.safeParse({
      issue_from: '2026-07-13', issue_to: '2026-07-01',
    }).success, false);

    const db = listDb();
    await assets.listAssignments(db, admin, parsed.data);
    assert.equal(db.calls.length, 2);
    for (const call of db.calls) {
      assert.match(call.sql, /ar\.asset_type_id=/);
      assert.match(call.sql, /aa\.branch_id=/);
      assert.match(call.sql, /aa\.issue_date >=/);
      assert.match(call.sql, /aa\.issue_date <=/);
      assert.match(call.sql, /aa\.status=/);
      assert.match(call.sql, /aa\.employee_name_snapshot ILIKE/);
      assert.match(call.sql, /aa\.employee_code_snapshot ILIKE/);
      assert.match(call.sql, /ar\.asset_code ILIKE/);
      assert.ok(call.params.includes('%\\%\\_employee%'));
    }
  });

  it('keeps request type/branch/date/status/search predicates in list and exact count', async () => {
    const parsed = requestsRouter.__assetTest.listSchema.safeParse({
      branch_id: BRANCH,
      requested_from: '2026-07-01',
      requested_to: '2026-07-13',
      request_type: 'replacement',
      status: 'approved',
      q: 'EMP-10',
    });
    assert.equal(parsed.success, true);
    assert.equal(requestsRouter.__assetTest.listSchema.safeParse({
      requested_on: '2026-07-13', requested_to: '2026-07-13',
    }).success, false);

    const db = listDb();
    await assets.listRequests(db, admin, parsed.data);
    assert.equal(db.calls.length, 2);
    for (const call of db.calls) {
      assert.match(call.sql, /rq\.request_type=/);
      assert.match(call.sql, /rq\.branch_id=/);
      assert.match(call.sql, /rq\.created_at >=/);
      assert.match(call.sql, /rq\.created_at </);
      assert.match(call.sql, /rq\.status=/);
      assert.match(call.sql, /rq\.employee_name_snapshot ILIKE/);
      assert.match(call.sql, /rq\.employee_code_snapshot ILIKE/);
      assert.match(call.sql, /ar\.asset_code/);
      assert.doesNotMatch(call.sql, /at\.name ILIKE/);
    }
  });
});

describe('asset filter option catalogues', () => {
  function optionsDb() {
    const calls = [];
    return {
      calls,
      async query(sql, params) {
        calls.push({ sql, params });
        if (/SELECT b\.id/.test(sql)) {
          return { rows: [{ id: BRANCH, name: 'Head office' }] };
        }
        if (/SELECT at\.id/.test(sql)) {
          return { rows: [{ id: TYPE, name: 'Laptop' }] };
        }
        throw new Error(`unexpected SQL: ${sql}`);
      },
    };
  }

  it('returns complete fixed catalogs plus all role-scoped database options', async () => {
    const registerDb = optionsDb();
    const register = await assets.assetFilterOptions(registerDb, manager, 'register');
    assert.deepEqual(register.asset_types, [{ id: TYPE, name: 'Laptop' }]);
    assert.deepEqual(register.branches, [{ id: BRANCH, name: 'Head office' }]);
    assert.ok(register.operational_statuses.some((item) => item.value === 'assigned'));
    assert.ok(register.operational_statuses.some((item) => item.value === 'written_off'));
    assert.deepEqual(register.tracking_modes.map((item) => item.value), ['serialized', 'quantity']);
    assert.ok(registerDb.calls.every((call) => call.params.includes(BRANCH)));
    assert.ok(registerDb.calls.every((call) => !/\bLIMIT\b|\bOFFSET\b/.test(call.sql)));

    const assignmentDb = optionsDb();
    const assignments = await assets.assetFilterOptions(assignmentDb, manager, 'assignments');
    assert.equal(assignments.statuses.length, 5);
    assert.ok(assignmentDb.calls.every((call) => /aa\.branch_id=/.test(call.sql)));

    const requestDb = optionsDb();
    const requests = await assets.assetFilterOptions(requestDb, manager, 'requests');
    assert.deepEqual(requests.request_types.map((item) => item.value),
      ['return', 'repair', 'incident', 'replacement']);
    assert.equal(requests.statuses.length, 5);
    assert.ok(requestDb.calls.every((call) => /rq\.branch_id=/.test(call.sql)));
  });

  it('forces employee assignment/request catalogues to employee-own scope', async () => {
    for (const surface of ['assignments', 'requests']) {
      const db = optionsDb();
      await assets.assetFilterOptions(db, {
        tenantId: TENANT, userId: USER, role: 'user', branchId: BRANCH,
      }, surface);
      assert.ok(db.calls.every((call) => call.params.includes(USER)));
      assert.ok(db.calls.every((call) => call.sql.includes(`${surface === 'assignments' ? 'aa' : 'rq'}.employee_id=`)));
    }
  });

  it('registers each literal catalog route before its dynamic ID route', () => {
    for (const router of [assetsRouter, assignmentsRouter, requestsRouter]) {
      const paths = router.stack.filter((layer) => layer.route).map((layer) => layer.route.path);
      assert.ok(paths.indexOf('/filter-options') >= 0);
      assert.ok(paths.indexOf('/filter-options') < paths.indexOf('/:id'));
    }
  });
});

describe('asset type grid server filters', () => {
  it('validates and applies tracking mode, return policy and active state before count/paging', async () => {
    const parsed = typesRouter._test.listSchema.safeParse({
      tracking_mode: 'quantity',
      return_policy: 'non_returnable',
      active: 'false',
    });
    assert.equal(parsed.success, true);
    const db = listDb();
    await assetSchemas.listAssetTypes(db, TENANT, {
      page: 1,
      limit: 50,
      trackingMode: parsed.data.tracking_mode,
      returnPolicy: parsed.data.return_policy,
      active: parsed.data.active === 'true',
    });
    assert.equal(db.calls.length, 2);
    for (const call of db.calls) {
      assert.match(call.sql, /t\.tracking_mode =/);
      assert.match(call.sql, /t\.return_policy =/);
      assert.match(call.sql, /t\.is_active =/);
      assert.ok(call.params.includes('quantity'));
      assert.ok(call.params.includes('non_returnable'));
      assert.ok(call.params.includes(false));
    }
  });
});
