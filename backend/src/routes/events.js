'use strict';

// GET /v1/events — the Server-Sent Events (SSE) stream a signed-in client holds open to receive
// tiny "resource changed" pings (see services/realtime.js). One long-lived HTTP response per client;
// the client refetches the changed resource via its normal REST endpoint (invalidate-and-refetch).
//
// Auth is the standard bearer token (authRequired) — we stream via a normal HTTP request on the
// client (NOT browser EventSource, which can't set an Authorization header), so the header works.

const express = require('express');
const { authRequired } = require('../middleware/auth');
const { ipGate } = require('../middleware/ipGate');
const realtime = require('../services/realtime');

const router = express.Router();

// Browser EventSource (web client) CANNOT set an Authorization header — only the URL. So accept the
// access token via `?token=` and fold it into the header before authRequired runs. (Mobile/desktop
// send the normal header.) The token is short-lived + the stream is HTTPS-only.
function tokenFromQuery(req, _res, next) {
  if (!req.headers.authorization && typeof req.query.token === 'string' && req.query.token) {
    req.headers.authorization = `Bearer ${req.query.token}`;
  }
  next();
}

router.get('/', tokenFromQuery, authRequired, ipGate, (req, res) => {
  // Backpressure guard: never let connections grow unbounded on one process. A rejected client
  // falls back to slow polling, so this is graceful, not a hard failure.
  if (realtime.atCapacity()) {
    return res.status(503).json({ error: 'realtime_at_capacity' });
  }

  // SSE handshake. `X-Accel-Buffering: no` tells nginx not to buffer the stream; `no-transform`
  // keeps any proxy from gzip-buffering it.
  res.writeHead(200, {
    'Content-Type': 'text/event-stream; charset=utf-8',
    'Cache-Control': 'no-cache, no-transform',
    Connection: 'keep-alive',
    'X-Accel-Buffering': 'no',
  });
  if (typeof res.flushHeaders === 'function') res.flushHeaders();

  // Tell the browser/client how long to wait before reconnecting, then a hello comment so the
  // connection is "open" immediately (some proxies only forward after the first byte).
  res.write('retry: 5000\n\n');
  res.write(': connected\n\n');

  const conn = {
    res,
    userId: req.auth.userId,
    role: req.auth.role,
    branchId: req.auth.branchId,
    alive: true,
  };
  realtime.addConnection(req.auth.tenantId, conn);

  // Keep-alive ping so proxies / load balancers don't reap the idle stream.
  const heartbeat = setInterval(() => {
    try {
      if (res.write(': ping\n\n') === false) {
        // Never let an idle, slow client accumulate heartbeat bytes forever.
        // Cursor-backed REST recovery makes dropping and reconnecting safe.
        conn.alive = false;
        cleanup();
        if (typeof res.destroy === 'function') res.destroy();
        else res.end();
      }
    } catch (_) {
      conn.alive = false;
      cleanup();
    }
  }, realtime.HEARTBEAT_MS);
  if (heartbeat.unref) heartbeat.unref();

  let cleaned = false;
  function cleanup() {
    if (cleaned) return;
    cleaned = true;
    clearInterval(heartbeat);
    realtime.removeConnection(req.auth.tenantId, conn);
  }

  // Client closed the tab / lost the network / navigated away.
  req.on('close', cleanup);
  res.on('error', cleanup);
});

module.exports = router;
