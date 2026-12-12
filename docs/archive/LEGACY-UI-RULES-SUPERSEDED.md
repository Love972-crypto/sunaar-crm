# ARCHIVED — Legacy UI rules (SUPERSEDED, NOT A DESIGN SOURCE)

> **Do not use this file for any visual or interaction decision.**
> Superseded on 28 August 2026 by decision `D-004` in
> `docs/programme/UI-REBUILD-DECISION-LOG.md`. The sole visual authority is now
> the approved Figma workspace listed in `docs/programme/FIGMA-SOURCE-MANIFEST.md`.
> Reading, citing, importing or deriving visual decisions from the text below is
> prohibited — see `docs/programme/PROHIBITED-UI-SOURCES.md`.
>
> It is retained **only** as a historical record of what governed the pre-rebuild
> presentation layer, so reviewers can understand why legacy screens look the way
> they do while those screens are still running behind the migration boundary.
>
> Verbatim extract of `AGENTS.md` lines 42–82 at revision `c636af6`.

---

## UI Source Rule (MANDATORY — ANY HOW)

Before any UI/UX, layout, responsive, mobile, navigation, card/container/chip/table/form/filter, route screen, Flutter widget appearance, or visual-polish work — however small, even a one-line tweak or a bug fix that touches a build method — read, in this order:

1. `UIUX.md` (repo root) — the mandatory gate: binding cross-app rules, component registry, Definition of Done. **ALWAYS read this first, no exceptions.**
2. `FinalUIrule.md` — the detailed law-book: per-screen contracts, Page Data Briefs, route/hub/slot maps, dated addenda. Read the relevant contract for any page-level work.

Do not rely on memory, screenshots alone, or older pasted attachments when these files define the current UI rules. (`FinalUIrule.md` consolidates and replaces the older `UI Designe MD.md`, `UI Designe Code.MD`, and `docs/UI-UX-STANDARDS.md`. Conflict rule: `FinalUIrule.md` wins for that screen's specifics; `UIUX.md` wins for cross-app principles; if still ambiguous, ask Vipin.)

## UI Sheet Sync Rule

Any UI-facing change must update `FinalUIrule.md` in the same work batch when it changes:

- routes, route guards, hub/slot mapping, or role visibility
- app shell, bottom nav, More sheet, desktop rail, tabs, or active nav behavior
- tables, filters, search, sort, export, pagination, cards, chips, forms, sheets, dialogs, or shared components
- Page Data Brief, guide/tour/PDF expectation, status labels, or verification checklist

New routes must include hub/slot, role visibility, status, Page Data Brief, component plan, mobile/desktop layout, filters/search/export behavior (order is fixed server-defined — user-facing sorting is banned app-wide, 16-Jul-2026), guide/tour/PDF expectation, and verification checklist coverage.

## 25-Jun-2026 Screenshot QA Lock

- Strict app-shell rules apply only to authenticated post-login `/app/*` pages.
- Mobile navigation is bottom nav plus More sheet, not drawer.
- Zero pixel overflow is allowed nowhere.
- Rows, columns, wraps, grids, cards, chips, buttons, nav items, table cells, and form sections must be overflow-safe.
- Comparable left/right widgets share visual height; comparable stacked widgets share visual width without clipping content.
- PC/laptop table controls live inside the table shell's attached control band.
- Data tables use atomic columns: one business field per column; never combine fields with slash/newline cells like `Branch / Dept`, `Email / Mobile`, `Contact`, or `Name + code`.
- Table filters with meaningful option sets must be searchable and readable; they must not float detached beside page search.
- Large-screen table footer shows left total pages/records and right `<< < Page > >>` inside the table shell.
- Mobile/small tablet replaces data tables with cards, containers, or expandables.
- Short tables/lists/details use natural height and no giant blank body.
- Detail pages cannot be one card followed by dead blank canvas; add related sections, activity, linked records, setup/help, or a meaningful empty state.
- Wide desktop empty space is acceptable only when the content grid is dense, aligned, and useful.
- Same-row chips/badges use the same readable variant and shared `AppChip` system.
- Micro chips are only for dense table cells/count badges/secondary metadata rows, not profile/detail identity clusters.
- Active nav indicators use one shared inset/thickness/height/radius/gap system.
- Employee code never uses `#`; employee-wise tables/reports place `Emp code` / `Employee code` as the first column.
- Mobile keyboard-open state must keep focused field, validation, submit action, bottom nav, FAB, and last row visible.

