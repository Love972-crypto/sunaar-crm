'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const {
  applyAssetRecoveries,
  snapshotIsCurrent,
  outstandingClearance,
  applyPaidRecoveries,
} = require('../src/services/assetFnf');

describe('asset recovery FnF allocation', () => {
  it('runs after existing deductions, never makes net negative, and snapshots zero allocations', () => {
    const result = applyAssetRecoveries({
      recoveries: [{ key: 'loan_recovery', amount: 3000 }],
      recoveries_total: 3000,
      net_settled: 2500,
      recovery_applied: { loans: [{ loan_id: 'loan-1', amount: 3000 }] },
    }, [
      { id: 'recovery-b', outstanding_amount: '2000.00', revision: 4 },
      { id: 'recovery-a', outstanding_amount: '1500.00', revision: 2 },
    ]);

    assert.equal(result.asset_recovery, 2500);
    assert.equal(result.recoveries_total, 5500);
    assert.equal(result.net_settled, 0);
    assert.equal(result.asset_recovery_rolled_forward, 1000);
    assert.deepEqual(result.recovery_applied.assets, [
      { recovery_id: 'recovery-a', amount: '1500.00', outstanding_amount: '1500.00', revision: 2 },
      { recovery_id: 'recovery-b', amount: '1000.00', outstanding_amount: '2000.00', revision: 4 },
    ]);
    assert.deepEqual(result.recovery_applied.loans, [{ loan_id: 'loan-1', amount: 3000 }]);
  });

  it('keeps every eligible debt in the snapshot even when no settlement room remains', () => {
    const result = applyAssetRecoveries({ net_settled: 0, recoveries: [], recoveries_total: 0 }, [
      { id: 'recovery-a', outstanding_amount: 900, revision: 1 },
    ]);
    assert.equal(result.recovery_applied.assets[0].amount, '0.00');
    assert.equal(result.asset_recovery_rolled_forward, 900);
  });
});

describe('asset recovery FnF drift and paid ledger', () => {
  it('uses the assignment frozen return policy even after the live type policy changes', async () => {
    const assignment = {
      assignment_id: 'a1', status: 'active', closure_reason: null,
      asset_code: 'AST-1', asset_type: 'Laptop',
    };
    const calls = [];
    const db = {
      async query(sql, params) {
        calls.push({ sql, params });
        if (sql.includes('to_regclass')) {
          return { rows: [{ assignments: 'a', recoveries: 'r', applications: 'p' }] };
        }
        // The live type may now be optional. Historical custody remains blocking
        // only when the assignment's published schema-version policy is consulted.
        if (sql.includes("sv.type_config->>'return_policy'")) return { rows: [assignment] };
        return { rows: [] };
      },
    };

    assert.deepEqual(await outstandingClearance(db, 'tenant-1', 'employee-1'), [assignment]);
    const clearance = calls.find((call) => call.sql.includes('FROM anvatrix.asset_assignments a'));
    assert.deepEqual(clearance.params, ['tenant-1', 'employee-1']);
    assert.match(clearance.sql, /LEFT JOIN anvatrix\.asset_schema_versions sv/);
    assert.match(
      clearance.sql,
      /COALESCE\(NULLIF\(sv\.type_config->>'return_policy', ''\), t\.return_policy\) = 'required'/,
    );
  });

  it('detects a revision/outstanding change after recompute', async () => {
    const db = {
      async query(sql) {
        if (sql.includes('to_regclass')) return { rows: [{ assignments: 'a', recoveries: 'r', applications: 'p' }] };
        return { rows: [{ recovery_id: 'r1', outstanding_amount: '450.00', revision: 3 }] };
      },
    };
    assert.equal(await snapshotIsCurrent(db, 't1', 'u1', {
      assets: [{ recovery_id: 'r1', outstanding_amount: '500.00', amount: '500.00', revision: 2 }],
    }), false);
  });

  it('inserts once and clamps the paid application to live outstanding', async () => {
    const calls = [];
    const db = {
      async query(sql, params) {
        calls.push({ sql, params });
        if (sql.includes('to_regclass')) return { rows: [{ assignments: 'a', recoveries: 'r', applications: 'p' }] };
        if (sql.includes('FROM anvatrix.fnf_settlements')) {
          return { rows: [{ user_id: 'u1', recovery_applied: { assets: [
            { recovery_id: 'r1', amount: '500.00', outstanding_amount: '500.00', revision: 1 },
          ] } }] };
        }
        if (sql.includes('FOR UPDATE')) return { rows: [{ outstanding_amount: '300.00', status: 'approved' }] };
        if (sql.includes('INSERT INTO anvatrix.asset_recovery_applications')) return { rows: [{ id: 'app1' }], rowCount: 1 };
        return { rows: [], rowCount: 1 };
      },
    };

    await applyPaidRecoveries(db, 't1', 'fnf1', 'admin1');
    const insert = calls.find((call) => call.sql.includes('INSERT INTO anvatrix.asset_recovery_applications'));
    assert.equal(insert.params[3], 300);
    const update = calls.find((call) => call.sql.includes('UPDATE anvatrix.asset_recoveries'));
    assert.equal(update.params[2], 300);
  });
});
