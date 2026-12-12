'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const attendance = require('../src/routes/attendance');
const helpers = attendance._test;

const AUTH = {
  tenantId: '11111111-1111-1111-1111-111111111111',
  userId: '22222222-2222-2222-2222-222222222222',
  role: 'admin',
  branchId: null,
};
const BRANCH_ID = '33333333-3333-3333-3333-333333333333';
const DEPARTMENT_ID = '44444444-4444-4444-4444-444444444444';
const DESIGNATION_ID = '55555555-5555-5555-5555-555555555555';
const OTHER_BRANCH_ID = '66666666-6666-6666-6666-666666666666';

function mainFromWhere(sql) {
  const start = sql.lastIndexOf('FROM anvatrix.attendance_corrections c');
  assert.notEqual(start, -1, sql);
  return sql
    .slice(start)
    .replace(/\s+ORDER BY c\.created_at DESC, c\.id DESC[\s\S]*$/, '')
    .replace(/\s+/g, ' ')
    .trim();
}

describe('Pending Corrections Queue exact filters', () => {
  it('strictly validates every list/export filter and the scope-only option query', () => {
    const parsed = helpers.queueSchema.safeParse({
      status: 'pending',
      branch_id: BRANCH_ID,
      department_id: DEPARTMENT_ID,
      designation_id: DESIGNATION_ID,
      reason_category: 'other',
      from: '2026-07-01',
      to: '2026-07-31',
      search: ' Vipin ',
      page: '2',
      limit: '50',
    });
    assert.equal(parsed.success, true);
    assert.equal(parsed.data.search, 'Vipin');
    assert.equal(parsed.data.page, 2);
    assert.equal(parsed.data.limit, 50);

    for (const query of [
      { status: 'approved' },
      { status_group: 'open' },
      { branch_id: 'not-a-uuid' },
      { department_id: 'not-a-uuid' },
      { designation_id: 'not-a-uuid' },
      { reason_category: 'category-label' },
      { from: '2026-02-30' },
      { to: '2026-13-01' },
      { page: '0' },
      { limit: '201' },
      { unknown: 'value' },
    ]) {
      assert.equal(helpers.queueSchema.safeParse(query).success, false, JSON.stringify(query));
    }

    assert.equal(helpers.correctionFilterOptionsSchema.safeParse({
      status_group: 'terminal',
      from: '2026-07-01',
      to: '2026-07-31',
    }).success, true);
    for (const query of [
      { branch_id: BRANCH_ID },
      { department_id: DEPARTMENT_ID },
      { designation_id: DESIGNATION_ID },
      { reason_category: 'other' },
      { search: 'Vipin' },
      { from: '2026-04-31' },
      { status: 'not-real' },
    ]) {
      assert.equal(
        helpers.correctionFilterOptionsSchema.safeParse(query).success,
        false,
        JSON.stringify(query),
      );
    }
  });

  it('keeps rows, separate COUNT, and full export on one identical predicate set', () => {
    const parsed = helpers.queueSchema.parse({
      status: 'pending',
      branch_id: BRANCH_ID,
      department_id: DEPARTMENT_ID,
      designation_id: DESIGNATION_ID,
      reason_category: 'other',
      from: '2026-07-01',
      to: '2026-07-31',
      search: 'Vipin',
      page: '3',
      limit: '50',
    });
    const rows = helpers.buildCorrectionListSql(AUTH, parsed);
    const count = helpers.buildCorrectionCountSql(AUTH, parsed);
    const exported = helpers.buildCorrectionExportSql(AUTH, parsed);

    assert.equal(mainFromWhere(rows.sql), mainFromWhere(count.sql));
    assert.equal(mainFromWhere(rows.sql), mainFromWhere(exported.sql));
    assert.deepEqual(count.params, rows.params.slice(0, -2));
    assert.deepEqual(exported.params, count.params);
    assert.deepEqual(rows.params, [
      AUTH.tenantId,
      BRANCH_ID,
      DEPARTMENT_ID,
      DESIGNATION_ID,
      'pending',
      '2026-07-01',
      '2026-07-31',
      'other',
      '%Vipin%',
      50,
      100,
    ]);
    assert.match(rows.sql, /u\.department_id = \$3/);
    assert.match(rows.sql, /u\.designation_id = \$4/);
    assert.match(rows.sql, /c\.final_status = \$5/);
    assert.match(rows.sql, /ar\.attendance_date >= \$6::date/);
    assert.match(rows.sql, /ar\.attendance_date <= \$7::date/);
    assert.match(
      rows.sql,
      /c\.reason_category = \$8 OR c\.reason_category IS NULL OR btrim\(c\.reason_category\) = ''/,
    );
    assert.match(rows.sql, /u\.name ILIKE \$9/);
    assert.match(rows.sql, /u\.emp_code, ''\) ILIKE \$9/);
    assert.match(rows.sql, /c\.reason, ''\) ILIKE \$9/);
    assert.doesNotMatch(rows.sql, /b\.name, ''\) ILIKE/);
    assert.doesNotMatch(rows.sql, /dept\.name, ''\) ILIKE/);
    assert.doesNotMatch(rows.sql, /desig\.name, ''\) ILIKE/);
    assert.match(rows.sql, /ORDER BY c\.created_at DESC, c\.id DESC/);
    assert.match(rows.sql, /LIMIT \$10 OFFSET \$11/);
    assert.doesNotMatch(exported.sql, /LIMIT|OFFSET/);
  });

  it('uses exact non-Other categories and preserves manager branch forcing', () => {
    const exact = helpers.buildCorrectionQueueFilter(AUTH, {
      reason_category: 'wrong_time',
    });
    assert.deepEqual(exact.params, [AUTH.tenantId, 'wrong_time']);
    assert.match(exact.fromWhere, /c\.reason_category = \$2/);
    assert.doesNotMatch(exact.fromWhere, /reason_category IS NULL|btrim\(c\.reason_category\)/);

    const manager = {
      ...AUTH,
      role: 'manager',
      branchId: BRANCH_ID,
    };
    const forced = helpers.buildCorrectionQueueFilter(manager, {
      branch_id: OTHER_BRANCH_ID,
      status_group: 'terminal',
    });
    assert.deepEqual(forced.params, [AUTH.tenantId, BRANCH_ID]);
    assert.match(forced.fromWhere, /c\.branch_id = \$2/);
    assert.match(
      forced.fromWhere,
      /c\.final_status IN \('branch_rejected', 'company_rejected', 'applied'\)/,
    );
    assert.equal(
      helpers.buildCorrectionQueueFilter({ ...manager, branchId: null }, {}).error,
      'no_branch_assigned',
    );
  });

  it('builds complete distinct catalogues from role/tab/date scope only', () => {
    const manager = {
      ...AUTH,
      role: 'manager',
      branchId: BRANCH_ID,
    };
    const queries = helpers.buildCorrectionFilterOptionsQueries(manager, {
      status_group: 'terminal',
      from: '2026-07-01',
      to: '2026-07-31',
      // Direct helper callers cannot accidentally collapse catalogues either.
      branch_id: OTHER_BRANCH_ID,
      department_id: DEPARTMENT_ID,
      designation_id: DESIGNATION_ID,
      reason_category: 'other',
      search: 'Vipin',
    });

    assert.deepEqual(Object.keys(queries), ['branches', 'departments', 'designations']);
    for (const built of Object.values(queries)) {
      assert.deepEqual(built.params, [
        AUTH.tenantId,
        BRANCH_ID,
        '2026-07-01',
        '2026-07-31',
      ]);
      assert.match(built.sql, /c\.branch_id = \$2/);
      assert.match(
        built.sql,
        /c\.final_status IN \('branch_rejected', 'company_rejected', 'applied'\)/,
      );
      assert.match(built.sql, /ar\.attendance_date >= \$3::date/);
      assert.match(built.sql, /ar\.attendance_date <= \$4::date/);
      assert.doesNotMatch(built.sql, /ILIKE|reason_category =|u\.department_id =|u\.designation_id =/);
      assert.doesNotMatch(built.sql, /LIMIT|OFFSET/);
    }
    assert.match(queries.branches.sql, /SELECT DISTINCT b\.id AS id/);
    assert.match(queries.departments.sql, /SELECT DISTINCT dept\.id AS id/);
    assert.match(queries.designations.sql, /SELECT DISTINCT desig\.id AS id/);
    assert.equal(
      helpers.buildCorrectionFilterOptionsQueries({ ...manager, branchId: null }, {}).error,
      'no_branch_assigned',
    );
  });

  it('registers filter-options before the correction id route', () => {
    const paths = attendance.stack
      .map((layer) => layer.route?.path)
      .filter(Boolean);
    assert.ok(paths.indexOf('/corrections/filter-options') >= 0);
    assert.ok(
      paths.indexOf('/corrections/filter-options') < paths.indexOf('/corrections/:id'),
      paths.join(', '),
    );
  });
});
