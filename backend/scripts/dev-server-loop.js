#!/usr/bin/env node
/**
 * LOCAL DEV ONLY — keep `src/server.js` alive across crashes.
 *
 * Why this exists (13-Sep-2026): a transient DNS failure to the Neon host produced
 * `Error: Connection terminated unexpectedly` from `pg`, which reached the process as an
 * uncaughtException. `server.js` handles that by design — it captures, logs FATAL and calls
 * `process.exit(1)` "so the supervisor restarts a clean process", which is Node's documented
 * guidance and is CORRECT. In production a supervisor (systemd / PM2 / the platform's restart
 * policy) does exactly that.
 *
 * Locally there is no supervisor. `npm run dev` runs `node --watch src/server.js`, and after a
 * crash `--watch` prints "Failed running 'src/server.js'. Waiting for file changes before
 * restarting..." and then sits there. The API stayed down until someone noticed — which is how
 * a five-second network blip turned into a dead backend nobody was told about.
 *
 * This script is the missing supervisor, and nothing more. It does NOT change how the server
 * handles errors, does not swallow anything, and is not used by any production path:
 * `npm run dev` and `npm run start` are untouched.
 *
 *   node scripts/dev-server-loop.js
 *
 * It restarts on ANY exit, with linear backoff, and gives up after MAX_RESTARTS so a server that
 * cannot start (bad env, port in use, syntax error) fails loudly instead of spinning forever.
 */
'use strict';

const { spawn } = require('node:child_process');
const path = require('node:path');

// Overridable so the restart logic below can be exercised against a throwaway child rather than
// a second real API instance sharing the team's database.
const ENTRY = process.env.DEV_SUPERVISOR_ENTRY
  ? path.resolve(process.env.DEV_SUPERVISOR_ENTRY)
  : path.join(__dirname, '..', 'src', 'server.js');
const MAX_RESTARTS = 20;
// Distinguish "crashed after running fine for a while" from "cannot start at all": only the
// latter should count toward the give-up budget.
const HEALTHY_MS = 30_000;
const BASE_DELAY_MS = 1_000;
const MAX_DELAY_MS = 15_000;

let consecutive = 0;
let child = null;
let stopping = false;

function stamp() {
  return new Date().toISOString().slice(11, 19);
}

function start() {
  const startedAt = Date.now();
  child = spawn(process.execPath, [ENTRY], { stdio: 'inherit', env: process.env });

  child.on('exit', (code, signal) => {
    child = null;
    if (stopping) return;

    const ranFor = Date.now() - startedAt;
    if (ranFor >= HEALTHY_MS) consecutive = 0;
    consecutive += 1;

    if (consecutive > MAX_RESTARTS) {
      console.error(
        `[dev-supervisor ${stamp()}] gave up after ${MAX_RESTARTS} restarts without a healthy run. ` +
          'Fix the underlying failure — this is not a blip.',
      );
      process.exit(code == null ? 1 : code);
    }

    const delay = Math.min(BASE_DELAY_MS * consecutive, MAX_DELAY_MS);
    console.error(
      `[dev-supervisor ${stamp()}] server exited (${signal || `code ${code}`}) after ` +
        `${Math.round(ranFor / 1000)}s — restarting in ${delay / 1000}s ` +
        `(attempt ${consecutive}/${MAX_RESTARTS})`,
    );
    // NOT unref'd on purpose: this timer is the only thing keeping the supervisor alive
    // between the child exiting and the next spawn. unref it and the supervisor exits
    // during the gap and never restarts anything.
    setTimeout(start, delay);
  });

  child.on('error', (err) => {
    console.error(`[dev-supervisor ${stamp()}] could not spawn the server:`, err.message);
  });
}

// Ctrl-C and friends should stop the whole thing, not trigger a restart.
for (const sig of ['SIGINT', 'SIGTERM']) {
  process.on(sig, () => {
    stopping = true;
    if (child) child.kill(sig);
    process.exit(0);
  });
}

console.error(`[dev-supervisor ${stamp()}] starting ${path.relative(process.cwd(), ENTRY)}`);
start();
