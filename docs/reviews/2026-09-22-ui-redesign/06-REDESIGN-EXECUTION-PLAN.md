# Anvatrix: 0-to-end UI/UX redesign execution plan

22 September 2026 — source-based planning deliverable, not permission to deploy and not a new visual authority.

## 1. Final outcome

App ka har supported user journey Claude Design ke approved base + update se rebuild hoga: Android aur responsive Web, Light/Dark, English application UI aur applicable Hindi legal/policy prose. Navigation aur flow improve honge; tenant isolation, access, calculations, validation aur integrations preserve honge. Existing defects ko separately resolve kiya jayega, unhe accidental design requirements nahi banayenge.

Delivery module-wise hogi. Har wave ke baad usable release, functional regression evidence, visual evidence aur rollback/forward-fix path hoga. Sirf screens ka color/font badalna completion nahi hoga.

Locked choices ko phir se approve karane ki zarurat nahi: source packages, full UI+UX scope, Android+Web, two appearances, language policy and module rollout. Future approvals sirf concrete unresolved business policy, source amendment or release decision ke liye honge.

## 2. Scope baseline

Current source inventory: **56 capabilities, 8 zones, 127 declared routes, 113 distinct routed page widgets, 7 authenticated personas plus signed-out**. 504 route/persona reachability pairs include platform-only entries; they are not 504 screens or proof of runtime access on both platforms. 47 authenticated paths lack a direct nav ID and are reached through actions, details, aliases or contextual links.

Also in scope: 123 discovered overlay-call candidates, embedded department/designation forms, record tabs, notifications, offline queue, native setup/permission journeys, map/recording states, generated documents, server auth pages, email, external lead-form snippets and Web/Android startup chrome. Static discovery is not an exhaustive count of every dynamic dialog state.

Use `application-inventory.json` and `route-capability-map.csv` as the source snapshot. Read reports 01–04 for actual workflows and report 05 for design-source/migration constraints. Never estimate the project as only 69 component previews or 113 happy-path screenshots.

## 3. Phase 0 — protect and freeze the baseline

**Owner:** engineering lead + product owner. **Output:** reproducible implementation starting point.

1. Record the actual worktree/revision and preserve the 471 pre-existing changed/untracked files observed at audit start. Implementation should use an isolated approved snapshot/branch; do not reset or overwrite unrelated owner work.
2. Archive both supplied design packages with full file hashes, source version and approval record. Compare duplicate update payload copies. Store original assets separately from generated Flutter output.
3. Record the authority transition from the current programme to the owner-selected Claude artifacts. Update source/coverage/parity gates to that contract before screen adoption. Keep functional route evidence from the repository.
4. Refresh router/IA/role/query/platform inventory. Resolve documentation drift rather than assuming a green old gate proves the new design.
5. Build a sanitized fixture catalogue: each role/CRM mode; own/other branch; empty/single/large datasets; duplicate names; Hindi/long text; unpaid leave; overnight shifts; pending approvals; inactive employees; multi-currency display where actually supported; negative/zero/null amounts; expired integration/download; no permission; flaky network.
6. Capture baseline functional behavior and measurements on named devices/browser builds. Running-app images may document behavior and regressions, not become the new visual source.
7. Register the existing findings below with owner, impact, reproducer and dependent wave. Separate confirmed code facts from runtime hypotheses.

**Exit:** immutable sources, complete scope ownership, reproducible baseline, unresolved decisions visible, no lost user work. No production screen work before new-revision G0–G4 evidence is approved.

## 4. Phase 1 — normalize foundations and prototype contracts

**Owner:** designer + Flutter/design-system engineer.

1. Extract the full effective token contract: color, typography, font assets, icon mapping, spacing, radius, elevation, borders, density, breakpoints, container behavior, motion, layering and disabled/focus states. Record exact provenance for values missing from JSON.
2. Limit the appearance contract to Light/Dark; retain AI features. Verify logos and data graphics in both appearances. Define tenant branding slots and accessible fallback behavior.
3. Obtain compatible Roboto Condensed Flutter font files with license; define Devanagari/system fallback. Verify actual glyphs, weight metrics and exports, not only font-family strings.
4. Approve interaction amendments from report 05: filters, honest pagination, stable IDs, focus, date validity, formatting, chart limits and effective touch targets.
5. Produce source-linked page templates for list/table, detail, create/edit form, hub, wizard, dashboard/report, calendar/register, conversation, map/trip, Kanban, configuration and document/browser-output flows.
6. Design critical states first: permission-denied; offline queued vs confirmed; partial bulk success; irreversible action; validation; stale revision; expired session; plan lock; missing integration and unsupported platform. Each template uses real fixtures from Phase 0.
7. Conduct a representative task walkthrough: punch/break/end-day, manager correction review, add/follow up lead, sync call, payroll review, asset return and report export. Measure task success and error clarity; do not use a popularity vote as the only approval.

**Exit:** every shared primitive and critical pattern has a complete contract, accessible behavior and source version. Open domain states have a named owner; no invented business behavior to fill a missing mockup.

## 5. Phase 2 — foundation implementation and coexistence pilot (W0)

**Owner:** engineering lead + design-system engineer + QA.

1. Generate complete parallel `AnvNext*` foundations and components, separate from the frozen legacy compatibility output. Preserve the dependency-free standalone package boundary and deterministic generation.
2. Add neutral route/module dispatch, an immutable build-time adoption registry, component ownership and transitive-import checks. Use the concrete surface fields/closure rules in report 05. Global/shell/module scopes must be distinct. Test both directions of crossing an old/new page boundary. No remote rollout/feature-flag service is introduced.
3. Capture theme and ownership in all overlays; root loading/snack/session/cookie UI has explicit global ownership. Prevent legacy `HrmsClayScope` and static type/space/radius values from leaking into new bodies.
4. Preserve provider/API/service lifetimes, native lifecycle and session state. Theme/presentation flags never hide product capabilities or change permission checks.
5. Build a component gallery with real edge-case fixtures. Keep gallery/demo data outside production data flows.
6. Add meaningful component/semantics/focus/formatting tests and source parity checks. Expand test harness coverage beyond rendered text contrast and screenshot overflow.
7. Pilot one high-coverage read/list/detail workflow plus a complex form and overlay, in internal/staging use. This verifies the architecture before multiplying it over 113 widgets. It does not authorize production financial/erasure actions.

**Exit:** reproducible generation, isolated themes, no access loss, measured baseline preserved, complete pilot states and reversible activation. Calibrate remaining effort from the pilot rather than promise a fixed whole-app deadline before it.

## 6. Wave plan and exact capability ownership

Wave numbers below are a proposed dependency order. Independent design may run ahead; live cutover waits for dependencies and evidence. Every capability is assigned once as its primary owner, while shared consumers are listed separately.

| Wave | Primary capability IDs / surfaces | Dependencies and key acceptance |
|---|---|---|
| **W1 — Entry, shell, account** | `authentication`, `onboarding`, `settings`; shared navigation, notification bell/list, menus, loader/toast, cookie and network chrome | W0. Login/OTP/SSO/recovery, mandatory role home, Back/deep links, unsaved exit, permission-aware nav. Settings adapters keep movement/call controls functional until W2/W5. Legal links remain available before W9. |
| **W2 — Daily workforce** | `punch`, `my-attendance`, `my-corrections`, `my-leave`, `leave-balance`, `my-trips`, `attendance-register`, `correction-approvals`, `leave-approvals`, `leave-balances`, `trip-approvals`, `live-map`, `trip-history`, `correction-detail`, `leave-detail`, `trip-detail` | W1; resolve offline owner/outcome risks first. Break vs End day, two-stage correction vs one-stage leave, no self approval, partial bulk results, native readiness/recovery, map stale/offline accuracy. Include movement Settings consumer. |
| **W3 — Organisation, workforce setup, assets** | `org-overview`, `employees`, `branches`, `asset-custody`, `my-assets`, `org-structure`, `workforce-policy`, `tenant-policy` | W1; coordinate W2 effective shifts/policy. Branch/department/designation lookups, compensation visibility, asset schema/version/custody/recovery, staff eligibility and stale revision handling. This wave is prerequisite for FnF. |
| **W4 — Core CRM** | `leads`, `pipeline`, `tasks`, `sales-overview` | W1/W3 lookup contracts. Customer list/detail/form, dynamic fields, consent/history, permitted assignment, deal movement/lost reason and tasks created from their actual entry points. CallsTab and conversation remain explicit W5 adapters; Leads capability is only partially migrated until these finish. |
| **W5 — Calls and conversations** | `calls`, `social-inbox`, `campaigns`, `call-coaching`, `call-sync-health`, `call-report` | W4, native device boundary. Android call log vs Web report, recording format/permission/expired URL, user/session ownership, office SIM, background sync/health, WhatsApp customer conversation, FB/IG inbox, broadcast states and entitlement. Include customer CallsTab and Settings focus variants. |
| **W6 — CRM configuration and integrations** | `crm-config`, `automations`, `message-templates`, `connections`, `data-import` | W4/W5; can design in parallel. OAuth callbacks, disconnected/expired/reconnect, Sheets bindings, AI agent/knowledge and tool permissions, rule/run/failure state, template approval, webhooks/retries, import validation/mapping/partial rows/history/consent. |
| **W7 — Payroll and billing** | `my-pay`, `payroll-runs`, `payroll-rules`, `settlements`, `billing` | W2/W3; source amounts remain authoritative. Draft/recompute/finalize/pay/close, typed adjustments, loans/arrears, asset recovery → FnF recompute, payslip download, entitlements/upgrade/payment/invoices. Use prepared renderer version contract before new PDF output. |
| **W8 — Reports and sharing** | `workforce-reports`, `sales-reports`, `report-builder`, `report-delivery`, `shared-dashboard` | Underlying W2–W7 APIs/data semantics. Per-report filters, true paging/total/aggregation; full matching server HR/call/payout exports versus capped returned-data custom/SLA exports; scheduled recipient permissions, saved report builder, embed access/revocation/expiry. |
| **W9 — Governance, public and output completion** | `governance`, `marketing`, `public-legal`, `in-app-legal`; final server HTML/email/external snippet/brand asset consistency | W1/W6/W7 contracts. Security/SSO/audit/DSR/export, destructive erasure approval, Hindi prose links, legal acceptance version preservation, server auth compatibility and safe external snippets. Output work needed by earlier waves ships with those waves, not deferred blindly. |
| **W10 — Completion and retirement** | Whole-app dependency audit and removal of expired compatibility adapters | All previous waves meet gates and observation. Remove unused assets/dependencies only after transitive/runtime output checks. Keep historical PDF renderers and deployable previous release artifacts required for recovery. |

The 56 primary capability IDs above are checked by `check-plan-completeness.mjs` against the inventory. Embedded/OS/server surfaces do not add fictitious route IDs.

**Explicit split ownership:** W5 owns `/app/leads/:id/conversation`, its template-fill and AI takeover/resume controls, plus customer CallsTab. W4 keeps tested adapters for these until W5. W4 lead forms and W5 sends also consume W6-owned custom definitions, approved-template catalog, connection readiness and AI configuration contracts. Pre-stage the shared contracts in W0 or retain named tested adapters with W5/W6 expiry; do not create circular whole-wave dependencies. A registry cannot mark all of `leads` complete merely because its list/form is new.

## 7. Per-screen work packet — compulsory for every routed widget and hidden surface

Each packet has these fields before implementation:

1. Capability, route/query variants, entry and Back destination, owner wave and shared consumers.
2. User goal and complete happy/error/recovery journey; actual current behavior vs proposed UX changes.
3. Allowed role/CRM/platform/branch/ownership/plan combinations; server enforcement references.
4. Field schema, required/optional/null semantics, validation, keyboard/autofill, lookup paging and stable IDs.
5. Actions and side effects: API method/payload, idempotency, background job, confirmation, retry, cancellation and audit consequences.
6. Data loading, refreshing, empty/no-results, partial failure, stale/conflict, offline queued/rejected, auth/permission/plan, success and unsupported states as applicable.
7. Mobile/compact/full layout, Light/Dark, long/Hindi text, zoom/2x scaling, reduced motion, screen reader and keyboard expectations.
8. Approved source artifact/version and amended behavior references, implementation files and complete transitive dependency closure.
9. Tests, visual comparison, reviewer, known exceptions, observation signals and cutover/rollback steps.

Mark non-applicable states with reasons. Do not force a generic skeleton/offline/save button into a static legal page or a record-approval state into a read-only report.

## 8. Key UX rules that must reflect the actual application

- **Attendance:** explicit punch, break/resume and final End day states; never show a queued punch as server-confirmed. Recover GPS/permission/network errors without duplicate mutations. Bulk 207 means inspect per-row outcomes.
- **Approvals:** correction and leave have different approval chains. Show reviewer eligibility, self-approval restrictions and finality; preserve credits/caps/date rules.
- **Movement:** a trip's business status, collector/session state, upload backlog and GPS quality are different facts. Map position is time-stamped; stale dots are not live employees.
- **Organisation:** Not yet in is not Absent. Missing biometric KPI or unsupported payroll/report value must not become a fake zero. Paginated people pickers cannot silently omit people after row 200.
- **Assets:** versioned dynamic attributes, custody history, acknowledgments, transfers/returns/recovery and expected revision are first-class UX. A stale edit should reload/reconcile, not overwrite another person's action.
- **CRM:** dynamic fields and duplicate/consent/permission behavior come from APIs. A task's actual creation entry and linked customer remain clear. Do not merge FB/IG and WhatsApp into a fictional unified backend inbox.
- **Calls:** separate device call data, uploaded recording and sync health. Preserve platform codec limitations, expiring URLs and background-session ownership. A recorded call requires explicit product disclosure/permission paths.
- **Automation/AI:** configuration, activation and execution logs distinguish blocked, deferred, partial and uncertain outcomes. Retry is available only where an existing endpoint and known-safe outcome allow it. The automation client has no generic manual run/replay; webhook replay is a separate external effect. Preserve human confirmation where present and tool capability constraints; deleting an AI appearance is not deleting AI functionality.
- **Payroll:** show raw/derived adjustments distinctly, recompute before finalization where required, preserve locked states and exact paise/rounding. UI totals must reconcile to server results.
- **Reports:** filters/aggregation/export recipient scope differ by endpoint. Null/unavailable differs from zero. A capped current SLA list is not an unlimited date-filtered report.
- **Governance:** erasure approval has a real destructive background consequence. Export creation is not immediate archive delivery. Completed/rejected DSR status cannot reopen even though resolution notes may be editable.

## 9. Review findings and decision register

These are pre-implementation backlog items; none were changed during this planning review.

| ID | Finding / decision | When it must resolve | Acceptance evidence |
|---|---|---|---|
| R-01 | Offline replay lacks explicit originating tenant/user ownership; shared client applies current auth | Before W2 live | Automated account-switch/logout/restart cases; replay under wrong owner impossible; safe retained-work UX |
| R-02 | Queue cap/permanent error removal can hide rejected work | Before W2 live | Per-item pending/confirmed/rejected recovery with defined retention; no false punch success |
| R-03 | Idle guard has pointer/resume listeners; keyboard-only typing is untested | Before W1 live | Continuous keyboard task stays active; true idle still expires |
| R-04 | Notification polling clears session on generic 403 | Before W1 live | Typed auth/permission errors; no false logout; valid revocation still clears safely |
| R-05 | Flutter lead-import screen is admin-only while normal lead-import backend handlers lack the same explicit role gate | Before W6 | Engineering confirms intended policy, server/route tests match; do not change roles silently |
| R-06 | Asset assignee UI excludes inactive/owner staff, backend loader only checks same-tenant ID | Before W3 | Explicit eligibility policy with matching validation/UI tests |
| R-07 | Employee form org lookup first-200 limit and swallowed lookup errors can hide valid choices | Before W3 | Search/paging or complete bounded contract; failed lookup distinguishable from no options |
| R-08 | IA description calls inbox unified but live social inbox is FB/IG, WA separate | Before W5 design sign-off | Correct navigation/copy and separate real data flows, no invented unified API |
| R-09 | Sample formatting, selection, date, chart and focus issues | Before W0 component adoption | Contract-level tests and approved source amendments from report 05 |
| R-10 | Regenerating payslips replaces storage pointer/deletes prior object; finalized_at changes on reopen/re-finalize | Before W7 | Stable cohort/version selection independent of mutable publication/finalization dates; reopen/regenerate/rollback and historical retrieval tests |
| R-11 | Old gate baseline says four frozen prohibited-source entries; instruction says zero | Before source-governance cutover | Reconciled documented authority/state; no expanded baseline or bypass |
| R-12 | Current deployment approach risks mixed Web entrypoint/assets and old open tabs | Before first live new wave | Versioned release, consistent entrypoint/assets, previous assets retained and old/new-client smoke tests |
| R-13 | API-only or stale client fields (SCIM UI absent; embed allowedDomains rejected; report/payroll stale stubs) | Before affected wave | Actual supported API exposed; no unimplemented controls or promise of unsupported filtering |
| R-14 | Native/provider/financial/external behavior not exercised by static review | Per affected wave | Device/staging/provider sandbox evidence with no unauthorized production mutations |
| R-15 | WhatsApp billing labels delivered messages but cost writer/test still charge first conversation per category/24 hours; overage creates a pending record, not an automatic charge | Before W7 billing copy/sign-off | Product/engineering agree charging unit; ledger, allowance, UI labels and tests reconcile without silently changing historical charges |
| R-16 | Arrears editor permits pending-only edits while backend PATCH has broader acceptance; invoice rendering reads part of seller identity live | Before W7 | Deliberate arrears edit policy and frozen/historical invoice rendering decision, tested against actual states |
| R-17 | Legal scaffold currently infers public/in-app hosting from legacy theme marker | Before W1 boundary pilot/W9 legal cutover | Explicit hosting property; no public nav/footer accidentally appears inside app after scope migration |

Assign named people at kickoff. Proposed responsibility: product owner decides business eligibility/role policy; engineering owns enforcement/lifecycle/deployment; design owns accessible interaction amendment; QA verifies reproducible acceptance. No automatic acceptance merely because time passes.

## 10. Verification plan

**Contract and unit:** exact source token parity; generated output no-diff; formatting boundaries; ID selection; date/time validation; queue/session ownership; permissions, routes and query variants; role refresh and idempotency. Keep meaningful tests rather than snapshots that repeat implementation constants.

**Widget/component:** all relevant states, Light/Dark, overlay focus/restore, scroll ownership, long strings, actual Devanagari, dense data, screen reader labels, touch targets, keyboard shortcuts and theme-boundary crossings. Use synthetic customer/staff data.

**Responsive:** test around 599/600, 899/900 component containers, 904/905, 1239/1240 and 1599/1600 viewport transitions; also 360 phone, 390/412, tablet, desktop and 320 CSS-equivalent reflow/zoom where applicable. Include portrait/landscape, soft keyboard and safe insets. Width alone does not determine input method. Preserve user text scaling up to the agreed accessibility target rather than silently clamp it.

**Accessibility:** WCAG 2.2 AA target, actual foreground/background contrast, focus visibility/order, label/error association, non-color state meaning, reduced motion, screen-reader announcement discipline and accessible chart/table alternatives. Manual inspection covers gradients/alpha/platform views that current render harness cannot prove. W3C target/reflow details and Flutter guidance are linked in report 05.

**Integration:** add dedicated end-to-end coverage for critical journeys; `app/integration_test` was not present at review. Test login/refresh/logout/account switch; offline punch/reconnect; approval lifecycle; lead edit and follow-up; integration callback; recording/upload; asset recovery; payroll draft/recompute/download; report filters/export and security rejection. Use isolated fixtures and approved test accounts. Inspect backend suites before running them: a blanket backend test command may connect to configured services.

**Android:** real lower/mid-tier and recent devices, named OS versions and OEMs. Permission denial/permanent denial, battery restrictions, background/killed app, reboot, native pending stops, call folder selection, office SIM change, notifications and download/open are separate cases. No UI test substitutes for these.

**Web:** supported Chrome/Edge/Firefox/Safari browser builds as agreed, including mobile browsers. Test deep-link refresh, query/hash callbacks, CSP, download popup restrictions, browser Back, zoom, old open tab + new server, stale asset URL and service-worker interaction.

**Performance:** record named device/browser/network/dataset; at least five comparable startup runs and at least 100 repeated interaction samples per measured journey/device for a preliminary p95 comparison. Five observations alone do not establish a meaningful p95. Proposed budget: no more than 10% regression in median startup and p95 representative interaction without a reviewed reason and revised budget; define absolute per-device targets after baseline. Also monitor large list memory, scrolling, route transitions, APK/Web bundle/font size and duplicate repaint/load work. This is a proposed release budget, not an observed benchmark.

**Current evidence:** 32 tests in five focused Flutter suites passed; ten current programme gates passed. This does not certify the new Claude components or all application business flows. Existing contrast exceptions, frame divergence and overflow baselines remain visible rather than becoming automatic new-design exemptions.

## 11. Release and observation

Before each wave: named source version, exact module registry version, evidence packet, issue triage, sanitised metrics, owner and concrete deployment plan. No unresolved critical/high-severity blocker for a core journey or tenant boundary. Lower-severity exceptions need a reason, owner and expiry.

**Web:** keep the documented `flutter build web --release --no-web-resources-cdn` requirement. Use versioned artifacts and a consistent/atomic entrypoint switch with a deployment lock. Retain old hashed assets for old tabs; preserve OAuth callback paths and FCM service worker. An invalid asset URL must return an asset error, not the SPA HTML. Never force-refresh a dirty form or discard an offline queue. Test restore to the previous entrypoint before release.

**Android:** preserve the existing upload key and fail-closed release-signing guard. Never read/regenerate/copy secrets. Internal track → limited staged rollout → wider rollout after evidence. Android users cannot be instantly downgraded by a server rollback; plan compatible server behavior and a forward-fix build with a higher version code. Selective presentation rollback changes the immutable build-time registry and requires a tested new release artifact. Keep compatible old/new implementations until their retirement gate; there is no remote presentation switch.

**Backend/output:** server-rendered pages and documents deploy independently from client registry. Preserve compatibility with old Android/Web clients and callback URLs. Do not select a payslip renderer from `finalized_at` or `published_at`: definalize clears the former, re-finalize resets it, and regeneration resets the latter (`payrollRuns.js:2206,2235`; `payslips.js:147`). Proposed selection is a fixed cutoff on original payroll-run `created_at` (old/null → legacy), whose write-once behavior must be proved across creation/update/import/backfill paths before use; if that invariant is unavailable, approve explicit persisted renderer-version metadata instead. Freeze the chosen cohort contract and same cutoff in prepared rollback renderers. Test pre-cutoff publication → reopen → post-cutoff re-finalize → regenerate → rollback. Preserve historical objects/pointers according to an explicit publication policy; current replacement behavior is a blocker to assuming version archival. Never bulk regenerate historical payslips/invoices as a UI task, and retain required historical renderers.

**External snippets:** newly generated forms get the new design; existing HTML pasted into customer websites does not update itself. Keep old snippet API/config compatibility and provide explicit regeneration/preview instructions. Do not silently overwrite a customer's website.

**Observation:** add release/wave tags and sanitized workflow outcome/duration signals; no raw PII, tokens, recordings or user-entered content in telemetry. Distinguish queued, confirmed, rejected and abandoned. Sentry initialization/sample rate alone is not business-flow instrumentation. No telemetry or no traffic is not evidence of zero defects.

Proposed minimum: seven days per wave after meaningful exposure and fourteen days final stabilization. Low-frequency payroll needs a complete representative test cycle and controlled real read/download evidence; do not force real payroll/payment actions to manufacture traffic. Observation can overlap later wave design, but failed critical signals stop dependent cutover.

**Measurable stop/exit:** any tenant/authorization leak, financial divergence, duplicate irreversible action or lost confirmed work stops the affected rollout immediately. Exit requires zero unresolved critical/high workflow failures; verified outcomes for every supported critical role/platform branch; and proposed pilot exposure of at least 20 completed sessions and 100 relevant routine actions across affected personas/platforms. This minimum is a detection sample, not a statistical reliability guarantee; low-volume cases stay explicitly unverified until representative staging coverage plus controlled non-mutating live checks suffice under the release owner's recorded decision. Never manufacture sends, charges or approvals to reach a count. Missing telemetry prevents a reliability-pass claim.

## 12. Retirement and definition of done

Completion requires all of the following:

- 56 capabilities and all 127 routes/113 page widgets map to a shipped supported design/state packet; aliases and role/platform redirects still work.
- All supported reachable dialogs, sheets, pickers, sub-tabs, query workspaces, empty/error/recovery states and contextual Back paths are migrated. Exclusion requires evidence of unreachability/retirement or an explicit owner-approved scope amendment; an excluded surface cannot be counted as migrated.
- Android/Web, Light/Dark, English/Hindi policy and user-content fallback behave correctly; no AI appearance controls remain.
- Approved source parity and accessibility checks pass on actual components/screens, not just matching two documents.
- Core journeys retain server-enforced permissions, tenant scope, validation, idempotency and calculations; all policy mismatches have a resolved decision.
- Shared component/overlay scopes and native lifecycle are consistent; no temporary adapter survives its expiry without a new explicit decision.
- Source generation, code analysis, relevant unit/widget/integration/backend/native suites and release smoke evidence are recorded.
- Metrics demonstrate real exposure, acceptable reliability/performance and issue closure. Rollback/forward-fix procedure was rehearsed.
- Remove unused UI libraries/fonts/icons only after a transitive dependency audit, including server PDFs, email, native/Web assets and test font loaders. Keep legally/historically required documents and compatible renderers.
- Final owner handover includes component catalogue, source manifests, coverage, test evidence, known accepted limits, release artifacts, maintenance and onboarding instructions.

## 13. Delivery organisation and estimation

Recommended responsibilities: one product/design owner, one design-system/architecture owner, domain Flutter engineering, backend/native engineering for contract fixes, and QA with device access. These are roles, not a claim that named staffing already exists.

Use independent work in parallel: design future waves, build components, prepare fixtures and validate completed waves. Keep token generation, shared shell, session/native lifecycle and one live release coordinated by a single owner. Do not let four agents concurrently alter the same theme/router without ownership boundaries.

At kickoff, estimate Phase 0 and the component/pilot slice first. After W0, publish measured per-template/per-state effort, remaining complex journeys, real QA/device availability and release cadence. A single fixed finish date before that evidence would be speculative. The full backlog and gate order here are ready for that estimate; design/implementation work has not been started by this planning deliverable.

**First executable batch:** freeze source artifacts and worktree baseline; resolve source authority and high-risk policy findings; create the complete token/component contract; implement and verify the isolated W0 pilot. Do not begin by globally replacing theme constants across every existing screen.
