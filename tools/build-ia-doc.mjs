#!/usr/bin/env node
// Emits docs/programme/G2-IA-AND-NAVIGATION.md from tools/ia-model.json and the
// derived route ledger. Generated, not hand-written, so the IA document can never
// drift from the model the G2 gate check runs against.
//
//   node tools/build-ia-doc.mjs
//
// Run tools/build-route-ledger.mjs and tools/check-ia-coverage.mjs first.

import { readFileSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join, resolve } from 'node:path';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const NL = String.fromCharCode(10);
const ledger = JSON.parse(readFileSync(join(root, 'docs/programme/route-ledger.json'), 'utf8'));
const ia = JSON.parse(readFileSync(join(root, 'tools/ia-model.json'), 'utf8'));

const authed = ledger.personas.filter((p) => p.role);
const byPath = new Map(ledger.rows.map((r) => [r.path, r]));
const canReach = (path, id) => {
  const v = byPath.get(path)?.access[id];
  return v === 'YES' || (v ?? '').includes('only');
};
const visible = new Map(
  ia.capabilities.map((c) => [c.id, new Set(authed.filter((p) => c.primaryRoute && canReach(c.primaryRoute, p.id)).map((p) => p.id))]),
);
const zoneById = new Map(ia.zones.map((z) => [z.id, z]));
const NAV = new Set(['nav-leaf', 'nav-group-child']);
const SHORT = { owner: 'O', 'admin-crm': 'Ac', 'admin-hr': 'Ah', 'manager-crm': 'Mc', 'manager-hr': 'Mh', 'user-crm': 'Uc', 'user-hr': 'Uh' };

/* ------------------------------------------------------------- capability map */

const capRows = ia.zones.flatMap((z) => {
  const caps = ia.capabilities.filter((c) => c.zone === z.id);
  return caps.map((c) => {
    const who = c.entry === 'public' ? 'everyone (no session)' : authed.filter((p) => visible.get(c.id).has(p.id)).map((p) => SHORT[p.id]).join(' ');
    return '| ' + [
      z.label,
      '**' + c.label + '**',
      c.goal,
      c.entry + (c.parents ? ' &larr; ' + c.parents.join(', ') : ''),
      c.routes.length,
      who || '—',
    ].join(' | ') + ' |';
  });
});

/* -------------------------------------------------------------- journey maps */

const journeys = authed.map((p) => {
  const caps = ia.capabilities.filter((c) => NAV.has(c.entry) && visible.get(c.id).has(p.id));
  const byZone = ia.zones
    .filter((z) => z.shell !== 'none')
    .map((z) => ({ z, items: caps.filter((c) => c.zone === z.id) }))
    .filter((x) => x.items.length);
  const primary = byZone.filter((x) => x.z.shell === 'primary');
  const routes = ledger.rows.filter((r) => canReach(r.path, p.id)).length;
  return {
    p,
    routes,
    dests: caps.length,
    zones: byZone,
    landing: p.role === 'super_admin' ? '/app/org' : '/app/attendance',
    topTasks: (primary[0]?.items ?? byZone[0]?.items ?? []).slice(0, 5).map((c) => c.label),
  };
});

const journeySections = journeys.map((j) =>
  '### ' + j.p.label + NL + NL +
  'Lands on `' + j.landing + '`. Reaches **' + j.routes + '** of ' + ledger.routeCount +
  ' routes through **' + j.dests + '** navigation destinations in **' + j.zones.length + '** zones.' + NL + NL +
  '| Zone | Destinations |' + NL + '|---|---|' + NL +
  j.zones.map((x) => '| **' + x.z.label + '** | ' + x.items.map((c) => c.label).join(' · ') + ' |').join(NL) + NL + NL +
  'Hidden entirely: ' +
  (ia.zones.filter((z) => z.shell !== 'none' && !j.zones.some((x) => x.z.id === z.id)).map((z) => z.label).join(', ') || '_none_') +
  '.' + NL,
).join(NL);

/* --------------------------------------------------- deep-link fallback taxonomy */

const capOf = new Map();
for (const c of ia.capabilities) for (const r of c.routes) capOf.set(r, c);
const fallbacks = new Map();
for (const r of ledger.rows) {
  for (const p of authed) {
    const v = r.access[p.id];
    if (v === 'YES' || v.includes('only')) continue;
    const target = v.replace(/^⇢ /, '').replace(/^-> /, '');
    fallbacks.set(target, (fallbacks.get(target) ?? 0) + 1);
  }
}
const HOME = new Set(['/app/attendance', '/app', '/app/org']);
const PARENT = new Set(['/app/settings', '/app/branches', '/app/users', '/app/departments', '/app/designations', '/app/shifts']);
const total = [...fallbacks.values()].reduce((a, b) => a + b, 0);
const bucket = (t) => (HOME.has(t) ? 'home' : PARENT.has(t) ? 'parent' : 'peer');
const buckets = { home: 0, parent: 0, peer: 0 };
for (const [t, n] of fallbacks) buckets[bucket(t)] += n;
const fallbackRows = [...fallbacks.entries()]
  .sort((a, b) => b[1] - a[1])
  .map(([t, n]) => '| `' + t + '` | ' + n + ' | ' + bucket(t) + ' | ' + (capOf.get(t)?.label ?? '—') + ' |')
  .join(NL);

/* ------------------------------------------- CRM surface-boundary consistency */

const reach = (path, id) => canReach(path, id);
const crmGated = [];
const crmUngated = [];
const CRM_ADJACENT_CAPS = new Set(['connections', 'campaigns', 'crm-config', 'message-templates', 'data-import', 'automations']);
for (const r of ledger.rows) {
  if (!r.path.startsWith('/app')) continue;
  const c = capOf.get(r.path);
  const ac = reach(r.path, 'admin-crm');
  const ah = reach(r.path, 'admin-hr');
  if (ac && !ah) crmGated.push(r.path);
  else if (ac && ah && c && (c.zone === 'work' || CRM_ADJACENT_CAPS.has(c.id))) crmUngated.push([r.path, c.label]);
}
const ungroupedByCap = [...crmUngated.reduce((m, [p, l]) => m.set(l, [...(m.get(l) ?? []), p]), new Map())];

/* ------------------------------------------------------------------- document */

const pct = (n) => Math.round((n / total) * 100);

const md = `# G2 — Fresh Information Architecture & Navigation

> **Generated — do not hand-edit.** Produced by \`node tools/build-ia-doc.mjs\` from
> \`tools/ia-model.json\` and \`docs/programme/route-ledger.json\`. The model is enforced by
> \`node tools/check-ia-coverage.mjs\`, which must pass before this gate can be approved.

**Status:** G2 review candidate · **Date:** ${ia.date} · **Model:** \`${ia.version}\`

## 1. What this is, and what it is not

This is the **information architecture** for the rebuilt product: which capabilities
exist, which goal each one serves, how they group, and how every persona reaches them.

It is **not** a visual design. No layout, colour, type, spacing, icon or component
decision is made here — those belong to G3 and to the approved Figma files
(\`FIGMA-SOURCE-MANIFEST.md\`). It is also not derived from the current navigation:
the legacy taxonomy (CRM / Integration / Live Tracking / Organization / Settings) is a
*system* taxonomy, and this model replaces it with a *goal* taxonomy.

**Behaviour preservation (approved-baseline §08).** The new navigation reorganises how
users reach capabilities. It does not change authentication, role visibility, tenant
scope, route guards or action permissions. That is enforced, not asserted: capability
visibility in this document is **derived from the router guard**, and
\`check-ia-coverage.mjs\` fails if any persona could reach a route with no entry point.

## 2. The organising idea

The tenant runs two products behind one login — a **CRM** and a **workforce system** —
and the \`is_crm_user\` flag decides which one a person sees. The legacy nav exposed that
seam directly. This model hides it, and organises by what someone is trying to do:

| Zone | The question it answers | Shell placement |
|---|---|---|
${ia.zones.map((z) => '| **' + z.label + '** | ' + z.goal + ' | ' + z.shell + ' |').join(NL)}

Two consequences worth stating plainly:

- **"Live Tracking" disappears as a menu.** Movement is not a feature area to a user; it
  is three different goals — *my trips* (Today), *approvals and the live map* (Team) and
  *tracking rules* (Setup). It is filed by goal, in three places.
- **"Integration" disappears as a one-item group.** Connecting a channel is part of
  Setup, next to the other things an admin configures once.

## 3. Capability map

${ia.capabilities.length} capabilities across ${ia.zones.length} zones, covering all
${ledger.routeCount} declared routes with **zero orphans**. Personas: O=owner,
Ac/Ah=admin CRM/HR-only, Mc/Mh=manager CRM/HR-only, Uc/Uh=user CRM/HR-only.

| Zone | Capability | Goal | Entry | Routes | Visible to |
|---|---|---|---|---:|---|
${capRows.join(NL)}

### Shared surfaces with two audiences

Three record-detail surfaces are reached from two different capabilities by two
different audiences, and must be designed for both readings — the person who *made* the
request, and the person *deciding* it:

${ia.capabilities.filter((c) => (c.parents ?? []).length > 1).map((c) => '- **' + c.label + '** (`' + c.primaryRoute + '`) — from ' + c.parents.map((x) => '_' + (ia.capabilities.find((y) => y.id === x)?.label ?? x) + '_').join(' and ')).join(NL)}

The owner reaches all three **only as an approver**: they have no personal attendance,
leave or movement record, so the "my" reading of these screens never applies to them.

## 4. Role journey maps

${journeySections}

### What the journey maps show

- **The product is seven different applications.** The owner sees ${journeys[0].dests} destinations;
  an HR-only employee sees ${journeys[journeys.length - 1].dests}. A single shell design that only works at one of
  those densities will fail at the other.
- **Only the owner has no Today.** \`super_admin\` is never attendance- or call-tracked,
  so their primary zone is Team. The shell must reorder, not just hide.
- **A plain CRM agent's Insight zone holds exactly one destination, and only on web**
  (Call report). On Android that zone is empty and must not render.

## 4b. The CRM surface boundary (resolved — \`D-008\`)

The capability mapping exposed a functional inconsistency: the \`is_crm_user\` boundary
blocked the CRM screens from an HR-only admin, but left the CRM *plumbing* open. That
admin could connect Facebook, Instagram, WhatsApp and Google Sheets lead sources, publish
website forms and incoming lead webhooks, and broadcast to customers — while unable to
open a single lead, customer, conversation or template.

**Owner decision, 28 August 2026: gate it.** Eight routes joined \`_crmSurfaceRoots\` in
\`app/lib/core/router.dart\` — the four lead-source connectors, website forms, incoming
lead webhooks, WhatsApp connect, and both broadcast paths. The boundary now blocks
**${crmGated.length} CRM routes** from an HR-only admin.

**Four routes were deliberately left out**, because gating them would have removed a
workforce capability rather than closing a CRM gap:

${ungroupedByCap.map(([label, paths]) => '- **' + label + '** — ' + paths.map((p) => '`' + p + '`').join(', ')).join(NL)}

Why each stays open:

- \`/app/settings/webhooks\` and \`/app/settings/webhook-deliveries\` carry **outbound**
  events, and \`eventBus.DOMAIN_EVENT_TYPES\` spans asset (17), customer (8), user (3),
  task (2) and attendance (2). An HR-only admin legitimately needs them.
- \`/app/integrations\` and \`/app/webhooks\` are **mixed hubs** — they list CRM connectors
  beside generic developer and data ones. Rather than gate the hub, each one now hides the
  cards that would bounce, asking \`crmSurfaceRedirect\` directly instead of keeping a
  second list, so hub and guard cannot drift apart.

**Consequence for the shell:** the **Work** zone is now empty for every HR-only persona
and must be hidden entirely — the one-destination Work zone is gone.

## 5. Desktop shell

| Element | Contract |
|---|---|
| Structure | Persistent left rail of zones; the active zone expands to its destinations. One canonical shell API for every authenticated route. |
| Zone order | ${ia.shell.primaryOrder.map((z) => zoneById.get(z).label).join(' → ')} → ${ia.shell.overflowOrder.map((z) => zoneById.get(z).label).join(' → ')} |
| Owner order | ${ia.shell.ownerException.primaryOrder.map((z) => zoneById.get(z).label).join(' → ')} — ${ia.shell.ownerException.reason} |
| Empty zones | **Hidden entirely, never rendered empty or disabled.** ${authed.length} personas produce ${authed.reduce((a, p) => a + ia.zones.filter((z) => z.shell !== 'none' && !ia.capabilities.some((c) => c.zone === z.id && NAV.has(c.entry) && visible.get(c.id).has(p.id))).length, 0)} zone-hiding cases across the matrix. |
| Global vs contextual | Search, notifications and account are global and live outside the zone rail. Every other action is contextual and belongs to the screen it acts on. |
| Active state | Exactly one zone and one destination are active. A destination reached by deep link or in-page action still resolves to its owning zone. |
| Collapse | The rail collapses to zone glyphs. Collapsed state must remain unambiguous for the ${journeys.find((j) => j.p.id === 'admin-crm').dests}-destination persona, not only the ${journeys.find((j) => j.p.id === 'user-hr').dests}-destination one. |
| Constrained width | Below the tablet breakpoint the rail becomes the mobile model. There is no intermediate drawer. |

## 6. Mobile shell

| Element | Contract |
|---|---|
| Structure | Bottom navigation with ${ia.shell.mobilePrimarySlots} primary slots plus **${ia.shell.mobileOverflow}**. No drawer. |
| Slot selection | Primary slots are the person's visible **zones**, in the order above, not flattened leaves. A zone opens to its destinations. |
| ${ia.shell.mobileOverflow} | Holds every zone that did not win a slot, plus Account. Its contents differ per persona and must be designed at both extremes. |
| One-hand reach | Primary destinations and the main action of each screen sit inside the thumb arc. |
| Keyboard open | Focused field, its validation, the submit action and the bottom navigation all stay reachable with the keyboard up. |
| Back behaviour | Back always returns to the owning zone's root, never to an unrelated persona-specific home. A deep-linked screen gets an explicit up-path to its zone. |
| Action placement | A screen has at most one primary floating action. Bulk and destructive actions live in the content area, never in the bottom bar. |

## 7. Deep-link and permission-fallback contract

Every route is deep-linkable. The guard already decides what happens when a persona
opens a route they may not see — **${total} denied route × persona pairs**. Grouped by
what the guard does today:

| Strategy | Pairs | Share | What the user experiences |
|---|---:|---:|---|
| **Home bounce** | ${buckets.home} | ${pct(buckets.home)}% | Lands on Punch In, Leads or Overview with no explanation |
| **Parent bounce** | ${buckets.parent} | ${pct(buckets.parent)}% | Lands on the read-level parent of a write route |
| **Peer demotion** | ${buckets.peer} | ${pct(buckets.peer)}% | Lands on the equivalent surface for *their* role |

Landing targets in full:

| Landing route | Pairs | Strategy | Capability |
|---|---:|---|---|
${fallbackRows}

**Finding — this is the largest single UX gap the inventory exposed.**
${pct(buckets.home)}% of denied deep links drop the user on an unrelated home screen with no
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

\`\`\`
node tools/build-route-ledger.mjs   # derive reachability from the router guard
node tools/check-ia-coverage.mjs    # enforce the three IA invariants
node tools/build-ia-doc.mjs         # regenerate this document
\`\`\`

\`check-ia-coverage.mjs\` proves:

1. **No orphan route** — all ${ledger.routeCount} routes belong to exactly one capability.
2. **No dead navigation** — every navigation destination is reachable by at least one persona.
3. **No silent loss of access** — no persona can reach a route whose capability leaves
   them without a navigation, in-page or deep-link entry point.

## 11. Open risks and decisions needed

| # | Item | Blocks |
|---|---|---|
| G2-1 | The demotion-notice contract (§7) changes on-screen copy and, where peer demotion replaces a home bounce, the landing route. Needs an owner decision per changed route. | G3 |
| G2-2 | \`Q-002\` — whether the public marketing and legal surface is in scope. This model assumes **yes** (approved-baseline §02 "all public and authenticated screens"). | G2 exit |
| G2-3 | \`Q-003\` — \`/embed/:token\` is a login-less public dashboard. Same design system, or a separate embed skin? | G3 |
| G2-4 | Zone labels (${ia.zones.filter((z) => z.shell !== 'none').map((z) => z.label).join(', ')}) are proposals. Wrong labels are expensive after G3 — confirm before the component library is built. | G3 |
| G2-5 | The ${ia.capabilities.filter((c) => c.entry === 'in-page' || c.entry === 'deep-link-only').length} in-page and deep-link-only capabilities have no navigation affordance by design. Each needs an explicit designed entry point in its parent screen, or it becomes unreachable in practice. | G5 |
| G2-6 | \`Q-001\` — no named design-system lead or product designers. | G3 |
| G2-7 | *(closed 28-Aug-2026, \`D-008\`)* — the CRM boundary was gated (§4b). The **Work** zone no longer exists for any HR-only persona. | — |
`;

writeFileSync(join(root, 'docs/programme/G2-IA-AND-NAVIGATION.md'), md);
console.log('[ia-doc] written: ' + md.split(NL).length + ' lines');
console.log('[ia-doc] denied pairs: ' + total + ' (home ' + buckets.home + ', parent ' + buckets.parent + ', peer ' + buckets.peer + ')');
