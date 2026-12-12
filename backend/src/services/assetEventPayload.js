'use strict';

// Asset domain events are intentionally metadata-only. Keep this allowlist
// narrower than the lifecycle rows so custom values, attachment IDs, serials,
// IMEIs and recovery amounts cannot enter audit/automation event payloads.
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const CATEGORY_KEYS = new Set(['status', 'reason_category']);

function failure(key) {
  const error = new Error('unsafe_asset_event_payload');
  error.code = 'unsafe_asset_event_payload';
  error.key = key;
  return error;
}

function safeAssetEventPayload(payload = {}) {
  if (!payload || typeof payload !== 'object' || Array.isArray(payload)) throw failure('_payload');
  const safe = {};
  for (const [key, value] of Object.entries(payload)) {
    if (value == null) continue;
    if (key.endsWith('_id')) {
      if (typeof value !== 'string' || !UUID_RE.test(value)) throw failure(key);
      safe[key] = value;
      continue;
    }
    if (CATEGORY_KEYS.has(key)) {
      if (typeof value !== 'string' || value.length === 0 || value.length > 80) throw failure(key);
      safe[key] = value;
      continue;
    }
    throw failure(key);
  }
  return safe;
}

module.exports = { safeAssetEventPayload };
