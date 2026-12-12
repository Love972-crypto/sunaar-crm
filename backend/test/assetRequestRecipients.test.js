'use strict';

const { it } = require('node:test');
const assert = require('node:assert/strict');

const requestRoutes = require('../src/routes/assetRequests');

const TENANT_ID = '00000000-0000-4000-8000-000000000001';
const BRANCH_ID = '00000000-0000-4000-8000-000000000002';

it('tenant-pins asset request notification recipients before applying role and branch scope', async () => {
  const calls = [];
  const db = {
    async query(sql, params) {
      calls.push({ sql, params });
      return { rows: [{ id: 'admin-1' }, { id: 'manager-1' }] };
    },
  };

  assert.deepEqual(
    await requestRoutes.__assetTest.approverRecipients(db, TENANT_ID, BRANCH_ID),
    ['admin-1', 'manager-1'],
  );
  assert.equal(calls.length, 1);
  assert.deepEqual(calls[0].params, [TENANT_ID, BRANCH_ID]);
  assert.match(calls[0].sql, /WHERE tenant_id=\$1 AND is_active/);
  assert.match(calls[0].sql, /role='manager' AND branch_id=\$2/);
});
