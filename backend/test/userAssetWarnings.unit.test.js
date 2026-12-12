'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const {
  OPEN_ASSIGNMENT_STATUSES,
  getDeactivationAssetWarning,
} = require('../src/services/userAssetWarnings');

const TENANT_ID = '00000000-0000-4000-8000-000000000001';
const EMPLOYEE_ID = '00000000-0000-4000-8000-000000000002';

describe('employee deactivation asset warning', () => {
  it('counts only tenant/employee open return-required assignments', async () => {
    const calls = [];
    const db = {
      query: async (sql, params) => {
        calls.push({ sql, params });
        if (sql.includes('to_regclass')) {
          return { rows: [{ assignments: 'asset_assignments', records: 'asset_records', types: 'asset_types' }] };
        }
        if (sql.includes('count(*)::int')) return { rows: [{ count: 3 }] };
        return { rows: [] };
      },
    };

    const result = await getDeactivationAssetWarning(db, TENANT_ID, EMPLOYEE_ID);
    assert.deepEqual(result, {
      code: 'outstanding_return_required_assets',
      count: 3,
      blocking: false,
      check_completed: true,
    });
    const countCall = calls.find((call) => call.sql.includes('count(*)::int'));
    assert.deepEqual(countCall.params, [TENANT_ID, EMPLOYEE_ID, OPEN_ASSIGNMENT_STATUSES]);
    assert.match(countCall.sql, /aa\.tenant_id=\$1 AND aa\.employee_id=\$2/);
    assert.match(countCall.sql, /LEFT JOIN anvatrix\.asset_schema_versions sv/);
    assert.match(
      countCall.sql,
      /COALESCE\(NULLIF\(sv\.type_config->>'return_policy',''\), at\.return_policy\)='required'/,
    );
    assert.match(countCall.sql, /aa\.status=ANY\(\$3::text\[\]\)/);
  });

  it('keeps deactivation non-blocking before the asset migration is applied', async () => {
    const sql = [];
    const db = {
      query: async (statement) => {
        sql.push(statement);
        if (statement.includes('to_regclass')) {
          return { rows: [{ assignments: null, records: null, types: null }] };
        }
        return { rows: [] };
      },
    };
    const result = await getDeactivationAssetWarning(db, TENANT_ID, EMPLOYEE_ID);
    assert.deepEqual(result, {
      code: 'outstanding_return_required_assets', count: 0,
      blocking: false, check_completed: false,
    });
    assert.equal(sql.length, 3);
    assert.equal(sql[0], 'SAVEPOINT user_asset_deactivation_warning');
    assert.match(sql[1], /to_regclass\('anvatrix\.asset_assignments'\)/);
    assert.equal(sql[2], 'RELEASE SAVEPOINT user_asset_deactivation_warning');
  });

  it('rolls back a failed advisory lookup and never rejects deactivation', async () => {
    const sql = [];
    const db = {
      query: async (statement) => {
        sql.push(statement);
        if (statement.includes('to_regclass')) {
          return { rows: [{ assignments: 'a', records: 'r', types: 't' }] };
        }
        if (statement.includes('count(*)::int')) throw new Error('temporary database fault');
        return { rows: [] };
      },
    };
    const result = await getDeactivationAssetWarning(db, TENANT_ID, EMPLOYEE_ID);
    assert.equal(result.blocking, false);
    assert.equal(result.count, 0);
    assert.equal(result.check_completed, false);
    assert.ok(sql.includes('ROLLBACK TO SAVEPOINT user_asset_deactivation_warning'));
    assert.equal(sql.at(-1), 'RELEASE SAVEPOINT user_asset_deactivation_warning');
  });
});
