'use strict';

const { test } = require('node:test');
const assert = require('node:assert/strict');
const {
  parseHrRange,
  fetchDailyPunch,
  fetchWorkingHours,
  fetchLeaveTaken,
  fetchCorrectionReport,
  fetchOvertimeReport,
} = require('../src/routes/reports');

const TENANT = '11111111-1111-1111-1111-111111111111';
const BRANCH = '22222222-2222-2222-2222-222222222222';

function captureDb() {
  const calls = [];
  return {
    calls,
    query: async (sql, params) => {
      calls.push({ sql, params });
      return { rows: [] };
    },
  };
}

test('parseHrRange accepts exact paging/filter values and rejects unknown status', () => {
  const parsed = parseHrRange({
    from: '2026-07-01',
    to: '2026-07-13',
    page: '2',
    limit: '50',
    search: 'Asha',
    status: 'late',
  });
  assert.equal(parsed.page, 2);
  assert.equal(parsed.limit, 50);
  assert.equal(parsed.search, 'Asha');
  assert.equal(parsed.status, 'late');
  assert.equal(
    parseHrRange({
      from: '2026-07-01',
      to: '2026-07-13',
      status: 'invented',
    }).error,
    'invalid_query'
  );
});

test('Daily Punch applies search/status before exact window count and stable paging', async () => {
  const db = captureDb();
  await fetchDailyPunch(db, TENANT, [BRANCH], '2026-07-01', '2026-07-13', null, {
    search: 'Asha',
    status: 'late',
    page: 2,
    limit: 50,
  });
  const { sql, params } = db.calls[0];
  assert.match(sql, /COUNT\(\*\) OVER\(\).*report_total_count/s);
  assert.match(sql, /u\.name ILIKE \$6/);
  assert.match(sql, /ar\.status = \$7/);
  assert.ok(sql.indexOf('ar.status = $7') < sql.indexOf('LIMIT $8'));
  assert.match(sql, /ORDER BY u\.name ASC, u\.id ASC, ar\.attendance_date ASC, ar\.id ASC/);
  assert.deepEqual(params.slice(-4), ['%Asha%', 'late', 50, 50]);
});

test('Working Hours windows full filtered totals before LIMIT', async () => {
  const db = captureDb();
  await fetchWorkingHours(db, TENANT, [BRANCH], '2026-07-01', '2026-07-13', null, {
    search: 'E001',
    page: 1,
    limit: 50,
  });
  const { sql } = db.calls[0];
  assert.match(sql, /WITH grouped AS/);
  assert.match(sql, /SUM\(worked_minutes\) OVER\(\).*report_total_worked_minutes/s);
  assert.ok(sql.indexOf('u.emp_code ILIKE $6') < sql.indexOf('GROUP BY'));
  assert.ok(sql.indexOf('report_total_worked_minutes') < sql.indexOf('LIMIT $7'));
});

test('Leave Taken applies type/paid/search before count and keeps deterministic grouping', async () => {
  const db = captureDb();
  await fetchLeaveTaken(db, TENANT, [BRANCH], '2026-07-01', '2026-07-13', null, {
    search: 'Casual',
    leave_type: 'Casual Leave',
    paid: 'true',
    page: 3,
    limit: 50,
  });
  const { sql, params } = db.calls[0];
  assert.match(sql, /lt\.name = \$7/);
  assert.match(sql, /lt\.is_paid = \$8::boolean/);
  assert.match(sql, /COUNT\(\*\) OVER\(\).*report_total_count/s);
  assert.match(sql, /leave_type_name ASC, leave_type_id ASC/);
  assert.deepEqual(params.slice(-4), ['Casual Leave', true, 50, 100]);
});

test('Corrections category/search predicates feed both window totals and rows', async () => {
  const db = captureDb();
  await fetchCorrectionReport(db, TENANT, [BRANCH], '2026-07-01', '2026-07-13', null, {
    search: 'forgot',
    reason_category: 'forgot_punch',
    page: 1,
    limit: 50,
  });
  const { sql, params } = db.calls[0];
  assert.match(sql, /reason_category, 'other'\) = \$6/);
  assert.match(sql, /= ANY\(\$7::text\[\]\)/);
  assert.match(sql, /SUM\(total\) OVER\(\).*report_total_corrections/s);
  assert.deepEqual(params[5], 'forgot_punch');
  assert.deepEqual(params[6], ['forgot_punch']);
});

test('Overtime search is inside grouped scope and export omits page LIMIT', async () => {
  const db = captureDb();
  await fetchOvertimeReport(db, TENANT, [BRANCH], '2026-07-01', '2026-07-13', null, {
    search: 'HQ',
    page: 2,
    limit: 50,
  });
  assert.match(db.calls[0].sql, /SUM\(overtime_minutes\) OVER\(\).*report_total_overtime_minutes/s);
  assert.match(db.calls[0].sql, /ORDER BY name ASC, user_id ASC/);
  assert.match(db.calls[0].sql, /LIMIT \$7 OFFSET \$8/);

  const exportDb = captureDb();
  await fetchOvertimeReport(exportDb, TENANT, [BRANCH], '2026-07-01', '2026-07-13', null, {
    search: 'HQ',
    paginate: false,
  });
  assert.doesNotMatch(exportDb.calls[0].sql, /\bLIMIT\b/);
  assert.equal(exportDb.calls[0].params.at(-1), '%HQ%');
});
