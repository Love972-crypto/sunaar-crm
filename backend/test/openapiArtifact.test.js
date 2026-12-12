'use strict';
// D207 — OpenAPI drift guard. The committed docs/openapi.json must match what
// buildOpenApiDocument() produces, so a route/schema change without a follow-up
// `npm run openapi` fails here instead of silently shipping a stale integrator spec.
//
// Compared by DEEP-EQUAL of the PARSED JSON, never byte-for-byte: this repo runs
// core.autocrlf=true with no .gitattributes, so the on-disk file may carry CRLF while
// JSON.stringify emits LF — a byte compare would false-fail on every Windows checkout.
const { describe, it } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const { buildOpenApiDocument } = require('../src/openapi');

const ARTIFACT = path.join(__dirname, '..', 'docs', 'openapi.json');

describe('OpenAPI artifact', () => {
  it('docs/openapi.json is in sync with buildOpenApiDocument() (run `npm run openapi` if this fails)', () => {
    const onDisk = JSON.parse(fs.readFileSync(ARTIFACT, 'utf8'));
    const live = buildOpenApiDocument();
    assert.deepEqual(onDisk, live, 'docs/openapi.json is stale — regenerate with `npm run openapi`');
  });

  it('publishes ONLY the integrator surface — no platform/SCIM/white-label/internal paths leak', () => {
    const doc = buildOpenApiDocument();
    const paths = Object.keys(doc.paths || {});
    assert.ok(paths.length > 0, 'spec has paths');
    const forbidden = ['/platform/', '/scim/', '/v1/white-label', '/v1/silo', '/v1/scim-config', '/v1/sso-config'];
    for (const p of paths) {
      for (const bad of forbidden) {
        assert.ok(!p.includes(bad), `internal surface leaked into the public spec: ${p}`);
      }
    }
    // and the integrator essentials ARE present
    for (const need of ['/auth/login', '/v1/customers', '/v1/public/lead-webhooks/{token}', '/v1/webhook-deliveries']) {
      assert.ok(paths.includes(need), `expected ${need} in the published spec`);
    }
  });

  it('info.version is the GA 1.0.0 and production server is listed', () => {
    const doc = buildOpenApiDocument();
    assert.equal(doc.info.version, '1.0.0');
    assert.ok((doc.servers || []).some((s) => s.url === 'https://crmapi.anvatrix.org'));
  });
});
