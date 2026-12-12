# Day-45 load test (T1) — OWNER-HAND

Measures **per-endpoint** p50/p95/p99 + 429s under a 100-tenant fan-out.
🔴 **Run ONLY on a DISPOSABLE Neon branch** (never prod / dev-main).

## Why this lives in `loadtest/` (not `test/`)
`node --test` (`npm test`) auto-runs every `.js` under `test/`. A 100-tenant provisioner
there would fire during the suite + hammer Neon. All load scripts stay here.

## One-time setup
1. **Neon dashboard → Branches → create a branch** of your DB. Turn **autosuspend OFF**.
2. Point `backend/.env` (`DATABASE_URL` / `PG*`) at that branch.
3. Decide the pool size to test and **record it** — default `PG_POOL_MAX` is **10**
   (blueprint target is 50). Saturating 10 measures pool-wait, not SQL.

## Run sequence (PowerShell — Vipin's shell)
```powershell
cd "D:\Apps\Anvatrix AI CRM\backend"

# 1) Seed 100 tenants (each: super_admin + JWT + 5 sample customers via the template)
$env:TENANTS=100; node loadtest/seed-tenants.js          # → loadtest/tenants.json

# 2) Start the server: limiter bypassed + the 3 sweepers OFF + the pool size you're testing
$env:LOAD_TEST=1; $env:REMINDER_SWEEPER_ENABLED="false"; $env:DUNNING_SWEEPER_ENABLED="false"; $env:SLA_SWEEPER_ENABLED="false"; $env:PG_POOL_MAX=50; npm start

# 3) In a SECOND terminal — drive the load for 60s
$env:BASE="http://127.0.0.1:3000"; $env:DURATION_S=60; $env:CONCURRENCY=50; node loadtest/run.js

# 4) Paste the per-endpoint p99 + 429s + the PG_POOL_MAX into docs/PERF-BASELINE-D45.md

# 5) Clean up (or simply DELETE the Neon branch)
node loadtest/teardown.js
```

## Reading the result (the GATE)
- The gate is **per-endpoint p99** (list / create / stage / dashboard) — **never a blended number** (a GET-heavy blend hides a slow write tail).
- If a loaded p99 **>> its "warm" baseline**, that's **pool-wait contention**, not slow SQL — raise `PG_POOL_MAX` and/or note the Neon connection ceiling; don't chase a phantom query.
- With `LOAD_TEST=1` the global limiter is bypassed, so a 429 should be ~0; any remaining 429 is from a per-endpoint limiter worth noting.
- Writes send **NO `Idempotency-Key`** (matches the real Flutter client) → no `idempotency_keys` JSONB rows leak onto the branch.

---

# Day-79 inbound-webhook load test (`webhook-run.js`) — OWNER-HAND

Proves the **inbound WhatsApp webhook** logs every message **exactly once** under a burst — the
pass/fail is a **DB-row integrity gate**, not an HTTP status (an unsigned request 401s + writes
nothing yet still "looks" fine; an INSERT bug still returns 200). Drives the PUBLIC route
`POST /v1/webhooks/whatsapp/360dialog/:tenantId` with a **real `D360-Signature` HMAC**.

## Run sequence (PowerShell — on a DISPOSABLE Neon branch)
```powershell
cd "D:\Apps\Anvatrix AI CRM\backend"

# 1) Seed tenants — the Day-79 seed-tenants ALSO writes a per-tenant webhookSecret into tenants.json
#    (encrypted into tenant_comms_config so the server can verify). Needs DB_ENCRYPTION_KEY set.
$env:TENANTS=50; node loadtest/seed-tenants.js

# 2) Start the server: limiter bypassed (a burst from one IP would 429) + sweepers off + pool size
$env:LOAD_TEST=1; $env:REMINDER_SWEEPER_ENABLED="false"; $env:DUNNING_SWEEPER_ENABLED="false"; $env:SLA_SWEEPER_ENABLED="false"; $env:PG_POOL_MAX=50; npm start

# 3) In a SECOND terminal — fire COUNT signed webhooks across CONCURRENCY workers, then assert
$env:BASE="http://127.0.0.1:3000"; $env:COUNT=1000; $env:CONCURRENCY=50; node loadtest/webhook-run.js

# 4) Record the verdict + the PG_POOL_MAX into docs/PERF-BASELINE-D79.md

# 5) Clean up (or DELETE the Neon branch)
node loadtest/teardown.js
```

## The GATE (exit 0 = PASS, 1 = FAIL)
1. **No drops** — every unique injected `wamid` produced exactly one `customer_communications` row.
2. **No duplicates** — no `wamid` produced more than one row (the `pg_advisory_xact_lock` proof).
3. **Retry-storm** — `STORM` (default 25) identical wamids fired concurrently → **exactly one** row.

🔴 If you see **429s**, you forgot `LOAD_TEST=1` — the count gate then FAILS for the wrong reason.
🔴 `tenants.json` from the OLD seed-tenants (no `webhookSecret`) → the harness aborts: re-seed.

---

# Day-67 rate-limit verification (`rate-limit.js`) — OWNER-HAND

Proves the **per-tenant** limiter (`src/middleware/tenantRateLimit.js`, §7.12.2) actually
**429s ONE tenant at its plan's `rate_per_min`** — separate from the Day-45 throughput run.

## 🔴 NEVER set `LOAD_TEST` or `NODE_ENV=test` for this one
The limiter **self-skips when `config.isTest`** (NODE_ENV=test / `npm test`), and the coarse IP
floor in `server.js` bypasses on `LOAD_TEST=1`. With **either** set the run is **vacuous** — you'd
see zero 429s and wrongly think the limiter is broken. The harness **refuses to run** (warns +
exits 1) if it detects them. Start the server (and run the harness) with **`NODE_ENV` unset
(development) and `LOAD_TEST` unset** — plain `npm start`. The free cap is 60/min and the IP floor
is 3000/min, so ~75 requests trip the per-tenant 60 well before the 3000 floor.

## Run (PowerShell — on a DISPOSABLE Neon branch)
```powershell
cd "D:\Apps\Anvatrix AI CRM\backend"

# 1) Server with the limiter LIVE — NO LOAD_TEST, NODE_ENV unset:
npm start

# 2) In a SECOND terminal, EITHER:
#    (a) a token you already have (set RPM if the tenant is NOT free/60):
$env:BASE_URL="http://localhost:3000"; $env:TOKEN="<tenant access token>"; node loadtest/rate-limit.js
#    (b) …or after seed-tenants.js wrote tenants.json (reads tenants[0],
#        resolves its real cap via planRateCache — backend/.env must point at the SAME branch):
node loadtest/rate-limit.js
```
Knobs: `BASE_URL` (default `http://localhost:3000`), `ENDPOINT` (default `/v1/dashboard`),
`MARGIN` (default 15 over the cap), `RPM` (required with `TOKEN` for non-free plans; defaults 60).

## What it asserts (exit 0 = PASS, 1 = FAIL)
Fires `rpm + MARGIN` **sequential** GETs to one read endpoint for one tenant, then checks:
1. the first `rpm` responses are **not** 429;
2. a response **at/after `rpm+1` is 429**;
3. that 429 has a present, **positive-integer `Retry-After`**, and **`RateLimit-Remaining: 0`**
   (draft-6 name — the limiter is `standardHeaders:true, legacyHeaders:false`, so it is **not**
   `X-RateLimit-Remaining`).

Sequential (not concurrent) so "request #k → response" is deterministic and the exact boundary is
assertable. If a 429 appears **before** the cap, it's almost always a **stale 60s window** from a
prior run — wait 60s and retry (the MemoryStore counter persists for the window).

## Files
- `seed-tenants.js` — provision N tenants via `provisionTenant()` directly → `tenants.json` (Day-79: also a per-tenant `webhookSecret`).
- `run.js` — the Day-45 HTTP generator (per-endpoint histograms + warm baseline).
- `webhook-run.js` — Day-79 inbound-webhook burst + DB-row integrity gate (this section).
- `rate-limit.js` — Day-67 per-tenant 429 boundary + draft-6 header check.
- `teardown.js` — FK-safe, `zzload-`-scoped sweep (or just drop the branch).
