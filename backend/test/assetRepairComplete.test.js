'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const assets = require('../src/services/assets');
const assetRoutes = require('../src/routes/assets');
const eventBus = require('../src/services/eventBus');

const TENANT_ID = '00000000-0000-4000-8000-000000000001';
const USER_ID = '00000000-0000-4000-8000-000000000002';
const ASSET_ID = '00000000-0000-4000-8000-000000000003';
const ASSIGNMENT_ID = '00000000-0000-4000-8000-000000000004';

const auth = {
  tenantId: TENANT_ID,
  userId: USER_ID,
  branchId: null,
  role: 'admin',
};

function repairDb({
  trackingMode = 'serialized',
  onHand = 0,
  assignmentQuantity = 1,
  revision = 4,
  openAssignment = false,
  pendingRepair = false,
  sentForRepair = true,
  repairCompleted = false,
} = {}) {
  const calls = [];
  const db = {
    calls,
    async query(sql, params) {
      calls.push({ sql, params });
      if (/^(SAVEPOINT|RELEASE SAVEPOINT|ROLLBACK TO SAVEPOINT)/.test(sql)) {
        return { rows: [] };
      }
      if (sql.includes('FROM anvatrix.asset_records ar')) {
        return { rows: [{
          id: ASSET_ID,
          tenant_id: TENANT_ID,
          tracking_mode: trackingMode,
          on_hand_quantity: String(onHand),
          operational_status: 'in_repair',
          revision,
          retired_at: null,
        }] };
      }
      if (sql.includes('FROM anvatrix.asset_assignments aa')) {
        return { rows: [{
          id: ASSIGNMENT_ID,
          tenant_id: TENANT_ID,
          asset_record_id: ASSET_ID,
          status: 'closed',
          quantity: String(assignmentQuantity),
        }] };
      }
      if (sql.includes('AS sent_for_repair')) {
        return { rows: [{ sent_for_repair: sentForRepair, repair_completed: repairCompleted }] };
      }
      if (sql.includes('FROM anvatrix.asset_assignments\n')) {
        return { rows: openAssignment ? [{ exists: 1 }] : [] };
      }
      if (sql.includes('FROM anvatrix.asset_events started')) {
        return { rows: pendingRepair ? [{ exists: 1 }] : [] };
      }
      if (sql.includes('UPDATE anvatrix.asset_records')) {
        return { rows: [{
          id: ASSET_ID,
          on_hand_quantity: String(params[2]),
          operational_status: params[3],
          revision: revision + 1,
        }] };
      }
      if (sql.includes('INSERT INTO anvatrix.asset_stock_movements')) {
        return { rows: [{ id: 'movement-1' }] };
      }
      if (sql.includes('INSERT INTO anvatrix.asset_events')) {
        return { rows: [{ id: 'event-1' }] };
      }
      throw new Error(`Unexpected SQL: ${sql}`);
    },
  };
  return db;
}

describe('asset repair completion', () => {
  it('atomically restores a serialized assignment and records its proof-linked ledger rows', async () => {
    const db = repairDb();
    const result = await assets.completeRepair(db, auth, ASSET_ID, {
      assignment_id: ASSIGNMENT_ID,
      expected_revision: 4,
      reason: 'Repair passed inspection',
    });

    assert.deepEqual(result, {
      asset: {
        id: ASSET_ID,
        on_hand_quantity: '1',
        operational_status: 'available',
        revision: 5,
      },
      repair: { assignment_id: ASSIGNMENT_ID, restored_quantity: 1 },
    });
    const assetRead = db.calls.find((call) => call.sql.includes('FROM anvatrix.asset_records ar'));
    const assignmentRead = db.calls.find((call) => call.sql.includes('FROM anvatrix.asset_assignments aa'));
    assert.match(assetRead.sql, /FOR UPDATE OF ar/);
    assert.match(assignmentRead.sql, /FOR UPDATE OF aa/);

    const update = db.calls.find((call) => call.sql.includes('UPDATE anvatrix.asset_records'));
    assert.deepEqual(update.params, [TENANT_ID, ASSET_ID, 1, 'available', USER_ID, 4]);
    const movement = db.calls.find((call) => call.sql.includes('INSERT INTO anvatrix.asset_stock_movements'));
    assert.equal(movement.params[2], ASSIGNMENT_ID);
    assert.equal(movement.params[3], 'return');
    assert.equal(movement.params[4], 1);
    assert.equal(movement.params[5], 1);
    const event = db.calls.find((call) => call.sql.includes('INSERT INTO anvatrix.asset_events'));
    assert.equal(event.params[2], ASSIGNMENT_ID);
    assert.equal(event.params[5], 'asset.repair_completed');
    assert.deepEqual(JSON.parse(event.params[7]), {
      assignment_id: ASSIGNMENT_ID,
      reason_category: 'repair_completed',
      status: 'available',
    });
    assert.equal(db.calls.at(-1).sql, 'RELEASE SAVEPOINT asset_repair_complete');
  });

  it('derives quantity availability from restored stock and open custody', async () => {
    const db = repairDb({
      trackingMode: 'quantity', onHand: 2, assignmentQuantity: 3, openAssignment: true,
    });
    const result = await assets.completeRepair(db, auth, ASSET_ID, {
      assignment_id: ASSIGNMENT_ID,
      expected_revision: 4,
      reason: 'Three repaired units received',
    });
    assert.equal(result.asset.on_hand_quantity, '5');
    assert.equal(result.asset.operational_status, 'partially_assigned');
    assert.equal(result.repair.restored_quantity, 3);
  });

  it('keeps a quantity SKU in repair while another proof-linked repair is unfinished', async () => {
    const db = repairDb({
      trackingMode: 'quantity', onHand: 2, assignmentQuantity: 3, pendingRepair: true,
    });
    const result = await assets.completeRepair(db, auth, ASSET_ID, {
      assignment_id: ASSIGNMENT_ID,
      expected_revision: 4,
      reason: 'One repair batch received',
    });
    assert.equal(result.asset.on_hand_quantity, '5');
    assert.equal(result.asset.operational_status, 'in_repair');
  });

  it('rejects duplicate completion before changing stock and rolls back the operation', async () => {
    const db = repairDb({ repairCompleted: true });
    await assert.rejects(
      assets.completeRepair(db, auth, ASSET_ID, {
        assignment_id: ASSIGNMENT_ID,
        expected_revision: 4,
        reason: 'Duplicate completion',
      }),
      (error) => error.status === 409 && error.code === 'repair_already_completed',
    );
    assert.ok(!db.calls.some((call) => call.sql.includes('UPDATE anvatrix.asset_records')));
    assert.equal(db.calls.at(-1).sql, 'ROLLBACK TO SAVEPOINT asset_repair_complete');
  });

  it('requires repair-complete instead of a generic in-repair to available patch', async () => {
    const db = repairDb();
    await assert.rejects(
      assets.patchAsset(db, auth, ASSET_ID, {
        expected_revision: 4,
        operational_status: 'available',
      }),
      (error) => error.status === 409 && error.code === 'repair_complete_required',
    );
    assert.ok(!db.calls.some((call) => call.sql.includes('UPDATE anvatrix.asset_records')));
    assert.equal(db.calls.at(-1).sql, 'ROLLBACK TO SAVEPOINT asset_patch');
  });

  it('rejects positive generic stock adjustments while repair quantity is pending', async () => {
    const db = repairDb({ trackingMode: 'quantity', onHand: 2, assignmentQuantity: 3 });
    await assert.rejects(
      assets.adjustStock(db, auth, ASSET_ID, {
        expected_revision: 4,
        movement_type: 'adjustment',
        quantity_delta: 3,
        reason: 'Cannot bypass repair completion',
      }),
      (error) => error.status === 409 && error.code === 'repair_stock_adjustment_forbidden',
    );
    assert.ok(!db.calls.some((call) => call.sql.includes('UPDATE anvatrix.asset_records')));
    assert.ok(!db.calls.some((call) => call.sql.includes('INSERT INTO anvatrix.asset_stock_movements')));
    assert.equal(db.calls.at(-1).sql, 'ROLLBACK TO SAVEPOINT asset_stock_adjust');
  });

  it('requires a prior sent-for-repair custody event before restoring stock', async () => {
    const db = repairDb({ sentForRepair: false });
    await assert.rejects(
      assets.completeRepair(db, auth, ASSET_ID, {
        assignment_id: ASSIGNMENT_ID,
        expected_revision: 4,
        reason: 'No matching repair custody event',
      }),
      (error) => error.status === 409 && error.code === 'assignment_not_sent_for_repair',
    );
    assert.ok(!db.calls.some((call) => call.sql.includes('UPDATE anvatrix.asset_records')));
    assert.equal(db.calls.at(-1).sql, 'ROLLBACK TO SAVEPOINT asset_repair_complete');
  });

  it('exposes a strict revision-safe route contract and a registered domain event', () => {
    assert.equal(assetRoutes.__assetTest.repairCompleteSchema.safeParse({
      assignment_id: ASSIGNMENT_ID,
      expected_revision: 4,
      reason: 'Repair completed',
    }).success, true);
    assert.equal(assetRoutes.__assetTest.repairCompleteSchema.safeParse({
      assignment_id: ASSIGNMENT_ID,
      expected_revision: 4,
    }).success, false);
    assert.equal(eventBus.isKnownEventType('asset.repair_completed'), true);
  });
});
