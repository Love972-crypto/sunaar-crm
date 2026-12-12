'use strict';

// Meta app compliance callbacks are public server-to-server endpoints. Meta signs a compact
// `signed_request` with the app secret; only after that signature is verified may we derive the
// internal user reference and touch tenant data. The raw app-scoped Meta user id is never stored.
const crypto = require('node:crypto');
const { adminPool } = require('../db');
const { config } = require('../config');
const channelConnections = require('./channelConnections');
const oauthStore = require('./facebookOAuthStore');
const metaAdvisoryLocks = require('./metaAdvisoryLocks');
const metaWebhookSpool = require('./metaWebhookSpool');

const META_USER_REF_KEY = 'meta_user_ref';
const INSTAGRAM_BUSINESS_USER_DOMAIN = 'instagram_business';
const SIGNED_REQUEST_MAX = 8192;
const META_USER_ID_RE = /^\d{1,64}$/;
const SCOPED_META_USER_ID_RE = /^instagram_business:(\d{1,64})$/;
const CONFIRMATION_RE = /^[a-f0-9]{96}$/;

class MetaComplianceError extends Error {
  constructor(code, status = 400) {
    super(code);
    this.name = 'MetaComplianceError';
    this.code = code;
    this.status = status;
  }
}

function base64UrlBuffer(value) {
  if (typeof value !== 'string' || !value || !/^[A-Za-z0-9_-]+={0,2}$/.test(value)) {
    throw new MetaComplianceError('invalid_signed_request', 401);
  }
  try {
    return Buffer.from(value, 'base64url');
  } catch (_) {
    throw new MetaComplianceError('invalid_signed_request', 401);
  }
}

function configuredSignedRequestCredentials(options) {
  const meta = config.meta || {};
  if (options !== undefined) {
    const explicit = options || {};
    return [{
      appSecret: explicit.appSecret === undefined ? meta.appSecret : explicit.appSecret,
      appId: explicit.appId === undefined ? meta.appId : explicit.appId,
      domain: explicit.domain === INSTAGRAM_BUSINESS_USER_DOMAIN
        ? INSTAGRAM_BUSINESS_USER_DOMAIN
        : null,
    }].filter((credential) => !!credential.appSecret);
  }

  const credentials = [];
  if (meta.appSecret) {
    credentials.push({ appSecret: meta.appSecret, appId: meta.appId, domain: null });
  }
  // The Instagram credential is usable only as its configured id/secret pair.
  // This prevents a valid signature from one app being assigned to the other
  // app's compliance namespace.
  if (meta.instagramAppId && meta.instagramAppSecret) {
    credentials.push({
      appSecret: meta.instagramAppSecret,
      appId: meta.instagramAppId,
      domain: INSTAGRAM_BUSINESS_USER_DOMAIN,
    });
  }
  return credentials;
}

function parseSignedRequest(signedRequest, options) {
  const credentials = configuredSignedRequestCredentials(options);
  if (!credentials.length) throw new MetaComplianceError('meta_app_not_configured', 503);
  if (typeof signedRequest !== 'string'
    || signedRequest.length < 3
    || signedRequest.length > SIGNED_REQUEST_MAX) {
    throw new MetaComplianceError('invalid_signed_request', 401);
  }
  const parts = signedRequest.split('.');
  if (parts.length !== 2) throw new MetaComplianceError('invalid_signed_request', 401);
  const [encodedSignature, encodedPayload] = parts;
  const signature = base64UrlBuffer(encodedSignature);
  const payloadBuffer = base64UrlBuffer(encodedPayload);
  let payload;
  try {
    payload = JSON.parse(payloadBuffer.toString('utf8'));
  } catch (_) {
    throw new MetaComplianceError('invalid_signed_request', 401);
  }
  if (!payload || typeof payload !== 'object' || Array.isArray(payload)
    || String(payload.algorithm || '').toUpperCase() !== 'HMAC-SHA256') {
    throw new MetaComplianceError('invalid_signed_request', 401);
  }
  const userId = payload.user_id == null ? '' : String(payload.user_id);

  let signatureMatched = false;
  let appMismatch = false;
  for (const credential of credentials) {
    const expected = crypto.createHmac('sha256', credential.appSecret)
      .update(encodedPayload)
      .digest();
    const matches = signature.length === expected.length
      && crypto.timingSafeEqual(signature, expected);
    if (!matches) continue;
    signatureMatched = true;
    if (payload.app_id != null && credential.appId
        && String(payload.app_id) !== String(credential.appId)) {
      appMismatch = true;
      continue;
    }
    if (!META_USER_ID_RE.test(userId)) {
      throw new MetaComplianceError('signed_request_user_missing', 401);
    }
    return {
      userId: credential.domain
        ? `${credential.domain}:${userId}`
        : userId,
    };
  }
  if (signatureMatched && appMismatch) {
    throw new MetaComplianceError('signed_request_app_mismatch', 401);
  }
  throw new MetaComplianceError('invalid_signed_request', 401);
}

// DB_ENCRYPTION_KEY is deployment-owned, high entropy, and stable independently of a Meta app
// secret rotation. HMAC makes the reference queryable without storing or exposing the Meta user id.
function metaUserRef(userId, encryptionKey = config.dbEncryptionKey) {
  const normalized = userId == null ? '' : String(userId);
  const direct = SCOPED_META_USER_ID_RE.exec(normalized);
  if (!META_USER_ID_RE.test(normalized) && !direct) {
    throw new MetaComplianceError('invalid_meta_user_id', 400);
  }
  if (typeof encryptionKey !== 'string' || !/^[a-fA-F0-9]{64}$/.test(encryptionKey)) {
    throw new MetaComplianceError('encryption_not_configured', 503);
  }
  const domainSeparatedId = direct
    ? `${INSTAGRAM_BUSINESS_USER_DOMAIN}:${direct[1]}`
    : normalized;
  return crypto.createHmac('sha256', Buffer.from(encryptionKey, 'hex'))
    .update(`meta-oauth-user:${domainSeparatedId}`)
    .digest('hex');
}

function instagramBusinessUserRef(userId, encryptionKey = config.dbEncryptionKey) {
  const normalized = userId == null ? '' : String(userId);
  if (!META_USER_ID_RE.test(normalized)) {
    throw new MetaComplianceError('invalid_meta_user_id', 400);
  }
  return metaUserRef(`${INSTAGRAM_BUSINESS_USER_DOMAIN}:${normalized}`, encryptionKey);
}

// Deletion is completed synchronously. A random nonce plus an HMAC is therefore a durable,
// stateless proof that this API issued the completion code; it contains no tenant/user identifier.
function confirmationKey(encryptionKey = config.dbEncryptionKey) {
  if (typeof encryptionKey !== 'string' || !/^[a-fA-F0-9]{64}$/.test(encryptionKey)) return null;
  return Buffer.from(encryptionKey, 'hex');
}

function issueDeletionConfirmation(encryptionKey = config.dbEncryptionKey) {
  const key = confirmationKey(encryptionKey);
  if (!key) throw new MetaComplianceError('encryption_not_configured', 503);
  const nonce = crypto.randomBytes(16).toString('hex');
  const mac = crypto.createHmac('sha256', key)
    .update(`meta-data-deletion-complete:${nonce}`)
    .digest('hex');
  return `${nonce}${mac}`;
}

function verifyDeletionConfirmation(code, encryptionKey = config.dbEncryptionKey) {
  const key = confirmationKey(encryptionKey);
  if (!key || typeof code !== 'string' || !CONFIRMATION_RE.test(code)) return false;
  const nonce = code.slice(0, 32);
  const supplied = Buffer.from(code.slice(32), 'hex');
  const expected = crypto.createHmac('sha256', key)
    .update(`meta-data-deletion-complete:${nonce}`)
    .digest();
  return supplied.length === expected.length && crypto.timingSafeEqual(supplied, expected);
}

async function matchingConnections(client, userRef) {
  if (!(await channelConnections.tableReady(client))) {
    throw new MetaComplianceError('meta_connection_storage_not_ready', 503);
  }
  const candidates = await client.query(
    `SELECT platform,external_account_id
       FROM anvatrix.channel_connections
      WHERE platform IN ('facebook','instagram')
        AND capabilities->>$2 = $1`,
    [userRef, META_USER_REF_KEY],
  );
  await metaAdvisoryLocks.acquireTransactionLocks(
    client,
    candidates.rows.map((row) => (
      metaAdvisoryLocks.accountKey(row.platform, row.external_account_id)
    )),
  );
  const { rows } = await client.query(
    `SELECT id,tenant_id,platform,external_account_id
       FROM anvatrix.channel_connections
      WHERE platform IN ('facebook','instagram')
        AND capabilities->>$2 = $1
      ORDER BY id
      FOR UPDATE`,
    [userRef, META_USER_REF_KEY],
  );
  return rows;
}

async function inTransaction(pool, work) {
  const client = await pool.connect();
  let open = false;
  try {
    await client.query('BEGIN');
    open = true;
    const result = await work(client);
    await client.query('COMMIT');
    open = false;
    return result;
  } catch (error) {
    if (open) await client.query('ROLLBACK').catch(() => {});
    throw error;
  } finally {
    client.release();
  }
}

async function deauthorizeByUserRef(userRef, pool = adminPool) {
  const result = await inTransaction(pool, async (client) => {
    await metaAdvisoryLocks.acquireTransactionLocks(
      client, [metaAdvisoryLocks.userKey(userRef)],
    );
    const connections = await matchingConnections(client, userRef);
    const oauthSessionsDeleted = await oauthStore.deleteByMetaUserRef(userRef, client);
    if (connections.length) {
      await client.query(
        `UPDATE anvatrix.channel_connections
            SET status='revoked',page_token_enc=NULL,
                external_account_id='revoked:' || id::text,
                last_error='meta_user_deauthorized',updated_at=now()
          WHERE id=ANY($1::uuid[])`,
        [connections.map((row) => row.id)],
      );
    }
    return { connections, oauthSessionsDeleted };
  });
  channelConnections.invalidateResolvedAccounts(result.connections);
  return {
    connectionsRevoked: result.connections.length,
    oauthSessionsDeleted: result.oauthSessionsDeleted,
  };
}

async function availableScopedTables(client) {
  const { rows } = await client.query(
    `SELECT
       to_regclass('anvatrix.social_inbound_events') AS social_inbound_events,
       to_regclass('anvatrix.social_messages') AS social_messages,
       to_regclass('anvatrix.social_outbound_operations') AS social_outbound_operations,
       to_regclass('anvatrix.social_threads') AS social_threads,
       to_regclass('anvatrix.social_identities') AS social_identities,
       to_regclass('anvatrix.ai_inbound_jobs') AS ai_inbound_jobs`,
  );
  return rows[0] || {};
}

async function deleteDataByUserRef(userRef, pool = adminPool) {
  const result = await inTransaction(pool, async (client) => {
    await metaAdvisoryLocks.acquireTransactionLocks(
      client, [metaAdvisoryLocks.userKey(userRef)],
    );
    const connections = await matchingConnections(client, userRef);
    const connectionIds = connections.map((row) => row.id);
    const oauthSessionsDeleted = await oauthStore.deleteByMetaUserRef(userRef, client);
    let inboundEventsDeleted = 0;
    let outboundOperationsDeleted = 0;
    let messagesDeleted = 0;
    let threadsDeleted = 0;
    let identitiesDeleted = 0;
    let inboundJobsDeleted = 0;
    let spoolRowsRedacted = 0;
    let spoolItemsRedacted = 0;

    if (connectionIds.length) {
      let spoolRedaction;
      try {
        spoolRedaction = await metaWebhookSpool.redactAccounts(connections, client);
      } catch (error) {
        if (metaWebhookSpool.isMigrationError(error)) {
          throw new MetaComplianceError('meta_webhook_spool_not_ready', 503);
        }
        throw error;
      }
      spoolRowsRedacted = spoolRedaction.rowsRedacted;
      spoolItemsRedacted = spoolRedaction.itemsRedacted;
      const tables = await availableScopedTables(client);
      if (tables.social_inbound_events) {
        const out = await client.query(
          `DELETE FROM anvatrix.social_inbound_events
            WHERE connection_id=ANY($1::uuid[])`,
          [connectionIds],
        );
        inboundEventsDeleted = out.rowCount;
      }

      if (tables.social_messages) {
        // A thread is reused when the same provider account reconnects. Delete
        // only messages stamped with this exact authorization generation; the
        // mutable thread connection must never be used as a proxy for them.
        const out = await client.query(
          `DELETE FROM anvatrix.social_messages
            WHERE connection_id=ANY($1::uuid[])`,
          [connectionIds],
        );
        messagesDeleted = out.rowCount;
      }

      if (tables.social_outbound_operations) {
        // A provider-confirmed reply can be awaiting local materialization. If
        // its old-generation ledger survived this callback, the reconciler
        // could recreate the just-erased message after deletion completed.
        const out = await client.query(
          `DELETE FROM anvatrix.social_outbound_operations
            WHERE request_payload->>'connection_id'=ANY($1::text[])`,
          [connectionIds],
        );
        outboundOperationsDeleted = out.rowCount;
      }

      let identityIds = [];
      if (tables.social_threads) {
        const survivingMessagesClause = tables.social_messages
          ? `AND NOT EXISTS (
               SELECT 1 FROM anvatrix.social_messages m
                WHERE m.tenant_id=t.tenant_id
                  AND m.thread_id=t.id
             )`
          : '';
        const survivingOperationsClause = tables.social_outbound_operations
          ? `AND NOT EXISTS (
               SELECT 1 FROM anvatrix.social_outbound_operations o
                WHERE o.tenant_id=t.tenant_id
                  AND o.thread_id=t.id
             )`
          : '';
        const out = await client.query(
          `DELETE FROM anvatrix.social_threads t
            WHERE t.connection_id=ANY($1::uuid[])
              ${survivingMessagesClause}
              ${survivingOperationsClause}
            RETURNING t.identity_id`,
          [connectionIds],
        );
        threadsDeleted = out.rowCount;
        identityIds = [...new Set(out.rows.map((row) => row.identity_id).filter(Boolean))];
      }
      if (identityIds.length && tables.social_identities && tables.social_threads) {
        const out = await client.query(
          `DELETE FROM anvatrix.social_identities i
            WHERE i.id=ANY($1::uuid[])
              AND NOT EXISTS (
                SELECT 1 FROM anvatrix.social_threads t WHERE t.identity_id=i.id
              )`,
          [identityIds],
        );
        identitiesDeleted = out.rowCount;
      }

      if (tables.ai_inbound_jobs) {
        // A Page may be disconnected and later inserted as a new connection row
        // under another authorizer. The durable connection_id is the generation
        // boundary; tenant + Page matching would erase that later owner's jobs.
        const out = await client.query(
          `DELETE FROM anvatrix.ai_inbound_jobs
            WHERE connection_id=ANY($1::uuid[])`,
          [connectionIds],
        );
        inboundJobsDeleted = out.rowCount;
      }

      await client.query(
        `DELETE FROM anvatrix.channel_connections
          WHERE id=ANY($1::uuid[])`,
        [connectionIds],
      );
    }

    return {
      connections,
      oauthSessionsDeleted,
      inboundEventsDeleted,
      outboundOperationsDeleted,
      messagesDeleted,
      threadsDeleted,
      identitiesDeleted,
      inboundJobsDeleted,
      spoolRowsRedacted,
      spoolItemsRedacted,
    };
  });
  channelConnections.invalidateResolvedAccounts(result.connections);
  return {
    connectionsDeleted: result.connections.length,
    oauthSessionsDeleted: result.oauthSessionsDeleted,
    inboundEventsDeleted: result.inboundEventsDeleted,
    outboundOperationsDeleted: result.outboundOperationsDeleted,
    messagesDeleted: result.messagesDeleted,
    threadsDeleted: result.threadsDeleted,
    identitiesDeleted: result.identitiesDeleted,
    inboundJobsDeleted: result.inboundJobsDeleted,
    spoolRowsRedacted: result.spoolRowsRedacted,
    spoolItemsRedacted: result.spoolItemsRedacted,
  };
}

function deletionStatusUrl(code) {
  const base = String(config.apiBaseUrl || '').replace(/\/+$/, '');
  return `${base}/v1/webhooks/meta/data-deletion/status?code=${encodeURIComponent(code)}`;
}

module.exports = {
  META_USER_REF_KEY,
  INSTAGRAM_BUSINESS_USER_DOMAIN,
  MetaComplianceError,
  parseSignedRequest,
  metaUserRef,
  instagramBusinessUserRef,
  issueDeletionConfirmation,
  verifyDeletionConfirmation,
  deauthorizeByUserRef,
  deleteDataByUserRef,
  deletionStatusUrl,
};
