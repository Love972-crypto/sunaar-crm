# Approved Figma Source Manifest

**Status:** binding from 28 August 2026 (decision `D-003`).
**Authority:** Figma is the **sole visual and interaction source of truth** for the
Anvatrix AI CRM presentation layer. The repository is the sole **functional**
authority. Nothing outside this manifest may be used as a design source — see
`PROHIBITED-UI-SOURCES.md`.

## 1. Workspace

| Field | Value |
|---|---|
| Plan | `team::1596463258715196026` — "Vipin Panchal's team" |
| Tier | Figma **Professional (pro)** |
| Account of record | Vipin Panchal · admin@anvatrix.org · Full seat |
| Created | 28 August 2026 (G0) |
| Location | Plan drafts. **Action required:** move all six files into a dedicated `Anvatrix AI CRM — UI Rebuild` project so team access, not personal drafts, governs them. |

## 2. The six governed files

Frame/version IDs quoted in any brief, prompt, PR, comment or test **must** come
from one of these files. A frame in any other file is not a design source.

| # | File | Key | URL | Editor | Purpose | Governance |
|---|---|---|---|---|---|---|
| 00 | Anvatrix AI CRM — 00 Foundations | `bIRI07j8SI8A8AOzCxHGfg` | https://www.figma.com/design/bIRI07j8SI8A8AOzCxHGfg | design | Color, typography, spacing, grids, breakpoints, elevation, icon and motion rules | Design-system lead; approved changes only |
| 01 | Anvatrix AI CRM — 01 Component Library | `Ezs4xbUhUQCmCXLKTP7YG8` | https://www.figma.com/design/Ezs4xbUhUQCmCXLKTP7YG8 | design | Reusable primitives, patterns, variants, states, documentation | Published versions; changelog + deprecation rules |
| 02 | Anvatrix AI CRM — 02 IA & Journeys | `hLYY4d3iit2GGf5CUC2DC5` | https://www.figma.com/board/hLYY4d3iit2GGf5CUC2DC5 | **FigJam** | Navigation models, sitemap, flows, role-specific paths | Product-owner sign-off before screen scale-up |
| 03 | Anvatrix AI CRM — 03 Product Screens | `r4vCZbs76PvExJ56FqBvod` | https://www.figma.com/design/r4vCZbs76PvExJ56FqBvod | design | Wave-organized frames for desktop, tablet, mobile | Page status: draft → review → approved → implemented → verified |
| 04 | Anvatrix AI CRM — 04 Prototypes & Handoff | `6GLmca5zKXtYucAnRNgZiO` | https://www.figma.com/design/6GLmca5zKXtYucAnRNgZiO | design | Critical interactions, transition rules, annotations, engineering specs | Frame/version IDs locked in delivery briefs |
| 99 | Anvatrix AI CRM — 99 Archive | `3AQox4XoQbfeeuNGaaARzI` | https://www.figma.com/design/3AQox4XoQbfeeuNGaaARzI | design | Rejected or superseded new-design exploration | Never used for implementation without re-approval |

> **Fixed 28-Aug-2026.** File 04 had been created with the literal name
> `Anvatrix AI CRM — 04 Prototypes &amp; Handoff` — an HTML escape that reached the title.
> The Plugin API cannot rename a document (`set_name: Setting the document name is currently
> not supported`), so the owner renamed it by hand in the Figma UI.
>
> **Not independently verified.** `figma.root.name` returns `"Document"` rather than the
> file's real title, so the rename cannot be confirmed from a plugin. The file key
> `6GLmca5zKXtYucAnRNgZiO` is correct and unchanged, and its pages are the expected
> skeleton, so this is the right file — but the title itself is taken on the owner's word.

## 3. Page skeleton created at G0

`figma.createPage()` is unavailable in FigJam, so file 02 keeps its single board.

| File | Pages |
|---|---|
| 00 Foundations | README & Status · Color · Typography · Spacing & Grid · Breakpoints · Elevation · Iconography · Motion · **Components (pilot) — moves to file 01 on library publish** · **Pilot (G4)** · **W1 — Entry & Core · W2 — CRM & People · W3 — Communications · W4 — Workforce · W5 — Operations & Setup · W6 — Insight & Money · W7 — Public & legal · W8 — Public embed · States in context (G5) · Superseded — DO NOT IMPLEMENT** |
| 01 Component Library | README & Status · Inputs · Actions · Navigation · Data Display · Overlays · States · Changelog |
| 02 IA & Journeys | *(single FigJam board — "Capability map")* · **G2 review candidate**: 55 capability cards in 8 zone sections, plus the `Q-005` and `Q-006` decision callouts. Generated from `tools/ia-model.json`; regenerate the source of truth with `node tools/build-ia-doc.mjs`. |
| 03 Product Screens | README & Status · Pilot · W1 Entry & Core · W2 CRM & People · W3 Communications · W4 Workforce · W5 Operations · W6 Finance, Reporting & Admin — **all ten pages exist and all ten are EMPTY** (see the warning below) |
| 04 Prototypes & Handoff | README & Status · Principal Journeys · Exceptional States · Engineering Specs |
| 99 Archive | README & Status · Superseded Explorations · Rejected |

The 03 wave pages mirror approved-baseline §09. They are **planning containers**, not a
claim that any route may be skipped — the definitive wave list comes from G1's
`ROUTE-ROLE-STATE-LEDGER.md`.

> ### ⚠ Every G5 wave frame lives in file **00**, not file 03 (found 29-Aug-2026, `D-042`)
>
> G0 planned the wave pages into file 03. In practice every wave page was created in
> **file 00 `bIRI07j8SI8A8AOzCxHGfg`** and every one of the 340 screens was drawn there.
> File 03 `r4vCZbs76PvExJ56FqBvod` has the ten pages from the G0 skeleton and **nothing on
> any of them** — `get_metadata` reports each canvas as 0×0, and a plugin probe confirmed
> the pages accept and report a node, so the emptiness is real and not a stale read.
>
> **The wave briefs were right all along.** All eight name `bIRI07j8SI8A8AOzCxHGfg` in their
> header, and always have. This table was the only document that said otherwise, and it was
> believed over them. It surfaced when a reconciliation fix opened file 03 by this table's key
> and found an empty page.
>
> **File 00 is where the frames are, and this manifest now says so.** They are NOT being
> moved: every frame ID recorded in this programme is a file-00 ID, and moving 340 screens
> would invalidate all of them for no design gain. What must not happen is a second home —
> file 03 stays empty rather than accumulating a rival copy.
>
> **DECIDED 30-Aug-2026 (`D-053`).** File 03 is the destination and file **01 is retired**;
> file 00 becomes the single published library (foundations + variables + icons +
> components). Splitting the components into 01 would mean a Swap Library pass over all 378
> frames for no functional gain — a consumer cannot tell which file its library is. Screens
> DO move out, so the library file stays small and the screens can carry their own review
> status. The move happens in ONE pass **after** the frames are finished; moving mid-rebuild
> unlinks instances while frames are still being edited. The three owner steps — publish 00,
> paste each wave page into 03, then delete from 00 — are written out in `D-053`.

## 3b. G3 state (28 Aug 2026)

**File 00** holds **193 variables** in 7 collections — `Primitives` (45), `Semantic` (65,
Light + Dark — 47 semantic aliases plus the 18-step chart palette), `Scale` (22), `Type` (39),
`Breakpoint` (12), `Motion` (9), `Overlay` (1, Light + Dark) — plus rendered specimens on the
Color page. Exported from the file on 29-Aug-2026 into `figma-variables.json` and diffed
against `foundations.mjs` by `node tools/check-figma-variables.mjs`, which is the authority:
the numbers above are a reading of that export, not a second source. The earlier hand-typed
figures had drifted (Type 38, Breakpoint 16) and were corrected here. **`elevation` has no Figma collection**: it exists in
`design-tokens.json` and as rendered specimens only. All 100 declared contrast pairs pass in
both modes (`node tools/check-contrast.mjs`). Full spec: [G3-DESIGN-SYSTEM.md](G3-DESIGN-SYSTEM.md).

**Two owner actions block G3 exit:**

1. **Publish file 00 as a team library.** Until then file 01 cannot consume its variables
   (`get_libraries` on file 01 returns no organisation libraries), so the pilot components
   live on a temporary page in file 00. Publishing is a Figma UI action, not an API one.
2. **Remove the 8 community libraries subscribed to file 01** — Material 3 Design Kit,
   Simple Design System, iOS/iPadOS 26 and 27, macOS 26 and 27, watchOS 26, visionOS 26.
   None is an approved design source (§1 of `PROHIBITED-UI-SOURCES.md`), and leaving them
   subscribed invites a Material 3 component into the system by accident.

## 4. Page status contract

Every page in 03 and 04 carries exactly one status, set in the Figma page name suffix
(`— draft`, `— review`, `— approved`, `— implemented`, `— verified`):

| Status | Meaning | Who moves it |
|---|---|---|
| draft | In design; not shareable as a source | Designer |
| review | Ready for critique / owner review | Designer |
| **approved** | The only status an implementer may build from | Product owner (dated, version-linked) |
| implemented | Coded behind the migration boundary | Engineering |
| verified | Parity, security, a11y, responsive and performance gates passed | QA + product owner |

**HARD RULE (approved-baseline §05):** a screen does not enter production
implementation until its frames, responsive behavior, component mapping and required
states are **approved**. A screen does not replace legacy UI until parity and rollback
gates pass.

## 5. Handoff standard

Every frame handed to engineering carries, in the frame or its annotation:

purpose · user role(s) · tenant context · data contract (endpoints, fields) ·
interaction notes · responsive behavior · **every required state** · accessibility
notes · component references · acceptance criteria.

Screenshots alone are never a handoff. A brief that names no frame ID + version is not
a brief.

## 6. Traceability contract

| Direction | Requirement |
|---|---|
| Design → code | Every implemented screen links to an approved frame ID **and version**. |
| Code → design | Every UI PR names the frame ID + version it implements (`AGENTS.md` UI Delivery Rule). |
| Drift | If code deviates from an approved frame, either the code is corrected or the frame is deliberately re-versioned and re-approved. Silent drift is a release blocker (§16 NO SILENT DRIFT). |
| Library change after implementation starts | Requires impact analysis, migration notes and an affected-screen list (§06). |

## 7. Review cadence (approved-baseline §06)

- Twice-weekly design critique for active waves.
- Weekly design–engineering contract review (tokens, variants, responsive mechanics, API/data fit, technical risk).
- Owner review at G2, G3, pilot approval, and every wave release candidate — dated and version-linked.

## 8. Open access/ownership items

Tracked as `Q-001` in `UI-REBUILD-DECISION-LOG.md`: the design-system lead, product
designers and QA owner are not yet named. Until they are, every file is owned by the
product owner and G3 cannot exit.
