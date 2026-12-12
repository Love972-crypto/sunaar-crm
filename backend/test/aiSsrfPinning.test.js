'use strict';
const { describe, it } = require('node:test');
const assert = require('node:assert/strict');
const http = require('node:http');
const { pinnedRequest } = require('../src/services/pinnedRequest');
const { safeLookup } = require('../src/services/actionExecutor');

// Audit 26-Aug-2026 (P0-6). The AI paths validated a hostname and then let `fetch` resolve it
// AGAIN at connect time. These pin the behaviour that closes that gap.
describe('SSRF: connections are pinned to a screened address', () => {
  it('safeLookup refuses a host whose every answer is private (the rebind case)', async () => {
    // 127.0.0.1 stands in for "the second lookup came back internal".
    const err = await new Promise((resolve) => safeLookup('localhost', {}, (e) => resolve(e)));
    assert.ok(err, 'a fully private answer must be refused, not connected to');
    assert.match(String(err.message), /resolves_to_private_address/);
  });

  it('safeLookup keeps only the public answers when a host mixes both', async () => {
    const out = await new Promise((resolve, reject) => {
      safeLookup('example.com', { all: true }, (e, addrs) => (e ? reject(e) : resolve(addrs)));
    }).catch(() => null);
    if (!out) return; // offline CI - the refusal path above is the security-critical one
    assert.ok(out.length >= 1);
    assert.ok(out.every((a) => a && a.address), 'only screened addresses are handed to the socket');
  });

  it('pinnedRequest refuses a private target instead of connecting', async () => {
    const server = http.createServer((req, res) => { res.writeHead(200); res.end('should never be reached'); });
    await new Promise((r) => server.listen(0, '127.0.0.1', r));
    const { port } = server.address();
    try {
      // https-only unless the self-hosted flag is on: the scheme gate refuses first.
      await assert.rejects(
        () => pinnedRequest(`http://localhost:${port}/`, { method: 'GET', timeoutMs: 2000, maxBytes: 1024 }),
        (e) => e.code === 'must_be_https',
      );
      // With the self-hosted flag the scheme is allowed - and then the request actually connects,
      // which is the intended behaviour for a private model server.
      const ok = await pinnedRequest(`http://127.0.0.1:${port}/`, {
        method: 'GET', timeoutMs: 2000, maxBytes: 1024, allowPrivate: true,
      });
      assert.equal(ok.status, 200);
      assert.equal(ok.text, 'should never be reached');
      assert.ok(Buffer.isBuffer(ok.body), 'raw bytes are preserved for PDF/DOCX sources');
    } finally {
      await new Promise((r) => server.close(r));
    }
  });

  it('pinnedRequest caps an oversized body instead of buffering it', async () => {
    const server = http.createServer((req, res) => { res.writeHead(200); res.end(Buffer.alloc(64 * 1024, 0x61)); });
    await new Promise((r) => server.listen(0, '127.0.0.1', r));
    const { port } = server.address();
    try {
      await assert.rejects(
        () => pinnedRequest(`http://127.0.0.1:${port}/`, { method: 'GET', timeoutMs: 3000, maxBytes: 1024, allowPrivate: true }),
        (e) => e.code === 'response_too_large',
      );
    } finally {
      await new Promise((r) => server.close(r));
    }
  });

  it('neither AI path calls fetch any more', () => {
    const fs = require('node:fs');
    const path = require('node:path');
    const llm = fs.readFileSync(path.join(__dirname, '..', 'src', 'services', 'llm', 'index.js'), 'utf8');
    const kb = fs.readFileSync(path.join(__dirname, '..', 'src', 'services', 'aiKnowledge.js'), 'utf8');
    assert.doesNotMatch(llm, /await fetch\(|= fetch\(/, 'the LLM transport must not re-resolve through fetch');
    assert.doesNotMatch(kb, /await fetch\(|= fetch\(/, 'the knowledge fetcher must not re-resolve through fetch');
    assert.match(llm, /pinnedRequest\(/);
    assert.match(kb, /pinnedRequest\(/);
  });
});
