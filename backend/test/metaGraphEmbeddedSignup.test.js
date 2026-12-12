'use strict';

process.env.META_APP_ID = process.env.META_APP_ID || '1020276163723511';
process.env.META_APP_SECRET = process.env.META_APP_SECRET || 'test-meta-secret';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const metaGraph = require('../src/services/metaGraph');
const {
  clearPendingEmbeddedSignupVerifier,
  pendingEmbeddedSignupVerifierMatches,
  registerPendingEmbeddedSignupVerifier,
} = require('../src/services/whatsapp');

describe('Meta Graph embedded signup deadlines', () => {
  it('aborts a stalled code exchange at the supplied deadline', async () => {
    const originalFetch = global.fetch;
    global.fetch = async (_url, opts = {}) => new Promise((_resolve, reject) => {
      opts.signal.addEventListener('abort', () => {
        const err = new Error('aborted');
        err.name = 'AbortError';
        reject(err);
      }, { once: true });
    });

    try {
      await assert.rejects(
        metaGraph.exchangeEmbeddedSignupCode(
          'AQ-code-that-is-long-enough-for-the-test',
          'https://crm.anvatrix.org/whatsapp_embedded_signup_callback.html',
          15,
        ),
        (err) => {
          assert.ok(err instanceof metaGraph.GraphError);
          assert.equal(err.status, 504);
          assert.match(err.message, /timed out/);
          return true;
        },
      );
    } finally {
      global.fetch = originalFetch;
    }
  });

  it('keeps callback verifiers short-lived and explicitly clearable', () => {
    const tenantId = '00000000-0000-4000-8000-000000000001';
    const token = 'one-time-verifier';
    registerPendingEmbeddedSignupVerifier(tenantId, token, 30000);
    assert.equal(pendingEmbeddedSignupVerifierMatches(tenantId, token), true);
    assert.equal(pendingEmbeddedSignupVerifierMatches(tenantId, 'wrong'), false);
    clearPendingEmbeddedSignupVerifier(tenantId, token);
    assert.equal(pendingEmbeddedSignupVerifierMatches(tenantId, token), false);
  });
});
