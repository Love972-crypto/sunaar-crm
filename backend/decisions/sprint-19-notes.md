# Sprint 19 — Call-sync reliability + monitoring (decisions & PENDING owner actions)

Days 91–95 (§7.7): WorkManager refinement decision → OEM autostart guides → sync-reliability
monitoring (Day 93 `SyncHealthPage`) → call-recording UI (Day 94) → **Day 95: reliability
dashboards + bug fixes + this review.**

> Day 95 was **re-scoped before any code** after the mandatory pre-execution `day-plan-review`
> (standing rule, Vipin 2026-06-04). The plan as written ("PostHog event tracking" + "per OEM"
> dashboards + a cross-tenant "per tenant" storage view) was **not buildable as labelled** —
> see the three struck blockers below. The shipped version is the lower-risk, DB-aggregate
> equivalent surfaced inside the existing tenant-admin page.

## Day-95 decisions (locked with Vipin)

1. **PostHog — STRUCK from T1/T2/T3.** There is no analytics SDK anywhere (`app/pubspec.yaml`
   has only `sentry_flutter`; `backend/package.json` has no posthog client; `cookie_prefs_service`
   keeps `analyticsAllowed` permanently false). Shipping behavioural telemetry to a third party
   with no DPDP consent gate would break the deliberate privacy posture. **All three metrics are
   answered from existing Neon tables** (`call_sync_heartbeats`, `call_logs`, `call_recordings`).
   PostHog is parked for a dedicated analytics sprint that designs its event taxonomy + DPDP
   consent flow first.
2. **"Per OEM" — DESCOPED to per-agent / per-branch (Path B).** A per-OEM split is impossible
   from stored data: `call_sync_scheduler.dart` hard-codes `platform: 'android'` and the device
   manufacturer (known on-device via `Build.MANUFACTURER`) is **never sent to the backend** — no
   `manufacturer` column exists on any table. Wiring it (migration + heartbeat payload + client)
   is a cross-cutting change too large for a review day, and historical rows would read "unknown"
   for ~a week. Deferred (see below).
3. **Storage "per tenant" — LOCKED to a tenant self-view.** There is no platform-admin Flutter
   surface and no `tenant_usage_stats` rollup table (the blueprint §12.4 rollup was never built).
   The shipped view is each tenant's own usage, computed on demand. No `tenant_usage_stats` was
   created.
4. **Home — tabs inside the existing `SyncHealthPage`** ("Call reliability" → Sync / Recordings /
   Storage), reusing its RBAC, loaders and empty-state discipline. **No new nav tile / route** →
   no second call-health destination, no extra router-guard surface.

## What shipped (Day 95)

### T0 — production migration hardening (HIGHEST priority)
- `backend/db/migrate-call-coaching-notes.sql` (Day-94, untracked) wrapped in `BEGIN; … COMMIT;`
  so a partial run rolls back cleanly and the file stays re-runnable. It was already registered
  in `migrate-all.js` `beforeRls`.
- **It is very likely NOT yet applied on production Neon** (untracked file) → the four Day-94
  routes (notes / flag / recording / list flag+note columns) currently **503 `not_migrated`** in
  prod and the customer-detail Calls tab shows the friendly "not set up yet" state. **See PENDING.**

### T4 — bug fixes (the named, confirmed Sprint-19 regressions)
All in `app/lib/pages/app/calls_tab.dart`:
- **BUG-2 (HIGH)** — stale presigned-URL race in `_onPlayTapped`: a rapid switch between two
  recordings could leave a permanent stuck spinner. Fixed by capturing `target = call.id` and
  guarding every post-`await` `setState` with `if (!mounted || _activeCallId != target) return;`.
- **BUG-1 (MED)** — `_loadMoreTile` scheduled `_loadMore()` on **every** rebuild (a flag PATCH, an
  audio position tick) → duplicate page fetch / duplicate rows. Fixed with a one-shot
  `_autoLoadScheduled` latch, reset inside `_loadMore`.
- **BUG-3 (MED)** — every URL-fetch failure rendered "Playback session expired." with a dead
  Reload loop. Now branches on the `DioException`: 503 `storage_not_configured` and `not_migrated`
  → distinct copy, **no Reload**; 404 → "no longer available", no Reload; genuine expiry/transient
  → the original copy + Reload.

### T1 — sync success rate (DB aggregate, reuses Day-93 `/sync-health`)
- A snapshot ratio `ok / (ok + stale)` shown in the Sync tab summary banner, **excluding `never`
  agents** (who've never opened the app — a re-onboarding task, not a sync failure), clearly
  labelled. No new endpoint — there is no per-attempt log, so a true success/attempt ratio is not
  derivable; the snapshot is the honest signal.

### T2 — recording match rate (`GET /v1/calls/recording-stats`)
- **Numerator** = calls with an `EXISTS` **active** recording — never `call_logs.recording_id`
  (which can point at a pending/failed/orphaned row and would over-count).
- **Denominator** = `call_type IN ('incoming','outgoing') AND duration_seconds >= 3` (the 3s
  disclosure floor) — excludes missed / zero-second calls that can never carry a recording and
  would deflate the rate below the realistic 35–45% Android ceiling.
- 30-day window, `NULLIF(denominator,0)` → a zero-denominator renders "No recordable calls yet",
  never `0%`/`NaN`. Per-branch breakdown + a separate upload-pipeline (active/pending/failed/
  deleted) health row so an upload-failure spike is visible without distorting the rate.
- `requireRole(super_admin, admin, branch_manager)`; branch_manager force-scoped to their branch.

### T3 — storage usage (`GET /v1/calls/storage-summary`)
- Tenant self-view on `req.db` (RLS-pinned, **never `adminPool`**):
  `COALESCE(SUM(size_bytes::bigint),0)` — the `::bigint` cast prevents an int4 overflow past ~2 GB
  (a hard 500 on exactly the heavy tenants the view exists for); `size_bytes` nullable rows are
  flagged via `unsized_count` (approximate total, never a silent under-report).
- `requireRole(super_admin, admin)` only. Informational — **no quota bar** (the plan has no
  storage cap, so a bar would imply a limit that doesn't exist). Distinct not-enabled /
  no-recordings / has-data states; never a blank screen or a misleading "0 MB".

### Architecture / testability
- Tab content extracted into pure widgets `RecordingStatsView` / `StorageSummaryView` so every
  state renders + is unit-tested without the `AppShell` chrome.
- New literal GET routes registered in the sync-monitoring block, **before** `GET '/'` and the
  `/:callId/...` routes (a single-segment literal can never be parsed as a `:callId`).
- Charts: a labelled, `Semantics`-wrapped proportional **bar list** (not a chart-only canvas) —
  `fl_chart` is available but reads better at 360px and never hides data from a screen reader.

## Tests — RUN this day (not a stale number)
- **Backend** `backend/test/callsRecordingUi.test.js` — extended with a **second tenant** to prove
  RLS isolation on both new endpoints (t2 sees exactly its own 1 eligible call / 1 recording, never
  t1's rows), RBAC 403s (recording-stats blocks plain users; storage blocks branch_manager+users),
  and response structure. **16/16 pass** (`NODE_ENV=test node --test test/callsRecordingUi.test.js`).
- **Flutter** `app/test/calls_tab_render_test.dart` (BUG-2 race, BUG-3 differentiated errors) +
  new `app/test/dashboard_views_test.dart` (match-rate %, zero-eligible → no `0%`/`NaN`, storage
  not-enabled / empty / formatted states). **16/16 pass.** Render tests use
  `devicePixelRatio=1.0`, `Scaffold`/`Material` wrappers and timed `pump()` (not `pumpAndSettle`).
- **Full suites (run this day):** backend `npm test` → **723/723 pass** (134 suites). Flutter
  `flutter test` → **362/363 pass**. The single failure is **pre-existing and unrelated to Sprint
  19**: a 0.25-pixel `RenderFlex` overflow in `BranchAttendanceTodayPage` at the 320×568
  breakpoint (`test/attendance_views_render_test.dart`) — no attendance or shared-widget code was
  touched this sprint. Flagged for a separate fix.

## PENDING — Vipin's hand (STRICT order; do BEFORE declaring Sprint 19 shipped)
1. **Apply the Day-94 coaching migration on prod (FIRST):**
   `cd backend && node db/run-sql.js migrate-call-coaching-notes.sql`
   (or `npm run migrate:all` — idempotent). Until this runs, the Day-94 Calls feature is **dark**
   in production (notes/flag/recording routes 503).
2. **Smoke-check:** open a customer's **Calls** tab against prod → confirm notes/flag/recording
   return 200 (not 503), and the new **Call reliability → Recordings / Storage** tabs load.
3. **Deploy order:** migrate → deploy backend → release web → release APK. (No new migration is
   required for the Day-95 dashboards themselves — they read existing tables.)
4. Commit the currently-untracked Day-94/95 files (migration, calls_tab, calls.js, sync_health_*,
   tests) together with this note.

## Deferred / carried-forward debt
- **Per-OEM dashboards** — need a `manufacturer` column on `call_sync_heartbeats` + the heartbeat
  payload wired (client already has `Build.MANUFACTURER`); a one-way owner-hand migration with a
  `callOemColumnReady()` 503 probe, NULL→'unknown' bucketing, and a ~1-week natural backfill.
- **PostHog analytics** — its own sprint: event taxonomy + DPDP consent (the dormant
  `analyticsAllowed` hook) + privacy-policy disclosure, before the first event is emitted.
- **`tenant_usage_stats` nightly rollup** (blueprint §12.4) — for a future cross-tenant
  platform/billing view; belongs in the cron day, not here. A new tenant-scoped table → must go in
  `migrate-all.js` `beforeRls` AND the `rls.sql` FOREACH loop or it leaks cross-tenant.
- `call_logs.size_bytes` column is `INTEGER` vs the blueprint's `BIGINT` — handled at query time
  with `::bigint`; a future `ALTER … BIGINT` would fix it at the column level.
- Pre-existing carried debt unchanged: true native background sync (deferred by design), Pixel/
  Nothing log-only recording coverage (35–45% realistic ceiling), the Day-93 `call_type` buckets.

## Honest EOD
Foreground resume-sync + OEM autostart guides + the admin **Call reliability** view (Sync success
rate, recording **match rate**, and tenant storage — all DB-derived) shipped and tested. **Per-OEM
breakdowns and PostHog are explicitly deferred.** Sprint 19 is code-complete pending the owner-hand
prod migration in PENDING #1 — until that runs, the Day-94 Calls feature stays dark in production.
