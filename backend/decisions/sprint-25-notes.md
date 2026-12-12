# Sprint 25 — Workflow Automation engine CORE (decisions & owner actions)

Days 121–125 (§7.11 / §7.12.2): event bus → cron time-triggers → rule store + JSONLogic →
action library → review. Each day gated by the mandatory pre-execution `day-plan-review`
(standing rule, Vipin 2026-06-04). "Speed is not the goal — accuracy, risk reduction."

---

## Day 121 — Domain-event bus (SHIPPED + verified)

The FOUNDATION: domain mutations append to a durable ledger; a background consumer drains it.
Locked after the Day-121 `day-plan-review` (21 agents, dual-lens). The review validated the
architecture and locked ~12 corrections — all applied:

### Locked decisions
1. **Scope = the BUS ONLY.** Rule store/JSONLogic (D123), action library (D124), per-tenant
   100/min limit (D128), `automation_runs` (D129) are LATER. The Day-121 consumer
   (`jobs/automationDispatcher.js` → `consume()`) is a **no-op observer** (claims + marks
   `processed` + logs). D123 replaces `consume()`'s body with rule-matching, on the same claim loop.
2. **Separate channel, NOT realtime's.** New `anvatrix_events` channel + its OWN dedicated DIRECT
   (non-pooler) LISTEN client in `services/eventBus.js`, PARALLEL to `realtime.js` (`anvatrix_rt`)
   — which is left **untouched**. `_listenConfig()` is copied (not shared) so realtime's proven
   client is not refactored. Per-instance persistent connections are now **4**: pool, adminPool,
   realtime LISTEN, bus LISTEN.
3. **Persisted ledger is the source of truth, NOT the NOTIFY.** New table `anvatrix.domain_events`.
   Emit = INSERT the row on `req.db` (atomic with the mutation), then `pg_notify` a tiny
   `{t,e}` (~80B, far under §7.11's 8000B cap) on `req.afterCommit` (post-COMMIT). Consumer
   ALWAYS re-fetches the full row by id. NOTIFY is a low-latency WAKE-UP only.
4. **At-least-once via catch-up sweep.** `automationDispatcher` runs the `reminderSweeper` claim
   pattern (`FOR UPDATE … SKIP LOCKED`, attempt-bump + sideline to `error` at maxAttempts) on an
   interval (`config.automation.sweepIntervalMs`, default 15s, 1s floor). An event emitted while
   the listener is down is drained on the next sweep — proven by a test that inserts a pending row
   WITHOUT firing NOTIFY and asserts the sweep processes it.
5. **SKIP LOCKED is the multi-instance arbiter.** Every instance LISTENs, so a NOTIFY hits all of
   them; the LISTEN handler NEVER processes a row — it only `kick()`s the drain. The atomic claim
   is the sole arbiter → no double-fire. Proven by a 2×`processOne` concurrency test (exactly one
   `handled`).
6. **4xx-COMMIT trap (highest-severity).** `tenantContext.settle()` COMMITs on ANY status < 500 and
   then drains `req.afterCommit`. So every emit is placed AFTER every 4xx guard + the mutation
   success check, on the COMMITTED RETURNING row — mirroring the `lead.assigned` producer at
   `customers.js`. `eventBus.emit()` SAVEPOINT-isolates the INSERT (like `notifySafe`) so a bus
   hiccup can never roll back the business mutation. Proven by tests asserting a 400/404 leaves
   ZERO `domain_events` rows.
7. **payment.* DEFERRED (no producer).** No per-tenant payments table/route exists; the only
   payment signal (`billing.js` Razorpay webhook) is platform-scoped (`tenant_subscriptions`),
   adminPool-only, no `req.db`, no idempotency ledger (at-least-once redelivery would double-fire).
   ZERO payment hooks shipped; documented in the migration header. `event_type` is free TEXT so a
   future real payment domain needs no migration.
8. **Anti-loop affordance added NOW (NOT NULL).** `source` (`human`|`automation`, default `human`)
   + `generation` (SMALLINT, default 0) on `domain_events`. Day 121 always writes `human`/`0`;
   Day 124's action executor will set `automation`/`parent+1` and break the cascade — **no breaking
   migration** needed then.
9. **Do NOT pollute the frozen `eventTypes.js` notification catalogue.** Domain triggers live in
   `eventBus.DOMAIN_EVENT_TYPES` (the single source of truth; the migration leaves `event_type` as
   free TEXT). The domain trigger `customer.assigned` is **distinct** from the notification
   `lead.assigned` — never aliased.
10. **UUID PK + status-flag claim** (not a BIGSERIAL cursor): the catch-up is
    `WHERE status='pending' ORDER BY occurred_at,id … SKIP LOCKED`, backed by a partial index.
11. **dedupe_key** = optional idempotency fence (partial UNIQUE `WHERE dedupe_key IS NOT NULL`;
    `ON CONFLICT` predicate byte-identical). NOT a rate limiter; NULL for most emits.
12. **`task.created` → `customers.js POST /:id/tasks`** (creation lives there, NOT tasks.js).
    **`task.completed` → `tasks.js PATCH /:id`**, transition-guarded (row-locked pre-read of prior
    status) so a re-PATCH of an already-completed task does NOT re-fire.

### Hook-points wired (all after-guard, on committed rows)
- `customer.created` — `customers.js POST /` (only on genuine insert, never the dedup/merge branch)
- `customer.stage_changed` — `customers.js PATCH /:id` (lifecycle, `payload.kind='lifecycle'`) AND
  `POST /:id/stage` (pipeline, `payload.kind='pipeline'`)
- `customer.assigned` — `customers.js PATCH /:id` (real assignee change)
- `task.created` — `customers.js POST /:id/tasks`
- `task.completed` — `tasks.js PATCH /:id` (real transition only)
- `attendance.punched_in` / `attendance.punched_out` — `attendance.js` (after the 409 guards)

### Files
- NEW `db/migrate-domain-events.sql`, `src/services/eventBus.js`, `src/jobs/automationDispatcher.js`,
  `test/automationEventBus.test.js`
- EDIT `db/rls.sql` (+`domain_events` in FOREACH), `db/migrate-all.js` (+migration in `beforeRls`),
  `db/check-migrations.js` (+Day-121 probe), `src/config.js` (+`automation` block),
  `src/server.js` (start/stop dispatcher), `src/routes/{customers,tasks,attendance}.js` (emit hooks)

### Verification (live Neon DB)
- `node db/run-sql.js migrate-domain-events.sql` + `npm run migrate:rls` applied;
  `check-migrations.js` → table + 2 indexes + RLS ON, all OK.
- `test/automationEventBus.test.js` → **10/10** (emit contract ×3, dispatcher durability+concurrency
  ×2, route hooks ×5). Regression: leadAssignedNotify 3/3, sprint2 17/17, attendance 24/24.

### Test-runner gotcha (recorded)
NEVER run multiple files in one bare `node --test a b c` — each file's `after()` calls
`pool.end()`/`adminPool.end()`, so files 2+ hang on dead pools. Use `npm test` (`--test-concurrency=4`
isolates files into child processes) or one `node --test <file>` invocation per file.

### Owner actions (already run this session, with authorization)
- [x] `node db/run-sql.js migrate-domain-events.sql`
- [x] `npm run migrate:rls`  (idempotent; re-applies all policies + adds `domain_events` isolation)

---

## Day 122 — Time-trigger cron scanner (locked, post-review)

Per-minute cross-tenant cron emitting time-based domain events (no route mutation to hook).
Locked after the Day-122 `day-plan-review` (21 agents); corrections applied:

1. **SHIP DISABLED until D123.** The Day-121 `consume()` is a NO-OP that flips every pending event
   to `processed` — enabling the cron before D123's rule matcher exists silently BURNS every
   birthday/anniversary event (and the dedupe_key fence is permanent → never re-fires). So the
   sweeper defaults `sweeperEnabled=false`; **D123 flips it true** when the matcher lands. Tests call
   `tick({tenantId})` directly (bypasses the flag, like other sweeper tests).
2. **DEFER `customer.idle` to D123.** No `automations` table yet = no threshold source. D122 ships
   birthday/anniversary + a reusable scan scaffold; `scanIdle()` is a no-op stub. NO idle config default.
3. **`source='automation'`, `generation=0`, `actor_user_id=NULL`** for clock events (system-originated
   ROOT triggers — not human, not a cascade). Anti-loop (D124) must be GENERATION-based so gen-0
   automation events still fire rules.
4. **SET-BASED `INSERT…SELECT … ON CONFLICT (tenant_id,dedupe_key) DO NOTHING`** per (timezone × trigger),
   NOT a `FOR UPDATE` claim loop — there is no mutable flag on customers to claim; the partial unique
   index `ux_domain_events_dedupe` is the sole idempotency arbiter (two instances collide harmlessly).
5. **Branch-local "today" computed in SQL** (`(now() AT TIME ZONE tz)::date`), NEVER from JS — split-clock
   divergence is a real cross-midnight double-fire. **LEFT JOIN branches + `COALESCE(b.timezone,
   'Asia/Kolkata')`** (customers.branch_id is nullable ON DELETE SET NULL; INNER JOIN or bare `b.timezone`
   both silently drop branch-less customers). The cron iterates DISTINCT branch timezones (+ the default
   for null-branch customers) so the month/day match values are CONSTANTS → the expression index is sargable.
6. **Expression indexes** `ix_cust_dob_md`/`ix_cust_doa_md` on `(EXTRACT(MONTH FROM dob),
   EXTRACT(DAY FROM dob)) WHERE dob IS NOT NULL AND deleted_at IS NULL` — byte-identical to the scan
   expression; predicate kept MINIMAL (dob/deleted_at only) so mutable filters (do_not_contact, lifecycle)
   stay residual and can't drift the index. Precedent: `ix_cust_sla_breach` is also a no-`tenant_id`-lead
   cross-tenant sweep index. EXPLAIN-verified Index Scan before enabling.
7. **`do_not_contact = FALSE`** in the scan (DPDP — `create_task`/email actions are NOT gated by
   whatsappPolicy, so suppress at source).
8. **Birthday/anniversary fire for ALL lifecycle stages incl. `won`** — only `deleted_at IS NULL AND
   do_not_contact = FALSE`. Excluding `won` would break D127's own "Birthday WhatsApp" template (a won
   customer is exactly who you greet). The brief's "won/lost must not fire" applies to IDLE (an idle won
   deal is not a productivity signal) — and idle is deferred. Documented in the sweeper header.
9. **Feb-29 silently skips** in non-leap years (month/day equality naturally yields no match) — a product
   decision, no special leap-year predicate (keeps the index sargable).
10. New strings in **`eventBus.DOMAIN_EVENT_TYPES`** ONLY (`customer.birthday/anniversary/idle`); NOT the
    frozen `eventTypes.js:62-63` notification entries (different namespace). The cron self-validates via
    `isKnownEventType()` before insert (insertEvent bypasses the gate → a typo would silently write).
    Skip per-row NOTIFY (≤15s catch-up latency is fine for once-a-day events). Stop the cron BEFORE the
    dispatcher in shutdown (producer before consumer).

Files: NEW `src/jobs/timeTriggerSweeper.js`, `db/migrate-time-trigger-indexes.sql`,
`test/timeTriggerSweeper.test.js`; EDIT `src/services/eventBus.js` (+3 strings), `src/config.js`
(+`timeTriggers` block), `src/server.js` (start/stop), `db/migrate-all.js` (+index migration).

### Verification (live Neon DB)
- `node db/run-sql.js migrate-time-trigger-indexes.sql` applied; `EXPLAIN (SET enable_seqscan=off)`
  on the birthday scan → `Index Scan using ix_cust_dob_md` with the EXTRACT month/day as an Index Cond
  (sargable at scale; the near-empty dev table seq-scans by correct cost choice).
- `test/timeTriggerSweeper.test.js` → **9/9** (event shape/source=automation/gen=0/dedupe_key format,
  branch-local Kolkata+New_York, null-branch default-tz, DPDP suppression, won-included, not-today,
  anniversary, once-per-day idempotency). Server boots; sweeper correctly disabled (flips true in D123).
- ⚠️ D123 TODO: flip `config.timeTriggers.sweeperEnabled` default → true once the rule matcher lands.

---

## Day 123 — Rule store + JSONLogic matching (SHIPPED + verified)

Locked after the Day-123 `day-plan-review` (19 agents). Corrections applied:

1. **4-step migration chain** (like domain_events): `migrate-automations.sql` — `automations` table
   (`tenant_id` FK CASCADE, `created_by` FK SET NULL, `trigger`/`actions` JSONB, `priority` DEFAULT
   100, `dedupe_key` PER-TENANT partial-unique `ux_automations_dedupe` — never global), the dispatch
   index `ix_automations_dispatch ON (tenant_id, (trigger->>'event_type')) WHERE enabled`, `ALTER
   domain_events ADD matched_rule_ids UUID[]`, and the idle index `ix_cust_idle_scan`. Appended
   `'automations'` to rls.sql FOREACH, registered in migrate-all `beforeRls` (after domain-events),
   added the check-migrations assertion (table + index + `relrowsecurity` ON + the column).
2. **BUILD a vendored safe evaluator** (`src/services/jsonLogic.js`) — NOT json-logic-js. A CLOSED
   SWITCH over an allowlisted `SAFE_OPS` set (`==,!=,>,>=,<,<=,and,or,!,!!,in,var,missing`) is
   strictly safer than the library+allowlist (json-logic-js ships Turing-capable `reduce`/`filter`/
   `add_operation` that byte/depth caps don't neutralize), zero-dep, no gated `npm install`, no
   version ambiguity. `validate()` (bounded: bytes/depth/nodes — write-time 422 AND eval-time) +
   `evaluate()` is TOTAL (any error → false; empty/null rule → matches all).
3. **`ruleEngine.matchRules(client, event)`** (`src/services/ruleEngine.js`): tenant-scoped rule load
   (`WHERE tenant_id=$1 …` — never load-all-then-filter), `ORDER BY priority ASC, created_at ASC,
   id ASC` (the order Day-124 executes), and **context ENRICHMENT** — re-fetch the customer/task and
   merge under the payload (`score_current AS score`, etc.) so the §7.11 canonical rule (score>50,
   source==whatsapp) actually matches. Missing var → no-match (never throws).
4. **`consume()` rewired + `processOne` folds `matched_rule_ids`** into its single status-flip UPDATE
   (the live `processOne` ignored `consume`'s return — fixed by capturing it). Atomic with the claim.
5. **CRUD route `src/routes/automations.js`** = `authRequired + tenantContext + req.db + requireRole`
   (settings.js pattern, fails CLOSED under RLS — NOT the adminPool footgun). Zod gates
   `event_type ∈ DOMAIN_EVENT_TYPES` (400), `conditions` via `jsonLogic.validate` (422), `actions`
   ≤`maxActions`/≤`maxActionsBytes`, `customer.idle` requires `idle_minutes` (422), per-tenant
   enabled-rule ceiling (409). `actions` is STORED but INERT (Day 124 executes + validates types).
6. **Idle implemented** (`timeTriggerSweeper.scanIdle`): per enabled `customer.idle` rule, set-based
   emit for customers idle past `trigger.idle_minutes`; dedupe_key buckets on
   `COALESCE(last_contacted_at, created_at)/window` (byte-identical to the WHERE anchor) so it
   re-fires after re-contact; excludes won/lost + requires `assigned_agent_id`. `customer.idle` added
   to `DOMAIN_EVENT_TYPES` + a load-time self-check.
7. **Flipped `config.timeTriggers.sweeperEnabled` default → true** (matcher is live) + added
   `config.automationRules` guards. No 30s rule cache (stale-disable hazard) — sargable indexed
   query; Day-128 owns caching+invalidation.

### Files
- NEW `db/migrate-automations.sql`, `src/services/jsonLogic.js`, `src/services/ruleEngine.js`,
  `src/routes/automations.js`, `test/automations.test.js`
- EDIT `src/jobs/automationDispatcher.js` (consume→match, processOne→matched_rule_ids),
  `src/jobs/timeTriggerSweeper.js` (scanIdle + idle self-check), `src/config.js` (flip + automationRules),
  `src/server.js` (mount /v1/automations), `db/rls.sql` (+automations), `db/migrate-all.js`,
  `db/check-migrations.js`

### Verification (live Neon DB)
- Migration + `migrate:rls` applied; check-migrations → automations table + index + RLS ON +
  matched_rule_ids column, all OK. Evaluator unit-checked (blueprint example, missing-var, bad-op,
  depth bound).
- `test/automations.test.js` → **11/11** (CRUD 403/400/422 gates, match via POST, non-match,
  enrichment score>50, disabled-skip, priority order, dead-event-type, idle scan + idempotency).
  Regression: D121 10/10, D122 9/9.
- ⚠️ D124 TODO: validate action TYPES in the CRUD route; execute matched actions with `withTenant` +
  the generation-based anti-loop (action-emitted events = generation+1; dispatcher caps generation).

---

## Day 125 — Sprint 25 review (PASS)

**Sprint 25 = the Workflow Automation ENGINE CORE, shipped + verified end-to-end:**
event bus (D121) → time-trigger cron (D122) → rule store + JSONLogic (D123) → action library (D124).
The chain works: a domain mutation (or a clock crossing) → a persisted `domain_events` row → the
SKIP-LOCKED dispatcher → JSONLogic match against enabled `automations` → action execution
(idempotent, anti-loop-capped) → `automation_action_log` trace.

### Acceptance vs the apptask Sprint 25-26 checklist
- [x] Event bus (Postgres LISTEN/NOTIFY for events; cron scanner for time-based) — D121 + D122
- [x] JSONLogic filter DSL (sandboxed) — D123 (vendored safe-op evaluator)
- [x] Action library (assign_lead/send_template/create_task/escalate/webhook_call/tag_add/move_stage) — D124
- [ ] Per-tenant rate limit + dedupe (§7.12.2, 100/min/tenant) — **Sprint 26 / D128** (seam stubbed: `automationRate.checkRate`)
- [ ] `automation_runs` table + ops dashboard — **Sprint 26 / D129** (`automation_action_log` already records per-action outcomes)

### Test status
- New suites: D121 `automationEventBus` 10/10, D122 `timeTriggerSweeper` 9/9, D123 `automations` 11/11,
  D124 `actionExecutor` 11/11 — all stable across repeated isolated runs.
- Full backend suite (`npm test`, `--test-concurrency=4`): **901/922 pass**. The 9 "failures" are
  TRANSIENT Neon connection-acquire timeouts under 4× parallel suites (durations pin to the pool's
  `connTimeoutMs=5000` / round 57–60s timeouts) — confirmed by re-running every failing file IN
  ISOLATION: branches 39/39, corrections_rls 3/3, hierarchy_e2e 5/5, whatsappTemplates 16/16, plus the
  two engine suites. **ZERO regressions** from Sprint 25's cross-cutting edits (customers/tasks/
  attendance emit hooks, eventTypes +1, config, server wiring).
- ⚠️ Pre-existing infra note (NOT introduced this sprint): the full suite is flaky under
  `--test-concurrency=4` because 75 files × per-file pools exceed Neon's practical concurrent-connection
  comfort. Mitigation if it becomes painful: lower test concurrency or a shared test pool. Out of scope here.

### Migrations (fresh-DB `migrate:all` rebuilds the whole engine)
`beforeRls`: migrate-domain-events → migrate-automations → migrate-automation-action-log (dependency
order; each is in the rls.sql FOREACH). `afterRls`: migrate-time-trigger-indexes. `check-migrations.js`
asserts every Day 121-124 object (tables + indexes + `relrowsecurity` ON).

---

## Day 124 — Action library (SHIPPED + verified)

Locked after the Day-124 `day-plan-review` (21 agents; 1 review lens hit an API overload, 5 completed).
The review found the fragments' core txn model was physically impossible (the claim runs on adminPool;
`withTenant` is a SEPARATE pool+txn) — re-derived. Corrections applied:

1. **Transaction model (at-least-once):** processOne claims (pending, FOR UPDATE) → **generation cap
   at the TOP** (`gen >= maxGeneration` → flip processed, last_error='generation_cap', zero action
   cost) → match → **DB actions in ONE per-event `withTenant` txn** (each fenced by an
   `automation_action_log` 'done' row written in that txn) → **external actions post-commit** (each
   fenced on adminPool AUTOCOMMIT so the fence survives a claim rollback) → **flip status='processed'
   LAST**. A transient external failure is recorded 'failed' and RETHROWN → processOne retries the
   whole event (done actions skip via the log). Everything idempotent.
2. **`automation_action_log`** (new table, `UNIQUE(tenant_id,event_id,automation_id,action_index)`) is
   the SOLE idempotency fence + per-action outcome record — replaces the fragments' fictional
   `tasks.automation_event_id` / `customer_communications.dedupe_key` (neither exists; comms is
   partitioned). Does NOT write to `automation_runs` (Day-129, doesn't exist → would 42P01-dead-letter).
3. **Anti-loop:** `config.automation.maxGeneration` (=3); `actionExecutor.emitChild()` ALWAYS sets
   `source='automation', generation=parent+1` (one helper → can't forget). Guard on GENERATION, never
   source (gen-0 clock events are source='automation' yet must fire).
4. **7 actions, reusing existing services:** assign_lead→`leadRouter.assignLead` (+`only_if_unassigned`
   default true; `IS DISTINCT FROM` guard → never clobbers a route assignment); create_task→INSERT +
   `reminders.schedule`; tag_add→`array_append` only if absent (set-idempotent); move_stage→UPDATE
   lifecycle, no-op if already there (no phantom child), emits `customer.stage_changed` at gen+1;
   escalate→durable `notifications` row (in withTenant) + fire-once post-commit FCM (reminderSweeper
   way, NOT `notify.dispatch` which is request-only); send_template→the `canSendWhatsApp` gate (NEVER
   bypasses DPDP/consent) + template approved-check + `bsp.send` OUTSIDE any txn + comm log;
   webhook_call→SSRF-guarded `fetch`.
5. **webhook SSRF guard** (`actionExecutor.assertPublicHttpsUrl`): https-only, `redirect:'error'`,
   10s AbortController, and a DNS-resolve check rejecting private/loopback/link-local/CGNAT/IPv6-ULA
   (incl. 169.254.169.254). Sync IP-literal screen at write time (`routes/automations.webhookUrlError`).
6. **CRUD per-type discriminated-union validation** (unknown type → 400; bad params → 400; webhook
   non-https/private → 422; idle without idle_minutes → 422) + trigger↔action compatibility
   (attendance.* → only webhook_call). `automation.escalation` added to `eventTypes.js`.
   `services/automationRate.checkRate` is a per-EVENT Day-128 seam (no-op stub now).
7. **`ruleEngine.matchRules` now returns `{ matched:[{id,actions}], context }`**; `consume()` executes
   the matched actions (via `actionExecutor.executeMatched`) and `processOne` folds `matched_rule_ids`
   into its single status-flip UPDATE.

### Files
- NEW `db/migrate-automation-action-log.sql`, `src/services/actionExecutor.js`,
  `src/services/automationRate.js`, `test/actionExecutor.test.js`
- EDIT `src/jobs/automationDispatcher.js` (gen cap + consume executes), `src/services/ruleEngine.js`
  (return matched rules + actions), `src/routes/automations.js` (per-type validation + SSRF + compat),
  `src/services/eventTypes.js` (+automation.escalation), `src/config.js` (+maxGeneration),
  `db/rls.sql` (+automation_action_log), `db/migrate-all.js`, `db/check-migrations.js`

### Verification (live Neon DB)
- Migration + `migrate:rls` applied; check-migrations → automation_action_log table + index + RLS ON.
- `test/actionExecutor.test.js` → **11/11** (stable across 2 runs): CRUD validation (400/422 + SSRF +
  attendance-incompat), all DB actions (tag_add idempotent, move_stage + child gen+1, create_task,
  assign_lead + only_if_unassigned skip, escalate notification), send_template consent-BLOCKED, and the
  generation cap. Standalone repro confirmed move_stage independently.
- 🐞 Test-harness lesson: a SHARED tenant + `beforeEach`-clear is flaky for a CROSS-TENANT background
  processor (a concurrent clear races a mid-flight drain; cascading child events widen the window).
  FIX: give each test its OWN tenant (`newEnv()`) so `dispatcher.tick({tenantId})` is fully disjoint.
- 🔧 D124 tightened the action schema (discriminated union) → fixed `automations.test.js`'s old loose
  `send_template` action shape (`{template}` → `{template_name, language}`).
