# G5 · Wave 1 — Entry & Core

> **APPROVED FOR IMPLEMENTATION — owner sign-off 8 September 2026 (`D-362`).** All eight G5 waves
> are signed off: W1 37 · W2 102 · W3 24 · W4 83 · W5 114 · W6 85 · W7 17 · W8 10 = **472
> screens**. This wave is **37 screens** of that total. Everything below this banner is the
> audit record of how the wave reached approval — it is history, not a gate. Implementation still
> takes its visuals from the Figma frames named in this brief and nowhere else
> (`PROHIBITED-UI-SOURCES.md`); the repository stays the functional authority.

**Status:** **37 screens** across five bands — implementable only in part, see the note below · **Date:** 28 August 2026 · Figma file `bIRI07j8SI8A8AOzCxHGfg`,
page **W1 — Entry & Core (G5 wave)**

Follows the mandatory vertical-slice brief in the approved baseline, Appendix A. This is
**design work only** — no application code. G0–G4 were approved 28-Aug-2026 (`D-006`,
`D-007`) and this wave was signed off 8-Sep-2026 (`D-362`), so G6 implementation is open.

## 1. Identity

| Field | Value |
|---|---|
| Wave | W1 — Entry and core |
| Capabilities | `authentication`, `marketing`, `public-legal`, `in-app-legal`, `settings`, `onboarding`, plus the notifications shell service. **`global search` was removed 28-Aug-2026 (`D-029`, `Q-014`): it has no widget, route, endpoint or shell entry in the product.** |
| Routes | 14 declared routes (see §2) |
| Roles | Signed-out, plus all 7 authenticated personas — this is the only wave every persona touches |
| Tenant context | Pre-tenant for sign-in and signup; tenant-scoped from `/app/settings` onward |
| Priority | First. Establishes entry, the shell services and the global patterns every later wave inherits |

> **Every route in this wave was reconciled against the code before implementation.** That
> check (`D-029`) confirmed **17 functional divergences**; all of them are now resolved —
> corrected in place, redrawn (`D-031`), or removed. What each row says below is what was
> wrong, so the next reader can see what a "design-complete" wave had actually specified.
>
> | Route | Status |
> |---|---|
> | `/login` (+ its two error states) | **Corrected, then ADOPTED** (`D-030`) — 7 errors corrected, four of which were false statements about account security |
> | `/splash` | **Not adopted, deliberately** (`D-032`) — its white background matches the native launch screen so there is no colour jump from the OS splash. A token would make it dark in dark mode, which is the jump the code exists to prevent |
> | `/sso/callback` | **Corrected, then ADOPTED** (`D-032`) — the failure copy blamed a side that cannot fail here and showed a reference code nothing mints |
> | notifications | **Corrected, then ADOPTED** (`D-033`) — the drawer was drawn *beside* the screen rather than over it (a "Desktop 1280" frame 2,980px wide), the specimen was an event the product never emits, and one element was doing both the tone and unread jobs |
> | `/signup`, `/signup/wizard` | **Redrawn, then ADOPTED through the component track** (`D-031`, `D-036`) — — the old frames designed a different wizard entirely (a 3-step *Identity / Posting / Review* flow over branch fields, with a `Save and finish later` action the product does not have). Steps **1 of 5 — Company** and **2 of 5 — Contact** are now drawn against the real contract, with the **DPDP §13.3** Grievance Officer fields and the email-verification dialog that gates step 2. Steps 3–5 remain undrawn — see below |
> | `/app/settings` | **Redrawn, then ADOPTED** (`D-031`, `D-037`) — — split into the two compositions the code actually renders. `canEditWorkspace = {super_admin, admin}` and the page labels itself **Admin controls** or **Personal controls**; the admin frame carries the tenant-wide sections (Workspace, Branding, Grievance Officer) the earlier single frame omitted. The `?focus=` CRM-settings mode is still undrawn — see below |
> | `/app/onboarding` | **Redrawn, then ADOPTED** (`D-031`, `D-034`) —
> | global search | **Removed** — the capability does not exist (`Q-014`) |

> **This wave is complete.** Every adoptable route is adopted — `/login`, `/sso/callback`,
> the notifications panel, `/app/onboarding`, `/signup/wizard` and `/app/settings`.
> `/splash` is deliberately left on the legacy theme (`D-032`) because its white background
> matches the native launch screen, and global search was removed because the capability does
> not exist (`Q-014`). See `D-037`.

## 2. Routes in this wave

| Route / surface | Capability | Designed |
|---|---|---|
| `/login` | authentication | **Yes** — desktop, mobile, invalid-credentials, locked, dark |
| `/signup`, `/signup/wizard` | authentication | **Yes** — desktop step 2 |
| `/splash` | authentication | **Yes** — mobile |
| `/sso/callback` | authentication | **Yes** — completing **and failed** |
| `/`, the five legal routes and `/app/legal/*` | public-legal | **MOVED OUT 28-Aug-2026** — see the note below. Now `W7`. |
| `/app/settings` | settings | **Yes** — desktop, mobile, both dark |
| `/app/onboarding` | onboarding | **Yes** — mobile first-run |
| *(shell service)* global search | — | **REMOVED 28-Aug-2026** — 4 frames moved to `Superseded — DO NOT IMPLEMENT`. The capability does not exist; blocked on `Q-014` |
| *(shell service)* notifications | — | **Yes** — desktop drawer, mobile sheet |

**35 screens designed**, all assembled from library instances — that is the **28-Aug prose** figure and it is the odd one out: the band table below totals **37** (the number `Status:` and `check-wave-briefs` use) and the live page holds **36**. The three are reconciled in the note under the table (`D-291`); no frame is missing.

| Band | Screens |
|---|---:|
| Desktop 1280 | 10 |
| Desktop 1280 · dark | 9 |
| Tablet 834 | 2 |
| Mobile 390 | 9 |
| Mobile 390 · dark | 7 |

> **Tally reconciled 4-Sep-2026 (`D-291`).** The band table above is the **28-Aug** count. The live
> page holds **36** frames, not 37, and the difference is deliberate: `D-093` removed the stale
> pre-role-split dark Settings root `47:571`, which is exactly the one frame the
> `Desktop 1280 · dark` band is short. **Nothing in this wave is undrawn** — every route and state
> the table above claims resolves to a live frame, frame coverage is 115/115 page widgets, and all
> 117 committed frame families resolve.



> **Seven frames left this wave on 28-Aug-2026.** W1 had drawn `/`, a legal-document
> template and the in-app legal mount — partially: desktop and tablet only, no mobile, no
> dark legal. `W7 — Public & legal` then drew the same family completely and against the
> current contract, which created **two competing designs for one route**. The W1 frames are
> not deleted; they are on the page **`Superseded — DO NOT IMPLEMENT`**. `W7` is the
> authority for this family.
>
> Two errors of this brief's own are corrected at the same time: the status line said "four
> bands" against a five-row table, and the routes table said the in-app legal shell was "not
> drawn" when this page contained two frames of it. Both found by the `D-026` audit.

## 3. Functional contract

Taken from the repository, which is the functional authority:

- Sign-in posts to `auth_api`; SSO to `sso_api` (`/sso/callback` completes the exchange).
- The signup wizard owns its own post-provision navigation — the router guard explicitly
  bypasses `/signup/wizard` while unauthenticated so `setSession()` cannot eject the
  running page mid-flight. **The design must not add a competing redirect.**
- After sign-in, landing is role-dependent: `super_admin` → `/app/org`, everyone else →
  `/app/attendance`. The sign-in screen never chooses a destination itself.
- `/app/settings` is reachable by **all 7 authenticated personas** — the only `/app` route
  besides the legal pages with no role gate. **But what it SHOWS is role-dependent**:
  `canEditWorkspace = {super_admin, admin}` (`settings_page.dart:1319`), and the screen
  writes **tenant-wide** state for those two — `updateTenant(name, timezone, workingDays)`
  and the Grievance Officer. *An earlier version of this brief said "tenant-wide
  configuration lives under Setup; this screen must not blur that line". That was **wrong**
  (`D-029`), and the frames were drawn on it.*

## 4. Design decisions worth recording

**The sign-in error never says which credential was wrong.** "Email or password is
incorrect" plus a remaining-attempts count. Naming the field would confirm whether an
account exists on that address.

**The attempt counter is shown before the lockout, not after.** "2 attempts left before
this account is locked for 15 minutes" gives the user a chance to stop; a lockout that
arrives unannounced reads as a bug.

**The SSO failure describes the hop that can actually fail.** *Corrected 28-Aug-2026
(`D-029`).* The frame used to blame the identity provider and offer "a reference code for
the administrator". **No IdP-side failure can reach `/sso/callback`** — every assertion,
replay, policy and provisioning failure terminates server-side at
`POST /auth/sso/:slug/acs`. What reaches this page is a failed exchange of a single-use
code, whose only response is a bare `{ error: 'invalid_code' }`. **Nothing mints a
reference code**, so the page cannot show one. And "nothing was changed" was false: JIT
provisioning may already have run. The copy is now *"We could not finish signing you in.
The sign-in link is single-use and expires after two minutes. You are not signed in."* —
which is the only state guarantee the code actually supports.

**The legal template opens with a plain-language summary.** An "In short" panel above the
clauses, plus a contents rail, because people arrive at a privacy policy looking for one
answer, not to read it end to end.

**Search results are grouped by zone and capability**, using the same labels as the rail
(`TEAM · EMPLOYEES`, `TODAY · MY TRIPS`). What a user finds sits where they would have
navigated to, so search teaches the IA instead of bypassing it.

**On mobile, search is a full screen and notifications are a sheet** — not shrunk desktop
overlays. Both keep the keyboard-open case in view.

**The row carries tone in its ICON and unread in its dot.** *Corrected 28-Aug-2026
(`D-029`), then corrected again the same day when the panel was read in full — the first
correction claimed "no tone exists", and that was wrong.*

`_NotificationCard` renders **two** coloured elements and they mean different things:

- a **leading icon** in a tinted circle, whose glyph *and* colour come from
  `_iconFor(eventType, payload)` — `AppColors.success` for approved/fulfilled/settled,
  `AppColors.error` for rejected/cancelled, `AppColors.warning` for a recovery proposal,
  `AppColors.primary` otherwise. **That is tone**, and it exists.
- a small **trailing dot** after the title, rendered only `if (item.isUnread)` and hardcoded
  to `AppColors.primary`. **That is unread**, and nothing else.

Tone is never colour alone: the icon's **glyph** differs per outcome (`check_circle`,
`cancel`, `verified`, `block`, `receipt_long`), so SC 1.4.1 holds on shape, not hue. Unread
is carried twice — the dot and a tinted row background.

A first pass before that reused the record-status chip, which put "Rejected" next to a
notification about a record that was never rejected. Record status and notification meaning
are different things; only one of them gets a labelled chip.

*Reconciled with G3 §4 on 28-Aug-2026 (`D-010`), which states that colour is never the only
signal.* Every notification row states in words what happened (*New lead assigned to you*,
*Correction approved*), so SC 1.4.1 is met by the row's own text. **Unread**, which the dot
does carry, is also carried by the row's background fill — so it too is never colour alone.

**Open, and not fixed here:** `_NotificationCard` has no `Semantics` wrapper, so unread
reaches assistive technology only through that visual pair. Making the row announce "unread"
is a code change on an unadopted screen and is left for its adoption.

**Settings is the tenant's configuration screen for admins, and a personal one for everyone
else.** *Corrected 28-Aug-2026 (`D-029`); the previous rule here was false.* The route is
open to all seven personas, but `canEditWorkspace` gates what it renders, and five of its
ten sections write tenant state. **Both gaps are closed (30-Aug-2026).** The non-admin variant is drawn —
`Desktop 1280 — Account › Settings · NON-ADMIN`, light and dark. The `?focus=` mode is **not a
distinct screen and is deliberately not drawn**: `settings_page.dart:1320-1340` shows it changes the
shell only — `activeNav` flips to `crm-settings`, `showBack` turns on, and `:299` expands the target
card and scrolls to it. The page composition is unchanged. Drawing it as a frame would assert a
screen the route does not have. Note also that `?focus=device-sync` cannot occur on a desktop web
band at all: `:1870` gates that card on `isAndroid`.

### A token bug that only dark mode could expose

The sign-in brand panel was built on `bg/inverse`. In dark mode `bg/inverse` resolves to a
**light** value — that is what inverse means — so the panel flipped white and the whole
composition inverted. Repointing the panel to a new `bg/brand` token (stable in both modes)
then broke the text, which was on `text/inverse` and had followed the mode.

**The rule that came out of it: a surface and its text must agree about whether they
flip.** `bg/inverse` + `text/inverse` for things that oppose the surface (tooltips);
`bg/brand` + `text/on-accent` for things that hold their own colour. Both pairs are now in
the contrast contract, so the checker will catch the mismatch next time.

## 5. Verification

Visual: every screen screenshotted during construction. Structural: assembled from
library instances bound to semantic tokens; no raw hex, no detached instances.

Automated gates covering the system underneath: `check-contrast.mjs`,
`check-ia-coverage.mjs`, `check-ui-sources.mjs`.

## 6. Remaining in this wave

Design is complete. What is left is not design work:

| Item | Owner |
|---|---|
| Legal copy for all 10 legal routes | Business. The template is approved-able; the words are not design's to write |
| Brand hue (`Q-007`) revisit | Product owner. Sign-in is the most brand-forward surface in the product and will need a second look once the hue lands |
| Wave sign-off | Product owner, after G2 |

### Tablet reflow rules this wave established

- **Sign in**: the decorative brand panel is *removed* below 1024, not squeezed. The card centres and the screen becomes single-column.
- **Settings**: the zone rail collapses to a 72px glyph rail — the zone structure survives, the labels do not.
- **Landing**: secondary nav links fold away first; the two actions stay. Proof cards go one-up.
- **Legal**: the contents rail moves from a side column to a horizontal strip above the document.

## 7. Risks

| # | Item | Blocks |
|---|---|---|
| W1-1 | *(closed)* — tablet band and dark variants are drawn. |
| W1-2 | *(closed 28-Aug-2026, `D-017`)* — `Q-007` is answered: `accent/500` is `#3D5AFE`, the hue the product already ships. The Figma file paints that ramp (`accent/600` `#3149CE` is the selected-state step read on the nav rail and tab underline), so this no longer blocks sign-off. Confirmed against `G3-DESIGN-SYSTEM.md:41`, `G6-DART-DESIGN-SYSTEM.md:171`, `README.md:44` and `figma-variables.json`. The sign-in revisit noted here is a design nicety, not a gate. | Closed — `D-017` |
| W1-3 | *(answered by the repository 4-Sep-2026, `D-292`)* — **there is no template-without-copy.** Five legal pages ship complete, Anvatrix-specific, **bilingual (English + हिन्दी)** copy as `const LegalScaffold` string literals, and the registered-entity line three of them were said to lack is present as shipped body copy. What remains is a **legal review**, which `privacy_page.dart:5-8` asks for in its own doc comment — that is a business task on the words, not a gate on the drawing. | Answered — `D-292` |
| W1-4 | *(closed 28-Aug-2026, `D-007`)* — **G2 is APPROVED** (`README.md:43`), so the zone model the search and notification designs depend on is settled. | Closed — `D-007` |
