# Sprint 26 — Workflow Automation: Visual builder + safety (decisions & owner actions)

Days 126–130: WorkflowBuilderPage (Flutter) → pre-built templates → per-tenant rate limit (§7.12.2)
→ automation_runs + ops dashboard → review. Each new-feature day gated by the mandatory
`day-plan-review` (standing rule, Vipin). Builds on the Sprint-25 engine (Days 121-125).

> NOTE on the UI doc: AGENTS.md still names `UI Designe MD.md` / `UI Designe Code.MD`, but those
> files no longer exist — the governed UI sheet is now **`FinalUIrule.md`** (its own header declares
> it the route-inventory source of truth). UI changes update `FinalUIrule.md`.

---

## Day 126 — WorkflowBuilderPage (Flutter, SHIPPED + verified)

The admin-tier visual rule editor over the live `/v1/automations` API. Locked after the Day-126
`day-plan-review` (21 agents). Corrections applied:

1. **STRUCTURED LINEAR builder, NOT a "ReactFlow canvas"** (validated by both review lenses): Trigger
   → Conditions → Actions sections (`FormSection` + shared widgets) — overflow-safe, mobile-friendly,
   no node-graph pub package. The apptask's "ReactFlow-style canvas (custom widget)" wording was
   deliberately rejected; rationale recorded here + in FinalUIrule §6.4.
2. **API envelopes pinned** (`services/automation_api.dart`): GET → `data` (List), POST/PATCH →
   `automation`, DELETE → 204 (no body read). A non-`{data:[…]}` shape throws → ERROR state, never a
   silent empty list.
3. **PATCH is changed-fields-only** — the form diffs name/enabled/priority/trigger/actions and sends
   ONLY what changed; the enable toggle sends ONLY `{enabled}`; **never emits `dedupe_key`** (a
   3-state field the UI doesn't own). When trigger/conditions change it sends the FULL trigger
   (conditions verbatim).
4. **JSONLogic round-trip fail-closed**: the editor structures a single flat `and`/`or` of
   `{op:[{var},value]}` leaves; ANY other shape (nested, `!`, unknown op) → `rawFallback`, shown
   read-only and emitted VERBATIM on save (a lossy re-assemble would turn a narrow rule into
   fire-on-every-event). Numeric ops send numbers; `in` sends an array.
5. **Forward-compat**: an unknown (future) action `type` round-trips verbatim and renders read-only —
   one future row can never crash the list/form (tested).
6. **Per-type action validation** mirrors the backend discriminated union (assign_lead/create_task/
   tag_add/move_stage/escalate/send_template/webhook_call), incl. client-side https/idle/required-field
   checks so the user sees inline errors, not just a 422. Actions are a reorderable list (order = the
   execution order the engine runs).
7. **Route family** `/app/settings/automations` + `/new` + `/:id/edit`, admin guard in router.dart
   (non-admin → `/app/settings`), Provider in `main.dart`, a Settings tile, `activeNav:'settings'`.
   Edit deep-link with a lost `extra` HYDRATES from the list (no GET /:id exists) — never a blank form.

### Layout lessons (from render-test failures, fixed)
- `SwitchListTile` inside `FormSection`'s decorated container throws the "ListTile may be invisible"
  debug assertion (aborts the build) → replaced with a plain label+`Switch` Row (`_switchRow`).
- A bottom Save button in a `ListView` is lazily built (off-screen → not found) → render tests use a
  tall viewport so the whole form renders; the overflow test keeps a NARROW width (360) but tall height.
- `_groupToggle` Row → `Wrap`; condition rows STACK (field+delete / op+value) so nothing overflows at 360px.

### Files
- NEW `app/lib/services/automation_api.dart`, `app/lib/pages/app/workflow_builder_page.dart`
  (WorkflowBuilderPage list + AutomationFormPage builder), `app/test/automation_builder_render_test.dart`
- EDIT `app/lib/core/router.dart` (guard + 3 GoRoutes + imports), `app/lib/main.dart` (Provider),
  `app/lib/pages/app/settings_page.dart` (Automations tile), `FinalUIrule.md` (§6.3 route inventory
  69→72, §6.4 page contract, Part-6 count)

### Verification
- `flutter analyze` on the changed files: NO errors (5 info-level: 1 guarded use_build_context, deprecated
  onReorder — both functional).
- `flutter test test/automation_builder_render_test.dart` → **6/6**: list empty state, list rule card +
  FAB, builder sections render, conditional idle field (edit prefill), no overflow at 360px with
  conditions + 2 actions, unknown-action forward-compat.

---

## Day 127 — Pre-built automation templates (Flutter, SHIPPED + verified)

Three named starter templates that ONE-CLICK pre-fill the Day-126 builder in CREATE mode, so the admin
reviews/completes the tenant-specific bits and saves a real /v1/automations rule. Locked after the
Day-127 `day-plan-review` (21 agents). **Architecture validated, NO backend change**: hard-coded Dart
seeds (no catalog endpoint, no migration, no RLS) reusing the existing `POST /v1/automations` (whose
discriminated-union schema already validates these payloads). The review surfaced 4 HIGH-severity traps;
all are addressed below.

1. **Create-not-edit prefill seam (the central trap).** `AutomationFormPage._prefill` unconditionally
   sets `_editing = r` → PATCH on save; reusing it for a template would PATCH a non-existent (or worse,
   a REAL unrelated) rule. FIX: a DISTINCT `AutomationTemplate` type + a separate `_seedFill(t)` that
   prefills fields but NEVER touches `_editing` (so `_save()` stays on the POST branch), guarded by
   `assert(_editing == null)`. The `/new` router builder now reads `state.extra is AutomationTemplate`
   (it previously hard-coded `const AutomationFormPage()` and silently DROPPED any seed). initState order:
   initial(edit) → seed(template) → automationId(hydrate). Proven by a render test asserting the form
   shows 'New automation' + 'Create automation' and NOT 'Save changes'.
2. **Seeded rules default `enabled = false`.** A template is a starter DRAFT. This single default
   neutralizes three review findings at once: (a) a mis-saved send_template rule can't silently fail live;
   (b) no daily birthday no-op spam; (c) no pressure on the per-tenant enabled-rule ceiling (the count
   filters WHERE enabled — disabled rules don't count, and the existing TOCTOU on that COUNT is sidestepped).
3. **`send_template` seeds an EMPTY `template_name`** (NEVER a placeholder). Empty FORCES the existing
   `_validateAction` gate to block save until the admin picks an approved template; a placeholder would
   pass validation and silently fail at run time (template_not_approved → status 'blocked', no retry).
   Plus a runtime-block warning banner in the Actions section covering all 4 silent-skip reasons
   (consent/promo, do_not_contact, quiet hours, unapproved template) linking to WhatsApp Templates.
4. **Auto-greet carries NO source condition.** VERIFIED in review: the inbound-WhatsApp auto-create path
   (dedup.upsertCustomerByPhone) emits NO customer.created, and the stored source is 'whatsapp_inbound'
   (not 'whatsapp') and isn't enriched — so a `{source=='whatsapp'}` condition matches nothing. The
   template ships conditions=null and the picker card states "CRM-created leads only; inbound-WhatsApp
   not covered yet."
5. **idle_minutes pinned to 475200** (11 × 30-day months × 1440), NOT the apptask's 481800 (an arithmetic
   error — 481800/1440 = 334.6 days). Reframed from the misleading "possession follow-up" milestone to
   "11-month inactivity follow-up" (customer.idle measures inactivity from last contact, re-fires after a
   new idle cycle); uses create_task (no WhatsApp-approval dependency) as the safe default action.
6. **Approved-template picker DEFERRED** (review medium): wiring `WhatsAppTemplateApi` into the form would
   break the 3 existing AutomationFormPage tests with ProviderNotFound and widen scope. Shipped the
   simpler blank-name + validator-gate + warning-banner path (the review's explicitly-allowed option).

### Entry points + picker
"Start from a template" appears as an AppShell header action (`Icons.dashboard_customize_outlined`) AND
the EmptyState secondary action → a compact `showModalBottomSheet` of 3 cards (title + honest description)
→ tap pushes `/new` with the template as `extra` → returns true on save → list refetches.

### Files
- EDIT `app/lib/services/automation_api.dart` (+`AutomationTemplate` + `automationTemplates()` catalog,
  pure Dart, no material import), `app/lib/pages/app/workflow_builder_page.dart` (`seed` param +
  `_seedFill` + `_sendTemplateNotice` + `_openTemplatePicker`/`_useTemplate` + header/empty entry points),
  `app/lib/core/router.dart` (/new reads the seed), `FinalUIrule.md` (§6.4 template-picker contract),
  `app/test/automation_builder_render_test.dart` (+3 tests).

### Verification
- `flutter analyze` (3 changed lib files): NO errors (2 info: 1 mounted-guarded context use matching the
  existing _create/_edit pattern; the pre-existing onReorder deprecation).
- `flutter test test/automation_builder_render_test.dart` → **9/9** (6 D126 + 3 D127): template seed →
  CREATE mode (New automation + Create automation, NOT Save changes) + prefilled name + send_template
  notice; 11-month template seeds idle_minutes 475200 in create mode; the list surfaces "Start from a
  template". The create-not-edit invariant (the central trap) is the highest-value assertion and is green.

---

## Day 128 — Per-tenant automation execution rate limit (§7.12.2, SHIPPED + verified)

Replaces the no-op `services/automationRate.js` `checkRate` stub with a real per-tenant EXECUTION
throttle ("100 executions/min/tenant, configurable") and teaches the dispatcher to DEFER a rate-limited
event. Backend-only, NO UI, NO migration. Locked after the Day-128 `day-plan-review` (19 agents).

**Review reframing accepted:** the current `if (!gate.allowed)` branch was DEAD CODE (the stub always
returned allowed:true), so there was NO live data-loss bug — only a latent path Day 128 must wire to
defer correctly. The work is to make that branch defer in lockstep with the real counter.

1. **UNIT = per EVENT (charge 1 per event whose actions run).** Chosen over per-matched-rule because:
   (a) zero call-site/signature churn (the seam already calls `checkRate(tenantId)` once per event, only
   when matched.length > 0 — a no-match event costs 0); (b) it ELEGANTLY DEFUSES the review's "an event
   matching > limit rules stalls forever" trap — charging 1 can never self-exceed a fresh window, so a
   legitimate multi-rule event is never permanently stuck (maxEnabledPerTenant=200 makes >100-rule events
   real); (c) a transient retry re-charges only 1, not matched.length. Maps 1:1 to Day-129 automation_runs.
2. **DEFER semantics (the subtlest, highest-risk point), done IN-TXN on the locked row:** `consume()` now
   returns `{deferred:true, retryAfterMs}` on deny; `processOne` then leaves the event `status='pending'`
   and stamps a **FUTURE `last_attempt_at`** (`now() + retryAfterMs`) so the EXISTING claim backoff
   predicate (`last_attempt_at < now() - attempts*1min`) excludes it until its window opens — and does
   NOT bump `attempts` (a deferral is not a failure → it can never sideline a legitimate event to 'error'
   after maxAttempts). Committed on the still-locked row (no rollback / no separate txn) so no concurrent
   tick/instance can interleave-execute it. NO new column needed — reusing `last_attempt_at` avoids a
   live-DB migration + the 42703 crash surface the review flagged for an unregistered column.
3. **Fairness / no hot-loop:** `tick()` keeps a per-sweep `throttled` Set; on a defer the tenant is added,
   and the claim SELECT excludes it (`tenant_id <> ALL($n::uuid[])`) for the rest of the sweep — so one
   throttled tenant's backlog can't monopolize the cross-tenant batch, and its other events aren't churned.
4. **Counter = in-memory SLIDING window (2-bucket weighted: current + previous-minute, prev weighted by
   the unelapsed window fraction).** O(1) state/tenant, no Redis, no DB. Matches the file's "sliding-window"
   header and avoids the fixed-window 2× boundary burst (the exact runaway-cascade this guard exists for).
   Opportunistic prune (>5000 tenants) so the Map can't grow unbounded for the dispatcher's life.
   **SINGLE-INSTANCE ASSUMPTION stated in the header**: the dispatcher is one in-process sweeper; with K
   instances the effective cap is K×100 — acceptable V1 (same call middleware/tenantRateLimit.js made).
5. **isTest bypass, conditional on no explicit limit:** `checkRate(tid)` (no opts) returns allowed:true
   under `config.isTest` so the full `node --test` suite (which drives the real dispatcher) never
   self-throttles; an explicit `{limit, now}` skips the bypass so unit tests exercise the REAL counting
   path. `_resetForTest()` clears state between cases.
6. Config knob `automation.maxExecutionsPerMinPerTenant` (env `AUTOMATION_MAX_EXEC_PER_MIN`, default 100).
   Accepted V1 properties documented in the header: retry re-charges 1 (counter inflation only — the
   action-log fence still prevents double side-effects); counts reset on restart; per-process.

### Files
- REWRITE `backend/src/services/automationRate.js` (sliding-window counter + isTest seam + `_resetForTest`).
- EDIT `backend/src/jobs/automationDispatcher.js` (`consume` returns a defer signal; `processOne` defers
  in-txn without burning an attempt + per-sweep throttled-tenant exclusion; `tick` owns the throttled Set).
- EDIT `backend/src/config.js` (`maxExecutionsPerMinPerTenant`).
- NEW `backend/test/automationRate.test.js`.

### Verification
- `node --test test/automationRate.test.js` → **7/7**: unit (allows→denies with retryAfterMs; tenant
  isolation; window slides; isTest bypass) + DB defer path (denied event stays pending, attempts=0, future
  last_attempt_at, no action ran; recovers + runs exactly once when the window passes; a throttled tenant's
  2nd event is skipped that sweep). The stub-the-gate strategy (not 101 real events) was mandated by the
  review because the isTest bypass makes a live-counter integration test vacuous.
- No regression: actionExecutor **11/11**, automations **11/11** (both isolated). automationEventBus's lone
  miss is the 2-simultaneous-connection concurrency test hitting a transient Neon connect-timeout — it
  passes in isolation; not a logic regression (a connect timeout, not an assertion failure). actionExecutor
  requires ../src/server, so its green run also confirms server.js boots with the parallel Day 131-139 work.

---

## Day 129 — automation_runs + ops dashboard (backend + Flutter, SHIPPED + verified)

The last Sprint-26 feature day: a per-EVENT execution rollup table + an admin ops dashboard that finally
makes blocked/failed automation outcomes visible. Locked after the Day-129 `day-plan-review` (21 agents),
which split hard on the write-site — resolved on the technical merits below.

**Write-site (the central split): IN-TXN on the claim client, NOT post-commit.** By the time `processOne`
reaches its terminal UPDATE, `consume()` has already awaited `executeMatched`, so EVERY phase-1
(withTenant pool) + phase-2 (adminPool autocommit) `automation_action_log` row is committed. Under READ
COMMITTED (PG/Neon default) a FRESH `count(*) FILTER` statement on the claim client sees them all. The
dissenting "a same-client SELECT reads zero" is a REPEATABLE-READ misconception — debunked against the
code. So the run row is written in the same txn as the status flip: atomic, exactly-once, no post-commit
crash gap. (`writeRunRow` is wrapped in a SAVEPOINT via `recordRunInTxn` so a run-row failure can never
poison the terminal txn and dead-letter a real event.)

**Three write sites (enumerated — fragments kept forgetting two):** (1) normal matched path → in-txn,
`outcome='processed'`, ONLY when `matchedIds.length>0`; (2) `generation_cap` branch → in-txn,
`outcome='generation_cap'`; (3) **`error` inside `bumpAttempt`** → its claim txn already rolled back, so
the sideline-to-`error` (now `UPDATE … RETURNING status`) writes the run row on adminPool — the ONLY
place an error outcome can surface, else the dashboard shows zero failures forever. A rate-DEFER and a
NO-MATCH write NOTHING.

**Other locked decisions:**
- **Omit no-match rows** — recording them would grow the table at the FULL domain_events volume and bury
  the ops signal. So growth is proportional to MATCHED-event volume only.
- **`event_id` = plain UUID, NO FK** (matches automation_action_log + webhook_deliveries): domain_events
  get purged, and a CASCADE FK would destroy run history. `UNIQUE(event_id)` is the exactly-once fence;
  the dispatcher INSERTs `ON CONFLICT (event_id) DO NOTHING` (proven exactly-once across a sequential retry).
- **`outcome CHECK ('processed','generation_cap','error')`**; blocked/failed are COUNT columns. A silently
  blocked send → `outcome='processed'` + `actions_blocked>0` + `last_error` — this is THE blocked-sends
  visibility the Day-127 review demanded.
- **`occurred_at` = domain time** (added to processOne's claim SELECT, which omitted it); `latency_ms`
  computed `now() − occurred_at`. Keyset list + the (tenant_id, occurred_at DESC) index mirror auditLog.
- **Retention: accepted UNBOUNDED for V1** (documented in the migration header), citing webhook_deliveries
  (no sweeper) + the no-match omission + the time index as the mitigations. Sprint 28+ sweeper if warranted.
- An **ORPHAN automation_runs** (bigint event_id, per-rule, from the abandoned pre-Day-132 iteration —
  empty, no FK dependents, referenced by no committed code) blocked the migration. The migration drops it
  GUARDED on the bigint shape (idempotent — a re-run finds the new UUID table and no-ops), then creates the
  canonical per-event table.
- Read API mounted in the EXISTING automations route (before `/:id`): `GET /runs` (keyset, filter outcome
  / has_failures / date), `GET /runs/summary` (KPI counts over a window), `GET /runs/:eventId/actions`
  (per-action drill incl. last_error). The `automation_id` filter was DROPPED (lives on domain_events).

### Files
- NEW `backend/db/migrate-automation-runs.sql` (+ orphan-drop guard), `backend/test/automationRuns.test.js`,
  `app/lib/services/automation_runs_api.dart`, `app/lib/pages/app/automation_runs_page.dart`,
  `app/test/automation_runs_render_test.dart`.
- EDIT `backend/db/migrate-all.js` (beforeRls), `backend/db/rls.sql` (FOREACH +automation_runs),
  `backend/src/jobs/automationDispatcher.js` (occurred_at SELECT + 3 write sites + helpers),
  `backend/src/routes/automations.js` (3 read endpoints before /:id), `app/lib/core/router.dart` (route),
  `app/lib/main.dart` (provider), `app/lib/pages/app/workflow_builder_page.dart` (Activity action),
  `FinalUIrule.md` (route 76 + §6.4 contract).

### Verification
- Migration applied + `npm run migrate:rls` (automation_runs now RLS-policied; orphan dropped).
- `node --test test/automationRuns.test.js` → **8/8**: processed run + counts, no-match omission,
  **blocked-send visibility** (outcome=processed, actions_blocked=1, last_error), generation_cap, defer
  writes nothing, exactly-once across a retry, read API (list/summary/drill + cross-tenant RLS isolation),
  auth 401. No regression: actionExecutor **11/11** (drives the dispatcher + gen-cap; SAVEPOINT isolation holds).
- `flutter analyze` (5 changed files): clean (only the 2 pre-existing workflow_builder info lints).
- `flutter test automation_runs_render_test.dart` → **4/4** (KPIs + run list no-overflow @380px, blocked-send
  visible, empty, error+retry); `automation_builder_render_test.dart` still **9/9** (Activity action added).

---

## Day 130 — Sprint 26 REVIEW / sign-off (verification-only; no feature code)

Closes Sprint 26 (D126-130). Gated by the Day-130 `day-plan-review` (19 agents), which pressure-tested
the VERIFICATION plan and surfaced real sign-off gaps — all closed below with verification scaffolding +
docs (zero feature/schema/route change). **VERDICT: Sprint 26 is SHIP-OK.**

### Full regression
- **Flutter: 486/486** (`flutter test`, exit 0) — entire app, zero regressions (incl. the D126/127/129
  automation UI). `flutter analyze` on all changed files clean (only 2 pre-existing workflow_builder info lints).
- **Backend (per-file, authoritative):** every engine + Sprint-26 file GREEN in isolation —
  automationEventBus **16**, automationRate **7**, automationRuns **9**, automations **11**, actionExecutor
  **11**, timeTriggerSweeper **9**. (The review corrected a stale baseline: automationEventBus has 16 tests,
  not 9 — counts re-derived via `grep -c 'it('`.)
- **Flake discrimination (the D124 lesson):** the full parallel `npm test` (node --test --test-concurrency=4,
  88 files) intermittently reds a FEW UNRELATED files whose failure is a CONNECTION error (e.g. a
  whatsapp-window test at ~5017ms ≈ the 5000ms `connTimeoutMs`, a leave fine-ladder before-hook) — NOT an
  AssertionError, and they pass in isolation. RULE for sign-off: a failure that is connection-only
  (`Connection terminated` / `timeout exceeded` / ECONNRESET) + green-in-isolation = transient Neon
  congestion, NOT a regression; an AssertionError is a real regression. Re-running at
  `--test-concurrency=2` (peak ~30 vs ~60 Neon conns) removes the confound. No automation file showed an
  assertion regression in any run.
- **Observed (this sign-off):** after a session of heavy DB use, even the concurrency=2 full run hit a
  textbook connection-EXHAUSTION CASCADE — whole describe blocks failed by FILE across UNRELATED
  subsystems (attendance corrections Day56/57, departments T1/T2/T3, the automation read-API/defer blocks)
  at ~5000ms (connect-timeout) / ~0ms (subtests of a `before`-hook seed that couldn't acquire a connection)
  / up to 63s (deep cascade). **Zero AssertionErrors.** Each file is GREEN in isolation. This is the exact
  transient signature above — an environmental Neon-capacity artifact, not a Sprint-26 regression. The
  ISOLATED per-file runs (listed above) are therefore the authoritative regression evidence; a clean full
  parallel pass simply needs an un-congested DB window (or concurrency=1).

### Migration / RLS sign-off (the cross-tenant-leak surface)
- `check-migrations.js` EXTENDED (Day-130) to probe `automation_runs` — `node db/check-migrations.js`:
  table **OK**, `ux_automation_runs_event` **OK**, `ix_automation_runs_tenant_time` **OK**,
  **RLS row-level-security ON OK**. This is the direct `pg_class.relrowsecurity` probe the review wanted
  AND closes the sanity-tool blind spot (it previously stopped at Day 124, so a missing/RLS-unpolicied
  `automation_runs` on a FRESH provision would pass green — a silent cross-tenant-leak risk). Follow-up
  (Sprint 28, the user's tables): extend the same probe to `tenant_webhooks` + `webhook_deliveries`.
- Fresh-DB ordering inspected: `migrate-automation-runs.sql` sits in `migrate-all.js` beforeRls (after the
  parallel Sprint-27 webhook migrations) and BEFORE the RLS FOREACH step; `automation_runs` is the last
  FOREACH entry; the bigint-orphan-drop guard is idempotent (no bigint orphan on a fresh DB → no-op).
- Route inventory consistent: 76 `GoRoute(` = 76 FinalUIrule rows = the "76 routes" count.

### Known-limitations classification — all SHIP-OK, none a blocker
1. **automation_runs unbounded retention** (no sweeper) — SHIP-OK: no-match omission keeps growth at
   matched-event rate; `(tenant_id, occurred_at DESC)` index keeps reads O(log n); same call as
   webhook_deliveries. Sprint-28 sweeper if volume warrants.
2. **In-memory per-PROCESS rate counter** (K×100 with K instances; resets on restart) — SHIP-OK **only
   under a single-instance dispatcher**. This is an ASSUMPTION, not enforced: `automationDispatcher.start()`
   (server.js:356) is gated solely by `config.automation.dispatcherEnabled` (a global flag), with no
   per-instance election. **DEPLOY-GATE (must hold):** `AUTOMATION_DISPATCHER_ENABLED` true on EXACTLY ONE
   instance; if ever enabled on >1, the rate cap silently becomes K×100 and MUST move to a DB
   minute-bucket UPSERT first. (The Sprint-27 webhookDispatcher is a 2nd in-process sweeper but does NOT
   call checkRate, so it doesn't change this.)
3. **Blocked sends visible only in the dashboard** (no push-alert) — SHIP-OK; the activity dashboard +
   the run→action drill (with last_error) is the surfacing the Day-127 review demanded.
4. **Approved-template picker deferred** (D127 ships blank template_name + validator-gate + warning banner)
   — SHIP-OK; Sprint-28 enhancement.
5. **Enabled-rule-count TOCTOU** — SHIP-OK (a SOFT cap; overshoot bounded, no data loss). HONEST rationale
   (correcting the earlier "seeds default disabled" note, which is false for operator-created rules that
   default enabled=true): concurrent enables can exceed `maxEnabledPerTenant` by the number of racing
   requests. Proper fix = a tenant advisory lock `pg_advisory_xact_lock(hashtext(tenant_id))` around the
   count+insert — Sprint-28 hardening.
6. **Per-EVENT (not per-rule) rate unit** — SHIP-OK + deliberate (see Day-128 notes).

### Documented invariants + semantics (converted from silent assumptions)
- **READ COMMITTED invariant:** `writeRunRow`'s action-count aggregation re-reads `automation_action_log`
  on the claim client AFTER phase-2 committed on a sibling connection — correct ONLY under READ COMMITTED
  (PG/Neon default; db.js issues plain BEGIN). Do NOT raise `default_transaction_isolation` to
  REPEATABLE READ/SERIALIZABLE for the platform role without making `writeRunRow` re-snapshot (run the
  aggregation on a fresh `adminPool.query()` instead of the claim client), or run rows would under-count.
- **`error` run-row semantic (now TESTED):** an `outcome='error'` row can legitimately carry
  `actions_done>0` — phase-1 DB actions commit at-least-once and are NOT atomic with the terminal flip, so
  a partial side-effect persists when a later action throws to maxAttempts. The dashboard's "error" means
  "did not complete", NOT "nothing happened". Backed by a new automationRuns.test.js assertion.
- **Drill read-consistency seam:** the run→action drill reads `automation_action_log` LIVE; for an event
  still mid-retry, drill rows may transiently disagree with the summarized counts in its run row. Accepted
  V1 (terminal events are stable; only in-flight retries differ).

### Deferred §7.11 vocabulary (KNOWN-DEFERRED, not silently dropped)
Not in the shipped engine, recorded so a future sprint doesn't assume they exist: trigger types
`customer.message_received`, `customer.sla_breach` (not in eventBus DOMAIN_EVENT_TYPES); actions
`update_field`, standalone `notify` (not in the routes/automations.js discriminated union). All SHIP-OK to
defer — the shipped 10 triggers × 7 actions cover the Week-26 templates + the apptask's named flows.

### Coexistence with the parallel Day 131-139 work (shared files)
Sprint 26 edited files the user is also editing (server.js boot, db/migrate-all.js, db/rls.sql FOREACH,
src/routes/automations.js, app/lib/main.dart, app/lib/core/router.dart, FinalUIrule.md). Verified no
breakage either way: automations.js `/runs*` declared BEFORE `/:id` (and they're GET vs PATCH/DELETE
anyway); FinalUIrule rows appended (70-72 + 76) without renumbering theirs (73-75); migrate-all + rls.sql
appended after their webhook entries; server.js boots (actionExecutor.test.js requires ../src/server and
is 11/11). The shared automations router + both in-process dispatchers coexist.

### Sign-off test additions (D130, verification scaffolding only)
- automationRuns.test.js: +`error`-aggregation test (outcome=error with actions_done=1) and the
  authenticated **non-admin 403** assertions on all three `/runs*` endpoints (the prior test only checked
  401-unauthenticated — a real RBAC coverage gap on a cross-tenant-history endpoint). → **9/9**.
- check-migrations.js: +the Day-129 `automation_runs` table/index/RLS probe.

---

## Post-review hardening (`/code-review` of D121–130 — all findings closed)

Two `/code-review` passes over the whole engine (independent reviewer agents + manual verification of every
material finding). No critical or cross-tenant-leak defects. 12 real issues found + fixed:

**Round 1 (Sprint-26 surface):** (1) `in`-condition values with commas round-tripped lossily → fall back to
read-only verbatim (never silently broaden a rule); (2) `runs/actions()` failed open → throws like list/
summary; (3) `latency_ms` INTEGER overflow on >24.8-day-old events → `LEAST(2147483647,…)` clamp; (4)
rate-limiter `prune()` leaked Map slots for burst-then-silent tenants → evict any bucket >1 window old; (5)
drill query unbounded → `LIMIT 500`; (6) KPI+list fetched sequentially → Dart-3 record `.wait` (concurrent).

**Round 2 (D121–124 core):**
- **(7) Webhook socket leak** — `actWebhookCall` never drained the response body (undici kept the socket) →
  now drained.
- **(8) eventBus listener leak** — a runtime `error` reconnected but never `client.end()`'d the dead socket
  (leaked until Neon idle-close) → now `client.end()` in the handler.
- **(9) JSONLogic `var` prototype walk** — `getVar` used plain `cur[p]` (could read `__proto__`/`constructor`;
  read-only, not cross-tenant, but confusing) → own-property guard.
- **(10) Webhook DNS-REBINDING SSRF** — `assertPublicHttpsUrl` validated the resolved IP but `fetch`
  re-resolved at connect time (a TTL=0 rebind could swap in a private IP). Rewrote `actWebhookCall` to
  `node:https` with a **pinned `safeLookup`** (resolve+validate ONCE, connect to that exact IP; TLS still
  uses the hostname for SNI/cert). `node:https` also doesn't auto-follow redirects, so no redirect-to-internal.
- **(11) External-action DOUBLE-SEND on crash** — the fence was check-`done`→send→write-`done`; a crash
  between the send and the write re-sent (double WhatsApp = money + spam). Added a **claim-before-send**:
  `claimExternal` marks the slot `'sending'` BEFORE the send (new status via
  `migrate-automation-action-log-sending.sql`, registered in migrate-all.js afterRls). A slot stuck
  `'sending'` (crash signature) is NOT re-sent — marked `blocked`/`send_interrupted_uncertain`. This makes
  external delivery **AT-MOST-ONCE** (a crash → possibly-missed send, NEVER a double — the right trade-off
  for paid WhatsApp). Transient send errors record `'failed'` (re-claimable) so they still retry normally.
- **(12) Enabled-rule ceiling TOCTOU** — POST + PATCH read the count then wrote without a lock → concurrent
  enables could overshoot `maxEnabledPerTenant`. Added a per-tenant `pg_advisory_xact_lock` around the
  count+write (same key for both), serializing enables.

### Verification
- `actionExecutor` **11/11**, `automations` **11/11**, `automationEventBus` **10/10**, `automationRate`
  **7/7**, `automationRuns` **10/10** (incl. a NEW test proving a stuck-`'sending'` slot is NOT re-sent),
  Flutter automation render tests **13/13**, `flutter analyze` clean. Batched full-suite reds were Neon
  connection-congestion (a drain's connect times out → assertion sees 0 rows); every test passes in isolation.
- DELIVERY-SEMANTIC NOTE: external actions are now AT-MOST-ONCE (was at-least-once). For send_template this
  is strictly better (no double-charge/spam). For webhook_call, a consumer that needs at-least-once should be
  idempotent on its side (it always should). A crash in the narrow send window now means a possibly-missed
  delivery rather than a possible duplicate.
