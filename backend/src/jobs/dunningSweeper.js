// Dunning sweeper (apptask Day 35 T4). In-process setInterval (mirrors slaSweeper /
// reminderSweeper — NO Redis/BullMQ). Each tick sends the due T+3 / T+7 dunning emails
// and expires subscriptions past the 14-day grace, via dunning.sweepDunning (cross-
// tenant → adminPool). Started ONLY from server.start() so test requires spin no timer.
const { adminPool } = require('../db');
const logger = require('../logger');
const { config } = require('../config');
const dunning = require('../services/dunning');

let timer = null;
let running = false; // in-process overlap guard
let active = null; // in-flight tick promise (so stop() can await it)

async function tick(opts = {}) {
  if (running) return 0;
  running = true;
  try {
    const r = await dunning.sweepDunning(adminPool, { log: logger, ...opts });
    return r.acted;
  } finally {
    running = false;
  }
}

function start() {
  if (timer || !config.dunning.sweeperEnabled) return;
  timer = setInterval(() => {
    if (running) return; // skip an overlapping tick without clobbering `active`
    active = tick().catch((e) => logger.error({ err: e.message }, '[dunning] tick crash'));
    active.finally(() => {
      active = null;
    });
  }, config.dunning.sweepIntervalMs);
  timer.unref();
  logger.info({ everyMs: config.dunning.sweepIntervalMs }, '[dunning] sweeper started');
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
      /* already logged by the interval .catch */
    }
  }
  running = false;
}

module.exports = { tick, start, stop };
