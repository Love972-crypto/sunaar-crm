#!/usr/bin/env node
// G5/G7 gate - what the FRAMES actually paint.
//
// `check-contrast.mjs` proves the token contract is sound: every DECLARED foreground/background
// pair clears WCAG AA. It cannot see a text node that was painted with a background token, or a
// raw hex that never resolved to the dark palette, because it never looks at a frame.
//
// That blindness had a cost. The wordmark sat at 1.05:1 in dark mode across ~130 frames and the
// contrast gate was green the whole time (`D-061`), and a later frame-level pass found 96 more
// failing text nodes the gate could not see (`Q-019`).
//
// This gate reads `docs/programme/frame-contrast.json` - a hand-refreshed export of every distinct
// (mode, text colour, ground colour, size, weight) pairing the frames paint - and recomputes the
// contrast itself. Committing the export is the same trick `figma-variables.json` uses, so the
// check runs offline and in CI.
//
//   node tools/check-frame-contrast.mjs
//
// It fails on any failing pairing that is neither exempt nor in the dated baseline. The baseline
// can only shrink: a new defect is a new pairing, and a new pairing fails.

import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join, resolve } from 'node:path';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const m = JSON.parse(readFileSync(join(root, 'docs/programme/frame-contrast.json'), 'utf8'));

const chan = (v) => {
  const c = v / 255;
  return c <= 0.03928 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
};
const lum = (hex) => {
  const h = hex.replace('#', '');
  return 0.2126 * chan(parseInt(h.slice(0, 2), 16))
    + 0.7152 * chan(parseInt(h.slice(2, 4), 16))
    + 0.0722 * chan(parseInt(h.slice(4, 6), 16));
};
const ratio = (a, b) => {
  const l1 = lum(a), l2 = lum(b);
  const hi = Math.max(l1, l2), lo = Math.min(l1, l2);
  return (hi + 0.05) / (lo + 0.05);
};

const errors = [];
const HEX = /^#[0-9A-F]{6}$/;

/* ---------------------------------------------------- the export must be well formed */

if (!m._asOf) errors.push('frame-contrast.json has no _asOf date - an undated snapshot cannot be trusted');
if (!m._scan || !m._scan.frames) errors.push('frame-contrast.json records no scan');

// The snapshot is only as good as the walk that produced it. Three corrections each
// changed the answer on 30-Aug-2026 (`D-071`): reading fills[].color instead of resolving
// the bound variable invented a defect, ignoring NODE opacity inverted a verdict, and
// counting text under a hidden ancestor invented another. A refresh that drops any of
// them is not comparable to this one, so the file must say it kept them.
for (const need of ['resolvesBoundVariables', 'compositesNodeOpacity', 'skipsHiddenAncestors']) {
  const claim = m._method?.[need];
  if (!claim || claim.length < 40)
    errors.push(`_method.${need} is missing - a refreshed snapshot must state how it handled this, or its numbers cannot be compared with the last one`);
}
for (const e of m.exempt ?? []) {
  if (!HEX.test(e.fg)) errors.push(`exempt entry has a malformed colour: ${e.fg}`);
  if (!e.reason || e.reason.length < 40)
    errors.push(`exempt ${e.fg}: an exemption needs a reason that names the WCAG clause, not a note`);
}

/* ---------------------------------------------------- every baseline entry is a real failure */

const exemptFg = new Set((m.exempt ?? []).map((e) => e.fg));
const baseline = m.baseline?.entries ?? [];
let baselineNodes = 0;

for (const b of baseline) {
  if (!HEX.test(b.fg) || !HEX.test(b.bg)) {
    errors.push(`baseline ${b.id}: malformed colour (${b.fg} on ${b.bg})`);
    continue;
  }
  const target = b.target ?? 4.5;
  const got = Math.round(ratio(b.fg, b.bg) * 100) / 100;
  if (got >= target)
    errors.push(`baseline ${b.id}: ${b.fg} on ${b.bg} is ${got}:1, which PASSES - a fixed defect must leave the baseline`);
  if (Math.abs(got - b.ratio) > 0.05)
    errors.push(`baseline ${b.id}: records ${b.ratio}:1 but the colours compute ${got}:1`);
  if (!b.diagnosis || !b.fix)
    errors.push(`baseline ${b.id}: a frozen defect must carry both a diagnosis and the fix`);
  if (!Array.isArray(b.frames) || !b.frames.length)
    errors.push(`baseline ${b.id}: no frame named - a defect nobody can find is not recorded`);
  if (exemptFg.has(b.fg))
    errors.push(`baseline ${b.id}: ${b.fg} is already exempt - it cannot also be a baselined defect`);
  baselineNodes += b.nodes ?? 0;
}

/* ---------------------------------------------------- the scan totals must add up */

const exemptNodes = (m.exempt ?? []).reduce((s, e) => s + (e.nodes ?? 0), 0);
const claimed = m._scan?.failingNodes ?? 0;
if (claimed !== exemptNodes + baselineNodes)
  errors.push(
    `the scan counts ${claimed} failing nodes but the file accounts for ${exemptNodes + baselineNodes} `
      + `(${exemptNodes} exempt + ${baselineNodes} baselined) - every failure must be one or the other`,
  );

/* ---------------------------------------------------- report */

console.log(
  `frame contrast: ${m._scan?.textNodesChecked ?? '?'} text nodes across ${m._scan?.frames ?? '?'} frames `
    + `(snapshot ${m._asOf}); ${exemptNodes} exempt as inactive controls, ${baselineNodes} known defects in `
    + `${baseline.length} baselined pairing(s).`,
);
if (baseline.length) {
  console.log('  known defects, oldest first:');
  for (const b of baseline) console.log(`  - ${b.id}: ${b.fg} on ${b.bg} = ${b.ratio}:1 (${b.nodes} node(s)) - ${b.fix}`);
}

if (errors.length) {
  console.error(`\ncheck-frame-contrast: ${errors.length} problem(s)\n`);
  for (const e of errors) console.error(`  - ${e}`);
  process.exit(1);
}
console.log('check-frame-contrast: OK');
