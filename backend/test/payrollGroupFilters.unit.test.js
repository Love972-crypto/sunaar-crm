'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { __test } = require('../src/routes/payrollGroups');

const TENANT_ID = '11111111-1111-1111-1111-111111111111';

function responseRecorder() {
  return {
    statusCode: 200,
    body: null,
    status(code) {
      this.statusCode = code;
      return this;
    },
    json(body) {
      this.body = body;
      return this;
    },
  };
}

function normalize(value) {
  return value.replace(/\s+/g, ' ').trim();
}

function rowWhere(sql) {
  const match = sql.match(
    /FROM anvatrix\.payroll_groups g\s+WHERE ([\s\S]+?)\s+ORDER BY/,
  );
  assert.ok(match, sql);
  return normalize(match[1]);
}

function countWhere(sql) {
  const match = sql.match(/FROM anvatrix\.payroll_groups g\s+WHERE ([\s\S]+)$/);
  assert.ok(match, sql);
  return normalize(match[1]);
}

describe('Payroll Groups registry filters', () => {
  it('rejects unsupported policy values before touching the database', async () => {
    let queried = false;
    const req = {
      query: { daily_wage_basis: 'lunar_cycle', epf_enabled: 'yes' },
      auth: { tenantId: TENANT_ID },
      db: {
        async query() {
          queried = true;
          return { rows: [] };
        },
      },
    };
    const res = responseRecorder();

    await __test.listPayrollGroups(req, res, (error) => {
      throw error;
    });

    assert.equal(res.statusCode, 400);
    assert.equal(res.body.error, 'invalid_query');
    assert.equal(queried, false);
  });

  it('applies search/policy/status to rows and an independent exact COUNT before paging', async () => {
    const calls = [];
    const req = {
      query: {
        search: '  Factory  ',
        daily_wage_basis: 'working_days',
        epf_enabled: 'true',
        esi_enabled: 'false',
        is_active: 'false',
        page: '2',
        limit: '50',
      },
      auth: { tenantId: TENANT_ID },
      db: {
        async query(sql, params = []) {
          calls.push({ sql, params: [...params] });
          if (sql.includes('to_regclass')) {
            return { rows: [{ t: 'anvatrix.payroll_groups' }] };
          }
          if (sql.includes('count(*)::int AS total')) {
            return { rows: [{ total: 73 }] };
          }
          if (sql.includes('ORDER BY g.is_active')) return { rows: [] };
          throw new Error(`Unexpected SQL: ${sql}`);
        },
      },
    };
    const res = responseRecorder();
    let nextError = null;

    await __test.listPayrollGroups(req, res, (error) => {
      nextError = error;
    });

    assert.equal(nextError, null);
    assert.equal(res.statusCode, 200);
    assert.equal(res.body.total, 73);
    assert.equal(res.body.page, 2);
    assert.equal(res.body.limit, 50);

    const rows = calls.find((call) => call.sql.includes('ORDER BY g.is_active'));
    const count = calls.find((call) => call.sql.includes('count(*)::int AS total'));
    assert.ok(rows);
    assert.ok(count);
    assert.equal(rowWhere(rows.sql), countWhere(count.sql));
    assert.deepEqual(count.params, rows.params.slice(0, -2));
    assert.deepEqual(rows.params, [
      TENANT_ID,
      '%Factory%',
      'working_days',
      true,
      false,
      50,
      50,
    ]);
    assert.match(rows.sql, /g\.name ILIKE \$2/);
    assert.match(rows.sql, /daily_wage_basis[^]*= \$3/);
    assert.match(rows.sql, /pf_enabled[^]*= \$4/);
    assert.match(rows.sql, /esi_enabled[^]*= \$5/);
    assert.match(rows.sql, /g\.is_active = FALSE/);
    assert.ok(rows.sql.indexOf('g.is_active = FALSE') < rows.sql.indexOf('LIMIT $6'));
    assert.match(rows.sql, /ORDER BY g\.is_active DESC, g\.name ASC, g\.id ASC/);
    assert.doesNotMatch(rows.sql, /COUNT\(\*\) OVER\(\)/);
  });
});
