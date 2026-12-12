'use strict';

const { adminPool } = require('../db');
const { config } = require('../config');
const logger = require('../logger');
const channelConnections = require('../services/channelConnections');
const repair = require('../services/metaSubscriptionRepair');

let timer = null;
let active = null;
let running = false;
let readinessWarningLogged = false;

function cfg() {
  return config.metaSubscriptionRepair || {};
}

function safeError(error) {
  return String(error && error.message ? error.message : 'Meta subscription repair failed')
    .replace(/(access[_ -]?token|app[_ -]?secret)\s*[:=]\s*\S+/gi, '$1=[redacted]')
    .slice(0, 500);
}

async function tick(opts = {}) {
  if (running) return 0;
  running = true;
  let processed = 0;
  try {
    const pool = opts.pool || adminPool;
    if (!(await channelConnections.tableReady(pool))) {
      if (!readinessWarningLogged) {
        logger.error('[meta-subscriptions] channel connection migration missing; repair paused');
        readinessWarningLogged = true;
      }
      return 0;
    }
    readinessWarningLogged = false;
    const limit = Math.min(Math.max(Number(opts.batchLimit || cfg().batchLimit) || 5, 1), 10);
    for (let index = 0; index < limit; index += 1) {
      // eslint-disable-next-line no-await-in-loop
      const result = await repair.processOne(opts);
      if (result === 'empty') break;
      if (result !== 'stale_generation' && result !== 'lease_lost') processed += 1;
    }
    return processed;
  } finally {
    running = false;
  }
}

function kick() {
  if (active || running) return;
  active = tick().catch((error) => {
    logger.error({ err: safeError(error) }, '[meta-subscriptions] repair tick failed');
  });
  active.finally(() => { active = null; });
}

function start() {
  if (timer || cfg().sweeperEnabled === false) return;
  const meta = config.meta || {};
  if (!meta.appId || !meta.appSecret || !meta.verifyToken) {
    logger.warn('[meta-subscriptions] Meta app is not configured; repair worker not started');
    return;
  }
  const everyMs = Math.max(Number(cfg().sweepIntervalMs) || 30000, 1000);
  timer = setInterval(kick, everyMs);
  timer.unref();
  kick();
  logger.info({ everyMs }, '[meta-subscriptions] repair worker started');
}

async function stop() {
  if (timer) clearInterval(timer);
  timer = null;
  if (active) await active.catch(() => {});
  running = false;
}

module.exports = {
  safeError,
  tick,
  start,
  stop,
};
