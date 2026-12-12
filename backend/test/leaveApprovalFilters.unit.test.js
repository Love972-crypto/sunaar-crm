'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { __test } = require('../src/routes/leave');

const AUTH = {
  tenantId: '11111111-1111-1111-1111-111111111111',
  userId: '22222222-2222-2222-2222-222222222222',
  role: 'admin',
  branchId: null,
};
const BRANCH_ID = '33333333-3333-3333-3333-333333333333';
const DEPARTMENT_ID = '44444444-4444-4444-4444-444444444444';
const DESIGNATION_ID = '55555555-5555-5555-5555-555555555555';
const TYPE_ID = '66666666-6666-6666-6666-666666666666';

function normalizedWhere(sql, tail) {
  const match = sql.match(new RegExp(`FROM anvatrix\\.leave_requests lr([\\s\\S]+?)${tail}`));
  assert.ok(match, sql);
  return match[1].replace(/\s+/g, ' ').trim();
}

describe('Leave Approval Queue exact registry filters', () => {
  it('validates every registry predicate and canonical filter-option scope', () => {
    const queue = __test.leaveQueueSchema.safeParse({
      department_id: DEPARTMENT_ID,
      designation_id: DESIGNATION_ID,
      leave_type_id: TYPE_ID,
      is_half_day: 'false',
    });
    assert.equal(queue.success, true);
    assert.equal(queue.data.is_half_day, false);
    assert.equal(
      __test.leaveQueueSchema.safeParse({ department_id: 'not-a-uuid' }).success,
      false,
    );
    assert.equal(
      __test.leaveFilterOptionsSchema.safeParse({
        status_group: 'terminal',
        exclude_self: 'true',
        from: '2026-07-01',
        to: '2026-07-31',
      }).success,
      true,
    );
    assert.equal(
      __test.leaveFilterOptionsSchema.safeParse({ exclude_self: 'yes' }).success,
      false,
    );
  });

  it('keeps rows, separate COUNT, and export on one identical exact scope', () => {
    const parsed = __test.leaveQueueSchema.parse({
      status: 'approved',
      status_group: 'terminal',
      branch_id: BRANCH_ID,
      department_id: DEPARTMENT_ID,
      designation_id: DESIGNATION_ID,
      exclude_self: 'true',
      leave_type_id: TYPE_ID,
      is_half_day: 'false',
      from: '2026-07-01',
      to: '2026-07-31',
      search: 'Vipin',
      page: '3',
      limit: '50',
    });
    const rows = __test.buildLeaveListSql(AUTH, parsed);
    const count = __test.buildLeaveCountSql(AUTH, parsed);
    const exported = __test.buildLeaveExportSql(AUTH, parsed);

    const rowsWhere = normalizedWhere(rows.sql, 'ORDER BY');
    assert.equal(rowsWhere, normalizedWhere(count.sql, '$'));
    assert.equal(rowsWhere, normalizedWhere(exported.sql, 'ORDER BY'));
    assert.deepEqual(count.params, rows.params.slice(0, -2));
    assert.deepEqual(exported.params, count.params);
    assert.deepEqual(rows.params, [
      AUTH.tenantId,
      BRANCH_ID,
      DEPARTMENT_ID,
      DESIGNATION_ID,
      AUTH.userId,
      'approved',
      TYPE_ID,
      false,
      '2026-07-01',
      '2026-07-31',
      '%Vipin%',
      50,
      100,
    ]);
    assert.match(rows.sql, /u\.department_id = \$3/);
    assert.match(rows.sql, /u\.designation_id = \$4/);
    assert.match(rows.sql, /lr\.leave_type_id = \$7/);
    assert.match(rows.sql, /lr\.is_half_day = \$8/);
    assert.match(rows.sql, /u\.name ILIKE \$11/);
    assert.match(rows.sql, /u\.emp_code, ''\) ILIKE \$11/);
    assert.match(rows.sql, /lr\.reason, ''\) ILIKE \$11/);
    assert.doesNotMatch(rows.sql, /b\.name, ''\) ILIKE/);
  });

  it('builds four complete catalogs from the same role/tab/date/self scope', () => {
    const parsed = __test.leaveFilterOptionsSchema.parse({
      status: 'pending',
      exclude_self: 'true',
      from: '2026-07-01',
      to: '2026-07-31',
    });
    const queries = __test.buildLeaveFilterOptionsQueries(AUTH, parsed);
    const values = Object.values(queries);

    assert.equal(values.length, 4);
    for (const built of values) {
      assert.deepEqual(built.params, [
        AUTH.tenantId,
        AUTH.userId,
        'pending',
        '2026-07-01',
        '2026-07-31',
      ]);
      assert.match(built.sql, /lr\.user_id <> \$2/);
      assert.match(built.sql, /lr\.status = \$3/);
      assert.match(built.sql, /lr\.to_date >= \$4::date/);
      assert.match(built.sql, /lr\.from_date <= \$5::date/);
      assert.doesNotMatch(built.sql, /LIMIT|OFFSET/);
    }
    assert.match(queries.branches.sql, /SELECT DISTINCT b\.id AS id/);
    assert.match(queries.departments.sql, /SELECT DISTINCT dept\.id AS id/);
    assert.match(queries.designations.sql, /SELECT DISTINCT desig\.id AS id/);
    assert.match(queries.leaveTypes.sql, /SELECT DISTINCT lr\.leave_type_id AS id/);
  });
});
