'use strict';
// Day 116 — googleSheetsClient unit tests. NO live Google: the transport (fetchImpl) is injected,
// which is the test seam metaGraph.js never had. Covers token mapping, the invalid_grant → token-death
// path, and the load-bearing 401-vs-403 classification (403 PERMISSION_DENIED is NOT token death).
const { test } = require('node:test');
const assert = require('node:assert/strict');
const {
  createSheetsClient, SheetsError, isTokenError, isPermissionError, isQuotaError,
} = require('../src/services/googleSheetsClient');

function resp(status, body) {
  return { ok: status >= 200 && status < 300, status, json: async () => body };
}
// A fake fetch that returns one canned response and records every call (url, opts).
function fakeFetch(response) {
  const calls = [];
  const f = async (url, opts) => { calls.push({ url, opts }); return response; };
  f.calls = calls;
  return f;
}

const CREDS = { clientId: 'cid', clientSecret: 'sec', redirectUri: 'https://app.example/cb' };

test('exchangeCode maps tokens + POSTs form-encoded to the token endpoint', async () => {
  const fetchImpl = fakeFetch(resp(200, { access_token: 'AT', refresh_token: 'RT', expires_in: 3600, scope: 's', id_token: 'ID' }));
  const c = createSheetsClient({ fetchImpl, ...CREDS });
  const out = await c.exchangeCode({ code: 'abc' });
  assert.equal(out.accessToken, 'AT');
  assert.equal(out.refreshToken, 'RT');
  assert.equal(out.expiresIn, 3600);
  const call = fetchImpl.calls[0];
  assert.equal(String(call.url), 'https://oauth2.googleapis.com/token');
  assert.equal(call.opts.method, 'POST');
  assert.match(call.opts.body, /grant_type=authorization_code/);
  assert.match(call.opts.body, /code=abc/);
});

test('exchangeCode surfaces a missing refresh_token as null (route enforces the hard-fail)', async () => {
  const fetchImpl = fakeFetch(resp(200, { access_token: 'AT', expires_in: 3600 }));
  const c = createSheetsClient({ fetchImpl, ...CREDS });
  const out = await c.exchangeCode({ code: 'abc' });
  assert.equal(out.refreshToken, null);
});

test('refreshAccessToken returns a fresh access token', async () => {
  const fetchImpl = fakeFetch(resp(200, { access_token: 'AT2', expires_in: 3600 }));
  const c = createSheetsClient({ fetchImpl, ...CREDS });
  const out = await c.refreshAccessToken('RT');
  assert.equal(out.accessToken, 'AT2');
});

test('refreshAccessToken invalid_grant → SheetsError that isTokenError() flags true', async () => {
  const fetchImpl = fakeFetch(resp(400, { error: 'invalid_grant', error_description: 'Token has been expired or revoked.' }));
  const c = createSheetsClient({ fetchImpl, ...CREDS });
  await assert.rejects(() => c.refreshAccessToken('RT'), (e) => {
    assert.ok(e instanceof SheetsError);
    assert.equal(isTokenError(e), true);
    assert.equal(e.reason, 'invalid_grant');
    return true;
  });
});

test('getValues 401 → token death (isTokenError true, isPermissionError false)', async () => {
  const fetchImpl = fakeFetch(resp(401, { error: { code: 401, status: 'UNAUTHENTICATED', message: 'Invalid Credentials' } }));
  const c = createSheetsClient({ fetchImpl, ...CREDS });
  await assert.rejects(() => c.getValues('ATOKEN', 'SID', "'Leads'!A1:Z10"), (e) => {
    assert.equal(isTokenError(e), true);
    assert.equal(isPermissionError(e), false);
    return true;
  });
});

test('getValues 403 PERMISSION_DENIED → permission error, NOT token death', async () => {
  const fetchImpl = fakeFetch(resp(403, { error: { code: 403, status: 'PERMISSION_DENIED', message: 'The caller does not have permission' } }));
  const c = createSheetsClient({ fetchImpl, ...CREDS });
  await assert.rejects(() => c.getValues('ATOKEN', 'SID', "'Leads'!A1:Z10"), (e) => {
    assert.equal(isTokenError(e), false);
    assert.equal(isPermissionError(e), true);
    return true;
  });
});

test('getValues success returns rows + sends a Bearer header (token NEVER in the URL)', async () => {
  const fetchImpl = fakeFetch(resp(200, { values: [['Name', 'Phone'], ['Asha', '9198765432']] }));
  const c = createSheetsClient({ fetchImpl, ...CREDS });
  const rows = await c.getValues('ATOKEN', 'SID', "'Leads'!A1:Z10");
  assert.deepEqual(rows, [['Name', 'Phone'], ['Asha', '9198765432']]);
  const call = fetchImpl.calls[0];
  assert.equal(call.opts.headers.Authorization, 'Bearer ATOKEN');
  assert.doesNotMatch(String(call.url), /ATOKEN/); // the token must not leak into the URL/logs
});

test('getSpreadsheet returns metadata (the bind-time probe read)', async () => {
  const meta = {
    properties: { title: 'My Sheet' },
    sheets: [{ properties: { sheetId: 0, title: 'Leads', gridProperties: { rowCount: 100, columnCount: 5 } } }],
  };
  const fetchImpl = fakeFetch(resp(200, meta));
  const c = createSheetsClient({ fetchImpl, ...CREDS });
  const out = await c.getSpreadsheet('ATOKEN', 'SID');
  assert.equal(out.properties.title, 'My Sheet');
  assert.equal(out.sheets[0].properties.title, 'Leads');
});

// ── Day 117 write method + quota classifier ──
test('batchUpdateValues POSTs values:batchUpdate with JSON content-type + Bearer; returns the response', async () => {
  const fetchImpl = fakeFetch(resp(200, { totalUpdatedCells: 2, responses: [{ updatedRange: "'Leads'!E2" }] }));
  const c = createSheetsClient({ fetchImpl, ...CREDS });
  const out = await c.batchUpdateValues('ATOKEN', 'SID', [{ range: "'Leads'!E2", values: [['Won']] }]);
  assert.equal(out.totalUpdatedCells, 2);
  const call = fetchImpl.calls[0];
  assert.match(String(call.url), /values:batchUpdate$/);
  assert.equal(call.opts.method, 'POST');
  assert.equal(call.opts.headers['Content-Type'], 'application/json');
  assert.equal(call.opts.headers.Authorization, 'Bearer ATOKEN');
  assert.match(call.opts.body, /USER_ENTERED/);
});

test('batchUpdateValues with empty data makes NO request', async () => {
  const fetchImpl = fakeFetch(resp(200, {}));
  const c = createSheetsClient({ fetchImpl, ...CREDS });
  const out = await c.batchUpdateValues('ATOKEN', 'SID', []);
  assert.equal(out.totalUpdatedCells, 0);
  assert.equal(fetchImpl.calls.length, 0);
});

test('isQuotaError matches 429 / RESOURCE_EXHAUSTED, not 403', () => {
  assert.equal(isQuotaError(new SheetsError('x', { status: 429 })), true);
  assert.equal(isQuotaError(new SheetsError('x', { status: 200, googleStatus: 'RESOURCE_EXHAUSTED' })), true);
  assert.equal(isQuotaError(new SheetsError('x', { status: 403, googleStatus: 'PERMISSION_DENIED' })), false);
  assert.equal(isQuotaError(new Error('plain')), false);
});

// ── Hybrid sheet-picker: Drive files.list ──
test('listSpreadsheets builds a Drive spreadsheets query, escapes the name filter, Bearer-auths', async () => {
  const fetchImpl = fakeFetch(resp(200, { files: [{ id: 'F1', name: 'Leads Q1' }, { id: 'F2', name: 'Marketing' }] }));
  const c = createSheetsClient({ fetchImpl, ...CREDS });
  const files = await c.listSpreadsheets('ATOKEN', { query: "a'b" });
  assert.deepEqual(files, [{ id: 'F1', name: 'Leads Q1' }, { id: 'F2', name: 'Marketing' }]);
  const call = fetchImpl.calls[0];
  assert.ok(String(call.url).includes('drive/v3/files'));
  // searchParams.get decodes %-escapes AND '+'→space (decodeURIComponent leaves '+' as-is).
  const q = new URL(String(call.url)).searchParams.get('q');
  assert.ok(q.includes("mimeType='application/vnd.google-apps.spreadsheet'"));
  assert.ok(q.includes("name contains 'a\\'b'")); // the single-quote is backslash-escaped
  assert.equal(call.opts.headers.Authorization, 'Bearer ATOKEN');
  assert.doesNotMatch(String(call.url), /ATOKEN/); // token never in the URL
});

test('listSpreadsheets 403 (Drive scope not granted) → permission error, NOT token death', async () => {
  const fetchImpl = fakeFetch(resp(403, { error: { code: 403, status: 'PERMISSION_DENIED', message: 'insufficient scopes' } }));
  const c = createSheetsClient({ fetchImpl, ...CREDS });
  await assert.rejects(() => c.listSpreadsheets('ATOKEN'), (e) => {
    assert.equal(isPermissionError(e), true);
    assert.equal(isTokenError(e), false);
    return true;
  });
});

test('listSpreadsheets empty/missing files → []', async () => {
  const fetchImpl = fakeFetch(resp(200, {}));
  const c = createSheetsClient({ fetchImpl, ...CREDS });
  assert.deepEqual(await c.listSpreadsheets('ATOKEN'), []);
});
