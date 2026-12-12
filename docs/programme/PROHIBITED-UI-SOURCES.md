# Prohibited UI Design Sources

**Status:** binding from 28 August 2026 (decision `D-004`).
**Enforced by:** `tools/check-ui-sources.mjs` (`npm run check:ui-sources` from `backend/`, or `node tools/check-ui-sources.mjs` from the repo root).

Nothing on this page may be read, cited, imported, screenshotted, pasted into a
prompt, or derived from **for any visual or interaction decision** — in planning,
Figma work, implementation, review or QA. The rule applies to humans and agents
equally, and to a one-line tweak as much as a new screen.

## 1. Prohibited as a design source

| Source | Why | Where it lives now |
|---|---|---|
| `UIUX.md` | Legacy cross-app UI rulebook | Deleted at revision `c636af6`; do not restore |
| `FinalUIrule.md` | Legacy per-screen visual law-book | Deleted at revision `c636af6`; do not restore |
| `UI Designe MD.md`, `UI Designe Code.MD` | Superseded predecessors of the above | Already absent |
| `docs/UI-UX-STANDARDS.md` | Superseded token/§-numbered visual standard | Already absent; `§N` citations survive only as stale code comments |
| `AGENTS.md` "25-Jun-2026 Screenshot QA Lock" | Legacy visual rulebook embedded in governance | Archived, non-authoritative: `docs/archive/LEGACY-UI-RULES-SUPERSEDED.md` |
| Any screenshot of the current app | Baseline §03: behavioral evidence only, never visual reference | — |
| Any legacy Flutter theme/widget appearance (`app/lib/core/theme.dart`, existing page/widget styling) | Legacy visual implementation; may run behind a migration boundary but never seeds a new design | `app/lib/` (to be retired at G8) |
| Mockups embedded in the planning DOCX or any attached document | Baseline §02: "Blind reproduction of … attached-document mockups" is out of scope | — |

## 2. Permitted, with the stated use only

| Source | Permitted use | Still prohibited |
|---|---|---|
| Approved Figma files listed in `FIGMA-SOURCE-MANIFEST.md` | Visual language, layout, interaction, component states, responsive behavior | Unapproved/draft frames in production |
| Repository code, API contracts, route guards, RLS, tests | Routes, roles, fields, validation, workflow, data and security behavior | Copying legacy styling or layout into the new UI |
| The running application | Discovering workflows, edge cases, expected outcomes | Visual reference, screenshot tracing, component imitation |
| `docs/Anvatrix_AI_CRM_Figma_First_Full_UI_Rebuild_Plan.docx` | Programme structure, gates, acceptance criteria | Treating any embedded mockup as a visual instruction |
| `backend/decisions/*`, `apptask.md`, `Finalblueprint.md` | Historical record; functional/behavioral archaeology | Any visual or layout decision |

## 3. Frozen legacy baseline (G0 measurement) — **retired, 30 August 2026**

> **The baseline is now empty.** All 80 seeded references were cleared on 30 August 2026
> (`D-068`, `D-069`). Only comments were edited: the rule each one stated was kept
> word-for-word and the pointer to the deleted document was cut — no code, string, SQL
> or test expectation changed. With `entries: []`, the gate no longer excuses anything:
> **any** reference to a prohibited design source in tracked code fails it outright.
> The seeding measurement below is kept as the G0 record of what was there.

The scanner was seeded on 28 August 2026 against revision `c636af6`. It found
**80 prohibited-source references across 79 files** — production Flutter code and
tests that still cite the deleted `FinalUIrule.md` / `UI-UX-STANDARDS` as their
design authority:

| Area | Files | Note |
|---|---:|---|
| `app/lib/**` | 59 | Legacy visual implementation — pages, widgets, theme, models, services |
| `app/test/**` | 9 | Widget/render tests asserting legacy visual contracts |
| `backend/src/routes/**` | 5 | Comments citing a UI rule for a server behavior |
| `backend/test/**` | 6 | Test comments citing `UI-UX-STANDARDS §11` etc. |
| By source | 73 × `FinalUIrule`, 7 × `UI-UX-STANDARDS` | Full list: `tools/ui-sources-baseline.json` |

**Baseline policy — the list may only shrink.** Every entry was legacy visual code
scheduled for removal by G8 (approved-baseline §15 FINAL RETIREMENT TEST: "no new-UI
brief, prompt, code comment or test depends on an old UI Markdown file") — a test the
empty baseline now passes. The scanner reports each cleared entry so retirement progress
is visible, and **fails** on any new reference outside the allowlist. Never run
`--update-baseline` to re-seed a fresh finding: that would re-freeze the very thing the
gate exists to catch. The only legitimate write is one that removes entries, and the
reason belongs in the file's `$shrunk` record.

**Allowlist.** Governance files that must name the ban (`AGENTS.md`, `CLAUDE.md`,
`AGENT.md`, `.windsurfrules`, `.cursor/rules/agent.mdc`, `.agents/rules/agent.md`,
`.github/copilot-instructions.md`, `.claude/settings.json`, `.claude/workflows/**`,
`docs/programme/**`) and the historical record (`docs/archive/**`,
`backend/decisions/**`, `apptask.md`, `application.md`, `Finalblueprint.md`,
`.claude/worktrees/**`) are exempt from the scan. Exempt does **not** mean usable:
§1 and §2 still forbid deriving any visual decision from them.

## 4. What to do instead

1. Open the approved Figma frame for the screen and quote its **frame ID + version**.
2. Read the repository for functional truth: route guard, role set, endpoint, validation, RLS.
3. If Figma and functional reality conflict, stop and resolve the contract with design + engineering. Do not guess, and do not fall back to how the old screen looked.
4. If no approved frame exists yet, the screen is not ready for implementation (baseline §05 HARD RULE).
