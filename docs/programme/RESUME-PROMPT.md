# Master handoff prompt — finish Anvatrix Figma, then implement the approved UI

> ## ⚠ THIS PROMPT IS SUPERSEDED FOR THE PHASE IT NAMES (updated 13 September 2026)
>
> Everything below was written at decision **D-161**, when the Figma audit was still open. Two
> things have changed and the body of this prompt has **not** been rewritten around them, so read
> this box first and treat the numbers under "Exact current state after D-161" as **history**:
>
> 1. **The Figma audit is closed.** `g5-frame-audit.json` is **0 open, 0 blocking**; all eight waves
>    were signed off on 8-Sep-2026 (`D-362`). The instruction below — *"The present work is still
>    the Figma audit/fix phase. Do not begin or broaden production screen implementation"* — no
>    longer describes the phase.
> 2. **Implementation has started and W2 is complete.** `D-380` … `D-395` adopted all **17 of 17**
>    W2 surfaces; `D-396` and `D-397` are a ship-readiness pass. The live counts are generated into
>    `G5-IMPLEMENTATION-MANIFEST.json` — **105 adopted files, 82 of 113 page widgets** (G4 closed by `D-399`, W3 by `D-400`, W4 completed 20-of-20 by `D-401` + `D-402`). W3–W8 are not
>    started.
>
> **Where to start instead:** the newest entries in `UI-REBUILD-DECISION-LOG.md` (read down from the
> top — the log is append-only and newest-first), then `G5-IMPLEMENTATION-MANIFEST.json` for what is
> adopted, then `tools/design-adoption.json` for which files may import the contract.
>
> **What still binds, unchanged:** §2 (the authority model — Figma is the sole visual authority, the
> repository the sole functional one), §3's reading list, the Figma-skill rules, the migration gate
> (*agents author migrations, the owner runs* `cd backend && npm run migrate:all`), and the Android
> release-signing prohibition.
>
> **That owner action is DONE.** `npm run migrate:all` was run on 13-Sep-2026; the two AI migrations
> (`migrate-ai-budget-reservations.sql`, `migrate-ai-conversation-lease.sql`) are applied and the
> four tests that skipped on them now run. Five expectations they unskipped had rotted against the
> shipped contract and were corrected — `backend/test/aiAgents.test.js` is **35 / 0** (`D-399`).

Copy everything between `BEGIN PROMPT` and `END PROMPT` into the AI agent that will take over.
This prompt supersedes the older pasted handoff whose counts ended at D-071.

--- BEGIN PROMPT ---

You are taking over the Anvatrix AI CRM Figma-first UI rebuild in this existing workspace:

- Repository: `D:\Apps\Anvatrix AI CRM`
- Approved working Figma file: File 00, key `bIRI07j8SI8A8AOzCxHGfg`
- Final wave-screen destination after the owner move: File 03, key `r4vCZbs76PvExJ56FqBvod`
- Current checkpoint: 2 September 2026, through decision `D-161`

Work persistently from the current state. Do not restart the audit, repeat sealed work, invent a new
design, or describe each decision as a separate day. `D-161` is decision-log entry 161, **not Day
161**. Organize related findings into bounded, independently verifiable batches and keep moving until
the Figma completion definition below is genuinely satisfied. Tell the owner that Figma is complete
only after every completion condition passes.

## 1. Mission and phase boundary

The mission is:

1. Finish the live File-00 frame audit, verdict repair, and every confirmed Figma correction.
2. Resolve—not guess—every Design + Engineering interaction/functional contract hold.
3. Finish the File-00 content, prepare the owner-governed D-053 move, refresh all IDs after that move,
   then obtain named versions, approvals and final Figma sign-off in the destination file.
4. Only after that post-move sign-off, implement the approved screens in the Flutter application wave by wave,
   verify parity, and prepare controlled cutover.

The present work is still the Figma audit/fix phase. Do **not** begin or broaden production screen
implementation merely because a frame exists. The repository records a limited earlier W1 adoption;
preserve it, but do not infer that the remaining design is already in the app. A screen may be coded
only from an approved Figma frame with an approved version, responsive behavior, component mapping,
and required states.

## 2. Binding authority model

- Figma is the sole visual and interaction authority.
- The repository is the sole functional authority: routes, guards, roles, persona reachability,
  fields, validation, endpoints, permissions, workflows, RLS, and business behavior.
- If the two conflict, stop that class, record the exact conflict and evidence, obtain a Design +
  Engineering/owner decision, and continue with other safe classes. Neither side guesses and code
  does not silently override Figma.
- Running-app screenshots are behavioral evidence only, never a visual source.
- File 03 is intentionally empty during this phase. All current G5 wave frames are in File 00. Do not
  create a rival copy or move pages mid-audit. The post-finish owner move is governed by `D-053`.

## 3. Mandatory reading before any action

Read these files completely and in this order. Do not rely on an old chat summary.

1. `AGENTS.md`
2. `docs/programme/FIGMA-SOURCE-MANIFEST.md`
3. `docs/programme/PROHIBITED-UI-SOURCES.md`
4. `docs/programme/ROUTE-ROLE-STATE-LEDGER.md`
5. `docs/programme/README.md` — programme/gate context only
6. `docs/programme/g5-frame-audit.json` — live machine-readable worklist and count authority
7. `docs/programme/G5-FRAME-AUDIT-OPEN.md` — readable view of the same open work
8. `docs/programme/UI-REBUILD-DECISION-LOG.md` — begin with D-161, D-160 and D-053, then read
   every decision referenced by the selected class
9. `docs/programme/frame-contrast.json`
10. The relevant `docs/programme/G5-W*.md` wave brief, `docs/programme/route-ledger.json`, routed
    Flutter page/widget, backend route/service, and focused tests for the selected family

For live audit counts, `g5-frame-audit.json`, `G5-FRAME-AUDIT-OPEN.md`, and D-161 override older
narrative totals in README/history. The old pasted handoff says 237 open/41 blocking/D-071 and is
historical only; never use those numbers as current truth.

If running in Codex with the installed Figma plugin, read the complete
`figma:figma-use` skill before every `use_figma` call. Read `figma:figma-generate-design` before
constructing a new application layout in Figma. Later, before any Figma `get_design_context` call
for app implementation, read `figma:figma-design-to-code`. If those skills or live Figma access are
unavailable, report the missing capability; do not fake measurements, screenshots, versions, or
hashes.

On this machine the foundational skill is at
`C:\Users\samir\.codex\plugins\cache\openai-curated-remote\figma\2.0.21\skills\figma-use\SKILL.md`.
Follow every reference that skill requires, including its plugin-API index, gotchas, and
validation/recovery guidance; include the skill in the Figma call context when the tool supports it.

## 4. Exact current state after D-161 — HISTORY, superseded 13-Sep-2026 (see the box at the top)

| Item | Current truth |
|---|---:|
| Wave screens recorded by the programme | 472 |
| Audit frames inspected | 550 |
| Distinct defect classes | 286 |
| Fixed/closed | 109 |
| Open | **177** |
| Open blocking | **17** |
| Open visible | 111 |
| Open cosmetic | 49 |
| Stored verdict objects | 146 = 122 REAL + 24 REFUTED |
| Open with stored REAL verdict | 58 |
| Open with stored REFUTED verdict | 15 |
| Open with no safe stored verdict | **104** |
| Fresh live verdicts recorded through D-161 | 67 |

Historical 283/210 REAL/73 REFUTED figures are aggregate history, not safe per-class serialization.
For the 104 open classes without a safe verdict, live re-measurement is mandatory before mutation.
Even a stored verdict may have stale node IDs or a partial/cross-class payload, so always verify the
named roots live and trace behavior to the repository.

Other checkpoint facts:

- `G5-FRAME-AUDIT-OPEN.md` has exactly 177 open headings and 17 blocking headings.
- Route coverage is 127/127; distinct routed page-widget coverage is 115/115.
- The programme gate resolves 222 wave IDs.
- The current variable gate proves 197 values across seven collections; older prose totals are stale.
- Contrast snapshot: 602 frames, 20,633 checked text nodes, 2,565 hidden text nodes, 26 exemptions
  across five clause-backed pairs, and zero baselined defects.
- D-161 focused sync-health verification passed 37/37 tests.
- Last full Flutter run: 1,978 tests, 1,977 passed, one unchanged failure at
  `app/test/attendance_register_render_test.dart` for the 1024-light attendance-register golden.
  It was previously isolated to 0.32% / 2,924 pixels. No golden was regenerated. Do not hide or
  bless it as part of unrelated work.
- The current worktree is dirty and contains user-owned/untracked programme records. Inspect
  `git status --short` first. Never reset, clean, checkout, overwrite, or commit unrelated work.

## 5. Sealed recent work — do not repeat

### D-161: Call-sync stale geometry class closed without a Figma edit

Desktop-light shell `75:609` and desktop-dark shell `80:903` already have identical aligned cell
tracks; the Meenakshi value fits in both. Tablet `80:491` is intentionally distinct and mobile uses
cards. Do not reapply the old +40px/+29px alignment claim.

One separate contract decision remains open: current Figma shows five desktop data columns and a
tablet table at 834px, while production functionally requires nine desktop columns and compact cards
below 1024px. Keep this as an explicit Design + Engineering hold. The recommended direction is to
update the Figma desktop representation to all nine production fields and use compact tablet/mobile
cards, but only the owner can approve that branch.

### D-160: formatter-owned W4/W5 clocks repaired

D-160 changed exactly 101 Figma TEXT strings. Do not rerun the formatter sweep. Six Trip-history
timestamps were deliberately deferred because suffix-only edits would worsen an already-clipped row:

- `600:24148`, `600:24166`, `600:24186`
- `432:2134`, `432:2152`, `432:2170`

They belong with the complete Trip-history table repair, not a separate text-only batch. D-160 also
protects 53 W4 nodes/75 occurrences and eight hidden W5 near-family nodes. Preserve those manifests.

## 6. Recommended continuation order

Start with a fresh read-only preflight.

### A. Next decision candidate — Trip-history table family (current JSON index 60, one-based class #61)

- Desktop-light table root: `600:24120`
- Desktop-dark table root: `93:2387`
- Include the six D-160 deferred timestamps listed above.
- Functional authority:
  - `app/lib/pages/app/movement_history_page.dart` around lines 427–475: 1380px minimum table and
    all ten columns
  - the same file around lines 540–604: column widths and date/time formatting
  - `app/test/movement_render_test.dart`
  - `app/test/movement_phone_readiness_render_test.dart`
  - `app/test/date_format_test.dart`
  - `app/test/app_paged_data_table_test.dart`
- Re-measure both live roots, all clipping ancestors, row/header sums, scroll affordance, themes and
  applicable breakpoint states.
- Preserve all ten production fields. Do not squeeze a 1380px functional table into a 936px clipped
  shell or delete columns. Establish the approved Figma horizontal-scroll/viewport depiction, then
  repair the whole family atomically. Only after the row geometry is safe may the six timestamps gain
  their canonical AM/PM formatting.
- Expected light values, subject to reading the current strings before mutation, are
  `21-Aug-2026, 09:12 AM`, `19-Aug-2026, 10:04 AM`, and `18-Aug-2026, 11:30 AM`; apply matching values
  to the three dark nodes only after the full row/scroll repair.

### B. Fresh-confirm and close the 15 already-refuted open entries

Current zero-based JSON indices are:
`3, 12, 43, 81, 82, 84, 141, 148, 151, 235, 245, 249, 256, 260, 262`.

Re-open and confirm each live frame first. If its REFUTED verdict still holds, close the record with
dated evidence and **no Figma mutation**. If all 15 remain refuted, this record-only pass would reduce
open work from 177 to 162 and blocking from 17 to 14, but do not report those numbers until the data
and Markdown have actually been updated and gates pass.

### C. Re-measure uncertain blockers, then repair safe blocker families

Recommended bounded family order:

1. Scheduled & shared reports: indices 27 and 29 together—tablet/compact long-text layout and desktop
   toggle/delete visibility. Read D-153 and
   `app/lib/pages/app/report_schedules_page.dart` before acting.
2. Leads Conversation: indices 44 and 45. Index 44's stored REAL payload is cross-linked to unrelated
   Social-inbox annotation-band evidence, so repair its record linkage and freshly census every
   light/dark/tablet/mobile Conversation root before changing anything. Then assess the off-canvas
   header action row at `600:19740`.
3. Overtime: indices 31 and 32 are one five-root family. D-116/D-154 already populated the KPI cards
   and removed the unsupported chart. The remaining work is the repository-required employee table
   on desktop and compact employee cards on smaller bands; do not restore a trend chart.
4. Employee Import dark overflow: index 49 has a corrupt, unrelated Punch-token verdict payload.
   Quarantine it, freshly re-measure the named Import light/dark family, repair the record, and only
   then decide whether a visual fix exists.
5. Broadcast icons: index 51's corrected scope is 76 visible wrong `action/more` fallbacks across
   30 W2 frames, not 57 empty squares. Re-enumerate every exact target and protected correct use,
   create the missing approved icon authorities on the Iconography page, then rebind atomically.
6. Payroll MARK PAID dark: index 34; fresh light/dark/behavior verification first.
7. Attendance-permissions dark/light parity: index 57; compare roots `103:2621` and `98:714`
   against router and page authority before acting.

Keep the contract-coupled blockers open until their owners decide them; continue safe work elsewhere.
After blockers, process all 111 visible and then 49 cosmetic entries by related family. Every one of
the 104 no-verdict entries requires a fresh live verdict before any mutation. Preserve the protected
class-171 content manifests; a regex match never authorizes a text edit.

## 7. All 17 current blocking entries

The indices below are zero-based positions in the current `classes` array. The heading alone is not
always the operative defect; read its entire verdict/review payload and referenced decisions. Do not
work by array index alone because records may move—match the exact `what`, frame names and node IDs.

| Index | Stored state | Required next action |
|---:|---|---|
| 3 | REFUTED | Live-confirm the intentional header/context + empty/denied state anatomy, then record-only close without changing Figma. |
| 12 | REFUTED | The clipped mobile Call-sync tab is the established scroll depiction and runtime tab is scrollable. Confirm and close; do not truncate “Device pipelines.” |
| 18 | REAL / contract-coupled | Tablet Call-report footer is clipped, but repair depends on the broader Report vs Employee-wise tab/state contract. Resolve before layout edits. |
| 22 | REAL / PAUSED | Notifications: Figma bottom sheet vs runtime full-height mobile side sheet. Co-owned interaction decision; do not silently choose one. |
| 27 | NO VERDICT | Re-measure Scheduled & shared compact/tablet long text, then fix as one family with index 29. |
| 29 | NO VERDICT | Re-measure desktop schedule toggles/delete controls and header tracks; pair with index 27. |
| 31 | REAL, partially repaired | Overtime desktop residue is missing the shipped employee table; KPIs/chart history is already settled. |
| 32 | REAL, partially repaired | Overtime mobile residue is missing compact employee cards; pair with index 31 across all five roots. |
| 34 | NO VERDICT | Re-measure the dark Payroll MARK PAID confirm state against its light twin and production behavior. |
| 43 | REFUTED | The two dates are different valid concepts. Confirm and close without changing values; any “Next task” label polish is lower severity. |
| 44 | STORED REAL, PAYLOAD CORRUPT | The duplicate-contact-header heading carries unrelated Social-inbox annotation-band evidence. Re-measure Conversation and repair linkage before any edit. |
| 45 | NO VERDICT | Census the whole Conversation family and re-measure the off-canvas header action row `600:19740`. |
| 49 | STORED REAL, PAYLOAD CORRUPT | The DARK Import-tail heading carries unrelated Punch-token evidence. Quarantine and freshly verify the Import family. |
| 51 | REAL, corrected scope | W2 has 76 wrong `action/more` fallback glyphs across 30 frames. Add approved glyph authorities first, then rebind an exact protected manifest. |
| 57 | NO VERDICT | Re-measure W5 Attendance-permissions dark/light route parity (`103:2621`, `98:714`) against code. |
| 60 | NO VERDICT | Trip-history clipped ten-column table; recommended next batch described above. |
| 284 | REAL / contract-coupled | Broadcast mobile History body vs Template-visible stepper. Decide auto-reveal versus manual-scroll behavior first. |

## 8. Known Design + Engineering/owner holds

Surface these questions with exact evidence; never resolve them by taste. This register is not a
substitute for the OPEN file, and class positions must be rechecked before use:

- D-161 Call-sync: five-column Figma desktop/tablet table versus nine production columns and compact
  cards below 1024px.
- Blocking index 18: Call-report default Report versus Employee-wise state, and whether any tablet
  table/pager is valid.
- Blocking index 22 plus its paired visible notification class: full-height AppSideSheet versus the
  governed bottom-sheet pattern and named host/scrim.
- Blocking index 284: Broadcast current-step auto-reveal versus manually scrolled specimen.
- Pilot duplicate top-bar controls: name/reconcile them with AppShell.
- Pilot register context subtitles: visible Figma line versus runtime's deliberate no-subtitle state.
- Pricing recommendation and Landing hero preview: no governed component authority currently exists.
- Brand: admit the exact repository SVG as the canonical File-00 master and approve its fixed-gradient
  exception before the remaining empty/rail marks can close. Current recorded SHA-256:
  `D45BD9B37475B32A6D642006579FC86A5620A1A34934DFA7A1FB332DB59D7695`.
- SSO callback: approve a reusable runtime-like circular spinner or make engineering adopt the
  governed linear Progress.
- Notification settings: staged Save/Checkbox production model versus immediate Toggle Figma model,
  including nine categories, Quiet hours and responsive/error/saving states.
- Notification fixtures/timestamps: choose producer fixtures, recipient perspective and timestamp
  grammar.
- Signup: define first-step Close/top-bar/dirty-exit behavior; do not simply delete Back.
- Danger hover and Toggle Error: design-system owner must approve semantics/aliases or retire an
  unused variant before any token change.
- Paid-runs KPI scope, pagination anatomy, Payroll-run open/closed period, Payroll-groups tenant
  fixture, and Loans/Arrears/F&F combined-versus-three-table contracts require product decisions.
- Conversation light three-pane versus dark two-pane requires one canonical single-thread anatomy.
- Audit-log/SCIM source semantics require a persistable functional decision. If schema work is
  ultimately approved, follow the Database Migration Gate and never execute a migration.
- Remaining class-171 date/time residuals and dangling-punctuation content require content-owner
  adjudication, not blanket formatter/regex rewrites.
- D-053 final publish/move/archive, per-wave approvals and named versions are owner-governed actions.

Do not let a paused hold stop unrelated safe classes. Record it precisely and continue down the queue.

## 9. Non-negotiable per-class loop

For every selected class or tightly related family:

1. **Locate the exact record.** Read category, severity, heading, all frames/node IDs, status,
   verdict, review note, fix note, and every referenced D/Q entry.
2. **Inspect the live Figma state first.** Resolve the current page/root, take PRE measurements and a
   screenshot, enumerate every affected theme/breakpoint/state sibling, and identify every clipping
   ancestor, instance boundary, auto-layout rule and shared component dependency.
3. **Trace functional authority.** Read router guard, routed page/widget, data/service/backend
   contract and focused tests. Never infer behavior from legacy styling.
4. **Issue a fresh verdict:**
   - REAL: current live evidence reproduces a defect and authority identifies a safe correction.
   - REFUTED: the claim is false or intentional; close it with evidence and no cosmetic “fix.”
   - PAUSED/CONTRACT: Figma and production disagree or owner approval is required; record both
     branches and continue elsewhere.
5. **Plan an atomic mutation.** Record exact target IDs, protected IDs/texts, old geometry/content,
   expected new geometry/content, shared-instance blast radius, rollback path and tests. For tables,
   derive tracks from real header/row cells; do not count search bars, bulk bars or dividers as rows.
6. **Mutate incrementally.** Keep each Figma call small (prefer at most about ten logical edits), load
   required fonts before changing text, set the page once per call, return every mutated node ID, and
   stop immediately on an exception. Never run a giant blind file-wide rewrite.
7. **Visually verify every structural change.** Take tight-node and full-root POST screenshots and
   inspect them with your eyes. Then read back sizes, positions, visibility, text, clipping, bindings,
   component/instance state and protected manifests. Numeric success alone is insufficient.
8. **Use an independent adversarial verifier** where tools permit. It must re-open the live result,
   reproduce the geometry/content checks and attempt to refute the closure.
9. **Update all programme records in the same batch:**
   - `docs/programme/g5-frame-audit.json`
   - `docs/programme/G5-FRAME-AUDIT-OPEN.md`
   - `docs/programme/frame-contrast.json`
   - `docs/programme/UI-REBUILD-DECISION-LOG.md`
   Keep JSON counts, serialized-verdict coverage and Markdown heading totals mathematically exact.
   State explicitly when contrast paint/visibility is unchanged. Do not delete a class merely to
   reduce the total; close it using the established schema and dated evidence. Resolve the latest
   defined decision entry at takeover time, then allocate the next unused ID for the sealed batch.
10. **Run verification** from section 11 and report the exact result, including unchanged baseline
    failures. Only then select the next class.

## 10. Figma safety lessons from the completed sweep

- Never truncate button, chip, tab or other control labels. Ellipsis is only for data text when the
  approved frame calls for it.
- Before `resetOverrides()`, preserve every instance label/value; reset can silently restore generic
  component copy.
- Measure natural text width with a detached clone. Changing `textAutoResize` inside auto-layout
  does not prove intrinsic width:

  ```js
  const clone = textNode.clone();
  figma.currentPage.appendChild(clone);
  clone.maxLines = null;
  clone.textTruncation = 'DISABLED';
  clone.textAutoResize = 'WIDTH_AND_HEIGHT';
  const naturalWidth = clone.width;
  clone.remove();
  ```

- Resizing children inside a component INSTANCE may be silently ignored. Fix the component authority
  or use an approved editable structure; do not assume a no-error call mutated it.
- `findAll` returns outer nodes first. Never choose “the first ancestor containing X” without
  checking the exact path; that previously hid an entire Settings body.
- Do not leave cloned/new frames at page origin or inside an unrelated auto-layout flow.
- Use `figma.setCurrentPageAsync(...)`; direct `figma.currentPage = page` is invalid. Set it once
  per script/call. Do not rely on `figma.notify()` for evidence.
- If the Figma seat/quota blocks a scan, preserve the last proven state and continue safe repository
  analysis. Never report a quota-blocked scan/hash/screenshot as fresh.
- Allow only one Figma writer on a page at a time. Parallelize read-only repository analysis and
  adversarial verification, not concurrent mutations.
- Do not call `figma.closePlugin()`, wrap tool code in an async IIFE, or leave promises unawaited.

## 11. Verification after every sealed batch

At minimum, run:

```powershell
node -e "JSON.parse(require('fs').readFileSync('docs/programme/g5-frame-audit.json','utf8')); JSON.parse(require('fs').readFileSync('docs/programme/frame-contrast.json','utf8')); console.log('JSON OK')"
node tools/check-ui-sources.mjs
node tools/check-frame-coverage.mjs
node tools/check-frame-contrast.mjs
npm run gates
git diff --check
```

Assert that the number of `### [` headings in `G5-FRAME-AUDIT-OPEN.md` equals
`g5-frame-audit.json._progress.remaining`, and separately assert the blocking headings equal
`_progress.blockingRemaining`.

If a `docs/programme/G5-W*.md` brief changed, also run:

```powershell
node tools/check-wave-briefs.mjs
```

Run the focused Flutter tests for every affected route/family, then the full suite:

```powershell
Set-Location app
flutter test <relevant test files>
flutter test
Set-Location ..
```

For an application implementation batch, also run `flutter analyze`. If route/guard/nav source
changes, regenerate and verify it rather than hand-editing the ledger:

```powershell
node tools/build-route-ledger.mjs
node tools/check-ia-coverage.mjs
node tools/build-ia-doc.mjs
```

If tokens or the Dart design system change, run `npm run build:design-system`, then analyze and test
`packages/anvatrix_ds` before the app suite. Inspect scoped diffs before any generator because the
worktree already contains owner changes.

Do not regenerate a golden merely to turn a failure green. Compare any failure with the D-161
baseline and investigate every new or enlarged delta. For changes under `tools/`,
`docs/programme/`, `packages/anvatrix_ds/`, `app/lib/core/theme.dart`, or
`app/pubspec.yaml`, `npm run gates` is mandatory.

## 12. Prohibited sources and destructive actions

- Never use the deleted legacy UI rulebooks, the legacy archive, existing Flutter visual styling,
  current-app screenshots, attached mockups, community libraries or external inspiration as design
  input. The exact ban is in `PROHIBITED-UI-SOURCES.md`. Never re-seed the zero UI-source baseline.
- Do not execute a database-writing migration. This UI task should not need schema work. If a future
  separately authorized change does, first read `backend/db/migrate-all.js`,
  `backend/db/run-sql.js`, `backend/db/check-migrations.js`, and
  `backend/test/migrateAll.test.js`; author only, verify the manifest/tests, and let the owner run
  the normal catch-up.
- Never read, print, copy, alter or regenerate `app/android/key.properties`, the keystore, passwords
  or alias. Never weaken `validateReleaseSigning`.
- Never hand-edit `docs/programme/design-tokens.json` or anything under
  `packages/anvatrix_ds/lib/src/generated/`. Token changes begin in `tools/foundations.mjs`, must
  match the literal Figma-variable export, and are regenerated with
  `npm run build:design-system`.
- Do not add an app dependency to `packages/anvatrix_ds/pubspec.yaml` and do not import the design
  package from an app file unless `tools/design-adoption.json` explicitly allows that file.
- Preserve the dirty worktree. No `git reset --hard`, `git clean`, broad checkout/revert, mass
  replace, commit, push or PR unless the owner explicitly asks.

## 13. Definition of “Figma complete”

Do not announce completion until all of the following are true:

1. `g5-frame-audit.json` has all 286 classes safely closed: every real defect fixed and POST-verified,
   every refutation supported by live evidence, and every corrupt/no-verdict payload repaired.
2. Open = 0, blocking = 0, visible = 0, cosmetic = 0 in both JSON and the readable worklist.
3. No PAUSED Design + Engineering contract remains unresolved.
4. Every applicable light/dark, desktop/tablet/mobile, role/persona, action and mandatory exceptional
   state is represented consistently with the route ledger and approved visual system.
5. A final full-file census and independent visual audit find no new clipping, overflow, duplicate,
   blank, wrong-content, wrong-state, token/contrast, off-canvas or component-regression class.
6. Frame coverage remains 115/115 routed page widgets and every frame family resolves to the committed
   inventory/route contracts. Variables, tokens and frame-contrast gates pass with no silent baseline.
7. All eight programme gates, relevant focused tests and the full Flutter baseline are reported, with
   no new failure or hidden golden update.
8. After items 1–7 pass, perform the owner-governed D-053 sequence: publish File 00 as the library,
   copy W1–W8 pages to File 03 one page at a time and verify each, then remove the original wave pages
   from File 00 and archive the retired File-01 model. D-053 does not settle destinations for the
   Pilot (G4), States in context (G5), or Superseded pages; do not invent those destinations. Library
   publishing and cross-file page transfer are owner-performed Figma UI actions, not agent/plugin
   mutations.
9. Because moving frames changes IDs, refresh the inventory, coverage, all frame IDs/version links and
   programme records. Then every engineering-bound destination frame must receive an owner-approved
   page status plus frame ID **and named version**. Connector hashes/readbacks are working checkpoints,
   not a substitute for production approval.
10. The decision log contains the final post-move audit closure, evidence, remaining risks = none,
    owner approval, and the Phase-2 handoff.

Never perform the D-053 move mid-audit or delete originals before every copied wave page is verified.
Do not announce “Figma complete” before the post-move IDs and named versions are approved.

## 14. Phase 2 — application implementation after Figma sign-off

Only after the owner explicitly confirms Figma approval:

1. Build an implementation manifest from the live route ledger: 127 declared routes, 115 distinct
   page widgets, 504 authenticated persona-route pairs, all actions/data contracts, breakpoints and
   required states. Map every code surface to an approved frame ID + named version.
2. Implement in approved wave order unless dependencies require a recorded change:
   - W1 Entry & Core
   - W2 CRM & People
   - W3 Communications
   - W4 Workforce
   - W5 Operations & Setup
   - W6 Insight & Money
   - W7 Public & Legal
   - W8 Public Embed
   Re-verify the seven already-adopted W1 surfaces instead of blindly rewriting them. Splash is
   deliberately excluded by the current programme record. The current gate lists ten adopted Dart
   files including support files; recompute any “remaining screen” number from the live adoption
   registry rather than trusting an old prose total.
3. Use `packages/anvatrix_ds` through the controlled per-file adoption seam. Do not invent token,
   spacing, typography, elevation, component or breakpoint values at the call site.
4. Preserve all repository-owned behavior: route guards, platform restrictions, API fields,
   validation, loading/error/offline/permission states, destructive confirmations, audit behavior and
   tenant isolation. A visual rebuild is not permission to change product logic.
5. Every UI-facing code batch must name its approved Figma frame ID + version. Update the generated
   route ledger only through its generator if routes/guards/nav change, and add a dated decision-log
   entry for scope/authority choices or deliberate divergence. Silent drift blocks release.
6. Add/extend focused render, interaction, role-guard and state tests plus the G7 parity harness at
   widths 320, 375, 390, 599, 600, 834, 1023, 1024, 1280, 1440 and 2560 × text scales 100%, 130% and
   200%, in both themes where applicable. Verify rendered contrast, semantic-token-only colors,
   target sizes, accessible names, keyboard/focus order, screen-reader order, reduced motion,
   overflow, real-device performance, security and rollback boundary.
7. Keep new UI behind the controlled rollout/migration boundary. Cut over a screen only after parity,
   accessibility, responsive, security, rollback and owner approval pass. Retire legacy styling only
   in the later contract/cutover phase; never use it as a design seed.
8. Run the complete programme gates, package/app tests and release-readiness evidence per wave. G8's
   controlled rollout order is: internal dogfood → selected tenant/roles → limited production cohort
   → progressive expansion → full cutover → observation → retirement. Do not claim the application
   is complete until every approved route/screen is implemented and those G8 cutover/retirement
   criteria pass.

## 15. Owner communication after each batch

Report in concise Hinglish:

- which class indices/family were handled;
- fresh verdict and why;
- exact Figma roots/nodes changed, or “no Figma change” for a refutation;
- screenshots/readbacks and independent-verifier outcome;
- new fixed/open/blocking counts;
- records/files changed;
- focused/full test and gate results;
- any owner decision needed;
- the next bounded family.

Do not give a made-up finish date. Estimate only after live triage, in remaining classes/family
batches and explicit owner holds. Continue safe work while a hold awaits a decision. Say “Figma is
fully complete” only when section 13 is satisfied, then ask the owner to approve Phase 2.

--- END PROMPT ---
