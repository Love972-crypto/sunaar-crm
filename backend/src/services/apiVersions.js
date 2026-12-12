'use strict';
// ============================================================================
// API versioning registry + response transformers (Day 138 · Sprint 28). Clients pin a dated
// version with the request header:
//
//     Anvatrix-Api-Version: YYYY-MM-DD
//
// The server's INTERNAL representation is ALWAYS the latest version. For an older requested
// version we peel back each breaking change with a registered "down" transformer (newest-first)
// until the payload matches what that version's client expects. No header → latest (so existing
// clients are unaffected); an unpublished version → 400 at the middleware (fail fast, never a
// silently-wrong shape). This is the date-based, additive scheme Stripe/GitHub use — a new dated
// entry + one transformer per breaking change, with no churn to handlers that didn't change.
// ============================================================================

// Published versions, ASCENDING. The LAST is the current/internal representation. Add a new dated
// entry (and the matching transformer below) whenever a response shape changes incompatibly.
const VERSIONS = ['2026-06-01', '2026-07-01'];
const LATEST = VERSIONS[VERSIONS.length - 1];

function isKnown(v) {
  return VERSIONS.includes(v);
}

// Per-resource downgrade transformers. Each entry: { since, down(payload) } where `down` converts a
// payload valid AT/AFTER `since` into the shape valid JUST BEFORE `since`. To render for a requested
// version R, apply every transformer whose `since` > R, in DESCENDING `since` order (peel newest
// changes first). ISO YYYY-MM-DD strings compare correctly lexicographically.
const TRANSFORMERS = {
  // webhook_subscription: multi-event subscriptions (event_types[]) shipped on 2026-07-01. A
  // 2026-06-01 client knows only a single `event_type` string — collapse the array to its first.
  webhook_subscription: [
    {
      since: '2026-07-01',
      down(p) {
        if (!p || typeof p !== 'object') return p;
        const out = { ...p };
        const list = Array.isArray(out.event_types) ? out.event_types : [];
        delete out.event_types;
        out.event_type = list.length ? list[0] : null;
        return out;
      },
    },
  ],
};

// Apply the downgrade chain for `resource` to `payload`, targeting req.apiVersion (default LATEST).
// Pure: returns a new object when it transforms, the original otherwise. Unknown resource → no-op.
function applyVersion(req, resource, payload) {
  const target = (req && req.apiVersion) || LATEST;
  if (target === LATEST) return payload; // fast path: the internal shape IS the latest
  const chain = TRANSFORMERS[resource];
  if (!chain || chain.length === 0) return payload;
  let out = payload;
  for (const t of [...chain].sort((a, b) => (a.since < b.since ? 1 : -1))) {
    if (t.since > target) out = t.down(out);
  }
  return out;
}

module.exports = { VERSIONS, LATEST, isKnown, applyVersion, TRANSFORMERS };
