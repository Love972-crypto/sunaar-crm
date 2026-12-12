export const meta = {
  name: 'day-plan-review',
  description:
    'Structured ~20-agent dual-perspective (Human + AI/system) review of a day PR/task plan BEFORE execution: decompose the day, research each point, then adversarially review the whole plan from both mindsets. Returns locked findings (risks + concrete fixes).',
  whenToUse:
    'MANDATORY before executing any new day plan (standing rule from Vipin, 2026-06-04). Invoke with args:{day:<N>}. Speed is not the goal - accuracy, risk reduction, deep research, error prevention are.',
  phases: [
    { title: 'Decompose', detail: 'read apptask Day N, split into reviewable points' },
    { title: 'Explore', detail: 'one researcher agent per point (reads real code)' },
    { title: 'Review', detail: '6 reviewers: 3 Human-mindset + 3 AI/system-mindset' },
  ],
}

// The apptask day to review. The harness does NOT reliably forward `args` to a NAMED
// workflow, so set the day HERE — edit this ONE line before each run. (If args IS passed,
// e.g. via an inline script, it still wins.)
const REVIEW_DAY = 207
let _a = args
if (typeof _a === 'string') {
  try {
    _a = JSON.parse(_a)
  } catch (_) {
    _a = Number(_a)
  }
}
const day = (typeof _a === 'number' ? _a : _a && Number(_a.day || _a.dayNumber)) || REVIEW_DAY
const MAX_POINTS = 14

let CTX = [
  'PROJECT: Anvatrix - a multi-tenant CRM+HRMS SaaS. Raw Flutter app in app/ + Node/Express + Neon Postgres in backend/.',
  'You are REVIEWING a day plan BEFORE any code is written. Produce PLANNING output only - never write code.',
  'PURPOSE of this whole review: catch hidden risks, weak logic, missing details, execution gaps, scalability issues, and mistakes BEFORE execution. Accuracy over speed - do not take chances.',
  '',
  'STANDING RULES every plan must be checked against:',
  '- UI: pub-libraries-first (check pub.dev, pick the best-fit, do not hand-roll what a good package does better). Uniform UI. Use design tokens in app/lib/core/theme.dart. Reuse shared widgets AppTextField / AppSearchableSelect / AppButton / FormSection / BrandLoadingView / EmptyState. BrandLoadingView for ALL loaders. Field-type enforcement (only valid chars typeable). Duplicate validation everywhere. Compact centered dialogs for small forms. NO blank screens - every state (loading/empty/error) has content.',
  '- Verify the RUNNING result, not just analyze/build. Flutter render tests: devicePixelRatio = 1.0; timed pump() NOT pumpAndSettle when overlays/animations are present; wrap in Scaffold/Material so Overlay + theme exist.',
  '- Backend: Neon Postgres + RLS. anvatrix_app is RLS-scoped via tenant context (set_config app.tenant_id, true). adminPool is anvatrix_platform_app via platform_all_* policies - it is NOT a magic RLS bypass. Platform-level tables (tenants, subscription_plans, gst_settings, industry_templates) stay RLS-FREE and are NOT in the rls.sql loop. zod validation; idempotency_keys (tenant-scoped); advisory locks for anti-TOCTOU.',
  '- KNOWN codebase facts: Flutter AppState has NO login() method - it is appState.setSession(user:, accessToken:, refreshToken:). bcrypt is CPU-heavy - on any public endpoint hash ONLY after zod + rate-limit + duplicate-check pass. users uniqueness is PER-TENANT, not global.',
  '- MIGRATIONS: obey AGENTS.md Database Migration Gate. Agents author SQL only; owner normal catch-up is cd backend && npm run migrate:all (never a per-file deploy recipe). Every registered migration needs dependency-ordered migrate-all registration, tenant RLS entry when applicable, BEGIN + SET LOCAL search_path + COMMIT, convergent repeat-no-op behavior, exact strict probes, and tests. Transaction-forbidden commands are not accepted in migrate-all.',
  '',
  'WHERE TO LOOK (forward-slash paths, read what you need): apptask.md (the Day ' +
    day +
    ' block + its Ref sections), Finalblueprint.md, docs/programme/ (FIGMA-SOURCE-MANIFEST.md, PROHIBITED-UI-SOURCES.md, ROUTE-ROLE-STATE-LEDGER.md - Figma is the ONLY visual source; FinalUIrule.md is deleted and prohibited), app/lib/ (pages, widgets, core/theme.dart, core/router.dart), backend/src/ (routes, services), backend/db/schema.sql, backend/db/rls.sql.',
].join('\n')

// DAY 91 reality override — apptask's "refinement" framing is moot (a Day 80-90 audit
// found NOTHING was built to refine). Inject the real scope so every agent plans the
// correct work, not the stale apptask block.
if (day === 91) {
  CTX +=
    '\n\n🔴 DAY 91 REALITY OVERRIDE (this supersedes the apptask "refinement" framing): ' +
    'A Day 80-90 audit (docs/DAY80-90-REVIEW.md) found there is NO background sync at all — ' +
    'no WorkManager, no ForegroundService, nothing in app/android/.../AndroidManifest.xml, no ' +
    'workmanager in app/pubspec.yaml. Day 84 ("Sync state machine + WorkManager") was never built. ' +
    'Sync today is MANUAL / foreground-only: a "Sync calls" button + a refresh on page open in ' +
    'app/lib/pages/app/call_logs_page.dart; the chunking / exponential-backoff / high-water-mark ' +
    'dedup orchestration already exists but ONLY in Dart in app/lib/services/call_sync_api.dart, and ' +
    'only runs when the user taps. The native bridge is app/lib/services/call_log_bridge.dart ↔ ' +
    'app/android/app/src/main/kotlin/com/anvatrix/anvatrix_crm/CallLogReader.kt (MethodChannel ' +
    '"flutter_call_log_bridge"). So the REAL Day 91 scope = BUILD background sync for the first time. ' +
    'LOCKED DECISION (Vipin, 2026-06-19): use the `workmanager` pub package (pub-libraries-first), NOT ' +
    'hand-rolled Kotlin, + a foreground service for the initial 6-month backfill + battery-aware skip ' +
    '(<15%) + exponential backoff (5s→30s→5min→30min) + a live "Last synced N ago" indicator + ' +
    'retry-on-app-open. The background task must reuse the EXISTING call_sync_api.dart sync logic (do ' +
    'not duplicate it) and the existing POST /v1/calls/sync backend (no backend change expected). ' +
    'ALSO: call_logs_page.dart currently ships ~8 MISLEADING copy strings promising background/scheduled ' +
    'sync ("background sync is not paused", "scheduled sync can run", "run after reboot", "Background ok") ' +
    '— Day 91 must make these TRUE now that real background sync exists. Decompose/plan THIS.'
}

const DECOMP_SCHEMA = {
  type: 'object',
  additionalProperties: false,
  required: ['day', 'summary', 'points'],
  properties: {
    day: { type: 'number' },
    summary: { type: 'string', description: 'one-paragraph summary of what this day delivers' },
    points: {
      type: 'array',
      items: {
        type: 'object',
        additionalProperties: false,
        required: ['key', 'question'],
        properties: {
          key: { type: 'string', description: 'short kebab-case id' },
          question: {
            type: 'string',
            description: 'one focused planning/research question for this point',
          },
        },
      },
    },
  },
}

const FRAG_SCHEMA = {
  type: 'object',
  additionalProperties: false,
  required: ['dimension', 'approach', 'steps', 'filesToTouch', 'reuse', 'pubPackages', 'risks'],
  properties: {
    dimension: { type: 'string' },
    approach: { type: 'string', description: '3-6 sentence recommended approach' },
    steps: { type: 'array', items: { type: 'string' }, description: 'concrete ordered build steps' },
    filesToTouch: { type: 'array', items: { type: 'string' } },
    reuse: { type: 'array', items: { type: 'string' }, description: 'existing components/endpoints to reuse' },
    pubPackages: { type: 'array', items: { type: 'string' }, description: 'pub/npm packages to consider, or empty' },
    risks: { type: 'array', items: { type: 'string' } },
  },
}

const REVIEW_SCHEMA = {
  type: 'object',
  additionalProperties: false,
  required: ['lens', 'focus', 'challenges', 'verdict'],
  properties: {
    lens: { type: 'string', enum: ['HUMAN', 'AI'] },
    focus: { type: 'string' },
    challenges: {
      type: 'array',
      items: {
        type: 'object',
        additionalProperties: false,
        required: ['problem', 'solution', 'severity'],
        properties: {
          problem: { type: 'string' },
          solution: { type: 'string' },
          severity: { type: 'string', enum: ['high', 'medium', 'low'] },
        },
      },
    },
    verdict: { type: 'string', description: 'is the plan sound + achievable; what MUST change before coding' },
  },
}

// ── Phase 1: decompose the day into reviewable points ───────────────────────────
phase('Decompose')
const DECOMP_PROMPT =
  CTX +
  '\n\nDECOMPOSE apptask Day ' +
  day +
  ' into its concrete REVIEWABLE points. Read the Day ' +
  day +
  ' block in apptask.md and its blueprint Ref sections. Return 10-' +
  MAX_POINTS +
  ' focused points; each point is a precise planning/research question covering ONE task, sub-system, UI surface, data-model change, edge-case cluster, security surface, reuse audit, or test concern for that day.'
// Retry guard: a single transient API error on this FIRST agent would otherwise crash
// the whole ~20-agent run (decomp.points on null). agent() returns null after its own
// internal retries are exhausted, so re-call up to 3x before aborting.
let decomp = null
for (let attempt = 1; attempt <= 3 && (!decomp || !decomp.points); attempt++) {
  if (attempt > 1) log('decompose returned null/empty (transient) — retry ' + attempt + '/3')
  decomp = await agent(DECOMP_PROMPT, {
    label: 'decompose:day' + day + (attempt > 1 ? ':retry' + attempt : ''),
    phase: 'Decompose',
    schema: DECOMP_SCHEMA,
  })
}
if (!decomp || !decomp.points) {
  throw new Error('Day ' + day + ' decompose failed after 3 attempts (transient API error) — re-run the workflow.')
}
const points = (decomp.points || []).slice(0, MAX_POINTS)
log('Day ' + day + ' decomposed into ' + points.length + ' points: ' + points.map((p) => p.key).join(', '))

// ── Phase 2: explore each point against the real code ───────────────────────────
phase('Explore')
const fragments = (
  await parallel(
    points.map((p) => () =>
      agent(
        CTX +
          '\n\nDAY ' +
          day +
          ' POINT (' +
          p.key +
          '): ' +
          p.question +
          '\n\nResearch the ACTUAL code + blueprint, then produce a concrete, codebase-grounded plan fragment for this point.',
        { label: 'explore:' + p.key, phase: 'Explore', model: 'sonnet', schema: FRAG_SCHEMA }
      )
    )
  )
).filter(Boolean)
log(fragments.length + ' fragments gathered; running dual-perspective adversarial review')

// ── Phase 3: dual-perspective adversarial review (Human + AI/system) ─────────────
phase('Review')
const fragJson = JSON.stringify(fragments)
const REVIEWS = [
  { lens: 'HUMAN', focus: 'overall flow + UX clarity: will a real user/founder understand it; where do they get confused, lose trust, or trip on messy real-world input' },
  { lens: 'HUMAN', focus: 'business + product risk: does it truly solve the user need; what is missing for a real paying customer; what would embarrass us in front of one' },
  { lens: 'HUMAN', focus: 'completeness from a user POV: missing states/affordances, blank screens, error/empty/loading gaps, accessibility, mobile feel' },
  { lens: 'AI', focus: 'logic correctness + edge cases: wrong assumptions about the code, control-flow bugs, validation gaps, boundary conditions' },
  { lens: 'AI', focus: 'data integrity + scalability + failure modes: races/TOCTOU, transactions/rollback, RLS leaks, behaviour at load, idempotency, orphan rows' },
  { lens: 'AI', focus: 'security + execution gaps: auth/abuse, secrets, rate-limit, AND concrete execution gaps (wrong file, missing migration, untested or vacuous test)' },
]
const reviews = (
  await parallel(
    REVIEWS.map((r, i) => () =>
      agent(
        CTX +
          '\n\nDay ' +
          day +
          ' planning fragments (JSON):\n' +
          fragJson +
          '\n\nADVERSARIALLY review the WHOLE plan STRICTLY from the ' +
          r.lens +
          ' mindset, focused on: ' +
          r.focus +
          '. Default to skepticism - assume something is wrong and find it. For EACH problem give a concrete, codebase-specific fix.',
        { label: 'review:' + r.lens + ':' + i, phase: 'Review', schema: REVIEW_SCHEMA }
      )
    )
  )
).filter(Boolean)

return { day, summary: decomp.summary, decomposition: points, fragments, reviews }
