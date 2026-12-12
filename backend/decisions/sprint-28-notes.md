# Sprint 28 — Webhook UI + API versioning + Audit log (decisions & owner actions)

Days 136–140 (W28): WebhookDeliveriesPage → WebhookSubscriptionsPage → API versioning
(`Anvatrix-Api-Version`) → AuditLogPage (+ CSV) → review. The tenant-admin UI over the Sprint-27
outbound-webhook engine, plus a date-based API-version negotiation layer and a filterable audit log.

> No new migrations. Flutter: 2 new services + 3 new pages + router/main/settings wiring.
> Backend: `middleware/apiVersion.js` + `services/apiVersions.js` + `routes/auditLog.js`.

---

## Day 136 — WebhookDeliveriesPage + list/replay API (SHIPPED + verified)

Backend (`routes/tenantWebhooks.js` `deliveriesRouter` at **`/v1/webhook-deliveries`**):
`GET /` (keyset-paginated by `id` DESC, filter by `webhook_id` + `status`), `GET /:id` (detail with
the RECONSTRUCTED signed request body via the shared `webhookDispatcher.buildBody` + the stored
response), `POST /:id/replay` (reset → `pending`, `retry_count=0`, so the dispatcher re-delivers).
Admin-tier, `req.db`/RLS.

Flutter (`pages/app/webhook_deliveries_page.dart`): status-tab filter (all/pending/retry/delivering/
delivered/dead), colored status badges, "Load more" cursor pagination, a request/response viewer
dialog (`GET /:id`), and a Replay button. Reachable from the Subscriptions page via
`?webhook=<id>` (scopes the list to one endpoint).

## Day 137 — WebhookSubscriptionsPage + secret rotation (SHIPPED + verified)

Flutter (`pages/app/webhook_subscriptions_page.dart` + `services/webhook_api.dart`): create/list
subscriptions (name + https URL + event-type multi-select — editing the types IS subscribe/
unsubscribe), pause/resume (`is_active`), rotate secret (one-time reveal dialog gated on an "I've
saved this" checkbox, `barrierDismissible:false`), delete, send a test ping, and a "Deliveries"
jump. Mirrors `lead_webhooks_page.dart` (AppShell/AppButton/AppSnack/theme tokens). Backend CRUD from
Day 131.

## Day 138 — API versioning `Anvatrix-Api-Version` (SHIPPED + verified)

`middleware/apiVersion.js` + `services/apiVersions.js` — the Stripe/GitHub date-based scheme:

- Request header `Anvatrix-Api-Version: YYYY-MM-DD`. Absent → LATEST (existing clients unaffected);
  published → that version; UNpublished → **400 `unsupported_api_version`** (fail fast, never a
  silently-wrong shape). Resolved version echoed back as a response header. Mounted on `/v1` AFTER
  the public lead routers (which end their own requests, so they're never version-gated).
- The server's INTERNAL representation is ALWAYS the latest; `applyVersion(req, resource, payload)`
  peels back each breaking change with a registered `down` transformer (newest-first) until the
  payload matches the requested version. Adding a new dated entry + one transformer = zero handler
  churn.
- **Live demonstration**: `webhook_subscription` ships a transformer — `2026-06-01` clients get a
  single `event_type` string (collapsed from `event_types[]`, which landed `2026-07-01`). The
  subscription routes pass every response through `applyVersion`; a `2026-06-01` header is tested
  end-to-end.

## Day 139 — AuditLogPage + audit API + CSV export (SHIPPED + verified)

The audit log is a read-only admin view of who/what/when/which-entity, carrying `actor_user_id` +
`event_type` + `entity_type/id` + `occurred_at` + `source`.

> **Superseded 6-Sep-2026 (`D-344`).** This section said *"there is no separate audit table"* and
> read the screen straight off `domain_events`. There is one now: **`anvatrix.tenant_audit_log`**,
> a partitioned projection filled by the `AFTER INSERT` trigger `trg_domain_events_audit_capture`.
> The reason is that `domain_events` is a **work queue** the schema designates as purgeable
> (`migrate-automation-runs.sql:21`), so whoever implements that purge would have deleted the audit
> trail. `routes/auditLog.js` reads the projection at all three query sites (`D-350`), and the
> payload is redacted of PII-shaped keys on the way in (`D-352`).

Backend (`routes/auditLog.js` at **`/v1/audit-log`**): keyset pagination over `(occurred_at, id)`
(opaque base64 cursor — `domain_events.id` is a non-monotonic UUID), filters by `user` (actor uuid),
`action` (event_type), `entity_type`, `entity_id`, `from`/`to`; `LEFT JOIN users` for the actor
name (RLS keeps the join in-tenant). `GET /export.csv` builds the full filtered file server-side
(BOM + §7.10 formula-injection guard, mirror of `imports.js`) under a TIGHTER `exportLimiter`
(10/min vs the list's 120/min). Filter strings are length-capped (defense-in-depth).

Flutter (`pages/app/audit_log_page.dart` + `services/audit_log_api.dart`): entity-type tabs + a
filter sheet (action dropdown, user dropdown derived from actors seen, date-range picker), keyset
"Load more", and CSV export via `file_saver` (downloads the server-built bytes with the current
filters applied).

## Day 140 — Review (VERIFIED)

- Backend: **48 new tests** (`webhookSign` / `apiVersion` / `tenantWebhooks` / `webhookDispatcher` /
  `auditLog`) + the 64-test regression sweep — all green. Retry-timing assertions made deterministic
  (assert `next_attempt_at − last_attempt_at`, the exact `make_interval`, not `… − now()` which
  drifts on a slow DB).
- Flutter: `flutter analyze` clean on all new/wired files; a 5-case render smoke test
  (`test/webhook_audit_pages_render_test.dart`) covers list/empty/card states with no render
  exception.
- 3-agent review (bugs / conventions / security) applied — see Sprint-27 notes for the consolidated
  fix list (SSRF terminal classification, IPv6-bracket screen + `webhookUrlError` de-dup, audit CSV
  limiter + caps, migration guard, dead-branch cleanup).
