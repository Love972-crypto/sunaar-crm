'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { __test } = require('../src/routes/leave');

const AUTH = {
  tenantId: '11111111-1111-1111-1111-111111111111',
  userId: '22222222-2222-2222-2222-222222222222',
  role: 'user',
  branchId: null,
};
const TYPE_ID = '33333333-3333-3333-3333-333333333333';

function normalizedWhere(sql, tail) {
  const match = sql.match(new RegExp(`FROM anvatrix\\.leave_requests lr([\\s\\S]+?)${tail}`));
  assert.ok(match, sql);
  return match[1].replace(/\s+/g, ' ').trim();
}

describe('My Leave exact registry filters', () => {
  it('parses false as false and rejects non-canonical boolean values', () => {
    const parsed = __test.leaveQueueSchema.safeParse({
      leave_type_id: TYPE_ID,
      is_half_day: 'false',
    });
    assert.equal(parsed.success, true);
    assert.equal(parsed.data.is_half_day, false);
    assert.equal(
      __test.leaveQueueSchema.safeParse({ is_half_day: 'yes' }).success,
      false,
    );
  });

  it('applies type/date/half-day/status before identical COUNT and 50-row paging', () => {
    const parsed = __test.leaveQueueSchema.parse({
      status: 'cancelled',
      leave_type_id: TYPE_ID,
      is_half_day: 'false',
      from: '2026-07-01',
      to: '2026-07-12',
      page: '2',
      limit: '50',
    });
    const rows = __test.buildLeaveListSql(AUTH, parsed);
    const count = __test.buildLeaveCountSql(AUTH, parsed);

    assert.equal(
      normalizedWhere(rows.sql, 'ORDER BY'),
      normalizedWhere(count.sql, '$'),
    );
    assert.deepEqual(count.params, rows.params.slice(0, -2));
    assert.deepEqual(rows.params, [
      AUTH.tenantId,
      AUTH.userId,
      'cancelled',
      TYPE_ID,
      false,
      '2026-07-01',
      '2026-07-12',
      50,
      50,
    ]);
    assert.match(rows.sql, /lr\.leave_type_id = \$4/);
    assert.match(rows.sql, /lr\.is_half_day = \$5/);
    assert.match(rows.sql, /lr\.to_date >= \$6::date/);
    assert.match(rows.sql, /lr\.from_date <= \$7::date/);
    assert.ok(rows.sql.indexOf('lr.is_half_day = $5') < rows.sql.indexOf('LIMIT $8'));
  });
});
