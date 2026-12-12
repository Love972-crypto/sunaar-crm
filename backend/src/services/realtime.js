'use strict';

// Real-time change fan-out — code-only, NO third party (no Redis, no Ably/Pusher/Centrifugo). The
// transport is plain SSE (Server-Sent Events, see routes/events.js); the cross-process backbone is
// Postgres LISTEN/NOTIFY — which we already have via Neon. Pattern = INVALIDATE-AND-REFETCH: we push
// a tiny "tenant X, resource R changed" signal and the client refetches via its normal (RBAC'd,
// cacheable) REST endpoint — so this layer stays dumb, cheap, and never duplicates serialization.
//
// Flow:  mutation → emit(tenantId, resource)  [coalesced]  → pg_notify
//          → EVERY instance's LISTEN connection receives it → fans out to ITS local SSE clients.
// Because every instance LISTENs, this fans out across a multi-instance deployment with NO Redis.
//
// Scale notes baked in:
//   • COALESCING — a burst of row changes collapses to ONE notify per (tenant,resource) per window,
//     so an import/bulk-move can't storm the channel.
//   • The LISTEN connection is a DEDICATED DIRECT (session) Postgres connection — Neon's -pooler
//     (transaction pooling) silently drops LISTEN, so we derive/replace it to the direct endpoint.
//   • Heartbeats + reconnect-with-backoff live here (listener) and in the route (clients).

const { Client } = require('pg');
const { config } = require('../config');
const { adminPool } = require('../db');
const logger = require('../logger');

const CHANNEL = 'anvatrix_rt';
const COALESCE_MS = 300; // collapse a burst of same-(tenant,resource) emits into one notify
const HEARTBEAT_MS = 25000; // SSE keep-alive ping (proxies close idle streams ~30-60s)
const MAX_CONNECTIONS = Number(process.env.RT_MAX_CONNECTIONS) || 10000;

// tenantId → Set<connection>. A connection = { res, id, userId, role, branchId, alive }.
const _byTenant = new Map();
let _connCount = 0;
let _eventSeq = 0;

// Pending coalesced emits: "tenantId:resource" → timer.
const _pending = new Map();

// ── SSE connection registry ──────────────────────────────────────────────────
function addConnection(tenantId, conn) {
  let set = _byTenant.get(tenantId);
  if (!set) {
    set = new Set();
    _byTenant.set(tenantId, set);
  }
  set.add(conn);
  _connCount += 1;
}

function removeConnection(tenantId, conn) {
  const set = _byTenant.get(tenantId);
  if (!set) return;
  if (set.delete(conn)) _connCount -= 1;
  if (set.size === 0) _byTenant.delete(tenantId);
}

function connectionCount() {
  return _connCount;
}

function atCapacity() {
  return _connCount >= MAX_CONNECTIONS;
}

// Write a change event to every live SSE connection of one tenant. A dead socket (client vanished
// without a clean close) is dropped on the failing write so the registry never leaks.
// Audit 26-Aug-2026 (P0-3). In-process listeners for the SAME notify stream the SSE fan-out uses.
// Cross-process cache invalidation needs exactly this signal, and adding a dedicated LISTEN client
// for it would be a fifth persistent connection per instance for an 80-byte ping we already carry.
// Hooks run BEFORE the SSE early-return: a tenant with no browser connected still has workers whose
// caches must be dropped.
const _resourceHooks = new Set();
function onResource(fn) { if (typeof fn === 'function') _resourceHooks.add(fn); return () => _resourceHooks.delete(fn); }

function _fanOut(tenantId, resource) {
  for (const hook of _resourceHooks) {
    try { hook(tenantId, resource); } catch (err) { logger.warn({ err: err.message }, '[realtime] resource hook failed'); }
  }
  const set = _byTenant.get(tenantId);
  if (!set || set.size === 0) return;
  _eventSeq += 1;
  const frame = `id: ${_eventSeq}\nevent: change\ndata: {"resource":"${resource}"}\n\n`;
  for (const conn of set) {
    try {
      const writable = conn.res.write(frame);
      if (writable === false) {
        // A slow socket must not accumulate an unbounded response buffer. Drop
        // it and let the client reconnect; durable REST cursors provide catch-up.
        conn.alive = false;
        removeConnection(tenantId, conn);
        if (typeof conn.res.destroy === 'function') conn.res.destroy();
        else conn.res.end();
      }
    } catch (_) {
      conn.alive = false;
      removeConnection(tenantId, conn);
    }
  }
}

// ── Emit (coalesced → pg_notify) ─────────────────────────────────────────────
/**
 * Signal that a [resource] changed for [tenantId]. Coalesced: a burst within COALESCE_MS fires a
 * single NOTIFY. Safe to call liberally from any mutation path; failures are swallowed (a missed
 * realtime ping is harmless — the client's slow-poll fallback still catches up).
 * @param {string} tenantId
 * @param {string} resource e.g. 'calls' | 'customers'
 */
function emit(tenantId, resource) {
  if (!tenantId || !resource) return;
  const key = `${tenantId}:${resource}`;
  if (_pending.has(key)) return; // a notify for this key is already scheduled — coalesce
  const timer = setTimeout(() => {
    _pending.delete(key);
    adminPool
      .query('SELECT pg_notify($1, $2)', [CHANNEL, JSON.stringify({ t: tenantId, r: resource })])
      .catch((err) => logger.warn({ err: err.message }, '[realtime] pg_notify failed'));
  }, COALESCE_MS);
  if (timer.unref) timer.unref();
  _pending.set(key, timer);
}

/**
 * Request-scoped realtime signal. When a route is inside tenantContext, queue the emit until the
 * transaction has committed so the client never refetches before the new rows are visible.
 */
function emitAfterCommit(req, resource) {
  const tenantId = req && req.auth && req.auth.tenantId;
  if (!tenantId || !resource) return;
  const dispatch = () => module.exports.emit(tenantId, resource);
  if (Array.isArray(req.afterCommit)) {
    req.afterCommit.push(dispatch);
    return;
  }
  dispatch();
}

// ── LISTEN connection (dedicated, DIRECT — never the -pooler endpoint) ────────
let _listenClient = null;
let _stopping = false;
let _reconnectTimer = null;
let _reconnectDelay = 1000;

// Build a pg Client config for the listener from config.db, forcing the DIRECT (session) endpoint.
// Neon's pooled host carries '-pooler'; LISTEN is silently dropped there, so we strip it (or use an
// explicit override). Local Postgres has no '-pooler', so this is a safe no-op there.
function _listenConfig() {
  const directUrl = process.env.DATABASE_URL_UNPOOLED;
  if (directUrl) return { connectionString: directUrl, ssl: config.db.ssl ? { rejectUnauthorized: false } : false };
  const db = config.db;
  const ssl = db.ssl ? { rejectUnauthorized: false } : false;
  if (db.host) {
    const host = (process.env.PGHOST_UNPOOLED || db.host).replace('-pooler', '');
    return { host, port: db.port, database: db.database, user: db.user, password: db.password, ssl };
  }
  // connectionString fallback — strip a '-pooler' segment if present.
  return { connectionString: (db.connectionString || '').replace('-pooler', ''), ssl };
}

async function _connectListener() {
  if (_stopping) return;
  const client = new Client(_listenConfig());
  client.on('notification', (msg) => {
    if (msg.channel !== CHANNEL || !msg.payload) return;
    try {
      const { t, r } = JSON.parse(msg.payload);
      if (t && r) _fanOut(t, r);
    } catch (err) {
      logger.warn({ err: err.message }, '[realtime] bad notify payload');
    }
  });
  client.on('error', (err) => {
    logger.warn({ err: err.message }, '[realtime] listener error — reconnecting');
    _scheduleReconnect();
  });
  client.on('end', () => {
    if (!_stopping) _scheduleReconnect();
  });
  try {
    await client.connect();
    await client.query(`LISTEN ${CHANNEL}`);
    _listenClient = client;
    _reconnectDelay = 1000; // healthy → reset backoff
    logger.info('[realtime] LISTEN connected');
  } catch (err) {
    logger.warn({ err: err.message }, '[realtime] listener connect failed — retrying');
    try {
      await client.end();
    } catch (_) {
      /* ignore */
    }
    _scheduleReconnect();
  }
}

function _scheduleReconnect() {
  if (_stopping || _reconnectTimer) return;
  _listenClient = null;
  const delay = _reconnectDelay;
  _reconnectDelay = Math.min(_reconnectDelay * 2, 30000); // exponential backoff, cap 30s
  _reconnectTimer = setTimeout(() => {
    _reconnectTimer = null;
    _connectListener();
  }, delay);
  if (_reconnectTimer.unref) _reconnectTimer.unref();
}

/** Start the LISTEN backbone. Call once at server start(). No-op if already started. */
function startListener() {
  if (_listenClient || _reconnectTimer) return;
  _stopping = false;
  _connectListener();
}

/** Stop the listener + cancel any pending reconnect/coalesce timers (graceful shutdown). */
async function stopListener() {
  _stopping = true;
  if (_reconnectTimer) {
    clearTimeout(_reconnectTimer);
    _reconnectTimer = null;
  }
  for (const timer of _pending.values()) clearTimeout(timer);
  _pending.clear();
  const client = _listenClient;
  _listenClient = null;
  if (client) {
    try {
      await client.end();
    } catch (_) {
      /* ignore */
    }
  }
}

module.exports = {
  CHANNEL,
  HEARTBEAT_MS,
  addConnection,
  removeConnection,
  connectionCount,
  atCapacity,
  emit,
  emitAfterCommit,
  onResource,
  startListener,
  stopListener,
  __test: Object.freeze({ fanOut: _fanOut }),
};
