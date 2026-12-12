# Anvatrix AI CRM — Figma-First UI Rebuild Programme

The governed home of the presentation-layer rebuild. **Figma is the sole visual and
interaction authority; this repository is the sole functional authority.**

Programme source of record:
[`docs/Anvatrix_AI_CRM_Figma_First_Full_UI_Rebuild_Plan.docx`](../Anvatrix_AI_CRM_Figma_First_Full_UI_Rebuild_Plan.docx)
— APPROVED EXECUTION BASELINE, 28 August 2026.

## Read these before any UI work

| Document | What it settles |
|---|---|
| [FIGMA-SOURCE-MANIFEST.md](FIGMA-SOURCE-MANIFEST.md) | The six approved Figma files, page-status contract, handoff standard, traceability rules |
| [PROHIBITED-UI-SOURCES.md](PROHIBITED-UI-SOURCES.md) | What may never be a design source, and the automated gate that enforces it |
| [ROUTE-ROLE-STATE-LEDGER.md](ROUTE-ROLE-STATE-LEDGER.md) | Every route × persona × guard × data contract × required state (generated) |
| [UI-REBUILD-DECISION-LOG.md](UI-REBUILD-DECISION-LOG.md) | Dated decisions, open questions and their owners |
| [BASELINE-REPORT.md](BASELINE-REPORT.md) | The measured, reproducible starting point and what is not yet trusted |
| [G2-IA-AND-NAVIGATION.md](G2-IA-AND-NAVIGATION.md) | The fresh capability map, role journeys, shell model, deep-link and responsive contracts |
| [G3-DESIGN-SYSTEM.md](G3-DESIGN-SYSTEM.md) | Foundations, semantic tokens, contrast evidence, type scale, breakpoints, component library |
| [G4-PILOT.md](G4-PILOT.md) | The representative pilot screens, what they prove, and the technical spike findings |
| [G5-W1-ENTRY-AND-CORE.md](G5-W1-ENTRY-AND-CORE.md) | Wave 1 slice brief: routes, functional contract, design decisions, what remains |
| [G5-W2-CRM-AND-PEOPLE.md](G5-W2-CRM-AND-PEOPLE.md) | Wave 2 slice brief: Work and Team zones, the defects visual review caught |
| [G5-W3-COMMUNICATIONS.md](G5-W3-COMMUNICATIONS.md) | Wave 3 slice brief: platform-conditional destinations and the metrics-table gap |
| [G5-W4-WORKFORCE.md](G5-W4-WORKFORCE.md) | Wave 4 slice brief: the punch state machine, two-tier corrections, and approving from a phone |
| [G5-W5-OPERATIONS-AND-SETUP.md](G5-W5-OPERATIONS-AND-SETUP.md) | Wave 5 slice brief: the Setup zone, and the screens where one person changes what is true for everyone |
| [G5-W6-INSIGHT-AND-MONEY.md](G5-W6-INSIGHT-AND-MONEY.md) | Wave 6 slice brief: irreversible money actions and reports that are read as verdicts |
| [G5-W7-PUBLIC-AND-LEGAL.md](G5-W7-PUBLIC-AND-LEGAL.md) | Wave 7 slice brief: the marketing landing and the five legal pages, including the DPDP §10.11 Hindi toggle |
| [G5-W8-PUBLIC-EMBED.md](G5-W8-PUBLIC-EMBED.md) | Wave 8 slice brief: the login-less shared report, and why its two declared token states are one screen |
| [G7-PARITY-AND-QUALITY.md](G7-PARITY-AND-QUALITY.md) | The G7 harness: what it checks, what it deliberately does not, and what it found |
| [G6-DART-DESIGN-SYSTEM.md](G6-DART-DESIGN-SYSTEM.md) | The generated Dart design system, what it refuses to invent, and why it consumes nothing yet |
| [figma-variables.json](figma-variables.json) | Literal export of the design file’s 192 variables — the root of trust that `check-figma-variables` diffs `foundations.mjs` against |

Machine-readable: [`route-ledger.json`](route-ledger.json) · IA model: [`../../tools/ia-model.json`](../../tools/ia-model.json) · token contract: [`design-tokens.json`](design-tokens.json) ·
frozen scan baseline: [`../../tools/ui-sources-baseline.json`](../../tools/ui-sources-baseline.json)

## Gates

| Gate | Purpose | Status |
|---|---|---|
| **G0** — Decision / source lock | Figma ownership, file model, decision log, repository-governance replacement | **APPROVED** 28 Aug 2026 (`D-006`) |
| **G1** — Functional inventory | Route × role × data × action × state ledger; backend/test baseline | **APPROVED** 28 Aug 2026 (`D-006`) — forecast lock still blocked on `Q-004` |
| **G2** — Fresh IA / navigation | New IA, shell and principal journeys | **APPROVED** 28 Aug 2026 (`D-007`) — [G2-IA-AND-NAVIGATION.md](G2-IA-AND-NAVIGATION.md); `Q-005` closed by `D-008`, CRM boundary gated |
| **G3** — Figma design system | Foundations, tokens, components, usage rules | **APPROVED** 28 Aug 2026 (`D-007`) — [G3-DESIGN-SYSTEM.md](G3-DESIGN-SYSTEM.md); **39 component families**, **192 Figma variables** in 6 collections, **100/100** contrast, 37 icons *(as approved; since amended — see `D-042` for the Overlay collection and `D-048` for `action/success/*` and the `action/view` glyph: the file now holds **196 variables** in **7 collections**, **114/114** contrast pairs and **57 icons** *(38 at approval; `nav/departments` and `nav/designations` added 7-Sep-2026, `D-355`)*)*. `Q-007` is answered (`D-017`): the brand hue is `#3D5AFE`, the one the product ships |
| **G4** — Representative pilot | Dashboard, dense data screen, form/detail flow | **APPROVED** 28 Aug 2026 (`D-007`) — [G4-PILOT.md](G4-PILOT.md); 13 screens, 2 prototype flows |
| **G5** — Screen-wave ready | Approved frames, specs and acceptance brief per wave | **EIGHT WAVES DRAWN — 472 screens. ALL EIGHT ARE NOW RECONCILED against the code.** Two passes were run over every wave. The first compared the frames to the repository and found **496 structural divergences** — W1 17 (`D-029`), W2 89 (`D-039`), W3 39 (`D-042`), W4 132 · W5 113 · W6 104 (`D-044`), W7 2 (`D-045`), W8 0. The second read every SENTENCE on every frame and checked it against the code, then had a separate agent try to disprove each one that passed: **123 claims checked, 64 were wrong** (`D-049`, `D-052`). The pattern held across all eight waves — the false sentence was almost always the reassuring one. **Three findings were not design defects at all** and are logged for the owner: a payslip that does not add up (`Q-015`, since fixed), logout that does not end other sessions (`Q-017`, diagnosis corrected in `D-070` — the revocation is erased by the next refresh), and screens with no frame anywhere (`Q-018`, **closed 30-Aug-2026**: the hand walk said ten, the machine count said **29 of 115 page widgets**, and all 29 are now drawn behind a gate — `D-059`). The largest single repair was structural: **52 Tablet 834 frames drew a desktop rail the router cannot produce at that width** (`D-051`). W1 (37) · W2 (102) · W3 (24) · W4 (83) · W5 (114) · W6 (85) · W7 (17) · W8 (10) — [W1](G5-W1-ENTRY-AND-CORE.md) · [W2](G5-W2-CRM-AND-PEOPLE.md) · [W3](G5-W3-COMMUNICATIONS.md) · [W4](G5-W4-WORKFORCE.md) · [W5](G5-W5-OPERATIONS-AND-SETUP.md) · [W6](G5-W6-INSIGHT-AND-MONEY.md) · [W7](G5-W7-PUBLIC-AND-LEGAL.md) · [W8](G5-W8-PUBLIC-EMBED.md). W7 and W8 were added 28-Aug-2026 when `Q-002` and `Q-003` were answered (`D-020`, `D-025`): both families were in the route ledger and in no wave. Every declared state now has a home — **30 of 30**, drawn in context on the **States in context (G5)** page (`D-015`). Per-wave state, **all eight closed 30-Aug-2026**: **W1 reconciled + adopted** · **W3 reconciled, clean** · **W2 — all 53 redraw items verified applied by re-reading the frames** ([`w2-redraw-spec.json`](w2-redraw-spec.json)) · **W4/W5/W6 — all 157 structural items closed, four of them refuted against the code or the approved IA** ([`w456-fix-plan.json`](w456-fix-plan.json), `D-065`) · **W7/W8 reconciled**. Three cross-cutting visual defects the owner caught were fixed file-wide in the same pass: table rows with no horizontal padding (`D-062`), side-by-side cells that did not share a height and toolbars aligned on the wrong edge (`D-063`), and stacked cards that did not share one content edge (`D-064`). The lesson stands, from `D-044`: "design-complete" was never a statement about correctness, because no wave was reconciled before being called complete. A wave is ready when its divergences are resolved, not when its frames are drawn. **SIGNED OFF — ALL EIGHT WAVES (8-Sep-2026, `D-362`)**. W1 (37) · W2 (102) · W3 (24) · W4 (83) · W5 (114) · W6 (85) · W7 (17) · W8 (10) = **472 screens approved**. Seven were signed off on 7-Sep (`D-358`); **W7 was held** for an in-shell legal rail that drew a collapsed zone-only nav at desktop 1280 where the app renders the full AppShell with `activeNav: settings`. Repaired in `D-358` and approved 8-Sep. **G5 is complete; G6 implementation is unblocked** |
| **G6** — Vertical implementation | New UI behind a controlled rollout boundary | **G6-A SHIPPED** 28 Aug 2026 (`D-011`) — [G6-DART-DESIGN-SYSTEM.md](G6-DART-DESIGN-SYSTEM.md); `packages/anvatrix_ds` generated from the token contract, wired through one theme seam, G6-B (component sub-themes) **done** — measured off the Figma component set, applied per-subtree by `AnvTheme`, never globally. `D-012` closes the last unguarded hop: the Figma variable export is committed and diffed by a gate. CI added (`.github/workflows/gates.yml`). **W1 is fully adopted**: **seven** surfaces build from the contract — `/embed/:token` (`D-027`), `/login` (`D-030`), `/sso/callback` (`D-032`), the notifications panel (`D-033`), `/app/onboarding` (`D-034`), `/signup/wizard` (`D-036`) and `/app/settings` (`D-037`). `/splash` is deliberately excluded (`D-032`). The **component-adoption track** opened with `anv_form.dart` — `AnvField`, `AnvSelect`, `AnvSection` — which is how form-heavy screens move without restyling the 87 files that share `AppButton`. All five have few or no shared form controls, which is not a coincidence: `D-035` found that every form-heavy screen is blocked on the shared widget library (`AppButton` alone is imported by **87** files), so those move on a **component-adoption track** rather than one screen at a time. `/embed/:token` was first — chosen because it is 53 lines, outside the shell, unreachable by any signed-in user, and was the product's worst screen (five raw hexes, one layout at every width, a forced white background that denied it dark mode). The other **330** screens were barred pending per-wave G5 sign-off; **that gate was passed on 8-Sep-2026 (`D-362`)** and implementation is open, wave by wave. **W2 IS NOW COMPLETE — 17 of 17 surfaces (`D-380` … `D-395`, 12-Sep-2026)**: Lead inbox, Customer 360, Employees, Sales overview, Pipeline, Tasks, Branches, Departments, Designations, Branch detail/form, Lead form, Consent, Broadcasts, Conversation and Social inbox. Nine new contract groups and seven new components came with it — `AnvPagedTable`, `AnvRecordCard`, `AnvEmployeeCard`, `AnvStatTile`, `AnvLeadCard`, `AnvTaskItem`, `AnvWindowTabs` — and six screens left `AppPagedDataTable` behind. The live count is in [`G5-IMPLEMENTATION-MANIFEST.json`](G5-IMPLEMENTATION-MANIFEST.json), which is generated: **105 adopted files, 82 of 113 page widgets — W2 17/17, W3 4/4 (`D-400`), **W4 20/20** (`D-401` + `D-402`), G4 2/2 (`D-399`), W8 1/1, W1 5/6 (`SplashPage` is deliberately excluded, `D-032`), W5–W7 0**. A ship-readiness audit on 12-Sep (`D-397`, 101 agents, 31 findings, 4 confirmed) then found and fixed a **blocker** — `AnvPagedTable` had no vertical viewport, so rows past the fold were unreachable on every screen that mounts it in an `Expanded` — and eight column funnels that opened a menu with nothing to type in. W3–W8 are not started |
| **G7** — Parity / quality | Functional, security, a11y, responsive, performance | **HARNESS BUILT** 28 Aug 2026 (`D-028`) — [G7-PARITY-AND-QUALITY.md](G7-PARITY-AND-QUALITY.md); `app/test/support/g7_harness.dart` checks reflow at **11 widths** × 3 text scales, SC 1.4.3 contrast on every **rendered** string against the surface actually behind it, contract-token-only colours, and security properties. **17 checks green** on `/embed/:token`, **12** on `/login`, **9** on `/sso/callback` and **7** on the notifications panel. It found a real defect on its first run: the card layout overflowed at **320px**, the band's own lower edge, which no frame was drawn at. Cannot extend past one screen until adoption does |
| G8 — Cutover / retirement | Production migration, observation, legacy removal | Not started |

**HARD RULE:** production screen implementation does not start until **G0–G4 are
approved**. A screen does not enter implementation until its Figma frames, responsive
behavior, component mapping and required states are approved; it does not replace legacy
UI until parity and rollback gates pass.

## Standing execution limits

- Agents author and verify migration files; **agents never execute a DB-writing migration.** The owner runs `cd backend && npm run migrate:all` after review.
- Android release signing configuration and secrets are never read, changed or regenerated.

## Commands

```bash
node tools/build-route-ledger.mjs && node tools/check-ia-coverage.mjs && node tools/build-ia-doc.mjs
```

```bash
node tools/check-contrast.mjs && node tools/build-design-system-doc.mjs
```

```bash
cd backend && npm run check:ui-sources
```
