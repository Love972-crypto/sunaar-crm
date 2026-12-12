'use strict';
// ============================================================================
// Day 45 (T1 load test) — HTTP load generator. Reads loadtest/tenants.json and drives
// CONCURRENCY workers for DURATION_S against the 4 hot endpoints across ALL tenants,
// then prints PER-ENDPOINT p50/p95/p99 + 429-count + throughput. OWNER-HAND.
//
// Run AFTER the server is up with:  LOAD_TEST=1  (bypasses the global limiter — the harness
// reports 429s itself), the 4 background sweepers DISABLED, and PG_POOL_MAX set + recorded,
// on a disposable Neon branch. Then:
//   BASE=http://127.0.0.1:3000 DURATION_S=60 CONCURRENCY=50 node loadtest/run.js
//
// Methodology (DAY45-PLAN §2): per-ENDPOINT gates (never a blended p99); writes carry NO
// Idempotency-Key (matches the Flutter client → no JSONB leak); a warm-up single-request
// baseline is printed so a loaded-p99 >> baseline reveals pool-wait contention, not slow SQL.
// ============================================================================
const fs = require('fs');
const path = require('path');

const BASE = process.env.BASE || 'http://127.0.0.1:3000';
const DURATION_S = Number(process.env.DURATION_S || 60);
const CONCURRENCY = Number(process.env.CONCURRENCY || 50);

const tenants = JSON.parse(fs.readFileSync(path.join(__dirname, 'tenants.json'), 'utf8'));
if (!tenants.length) {
  console.error('No tenants in loadtest/tenants.json — run seed-tenants.js first.');
  process.exit(1);
}

// Read-heavy CRM mix: list 55% · dashboard 20% · create 18% · stage 7%.
const MIX = [['list', 55], ['dashboard', 20], ['create', 18], ['stage', 7]];
function pickEndpoint() {
  let r = Math.random() * 100;
  for (const [name, w] of MIX) if ((r -= w) <= 0) return name;
  return 'list';
}

const fresh = () => ({ lat: [], ok: 0, n429: 0, nOther: 0, nErr: 0 });
let stats = Object.fromEntries(MIX.map(([n]) => [n, fresh()]));
const recentIds = new Map(); // tenantId → [recent customer ids] for stage patches

async function hit(tenant, name) {
  const auth = { authorization: `Bearer ${tenant.token}` };
  const t0 = process.hrtime.bigint();
  let status = 0;
  try {
    if (name === 'list') {
      const r = await fetch(`${BASE}/v1/customers?page=1&limit=25`, { headers: auth });
      status = r.status;
      await r.arrayBuffer();
    } else if (name === 'dashboard') {
      const r = await fetch(`${BASE}/v1/dashboard`, { headers: auth });
      status = r.status;
      await r.arrayBuffer();
    } else if (name === 'create') {
      const r = await fetch(`${BASE}/v1/customers`, {
        method: 'POST',
        headers: { ...auth, 'content-type': 'application/json' }, // NO Idempotency-Key (intentional)
        body: JSON.stringify({
          name: `LL ${Math.random().toString(36).slice(2, 8)}`,
          phone: `+9199${Math.floor(Math.random() * 1e8).toString().padStart(8, '0')}`,
          custom_fields: { _sample: true }, // so the existing admin sweep can reclaim it
        }),
      });
      status = r.status;
      const j = await r.json().catch(() => null);
      const id = j && (j.id || (j.customer && j.customer.id));
      if (id) {
        const arr = recentIds.get(tenant.tenantId) || [];
        arr.push(id);
        if (arr.length > 20) arr.shift();
        recentIds.set(tenant.tenantId, arr);
      }
    } else if (name === 'stage') {
      const arr = recentIds.get(tenant.tenantId) || [];
      if (!arr.length) return hit(tenant, 'create'); // no id yet → do a create instead
      const id = arr[Math.floor(Math.random() * arr.length)];
      const r = await fetch(`${BASE}/v1/customers/${id}`, {
        method: 'PATCH',
        headers: { ...auth, 'content-type': 'application/json' },
        body: JSON.stringify({ lifecycle_stage: 'opportunity', stage_change_reason: 'loadtest' }),
      });
      status = r.status;
      await r.arrayBuffer();
    }
  } catch (e) {
    stats[name].nErr += 1;
    return undefined;
  }
  const ms = Number(process.hrtime.bigint() - t0) / 1e6;
  const s = stats[name];
  if (status === 429) s.n429 += 1;
  else if (status >= 200 && status < 300) { s.ok += 1; s.lat.push(ms); }
  else s.nOther += 1;
  return undefined;
}

function pct(arr, p) {
  if (!arr.length) return 0;
  const a = arr.slice().sort((x, y) => x - y);
  return a[Math.min(a.length - 1, Math.floor((p / 100) * a.length))];
}

async function worker(deadline) {
  while (Date.now() < deadline) {
    const tenant = tenants[Math.floor(Math.random() * tenants.length)];
    await hit(tenant, pickEndpoint()); // eslint-disable-line no-await-in-loop
  }
}

async function baseline() {
  // One warm request per endpoint against the idle server → the pool-wait reference.
  const t = tenants[0];
  const base = {};
  for (const name of ['list', 'dashboard', 'create']) {
    const t0 = process.hrtime.bigint();
    await hit(t, name); // eslint-disable-line no-await-in-loop
    base[name] = Number(process.hrtime.bigint() - t0) / 1e6;
  }
  stats = Object.fromEntries(MIX.map(([n]) => [n, fresh()])); // discard baseline samples
  return base;
}

async function main() {
  process.stderr.write(
    `Load: ${tenants.length} tenants · ${CONCURRENCY} workers · ${DURATION_S}s → ${BASE}\n`
  );
  const base = await baseline();
  const deadline = Date.now() + DURATION_S * 1000;
  await Promise.all(Array.from({ length: CONCURRENCY }, () => worker(deadline)));

  console.log('\n── Per-endpoint results ─────────────────────────────────────');
  let total = 0;
  for (const [name] of MIX) {
    const s = stats[name];
    total += s.ok + s.n429 + s.nOther + s.nErr;
    console.log(
      `${name.padEnd(10)} ok=${String(s.ok).padEnd(6)} 429=${String(s.n429).padEnd(5)} ` +
        `other=${String(s.nOther).padEnd(4)} err=${String(s.nErr).padEnd(4)} ` +
        `p50=${pct(s.lat, 50).toFixed(0)}ms p95=${pct(s.lat, 95).toFixed(0)}ms ` +
        `p99=${pct(s.lat, 99).toFixed(0)}ms (warm ${(base[name] || 0).toFixed(0)}ms)`
    );
  }
  console.log(`\nthroughput ≈ ${(total / DURATION_S).toFixed(0)} req/s · total ${total} reqs`);
  console.log(
    'GATE = per-endpoint p99 (NOT blended). p99 >> warm-baseline ⇒ pool-wait, not slow SQL.\n' +
      `Record the PG_POOL_MAX you ran with + the 429 counts in docs/PERF-BASELINE-D45.md.`
  );
}

main();
