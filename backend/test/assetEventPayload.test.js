'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { safeAssetEventPayload } = require('../src/services/assetEventPayload');

const ID = '11111111-1111-4111-8111-111111111111';

describe('asset event payload privacy boundary', () => {
  it('accepts only opaque IDs, status and a bounded reason category', () => {
    assert.deepEqual(safeAssetEventPayload({
      assignment_id: ID,
      status: 'closed',
      reason_category: 'returned_to_stock',
      optional: null,
    }), {
      assignment_id: ID,
      status: 'closed',
      reason_category: 'returned_to_stock',
    });
  });

  it('rejects custom values, file references, identifiers and financial details', () => {
    for (const payload of [
      { field_values: { secret: 'value' } },
      { attachment_ids: [ID] },
      { serial_number: 'SN-123' },
      { imei: '123456789012345' },
      { amount: '1000.00' },
      { assignment_id: 'employee-readable-code' },
    ]) {
      assert.throws(
        () => safeAssetEventPayload(payload),
        (error) => error.code === 'unsafe_asset_event_payload',
      );
    }
  });
});
