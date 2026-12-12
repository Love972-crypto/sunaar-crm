// ============================================================================
// GPStacking Phase 0 — the movement_tracking background-upload token (pure JWT, DB-free).
// ============================================================================
// The collector token is a SESSION-INDEPENDENT clone of the call_sync device token (so it never trips
// refresh-token reuse-detection → no forced logout). These tests pin the two properties that matter:
//   • it round-trips and carries purpose='movement_tracking' (+ the tenant/user/version claims), and
//   • verifyMovementToken REJECTS any non-movement token (access token, call_sync token) with a clear
//     wrong_purpose code — so a stray token can't slip past the movementSyncAuth purpose gate.
// (User-level revocation via deviceSyncTokenLive + the per-session active check are exercised by the
// Phase-2 ingest integration tests, where req.db + a live user row exist.)
// ============================================================================
const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const {
  signMovementToken, verifyMovementToken,
  signDeviceSyncToken, verifyDeviceSyncToken, signAccessToken, verifyAccessToken,
} = require('../src/middleware/auth');

const user = {
  id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
  tenant_id: 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb',
  branch_id: 'cccccccc-cccc-cccc-cccc-cccccccccccc',
  role: 'user',
  token_version: 3,
  name: 'Field Rep',
  email: 'rep@zzmv.invalid',
};

describe('GPStacking Phase 0 — movement_tracking token', () => {
  it('round-trips and carries purpose + the session id (mid) + tenant/user/version claims', () => {
    const claims = verifyMovementToken(signMovementToken(user, 'sess-abc'));
    assert.equal(claims.purpose, 'movement_tracking');
    assert.equal(claims.sub, user.id);
    assert.equal(claims.tid, user.tenant_id);
    assert.equal(claims.bid, user.branch_id);
    assert.equal(claims.mid, 'sess-abc'); // the session the token uploads for (revoked when it ends)
    assert.equal(Number(claims.ver), 3);
  });

  it('binds rotating purpose tokens to one device installation', () => {
    const callClaims = verifyDeviceSyncToken(signDeviceSyncToken(
      user, { expiresIn: '24h', deviceInstallId: 'android-install-01' }
    ));
    const movementClaims = verifyMovementToken(signMovementToken(
      user, 'sess-bound', { deviceInstallId: 'android-install-01' }
    ));
    assert.equal(callClaims.did, 'android-install-01');
    assert.equal(movementClaims.did, 'android-install-01');
  });

  it('rejects a normal access token (wrong_purpose)', () => {
    assert.throws(
      () => verifyMovementToken(signAccessToken(user)),
      (err) => err.code === 'wrong_purpose'
    );
  });

  it('rejects a call_sync device token (wrong_purpose) — the two purposes never cross', () => {
    assert.throws(
      () => verifyMovementToken(signDeviceSyncToken(user)),
      (err) => err.code === 'wrong_purpose'
    );
  });

  it('rejects a structurally invalid token', () => {
    assert.throws(() => verifyMovementToken('not.a.jwt'));
  });
});

// Phase-7 bug-bash regression: authRequired authenticates via verifyAccessToken and has NO
// purpose-token fallback (unlike callSyncAuth / movementSyncAuth). So verifyAccessToken MUST reject any
// purpose-scoped token — else a long-lived call_sync (180d) or movement (2d) token would be accepted as
// a full session on EVERY authRequired route for its whole TTL, bypassing deviceSyncTokenLive revocation
// (deactivation / role-or-branch change / password reset) and retaining stale elevated role claims.
describe('verifyAccessToken rejects purpose-scoped tokens (authRequired hardening)', () => {
  it('accepts a normal access token (no purpose claim)', () => {
    const claims = verifyAccessToken(signAccessToken(user));
    assert.equal(claims.sub, user.id);
    assert.equal(claims.purpose, undefined);
  });

  it('rejects a movement_tracking token (wrong_purpose)', () => {
    assert.throws(
      () => verifyAccessToken(signMovementToken(user, 'sess-x')),
      (err) => err.code === 'wrong_purpose'
    );
  });

  it('rejects a call_sync device token (wrong_purpose)', () => {
    assert.throws(
      () => verifyAccessToken(signDeviceSyncToken(user)),
      (err) => err.code === 'wrong_purpose'
    );
  });
});
