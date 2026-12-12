'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { __test } = require('../src/routes/users');

const TENANT_ID = '11111111-1111-1111-1111-111111111111';
const BRANCH_ID = '22222222-2222-2222-2222-222222222222';

function responseRecorder() {
  return {
    body: null,
    json(body) {
      this.body = body;
      return this;
    },
  };
}

describe('Users filter-option catalogue', () => {
  it('keeps the admin catalogue tenant-wide, active and stably ordered', () => {
    const { sql, params } = __test.buildUserFilterOptionsQuery({
      tenantId: TENANT_ID,
      role: 'admin',
      branchId: null,
    });

    assert.deepEqual(params, [TENANT_ID]);
    assert.doesNotMatch(sql, /\$2/);
    assert.match(sql, /b\.tenant_id = \$1[^]*b\.is_active = TRUE/);
    assert.match(sql, /d\.tenant_id = \$1[^]*d\.is_active = TRUE/);
    assert.match(sql, /g\.tenant_id = \$1[^]*g\.is_active = TRUE/);
    assert.match(sql, /s\.tenant_id = \$1[^]*s\.is_active = TRUE/);
    assert.match(sql, /ORDER BY lower\(b\.name\), b\.id/);
    assert.match(sql, /ORDER BY lower\(d\.name\), d\.id/);
    assert.match(sql, /ORDER BY lower\(g\.name\), g\.id/);
    assert.match(sql, /ORDER BY lower\(s\.name\), s\.id/);
  });

  it('forces manager branch scope for branch-owned catalogues', () => {
    const { sql, params } = __test.buildUserFilterOptionsQuery({
      tenantId: TENANT_ID,
      role: 'manager',
      branchId: BRANCH_ID,
    });

    assert.deepEqual(params, [TENANT_ID, BRANCH_ID]);
    assert.match(sql, /AND b\.id = \$2/);
    assert.match(sql, /AND d\.branch_id = \$2/);
    assert.match(sql, /AND parent\.branch_id = \$2/);
    assert.doesNotMatch(
      sql.match(/FROM anvatrix\.shifts s[^]*$/)[0],
      /\$2/,
    );
  });

  it('returns an honest empty catalogue for a branchless manager without querying', async () => {
    let queried = false;
    const req = {
      auth: { tenantId: TENANT_ID, role: 'manager', branchId: null },
      db: {
        async query() {
          queried = true;
          return { rows: [] };
        },
      },
    };
    const res = responseRecorder();
    let nextError = null;

    await __test.listUserFilterOptions(req, res, (error) => {
      nextError = error;
    });

    assert.equal(nextError, null);
    assert.equal(queried, false);
    assert.deepEqual(res.body, {
      branches: [],
      departments: [],
      designations: [],
      shifts: [],
    });
  });

  it('returns all four server catalogues without page-derived inference', async () => {
    const expected = {
      branches: [{ id: BRANCH_ID, name: 'Mohali' }],
      departments: [{ id: 'd1', name: 'Sales', branch_id: BRANCH_ID }],
      designations: [{ id: 'g1', name: 'Agent', department_id: 'd1' }],
      shifts: [{ id: 's1', name: 'Day', start_time: '09:00', end_time: '18:00' }],
    };
    const req = {
      auth: { tenantId: TENANT_ID, role: 'admin', branchId: null },
      db: {
        async query() {
          return { rows: [expected] };
        },
      },
    };
    const res = responseRecorder();

    await __test.listUserFilterOptions(req, res, (error) => {
      throw error;
    });

    assert.deepEqual(res.body, expected);
  });
});
