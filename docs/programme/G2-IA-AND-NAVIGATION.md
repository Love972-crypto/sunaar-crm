# G2 — Fresh Information Architecture & Navigation

> **Generated — do not hand-edit.** Produced by `node tools/build-ia-doc.mjs` from
> `tools/ia-model.json` and `docs/programme/route-ledger.json`. The model is enforced by
> `node tools/check-ia-coverage.mjs`, which must pass before this gate can be approved.

**Status:** G2 review candidate · **Date:** 2026-08-28 · **Model:** `G2-draft-2`

## 1. What this is, and what it is not

This is the **information architecture** for the rebuilt product: which capabilities
exist, which goal each one serves, how they group, and how every persona reaches them.

It is **not** a visual design. No layout, colour, type, spacing, icon or component
decision is made here — those belong to G3 and to the approved Figma files
(`FIGMA-SOURCE-MANIFEST.md`). It is also not derived from the current navigation:
the legacy taxonomy (CRM / Integration / Live Tracking / Organization / Settings) is a
*system* taxonomy, and this model replaces it with a *goal* taxonomy.

**Behaviour preservation (approved-baseline §08).** The new navigation reorganises how
users reach capabilities. It does not change authentication, role visibility, tenant
scope, route guards or action permissions. That is enforced, not asserted: capability
visibility in this document is **derived from the router guard**, and
`check-ia-coverage.mjs` fails if any persona could reach a route with no entry point.

## 2. The organising idea

The tenant runs two products behind one login — a **CRM** and a **workforce system** —
and the `is_crm_user` flag decides which one a person sees. The legacy nav exposed that
seam directly. This model hides it, and organises by what someone is trying to do:

| Zone | The question it answers | Shell placement |
|---|---|---|
| **Public** | Reach the product, sign in, read the legal terms, or open a shared dashboard. | none |
| **Today** | Do my own work right now: mark attendance, request time off, log a trip, read my pay. | primary |
| **Work** | Move revenue forward: work the leads, the pipeline, the conversations and the calls. | primary |
| **Team** | Look after the people I am responsible for: approve, review, staff and locate them. | primary |
| **Insight** | Understand what happened: attendance, effort, sales and service performance. | primary |
| **Money** | Run and settle compensation, and manage what this tenant pays for. | secondary |
| **Setup** | Configure how this tenant works: policy, structure, connections and governance. | secondary |
| **Account** | Manage myself and this application. | utility |

Two consequences worth stating plainly:

- **"Live Tracking" disappears as a menu.** Movement is not a feature area to a user; it
  is three different goals — *my trips* (Today), *approvals and the live map* (Team) and
  *tracking rules* (Setup). It is filed by goal, in three places.
- **"Integration" disappears as a one-item group.** Connecting a channel is part of
  Setup, next to the other things an admin configures once.

## 3. Capability map

55 capabilities across 8 zones, covering all
127 declared routes with **zero orphans**. Personas: O=owner,
Ac/Ah=admin CRM/HR-only, Mc/Mh=manager CRM/HR-only, Uc/Uh=user CRM/HR-only.

| Zone | Capability | Goal | Entry | Routes | Visible to |
|---|---|---|---|---:|---|
| Public | **Product site** | Learn what the product does and sign up. | public | 1 | everyone (no session) |
| Public | **Legal & compliance pages** | Read the terms, privacy, security posture, DPA and grievance route before trusting the product. | public | 5 | everyone (no session) |
| Public | **Sign in & sign up** | Get into the right tenant with the right identity. | public | 5 | everyone (no session) |
| Public | **Shared dashboard** | Read a dashboard someone shared, without an account. | public | 1 | everyone (no session) |
| Today | **Punch in / out** | Start and end my working day. | nav-leaf | 1 | Ac Ah Mc Mh Uc Uh |
| Today | **My attendance** | Check my own punches and hours. | in-page &larr; punch | 1 | Ac Ah Mc Mh Uc Uh |
| Today | **My corrections** | Ask for a punch to be fixed and track that request. | in-page &larr; punch | 1 | Ac Ah Mc Mh Uc Uh |
| Today | **My leave** | See my balance, request leave and follow the decision. | nav-leaf | 3 | Ac Ah Mc Mh Uc Uh |
| Today | **My trips** | Declare and track my out-of-branch movement. | nav-leaf | 1 | Ac Ah Mc Mh Uc Uh |
| Today | **My payslips** | Read and download my own payslips. | nav-leaf | 1 | Ac Ah Mc Mh Uc Uh |
| Today | **My assets** | See what company property is assigned to me. | nav-leaf | 1 | Ac Ah Mc Mh Uc Uh |
| Today | **Guided first run** | Learn the product on first sign-in. | deep-link-only | 1 | O Ac Ah Mc Mh Uc Uh |
| Today | **Correction detail** | Read one punch-correction request in full - as the person who raised it, or as the person deciding it. | detail-child &larr; my-corrections, correction-approvals | 1 | O Ac Ah Mc Mh Uc Uh |
| Today | **Leave request detail** | Read one leave request in full - as requester or as approver. | detail-child &larr; my-leave, leave-approvals | 1 | O Ac Ah Mc Mh Uc Uh |
| Today | **Trip detail** | Read one movement record in full - as the person who took the trip, or as the person reviewing it. | detail-child &larr; my-trips, trip-approvals | 1 | O Ac Ah Mc Mh Uc Uh |
| Work | **Leads** | Work the inbound queue: qualify, contact, convert. | nav-leaf | 6 | O Ac Mc Uc |
| Work | **Pipeline** | See where every deal stands and move it forward. | nav-leaf | 1 | O Ac Mc Uc |
| Work | **Tasks** | Know what I owe a customer today. | nav-leaf | 1 | O Ac Mc Uc |
| Work | **Call log** | Turn my phone calls into CRM activity. | nav-leaf | 1 | Ac Mc Uc |
| Work | **Social inbox** | Answer WhatsApp, Facebook and Instagram conversations in one queue. | nav-leaf | 2 | O Ac Mc Uc |
| Work | **Sales overview** | See my own numbers before I start the day. | nav-leaf | 1 | O Ac Mc Uc |
| Work | **Broadcasts** | Send an approved message to many customers at once. | nav-leaf | 2 | O Ac |
| Team | **Overview** | See at a glance who is in, who is out and what needs me. | nav-leaf | 1 | O Ac Ah Mc Mh |
| Team | **Attendance register** | Read the whole team's attendance matrix and fix it. | nav-leaf | 1 | O Ac Ah Mc Mh |
| Team | **Correction approvals** | Decide punch-correction requests. | nav-leaf | 1 | O Ac Ah Mc Mh |
| Team | **Leave approvals** | Decide leave requests. | nav-leaf | 1 | O Ac Ah Mc Mh |
| Team | **Leave balances** | See where the team's leave entitlement stands. | nav-leaf | 1 | O Ac Ah Mc Mh |
| Team | **Trip approvals** | Decide out-of-branch movement requests. | nav-leaf | 1 | O Ac Ah Mc Mh |
| Team | **Live map** | See where the field team is right now. | nav-leaf | 1 | O Ac Ah Mc Mh |
| Team | **Trip history** | Review completed movement. | nav-group-child &larr; live-map | 1 | O Ac Ah Mc Mh |
| Team | **Employees** | Find a person and everything about their employment. | nav-leaf | 4 | O Ac Ah Mc Mh |
| Team | **Branches** | Manage the places the company operates from. | nav-leaf | 4 | O Ac Ah Mc Mh |
| Team | **Asset custody** | Know who holds which piece of company property. | nav-leaf | 1 | O Ac Ah Mc Mh |
| Team | **Call coaching** | Review agents' calls and coach them. | nav-leaf | 1 | O Ac Mc |
| Team | **Call sync health** | Confirm agents' devices are actually syncing calls. | nav-group-child &larr; call-coaching | 1 | O Ac Mc |
| Team | **Org structure** | Define the departments and designations people belong to. | nav-leaf | 4 | O Ac Ah Mc Mh |
| Insight | **Workforce reports** | Answer attendance, hours, leave, correction and overtime questions. | nav-leaf | 6 | O Ac Ah Mc Mh |
| Insight | **Sales reports** | Answer source, funnel, productivity, SLA and call-performance questions. | nav-leaf | 5 | O Ac Mc |
| Insight | **Custom reports** | Build an answer no built-in report gives. | nav-leaf | 1 | O Ac |
| Insight | **Scheduled & shared reports** | Send a report on a schedule, or publish one outside the app. | nav-leaf | 2 | O Ac |
| Insight | **Call report** | See call volume, connect rate and talk time - self-scoped for an agent, team-wide for a manager. | nav-leaf | 1 | O Ac Mc Uc |
| Money | **Payroll runs** | Process, review and finalise a pay period. | nav-leaf | 2 | O Ac Ah |
| Money | **Payroll groups** | Set the per-branch rules every run applies. | nav-leaf | 1 | O Ac Ah |
| Money | **Loans, arrears & settlements** | Record what is recovered from or owed to an employee, and settle an exit. | nav-leaf | 3 | O Ac Ah |
| Money | **Billing & usage** | Know what this tenant pays for and how much it is consuming. | nav-leaf | 3 | O Ac Ah |
| Setup | **Workforce policy** | Set the shifts, leave catalogue, holidays and attendance permissions the team works to. | nav-leaf | 5 | O Ac Ah Mc Mh |
| Setup | **CRM configuration** | Shape how leads, fields, AI replies and suppression behave. | nav-leaf | 4 | O Ac |
| Setup | **Automations** | Make the system do repetitive work by itself, and see whether it did. | nav-leaf | 4 | O Ac |
| Setup | **Message templates** | Author and submit the approved messages campaigns and automations send. | nav-leaf | 2 | O Ac |
| Setup | **Connections** | Connect the channels and systems leads and messages flow through. | nav-leaf | 10 | O Ac Ah |
| Setup | **Imports** | Bring existing records and consents into the tenant, and prove what was brought. | nav-leaf | 3 | O Ac |
| Setup | **Security & governance** | Control who gets in, prove what happened, and satisfy a data-subject request. | nav-leaf | 5 | O Ac Ah |
| Setup | **Tenant policy** | Set the tenant-wide attendance and tracking rules that affect every branch. | nav-leaf | 2 | O Ac Ah |
| Account | **Settings** | Change my own preferences and this app's behaviour for me. | nav-leaf | 1 | O Ac Ah Mc Mh Uc Uh |
| Account | **Legal** | Read the terms I am operating under, without leaving the app. | nav-group-child &larr; settings | 5 | O Ac Ah Mc Mh Uc Uh |

### Shared surfaces with two audiences

Three record-detail surfaces are reached from two different capabilities by two
different audiences, and must be designed for both readings — the person who *made* the
request, and the person *deciding* it:

- **Correction detail** (`/app/attendance/corrections/:id`) — from _My corrections_ and _Correction approvals_
- **Leave request detail** (`/app/leave/:id`) — from _My leave_ and _Leave approvals_
- **Trip detail** (`/app/movement/:id`) — from _My trips_ and _Trip approvals_

The owner reaches all three **only as an approver**: they have no personal attendance,
leave or movement record, so the "my" reading of these screens never applies to them.

## 4. Role journey maps

### super_admin (owner)

Lands on `/app/org`. Reaches **113** of 127 routes through **39** navigation destinations in **6** zones.

| Zone | Destinations |
|---|---|
| **Work** | Leads · Pipeline · Tasks · Social inbox · Sales overview · Broadcasts |
| **Team** | Overview · Attendance register · Correction approvals · Leave approvals · Leave balances · Trip approvals · Live map · Trip history · Employees · Branches · Asset custody · Call coaching · Call sync health · Org structure |
| **Insight** | Workforce reports · Sales reports · Custom reports · Scheduled & shared reports · Call report |
| **Money** | Payroll runs · Payroll groups · Loans, arrears & settlements · Billing & usage |
| **Setup** | Workforce policy · CRM configuration · Automations · Message templates · Connections · Imports · Security & governance · Tenant policy |
| **Account** | Settings · Legal |

Hidden entirely: Today.

### admin - CRM

Lands on `/app/attendance`. Reaches **123** of 127 routes through **45** navigation destinations in **7** zones.

| Zone | Destinations |
|---|---|
| **Today** | Punch in / out · My leave · My trips · My payslips · My assets |
| **Work** | Leads · Pipeline · Tasks · Call log · Social inbox · Sales overview · Broadcasts |
| **Team** | Overview · Attendance register · Correction approvals · Leave approvals · Leave balances · Trip approvals · Live map · Trip history · Employees · Branches · Asset custody · Call coaching · Call sync health · Org structure |
| **Insight** | Workforce reports · Sales reports · Custom reports · Scheduled & shared reports · Call report |
| **Money** | Payroll runs · Payroll groups · Loans, arrears & settlements · Billing & usage |
| **Setup** | Workforce policy · CRM configuration · Automations · Message templates · Connections · Imports · Security & governance · Tenant policy |
| **Account** | Settings · Legal |

Hidden entirely: _none_.

### admin - HR-only

Lands on `/app/attendance`. Reaches **79** of 127 routes through **28** navigation destinations in **6** zones.

| Zone | Destinations |
|---|---|
| **Today** | Punch in / out · My leave · My trips · My payslips · My assets |
| **Team** | Overview · Attendance register · Correction approvals · Leave approvals · Leave balances · Trip approvals · Live map · Trip history · Employees · Branches · Asset custody · Org structure |
| **Insight** | Workforce reports |
| **Money** | Payroll runs · Payroll groups · Loans, arrears & settlements · Billing & usage |
| **Setup** | Workforce policy · Connections · Security & governance · Tenant policy |
| **Account** | Settings · Legal |

Hidden entirely: Work.

### manager - CRM

Lands on `/app/attendance`. Reaches **70** of 127 routes through **31** navigation destinations in **6** zones.

| Zone | Destinations |
|---|---|
| **Today** | Punch in / out · My leave · My trips · My payslips · My assets |
| **Work** | Leads · Pipeline · Tasks · Call log · Social inbox · Sales overview |
| **Team** | Overview · Attendance register · Correction approvals · Leave approvals · Leave balances · Trip approvals · Live map · Trip history · Employees · Branches · Asset custody · Call coaching · Call sync health · Org structure |
| **Insight** | Workforce reports · Sales reports · Call report |
| **Setup** | Workforce policy |
| **Account** | Settings · Legal |

Hidden entirely: Money.

### manager - HR-only

Lands on `/app/attendance`. Reaches **52** of 127 routes through **21** navigation destinations in **5** zones.

| Zone | Destinations |
|---|---|
| **Today** | Punch in / out · My leave · My trips · My payslips · My assets |
| **Team** | Overview · Attendance register · Correction approvals · Leave approvals · Leave balances · Trip approvals · Live map · Trip history · Employees · Branches · Asset custody · Org structure |
| **Insight** | Workforce reports |
| **Setup** | Workforce policy |
| **Account** | Settings · Legal |

Hidden entirely: Work, Money.

### user - CRM

Lands on `/app/attendance`. Reaches **40** of 127 routes through **14** navigation destinations in **4** zones.

| Zone | Destinations |
|---|---|
| **Today** | Punch in / out · My leave · My trips · My payslips · My assets |
| **Work** | Leads · Pipeline · Tasks · Call log · Social inbox · Sales overview |
| **Insight** | Call report |
| **Account** | Settings · Legal |

Hidden entirely: Team, Money, Setup.

### user - HR-only

Lands on `/app/attendance`. Reaches **27** of 127 routes through **7** navigation destinations in **2** zones.

| Zone | Destinations |
|---|---|
| **Today** | Punch in / out · My leave · My trips · My payslips · My assets |
| **Account** | Settings · Legal |

Hidden entirely: Work, Team, Insight, Money, Setup.


### What the journey maps show

- **The product is seven different applications.** The owner sees 39 destinations;
  an HR-only employee sees 7. A single shell design that only works at one of
  those densities will fail at the other.
- **Only the owner has no Today.** `super_admin` is never attendance- or call-tracked,
  so their primary zone is Team. The shell must reorder, not just hide.
- **A plain CRM agent's Insight zone holds exactly one destination, and only on web**
  (Call report). On Android that zone is empty and must not render.

## 4b. The CRM surface boundary (resolved — `D-008`)

The capability mapping exposed a functional inconsistency: the `is_crm_user` boundary
blocked the CRM screens from an HR-only admin, but left the CRM *plumbing* open. That
admin could connect Facebook, Instagram, WhatsApp and Google Sheets lead sources, publish
website forms and incoming lead webhooks, and broadcast to customers — while unable to
open a single lead, customer, conversation or template.

**Owner decision, 28 August 2026: gate it.** Eight routes joined `_crmSurfaceRoots` in
`app/lib/core/router.dart` — the four lead-source connectors, website forms, incoming
lead webhooks, WhatsApp connect, and both broadcast paths. The boundary now blocks
**44 CRM routes** from an HR-only admin.

**Four routes were deliberately left out**, because gating them would have removed a
workforce capability rather than closing a CRM gap:

- **Connections** — `/app/integrations`, `/app/settings/webhooks`, `/app/settings/webhook-deliveries`, `/app/webhooks`

Why each stays open:

- `/app/settings/webhooks` and `/app/settings/webhook-deliveries` carry **outbound**
  events, and `eventBus.DOMAIN_EVENT_TYPES` spans asset (17), customer (8), user (3),
  task (2) and attendance (2). An HR-only admin legitimately needs them.
- `/app/integrations` and `/app/webhooks` are **mixed hubs** — they list CRM connectors
  beside generic developer and data ones. Rather than gate the hub, each one now hides the
  cards that would bounce, asking `crmSurfaceRedirect` directly instead of keeping a
  second list, so hub and guard cannot drift apart.

**Consequence for the shell:** the **Work** zone is now empty for every HR-only persona
and must be hidden entirely — the one-destination Work zone is gone.

## 5. Desktop shell

| Element | Contract |
|---|---|
| Structure | Persistent left rail of zones; the active zone expands to its destinations. One canonical shell API for every authenticated route. |
| Zone order | Today → Work → Team → Insight → Money → Setup → Account |
| Owner order | Team → Work → Insight → Money — super_admin is never attendance- or call-tracked, so the Today zone is empty for them and must not render. |
| Empty zones | **Hidden entirely, never rendered empty or disabled.** 7 personas produce 13 zone-hiding cases across the matrix. |
| Global vs contextual | Search, notifications and account are global and live outside the zone rail. Every other action is contextual and belongs to the screen it acts on. |
| Active state | Exactly one zone and one destination are active. A destination reached by deep link or in-page action still resolves to its owning zone. |
| Collapse | The rail collapses to zone glyphs. Collapsed state must remain unambiguous for the 45-destination persona, not only the 7-destination one. |
| Constrained width | Below the tablet breakpoint the rail becomes the mobile model. There is no intermediate drawer. |

## 6. Mobile shell

| Element | Contract |
|---|---|
| Structure | Bottom navigation with 4 primary slots plus **More**. No drawer. |
| Slot selection | Primary slots are the person's visible **zones**, in the order above, not flattened leaves. A zone opens to its destinations. |
| More | Holds every zone that did not win a slot, plus Account. Its contents differ per persona and must be designed at both extremes. |
| One-hand reach | Primary destinations and the main action of each screen sit inside the thumb arc. |
| Keyboard open | Focused field, its validation, the submit action and the bottom navigation all stay reachable with the keyboard up. |
| Back behaviour | Back always returns to the owning zone's root, never to an unrelated persona-specific home. A deep-linked screen gets an explicit up-path to its zone. |
| Action placement | A screen has at most one primary floating action. Bulk and destructive actions live in the content area, never in the bottom bar. |

## 7. Deep-link and permission-fallback contract

Every route is deep-linkable. The guard already decides what happens when a persona
opens a route they may not see — **385 denied route × persona pairs**. Grouped by
what the guard does today:

| Strategy | Pairs | Share | What the user experiences |
|---|---:|---:|---|
| **Home bounce** | 279 | 72% | Lands on Punch In, Leads or Overview with no explanation |
| **Parent bounce** | 80 | 21% | Lands on the read-level parent of a write route |
| **Peer demotion** | 26 | 7% | Lands on the equivalent surface for *their* role |

Landing targets in full:

| Landing route | Pairs | Strategy | Capability |
|---|---:|---|---|
| `/app/attendance` | 170 | home | Punch in / out |
| `/app` | 101 | home | Leads |
| `/app/settings` | 52 | parent | Settings |
| `/app/movement/my` | 10 | peer | My trips |
| `/app/org` | 8 | home | Overview |
| `/app/branches` | 8 | parent | Branches |
| `/app/users` | 8 | parent | Employees |
| `/app/leave/history` | 4 | peer | My leave |
| `/app/departments` | 4 | parent | Org structure |
| `/app/designations` | 4 | parent | Org structure |
| `/app/shifts` | 4 | parent | Workforce policy |
| `/app/leave/queue` | 3 | peer | Leave approvals |
| `/app/attendance/corrections` | 2 | peer | My corrections |
| `/app/reports/crm` | 2 | peer | Sales reports |
| `/app/my-assets` | 2 | peer | My assets |
| `/app/attendance/corrections/queue` | 1 | peer | Correction approvals |
| `/app/movement/queue` | 1 | peer | Trip approvals |
| `/app/calls/sync-health` | 1 | peer | Call sync health |

**Finding — this is the largest single UX gap the inventory exposed.**
72% of denied deep links drop the user on an unrelated home screen with no
explanation. Approved-baseline §10 requires "permission denied" to be an explicit,
designed state and §08 requires a "permission-safe fallback and recoverable error".
Today the fallback is safe but silent.

**Proposed contract (no change to who may reach what):**

1. The guard keeps its current decision and target — **no security behaviour changes**.
2. The redirect carries a reason and the attempted destination.
3. The landing screen renders a designed **demotion notice**: what was attempted, why it
   is unavailable to this role, and the nearest thing the person *can* do.
4. Prefer **peer demotion** over home bounce wherever an equivalent surface exists for
   that persona. Each such change is a separate dated decision, because it changes the
   landing route.
5. Notification and external links restore role and tenant context before the guard
   runs, so a demotion notice never leaks the existence of data the person may not see.

## 8. Page anatomy

One anatomy, applied consistently — without forcing every screen into an identical layout.

| Slot | Rule |
|---|---|
| Header | Screen name, and the record identity when the screen is about one record. Never a restatement of the zone. |
| Context | Tenant, branch, period or role scope currently applied — visible without opening a filter. |
| Primary action | At most one per screen. Permission-disabled variants state *why*, they do not silently disappear where the person expects them. |
| Filters & search | Attached to the content they filter, never floating beside an unrelated page search. |
| Content | The screen's reason to exist. Dense tables on desktop become purpose-built cards on mobile — they are not shrunk. |
| Related data | Linked records, activity and history — so a detail screen is never one card above dead space. |
| State | Loading, empty, error, offline, partial, denied and success render **inside** this anatomy, not as a replacement screen that loses the header and context. |
| Help | Per-screen guidance reachable without leaving the screen. |

## 9. Responsive contract

- Behaviour is defined by **available width and content pressure**, not device brand.
- Three approved breakpoint bands (desktop, tablet, mobile) plus documented intermediate reflow rules; a design approved at one desktop width is not approved.
- Zero clipping, zero pixel overflow and zero unreachable actions at any supported width, text scale, content length or keyboard state.
- Long values, translations, empty values and large datasets are designed conditions, not edge cases.
- Platform-conditional destinations (Call log = Android only; Call report = web only for a plain agent) are **navigation** decisions, not layout ones: the destination is absent, not disabled.

## 10. Verification evidence

```
node tools/build-route-ledger.mjs   # derive reachability from the router guard
node tools/check-ia-coverage.mjs    # enforce the three IA invariants
node tools/build-ia-doc.mjs         # regenerate this document
```

`check-ia-coverage.mjs` proves:

1. **No orphan route** — all 127 routes belong to exactly one capability.
2. **No dead navigation** — every navigation destination is reachable by at least one persona.
3. **No silent loss of access** — no persona can reach a route whose capability leaves
   them without a navigation, in-page or deep-link entry point.

## 11. Open risks and decisions needed

| # | Item | Blocks |
|---|---|---|
| G2-1 | The demotion-notice contract (§7) changes on-screen copy and, where peer demotion replaces a home bounce, the landing route. Needs an owner decision per changed route. | G3 |
| G2-2 | `Q-002` — whether the public marketing and legal surface is in scope. This model assumes **yes** (approved-baseline §02 "all public and authenticated screens"). | G2 exit |
| G2-3 | `Q-003` — `/embed/:token` is a login-less public dashboard. Same design system, or a separate embed skin? | G3 |
| G2-4 | Zone labels (Today, Work, Team, Insight, Money, Setup, Account) are proposals. Wrong labels are expensive after G3 — confirm before the component library is built. | G3 |
| G2-5 | The 3 in-page and deep-link-only capabilities have no navigation affordance by design. Each needs an explicit designed entry point in its parent screen, or it becomes unreachable in practice. | G5 |
| G2-6 | `Q-001` — no named design-system lead or product designers. | G3 |
| G2-7 | *(closed 28-Aug-2026, `D-008`)* — the CRM boundary was gated (§4b). The **Work** zone no longer exists for any HR-only persona. | — |
