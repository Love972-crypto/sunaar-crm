#!/usr/bin/env node
// G1 — route x role x action x state ledger generator.
//
// Mirrors app/lib/core/router.dart's `redirect` guard IN DECLARATION ORDER so every
// reachability cell in docs/programme/ROUTE-ROLE-STATE-LEDGER.md is derived, not
// asserted. When router.dart changes, re-run this and diff the ledger.
//
//   node tools/build-route-ledger.mjs
//
// Functional authority is the repository (AGENTS.md UI Source Rule). This file
// encodes that authority; it makes no visual claim.

import { readFileSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join, resolve } from 'node:path';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const ROUTER = join(root, 'app/lib/core/router.dart');
const SHELL = join(root, 'app/lib/pages/app/app_shell.dart');

/* ------------------------------------------------------------------ personas */

const PERSONAS = [
  { id: 'anon', label: 'signed out', role: null, crm: false },
  { id: 'owner', label: 'super_admin (owner)', role: 'super_admin', crm: true },
  { id: 'admin-crm', label: 'admin - CRM', role: 'admin', crm: true },
  { id: 'admin-hr', label: 'admin - HR-only', role: 'admin', crm: false },
  { id: 'manager-crm', label: 'manager - CRM', role: 'manager', crm: true },
  { id: 'manager-hr', label: 'manager - HR-only', role: 'manager', crm: false },
  { id: 'user-crm', label: 'user - CRM', role: 'user', crm: true },
  { id: 'user-hr', label: 'user - HR-only', role: 'user', crm: false },
];

const ADMIN = new Set(['super_admin', 'admin']);
const MGR = new Set(['super_admin', 'admin', 'manager']);

/* ------------------------------------------ guard mirror (router.dart order) */

const CRM_SURFACE_ROOTS = [
  '/app/dashboard', '/app/pipeline', '/app/tasks', '/app/leads', '/app/calls',
  '/app/reports/source-performance', '/app/incentives', '/app/crm-performance', '/app/erp-bills', '/app/reports/funnel', '/app/reports/crm',
  '/app/reports/embed', '/app/reports/agent-productivity', '/app/reports/sla-breach',
  '/app/reports/schedules', '/app/reports/custom', '/app/crm-settings',
  '/app/import', '/app/imports', '/app/settings/custom-fields',
  '/app/settings/automations', '/app/settings/email-suppression',
  '/app/settings/whatsapp-templates', '/app/settings/ai-agents',
  '/app/social/inbox', '/app/social/instagram-inbox',
  // D-008 (Q-005, 28-Aug-2026) - lead sources and customer messaging joined the boundary.
  '/app/whatsapp-broadcasts', '/app/settings/whatsapp-broadcasts',
  '/app/settings/whatsapp-connect', '/app/social/facebook-connect',
  '/app/social/instagram-connect', '/app/social/google-sheets-connect',
  '/app/website-forms', '/app/lead-webhooks',
];

const homeRouteFor = (role) => (role === 'super_admin' ? '/app/org' : '/app/attendance');
const isCrmSurfacePath = (p) =>
  p === '/app' || CRM_SURFACE_ROOTS.some((r) => p === r || p.startsWith(r + '/'));

/** Returns null when the route renders, else the redirect target. */
function guard(loc, { role, crm, web }) {
  const sw = (p) => loc.startsWith(p);
  const isWrite = /\/(new|edit|import)$/.test(loc);

  const loggedIn = role !== null;
  const atAuth = loc === '/login' || sw('/signup');

  // Signed out: public surfaces render; anything under /app bounces to /login.
  if (!loggedIn) return loc.startsWith('/app') ? '/login' : null;

  if (loc === '/') return homeRouteFor(role);             // signed in never sees the landing page
  if (atAuth) return homeRouteFor(role);                  // authed user bounced off auth screens
  if (!loc.startsWith('/app')) return null;               // public / legal / embed / sso

  // 1. CRM surface boundary - runs before every narrower role guard.
  if (!crm && role !== 'super_admin' && isCrmSurfacePath(loc)) return homeRouteFor(role);

  // 2. Asset custody split.
  if (loc === '/app/assets') {
    if (role === 'user') return '/app/my-assets';
    if (!MGR.has(role)) return '/app';
    return null;
  }
  if (loc === '/app/my-assets') {
    if (role === 'super_admin') return '/app/org';
    if (!new Set(['admin', 'manager', 'user']).has(role)) return '/app';
    return null;
  }

  // 3. Org config: manager reads, admin writes.
  for (const p of ['/app/branches', '/app/users', '/app/departments', '/app/designations', '/app/shifts']) {
    if (sw(p)) {
      if (isWrite && !ADMIN.has(role)) return p;
      if (!MGR.has(role)) return '/app';
      return null;
    }
  }

  if (sw('/app/billing')) return ADMIN.has(role) ? null : '/app';
  if (['/app/import', '/app/imports', '/app/import/consent'].includes(loc))
    return ADMIN.has(role) ? null : homeRouteFor(role);

  // 4. Admin-only settings sub-routes (bounce to /app/settings).
  for (const p of ['/app/settings/custom-fields', '/app/settings/ai-agents', '/app/settings/security',
    '/app/settings/sso', '/app/settings/whatsapp-templates', '/app/settings/automations',
    '/app/settings/email-suppression', '/app/settings/webhooks', '/app/settings/webhook-deliveries',
    '/app/settings/audit-log', '/app/settings/dpdp', '/app/settings/data-export',
    '/app/settings/whatsapp-connect'])
    if (sw(p)) return ADMIN.has(role) ? null : '/app/settings';

  if (sw('/app/crm-settings')) return ADMIN.has(role) ? null : homeRouteFor(role);

  // 5. Admin-only, bounce home.
  for (const p of ['/app/payroll', '/app/payroll-groups', '/app/loan-advance', '/app/arrears',
    '/app/fnf', '/app/integrations', '/app/social/facebook-connect', '/app/social/instagram-connect',
    '/app/social/google-sheets-connect', '/app/website-forms', '/app/lead-webhooks', '/app/webhooks',
    '/app/reports/source-performance', '/app/reports/funnel', '/app/reports/schedules',
    '/app/reports/custom', '/app/hr-policy'])
    if (sw(p)) return ADMIN.has(role) ? null : '/app';

  if (sw('/app/reports/crm')) return MGR.has(role) ? null : '/app';
  if (sw('/app/reports/embed')) return ADMIN.has(role) ? null : '/app/reports/crm';
  if (sw('/app/whatsapp-broadcasts') || sw('/app/settings/whatsapp-broadcasts'))
    return ADMIN.has(role) ? null : '/app/settings';
  if (sw('/app/attendance/branch-today')) return MGR.has(role) ? '/app/org' : '/app/attendance';
  if (sw('/app/attendance/register') || sw('/app/attendance/permissions'))
    return MGR.has(role) ? null : '/app/attendance';
  if (sw('/app/leave-types')) return MGR.has(role) ? null : '/app';
  if (loc === '/app/reports' || sw('/app/reports/')) return MGR.has(role) ? null : '/app';
  if (loc === '/app/org') return MGR.has(role) ? null : '/app/attendance';
  if (sw('/app/attendance/corrections/queue'))
    return MGR.has(role) ? null : '/app/attendance/corrections';
  if (sw('/app/leave/queue') || sw('/app/leave/balance-summary'))
    return MGR.has(role) ? null : '/app/leave/history';
  if (sw('/app/movement/queue') || sw('/app/movement/live') || sw('/app/movement/history'))
    return MGR.has(role) ? null : '/app/movement/my';
  if (sw('/app/movement/settings')) return ADMIN.has(role) ? null : '/app/movement/my';
  if (loc === '/app/movement/my' && role === 'super_admin') return '/app/movement/queue';

  // 6. Owner has no personal "Me" surfaces.
  if (role === 'super_admin') {
    if (loc === '/app/attendance/corrections') return '/app/attendance/corrections/queue';
    if (['/app/leave', '/app/leave/history', '/app/leave/balance'].includes(loc)) return '/app/leave/queue';
    if (loc === '/app/my-payslips') return '/app/org';
  }

  if (sw('/app/holidays')) return MGR.has(role) ? null : '/app';
  if ((loc === '/app/attendance' || loc === '/app/attendance/history') && role === 'super_admin')
    return '/app/org';
  if (sw('/app/calls/sync-health') || sw('/app/calls/coaching-queue'))
    return MGR.has(role) ? null : '/app';
  if (sw('/app/calls/report'))
    return MGR.has(role) || (web && role === 'user') ? null : '/app';
  if (loc === '/app/calls' && role === 'super_admin') return '/app/calls/sync-health';
  if (loc === '/app/calls' && web) return '/app';

  return null;
}

/* -------------------------------------------------------------- repo parsing */

function balanced(text, start) {
  let depth = 0;
  for (let j = start; j < text.length; j++) {
    if (text[j] === '(') depth++;
    else if (text[j] === ')' && --depth === 0) return j;
  }
  return -1;
}

function parseRoutes() {
  const src = readFileSync(ROUTER, 'utf8');
  const out = [];
  for (const m of src.matchAll(/GoRoute\(/g)) {
    const s = m.index + m[0].length - 1;
    const body = src.slice(s + 1, balanced(src, s));
    const path = body.match(/path:\s*'([^']*)'/)?.[1];
    if (!path) continue;
    const pages = [...new Set([...body.matchAll(/\b([A-Z][A-Za-z0-9_]*(?:Page|View))\s*\(/g)].map((x) => x[1]))];
    out.push({
      path,
      line: src.slice(0, m.index).split('\n').length,
      activeNav: body.match(/activeNav:\s*'([^']*)'/)?.[1] ?? null,
      title: body.match(/title:\s*'([^']*)'/)?.[1] ?? null,
      aliasOnly: pages.length === 0,
      pages,
    });
  }
  return out;
}

/** route -> nav id, from app_shell.dart's _routeFor map. */
function parseNavRoutes() {
  const src = readFileSync(SHELL, 'utf8');
  const start = src.indexOf('_routeFor = <String, String>{');
  const block = src.slice(start, src.indexOf('};', start));
  const map = {};
  for (const m of block.matchAll(/'([\w-]+)':\s*'([^']+)'/g)) {
    const route = m[2].split('?')[0];
    if (!map[route]) map[route] = m[1];
  }
  return map;
}

/* --------------------------------------------- surface family + state contract */

const FAMILY_RULES = [
  [/^\/(splash|login|signup|sso)/, 'Entry & identity'],
  [/^\/$|^\/(privacy|terms|security|dpa|grievance)$/, 'Public & legal'],
  [/^\/embed\//, 'Public embed'],
  [/^\/app\/legal\//, 'Public & legal'],
  [/^\/app\/onboarding/, 'Entry & identity'],
  [/(\/new$|\/edit$|\/import$|\/import\/consent$|form)/, 'Input flow'],
  [/:id/, 'Detail surface'],
  [/(report|dashboard|overview|analytics|funnel|performance|usage|balance-summary)/, 'Content surface'],
  [/(queue|register|history|logs|inbox|imports|tasks|pipeline|holidays|suppression|deliveries|audit-log|users|branches|departments|designations|shifts|assets|payslips|leads|calls|corrections|leave|movement|attendance|payroll|arrears|fnf|loan-advance)/, 'Data operation'],
  [/(settings|config|policy|types|groups|permissions|connect|webhooks|website-forms|integrations|billing|agents|templates|automations|custom-fields|dpdp|data-export|sso|broadcasts|crm-settings)/, 'Configuration'],
];
const familyFor = (p) => FAMILY_RULES.find(([re]) => re.test(p))?.[1] ?? 'Content surface';

// approved-baseline 04 + 10: state families every surface must design.
const BASE_STATES = ['loading', 'skeleton', 'empty', 'error', 'offline', 'timeout', 'permission-denied', 'success'];
const EXTRA_STATES = {
  'Input flow': ['invalid', 'partial', 'submitting', 'retry', 'unsaved-changes', 'keyboard-open'],
  'Data operation': ['no-results-after-filter', 'partial-page', 'bulk-selection', 'export-in-progress'],
  'Detail surface': ['not-found', 'stale', 'related-empty'],
  'Entry & identity': ['invalid-credentials', 'locked', 'expired-session', 'keyboard-open'],
  Configuration: ['invalid', 'saving', 'destructive-confirm'],
  'Content surface': ['no-data-in-range', 'partial-data'],
  'Public embed': ['token-invalid', 'token-expired'],
  'Public & legal': [],
};

/** Data contract: which *_api.dart services the page widget imports. */
const PAGE_DIRS = ['app/lib/pages/app/', 'app/lib/pages/app/reports/', 'app/lib/pages/', 'app/lib/pages/legal/', 'app/lib/pages/landing/'];
function apisFor(pages) {
  const found = new Set();
  for (const p of pages) {
    const snake = p.replace(/([a-z0-9])([A-Z])/g, '$1_$2').toLowerCase();
    for (const dir of PAGE_DIRS) {
      let src;
      try {
        src = readFileSync(join(root, dir + snake + '.dart'), 'utf8');
      } catch {
        continue;
      }
      for (const m of src.matchAll(/services\/([a-z0-9_]+_api)\.dart/g)) found.add(m[1]);
      break;
    }
  }
  return [...found].sort();
}

/* ------------------------------------------------------------------ assemble */

const routes = parseRoutes();
const navRoutes = parseNavRoutes();
const rows = routes.map((r) => {
  const family = familyFor(r.path);
  const access = {};
  for (const p of PERSONAS) {
    const web = guard(r.path, { role: p.role, crm: p.crm, web: true });
    const android = guard(r.path, { role: p.role, crm: p.crm, web: false });
    access[p.id] =
      web === null && android === null
        ? 'YES'
        : web === null
          ? 'web only (Android -> ' + android + ')'
          : android === null
            ? 'Android only (web -> ' + web + ')'
            : '-> ' + web;
  }
  return {
    path: r.path,
    line: r.line,
    pages: r.pages,
    aliasOnly: r.aliasOnly,
    activeNav: r.activeNav,
    title: r.title,
    family,
    navId: navRoutes[r.path] ?? null,
    apis: apisFor(r.pages),
    states: [...BASE_STATES, ...(EXTRA_STATES[family] ?? [])],
    access,
  };
});

const reachable = Object.fromEntries(
  PERSONAS.map((p) => [p.id, rows.filter((r) => r.access[p.id] === 'YES' || r.access[p.id].includes('only')).length]),
);

writeFileSync(
  join(root, 'docs/programme/route-ledger.json'),
  JSON.stringify({
    generatedFrom: 'app/lib/core/router.dart + app/lib/pages/app/app_shell.dart',
    routeCount: rows.length,
    personas: PERSONAS,
    reachablePerPersona: reachable,
    rows,
  }, null, 1) + '\n',
);

console.log('[route-ledger] ' + rows.length + ' routes x ' + PERSONAS.length + ' personas');
console.log('[route-ledger] reachable per persona:', reachable);
console.log('[route-ledger] families:', rows.reduce((a, r) => ((a[r.family] = (a[r.family] || 0) + 1), a), {}));
console.log('[route-ledger] routes with no nav entry: ' + rows.filter((r) => !r.navId).length);

/* ------------------------------------------------------- markdown emission */

const NL = String.fromCharCode(10);

const CELL = (v) =>
  v === 'YES' ? 'Y'
    : v.startsWith('Android only') ? 'A' + '\u00b9'
      : v.startsWith('web only') ? 'W' + '\u00b2'
        : v.replace('-> ', '\u21e2 ');

const uniquePages = new Map();
for (const r of rows) for (const p of r.pages) uniquePages.set(p, [...(uniquePages.get(p) ?? []), r.path]);
const sharedPages = [...uniquePages.entries()].filter(([, v]) => v.length > 1);
const aliasRoutes = rows.filter((r) => r.aliasOnly);
const paramRoutes = rows.filter((r) => r.path.includes(':'));
const noNav = rows.filter((r) => !r.navId && r.path.startsWith('/app'));

const head = [
  '#', 'Route', 'Page widget', 'Surface family', 'Nav id',
  'Anon', 'Owner', 'Adm-CRM', 'Adm-HR', 'Mgr-CRM', 'Mgr-HR', 'Usr-CRM', 'Usr-HR',
  'Data contract (API services)',
];

const table = [
  '| ' + head.join(' | ') + ' |',
  '|' + head.map(() => '---').join('|') + '|',
  ...rows.map((r, i) =>
    '| ' + [
      i + 1,
      '`' + r.path + '`',
      r.pages.length ? r.pages.join(' + ') : '_(alias/redirect)_',
      r.family,
      r.navId ? '`' + r.navId + '`' : '—',
      ...PERSONAS.map((p) => CELL(r.access[p.id])),
      r.apis.length ? r.apis.map((a) => '`' + a + '`').join(', ') : '—',
    ].join(' | ') + ' |'),
].join('\n');

const summary = PERSONAS.map((p) =>
  '| ' + p.label + ' | ' + reachable[p.id] + ' | ' + (127 - reachable[p.id]) + ' | ' +
  Math.round((reachable[p.id] / 127) * 100) + '% |').join('\n');

const familyStates = Object.entries(EXTRA_STATES).map(([f, extra]) =>
  '| ' + f + ' | ' + rows.filter((r) => r.family === f).length + ' | ' +
  [...BASE_STATES, ...extra].join(' · ') + ' |').join('\n');

const md = `# Route x Role x Action x State Ledger (G1)

> **Generated — do not hand-edit.** Produced by \`node tools/build-route-ledger.mjs\` from
> \`app/lib/core/router.dart\` and \`app/lib/pages/app/app_shell.dart\`. Machine-readable
> companion: \`docs/programme/route-ledger.json\`. Re-run and diff after any router change.
>
> **Functional authority only.** This ledger records what the repository enforces:
> routes, guards, role reachability, nav placement and data contracts. It makes **no**
> visual claim — Figma is the sole visual authority
> (\`FIGMA-SOURCE-MANIFEST.md\`).

## 1. Method

Every reachability cell is computed by an evaluator that mirrors the \`redirect\` guard in
\`app/lib/core/router.dart\` **in declaration order** (go_router evaluates redirects
sequentially, not longest-prefix). The evaluator is the \`guard()\` function in
\`tools/build-route-ledger.mjs\`; when a guard changes, the ledger changes with it.

Legend: **Y** renders · **A**${'\u00b9'} Android app only · **W**${'\u00b2'} web only ·
**${'\u21e2'} /path** guard redirects there.

${'\u00b9'} \`/app/calls\` reads the device call log via a MethodChannel, so it is Android-only.
${'\u00b2'} \`/app/calls/report\` is open to a plain agent on web only (owner rule 22-Jul-2026).

## 2. Personas

The product has 4 roles (\`super_admin\`, \`admin\`, \`manager\`, \`user\`) crossed with the
tenant \`is_crm_user\` flag. \`super_admin\` is exempt from the CRM boundary, so **7 personas**
are behaviourally distinct — every design gate must cover all 7, not 4.

| Persona | Role | \`is_crm_user\` | Landing route |
|---|---|---|---|
${PERSONAS.map((p) => '| ' + p.label + ' | ' + (p.role ? '`' + p.role + '`' : '—') + ' | ' + (!p.role ? '—' : p.role === 'super_admin' ? 'n/a (exempt)' : String(p.crm)) + ' | `' + (p.role ? homeRouteFor(p.role) : '/login') + '` |').join(NL)}

## 3. Coverage summary

**${rows.length} declared routes** (\`GoRoute\` count in \`router.dart\`).

| Persona | Routes reachable | Guarded away | Coverage |
|---|---:|---:|---:|
${summary}

Sum of **authenticated** persona-route pairs to design and verify: **${PERSONAS.filter((p) => p.role).reduce((a, p) => a + reachable[p.id], 0)}**
(before breakpoint and state multipliers).

## 4. Deduplication (approved-baseline §02 ESTIMATION RULE)

Route declarations are **not** unique screens. Before any forecast is committed:

| Class | Count | Detail |
|---|---:|---|
| Declared routes | ${rows.length} | — |
| Alias / redirect-only (no page widget) | ${aliasRoutes.length} | ${aliasRoutes.map((r) => '`' + r.path + '`').join(', ') || '—'} |
| Parameterised (\`:id\`) routes | ${paramRoutes.length} | ${paramRoutes.map((r) => '`' + r.path + '`').join(', ')} |
| Distinct page widgets | ${uniquePages.size} | the real screen-design unit |
| Page widgets serving >1 route | ${sharedPages.length} | ${sharedPages.map(([p, v]) => '`' + p + '` (' + v.length + ')').join(', ')} |
| \`/app/*\` routes with no nav destination | ${noNav.length} | reached by deep link, in-page action or redirect only — each still needs a designed entry path |

**Design unit for the forecast: ${uniquePages.size} distinct page widgets**, not ${rows.length} routes.
The ${noNav.length} nav-less \`/app/*\` routes are the highest inventory risk: they have no
navigation affordance, so they are the easiest to miss in an IA-driven design pass.

## 5. Required state contract

approved-baseline §04 and §10 make exceptional conditions first-class. Every route inherits
the base state set for its surface family. A route is not "designed" until every listed state
has a named Figma variant at every applicable breakpoint.

| Surface family | Routes | Required states |
|---|---:|---|
${familyStates}

Applied to every route, additionally: **responsive** (desktop / tablet / mobile),
**text scale**, **long-content overflow**, **mobile keyboard-open**, and
**hidden vs disabled vs denied** permission treatment.

## 6. The ledger

${table}

## 7. Fields still to be filled per route

The columns above are derived from code and are therefore trustworthy. The following
ledger fields required by approved-baseline §04 are **not** machine-derivable and remain
open work, to be completed per wave before its G5 gate:

feature owner · tenant context notes · per-route action list (buttons, bulk actions,
exports, uploads, destructive operations) · per-field validation rules · audit
expectations · Figma frame/version · component dependencies · implementation PR ·
test evidence · approval and cutover status.

The data-contract column names the API **service modules** each page imports; the exact
endpoint, request shape and permission per action still needs a per-route pass against
\`backend/src/routes/\`.
`;

writeFileSync(join(root, 'docs/programme/ROUTE-ROLE-STATE-LEDGER.md'), md);
console.log('[route-ledger] markdown written: ' + md.split('\n').length + ' lines');
console.log('[route-ledger] distinct page widgets: ' + uniquePages.size + ', shared: ' + sharedPages.length + ', alias-only: ' + aliasRoutes.length);
