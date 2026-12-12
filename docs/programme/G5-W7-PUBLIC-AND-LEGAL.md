# G5 · Wave 7 — Public & legal

> **APPROVED FOR IMPLEMENTATION — owner sign-off 8 September 2026 (`D-362`).** All eight G5 waves
> are signed off: W1 37 · W2 102 · W3 24 · W4 83 · W5 114 · W6 85 · W7 17 · W8 10 = **472
> screens**. This wave is **17 screens** of that total. Everything below this banner is the
> audit record of how the wave reached approval — it is history, not a gate. Implementation still
> takes its visuals from the Figma frames named in this brief and nowhere else
> (`PROHIBITED-UI-SOURCES.md`); the repository stays the functional authority.

**Status:** **complete — 17 screens** across five bands · **Date:** 28 August 2026 · Figma file
`bIRI07j8SI8A8AOzCxHGfg`, page **W7 — Public & legal (G5 wave)**

Follows the mandatory vertical-slice brief in the approved baseline, Appendix A.
This wave exists because of `D-020`: `Q-002` had to be answered before G5 could be called
complete. It **supersedes** `W1`'s partial coverage of the same family — W1 had drawn `/`,
a legal template and the in-app mount at desktop and tablet only. Those seven frames now
sit on `Superseded — DO NOT IMPLEMENT`; this wave is the authority. See the correction row
in `D-020`.

## 1. Identity

| Field | Value |
|---|---|
| Wave | W7 — Public & legal |
| Zones | none — this surface sits outside the authenticated shell, except the `/app/legal/*` mount |
| Capabilities | Marketing landing · Privacy policy · Terms · Security · DPA · Grievance redressal |
| Routes | 11 ledger rows: `/` · `/privacy` · `/terms` · `/security` · `/dpa` · `/grievance`, and the five `/app/legal/*` mounts of the same pages |
| Why this wave matters | It is the only surface a stranger sees, and the legal pages are where a regulator or a customer's counsel starts. It is also the one place in the product where **compliance copy is the content**, so a layout that truncates or hides is not a cosmetic failure. |

## 2. Screens

Four templates, not six, because the five legal pages share one anatomy and the
Grievance render exists to show its one conditional action.

| Band | Count |
|---|---:|
| Desktop 1280 | 4 |
| Desktop 1280 · dark | 4 |
| Tablet 834 | 3 |
| Mobile 390 | 3 |
| Mobile 390 · dark | 3 |

The templates are **Landing**, **Legal document (anonymous)**, **Legal document
(in shell)** and the **grievance render** of the legal template — `/grievance` is the only
route that shows the Grievance Officer contact block, so it is drawn rather than implied. The last is a distinct template rather than a band of the second: the
`/app/legal/*` mount drops the marketing nav and footer and gains the rail or bottom nav
and a breadcrumb, because a signed-in user reaching Privacy from Setup needs a way back
to Setup, not to a marketing site.

## 3. Functional contract

From `app/lib/pages/legal/legal_scaffold.dart`, `app/lib/pages/landing/` and the route ledger.

- **`LegalScaffold` is the shared anatomy**: `title`, `lastUpdated`, `intro`, a list of
  `LegalBlock` (heading + paragraphs + optional bullets), an optional `contactEmail`, and
  optional Hindi copy.
- **The English / हिंदी toggle is a compliance affordance, not decoration.** It appears when
  `titleHi`, `introHi` and `blocksHi` are all supplied, which is the case on **all five**
  legal pages, and it exists for **DPDP §10.11**. A design that omits it removes the only
  route to the Hindi text.
- **`contactEmail` renders on `/grievance` alone** and resolves to a real `mailto:`, so it is
  an action, not a line of copy.
- **The landing nav is Features · Industries · Pricing · About**, in that order, plus Login and
  Sign up. The sections are hero, features, industries, pricing, about, closing CTA, footer.
- **The hero has exactly two actions: `Start for free` and `Login`.** There is no demo booking
  anywhere in the landing code.
- **The hero also carries an eyebrow** (`AI-POWERED CRM + HRMS`), a **trust-marker row**
  (`No credit card · 7-day trial on Starter · Made for India`) and a live **product preview**
  (`landing/product_preview.dart`) beside the copy.
- **Six features**: AI lead scoring · Visual pipeline · Built-in HRMS · WhatsApp & calls ·
  Smart automations · Reports & insights.
- **Four industries**, each with three tags: Real Estate · Edu-Tech · Loan / DSA · Jewellery.
- **Four plans, not three**: Free ₹0 · Starter ₹799 · Growth ₹999 · Enterprise ₹1,499.
- **Four about pillars**: Made for India · Grows with you · Honest pricing · Multi-tenant & secure.
- **Every route in this family is `Y` for every role including anonymous** — there is no
  permission branch to design, which is why the family declares only the eight universal states.

Only the **behaviour** was taken from those widgets. Their dark-gradient styling is legacy
visual treatment and is not a design source (`PROHIBITED-UI-SOURCES`).

## 4. Design decisions worth recording

**The readable column is capped at 680px, not at the band.** A legal paragraph set to
1,216px is measured at roughly 190 characters a line, which is about twice the width at
which people stop tracking back to the right line. The document centres in the band
instead. This is the first place `contentMax` reasoning from `D-016` shows up in a screen:
a band tells you the layout, it does not tell you the measure.

**The language toggle sits in the metadata row, not the nav.** It applies to *this
document*, and a control in the site nav reads as a site-wide language switch that the
product does not have — there is no app-wide localisation, only these five pages.

**The grievance contact is a button, not an email address in prose.** An address rendered
as text on a phone is something to transcribe; the ledger says the route exists so someone
can complain, and the design should not add a step to that.

**The five legal pages are one template.** Drawing `/privacy`, `/terms`, `/security`, `/dpa`
and `/grievance` as five screens would multiply the wave by five and prove nothing: they
differ only in `title`, `intro` and the block list, all of which are data. The template
names the one conditional slot.

**The template proves the ANATOMY, not the copy — do not implement its text.** This section
used to say the frame was *"drawn with `/privacy`'s content"*, and that claim was false
(`D-307`). The frame carries **four unnumbered blocks** and an intro that drops the consent
hook *"By using the Service, you agree…"*; `app/lib/pages/legal/privacy_page.dart` ships
**fourteen numbered clauses**. An implementer reading the frame as copy would ship the
paraphrase onto the real privacy page.

**The clauses live in `privacy_page.dart` and nowhere else.** They are not transcribed into
Figma on purpose: duplicating a legally-owned document into a file nobody maintains guarantees
drift the first time counsel edits the real one. What the frame is authoritative for is
layout — the 680px readable column, the metadata row, the language toggle, the block rhythm
and the one conditional contact slot (`Q-W7`, owner decision 6-Sep-2026).

**Dark mode is a mode swap, not a redraw.** Every fill on the page is bound to a Semantic
variable, so the dark frames are the light frames read in the other mode. This wave was the
first drawn entirely after `D-017`, so its primary action is the shipping brand hue.

### The landing frames were drawn twice

The first version of this wave invented its landing copy instead of reading
`app/lib/pages/landing/`. Three of its claims were **functionally wrong**: the nav was in the
wrong order, the hero offered a **`Book a demo`** action that exists nowhere in the product
and has no route, and pricing showed **three** plans when the product sells **four**. A
screenshot of the live site prompted the re-check; the screenshot itself is a prohibited
design source and **no visual treatment was taken from it** — the corrected content came
from the section widgets, which are the functional authority. The frames were rebuilt.

It is recorded here because the failure mode is the one this programme exists to prevent: a
design that looks finished and quietly specifies a button nobody can build.

### …and then the brief transcribed the one claim the widgets got wrong

This section used to state the trust-marker row as `No credit card · **14-day free trial** ·
Made for India`, copied from `hero_section.dart:213`. **The product does not sell a 14-day
trial.** The backend says so in its own comments — `routes/auth.js:1066` declares
`plan_key: z.enum(['free','starter'])` with the note *"starter = 7-day trial; there is NO
'trial' plan code"*, `mail.js:259` sends *"Your 7-day trial is over"*, and
`services/dunning.js:109` describes a **7-day** trial lapsing to Free. The only 14-day period
in the product is the **dunning grace** for lapsed paid subscriptions, which is a different
mechanism for a different audience.

The **frames were already right** — all five bands read `7-day trial on Starter` — but their
layer names still said `14-day free trial`, and this brief was written from the names. Names
and brief are corrected; **the application is not**, and is tracked as `CF-001` in
`g5-frame-audit.json`.

`D-045` found this same divergence on **29 August** and fixed the frames then — which is why they
were already right. The application has carried the wrong figure ever since. It is a one-line fix,
held only by the freeze on UI-facing code.

## 5. States

`ROUTE-ROLE-STATE-LEDGER` §5 declares eight states for this family — the universal set:
`loading · skeleton · empty · error · offline · timeout · permission-denied · success`.
All eight are provided by the **Async state block**, already drawn in the pilot and in
*States in context (G5)*. This wave therefore adds **no** new family × state combination to
the 88 in the coverage index.

`permission-denied` is declared but unreachable on this family in practice: every route is
`Y` for every role. It is left in place rather than argued away — the ledger is the
authority on what a route declares.

## 6. Verification

| Check | Result |
|---|---|
| Frames | **17** across five bands |
| Raw fills | **0** — every fill and stroke is bound to a Semantic variable |
| Detached instances | **0**. 86 live instances after D-113, including `Button`, `Nav rail item` and `Bottom nav item` |
| Overflow sweep | **0** after four fixes: a caption in the contact block that ran 444px inside a 326px card; a document column on the in-shell tablet frame that had guessed the rail's width (666px) instead of measuring it (530px); and two mobile section headings that were set to hug and so were clipped rather than wrapped |
| Underflow sweep | 15 containers take their size from a parent — a full-width breadcrumb bar, the nav rail, and rail items. Inspected individually; none is a container left oversized |
| Devanagari | The toggle's हिंदी label is set in **Noto Sans Devanagari** in the design file, and the application now bundles that face at 400/500/600/700 — see `D-022` |

## 7. Remaining

- The base template is drawn with **representative** content in `/privacy`'s shape — not its
  clauses (see §4). `/terms`, `/security` and `/dpa` reuse the anatomy as data variants. `/grievance` also reuses the anatomy, and the desktop Light/Dark
  bands include dedicated renders for its conditional contact action; compact Grievance
  variants are not duplicated as separate frames.
- The Hindi rendering **is** now bundled (`D-022`) — the owner supplied the binaries on
  28-Aug-2026 and the face is declared in `app/pubspec.yaml` with the theme falling back to
  it. What has NOT been done is a visual check of the Hindi legal copy on a device.
- The demotion notice from `D-023` is not drawn. It does not belong to this family — every
  route here is permitted for every role — but it is the other undrawn item in G5.
