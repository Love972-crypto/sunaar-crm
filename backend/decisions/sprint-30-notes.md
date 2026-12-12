# Sprint 30 — Data export + privacy v2 (decisions & owner actions)

Days 146–150 (W30): tenant data export → right-to-erasure → privacy policy v2 →
DPA v2 + re-sign → Phase 3 retrospective. The data-lifecycle half of DPDP (access /
portability / erasure) + the published-policy refresh, closing Phase 3.

> 🚩 OWNER runs (once, against each DB):
> ```
> node db/run-sql.js migrate-tenant-data-exports.sql
> npm run migrate:rls          # tenant_data_exports added to the FOREACH array
> ```
> (Also registered in `db/migrate-all.js` `beforeRls`, so a fresh-DB `npm run migrate:all` is enough.)
> No migration for the erasure job (it drives the Day-141 `dpdp_requests`) or for DPA v2
> (the signed version rides `tenants.settings`).
>
> 🚩 OWNER one-off after the DPA text update:
> ```
> node db/notify-dpa-resign.js --dry-run   # count tenants due
> node db/notify-dpa-resign.js             # email them the re-sign request
> ```

---

## Day 146 — Tenant data export (SHIPPED + verified)

`anvatrix.tenant_data_exports` (tenant-scoped, RLS) — the durable job queue + audit of full-workspace
exports (DPDP §11 access/portability). Admin route at **`/v1/dpdp/export`** (`routes/dpdpExport.js`):
`POST /` queues a job (deduped — one in-flight per tenant; returns the existing one instead of stacking),
`GET /` lists, `GET /:id` status. `jobs/tenantExportSweeper.js` (in-process setInterval, adminPool, FOR
UPDATE SKIP LOCKED) drains pending jobs:

1. `services/tenantExport.js` builds an **encrypted ZIP** — every anvatrix table with a `tenant_id` column
   is discovered dynamically (so a future table is auto-included) MINUS a DENYLIST of secret/ephemeral
   tables (encrypted BSP/webhook/OAuth tokens, refresh/reset/verify tokens, idempotency keys). One
   `<table>.json` per table + `tenant.json` + `manifest.json`, zipped (`jszip`), then the ZIP bytes are
   AES-256-GCM-encrypted at rest (`encrypt(zipBuffer.toString('base64'))`) so a leaked link / R2 itself
   never exposes raw PII.
2. Upload to R2 (`putObjectBytes`), presign a GET link with a **7-day TTL** (`config.dpdp.exportLinkTtlSeconds`),
   stamp the job `completed` + `url_expires_at`, and **email the requester** the link (`mail.sendDataExportEmail`).

`jszip` promoted from a transitive dep to an explicit one in `package.json`. Tests: route (admin gate +
dedup) + the full sweeper pipeline, asserting the captured R2 bytes DECRYPT back to a ZIP containing the
seeded customer (and that denylisted secret tables are absent).

## Day 147 — Right-to-erasure (SHIPPED + verified)

`jobs/erasureSweeper.js` (in-process setInterval, adminPool) drains APPROVED erasure DSRs — `dpdp_requests`
with `request_type='erasure'`, `status='in_progress'` (the Day-141 admin approval), `customer_id` set —
in ONE transaction per DSR (FOR UPDATE SKIP LOCKED):

- delete `customer_communications` (message content/phone — soft ref, no FK → explicit delete),
- **hard-delete the customer** → verified live FK graph: CASCADE `customer_sources`/`tasks`/
  `wa_broadcast_recipients`, SET NULL `call_logs`/`call_recordings`/`dpdp_requests`. Recordings are
  deliberately RETAINED (de-linked): regulated verticals are under a legal retention hold (§10.4) and the
  erased identity is severed either way — there are ZERO blocking (NO ACTION/RESTRICT) FKs, so a plain
  DELETE cascades cleanly,
- write a `customer.erased` **audit event** to `domain_events` (the tenant audit log reads it; payload
  carries NO erased PII, only the dsr_id + outcome; `dedupeKey: erasure:<dsr_id>` is the idempotency fence),
- close the DSR (`completed` + `resolved_at` + note) — its own `customer_id` SET-NULLs but the row survives
  as the accountability record.

Disabled by a deliberate `DPDP_ERASURE_SWEEPER_ENABLED=false` (irreversible). Tests: approved erasure
hard-deletes + cascades + de-links the call + audits + closes the DSR; a pending (non-approved) DSR is
untouched.

## Day 148 — Privacy policy v2 + sub-processor list (SHIPPED)

`privacy_page.dart` bumped to **Version 2.0** (EN + HI), §5 sub-processors now names the full set:
**Meta, MSG91, Resend, Razorpay, Cloudflare, Neon, Firebase** (each with its role + Neon/Singapore
residency). Legal render test stays green (title + EN/HI toggle unchanged).

## Day 149 — DPA v2 + re-sign (SHIPPED + verified)

`dpa_page.dart` bumped to **v2.0** with the same full sub-processor list; §9 rewritten from "acceptance
tracking out of scope" to the live in-app acceptance flow. Backend:

- `compliance.DPA_VERSION = 'v2.0'` + `dpaSignedVersion`/`dpaNeedsResign` helpers (read `tenants.settings`).
- **`routes/dpa.js`** at `/v1/dpdp/dpa`: `GET /` status (any member), `POST /accept` (admin) records
  `dpa_signed_version`/`signed_at`/`signed_by` into `tenants.settings`; a stale/mismatched version is
  rejected 409 (a client can't mark itself current for an un-agreed DPA). `GET /v1/settings` also surfaces
  `dpa_current_version` / `dpa_signed_version` / `dpa_needs_resign`.
- **`db/notify-dpa-resign.js`** (one-off owner script): emails every active tenant's super_admin who hasn't
  signed the current version; `--dry-run` counts. `mail.sendDpaResignEmail`.

Tests (`dpa.test.js`): needs_resign true → stale-version 409 → member 403 → admin accept records + flips
false → `GET /v1/settings` reflects it.

## Day 150 — Phase 3 retrospective (VERIFIED)

See `PHASE-3-RETROSPECTIVE.md`. Full backend suite green; new tests this sprint: `tenantExport` (2) ·
`erasureSweeper` (2) · `dpa` (5). EOD: **PHASE 3 COMPLETE — DPDP compliance + automation + integrations live.**

### Config (all `intEnv`/`bool`, safe defaults — `config.dpdp`)
`DPDP_EXPORT_SWEEP_INTERVAL_MS=30000`, `DPDP_EXPORT_SWEEPER_ENABLED=true`,
`DPDP_EXPORT_LINK_TTL_SECONDS=604800` (7d), `DPDP_EXPORT_MAX_ROWS_PER_TABLE=100000`,
`DPDP_ERASURE_SWEEP_INTERVAL_MS=60000`, `DPDP_ERASURE_SWEEPER_ENABLED=true`. `DB_ENCRYPTION_KEY` is
required for an export to succeed (the job fails `encryption_not_configured` without it).
