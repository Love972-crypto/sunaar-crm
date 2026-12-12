'use strict';
// ============================================================================
// Day 67 (T1 rate-limit verification) — proves the per-tenant limiter actually
// 429s a single tenant at its plan's `rate_per_min`. OWNER-HAND, NOT a CI test.
//
// 🔴 Lives in loadtest/ (NOT test/) ON PURPOSE: `node --test` (npm test) auto-runs
//    every .js under test/. This script drives a LIVE server + writes nothing it
//    can't see — but it would still fire during the suite, so it stays here with
//    run.js / seed-tenants.js / teardown.js.
//
// What it checks (blueprint §7.12.2 — middleware/tenantRateLimit.js):
//   Fire (rpm + MARGIN) authenticated GETs to ONE read endpoint for ONE tenant.
//     • the first `rpm` responses are NOT 429,
//     • a response at/after `rpm+1` IS 429, AND that 429 carries
//         - a present, positive-integer `Retry-After` header, and
//         - `RateLimit-Remaining: 0`   (draft-6 name — the limiter runs
//           standardHeaders:true / legacyHeaders:false, so it is NOT X-RateLimit-*).
//
// 🔴 WHY THE ENV MATTERS (read this before you blame the harness):
//   The limiter SELF-SKIPS when `config.isTest` (NODE_ENV=test or npm test). And the
//   coarse IP floor in server.js bypasses on LOAD_TEST=1. If EITHER is set the run is
//   VACUOUS — you'd see zero 429s and wrongly conclude the limiter is broken. So this
//   harness REFUSES to run (warns + exits 1) if it sees NODE_ENV=test or LOAD_TEST=1.
//   Start the server under test with NO special limiter env:  plain `npm start`
//   (NODE_ENV unset/development, LOAD_TEST unset). The free-plan cap is 60/min and the
//   IP floor is 3000/min, so firing ~75 requests trips the per-tenant 60 long before
//   the 3000 floor — exactly the path we want to exercise.
//
// Token source (mirrors run.js):
//   • TOKEN=<jwt> in the env  → used directly, NO database needed. With TOKEN you must
//     also pass RPM=<n> (we can't read the plan without the DB); defaults to 60 (free)
//     with a loud note if RPM is omitted.
//   • else loadtest/tenants.json (written by seed-tenants.js) → uses tenants[0], and
//     resolves that tenant's real cap via the SAME planRateCache.getTenantRpm() the
//     limiter uses (adminPool join on tenant_subscriptions) — so the threshold is exact.
//
// Run (PowerShell — Vipin's shell), AGAINST A DISPOSABLE NEON BRANCH:
//   # terminal 1 — server with the limiter LIVE (no LOAD_TEST, NODE_ENV unset):
//   cd "D:\Apps\Anvatrix AI CRM\backend"; npm start
//   # terminal 2 — either path:
//   $env:TOKEN="<paste a tenant access token>"; node loadtest/rate-limit.js
//   #   …or, after seed-tenants.js has written tenants.json:
//   node loadtest/rate-limit.js
//
// Exit code: 0 = PASS, 1 = FAIL (or a vacuous-env / setup refusal).
// ============================================================================
const fs = require('fs');
const path = require('path');

const BASE_URL = process.env.BASE_URL || 'http://localhost:3000';
// The endpoint we hammer. Any authenticated /v1 GET works (the limiter wraps all of /v1);
// /v1/dashboard is a cheap single-tenant read. Overridable in case the route ever moves.
const ENDPOINT = process.env.ENDPOINT || '/v1/dashboard';
// How many requests to fire ABOVE the cap so the 429 is unmistakable (and survives the
// off-by-one at the window edge). 15 extra on top of a 60 cap = 75 requests total.
const MARGIN = Number(process.env.MARGIN || 15);

// ── ANSI helpers (plain strings if not a TTY, so piping to a file stays clean) ──────────
const tty = process.stderr.isTTY;
const red = (s) => (tty ? `\x1b[31m${s}\x1b[0m` : s);
const green = (s) => (tty ? `\x1b[32m${s}\x1b[0m` : s);
const yellow = (s) => (tty ? `\x1b[33m${s}\x1b[0m` : s);
const bold = (s) => (tty ? `\x1b[1m${s}\x1b[0m` : s);

function die(msg) {
  process.stderr.write(`${red('✗ ' + msg)}\n`);
  process.exit(1);
}

// ── Loud preamble: refuse to run in any environment that bypasses the limiter ───────────
// NODE_ENV=test (or running under `npm test`) → tenantRateLimit self-skips (config.isTest).
// LOAD_TEST=1 → server.js bypasses the IP floor for the Day-45 generator. Either makes a
// rate-limit check meaningless. We check OUR env (this process passes nothing to the server,
// so this is really a reminder of how the SERVER must have been started — but catching it
// here stops the obvious "I set it in the same shell" foot-gun).
function preflight() {
  process.stderr.write(`${bold('Day-67 rate-limit verification')} → ${BASE_URL}${ENDPOINT}\n`);
  const nodeEnv = process.env.NODE_ENV;
  const npmEvent = process.env.npm_lifecycle_event; // 'test' when launched via `npm test`
  const problems = [];
  if (nodeEnv === 'test') problems.push(`NODE_ENV=test`);
  if (npmEvent === 'test') problems.push(`running under \`npm test\` (npm_lifecycle_event=test)`);
  if (process.env.LOAD_TEST === '1') problems.push(`LOAD_TEST=1`);
  if (problems.length) {
    process.stderr.write(
      `\n${red('✗ VACUOUS-RUN GUARD')} — the limiter is BYPASSED in this environment:\n` +
        problems.map((p) => `    • ${p}\n`).join('') +
        `\n  The per-tenant limiter self-skips when config.isTest, and the IP floor skips on\n` +
        `  LOAD_TEST=1. A run here would see ZERO 429s and FALSELY look like a pass/break.\n` +
        `  ${bold('Start the server and this harness with NODE_ENV unset (development) and LOAD_TEST unset.')}\n`
    );
    process.exit(1);
  }
  process.stderr.write(
    `${green('✓')} env clean (NODE_ENV=${nodeEnv || '<unset>'}, LOAD_TEST=${process.env.LOAD_TEST || '<unset>'}) — limiter should be LIVE\n`
  );
}

// Resolve { token, rpm, source } from TOKEN (+RPM) or tenants.json (+DB plan lookup).
async function resolveTarget() {
  if (process.env.TOKEN) {
    const rpmEnv = process.env.RPM;
    const rpm = Number(rpmEnv);
    if (rpmEnv && (!Number.isInteger(rpm) || rpm <= 0)) {
      die(`RPM=${rpmEnv} is not a positive integer.`);
    }
    if (!rpmEnv) {
      process.stderr.write(
        `${yellow('!')} RPM not set with TOKEN — assuming ${bold('60')} (free plan). ` +
          `Pass RPM=<plan rate_per_min> if this tenant is starter/growth/enterprise.\n`
      );
    }
    return { token: process.env.TOKEN, rpm: rpmEnv ? rpm : 60, source: 'env TOKEN' };
  }

  // No TOKEN → fall back to the seeded tenants.json (run.js's exact source).
  const file = path.join(__dirname, 'tenants.json');
  if (!fs.existsSync(file)) {
    die(
      `No TOKEN env and no loadtest/tenants.json. Either set TOKEN=<jwt> (and RPM=<cap>), ` +
        `or run \`node loadtest/seed-tenants.js\` first.`
    );
  }
  let tenants;
  try {
    tenants = JSON.parse(fs.readFileSync(file, 'utf8'));
  } catch (e) {
    die(`loadtest/tenants.json is not valid JSON: ${e.message}`);
  }
  if (!Array.isArray(tenants) || !tenants.length) {
    die(`loadtest/tenants.json has no tenants — re-run seed-tenants.js.`);
  }
  const t = tenants[0];
  if (!t || !t.token || !t.tenantId) {
    die(`tenants.json[0] is missing token/tenantId — re-run seed-tenants.js.`);
  }
  // Resolve the EXACT cap the limiter will enforce, via the same code path it uses.
  // (planRateCache reads tenant_subscriptions on adminPool — needs backend/.env pointed at
  // the SAME Neon branch the server is running against.)
  let rpm;
  let pool;
  try {
    // eslint-disable-next-line global-require
    const { getTenantRpm } = require('../src/services/planRateCache');
    // eslint-disable-next-line global-require
    ({ adminPool: pool } = require('../src/db'));
    rpm = await getTenantRpm(t.tenantId);
  } catch (e) {
    die(
      `Could not resolve the plan rate for tenant ${t.tenantId} via planRateCache ` +
        `(${e.message}). Point backend/.env at the test branch, or use TOKEN + RPM instead.`
    );
  } finally {
    if (pool && pool.end) await pool.end().catch(() => {});
  }
  if (!Number.isInteger(rpm) || rpm <= 0) {
    die(`Resolved a non-positive rpm (${rpm}) for tenant ${t.tenantId} — check the plan seed.`);
  }
  return { token: t.token, rpm, source: `tenants.json[0] (tenant ${t.tenantId})` };
}

// Fire one GET, return { status, retryAfter, remaining } pulling the draft-6 headers.
async function fireOne(token) {
  const res = await fetch(`${BASE_URL}${ENDPOINT}`, {
    headers: { authorization: `Bearer ${token}` },
  });
  await res.arrayBuffer(); // drain the body so the socket frees for keep-alive reuse
  return {
    status: res.status,
    retryAfter: res.headers.get('retry-after'),
    // draft-6 name (standardHeaders:true). We deliberately do NOT read X-RateLimit-Remaining.
    remaining: res.headers.get('ratelimit-remaining'),
  };
}

async function main() {
  preflight();
  const { token, rpm, source } = await resolveTarget();
  const total = rpm + MARGIN;

  process.stderr.write(
    `target: ${source}\n` +
      `cap (rate_per_min) = ${bold(String(rpm))} · firing ${bold(String(total))} ` +
      `sequential GETs (${rpm} + ${MARGIN} margin) to ${ENDPOINT}\n\n`
  );

  // SEQUENTIAL on purpose. express-rate-limit's MemoryStore increments a per-key counter; a
  // sequential walk gives a deterministic "request #k" → response mapping, so we can assert the
  // EXACT boundary (req #rpm ok, req #rpm+1 the first 429). A concurrent burst would race the
  // counter and blur which request crossed the line.
  const results = [];
  let firstRejectIdx = -1; // 1-based index of the first 429
  for (let i = 1; i <= total; i += 1) {
    let r;
    try {
      r = await fireOne(token); // eslint-disable-line no-await-in-loop
    } catch (e) {
      die(
        `Request #${i} failed to reach ${BASE_URL}${ENDPOINT}: ${e.message}\n` +
          `  Is the server up on ${BASE_URL}? (start it with \`npm start\`, NODE_ENV unset.)`
      );
    }
    results.push(r);
    if (r.status === 429 && firstRejectIdx === -1) firstRejectIdx = i;
    // A non-2xx that ISN'T 429 before we hit the cap means the request itself is broken
    // (401 bad/expired token, 404 wrong endpoint, 5xx) — the test can't be trusted. Fail loud.
    if (r.status !== 429 && (r.status < 200 || r.status >= 300)) {
      die(
        `Request #${i} returned ${r.status} (not 2xx and not 429). The harness can't verify the ` +
          `limiter through a broken request.\n` +
          `  • 401 → token expired / not a valid tenant access token (re-seed or re-mint).\n` +
          `  • 404 → ${ENDPOINT} not mounted (set ENDPOINT=/v1/customers).\n` +
          `  • 5xx → server error (check the server log / DB branch).`
      );
    }
  }

  // ── Assertions ────────────────────────────────────────────────────────────────────────
  const fails = [];

  // (1) None of the first `rpm` responses may be 429.
  const early429 = results.slice(0, rpm).findIndex((r) => r.status === 429);
  if (early429 !== -1) {
    fails.push(
      `request #${early429 + 1} (≤ cap ${rpm}) was 429 — the limiter rejected BEFORE the cap.\n` +
        `      Likely a STALE 60s window from a previous run (wait 60s and retry), or the tenant's\n` +
        `      real cap is lower than ${rpm} (pass the correct RPM / re-check the plan).`
    );
  }

  // (2) A 429 must appear at/after rpm+1.
  if (firstRejectIdx === -1) {
    fails.push(
      `NO 429 in ${total} requests — the limiter never tripped at cap ${rpm}.\n` +
        `      Was the server started with the limiter LIVE? (NODE_ENV unset AND LOAD_TEST unset).\n` +
        `      Also confirm ${ENDPOINT} is under /v1 (the limiter only wraps /v1/*).`
    );
  } else if (firstRejectIdx < rpm + 1) {
    // already reported by (1) if it's ≤ rpm; keep this branch from double-failing.
    if (early429 === -1) fails.push(`first 429 at #${firstRejectIdx}, earlier than expected #${rpm + 1}.`);
  }

  // (3) The first 429 must carry a present, positive-integer Retry-After AND RateLimit-Remaining:0.
  let rejected;
  if (firstRejectIdx !== -1) {
    rejected = results[firstRejectIdx - 1];
    const ra = rejected.retryAfter;
    const raNum = Number(ra);
    if (ra === null || ra === '') {
      fails.push(`429 is missing the Retry-After header.`);
    } else if (!Number.isInteger(raNum) || raNum <= 0) {
      fails.push(`429 Retry-After="${ra}" is not a positive integer.`);
    }
    const rem = rejected.remaining;
    if (rem === null) {
      fails.push(
        `429 is missing RateLimit-Remaining (draft-6). ` +
          `If you only see X-RateLimit-Remaining, the limiter is on legacyHeaders — it should be standardHeaders:true.`
      );
    } else if (rem.trim() !== '0') {
      fails.push(`429 RateLimit-Remaining="${rem}", expected "0".`);
    }
  }

  // ── Summary ─────────────────────────────────────────────────────────────────────────────
  const n429 = results.filter((r) => r.status === 429).length;
  const n2xx = results.filter((r) => r.status >= 200 && r.status < 300).length;
  const sample = rejected || results[results.length - 1];

  process.stdout.write('\n── Day-67 rate-limit result ──────────────────────────────────\n');
  process.stdout.write(`endpoint            ${ENDPOINT}\n`);
  process.stdout.write(`plan cap (rpm)      ${rpm}\n`);
  process.stdout.write(`requests fired      ${total}  (2xx=${n2xx}, 429=${n429})\n`);
  process.stdout.write(
    `first 429 at        ${firstRejectIdx === -1 ? '— (never)' : `request #${firstRejectIdx}  (expected #${rpm + 1})`}\n`
  );
  process.stdout.write(`observed threshold  ${firstRejectIdx === -1 ? 'n/a' : firstRejectIdx - 1} ok then 429\n`);
  process.stdout.write(
    `429 headers         Retry-After=${sample && sample.status === 429 ? (sample.retryAfter ?? '<none>') : 'n/a'}` +
      ` · RateLimit-Remaining=${sample && sample.status === 429 ? (sample.remaining ?? '<none>') : 'n/a'}\n`
  );
  process.stdout.write('──────────────────────────────────────────────────────────────\n');

  if (fails.length) {
    process.stdout.write(`${red(bold('FAIL'))} — ${fails.length} check(s) failed:\n`);
    fails.forEach((f) => process.stdout.write(`  ${red('✗')} ${f}\n`));
    process.exit(1);
  }
  process.stdout.write(
    `${green(bold('PASS'))} — first ${rpm} allowed, #${firstRejectIdx} got 429 ` +
      `with Retry-After=${rejected.retryAfter} and RateLimit-Remaining=0.\n`
  );
  process.exit(0);
}

main().catch((e) => {
  // Any unexpected throw → non-zero. (Expected setup failures already exited via die().)
  process.stderr.write(`${red('✗ unexpected error: ' + (e && e.stack ? e.stack : e))}\n`);
  process.exit(1);
});
