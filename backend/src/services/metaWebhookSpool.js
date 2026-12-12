'use strict';

const crypto = require('node:crypto');
const { adminPool } = require('../db');
const { config } = require('../config');
const { encrypt, decrypt } = require('./encrypt');
const ingest = require('./metaWebhookIngest');

const REQUIRED_COLUMNS = Object.freeze([
  'id', 'body_sha256', 'payload_enc', 'route_refs', 'item_count', 'cursor', 'status', 'attempts',
  'available_at', 'processing_started_at', 'lease_token', 'last_error', 'received_at',
  'last_received_at', 'delivery_count', 'completed_at', 'updated_at',
]);

let readyMemo = false;

class MetaWebhookSpoolMigrationError extends Error {
  constructor(message = 'migrate-meta-webhook-spool.sql has not been applied') {
    super(message);
    this.name = 'MetaWebhookSpoolMigrationError';
    this.code = 'META_WEBHOOK_SPOOL_NOT_READY';
  }
}

async function tableReady(queryable = adminPool) {
  if (queryable === adminPool && readyMemo) return true;
  const { rows } = await queryable.query(
    `SELECT to_regclass('anvatrix.meta_webhook_spool') AS table_name,
       (SELECT count(*)::int FROM information_schema.columns
         WHERE table_schema='anvatrix' AND table_name='meta_webhook_spool'
           AND column_name=ANY($1::text[])) AS required_columns,
       (SELECT count(*)::int FROM information_schema.columns
         WHERE table_schema='anvatrix' AND table_name='meta_webhook_spool' AND (
           (column_name='id' AND udt_name='uuid' AND is_nullable='NO'
             AND regexp_replace(COALESCE(column_default,''), '\\s+', '', 'g')='gen_random_uuid()') OR
           (column_name IN ('body_sha256','payload_enc') AND udt_name='text'
             AND is_nullable='NO' AND column_default IS NULL) OR
           (column_name='route_refs' AND udt_name='_text' AND is_nullable='NO'
             AND regexp_replace(COALESCE(column_default,''), '\\s+', '', 'g')='''{}''::text[]') OR
           (column_name='item_count' AND udt_name='int4' AND is_nullable='NO'
             AND column_default IS NULL) OR
           (column_name IN ('cursor','attempts') AND udt_name='int4' AND is_nullable='NO'
             AND regexp_replace(COALESCE(column_default,''), '\\s+', '', 'g')='0') OR
           (column_name='status' AND udt_name='text' AND is_nullable='NO'
             AND regexp_replace(COALESCE(column_default,''), '\\s+', '', 'g')='''pending''::text') OR
           (column_name IN ('available_at','received_at','last_received_at','updated_at')
             AND udt_name='timestamptz' AND is_nullable='NO'
             AND regexp_replace(COALESCE(column_default,''), '\\s+', '', 'g')='now()') OR
           (column_name='delivery_count' AND udt_name='int4' AND is_nullable='NO'
             AND regexp_replace(COALESCE(column_default,''), '\\s+', '', 'g')='1') OR
           (column_name IN ('processing_started_at','completed_at')
             AND udt_name='timestamptz' AND is_nullable='YES' AND column_default IS NULL) OR
           (column_name='lease_token' AND udt_name='uuid' AND is_nullable='YES'
             AND column_default IS NULL) OR
           (column_name='last_error' AND udt_name='text' AND is_nullable='YES'
             AND column_default IS NULL)
         )) AS contract_columns,
       EXISTS (
         SELECT 1 FROM pg_constraint
          WHERE conrelid=to_regclass('anvatrix.meta_webhook_spool') AND contype='p'
            AND pg_get_constraintdef(oid) ILIKE '%PRIMARY KEY (id)%'
       ) AS id_primary,
       EXISTS (
         SELECT 1 FROM pg_constraint
          WHERE conrelid=to_regclass('anvatrix.meta_webhook_spool')
            AND conname='ux_meta_webhook_spool_content' AND contype='u'
            AND pg_get_constraintdef(oid) ILIKE '%UNIQUE (body_sha256)%'
       ) AS content_unique,
       (SELECT count(*)::int=7 FROM pg_constraint
         WHERE conrelid=to_regclass('anvatrix.meta_webhook_spool') AND contype='c' AND (
           (conname='meta_webhook_spool_body_sha256_check'
             AND pg_get_constraintdef(oid) ILIKE '%[0-9a-f]%64%') OR
           (conname='meta_webhook_spool_item_count_check'
             AND pg_get_constraintdef(oid) ILIKE '%item_count > 0%') OR
           (conname='meta_webhook_spool_cursor_nonnegative_check'
             AND pg_get_constraintdef(oid) ILIKE '%cursor >= 0%') OR
           (conname='meta_webhook_spool_cursor_item_count_check'
             AND pg_get_constraintdef(oid) ILIKE '%cursor <= item_count%') OR
           (conname='meta_webhook_spool_status_check'
             AND pg_get_constraintdef(oid) ILIKE '%pending%processing%error%done%dead%') OR
           (conname='meta_webhook_spool_attempts_check'
             AND pg_get_constraintdef(oid) ILIKE '%attempts >= 0%') OR
           (conname='meta_webhook_spool_delivery_count_check'
             AND pg_get_constraintdef(oid) ILIKE '%delivery_count >= 1%')
         )) AS checks_ready,
       EXISTS (
         SELECT 1 FROM pg_index x JOIN pg_class i ON i.oid=x.indexrelid
          WHERE x.indrelid=to_regclass('anvatrix.meta_webhook_spool')
            AND i.relname='ix_meta_webhook_spool_claim' AND x.indisvalid AND x.indpred IS NOT NULL
            AND pg_get_indexdef(i.oid) ILIKE '%(status, available_at, processing_started_at, received_at)%'
            AND pg_get_expr(x.indpred,x.indrelid) ILIKE '%status%pending%processing%error%'
       ) AS claim_index,
       EXISTS (
         SELECT 1 FROM pg_index x JOIN pg_class i ON i.oid=x.indexrelid
          WHERE x.indrelid=to_regclass('anvatrix.meta_webhook_spool')
            AND i.relname='ix_meta_webhook_spool_terminal_cleanup'
            AND x.indisvalid AND x.indpred IS NOT NULL
            AND pg_get_indexdef(i.oid) ILIKE '%(status, completed_at, updated_at, id)%'
            AND pg_get_expr(x.indpred,x.indrelid) ILIKE '%status%done%'
            AND pg_get_expr(x.indpred,x.indrelid) NOT ILIKE '%dead%'
       ) AS cleanup_index,
       EXISTS (
         SELECT 1 FROM pg_index x JOIN pg_class i ON i.oid=x.indexrelid
          WHERE x.indrelid=to_regclass('anvatrix.meta_webhook_spool')
            AND i.relname='ix_meta_webhook_spool_route_refs' AND x.indisvalid
            AND pg_get_indexdef(i.oid) ILIKE '%USING gin (route_refs)%'
       ) AS route_refs_index,
       COALESCE((SELECT NOT relrowsecurity FROM pg_class
                  WHERE oid=to_regclass('anvatrix.meta_webhook_spool')),FALSE) AS rls_off,
       CASE WHEN to_regclass('anvatrix.meta_webhook_spool') IS NULL
                  OR to_regrole('anvatrix_platform_app') IS NULL THEN FALSE ELSE
         has_table_privilege('anvatrix_platform_app',to_regclass('anvatrix.meta_webhook_spool'),'SELECT') AND
         has_table_privilege('anvatrix_platform_app',to_regclass('anvatrix.meta_webhook_spool'),'INSERT') AND
         has_table_privilege('anvatrix_platform_app',to_regclass('anvatrix.meta_webhook_spool'),'UPDATE') AND
         has_table_privilege('anvatrix_platform_app',to_regclass('anvatrix.meta_webhook_spool'),'DELETE')
       END AS platform_crud,
       CASE WHEN to_regclass('anvatrix.meta_webhook_spool') IS NULL THEN FALSE
            WHEN to_regrole('anvatrix_app') IS NULL THEN TRUE ELSE
         NOT has_table_privilege('anvatrix_app',to_regclass('anvatrix.meta_webhook_spool'),'SELECT') AND
         NOT has_table_privilege('anvatrix_app',to_regclass('anvatrix.meta_webhook_spool'),'INSERT') AND
         NOT has_table_privilege('anvatrix_app',to_regclass('anvatrix.meta_webhook_spool'),'UPDATE') AND
         NOT has_table_privilege('anvatrix_app',to_regclass('anvatrix.meta_webhook_spool'),'DELETE')
       END AS tenant_denied,
       COALESCE((SELECT NOT EXISTS (
         SELECT 1 FROM aclexplode(COALESCE(c.relacl,acldefault('r',c.relowner))) acl
          WHERE acl.grantee=0 AND acl.privilege_type IN ('SELECT','INSERT','UPDATE','DELETE')
       ) FROM pg_class c WHERE c.oid=to_regclass('anvatrix.meta_webhook_spool')),FALSE)
         AS public_denied`,
    [REQUIRED_COLUMNS],
  );
  const row = rows[0] || {};
  const ready = !!row.table_name
    && row.required_columns === REQUIRED_COLUMNS.length
    && row.contract_columns === REQUIRED_COLUMNS.length
    && !!row.id_primary
    && !!row.content_unique
    && !!row.checks_ready
    && !!row.claim_index
    && !!row.cleanup_index
    && !!row.route_refs_index
    && !!row.rls_off
    && !!row.platform_crud
    && !!row.tenant_denied
    && !!row.public_denied;
  if (ready && queryable === adminPool) readyMemo = true;
  return ready;
}

function bodyHash(
  rawBody,
  signatureCredential = ingest.SHARED_META_SIGNATURE_CREDENTIAL,
) {
  if (!Buffer.isBuffer(rawBody)) throw new Error('raw Meta webhook body is unavailable');
  const normalized = ingest.normalizeSignatureCredential(signatureCredential);
  if (!normalized) throw new Error('verified Meta webhook signing credential is unavailable');
  // The same JSON can legitimately be emitted by the Page-linked and direct
  // Instagram applications. Domain-separate the uniqueness digest so a wrong-
  // domain receipt cannot occupy the durable row for the legitimate delivery.
  return crypto.createHash('sha256')
    .update(`meta-webhook-body:v2:${normalized}\0`)
    .update(rawBody)
    .digest('hex');
}

// Queryable compliance manifest without exposing a raw account, connection, or
// tenant id. Domain separation keeps this independent from OAuth user refs.
function routeRef(platform, connectionId, encryptionKey = config.dbEncryptionKey) {
  const normalizedPlatform = String(platform || '').toLowerCase();
  const normalizedConnection = connectionId == null ? '' : String(connectionId);
  if (!['facebook', 'instagram'].includes(normalizedPlatform) || !normalizedConnection) {
    throw new Error('invalid Meta connection route');
  }
  if (typeof encryptionKey !== 'string' || !/^[a-fA-F0-9]{64}$/.test(encryptionKey)) {
    throw new Error('DB_ENCRYPTION_KEY is not configured for Meta route references');
  }
  return crypto.createHmac('sha256', Buffer.from(encryptionKey, 'hex'))
    .update(`meta-webhook-connection-generation:v1:${normalizedPlatform}:${normalizedConnection}`)
    .digest('hex');
}

function encodeEnvelope(
  items,
  signatureCredential = ingest.SHARED_META_SIGNATURE_CREDENTIAL,
) {
  if (!Array.isArray(items) || items.length === 0) {
    throw new Error('Meta webhook overflow envelope is empty');
  }
  const normalized = ingest.normalizeSignatureCredential(signatureCredential);
  const webhookAuthDomain = ingest.webhookAuthDomainForSignatureCredential(normalized);
  if (!normalized || !webhookAuthDomain) {
    throw new Error('verified Meta webhook signing credential is unavailable');
  }
  return encrypt(JSON.stringify({
    version: 2,
    signatureCredential: normalized,
    webhookAuthDomain,
    items,
  }));
}

function decodeEnvelope(payloadEnc) {
  const decoded = JSON.parse(decrypt(payloadEnc));
  if (!decoded || !Array.isArray(decoded.items)) {
    throw new Error('unsupported Meta webhook overflow envelope');
  }
  if (decoded.version === 1) {
    // Version 1 predates the separate Instagram Business application. Its only
    // signing domain was the shared/Page application, so retain that contract
    // while draining rows created before this rollout.
    return {
      ...decoded,
      signatureCredential: ingest.SHARED_META_SIGNATURE_CREDENTIAL,
      webhookAuthDomain: ingest.FACEBOOK_PAGE_AUTH_DOMAIN,
      legacySignatureCredential: true,
    };
  }
  const normalized = ingest.normalizeSignatureCredential(decoded.signatureCredential);
  const expectedDomain = ingest.webhookAuthDomainForSignatureCredential(normalized);
  if (decoded.version !== 2 || !normalized
      || decoded.webhookAuthDomain !== expectedDomain) {
    throw new Error('unsupported Meta webhook overflow envelope');
  }
  return { ...decoded, signatureCredential: normalized };
}

function isMigrationError(error) {
  return error instanceof MetaWebhookSpoolMigrationError
    || error?.code === '42P01'
    || error?.code === '42703';
}

async function freezeRoutes(items, queryable = adminPool, {
  lock = false,
  signatureCredential = ingest.SHARED_META_SIGNATURE_CREDENTIAL,
} = {}) {
  const normalizedCredential = ingest.normalizeSignatureCredential(signatureCredential);
  if (!normalizedCredential) {
    throw new Error('verified Meta webhook signing credential is unavailable');
  }
  const accounts = [];
  const seen = new Set();
  for (const item of items) {
    const account = ingest.accountForItem(item);
    if (!account) continue;
    const key = `${account.platform}\u0000${account.accountId}`;
    if (seen.has(key)) continue;
    seen.add(key);
    accounts.push(account);
  }
  let rows = [];
  if (accounts.length) {
    const result = await queryable.query(
      `SELECT cc.id,cc.tenant_id,cc.platform,cc.external_account_id,cc.created_at,
              COALESCE(to_jsonb(cc)->'capabilities','{}'::jsonb) AS capabilities
         FROM anvatrix.channel_connections cc
         JOIN unnest($1::text[],$2::text[]) AS wanted(platform,account_id)
           ON wanted.platform=cc.platform AND wanted.account_id=cc.external_account_id
        WHERE cc.status IN ('active','token_expired')
        ORDER BY cc.id
        ${lock ? 'FOR UPDATE OF cc' : ''}`,
      [accounts.map((item) => item.platform), accounts.map((item) => item.accountId)],
    );
    rows = result.rows;
  }
  const routes = new Map(rows.map((row) => {
    const capabilities = row.capabilities && typeof row.capabilities === 'object'
      ? row.capabilities
      : {};
    const webhookAuthDomain = ingest.webhookAuthDomainForConnection(row.platform, capabilities);
    const disposition = ingest.webhookAuthDomainDisposition(
      row.platform,
      capabilities,
      normalizedCredential,
    );
    return [`${row.platform}\u0000${row.external_account_id}`, {
      tenantId: row.tenant_id,
      connectionId: row.id,
      platform: row.platform,
      externalAccountId: row.external_account_id,
      connectionCreatedAt: row.created_at,
      webhookAuthDomain,
      signatureDomainMatches: disposition === 'current_webhook_auth_domain',
    }];
  }));
  return items.map((item) => {
    const account = ingest.accountForItem(item);
    const route = account
      ? routes.get(`${account.platform}\u0000${account.accountId}`) || null
      : null;
    // Unknown accounts are safely ack-dropped. The durable receipt retains only
    // a non-PII placeholder, never their raw lead/message payload.
    return route
      && route.signatureDomainMatches
      && ingest.connectionGenerationDisposition(item, route.connectionCreatedAt) === 'current_generation'
      ? {
        ...item,
        route: {
          tenantId: route.tenantId,
          connectionId: route.connectionId,
          platform: route.platform,
          externalAccountId: route.externalAccountId,
          connectionCreatedAt: route.connectionCreatedAt,
          webhookAuthDomain: route.webhookAuthDomain,
        },
      }
      : { type: 'redacted', payload: null, route: null };
  });
}

function routeRefsForItems(items, encryptionKey = config.dbEncryptionKey) {
  return [...new Set(items
    .filter((item) => item && item.route)
    .map((item) => routeRef(
      item.route.platform,
      item.route.connectionId,
      encryptionKey,
    )))];
}

async function redactAccounts(accounts, queryable = adminPool) {
  const normalized = (accounts || [])
    .filter((account) => account && account.platform && account.id)
    .map((account) => ({
      platform: String(account.platform),
      connectionId: String(account.id),
    }));
  if (!normalized.length) return { available: true, rowsRedacted: 0, itemsRedacted: 0 };

  const presence = await queryable.query(
    `SELECT to_regclass('anvatrix.meta_webhook_spool') AS table_name`,
  );
  if (!presence.rows[0]?.table_name) {
    return { available: false, rowsRedacted: 0, itemsRedacted: 0 };
  }
  if (!(await tableReady(queryable))) throw new MetaWebhookSpoolMigrationError();

  const targetRefs = new Set(normalized.map((account) => (
    routeRef(account.platform, account.connectionId)
  )));
  const selected = await queryable.query(
    `SELECT id,payload_enc,route_refs
       FROM anvatrix.meta_webhook_spool
      WHERE route_refs && $1::text[]
      ORDER BY id
      FOR UPDATE`,
    [[...targetRefs]],
  );
  let rowsRedacted = 0;
  let itemsRedacted = 0;
  for (const row of selected.rows) {
    const envelope = decodeEnvelope(row.payload_enc);
    let changed = 0;
    const items = envelope.items.map((item) => {
      if (!item || !item.route) return item;
      const ref = routeRef(item.route.platform, item.route.connectionId);
      if (!targetRefs.has(ref)) return item;
      changed += 1;
      return { type: 'redacted', payload: null, route: null };
    });
    if (!changed) {
      throw new Error('Meta spool route manifest does not match its encrypted envelope');
    }
    const remainingRefs = routeRefsForItems(items);
    // Caller owns the surrounding compliance transaction and connection locks.
    // If encryption/update fails, the callback rolls back and returns retryable
    // 503 instead of falsely reporting deletion complete.
    // eslint-disable-next-line no-await-in-loop
    await queryable.query(
      `UPDATE anvatrix.meta_webhook_spool
          SET payload_enc=$2,route_refs=$3,updated_at=now()
        WHERE id=$1`,
      [row.id, encodeEnvelope(items.map((item) => {
        if (!envelope.legacySignatureCredential || !item?.route
            || item.route.webhookAuthDomain) return item;
        return {
          ...item,
          route: {
            ...item.route,
            webhookAuthDomain: envelope.webhookAuthDomain,
          },
        };
      }), envelope.signatureCredential), remainingRefs],
    );
    rowsRedacted += 1;
    itemsRedacted += changed;
  }
  return { available: true, rowsRedacted, itemsRedacted };
}

async function storeOverflow({
  rawBody,
  leads = [],
  socialEvents = [],
  signatureCredential = ingest.SHARED_META_SIGNATURE_CREDENTIAL,
}, pool = adminPool) {
  const normalizedCredential = ingest.normalizeSignatureCredential(signatureCredential);
  if (!normalizedCredential) {
    throw new Error('verified Meta webhook signing credential is unavailable');
  }
  let ready;
  try {
    ready = await tableReady(pool);
  } catch (error) {
    if (isMigrationError(error)) throw new MetaWebhookSpoolMigrationError();
    throw error;
  }
  if (!ready) throw new MetaWebhookSpoolMigrationError();

  const client = await pool.connect();
  let open = false;
  try {
    await client.query('BEGIN');
    open = true;
    const normalized = ingest.normalizeItems(leads, socialEvents);
    // Deterministic connection-row locks serialize this receipt with disconnect,
    // account transfer, and data deletion. The insert can never appear after a
    // deletion callback already reported completion for the same generation.
    const items = await freezeRoutes(normalized, client, {
      lock: true,
      signatureCredential: normalizedCredential,
    });
    const digest = bodyHash(rawBody, normalizedCredential);
    const routeRefs = routeRefsForItems(items);
    const payloadEnc = encodeEnvelope(items, normalizedCredential);
    const result = await client.query(
      `INSERT INTO anvatrix.meta_webhook_spool
         (body_sha256,payload_enc,route_refs,item_count)
       VALUES ($1,$2,$3,$4)
       ON CONFLICT (body_sha256) DO UPDATE SET
         last_received_at=now(),
         delivery_count=anvatrix.meta_webhook_spool.delivery_count+1,
         -- Keep the receipt-time encrypted envelope on every retry. Re-freezing
         -- an old exact body after account ownership changed could otherwise
         -- route historical events to the new tenant. A dead retry only reopens
         -- processing of the original, already-frozen envelope.
         cursor=CASE WHEN anvatrix.meta_webhook_spool.status='dead'
                     THEN 0 ELSE anvatrix.meta_webhook_spool.cursor END,
         status=CASE WHEN anvatrix.meta_webhook_spool.status='dead'
                     THEN 'pending' ELSE anvatrix.meta_webhook_spool.status END,
         attempts=CASE WHEN anvatrix.meta_webhook_spool.status='dead'
                       THEN 0 ELSE anvatrix.meta_webhook_spool.attempts END,
         available_at=CASE WHEN anvatrix.meta_webhook_spool.status='dead'
                           THEN now() ELSE anvatrix.meta_webhook_spool.available_at END,
         processing_started_at=CASE WHEN anvatrix.meta_webhook_spool.status='dead'
                                    THEN NULL ELSE anvatrix.meta_webhook_spool.processing_started_at END,
         lease_token=CASE WHEN anvatrix.meta_webhook_spool.status='dead'
                          THEN NULL ELSE anvatrix.meta_webhook_spool.lease_token END,
         last_error=CASE WHEN anvatrix.meta_webhook_spool.status='dead'
                         THEN NULL ELSE anvatrix.meta_webhook_spool.last_error END,
         completed_at=CASE WHEN anvatrix.meta_webhook_spool.status='dead'
                           THEN NULL ELSE anvatrix.meta_webhook_spool.completed_at END,
         updated_at=now()
       RETURNING id,status,cursor,item_count,(xmax <> 0) AS duplicate`,
      [digest, payloadEnc, routeRefs, items.length],
    );
    if (!result.rows.length) throw new Error('Meta webhook overflow insert returned no row');
    await client.query('COMMIT');
    open = false;
    return {
      ...result.rows[0],
      receiptRedactedItems: items.filter((item) => item.type === 'redacted').length,
    };
  } catch (error) {
    if (open) await client.query('ROLLBACK').catch(() => {});
    if (isMigrationError(error)) throw new MetaWebhookSpoolMigrationError();
    throw error;
  } finally {
    client.release();
  }
}

module.exports = {
  REQUIRED_COLUMNS,
  MetaWebhookSpoolMigrationError,
  tableReady,
  bodyHash,
  routeRef,
  encodeEnvelope,
  decodeEnvelope,
  isMigrationError,
  freezeRoutes,
  routeRefsForItems,
  redactAccounts,
  storeOverflow,
};
