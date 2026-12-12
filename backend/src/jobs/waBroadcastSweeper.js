'use strict';
// WhatsApp bulk-send sweeper. Keeps tests quiet because server.start() is the only caller.
const logger = require('../logger');
const { config } = require('../config');
const broadcasts = require('../services/whatsappBroadcasts');

let timer = null;
let running = false;
let active = null;

async function tick(opts = {}) {
  if (running) return 0;
  running = true;
  try {
    return await broadcasts.tick(opts);
  } finally {
    running = false;
  }
}

function start() {
  if (timer || !config.waBroadcasts.sweeperEnabled) return;
  timer = setInterval(() => {
    if (running) return;
    active = tick().catch((e) => logger.error({ err: e.message }, '[wa-broadcast] tick crash'));
    active.finally(() => {
      active = null;
    });
  }, config.waBroadcasts.sweepIntervalMs);
  timer.unref();
  logger.info(
    { everyMs: config.waBroadcasts.sweepIntervalMs, batchLimit: config.waBroadcasts.batchLimit },
    '[wa-broadcast] sweeper started',
  );
}

async function stop() {
  if (timer) {
    clearInterval(timer);
    timer = null;
  }
  const inFlight = active;
  if (inFlight) {
    try {
      await inFlight;
    } catch {
      /* already logged */
    }
  }
  running = false;
}

module.exports = { tick, start, stop };
