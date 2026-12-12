#!/usr/bin/env node
// G5 gate - Figma frame coverage.
//
// The route ledger says the design unit is the distinct page widget, not the route
// (ROUTE-ROLE-STATE-LEDGER.md section 4). This gate proves three things about
// docs/programme/frame-coverage.json:
//
//   1. NO UNTRACKED SCREEN - every page widget in the route ledger has an entry.
//   2. NO INVENTED FRAME   - every frame an entry names exists in the inventory snapshot.
//   3. NO SILENT GAP       - a widget with no frame must say which wave will draw it,
//                            at which breakpoints, and why - a gap is allowed, a gap
//                            nobody wrote down is not.
//
// It also fails on a frame family that neither designs a page widget nor appears in
// `unrouted` with a reason: a frame matching no shipped route is a screen someone will
// build that the product does not have.
//
//   node tools/check-frame-coverage.mjs
//
// The inventory is a hand-refreshed snapshot of Figma file 00 so the gate runs offline
// and in CI. Refresh it in the same change that adds or renames a frame.

import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join, resolve } from 'node:path';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const ledger = JSON.parse(readFileSync(join(root, 'docs/programme/route-ledger.json'), 'utf8'));
const map = JSON.parse(readFileSync(join(root, 'docs/programme/frame-coverage.json'), 'utf8'));

const errors = [];
const inventory = new Set(Object.values(map.inventory).flat());
const BANDS = new Set(['desktop', 'tablet', 'mobile', 'android']);

/* ------------------------------------------------ 1. every page widget has an entry */

const widgets = new Map();
for (const row of ledger.rows) {
  if (row.aliasOnly) continue;
  for (const page of row.pages ?? []) {
    if (!widgets.has(page)) widgets.set(page, []);
    widgets.get(page).push(row.path);
  }
}

for (const [widget, routes] of widgets) {
  const entry = map.coverage[widget];
  if (!entry) {
    errors.push(`page widget has no coverage entry: ${widget} (${routes.join(', ')})`);
    continue;
  }
  const declared = [...(entry.routes ?? [])].sort().join(', ');
  const actual = [...routes].sort().join(', ');
  if (declared !== actual)
    errors.push(`${widget}: routes drifted - ledger says [${actual}], map says [${declared}]`);
}

for (const widget of Object.keys(map.coverage))
  if (!widgets.has(widget)) errors.push(`coverage entry for a page widget the router no longer has: ${widget}`);

/* ------------------------------------------------ 2 & 3. frames exist, gaps are named */

let drawn = 0;
let toDraw = 0;
for (const [widget, entry] of Object.entries(map.coverage)) {
  const frames = [entry.frame, ...(entry.alsoFrames ?? [])].filter(Boolean);
  for (const f of frames)
    if (!inventory.has(f)) errors.push(`${widget}: names a frame that is not in the inventory: "${f}"`);

  if (entry.status === 'drawn') {
    drawn += 1;
    if (!entry.frame) errors.push(`${widget}: status is drawn but no frame is named`);
  } else if (entry.status === 'to-draw') {
    toDraw += 1;
    if (entry.frame) errors.push(`${widget}: status is to-draw but a frame is named`);
    if (!entry.wave) errors.push(`${widget}: to-draw with no wave to draw it in`);
    if (!entry.reason) errors.push(`${widget}: to-draw with no reason - say what the screen is`);
    if (!Array.isArray(entry.bands) || entry.bands.length === 0)
      errors.push(`${widget}: to-draw with no breakpoints listed`);
    else
      for (const b of entry.bands)
        if (!BANDS.has(b)) errors.push(`${widget}: unknown breakpoint "${b}"`);
  } else {
    errors.push(`${widget}: status must be "drawn" or "to-draw", got "${entry.status}"`);
  }
}

/* ------------------------------------------------ 4. no frame without a screen */

const used = new Set(
  Object.values(map.coverage).flatMap((c) => [c.frame, ...(c.alsoFrames ?? [])]).filter(Boolean),
);
for (const frame of inventory)
  if (!used.has(frame) && !map.unrouted?.[frame])
    errors.push(
      `frame designs no page widget and is not listed in "unrouted": "${frame}" - ` +
        'either point a page widget at it, or record which routed screen it overlays.',
    );

for (const frame of Object.keys(map.unrouted ?? {}))
  if (!inventory.has(frame)) errors.push(`"unrouted" names a frame that is not in the inventory: "${frame}"`);

/* ------------------------------------------------ report */

const pct = ((drawn / widgets.size) * 100).toFixed(0);
console.log(
  `frame coverage: ${drawn}/${widgets.size} page widgets drawn (${pct}%), ${toDraw} to draw, ` +
    `${inventory.size} frame families in the inventory snapshot (${map._inventoryAsOf}).`,
);

if (errors.length) {
  console.error(`\ncheck-frame-coverage: ${errors.length} problem(s)\n`);
  for (const e of errors) console.error(`  - ${e}`);
  process.exit(1);
}
console.log('check-frame-coverage: OK');
