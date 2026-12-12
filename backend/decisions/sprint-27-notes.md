# Sprint 27 — Outbound Tenant Webhooks (decisions & owner actions)

Days 131–135 (W27): `tenant_webhooks` (subscriptions) → `webhook_deliveries` (delivery ledger +
fan-out) → HMAC `t=,v1=` signing → exponential-backoff retry → review. Builds on the Sprint-25/26
domain-event engine (`domain_events` + `eventBus` + `automationDispatcher`). OUTBOUND mirror of the
Day-118 INBOUND lead webhooks.

> 🚩 OWNER runs (once, against each DB):
> ```
> node db/run-sql.js migrate-tenant-webhooks.sql
> node db/run-sql.js migrate-webhook-deliveries.sql
> node db/run-sql.js migrate-drop-orphan-automation-triggers.sql
> npm run migrate:rls          # tenant_webhooks + webhook_deliveries added to the FOREACH array
> ```
> (All three are also registered in `db/migrate-all.js`, so a fresh-DB `npm run migrate:all` is enough.)

---

## ⚠️ Pre-release orphan reconciliation (discovered Day 131, IMPORTANT)

The dev DB carried artifacts from an ABANDONED earlier iteration that built webhook fan-out at the
DB-trigger level, NOT in the app. None of it was in any committed migration. It actively broke core
writes once Day 132 changed `webhook_deliveries.event_id` to UUID. Reconciled NON-destructively:

- **Empty orphan tables** `tenant_webhooks` / `webhook_deliveries` (event_id BIGINT, FK to a bigint
  `automation_events`): the Day-131/132 migrations are SELF-HEALING — `CREATE TABLE IF NOT EXISTS`
  with the correct schema + a guarded `ALTER COLUMN event_id TYPE uuid` (drops the stale FK first;
  RAISES if the table is non-empty rather than silently nulling). No `DROP TABLE`.
- **5 orphan triggers + 6 functions** (`trg_automation_*` → `automation_emit_event`) on customers/
  tasks/attendance/invoices/subscriptions: removed by `migrate-drop-orphan-automation-triggers.sql`
  (all `DROP … IF EXISTS`, idempotent, no-op on a fresh DB). The shipped design is app-level
  (`eventBus.emit` in routes → `domain_events`), so these triggers conflicted + double-emitted.
- **`anvatrix.automation_events` table (22 dev rows)**: intentionally LEFT IN PLACE — it holds data,
  nothing writes to it now, and deleting data is a separate explicit owner decision. Drop it manually
  if desired: `DROP TABLE anvatrix.automation_events;` (+ its `_id_seq`).

Regression-verified: after the cleanup, the full customer/task/attendance/billing/automation write
paths pass (64 tests across actionExecutor/automationEventBus/billing/attendance + 11 automations).

---

## Day 131 — `tenant_webhooks` + subscription CRUD (SHIPPED + verified)

`anvatrix.tenant_webhooks`: `webhook_url` (https), `secret_enc` (AES-256-GCM, REQUIRED — outbound is
always signed), `event_types TEXT[]` (subset of `eventBus.DOMAIN_EVENT_TYPES`), `is_active`,
`last_delivery_at`. Admin CRUD at **`/v1/webhook-subscriptions`** (`routes/tenantWebhooks.js`):

1. **req.db + RLS (NOT adminPool)** — fail-closed tenant isolation, the `automations.js` pattern.
   `requireRole('super_admin','admin')` on every route.
2. **Secret shown PLAINTEXT exactly once** on create/rotate; the list returns only `has_secret`
   (never `secret_enc`). `whsec_<base64url>` format.
3. **event_types gated** to `DOMAIN_EVENT_TYPES` via `z.array(z.enum(EVENT_TYPES)).min(1)`.
4. **SSRF screen at write** (`actionExecutor.webhookUrlError`, shared with `automations.js`):
   https-only + blocks private/loopback/link-local IP literals incl. **bracketed IPv6** (`[::1]`).
5. **Test ping** (`POST /:id/test`) queues a `webhook.test` delivery with `event_id NULL`.

## Day 132 — `webhook_deliveries` + fan-out (SHIPPED + verified)

`anvatrix.webhook_deliveries` (BIGSERIAL id — append-heavy log): `event_id UUID` (soft ref to
`domain_events`, NO hard FK — events are drained while history is retained), `event_type`, `payload`
(signed-body snapshot, stable for replay), `status` (pending/delivering/delivered/retry/dead),
`retry_count`, `response_status`/`response_body`/`last_error`, `next_attempt_at`. Idempotency fence:
`UNIQUE (tenant_webhook_id, event_id)` (NULLs distinct → test pings never collide).

- **Fan-out marker** `domain_events.webhook_fanned_at` (additive nullable column + partial index +
  backfill) — the SAME pattern `matched_rule_ids` used. The webhook dispatcher claims
  `WHERE webhook_fanned_at IS NULL`; the automation dispatcher claims `WHERE status='pending'` —
  different predicates under `SKIP LOCKED`, so the two consumers never contend. Existing events
  backfilled fanned, so a NEW subscription never receives historical events.
- **Fan-out is exactly-once + atomic**: one txn inserts a delivery per ACTIVE subscription that
  subscribes to the type AND `w.created_at <= e.occurred_at`, then stamps `webhook_fanned_at`. Why an
  app-level marker (not DB triggers, not emit-time fan-out): it covers EVERY event incl. automation
  child events + time-trigger events (which use `insertEvent`, not `emit`), with no coupling to the
  automation dispatcher.

## Day 133 — HMAC `t=,v1=` signing (SHIPPED + verified)

`services/webhookSign.js`: header `Anvatrix-Signature: t=<unixSec>,v1=<hex>` where
`v1 = HMAC-SHA256(secret, "${t}.${rawBody}")` (Stripe scheme). Folding the timestamp INTO the MAC
lets the receiver reject replays outside a tolerance window. `verify()` (the test oracle + the
tenant-side recipe) is timing-safe and checks `|now - t| <= toleranceSec` both directions. Mirrors
the existing `services/leadWebhook.js` HMAC pattern (no new lib), adds the outbound-only `t=` guard.

## Day 134 — Dispatcher + exponential-backoff retry (SHIPPED + verified)

`jobs/webhookDispatcher.js` — interval-only sweeper (the bus LISTEN belongs to the automation
dispatcher; outbound delivery isn't latency-critical). Two phases per tick on `adminPool`:

- **FAN-OUT** then **DELIVER**: claim a due delivery (`FOR UPDATE SKIP LOCKED`), mark `'delivering'`
  + COMMIT to release the row lock, sign + POST OUTSIDE any txn (the `actionExecutor` external-phase
  rule), then finalize. A crashed in-flight `'delivering'` row is reclaimed after `leaseMs`.
- **Retry ladder** `config.webhooks.backoffMinutes = [1,5,30,120,360,1440]`: attempt N fails →
  `next_attempt_at = now + backoff[N-1]`; once attempts exceed the ladder → `'dead'`. Exactly
  **1m → 5m → 30m → 2h → 6h → 24h → dead** (6 retries after the first = 7 attempts).
- **SSRF re-screened at delivery** (`assertPublicHttpsUrl` — DNS-resolve + private-IP block +
  `redirect:'error'`). Permanent URL faults (non-https / private-literal) are TERMINAL (don't burn
  the 37h ladder); DNS-class faults stay retriable.

## Day 135 — Review (VERIFIED)

Tests (all green, live Neon DB, `zz*` rows, self-skip if un-migrated):
`webhookSign.test.js`, `apiVersion.test.js`, `tenantWebhooks.test.js`, `webhookDispatcher.test.js`,
`auditLog.test.js` — **48 new tests pass**, plus the 64-test regression sweep above. The dispatcher
e2e is hermetic (stubs `dns.promises.lookup` + `global.fetch` so the SSRF guard + signed POST run
with no network). 3-agent review (bugs / conventions / security) applied: SSRF terminal
classification, IPv6-bracket screen + `webhookUrlError` de-duplication into `actionExecutor`, audit
CSV export limiter + filter length-caps, migration non-empty-orphan guard.

**SSRF hardening (post-review security pass).** A `/security-review` found a HIGH full-read SSRF: the
old `isBlockedIp` matched IPv4-mapped IPv6 only in dotted form, but the URL parser/`dns.lookup`
normalise `[0:0:0:0:0:ffff:169.254.169.254]` → `::ffff:a9fe:a9fe` (hex), evading the screen → a tenant
admin could POST to the cloud metadata service and read the response back via `GET /v1/webhook-
deliveries/:id`. Fixed by rewriting the shared `isBlockedIp` on **`ipaddr.js`** (canonical IANA range
classification — private/loopback/linkLocal/CGNAT/multicast/broadcast/reserved/6to4/NAT64/teredo), with
explicit unwrap of IPv4-mapped (`::ffff:`) + the deprecated IPv4-compatible `::/96` (which ipaddr reports
as `unicast`), failing CLOSED on any unparseable literal. One shared guard ⇒ the subscription write
screen, the delivery re-screen, AND the `webhook_call` automation action are all covered. Regression
test asserts both bypass forms → 422; verified no false-block of legit public v4/v6 (incl. public
IPv4-mapped `::ffff:8.8.8.8`).

### Config (all `intEnv`/`bool`, safe defaults — `config.webhooks`)
`WEBHOOK_SWEEP_INTERVAL_MS=15000`, `WEBHOOK_DELIVER_TIMEOUT_MS=10000`, `WEBHOOK_LEASE_MS=60000`,
`WEBHOOK_MAX_PER_TENANT=25`, `WEBHOOK_MAX_EVENT_TYPES=50`, `WEBHOOK_SIGNATURE_TOLERANCE_SEC=300`,
`WEBHOOK_BACKOFF_MINUTES=1,5,30,120,360,1440`, `WEBHOOK_DISPATCHER_ENABLED=true`. `DB_ENCRYPTION_KEY`
is required to create/rotate a subscription (the route 503s `encryption_not_configured` without it).
