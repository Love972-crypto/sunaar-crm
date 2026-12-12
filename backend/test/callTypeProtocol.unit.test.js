'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const {
  CALL_TYPES,
  callTypeSchema,
  isRecordableCallType,
} = require('../src/services/callTypeProtocol');

const EXACT_TYPES = [
  'incoming',
  'outgoing',
  'missed',
  'rejected',
  'blocked',
  'voicemail',
  'unknown',
];

describe('exact call-type protocol', () => {
  it('accepts exactly the seven device/API call types', () => {
    assert.deepEqual(CALL_TYPES, EXACT_TYPES);
    assert.equal(Object.isFrozen(CALL_TYPES), true);
    for (const type of EXACT_TYPES) {
      assert.equal(callTypeSchema.safeParse(type).success, true, `${type} must be accepted`);
    }
    for (const value of ['declined', 'MISSED', '', null, 1]) {
      assert.equal(callTypeSchema.safeParse(value).success, false, `${String(value)} must be rejected`);
    }
  });

  it('allows recordings only for incoming and outgoing calls', () => {
    for (const type of EXACT_TYPES) {
      assert.equal(
        isRecordableCallType(type),
        type === 'incoming' || type === 'outgoing',
        `${type} recordability must match the protocol`,
      );
    }
  });
});
