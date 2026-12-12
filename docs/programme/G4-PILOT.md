# G4 — Representative Pilot

**Status:** all three pilot patterns built across four bands, prototype wired, icon set built · **Date:** 28 August 2026

The pilot exists to prove the system against **the hardest reusable patterns** before screen
production accelerates (approved-baseline §09). It is design and technical spike work, not
production implementation — no application code was written.

## 1. What was built

Figma file `bIRI07j8SI8A8AOzCxHGfg`, page **Pilot (G4) — moves to file 03 on library publish**.

| # | Screen | Band | Pattern proven |
|---|---|---|---|
| 1 | Team › Attendance register | Desktop 1280 | Zone rail · top bar · page header with context · filter band attached to the table shell · atomic-column table · in-shell pagination |
| 2 | Team › Attendance register | Mobile 390 | The table **becomes** record cards — it is not shrunk · zone bottom navigation · filter chips |
| 3 | Team › Attendance register | Tablet 834 | The documented intermediate reflow: rail collapses to a 72px glyph rail, lowest-priority column drops, context line shortens |
| 4 | Team › Attendance register · **dark** | Desktop 1280 | The whole screen in dark mode |
| 5 | Employees › New employee | Desktop 1280 | Multi-section form · 2-column field grid · error / focus / disabled fields together · autosave indicator · sticky action bar with an error count |
| 6 | Employees › Employee 360 | Desktop 1280 | Record header with identity and status · tabs · two-column body · activity timeline · linked records · open items |
| 7 | Register · **empty** | Desktop 1280 | The state renders *inside* the anatomy — header, context, filters and navigation all survive |
| 8 | Register · **permission denied** | Desktop 1280 | The demotion notice from G2 §7, in context |
| 9 | Register · **destructive dialog** | Desktop 1280 | Dialog over a scrimmed screen, with copy that names the blast radius |
| 10 | Register · loading / skeleton / error / offline / timeout / success | Desktop 1280 | The remaining six system states, each inside the register anatomy. Loading and skeleton dim the actions that cannot yet be taken |
| 11 | New employee | Mobile 390 | The form stacked to one column with a docked action bar |
| 12 | New employee · **keyboard open** | Mobile 390 | The focused field, its validation message and the submit action all stay above a 336pt keyboard; the field above stays partly visible so the user keeps their place |
| 13 | Employee 360 | Mobile 390 | Identity header with a wrapping name, horizontally scrolling tabs, stacked sections |

Every screen is assembled **entirely from library component instances** bound to semantic
tokens. Nothing uses a raw colour or a one-off local style.

## 2. What the pilot proves

**The responsive contract is real, not aspirational.** The same screen at 1280, 834 and 390
uses three different treatments of the same data — full table, table minus its
lowest-priority column, and purpose-built record cards. This is "transform, don't shrink"
made concrete, and the tablet band is the intermediate rule the approved baseline asks to be
documented rather than left to chance.

**Dark mode cost one API call.** Pinning the `Semantic` collection to its Dark mode on the
frame resolved every colour on the screen correctly — rail, table, chips, buttons, borders.
That is the payoff for aliasing every semantic token to a primitive per mode instead of
hard-coding light values and patching dark later.

**Context survives every breakpoint.** `Bengaluru branch · 1–31 August 2026 · 212 employees`
is visible on all four bands (shortened, not dropped, on tablet and mobile). A user who
deep-links into a filtered register can always see the scope they are looking at.

**Content resilience holds.** The pilot deliberately uses long real-world Indian names —
*Rajalakshmi Venkataraman*, *Meenakshi Sundareswaran*, *Anand Krishnamurthy* — and long
department names. A pilot built with "John Smith" would have proved nothing.

**States keep the screen.** The empty and permission-denied states render inside the table
shell. The page header, context line, filters and navigation are all still there — the state
replaces the *content*, never the screen.

**A detail screen is never one card above dead space.** The Employee 360 carries employment
facts, an activity timeline, linked assets and open items across two columns.

**Forms show every field state at once.** The New employee screen deliberately renders a
filled field, a field in error with its message, a focused field with its ring, and a
disabled field that says *why* it is disabled — in one view, so the states can be judged
against each other rather than in isolation.

## 3. Technical spike findings

The spike's job is to surface what breaks before 115 screens depend on it. Five things did,
and all five were found by building, not by reasoning:

**A single-tone focus ring is invisible on an accent control.** Measured 1.00:1 against
`action/primary/bg`. Fixed with a two-tone ring; see `G3-DESIGN-SYSTEM.md` §3.

**A zero-blur drop shadow does not render as a ring in Figma.** The obvious construction for
that ring produced nothing on screen while reporting correct properties through the API. The
working construction is a transparent 2px-padded wrapper carrying a 2px OUTSIDE stroke — the
exact equivalent of `outline-offset`.

**`resize()` resets auto-layout sizing modes**, and on an INSTANCE it also **resets child
overrides**. A container resized after its sizing mode was set silently locks at that height
and swallows its children; a nav item resized after its label was hidden gets the label back.
Both cost a debugging pass in the pilot. **Rule for the library: `resize()` first, then
sizing modes, then overrides. Never the other way round.**

**`figma.createAutoLayout()` returns a frame with a default white fill**, invisible in light
mode and painting opaque blocks in dark. Every layout container must set `fills = []`.

**Auto-layout frames clip by default**, which silently hides any OUTSIDE stroke or focus ring
on a child. Any container holding a focusable control needs `clipsContent = false`.

## 4. Defect found and fixed in the pilot itself

The Employee 360's *Open items* card clipped its text — `1 correction awaiting your dec…`.
That is precisely the blocking failure the zero-overflow gate forbids, and it appeared in the
first pilot screen that put a long string in a narrow column. Fixed by making the label wrap
rather than truncate. **The lesson for every wave: narrow side-column cards are the highest-risk
overflow site, and they must be stress-tested with the longest real string, not a short one.**

## 5. Interactive prototype

Two playable flows are wired on the pilot page, with eleven click connections:

| Flow | Path |
|---|---|
| **Desktop — register to record to edit** | register → row → Employee 360 → Edit → New employee → Save/Cancel → back; plus Mark attendance → destructive dialog → cancel → register |
| **Mobile — register to record, and a form with the keyboard up** | mobile register → record card → mobile Employee 360 → back; mobile form → tap Employee code → keyboard-open state → Next → rest state |

This satisfies the approved-baseline §05 G4 exit condition for a responsive prototype.

## 5b. Icon set

**57 glyphs** on the Iconography page of file 00: 24px grid, 1.75 stroke, round caps and
joins, stroke bound to `text/primary` so consumers re-token rather than re-draw. Covers the
7 IA zones, the highest-traffic destinations and the common table/form actions.

> **Count corrected 7-Sep-2026 (`D-355`).** This read **38**, the figure at G4 approval. The page
> held **55** before `nav/departments` and `nav/designations` were added and holds **57** now —
> zone 7 · nav 24 · action 20 · status 5 · brand 1. The page own caption had been updated to **52**
> at some point while its LAYER NAME still read 38 — the same content-fixed / name-left-stale shape
> `D-045` found on the 14-day trial. Both now read 57. Nothing counts glyphs automatically, so this
> figure is hand-maintained and will drift again.

**An icon never labels a destination on its own** — the text label always ships with it.

**One exception, named 28-Aug-2026 (`D-010`):** the **collapsed zone rail below 1024**, where
the glyph is the only visible mark. The same programme ships that rail six times (this
pilot's screen 3, and W1, W3, W4, W5, W6), so the rule was being broken as often as it was
being stated. It is an exception, not an oversight, and it carries conditions: the item keeps
an accessible name and a tooltip on hover and on focus, the active zone stays marked, and
**only zone-level glyphs collapse** — an expanded destination list always keeps its labels.
At 834 the rail collapses to zone glyphs and the destination list moves into the page, not
into a second column of unlabelled icons. `G2 §5`'s "collapsed state must remain unambiguous"
row is closed by this sentence.

The set is a *core* set: rarely-used destinations and domain-specific glyphs (payroll
settlement types, connector brand marks) are still to be drawn.

## 5c. Still outstanding

| Item | Why it matters |
|---|---|
| **Dark mode on the form and detail screens** | Only the register has been drawn in dark. The tokens resolve, but the composition has not been reviewed. |
| **Tablet band for form and detail** | Proven for the register only. |
| **Brand hue (`Q-007`)** and **Devanagari coverage (`Q-008`)** | Owner and typography inputs; both are swaps, not rebuilds. |
| **Remaining component families** | Select / date / upload, drawer / popover, list / timeline / avatar. |

## 6. Verification

Visual: every screen screenshotted from Figma during construction. Structural: every element
is a component instance; no detached instances, no raw hex.

Automated checks gating the system the pilot is built on:

```
node tools/check-contrast.mjs
node tools/check-ia-coverage.mjs
```

## 7. Risks

| # | Item | Blocks |
|---|---|---|
| G4-1 | Dark mode and tablet are proven for the register only, not for the form or detail patterns. | G4 exit |
| G4-2 | The icon set is a core set; domain-specific glyphs remain. | G5 waves |
| G4-3 | `Q-007` brand hue and `Q-008` Devanagari coverage are still open owner/typography inputs. | G3/G4 exit |
| G4-4 | The pilot lives in file 00 rather than file 03, for the same library-publish reason as the components. | G3/G4 exit |
| G4-5 | Throughput for the §17 forecast re-estimate is still not readable: 13 frames of one capability is not a rate across 115 page widgets. | Forecast lock |
