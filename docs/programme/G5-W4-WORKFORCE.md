# G5 · Wave 4 — Workforce

> **APPROVED FOR IMPLEMENTATION — owner sign-off 8 September 2026 (`D-362`).** All eight G5 waves
> are signed off: W1 37 · W2 102 · W3 24 · W4 83 · W5 114 · W6 85 · W7 17 · W8 10 = **472
> screens**. This wave is **83 screens** of that total. Everything below this banner is the
> audit record of how the wave reached approval — it is history, not a gate. Implementation still
> takes its visuals from the Figma frames named in this brief and nowhere else
> (`PROHIBITED-UI-SOURCES.md`); the repository stays the functional authority.

> **NOT READY TO IMPLEMENT (29-Aug-2026, `D-044`).**
> *(This heading is history — **superseded, see the update at the end of this banner**.)* Reconciled against the code with the
> frames' verbatim text: **132 confirmed divergences**, the most of any wave. Several are
> statements to an employee about their own attendance and pay:
>
> - **"PUNCH IN — Available inside the branch area"** — the button is never gated on the
>   geofence. Outside the fence it stays green, enabled and labelled PUNCH IN; the **server**
>   rejects the tap with 422. And the gate is a per-employee switch that an admin can turn off.
> - **The whole "OUTSIDE GEOFENCE" screen does not exist.** Its copy is the post-rejection
>   snackbar, and its "Request a correction" button cannot work: a correction needs an
>   `attendance_record_id`, and a blocked day has no punch to correct.
> - **"A late fine of ₹100.00 has been applied by your branch policy"** — the fine ladder is on
>   the **shift**, not the branch. Two people at one branch on different shifts are fined
>   differently. The screen names the wrong authority for a deduction from someone's pay.
> - **My payslips showed rupee amounts.** That route shows no money at all, by schema and by an
>   explicit rule in its own file: *"No money is ever shown here — only the period + publish
>   state."*
> - **"A balance of 0 does not block an application — the approver decides"** — it blocks,
>   twice, before any approver sees it. **"Withdrawing returns the days to your balance"** —
>   withdrawing touches no balance row.
>
> Every one is listed with its file:line in [`w456-divergences.json`](w456-divergences.json).
>
> ~~**NOT READY TO IMPLEMENT.**~~ **That blocker closed the next day, and this banner never caught
> up (`D-357`, 7-Sep-2026)** — the same defect `D-348` found on W2, in three more waves.
> `D-044` found 132 divergences here on **29-Aug**. [`w456-fix-plan.json`](w456-fix-plan.json)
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

**Status:** **complete — 83 screens** across five bands · **Date:** 28 August 2026 · Figma file
`bIRI07j8SI8A8AOzCxHGfg`, page **W4 — Workforce (G5 wave)**

Follows the mandatory vertical-slice brief in the approved baseline, Appendix A.

## 1. Identity

| Field | Value |
|---|---|
| Wave | W4 — Workforce |
| Capabilities | Punch in/out · My attendance · My corrections · My leave · My trips · My payslips · My assets · Correction, leave and trip approvals · Leave balances · Live map · Trip history · Asset custody |
| Zones | **Today** (the employee's own) and **Team** (the manager's) |
| Routes | 26 of the 28 workforce routes. `/app/reports/*` is **Insight** and belongs to W6; `/app/shifts*` is **Setup** and belongs to W5. |
| Why this wave matters | It contains the **most-used screen in the product**. Punch in/out is opened twice a day by every employee, usually on a phone, often on a bad connection, in a corridor. |

`attendance/register` was designed in the G4 pilot and is **not rebuilt here**.

## 2. Screens

| Band | Count |
|---|---:|
| Mobile 390 | 26 |
| Mobile 390 · dark | 26 |
| Desktop 1280 | 12 |
| Desktop 1280 · dark | 12 |
| Tablet 834 | 7 |

The **Today** zone is designed mobile-first and has no desktop band of its own — an
employee punching in is on a phone. The **Team** zone is desktop-first, because an
approver works through a queue, and carries tablet and mobile bands because
approving from a phone is ordinary.

Punch in/out alone accounts for **ten** of the mobile screens, because its states
are not decoration: not punched in, working, **working after shift end**, on break,
outside the geofence, location blocked, saved offline, day ended, and late with a
fine, and the rate-limit cooldown that flips the button to `WAIT 12s`. The
after-shift-end state was missed in the first pass and is the one an ordinary
employee uses to close an ordinary day — see §5.

## 3. Functional contract

Taken from `punch_result.dart`, `punch_in_out_page.dart`, `correction.dart`,
`leave_request.dart` and `movement_request.dart` — not from any screenshot.

- **The punch FSM is `not_punched_in | punched_in | on_break | punched_out`** — the values the day's state can hold. A punch *response* (`PunchResult.state`) carries only the three post-action ones.
- **The `punch-out` endpoint always starts a break; only `end-day` closes the day**, and `end-day` is always confirmed. The server is authoritative on both.
- **The PUNCH OUT button is not the endpoint.** `_isAfterShiftEnd` (`app/lib/pages/app/punch_in_out_page.dart:369`) routes the same button two ways: during the shift it calls `punch-out` (a recoverable break); once the shift end has passed it calls `end-day` behind an "End your day?" confirm. That is how an ordinary employee finishes an ordinary day.
- **On an overnight shift the flip never fires.** When the shift end is at or before its start the guard returns false, so the button keeps starting breaks and the day is closed from the End day action — a clock past midnight cannot tell the two apart.
- **The server is authoritative.** It decides the branch, the geofence result and any late fine. The distance the phone shows is informational only.
- **A late fine is a string** (`'100.00'`), displayed verbatim and never re-parsed.
- **Offline punches are queued, not confirmed.** `PunchResult.queued` means the punch is on the phone and will sync; no status, time or fine exists yet.
- **Corrections are two-tier**: `pending → branch_approved → applied`, with `branch_rejected` and `company_rejected` as terminals. A branch approval does **not** change attendance.
- **The monthly correction cap counts rejected requests too.**
- **`patternWeekCount`** is a server rolling-seven-day count per employee, correct across every page of the queue.
- **Leave** is `pending | approved | rejected | cancelled | withdrawn`.
- **A movement request and a trip session are two state machines**: request `pending | approved | rejected | cancelled`; session `active | completed | force_stopped | auto_completed`.
- **An owner has no personal "Me" surface**, but there is no single landing for one either. Each personal route redirects an owner to that domain's **manage** surface: `/app/attendance` and `/app/my-payslips` ⇢ `/app/org`; `/app/leave`, `/app/leave/history` and `/app/leave/balance` ⇢ `/app/leave/queue`; `/app/movement/my` ⇢ `/app/movement/queue`; `/app/attendance/corrections` ⇢ `/app/attendance/corrections/queue`. The Today zone therefore does not exist for an owner and is absent from their rail rather than empty.

## 4. Design decisions worth recording

**The button is the screen.** Punch in/out is one decision. Everything else on it —
branch, shift, distance, worked time — is context arranged around a single target
big enough to hit without looking.

**The weight follows the endpoint, not the label.** The first draft painted PUNCH
OUT in the danger colour while printing "this starts a break — it does not end your
day" inside it: the control contradicted its own label and spent the destructive
colour on the reversible step. The correction is not simply "PUNCH OUT is never
red" — it is that **the same button is two different actions**. During the shift it
starts a break and is ordinary; after the shift end it calls `end-day`, and there it
is red, says "your shift is over — this ends your day", and drops the separate End
day link so the same irreversible action is not offered twice under two names. This
is the rule W6 later settled in general form: the destructive treatment marks an
action that removes an option you currently have.

**A reason must never be printed inside a disabled control.** Three states disable
the punch button — outside the geofence, permission blocked, waiting to sync — and
each explained why *inside* the button, where the text inherits disabled ink. The
reason is exactly the part that must be readable, so it sits beneath the button in
ordinary secondary text.

**A blocked screen names the way out.** Outside the geofence offers "Retry
location", "Request a correction", and a sentence about asking for a movement
entry. Permission blocked gives the three OS steps and a Retry. Neither is a dead
end with an apology.

**A queued punch is never celebrated.** The offline state shows no status, no
worked time and no fine, because none exist yet — only what the phone recorded and
the fact that the server will decide. Showing a confirmed-looking punch the server
has not seen is how an employee discovers a missing day a month later.

**The correction cap says that rejections count.** The model's own comment asks for
this, to avoid a "why am I being punished" moment. The banner reads: *every request
counts towards this limit, including ones that were rejected.*

**"Branch approved" is stated as not-yet-done** — on the employee's list and on the
approver's queue. A two-tier approval that looks like a one-tier approval leaves
both sides believing the attendance has changed when it has not.

**The overlap is the leave decision, so it is on the leave queue.** *"3–4 September
already has 2 people off in this branch. Approving the first request below would
make it 3 of 9."* An approver should not have to open four other screens to answer
the only question they are being asked.

**"Last fix 6 min ago" is a stopped phone, not a stationary person.** The live map
says so, because the alternative reading is an accusation.

**Auto-completed and force-stopped are named on trip history.** A distance figure
from a trip the system closed at 20:00 is not the same as a completed journey, and
the row says which it was.

**Custody changes only when it is recorded.** Stated on both the employee's asset
list and the admin's custody table, because the assumption otherwise is that
handing an item to a colleague transfers it.

### Reflow rules this wave established

**An approvals queue whose Approve button is off-screen is not an approvals
queue.** At 834 the six-column table could not fit its actions, so the queue
becomes a **card list**: identity, then the deciding facts on one meta line, then
status and actions on their own row. Nothing is dropped — only re-laid.

**At 390 the card footer stacks.** A status chip and two buttons cannot share a row
at 390 without the buttons falling below a thumb. The chip keeps its own width;
only the actions take the full width.

## 5. Defects found by looking

**The most common punch state was missing.** The first pass designed eight states and
printed "This starts a break — it does not end your day" on all of them. But
`_isAfterShiftEnd` (`punch_in_out_page.dart:369`) flips the same button to `end-day`
once the shift end has passed — which is how an ordinary employee closes an ordinary
day. Eight carefully-drawn edge cases, and the routine path was the one that was
wrong. Found by an audit reading the brief against the page, not by looking at the
screens. The during-shift copy is now scoped ("Before your shift ends this starts a
break") and the ninth state is designed.

**A key/value row starved its own value.** "32m across 2 breaks" broke to one word
per line because the key was on FILL and the value on HUG. Thirty rows across the
punch screens now use key HUG → FILL spacer → value HUG, so neither side can starve
the other. Same defect class as W6's "Pay slip s".

**The selected radio had no mark.** It was distinguished only by a heavier blue
ring — state carried by colour and stroke weight alone (SC 1.4.1). A bare `ELLIPSE`
cannot hold a child, so the control is now a round auto-layout frame that centres a
dot, which also fixes the alignment of the unselected one.

**Two zone headings rendered with nothing under them.** INSIGHT and SETUP announced
themselves and offered no destinations — the same defect `check-ia-coverage`
enforces against on the shell. Both now carry their real leaves.

**Chips were classified by their words.** Converting the tablet tables, a cell was
called "actions" if its text matched `Approve|Reject|View|…` — so the chip reading
**"Approved"** matched `Approve`, and every approved row silently lost its status
chip. Identity comes from the **component**, never the copy: a chip is an instance
of the Status chip set. A second pass then found duplicates, because the
already-has-a-chip guard checked only direct children while a preserved chip sat
one level deeper.

**Eight orphan nodes on the page root.** A divider built inside the shell helper was
never appended, so each screen leaked a 1px rectangle onto the canvas. It surfaced
as a crash on `findOne` — Figma nodes **throw** on unknown property access, so a
truthiness guard like `node.findAll ? … : …` is itself the crash. Branch on
`node.type`.

## 6. Verification

| Check | Result |
|---|---|
| Frames on the wave page | 61 |
| Raw (non-variable) solid fills | **0** |
| Detached instances | **0** |
| Overflow sweep | run after every batch |
| `check-contrast` | 78/78 across both modes at sign-off. The suite has since grown to **100/100** (`D-013` added five control-boundary pairs, `D-026` six more); this wave re-passes under it. |
| `check-ia-coverage` | PASS |
| `check-ui-sources` | PASS |

Visual: every screen screenshotted during construction.

## 7. Remaining

| Item | Note |
|---|---|
| Tablet dark | Desktop and mobile carry dark bands; tablet does not, consistent with W2 and W3 |
| Empty and error states in context | *(closed — `D-015`)* The library covers **28 of 30** declared states (`G3-9`), and each is drawn **in context** on its route family’s anatomy on the **States in context (G5)** Figma page. The ledger declares states per family, not per route, so one representative screen per family × state is the complete set — 88 combinations, not 11,000 frames. |

## 8. Risks

| # | Item | Blocks |
|---|---|---|
| W4-1 | *(closed 28-Aug-2026, `D-017`)* — `Q-007` is answered: `accent/500` is `#3D5AFE`, the hue the product already ships. The Figma file paints that ramp (`accent/600` `#3149CE` is the selected-state step read on the nav rail and tab underline), so this no longer blocks sign-off. Confirmed against `G3-DESIGN-SYSTEM.md:41`, `G6-DART-DESIGN-SYSTEM.md:171`, `README.md:44` and `figma-variables.json`. | Closed — `D-017` |
| W4-2 | *(answered by the repository 4-Sep-2026, `D-292`)* — **the provider is Google Maps and it shipped.** All three map surfaces render a real `GoogleMap` (`movement_live_map.dart:633`, `branch_map.dart:111`, `movement_trail_map.dart:268`) from `google_maps_flutter` (`pubspec.yaml:86`), with keys provisioned for web (`web/index.html:42`) and Android (`AndroidManifest.xml:133-135`); the backend is on the same platform (`roads.js:17`). The “placeholder canvas” is a **test-only seam** — `MovementLiveMap.debugDisableMap` defaults to `false` and is set true only in tests. Attribution is drawn by the SDK, so it is not an open variable either. | Answered — `D-292` |
| W4-3 | *(closed)* — holidays (`/app/holidays`) and leave types (`/app/leave-types`) are Setup-zone configuration and were **designed in W5** with the rest of Workforce policy, not deferred to W6. | Closed — delivered in W5 |
