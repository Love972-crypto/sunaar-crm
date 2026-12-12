#!/usr/bin/env node
// G2 gate - information-architecture coverage and behaviour-preservation check.
//
// Proves three things about tools/ia-model.json against the derived route ledger:
//   1. NO ORPHAN ROUTE  - every declared route belongs to exactly one capability.
//   2. NO DEAD NAV      - every navigation destination is reachable by someone.
//   3. NO SILENT LOSS   - no persona can reach a route whose capability gives them
//                         no navigation, in-page or deep-link entry point.
//
// (3) is the behaviour-preservation test from approved-baseline 08: the new IA may
// reorganise HOW users reach a capability, but it may not remove their access to one.
//
//   node tools/check-ia-coverage.mjs
//
// Requires docs/programme/route-ledger.json (run tools/build-route-ledger.mjs first).

import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join, resolve } from 'node:path';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const ledger = JSON.parse(readFileSync(join(root, 'docs/programme/route-ledger.json'), 'utf8'));
const ia = JSON.parse(readFileSync(join(root, 'tools/ia-model.json'), 'utf8'));

const authed = ledger.personas.filter((p) => p.role);
const byPath = new Map(ledger.rows.map((r) => [r.path, r]));
const canReach = (path, personaId) => {
  const row = byPath.get(path);
  if (!row) return false;
  const v = row.access[personaId];
  return v === 'YES' || v.includes('only');
};

const errors = [];
const warnings = [];

/* -------------------------------------------------- 1. orphan / duplicate routes */

const assigned = new Map();
for (const cap of ia.capabilities) {
  for (const r of cap.routes) {
    if (!byPath.has(r)) errors.push(`unknown route in capability "${cap.id}": ${r}`);
    if (assigned.has(r)) errors.push(`route assigned twice: ${r} (${assigned.get(r)} and ${cap.id})`);
    assigned.set(r, cap.id);
  }
  if (cap.entry !== 'public' && !cap.primaryRoute) errors.push(`capability "${cap.id}" has no primaryRoute`);
  if (cap.primaryRoute && !cap.routes.includes(cap.primaryRoute))
    errors.push(`capability "${cap.id}" primaryRoute is not in its own routes`);
  if (!ia.zones.some((z) => z.id === cap.zone)) errors.push(`capability "${cap.id}" has unknown zone "${cap.zone}"`);
  for (const p of cap.parents ?? [])
    if (!ia.capabilities.some((c) => c.id === p)) errors.push(`capability "${cap.id}" has unknown parent "${p}"`);
}
const orphans = ledger.rows.map((r) => r.path).filter((p) => !assigned.has(p));
for (const o of orphans) errors.push(`ORPHAN ROUTE - no capability owns ${o}`);

/* ------------------------------------- 2. capability visibility, derived from guard */

const capVisible = new Map(); // capId -> Set(personaId) that can open its primaryRoute
for (const cap of ia.capabilities) {
  const s = new Set();
  for (const p of authed) if (cap.primaryRoute && canReach(cap.primaryRoute, p.id)) s.add(p.id);
  capVisible.set(cap.id, s);
}

/* ------------------------------------------------------------- 3. no dead nav */

const NAV = new Set(['nav-leaf', 'nav-group-child']);
for (const cap of ia.capabilities) {
  if (!NAV.has(cap.entry)) continue;
  if (capVisible.get(cap.id).size === 0)
    errors.push(`DEAD NAV - "${cap.id}" is a navigation destination no persona can open`);
}

/* ----------------------------- 3b. every non-top-level capability has an entry path */

const PARENTED = new Set(['in-page', 'detail-child', 'nav-group-child']);
for (const cap of ia.capabilities) {
  if (!PARENTED.has(cap.entry)) continue;
  const parents = cap.parents ?? [];
  if (parents.length === 0) {
    errors.push(`NO ENTRY PATH - "${cap.id}" is entry:${cap.entry} but declares no parent capability`);
    continue;
  }
  for (const p of capVisible.get(cap.id)) {
    if (!parents.some((par) => capVisible.get(par)?.has(p)))
      errors.push(
        `NO ENTRY PATH - persona "${p}" can open "${cap.id}" (${cap.primaryRoute}) but none of its ` +
          `parents [${parents.join(', ')}] are visible to them`,
      );
  }
}

/* --------------------------------------------------- 4. no silent loss of access */

for (const cap of ia.capabilities) {
  if (cap.entry === 'public') continue;
  const visible = capVisible.get(cap.id);
  for (const p of authed) {
    if (visible.has(p.id)) continue;
    const stranded = cap.routes.filter((r) => canReach(r, p.id));
    if (stranded.length) {
      errors.push(
        `SILENT LOSS - persona "${p.id}" can reach ${stranded.join(', ')} but cannot open ` +
          `"${cap.id}" via its primaryRoute ${cap.primaryRoute}; they would have no entry point`,
      );
    }
  }
}

/* ------------------------------------------------- 5. no empty zone for a persona */

for (const p of authed) {
  for (const z of ia.zones) {
    if (z.shell === 'none') continue;
    const caps = ia.capabilities.filter((c) => c.zone === z.id && NAV.has(c.entry));
    const open = caps.filter((c) => capVisible.get(c.id).has(p.id));
    if (caps.length && open.length === 0) {
      // Empty zones must be HIDDEN, not rendered empty. Recorded, not fatal.
      warnings.push(`zone "${z.id}" is empty for persona "${p.id}" - the shell must hide it entirely`);
    }
  }
}

/* -------------------------------------------------------- 6. breadth & depth report */

const rowsFor = (p) =>
  ia.capabilities.filter((c) => NAV.has(c.entry) && capVisible.get(c.id).has(p.id));

console.log('IA model ' + ia.version + ' vs ' + ledger.routeCount + ' declared routes\n');
console.log('Route coverage: ' + assigned.size + '/' + ledger.routeCount + ' assigned, ' + orphans.length + ' orphaned');
console.log('Capabilities: ' + ia.capabilities.length + ' across ' + ia.zones.length + ' zones\n');

console.log('Navigation breadth per persona (destinations rendered in the shell):');
for (const p of authed) {
  const caps = rowsFor(p);
  const leaves = caps.filter((c) => c.entry === 'nav-leaf').length;
  const zones = [...new Set(caps.map((c) => c.zone))];
  console.log(
    '  ' + p.id.padEnd(12) + ' ' + String(caps.length).padStart(2) + ' destinations (' +
      leaves + ' top-level) across ' + zones.length + ' zones: ' + zones.join(', '),
  );
}

const entryMix = ia.capabilities.reduce((a, c) => ((a[c.entry] = (a[c.entry] || 0) + 1), a), {});
console.log('\nEntry-type mix:', entryMix);

if (warnings.length) {
  console.log('\nWarnings (' + warnings.length + '):');
  for (const w of warnings) console.log('  - ' + w);
}

if (errors.length) {
  console.error('\nFAILED (' + errors.length + '):');
  for (const e of errors) console.error('  x ' + e);
  process.exit(1);
}
console.log('\nOK - no orphan routes, no dead navigation, no silent loss of access.');
