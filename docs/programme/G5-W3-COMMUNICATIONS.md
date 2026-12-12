# G5 · Wave 3 — Communications

> **APPROVED FOR IMPLEMENTATION — owner sign-off 8 September 2026 (`D-362`).** All eight G5 waves
> are signed off: W1 37 · W2 102 · W3 24 · W4 83 · W5 114 · W6 85 · W7 17 · W8 10 = **472
> screens**. This wave is **24 screens** of that total. Everything below this banner is the
> audit record of how the wave reached approval — it is history, not a gate. Implementation still
> takes its visuals from the Figma frames named in this brief and nowhere else
> (`PROHIBITED-UI-SOURCES.md`); the repository stays the functional authority.

**Status:** **complete — 24 screens** across five bands · **Date:** 28 August 2026 · Figma file
`bIRI07j8SI8A8AOzCxHGfg`, page **W3 — Communications (G5 wave)**

Follows the mandatory vertical-slice brief in the approved baseline, Appendix A.

> **Every route in this wave was reconciled against the code (29-Aug-2026, `D-042`).**
> The check confirmed **39 functional divergences**, of which **15 touch privacy, consent or
> compliance** — the highest of any wave so far. All are resolved: corrected in place, redrawn,
> or added where the design had dropped something the product does.
>
> | Route | What was wrong |
> |---|---|
> | `/app/calls` (Android call log) | **The privacy rule was false.** "Only calls to and from saved CRM contacts are uploaded" — no such filter exists anywhere; the boundary is the office SIM, an admin can switch it off, and the screen also uploads recording audio. The office-SIM control, the screen's real privacy gate, was missing and is now drawn |
> | `/app/calls` · OS permission denied | Same false rule, plus an invented "log a call by hand" escape that the product does not have, and an "Open Android settings" action where the code fires an in-app permission request |
> | `/app/calls/coaching-queue` | **The consent rule was false and unknowable.** The queue is `is_important = TRUE`; no `disclosure_*` column records that the customer heard anything. Also invented a Reviewed/Reopen lifecycle and showed one filter where six plus a search exist |
> | Coaching → **Call notes & feedback** | Was drawn as a **recording player** — waveform, transport, `1.5×`, timestamped "marked moments". A coaching row opens `CallNotesSheet`; none of that exists there. Redrawn as the sheet that opens |
> | `/app/calls/sync-health` | Threshold said 24 hours (`SYNC_STALE_HOURS = 1`) with two degraded tiers where one exists; a Device column the heartbeat never captures; a "Calls today" column the endpoint never returns; an admin "Send nudge" that does not exist. The route's real four-tab surface was missing and is now drawn |
> | `/app/calls/report` | "Median talk time" (no median exists in the product), a split missed figure the API does not return, an invented "Schedule" action, a monthly chart over an IST-day series. The **Recording coverage** KPI — the compliance-relevant one — had been dropped and is now shown |
>
> One reported divergence did **not** survive checking: a claimed tab strip across the call
> routes. Each route is its own frame with its own page title; there is no tab strip.

## 1. Identity

| Field | Value |
|---|---|
| Wave | W3 — Communications |
| Capabilities | `calls`, `call-sync-health`, `call-coaching`, `call-report` |
| Zones | **Work** (Call log) · **Team** (Call coaching, Call sync health) · **Insight** (Call report) — per `tools/ia-model.json`. Each screen's rail shows its own owning zone active. |
| Routes | `/app/calls`, `/app/calls/sync-health`, `/app/calls/coaching-queue`, `/app/calls/report` |
| Why this wave matters | It is the **first real test of platform-conditional destinations** — one screen exists only on Android, another only on web for one role. |

## 2. Screens

| Band | Count |
|---|---:|
| Desktop 1280 | 4 |
| Android 390 | 2 |
| Tablet 834 | 4 |
| Dark (desktop + Android) | 6 |
| Mobile 390 + Mobile 390 · dark | 8 |

Call report · Call sync health · Call coaching · Call notes & feedback · Call log ·
Call log · OS permission denied.

| Screen | Note |
|---|---|
| Call report | Stats + fluid bar chart + metrics table |
| Call sync health | Device trust; the failure is stated before the data |
| Call coaching | Review queue of manually flagged calls; the audit rule is on the screen |
| Call log | **Android 390 only** — reads the phone's own call log; has no web form at all |
| Call notes & feedback | What a coaching row actually opens (`CallNotesSheet`): notes list + feedback composer. A drawer over the queue; a full screen at 390. **Not a player** — see `D-042` |
| Call log · **OS permission denied** | The screen's most likely first render |

## 3. Functional contract — the platform rules

These come from the router guard and are the reason this wave is interesting:

- **`/app/calls` is Android-only.** It reads the device call log through a MethodChannel. On web the guard redirects to `/app`. The destination is therefore **absent from the rail on web — not disabled**, because there is nothing there to enable. Every desktop screen in this wave shows a rail without it.
- **`/app/calls/report` is manager-tier everywhere, and additionally open to a plain agent on web only** (owner rule, 22-Jul-2026). On Android that agent already has the richer on-device Call log, so the report is redundant there.
- **`super_admin` is never call-tracked.** `/app/calls` redirects them to `/app/calls/sync-health` — the oversight surface they actually own.
- Every figure on the Call report is **server-scoped**: a plain agent's request returns only their own rows. The screen does not filter; the server does.

## 4. Design decisions worth recording

**The sync-health screen leads with the failure, not the data.** "2 devices have not synced
in the last hour. Call reports for those agents are incomplete until they do — the numbers
are not wrong, they are missing." A dashboard that shows a low call count without saying the
device is silent teaches the manager to distrust the wrong thing.

> The threshold is **one hour**, not 24: `const SYNC_STALE_HOURS = 1` in
> `backend/src/routes/calls.js:73` is the only boundary, and there is exactly **one**
> degraded bucket behind it, not a `Stale` / `Not syncing` pair. Corrected 29-Aug-2026
> (`D-042`); the brief had asserted 24 hours and two tiers, and the frames drew both.

**The Android call log states the privacy boundary at the top.** "Calls on your office SIM
sync — including numbers not saved in the CRM. Calls on your other SIM stay on your phone.
Where recording is on, the audio uploads too." This is the screen where a field employee
decides whether to grant the OS permission; the rule belongs there, not in a policy page.

> **This brief previously stated a guarantee the code does not give** — "only calls to and
> from saved CRM contacts are uploaded" — and the frames drew it. There is no CRM-contact
> filter anywhere in the pipeline: an unmatched number uploads with `customer_id = NULL`.
> The real boundary is the **office SIM**, it is switchable off by an admin
> (`OfficeSimState.disabled`), and before a SIM is picked every SIM is tracked. The screen
> also uploads recording **audio**, which the old rule never mentioned. Corrected
> 29-Aug-2026 (`D-042`). The office-SIM control — the screen’s actual privacy gate — is
> now drawn on the frame.

**Unlogged calls are the actionable rows, so they carry the action.** A missed call offers
"Call back"; an unknown number offers "Add as lead". A logged call offers nothing, because
nothing is needed.

**The audit note comes before the play button, not after.** A reviewer should know their
listening is being recorded against their name *before* they press play. In the player it is
the first thing in the drawer.

**The player is a drawer, not a dialog.** The reviewer is still working through a queue and
needs to see where they are in it — the footer says "this is 1 of 11" and offers Skip.

**The permission-denied state explains the consequences, not just the cause.** Three lines:
your calls do not reach the report so your numbers look lower than they are; your manager
sees your device as "Not syncing"; you can still log a call by hand. A permission prompt that
only says "grant access" gives a field employee no reason to.

**A status line must never survive the state it describes.** The permission-denied screen
first shipped with "Synced 4 min ago" still in its top bar, directly contradicting "Call log
access is off". It now reads "Not syncing" in the danger token.

### Reflow rules this wave established

**~~A collapsed rail must re-centre its icons.~~ WITHDRAWN 30-Aug-2026 — there is no rail at
834.** The rule was sound but the premise was not: `responsive.dart:100` makes `useMobileNav`
true at or below `Responsive.tablet` (900), and `app_shell.dart:418` keys the whole shell off
it, so at 834 the app draws the mobile bottom nav and hides the desktop rail entirely. The
collapsed-rail treatment this paragraph described renders on no screen. See `D-051`; the rule
still holds wherever a rail genuinely collapses, which on this contract is nowhere.

**The drawer narrows; it does not shed parts.** At 834 the player is 440 wide and
still carries the audit line, the waveform, the note and the marked moments. What
gives way is the title, which truncates rather than sliding under the close button.

**At 390 the player stops being a drawer.** There is no "beside" at 390, so it
becomes a screen — and the queue position the drawer showed in its footer moves
into the title bar (`Recording · 1 of 11`) so that context is not simply dropped.

**A five-column metrics table cannot survive 390.** The Call report table becomes a
list: identity on its own line, the three numbers labelled beneath it. The stat
tiles pair into two rows of two rather than stacking into four, because stacking
loses the side-by-side comparison the tiles exist for.

**A card sliced by the bottom nav reads as broken, not as scrollable.** The mobile
artboards grow to their content (Call report is 1325 tall) with the nav pinned
last, so a reviewer sees the whole design instead of a cropped one.

**Coaching states how a call got here, and the audit rule.** Calls appear when someone flags
them for review — with or without a recording — and playback is written to the audit trail
against the reviewer's name.

> **The consent half of this rule was false and is removed.** The queue predicate is
> `cl.is_important = TRUE` (`backend/src/routes/calls.js:1099`) with no disclosure term in
> it. And "both parties heard" is not merely unimplemented, it is **unknowable**: every
> `disclosure_*` column is a one-sided agent attestation, so nothing records that the
> customer heard anything. Disclosure is also conditional — required for regulated
> industries or an explicit tenant opt-in, not universal. The **audit** half was checked
> and kept: `calls.js:1344` writes it in a SAVEPOINT so an audit failure cannot break
> playback. Corrected 29-Aug-2026 (`D-042`).

## 5. A library gap this wave exposed

The `Data table row` component ends in a **Status chip**. A report table has no status — it
has a metric. An instance's structure cannot be changed in Figma, so the chip cell could not
become a text cell.

Added **`Data table row (metrics)`** and **`Data table header (metrics)`**: all-text, five
columns, numbers right-aligned so magnitudes line up, and the identity/metadata emphasis
baked in (name primary, code secondary) rather than corrected per screen the way W2 had to.

**The general rule this settles:** a table row component is defined by the *shape of its
last column*. Status tables and metrics tables are two components, not one with overrides.

### A second library defect: components inherit their first use's vocabulary

The `Chart — bar` component shipped with the title and subtitle of the screen it
was first built for — **"Present headcount by month · source: attendance
register"**. A new instance dropped onto the Call report therefore arrived
labelled with attendance words over call data, directly under a correct card
heading. Two titles, one of them wrong.

Before changing it, every existing instance was checked for reliance on that
default: W1 has no charts, W2 has three and all three override. The defaults are
now neutral placeholders (`Chart title`, `Scope · period · source`), the layers
are renamed `Title` and `Subtitle`, and the component description says why.

**Two rules this settles:**

- **A component's default content must be neutral.** Whatever it ships with is
  what the next wave inherits, and a chart that inherits another screen's title
  silently mislabels its data.
- **Never name a layer after its own string.** `Present headcount by month` as a
  layer *name* becomes unfindable the moment the string changes — which is exactly
  when you need to find it. Names are `Title` and `Subtitle` now.

## 6. Verification

Visual: every screen screenshotted during construction. Structural: assembled from library
instances bound to semantic tokens.

## 7. Remaining

| Item | Note |
|---|---|
| Empty and error states in context | *(closed — `D-015`)* The library covers **28 of 30** declared states (`G3-9`), and each is drawn **in context** on its route family’s anatomy on the **States in context (G5)** Figma page. The ledger declares states per family, not per route, so one representative screen per family × state is the complete set — 88 combinations, not 11,000 frames. |

## 8. Risks

| # | Item | Blocks |
|---|---|---|
| W3-1 | *(closed)* — the recording player is designed: waveform with a played/unplayed split, transport with ±10s and speed, coaching note, marked moments, and the audit note above the controls. |
| W3-2 | *(closed)* — the OS permission-denied state is designed, and states the consequences rather than only asking for the grant. |
| W3-3 | *(closed)* — tablet 834, dark and mobile 390 bands complete for every screen in the wave. |
| W3-4 | *(closed 28-Aug-2026, `D-017`)* — `Q-007` is answered: `accent/500` is `#3D5AFE`, the hue the product already ships. The Figma file paints that ramp (`accent/600` `#3149CE` is the selected-state step read on the nav rail and tab underline), so this no longer blocks sign-off. Confirmed against `G3-DESIGN-SYSTEM.md:41`, `G6-DART-DESIGN-SYSTEM.md:171`, `README.md:44` and `figma-variables.json`. | Closed — `D-017` |
