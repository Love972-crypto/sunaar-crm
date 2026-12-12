# G5 · Wave 6 — Insight & Money

> **APPROVED FOR IMPLEMENTATION — owner sign-off 8 September 2026 (`D-362`).** All eight G5 waves
> are signed off: W1 37 · W2 102 · W3 24 · W4 83 · W5 114 · W6 85 · W7 17 · W8 10 = **472
> screens**. This wave is **85 screens** of that total. Everything below this banner is the
> audit record of how the wave reached approval — it is history, not a gate. Implementation still
> takes its visuals from the Figma frames named in this brief and nowhere else
> (`PROHIBITED-UI-SOURCES.md`); the repository stays the functional authority.

> **NOT READY TO IMPLEMENT (29-Aug-2026, `D-044`).**
> *(This heading is history — **superseded, see the update at the end of this banner**.)* Reconciled against the code with the
> frames' verbatim text: **104 confirmed divergences**. On a wave about money, several state
> the wrong amount or the wrong mechanism:
>
> - **"The amount above is taken from the next run that is computed, and appears on the payslip
>   as a named deduction."** The payslip PDF has **no loan row**. Recovery is also capped at net
>   pay rather than taken in full, and the resolver excludes whole classes of employee — three
>   wrong facts in one sentence, about money owed.
> - **"38 GB of 50 GB"** — there is no storage cap, and the endpoint that produces the figure
>   refuses to invent one on purpose.
> - **"63 of 100 seats"** — the Growth plan caps users at 50, so 63 active users cannot exist
>   on it.
> - **"The message count above is what you sent"** — it counts only the sends that were
>   billable.
>
> Every one is listed with its file:line in [`w456-divergences.json`](w456-divergences.json).
>
> ~~**NOT READY TO IMPLEMENT.**~~ **That blocker closed the next day, and this banner never caught
> up (`D-357`, 7-Sep-2026)** — the same defect `D-348` found on W2, in three more waves.
> `D-044` found 104 divergences here on **29-Aug**. [`w456-fix-plan.json`](w456-fix-plan.json)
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

**Status:** **complete — 85 screens** across five bands · **Date:** 28 August 2026 · Figma file
`bIRI07j8SI8A8AOzCxHGfg`, page **W6 — Insight & Money (G5 wave)**

Follows the mandatory vertical-slice brief in the approved baseline, Appendix A.
This is the **final wave of G5**.

## 1. Identity

| Field | Value |
|---|---|
| Wave | W6 — Insight & Money |
| Zones | **Insight** and **Money** |
| Capabilities | Reports home · Working hours · Overtime · Funnel · SLA breach · Custom report builder · Scheduled & shared reports · Payroll runs · Payroll run register · Mark paid · Payroll groups · Loans, arrears & settlements · Billing & usage |
| Why this wave matters | Money screens commit things that cannot be taken back, and report screens are read as verdicts on people. Both fail by being *believed too easily*. |

Call report was designed in **W3** and is not rebuilt here.

## 2. Screens

| Band | Count |
|---|---:|
| Desktop 1280 | 23 |
| Desktop 1280 · dark | 23 |
| Tablet 834 | 13 |
| Mobile 390 | 13 |
| Mobile 390 · dark | 13 |

The desktop band carries ten screens the frame-coverage walk of 30-Aug-2026 found
undrawn: Sales reports, Daily punch, Leave taken, Corrections, Source performance and
Agent productivity under Insight, and Payroll history, Plan usage, WhatsApp usage & cost
and Embed dashboards under Money.

## 3. Functional contract

From `payroll_run.dart`, `payslip.dart` and the IA model.

- **A run is one period × one scope.** `branch_id NULL` means the whole tenant.
- **The state machine is `draft → finalised → paid`.** De-finalising undoes a finalise. **A paid run is irreversible.**
- **The `totals` jsonb carries a SKIP-and-FLAG `excluded[]` list.** People the recompute could not price are *skipped*, not guessed at — and therefore not paid.
- **Modules are `Monthly Payroll` and `Monthly Payroll (without Compliance)`**; scope categories are `group_scoped | all_branches | branch`.
- **A payslip row carries no money.** It is a pointer into a private bucket plus a **short-lived presigned URL minted per request**, which is `null` when storage is unconfigured or no file exists yet.
- **Report scope is server-side.** A report returns only the rows the caller may see; the filter narrows, it never widens.

## 4. Design decisions worth recording

**The skipped list is the headline, not a footnote.** A payroll run that silently
omits two people produces two unpaid employees. The draft run leads with a red
banner naming them and why — *"no salary structure for this period"*, *"joined 29
Aug — after the period end"* — each with a Fix. Skipping is correct behaviour (the
run must not invent a salary); being quiet about it is not.

**Say which step is the point of no return.** The runs list states it once:
*"Finalising can be undone. Marking a run paid cannot."* Without that, "finalise"
reads as the scary one and people avoid the step that is actually safe.

**Name the alternative to the irreversible action.** The mark-paid dialog says a
later error becomes an **arrears entry in a later run** — never an edit to this one.
An irreversible action with no stated alternative gets postponed, and a postponed
payroll is its own failure.

**The destructive treatment marks an action that removes an option you currently
have** — not only one that deletes data. This settles the question W4 opened with
*End day*. Marking a run paid removes re-open, recompute and edit, so it carries the
weight; **Finalise** does not, because it is reversible. The first draft of this
screen had "Mark paid" as an ordinary primary button directly under the sentence
"This cannot be undone", which is the same contradiction W4's red PUNCH OUT had, in
reverse.

**Hours are never shown without hours expected.** A report of hours worked alone is
read as a verdict. Expected hours already exclude holidays, weekly offs and approved
leave, so a short month stops looking like a short worker.

**Overtime is recorded, not approved.** The report says so at the top. It shows what
1.5× *would* cost while stating that nothing here authorises a payment — the
decision belongs to the run.

**"Lost" is a pipeline column but not a funnel bar.** `lifecycle_stage` is a
five-value ladder and the **board** (W2) shows all five, because a lost deal is a
record you still need to reach. A **funnel** is different: it measures how many
survive each step, and `lost` can happen at any step, so drawing it as a bar below
`won` would double-count everyone above it. It is therefore counted beside the
funnel with its reasons. Same stage, two instruments, two correct answers — and the
funnel says so on the screen rather than leaving a reader to reconcile it.

**The SLA report names a staffing cause before a performance one.** 61 of 84 breaches
arrived between 19:00 and 09:00, when nobody was rostered. Leading with the raw
breach count would put that on the agents.

**WhatsApp is charged by conversation, not by message.** Stated on Billing, because a
tenant reading a message count as their bill will be surprised by the invoice every
month.

**Recovery happens inside the run.** The loans screen says the amount is taken
automatically and appears on the payslip as a named deduction — *do not also deduct
it by hand*. That sentence exists to prevent a double deduction, which is the
failure this screen actually has.

**A shared report link is not signed in as its viewer.** Scheduled & shared states
that a link shows a fixed snapshot to anyone holding it, does not re-check
permissions, and can be expired. Revoking stops the link; anything already
downloaded stays downloaded.

**Moving someone between payroll groups does not rewrite a finalised run.** A
finalised run keeps the rules it was computed under.

### Reflow rules this wave established

**A chart scrolls in place rather than being squeezed.** The line chart's narrowest
variant is 520px. At 390 it sits in a clipping scroller at its natural width instead
of being compressed into a plot nobody can read.

**A dialog becomes a full-width sheet at 390.** It is not centred in space it does
not have.

**Key/value rows stack below the tablet band.** A row with the label on FILL and the
value on HUG collapses the *label* when the value is long.

## 5. Defects found by looking

**"Payslips" rendered as "Pay slip s".** The mark-paid dialog's key/value rows put
the label on FILL, so a long value squeezed the label to about 30px and broke it
mid-word. **A label that cannot survive its own value is not a label** — those rows
now stack at 390.

**Stacked rows drew on top of each other.** Turning a horizontal container vertical
leaves it at the horizontal row's *fixed* height. This is the **third** appearance of
this exact bug (W5 card footers, W6 dialog rows), so the overflow sweep was widened
to cover every vertical auto-layout frame whose content exceeds its fixed height —
including inside dialogs, which had been excluded. Re-run across W4 and W5
afterwards: both clean.

**`indexOf` returned −1 on a nested table.** The card transform assumed the table was
a direct child of `Content`; on the report builder it lives inside the preview card.
Re-parent against the node's **own** parent, never an assumed ancestor.

**The chart component fix paid off here.** Because W3 neutralised its defaults, every
chart in this wave had to be titled explicitly — and the Working-hours chart reads
*"Hours worked against hours expected"* rather than inheriting an attendance caption.

## 6. Verification

| Check | Result |
|---|---|
| Frames on the wave page | 65 |
| Raw (non-variable) solid fills | **0** |
| Detached instances | **0** |
| Orphans on the page root | **0** |
| Overflow sweep | 11 containers repaired, then clean; W4 and W5 re-swept clean |
| `check-contrast` | 78/78 across both modes at sign-off. The suite has since grown to **100/100** (`D-013` added five control-boundary pairs, `D-026` six more); this wave re-passes under it. |
| `check-ia-coverage` | PASS |
| `check-ui-sources` | PASS |

## 7. Remaining

| Item | Note |
|---|---|
| Tablet dark | Consistent with W2–W5: desktop and mobile carry dark, tablet does not |
| Empty and error states in context | *(closed — `D-015`)* The library covers **28 of 30** declared states (`G3-9`), and each is drawn **in context** on its route family’s anatomy on the **States in context (G5)** Figma page. The ledger declares states per family, not per route, so one representative screen per family × state is the complete set — 88 combinations, not 11,000 frames. |
| Report embed (`/app/reports/embed`) | The shared-link rule is designed on Scheduled & shared; the embedded view itself has no frame |

## 8. Risks

| # | Item | Blocks |
|---|---|---|
| W6-1 | *(closed 28-Aug-2026, `D-017`)* — `Q-007` is answered: `accent/500` is `#3D5AFE`, the hue the product already ships. The Figma file paints that ramp (`accent/600` `#3149CE` is the selected-state step read on the nav rail and tab underline), so this no longer blocks sign-off. Confirmed against `G3-DESIGN-SYSTEM.md:41`, `G6-DART-DESIGN-SYSTEM.md:171`, `README.md:44` and `figma-variables.json`. | Closed — `D-017` |
| W6-2 | *(answered by the repository 4-Sep-2026, `D-292`)* — **the shipped system has no locale or currency configurability at all** — not per tenant, per user, per env or in app config — so this is not an open decision, it is a described behaviour. Two corrections the review insisted on: the repo keeps a **deliberate split** (money in Indian grouping, counts not), and `inr_format.dart:11-19` adds decimals only conditionally, so `₹1,23,456.00` is not the universal rendering the row assumes. Whether to fund i18n is a forward-looking product call and does not gate these frames. | Answered — `D-292` |
| W6-3 | *(answered by the repository 4-Sep-2026, `D-292`)* — **300 seconds.** Five minutes is hardcoded at all three — and only three — places a payslip URL is minted, in `backend/src/routes/payslips.js` (`:212`, `:256`, and the third mint site). The screens can state it today. Whether five minutes is the *right* number is a product judgement that does not block the drawing. | Answered — `D-292` |
| W6-4 | *(answered by the repository 4-Sep-2026, `D-292`)* — **and the premise is inverted.** The multiplier is decided, shipped and marked **LOCKED** in the payroll engine: `payrollRun.js:136-138` sets `DEFAULT_OT_WEEKDAY_MULT = 1.5` and `2.0` for weekend/holiday, per-group overridable. It is **not applied on the overtime report at all** — the report counts hours, it does not price them. Adversarial review added one fact worth drawing correctly: **overtime payout is OFF by tenant default**, so a default tenant pays no overtime. | Answered — `D-292` |
