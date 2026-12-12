# G5 · Wave 5 — Operations & Setup

> **APPROVED FOR IMPLEMENTATION — owner sign-off 8 September 2026 (`D-362`).** All eight G5 waves
> are signed off: W1 37 · W2 102 · W3 24 · W4 83 · W5 114 · W6 85 · W7 17 · W8 10 = **472
> screens**. This wave is **114 screens** of that total. Everything below this banner is the
> audit record of how the wave reached approval — it is history, not a gate. Implementation still
> takes its visuals from the Figma frames named in this brief and nowhere else
> (`PROHIBITED-UI-SOURCES.md`); the repository stays the functional authority.

> **NOT READY TO IMPLEMENT (29-Aug-2026, `D-044`).**
> *(This heading is history — **superseded, see the update at the end of this banner**.)* Reconciled against the code with the
> frames' verbatim text: **113 confirmed divergences**. The ones that matter most tell an
> administrator that something safe is dangerous, or that something dangerous is safe:
>
> - **"Removing a field removes what people typed into it."** It does not. The delete is soft —
>   `is_active = FALSE` — and every value is kept. A false warning stops someone doing
>   something that was never destructive.
> - **"Checking shows you what would change before anything is written. Nothing is applied
>   until you confirm."** The consent import has **no dry run**: one press runs the whole
>   write. This is the third screen in the programme to promise a preview it does not have.
> - **"An import either applies in full or applies nothing."** False the other way: all three
>   importers are per-row partial *by design*, and the code says so in a comment.
> - **"You are signed in as an HR admin, so CRM connections are not shown here"** — printed
>   directly above a visible Google Sheets card, which is itself a CRM surface.
>
> Every one is listed with its file:line in [`w456-divergences.json`](w456-divergences.json).
>
> ~~**NOT READY TO IMPLEMENT.**~~ **That blocker closed the next day, and this banner never caught
> up (`D-357`, 7-Sep-2026)** — the same defect `D-348` found on W2, in three more waves.
> `D-044` found 113 divergences here on **29-Aug**. [`w456-fix-plan.json`](w456-fix-plan.json)
> records the repair as finished on **30-Aug-2026**: *"All 65 W4 items and all 92 W5/W6 items closed
> on 30-Aug-2026"*, each group naming the shipped source it was verified against. The README has said
> the same since that day.
>
> That file also carries a `_STALE` marker (`D-331`) warning that it *"records a PAST state as if it
> were a live worklist"* — it had already produced one false finding when a later session read its
> `pendingAddressing` list as outstanding work. This banner is the same trap one level up.
>
> **The owner signed this wave off on 8-Sep-2026 (`D-362`)** — the sign-off now stands over all eight waves
> (`README.md`, G5 row). No design work is outstanding: `g5-frame-audit.json` reports **297 of 297**
> classes fixed, **0** remaining and **0** blocking as of 5-Sep-2026.

**Status:** **complete — 114 screens** across five bands · **Date:** 28 August 2026 · Figma file
`bIRI07j8SI8A8AOzCxHGfg`, page **W5 — Operations & Setup (G5 wave)**

Follows the mandatory vertical-slice brief in the approved baseline, Appendix A.

## 1. Identity

| Field | Value |
|---|---|
| Wave | W5 — Operations & Setup |
| Zones | **Setup** (the whole zone) plus the **Team › Overview** landing that had no home in W1–W4 |
| Capabilities | Team overview · Connections · Message templates · Imports (consent + history) · Automations · Security & governance · Audit log · Data-subject requests · Attendance permissions · Shifts · Leave types & holidays · Custom fields · Tenant policy |
| Why this wave matters | These are the screens where one person changes what is true for everyone else. Almost every decision here is **irreversible, delayed, or owned by someone outside the product** — and the design's job is to say which. |

Org structure (`departments`, `designations`) is a **Setup** capability that was
designed in **W2** for adjacency to `employees` and `branches`, and is not rebuilt
here. Its wave label and its zone disagree: see risk **W5-4**.

## 2. Screens

| Band | Count |
|---|---:|
| Desktop 1280 | 36 |
| Desktop 1280 · dark | 36 |
| Tablet 834 | 14 |
| Mobile 390 | 14 |
| Mobile 390 · dark | 14 |

> **Tally reconciled 4-Sep-2026 (`D-291`).** The band table above is the **28-Aug** count. The live
> page holds **113** frames, not 114. Three W5 roots were removed for cause during the audit —
> `D-090` (an invented `/app/notifications` route frame, `600:25954`), `D-091` (a route-invalid
> Workforce-policy Audit-log frame, `600:25820`) and `D-094` (the unsupported *Roles & permissions*
> product fiction, `98:337`) — against additions from the 30-Aug coverage walk described above.
> **Nothing in this wave is undrawn**: frame coverage is 115/115 page widgets and all 117 committed
> frame families resolve.


Setup is a desk activity, but every one of these routes is reachable on a phone, so
every one has a mobile design. None of them is a shrunken desktop.

The desktop band is larger than the others because the frame-coverage walk of
30-Aug-2026 added nineteen Setup screens that no wave had drawn — HR policy, Tracking
settings, CRM Settings, AI agents, Bounced emails, the four webhook and form screens,
Automation activity, the three connect flows, the Webhooks hub, New shift, New
automation, Submit a template and Import leads. They are desktop-first because each is
an administrator task; `tools/check-frame-coverage.mjs` records the band decision per
screen and fails if one is added without it.

## 3. Functional contract

- **An owner has no personal "Me" surface — and no single landing either.** Each personal route redirects an owner to that domain's **manage** surface, not to one shared home: `/app/attendance` and `/app/my-payslips` ⇢ `/app/org`; `/app/leave`, `/app/leave/history` and `/app/leave/balance` ⇢ `/app/leave/queue`; `/app/movement/my` ⇢ `/app/movement/queue`; `/app/attendance/corrections` ⇢ `/app/attendance/corrections/queue`. `/app/org` is the owner's **login landing** (`app/lib/core/router.dart:300`) and their attendance/payslip fallback — not the destination of every personal deep link.
- **Connections are gated by the CRM boundary** (`D-008`). A persona outside the CRM does not see CRM connections **at all** — the router refuses those paths, so a disabled card would advertise a destination that does not exist for them.
- **WhatsApp template statuses are Meta's**: `pending | approved | rejected | paused | disabled | unknown`. The tenant cannot approve its own template, and Meta can pause one that worked yesterday.
- **Consent import matches existing customers and updates consent only.** It never creates a lead. An opt-in row **requires** a consent date and a proof URL — the page's own words: it *records* pre-existing consent, it never manufactures it.
- **Attendance permissions are a baseline plus per-employee overrides.** `hasOverride` is true once a settings row exists. "Following the baseline" and "set to the same value as the baseline" are different states.
- **A shift whose end is at or before its start crosses midnight.** On such a shift, punch-out can never mean end-of-day, which is why the day is ended by an explicit action (see W4).

## 4. Design decisions worth recording

**The owner's home answers "what needs me", not "how are we doing".** Because
`/app/org` is the owner's login landing, this page is the first thing they see every
day. Its second card is *Waiting for you*, itemised and openable —
totals alone would make it a poster.

**A capability you cannot reach is absent, not disabled.** The Connections hub
states it plainly: *"They are not hidden as a permission message — they are simply
not part of your product."* This matches the shipped `D-008` guard, where
`integrations_page.dart` filters cards by asking the router rather than by
hard-coding a role list.

**Say who owns a status you do not.** Message templates lead with *"WhatsApp reviews
every template. You cannot approve your own."* Without it, an admin hunts for an
Approve button that will never exist. Meta's rejection reason is shown **as Meta
wrote it**, because rewording it would change what the admin has to fix.

**A screen that writes consent must refuse to invent it.** Three lines, before the
file picker: this records consent that already exists; every opt-in row needs a date
and a proof URL or it is rejected; this never creates a lead.

**An import applies in full or applies nothing.** The failed employee import says
*"stopped — 3 rows had no branch"* and *"Nothing applied"*. A half-written import is
worse than no import, so which one happened is a status, not a footnote.

**Name what cannot be turned off.** Security & governance lists the six things always
recorded — sign-ins, correction approvals, payslip publication, recording playback
against the listener, personal-data exports, consent changes — and states that an
audit entry is never edited or deleted, *including by an owner*. That is more useful
than a toggle that would let someone believe they had turned it off.

**"Following the baseline" is itself a value.** On the attendance-permissions matrix
the last column says whether a person follows the baseline or holds an exception,
because only the first moves when the baseline changes. Two switches in the same
position are not the same state.

**A destructive setting names what is destroyed.** Removing a custom field removes
what people typed into it — so `legacy_crm_id`, holding 842 migrated values, is
**hidden** rather than removed, and the screen says why.

**Erasure is not always permitted.** The data-subject request screen says up front
that records the law requires you to keep survive an erasure, and that the clock
starts when the request was *received*, not when someone opened it.

**Publishing a policy resets acceptance.** Stated before the button, not after:
publishing a new HR policy asks all 63 people to accept again, and the old version
stays on record with who accepted it and when.

**A failure count must be a route to the failure.** On Automations, "Failing" links
to the runs. The banner names the actual cause — a template Meta paused on 19 August
— rather than leaving an admin to infer it from a red badge.

### Reflow rules this wave established

**A table becomes a card list when its rows carry actions.** At 834 and 390 the
Setup tables reflow to identity → one meta line → controls. The meta line prefixes
each value with its column name (`Type Number · Where it shows Lead · Filled in 412
of 1,204`), because a header that is gone cannot label anything.

**A control labelled by its column must take that label with it.** The toggles in
the custom-fields and permissions tables are labelled only by their column heading.
When the column disappears, the word `Required` travels with the switch — otherwise
the card shows a switch that means nothing.

**A 400px side column stacks at 834.** Every two-column body in this wave (security,
tenant policy, leave types) becomes one column; four stat tiles become two rows of
two, sized `(available − gap) / 2` rather than a guessed constant.

## 5. Defects found by looking

**Toggle, Checkbox and Radio all carried their first screen's words.** Exactly the
defect the chart component had in W3 — and worse here, because a *control* that
states a rule it does not own is a lie, not just a wrong caption. Every toggle in
the permissions matrix read **"Track field movement — records location only during
declared trips."** Verified first that nothing depended on the defaults (W1: 15
instances, 0 reliant; W2: 21, 0; Pilot: 0), then neutralised all three to
`Label` / `Helper text`, renamed the layers, and recorded in each description that
the label must be **hidden** when the surrounding row already carries it.

**66 toggles were 300px wide with nothing in them.** Hiding an instance's label slot
does not resize an instance that was placed at a fixed width, so two-thirds of every
switch was empty space pushing its neighbours out of the row.

**50 card footers were clipped out of existence.** Turning a horizontal footer
vertical left it at the horizontal row's fixed height, so the second line — the
buttons — was cropped to nothing. The cards looked complete; the actions were gone.

**Eight orphan frames on the page root.** `toCards` built a footer for every row and
appended it only when the row had controls, so each control-less row (the whole
audit log) leaked one, and the dark clones doubled them. **Anything created must be
appended or removed — there is no third outcome.**

**Two API traps, both the same shape.** Figma nodes *throw* on unknown property
access, so `node.findAll ? … : …` is itself a crash, and mixing Figma nodes with
plain `{tog: …}` objects in one array crashes on the first probe. Branch on
`node.type`; wrap heterogeneous collections uniformly.

**Chips were classified by their words** (carried over from W4 and repeated here in
the shared transform): identity comes from the **component**, never the copy.

## 6. Verification

| Check | Result |
|---|---|
| Frames on the wave page | 70 |
| Raw (non-variable) solid fills | **0** |
| Detached instances | **0** |
| Overflow sweep | 11 containers repaired, then clean |
| Orphans on the page root | 8 found and removed; W4 re-checked and clean |
| `check-contrast` | 78/78 across both modes at sign-off. The suite has since grown to **100/100** (`D-013` added five control-boundary pairs, `D-026` six more); this wave re-passes under it. |
| `check-ia-coverage` | PASS |
| `check-ui-sources` | PASS |

## 7. Remaining

| Item | Note |
|---|---|
| Tablet dark | Consistent with W2–W4: desktop and mobile carry dark, tablet does not |
| Empty and error states in context | *(closed — `D-015`)* The library covers **28 of 30** declared states (`G3-9`), and each is drawn **in context** on its route family’s anatomy on the **States in context (G5)** Figma page. The ledger declares states per family, not per route, so one representative screen per family × state is the complete set — 88 combinations, not 11,000 frames. |
| AI agents and email suppression | Two CRM-configuration routes not given their own frames; they follow the settings pattern already designed |

## 8. Risks

| # | Item | Blocks |
|---|---|---|
| W5-1 | *(closed 28-Aug-2026, `D-017`)* — `Q-007` is answered: `accent/500` is `#3D5AFE`, the hue the product already ships. The Figma file paints that ramp (`accent/600` `#3149CE` is the selected-state step read on the nav rail and tab underline), so this no longer blocks sign-off. Confirmed against `G3-DESIGN-SYSTEM.md:41`, `G6-DART-DESIGN-SYSTEM.md:171`, `README.md:44` and `figma-variables.json`. | Closed — `D-017` |
| W5-2 | *(re-scoped 4-Sep-2026, `D-293`)* — **the screen does not claim one.** A scan of every Audit-log frame for retention language returns **zero** matches, so what is drawn is already truthful. Nothing in the code sets a retention period either, so the question is real — but it is a **product/legal policy decision about what the system should do**, not a defect in these frames, and it does not gate the drawing. | Product decision — does not gate the frames |
| W5-3 | *(defect fixed 4-Sep-2026, `D-293`)* — the assumption was not merely assumed, it was **drawn as data**: nine card rows read `Received 24 Aug · Due 23 Sep` and so on, each exactly thirty days on, while `dpdp_requests` has **no due column**, `dpdp_dsr_page.dart` contains no `Due` string, and the same frames carry the note *“there is no countdown”*. The invented Due is removed; the desktop table never had it. **The screens now make no statutory claim**, so the number is a product question about whether a deadline should exist — not a design blocker. | Product decision — does not gate the frames |
| W5-4 | *(resolved 28-Aug-2026, `D-040`)* — `org-structure` is **Team**, not Setup. `app_shell.dart` puts `departments` and `designations` in the `organization` nav group with Employees, Branches and Users, so the W2 frames' Team rail was correct and `ia-model.json` was the outlier; it now reads `"zone": "team"`. No frame needs reshelling. **`D-347` (6-Sep-2026): that edit had not in fact been made — `tools/ia-model.json` still read `"zone": "setup"` nine days later, and because `G2-IA-AND-NAVIGATION.md` is generated from that file, the approved IA document printed the stale value. Applied for real; `check-ia-coverage` now returns the outcome `D-040` predicted.** | — |
