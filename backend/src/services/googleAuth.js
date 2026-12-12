'use strict';
// ============================================================================
// Google access-token broker (Day 116). The single "give me a usable access token for this tenant"
// primitive, shared by the polling sweeper AND the Connect routes so the refresh-before-use logic
// lives in ONE place (avoids the leadIngest/leadgenSweeper-style double-copy drift). Refreshes +
// persists when the stored access token is missing/expired/near-expiry.
// ============================================================================
const { config } = require('../config');
const channelConnections = require('./channelConnections');
const { createSheetsClient } = require('./googleSheetsClient');

let _client = null;
// One shared real client; callers (tests) may inject their own.
function client(injected) {
  if (injected) return injected;
  if (!_client) _client = createSheetsClient();
  return _client;
}

// Returns { accessToken, conn } for the tenant's Google connection, refreshing + persisting a new
// access token when needed. Throws Error{code:'not_connected'} when there is no connection / refresh
// token, or a SheetsError (isTokenError-classifiable) when the refresh token itself is dead.
async function freshAccessToken(tenantId, injectedClient) {
  const c = client(injectedClient);
  const conn = await channelConnections.getGoogleConnection(tenantId);
  if (!conn || !conn.refreshToken) {
    const e = new Error('not_connected');
    e.code = 'not_connected';
    throw e;
  }
  const skew = (config.googleSheets && config.googleSheets.tokenSkewMs != null) ? config.googleSheets.tokenSkewMs : 60 * 1000;
  const exp = conn.tokenExpiresAt ? new Date(conn.tokenExpiresAt).getTime() : 0;
  if (conn.accessToken && exp && Date.now() < exp - skew) return { accessToken: conn.accessToken, conn };

  const r = await c.refreshAccessToken(conn.refreshToken);
  const tokenExpiresAt = r.expiresIn ? new Date(Date.now() + r.expiresIn * 1000) : null;
  await channelConnections.persistGoogleAccessToken(tenantId, { accessToken: r.accessToken, tokenExpiresAt });
  return { accessToken: r.accessToken, conn };
}

module.exports = { client, freshAccessToken };
