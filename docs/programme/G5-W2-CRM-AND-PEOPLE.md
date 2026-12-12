# G5 · Wave 2 — CRM & People

> **APPROVED FOR IMPLEMENTATION — owner sign-off 8 September 2026 (`D-362`).** All eight G5 waves
> are signed off: W1 37 · W2 102 · W3 24 · W4 83 · W5 114 · W6 85 · W7 17 · W8 10 = **472
> screens**. This wave is **102 screens** of that total. Everything below this banner is the
> audit record of how the wave reached approval — it is history, not a gate. Implementation still
> takes its visuals from the Figma frames named in this brief and nowhere else
> (`PROHIBITED-UI-SOURCES.md`); the repository stays the functional authority.

> **NOT READY TO IMPLEMENT — but no longer for the same reason (29-Aug-2026, `D-043`).**
> *(This heading is history, and is **superseded — see the update at the end of this banner**.)*
>
> `D-039` found **89 confirmed divergences** across all twelve route groups: frames that
> described a product that does not exist. Two adversarial rounds turned those into
> **540 verified frame edits**, every one checked against the repository by a skeptic
> before it was applied. The false statements are gone.
>
> Three were the same shape as `D-042`'s privacy claims — sentences that reassure and
> that nothing enforces:
>
> - **"Weighted pipeline · ₹18.4L"** — nothing weighted exists anywhere in the product.
> - **Broadcasts: "Recipients are filtered to customers who gave marketing consent"** —
>   they are not. Everyone chosen is queued; opt-out, STOP, do-not-contact, quiet hours
>   and the frequency cap are enforced at **send** time and counted as Blocked.
> - **Import: "a row whose code already exists overwrites that person… and sends them an
>   invitation"**, with a "Check the file" dry run. The importer **never updates anyone**,
>   **sends no email**, and has **no dry run** — it writes as soon as the file is picked.
>
> Money on the pipeline was checked in both directions before it was removed:
> `customers.deal_value` **is** a real column, but it is absent from `LIST_COLS` and from
> `Customer.fromJson`, and `pipeline_page.dart` contains no `₹`. The board cannot show it.
>
> **What is still missing.** Removing a false control leaves a hole, and the real controls
> mostly live elsewhere — the lead filters are column-header funnels and a stage tab bar,
> not a chip row; the lead search is the table's control band. So screens such as
> `/app/leads` now carry only true content and are visibly thin. The additions are
> specified in [`w2-redraw-spec.json`](w2-redraw-spec.json) — **53 structural items**,
> each naming its frames, its placement and the code behind it. They are a redraw, not a
> patch, which is what `D-039`'s verdict always implied.
>
> ~~**Do not implement from these frames yet.**~~ **That blocker closed the next day, and this
> banner never caught up (`D-348`, 6-Sep-2026).** The sentence above pointed at
> [`w2-redraw-spec.json`](w2-redraw-spec.json) as the reason to wait. That file's own `closed`
> block is dated **30-Aug-2026**: *"All 53 items verified applied by reading the frames, not the
> tracker"*, checked route by route against the shipped pages. The README has said the same since
> that day. So the wave stopped under-stating the product **one day** after this warning was
> written, and the warning outlived it by a week.
>
> **The owner signed this wave off on 8-Sep-2026 (`D-362`)** — the same sign-off that now
> stands over all eight waves (`README.md`, G5 row). Nothing in W2 is waiting on design work:
> `g5-frame-audit.json` reports **297 of 297** classes fixed, **0** remaining and **0** blocking as
> of 5-Sep-2026, and the one code defect it tracked (`CF-001`, the 14-day trial) is fixed in the
> application.

**Status:** **complete — 102 screens** across five bands · **Date:** 28 August 2026 · Figma file
`bIRI07j8SI8A8AOzCxHGfg`, page **W2 — CRM & People (G5 wave)**

> **6-Sep-2026 (`D-345`) - the Org-structure screen is gone.** The design drew one **Org structure**
> destination; the product ships two routes, `/app/departments` and `/app/designations`, with two nav
> entries, two tables and two permission keys. 98 rails across the whole file carried a nav entry the
> app does not have, and **0** carried either of the two it does. The screens are now per-route and the
> file contains zero occurrences of "Org structure".
>
> **The band table below has NOT been re-derived and does not match the file.** It says 102 screens;
> the W2 page now holds **115 frames** (Desktop 26, Desktop dark 24, Tablet 21, Mobile 23, Mobile dark
> 21), of which only **3** are new here. The other 10 predate this change. `check-wave-briefs` cannot
> see the gap - it validates the brief against other documents, never against Figma - so the numbers
> agree with each other while disagreeing with the artefact. Reconciling them needs the brief's own
> counting convention, which is not recorded anywhere; guessing it would manufacture agreement rather
> than measure it.

Follows the mandatory vertical-slice brief in the approved baseline, Appendix A.

## 1. Identity

| Field | Value |
|---|---|
| Wave | W2 — CRM and people |
| Capabilities | `leads`, `pipeline`, `tasks`, `sales-overview`, `social-inbox`, `campaigns`, `branches`, `org-structure`, and the `employees` **list** and **import** (the pilot covered only the detail and the create form — see §2) |
| Zones | **Work** and **Team** |
| Roles | Work zone: owner, admin·CRM, manager·CRM, user·CRM. Team zone adds the HR-only manager tier. **The Work zone does not exist for any HR-only persona** after `D-008`. |
| Priority | Second. The highest-frequency record patterns in the product. |

## 2. Screens

| Band | Count |
|---|---:|
| Desktop 1280 | 22 |
| Desktop 1280 · dark | 22 |
| Tablet 834 | 18 |
| Mobile 390 | 20 |
| Mobile 390 · dark | 20 |

> **Tally reconciled 9-Sep-2026 (`D-368`).** The table above is the **28-Aug** count and is left
> at it, exactly as `W1`'s is. The live page now holds **twelve more frames**: `m390`, `m390D` and
> `t834` for **New branch**, **Branch detail**, **Consent** and **New lead**, which had been drawn at Desktop
> 1280 only while all three routes mount at every width — `Consent` is granted to **user-CRM**, a
> field agent whose primary surface is a phone. Each was built from its own family's approved
> desktop composition using this file's per-band shells, so no new design language enters the wave.
> Counting them here would move the wave to 114 and the programme total off **472**, a figure the
> README, the sign-off and every gate already agree on; the reconciliation is recorded instead.
> `frame-bands.json` and the implementation manifest carry the real bands, and all three surfaces
> now report five. **Seventeen of the wave's nineteen surfaces are five-band**; the two that
> are not — the department and designation sheets — carry three width siblings each and were
> ruled out as a gap in `D-363`.

Leads · Pipeline · Tasks · Customer 360 · Conversation · Sales overview · Social inbox ·
Broadcasts · Branches · **Departments** · **Designations** · **Employees (list)** ·
**Employees › Import** · **New lead** · **Consent** · **New branch** · **Branch detail**,
plus the department and designation sheets, row menus and deactivation states.

The last two were added after an audit found the `employees` entry point was designed in
no wave at all (see §5). **New lead, Consent, New branch and Branch detail** were added on
30-Aug-2026 by the frame-coverage walk (`tools/check-frame-coverage.mjs`): each is a
distinct page widget in the route ledger that no frame in any wave had drawn. Employees › Import has no mobile band of its own beyond the
form: a spreadsheet upload is a desk task, but the route is reachable on a phone, so the
screen is designed there too rather than left to chance.

`employees` **detail** (Employee 360) and **create form** (New employee) were designed in
the G4 pilot on the Team shell and are not rebuilt here — but only at Desktop 1280 and
Mobile 390, with no tablet band and no dark band (G4 §5c, open risk **G4-1**).

The employees **list** (`/app/users`) and **import** (`/app/users/import`) were *not* in the
pilot — its only list screen is the attendance register — so the nav-leaf entry point to
every other employee screen, visible to all five personas, was designed nowhere. Both are
designed in this wave. Recorded as risk **W2-6**.

## 3. Functional contract

- `/app` is the Leads inbox and the CRM home. `/app/leads/:id` and its `edit`, `conversation` and `consent` children are all inside the CRM boundary.
- Order is **server-defined** on every list; there is no user-facing sort control, so page position is stable and a shared link lands on the same rows.
- Broadcast recipients are filtered server-side to customers with marketing consent who have not opted out; a `STOP` reply removes them from every future broadcast.
- The WhatsApp session window is a platform rule, not a product choice: free-form replies are allowed for 24 hours from the customer's last message, after which only an approved template may be sent.
- Branch management is manager-tier read / admin write. The screen shows the read view; write affordances are admin-only and the backend 403s regardless.

## 4. Design decisions worth recording

**Leads is a list, not a table.** A lead is read as *a person plus the next action* — not
as six atomic columns to compare. Tables are for records you compare; lists are for records
you work through one at a time. Branches and Broadcasts *are* tables, because those are
compared.

**The pipeline board has five columns, because the product does.** The first pass drew
four and logged `lost` as an unfinished area needing "a filter, not a fifth column". That
was wrong twice over: the shipped board renders five stages including Lost
(`app/lib/pages/app/pipeline_page.dart:47-53`), and `PipelineFilters` has **no stage
filter**, so the proposed replacement did not exist — `lost` records would simply have had
no route into `/app/pipeline`. A removal had been written down as an absence. Lost is
restored as the fifth column.

**Lost is an outcome, so its column behaves differently.** It carries no "Add lead"
affordance — you never file a lead straight into Lost, you move one there — its cards show
the loss reason rather than a value that will never close, and the board states the rule
that governs it: moving a lead to Lost asks for a reason and records the date, the one move
on the board that cannot be made silently.

**The pipeline board becomes a stage list on mobile.** A five-column kanban cannot be read
at 390. The mobile screen is a stage picker plus that stage's deals — the same data through
a different instrument, not a shrunk board.

**Drag is never the only way to move a stage.** Drag is unreachable by keyboard and on
touch, so "Move stage" is an explicit control on the card and on the lead's own screen.

**The 24-hour session window is stated in the composer.** Not discovered when a send fails.
It names the time remaining and what happens after.

**The consent rule sits on the screen that sends.** A broadcast is irreversible at scale, so
the recipient-filtering rule is on the Broadcasts screen itself, not only in a compliance
setting the sender may never open.

**Channel is a word, not a coloured dot.** The social inbox labels WhatsApp / Facebook /
Instagram in text; colour alone would fail SC 1.4.1 and is unreadable in a dense list.

**The lead vocabulary is the schema's, not an invented one.** Two passes were wrong before
this landed. The first reused Approved / Draft / In review from the status-chip defaults —
words that describe a *record's* state, not a lead's. The second replaced them with
Needs reply / Contacted / Qualified, which read plausibly but were **invented**.

`anvatrix.customers` is the authority:

- `lifecycle_stage` is a fixed five-value ladder — **lead → opportunity → customer → won → lost**. It is *not* tenant-configurable, as an earlier draft of this brief claimed.
- `temperature` is **cold | warm | hot**.

So the pipeline columns are Lead / Opportunity / Customer / Won / **Lost**, and the leads
inbox chip shows **temperature** — because every row in that inbox is already at stage
`lead`, making a stage chip there say the same word four times.

The board's stage layers were also still named with the invented vocabulary (`New`,
`Contacted`, `Qualified`) long after the headings were corrected; they now carry the
schema keys.

**Renaming a department keeps history.** Stated on the Departments screen, because the
alternative — silently rewriting past payslips — is the assumption a user would otherwise make.

## 5. Defects found by looking

Three came from reading the rendered screens rather than the code:

**Campaign and branch names clipped.** The data-table row component sizes its first cell for
an employee code (110px). Campaign and branch names are longer than any code. **Column
widths belong to the screen, not the row component** — they are now set per screen.

**Identity emphasis was inverted.** The row component styles cell 0 as a *code* (secondary,
13, regular) and cell 1 as a *name* (primary, 14, medium). These screens put the name first,
so the identity read as metadata and the code read as the identity. Only visible when zoomed.

**The chart component is fixed-width.** Its plot is absolutely positioned at 480px, so the
card neither shrinks nor grows: squeezing two side by side clipped the line chart, and
stretching one left the marks at 480 while the axis spread to the card width. Charts now sit
at their natural 520px, and the limitation is recorded on the components themselves
(tracked as **G3-8** — a responsive chart variant is required before the Insight zone).

An automated overflow sweep over the whole wave then caught **three more** clipped
containers that visual review had missed.

### Tablet reflow rules this wave established

- **Customer 360**: the two-column body stacks. A one-third side column cannot hold a consent statement without wrapping to four lines.
- **Departments / Designations**: one list per screen at every band, so there is no reflow rule
  left to state. This line used to read *"Org structure: the two side-by-side lists stack"* and it
  was wrong twice over (`D-345`): the desktop frame stacked them **vertically** - the container was
  a VERTICAL auto-layout, measured before the split - so they were never side-by-side to begin with,
  and the single screen they sat on is not a route the product has.
- **Social inbox**: the conversation list narrows to 280px rather than collapsing — the thread is useless without knowing which conversation you are in.
- **Pipeline**: five columns fit at 1280; at 834 the board keeps all five at a fixed 168px and scrolls horizontally rather than shrinking a card below what a name and a next action need. It does not become the mobile stage list until 390, where all five stage chips fit at 11px.
- **Record headers**: identity and actions stack, because the meta line otherwise runs under the buttons.

## 6. Verification

Visual: every screen screenshotted during construction. Structural: assembled from library
instances bound to semantic tokens; no raw hex, no detached instances. An overflow sweep
runs across the page after every batch.

## 7. Risks

| # | Item | Blocks |
|---|---|---|
| W2-1 | *(closed)* — every desktop screen **designed in this wave** now has a tablet band and a dark variant. Does not cover the pilot-owned `employees` detail and form — see **W2-6**. |
| W2-2 | *(closed)* — all 10 capabilities have a mobile design. The two-pane inbox becomes a list (opening a conversation is a navigation step); the two-list config becomes a segmented picker over one list, because stacking would bury the second list below a full screen of the first. |
| W2-3 | *(closed)* — `G3-8` resolved. The bar chart is fluid; the line chart is width-variant based. Sales overview now uses a full-width fluid bar and a 520 line variant. |
| W2-4 | *(closed 28-Aug-2026, `D-017`)* — `Q-007` is answered: `accent/500` is `#3D5AFE`, the hue the product already ships. The Figma file paints that ramp (`accent/600` `#3149CE` is the selected-state step read on the nav rail and tab underline), so this no longer blocks sign-off. Confirmed against `G3-DESIGN-SYSTEM.md:41`, `G6-DART-DESIGN-SYSTEM.md:171`, `README.md:44` and `figma-variables.json`. | Closed — `D-017` |
| W2-6 | *(re-scoped by the repository 4-Sep-2026, `D-292`)* — **not a product constraint: a drawing gap.** `router.dart:1372-1384` registers `/app/users/new` and `/app/users/:id` with no width, platform or theme gate, and both pages are fluid and theme-aware, so the product already serves tablet and dark. Adversarial review then found a **larger** gap than the row states: both screens also ship a **side-sheet variant that is the default entry point from the employees list** (`sheets.dart:107`), and it is drawn in no band at all. This is design work with a named owner, not a decision to make. | Drawing task — `D-292` |
| W2-5 | *(closed)* — vocabulary corrected to the schema's `lifecycle_stage` and `temperature`, and the **Lost column restored** after an audit found the four-column board dropped a shipped stage while `PipelineFilters` offered no replacement. | — |
