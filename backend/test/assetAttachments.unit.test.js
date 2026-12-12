'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const route = require('../src/routes/assetAttachments');
const { loadField, mayUpload, ownerInScope } = route.__assetAttachmentTest;

const TENANT_ID = '00000000-0000-4000-8000-000000000001';
const USER_ID = '00000000-0000-4000-8000-000000000002';
const EVENT_ID = '00000000-0000-4000-8000-000000000003';
const BRANCH_ID = '00000000-0000-4000-8000-000000000004';

function request(role, row, { userId = USER_ID, branchId = BRANCH_ID } = {}) {
  const calls = [];
  return {
    req: {
      auth: { tenantId: TENANT_ID, userId, branchId, role },
      db: {
        query: async (sql, params) => {
          calls.push({ sql, params });
          return { rows: row ? [row] : [] };
        },
      },
    },
    calls,
  };
}

const eventAttachment = {
  owner_type: 'event',
  owner_id: EVENT_ID,
  visibility: 'assigned_employee_manager_admin',
  uploaded_by: USER_ID,
};

describe('asset attachment event ownership scope', () => {
  it('resolves a lifecycle event through tenant-scoped assignment/request/asset links', async () => {
    const { req, calls } = request('manager', {
      employee_id: USER_ID, branch_id: BRANCH_ID, asset_assigned_to_caller: false,
    });
    assert.equal(await ownerInScope(req, eventAttachment), true);
    assert.equal(calls.length, 1);
    assert.deepEqual(calls[0].params, [TENANT_ID, EVENT_ID, USER_ID]);
    assert.match(calls[0].sql, /FROM anvatrix\.asset_events ae/);
    assert.match(calls[0].sql, /ae\.tenant_id = \$1 AND ae\.id = \$2/);
    assert.match(calls[0].sql, /aa\.tenant_id = ae\.tenant_id/);
    assert.match(calls[0].sql, /aq\.tenant_id = ae\.tenant_id/);
  });

  it('allows only the linked/assigned employee for employee-visible evidence', async () => {
    const direct = request('user', {
      employee_id: USER_ID, branch_id: BRANCH_ID, asset_assigned_to_caller: false,
    });
    assert.equal(await ownerInScope(direct.req, eventAttachment), true);

    const currentCustodian = request('user', {
      employee_id: null, branch_id: BRANCH_ID, asset_assigned_to_caller: true,
    });
    assert.equal(await ownerInScope(currentCustodian.req, eventAttachment), true);

    const outsider = request('user', {
      employee_id: '00000000-0000-4000-8000-000000000099',
      branch_id: BRANCH_ID,
      asset_assigned_to_caller: false,
    });
    assert.equal(await ownerInScope(outsider.req, eventAttachment), false);
  });

  it('keeps admin-only and out-of-scope evidence hidden', async () => {
    const hidden = request('manager', {
      employee_id: USER_ID, branch_id: BRANCH_ID, asset_assigned_to_caller: false,
    });
    assert.equal(await ownerInScope(hidden.req, {
      ...eventAttachment, visibility: 'admin_only',
    }), false);
    assert.equal(hidden.calls.length, 0);

    const wrongBranch = request('manager', {
      employee_id: USER_ID,
      branch_id: '00000000-0000-4000-8000-000000000099',
      asset_assigned_to_caller: false,
    });
    assert.equal(await ownerInScope(wrongBranch.req, eventAttachment), false);

    const missing = request('user', null);
    assert.equal(await ownerInScope(missing.req, eventAttachment), false);
  });
});

describe('asset attachment upload policy', () => {
  const employeeField = {
    employee_input: true,
    visibility: 'assigned_employee_manager_admin',
  };

  it('allows employee-input evidence for users and managers, but not hidden fields', () => {
    assert.equal(mayUpload({ role: 'user' }, employeeField), true);
    assert.equal(mayUpload({ role: 'manager' }, employeeField), true);
    assert.equal(mayUpload({ role: 'manager' }, { ...employeeField, employee_input: false }), false);
    assert.equal(mayUpload({ role: 'user' }, { ...employeeField, visibility: 'manager_admin' }), false);
    assert.equal(mayUpload({ role: 'admin' }, { employee_input: false, visibility: 'admin_only' }), true);
  });

  it('accepts upload fields only from immutable published schema versions', async () => {
    const calls = [];
    const db = {
      async query(sql, params) {
        calls.push({ sql, params });
        return { rows: [] };
      },
    };
    assert.equal(await loadField(db, TENANT_ID, EVENT_ID), null);
    assert.match(calls[0].sql, /sv\.status = 'published'/);
    assert.deepEqual(calls[0].params, [TENANT_ID, EVENT_ID]);
  });
});

describe('asset attachment historical and quantity scope', () => {
  const visible = {
    owner_id: EVENT_ID,
    visibility: 'assigned_employee_manager_admin',
    uploaded_by: USER_ID,
  };

  it('uses assignment and request branch snapshots for manager access', async () => {
    const assignment = request('manager', { employee_id: USER_ID, branch_id: BRANCH_ID });
    assert.equal(await ownerInScope(assignment.req, {
      ...visible, owner_type: 'assignment',
    }), true);
    assert.match(assignment.calls[0].sql, /SELECT aa\.employee_id, aa\.branch_id/);
    assert.doesNotMatch(assignment.calls[0].sql, /asset_records/);

    const assetRequest = request('manager', { employee_id: USER_ID, branch_id: BRANCH_ID });
    assert.equal(await ownerInScope(assetRequest.req, {
      ...visible, owner_type: 'request',
    }), true);
    assert.match(assetRequest.calls[0].sql, /SELECT aq\.employee_id, aq\.branch_id/);
    assert.doesNotMatch(assetRequest.calls[0].sql, /asset_records|asset_assignments/);
  });

  it('checks every open custodian for employee-visible quantity asset files', async () => {
    const assigned = request('user', {
      branch_id: BRANCH_ID, asset_assigned_to_caller: true,
    });
    assert.equal(await ownerInScope(assigned.req, {
      ...visible, owner_type: 'asset',
    }), true);
    assert.deepEqual(assigned.calls[0].params, [TENANT_ID, EVENT_ID, USER_ID]);
    assert.match(assigned.calls[0].sql, /EXISTS\s*\(/);
    assert.match(assigned.calls[0].sql, /own_aa\.employee_id = \$3/);

    const outsider = request('user', {
      branch_id: BRANCH_ID, asset_assigned_to_caller: false,
    });
    assert.equal(await ownerInScope(outsider.req, {
      ...visible, owner_type: 'asset',
    }), false);
  });

  it('fails closed when a claimed attachment has unknown field visibility', async () => {
    const scoped = request('manager', { employee_id: USER_ID, branch_id: BRANCH_ID });
    assert.equal(await ownerInScope(scoped.req, {
      ...visible, owner_type: 'assignment', visibility: null,
    }), false);
    assert.equal(scoped.calls.length, 0);
  });
});
