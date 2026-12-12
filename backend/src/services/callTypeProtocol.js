'use strict';

const { z } = require('zod');

// Exact Android call-type protocol carried across the device -> API -> database boundary.
// Do not infer direction from duration: every value here has its own operational meaning.
const CALL_TYPES = Object.freeze([
  'incoming',
  'outgoing',
  'missed',
  'rejected',
  'blocked',
  'voicemail',
  'unknown',
]);

const callTypeSchema = z.enum(CALL_TYPES);
const RECORDABLE_CALL_TYPES = new Set(['incoming', 'outgoing']);

function isRecordableCallType(value) {
  return RECORDABLE_CALL_TYPES.has(value);
}

module.exports = {
  CALL_TYPES,
  callTypeSchema,
  isRecordableCallType,
};
