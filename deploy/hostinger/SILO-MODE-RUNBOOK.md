# Silo Mode (Tenant-Isolated Database) — Ops Runbook

> **Status:** D187 V1 = **provisioning marker + manual cutover**. The app does NOT auto-route a silo
> tenant to a separate database yet. Marking a tenant `silo` records intent; this runbook is the manual
> cutover an operator runs for a real enterprise silo deal. — 2026-07-02

## Why this is manual (the honest constraint)

The whole backend runs on **one Neon Postgres database**, one schema (`anvatrix`), one `pool` +
`adminPool` pair (`backend/src/db.js`). Tenant isolation today is **logical** (Row-Level Security in
`db/rls.sql`), not **physical**. Two hard blockers make automatic live silo routing a multi-week
project, not a flag flip:

1. **No per-tenant pool routing.** `middleware/tenantContext.js` unconditionally `pool.connect()`s the
   single shared DB. A silo needs `db.js` to resolve a *different* connection string per tenant.
2. **23 cross-tenant sweepers run on the ONE `adminPool`** (`backend/src/jobs/*` — dunning, leave
   accrual, erasure, exports, webhook/automation dispatch, call-recording retention, attendance
   sweepers, …). A physically-separate silo database is **invisible** to `adminPool`, so every global
   sweep would silently skip the silo tenant until each sweeper is rewritten to fan out per silo pool.

So V1 marks the tenant and an operator performs the cutover below. Automatic routing is a future item.

## The marker API (platform staff only)

```
GET  /platform/tenants/:id/isolation      → { isolation_mode, silo }
PUT  /platform/tenants/:id/isolation       { isolation_mode: 'pool'|'silo', provisioning_note? }
```
`PUT … 'silo'` sets `tenants.isolation_mode='silo'` + `tenants.settings.silo = { requested_by,
requested_at, status:'requested', note }`. Routing is unchanged; this is the audit record + work order.

## Cutover checklist (operator, per silo tenant)

1. **Provision** a dedicated Neon **database** (or branch) for the tenant. Neon databases are addressable
   by a distinct connection string; copy-on-write branches are cheapest for a clone-then-prune.
2. **DDL**: run `db/schema.sql` then `db/rls.sql` against the new database (same roles: `anvatrix_app`,
   `anvatrix_platform_app`).
3. **Move data**: `pg_dump --data-only --table 'anvatrix.*'` filtered to `WHERE tenant_id = <id>` (or a
   logical-replication copy), restore into the silo DB. Verify row counts per table.
4. **Wire routing** (code change, gated on `isolation_mode='silo'`): add a per-tenant pool registry in
   `db.js` (`Map<tenantId, Pool>` keyed off a new `tenants.silo_connection_string`), and have
   `tenantContext` resolve the silo pool before connecting. Until this ships, do NOT flip production
   traffic — the marker alone keeps the tenant on the pool DB (safe).
5. **Sweepers**: decide per sweeper — fan out over silo pools, or run a tenant-scoped equivalent inside
   the silo. Do NOT leave a silo tenant un-swept (missed dunning = billing gap; missed erasure = DPDP
   breach).
6. **Cutover**: freeze writes briefly, final delta-sync, flip routing, smoke-test (`/health`, a login,
   a punch, a lead create), then `PUT … isolation` status → note the completion + set
   `settings.silo.status='active'`.
7. **Rollback**: routing still reads `isolation_mode`; set back to `pool` to revert to the shared DB
   (data written to the silo since cutover must be synced back first).

## Reversal

`PUT /platform/tenants/:id/isolation { isolation_mode: 'pool' }` marks the tenant back to pool. Perform
the data sync-back BEFORE flipping, or writes made in the silo are stranded.
