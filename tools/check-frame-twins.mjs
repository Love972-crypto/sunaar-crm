#!/usr/bin/env node
// G5/G7 gate — do the dark twins still MATCH their light frames structurally?
//
// `check-frame-contrast.mjs` reads what the frames PAINT. `check-frame-coverage.mjs` reads
// which frames EXIST. Neither compares a dark twin to its light frame, and the census that
// does (`D-294`) compares TEXT: it reports "214 pairs, 214 identical character for character,
// ZERO differing" and that sentence has been read for weeks as "the twins agree".
//
// They do not. Measured 9-Sep-2026: of 224 pairs, **104 diverge structurally** — 33 differ in
// root size, 55 in node count, 16 in inner shape. Two of them are frames a screen had already
// been built from: `Sheet - Add department (Mobile 390)` is 844 tall in light and 427 in dark,
// and its designation sibling is 844 vs 346. A dark twin can be a stale build of its light
// frame and every one of the eight gates stays green.
//
// This gate reads `docs/programme/frame-twins.json` — a committed, read-only export of each
// pair's structural fingerprint — and recomputes the comparison offline, the same trick
// `figma-variables.json` and `frame-contrast.json` use so the check runs in CI.
//
//   node tools/check-frame-twins.mjs
//
// The fingerprint is NAME-INSENSITIVE on purpose: node type, size and effective visibility to
// depth 3. A layer renamed from `Toast · error` to `Toast — error` is not a design divergence,
// and an earlier pass that hashed names reported 105 with punctuation among them.
//
// It fails on any pair that diverges and is not in the dated baseline, AND on any baselined
// pair that has stopped diverging — the baseline can only shrink, so a frame that gets fixed
// must be removed from the list rather than left to rot.

import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join, resolve } from 'node:path';

const HERE = dirname(fileURLToPath(import.meta.url));
const ROOT = resolve(HERE, '..');
const SNAPSHOT = join(ROOT, 'docs', 'programme', 'frame-twins.json');

const data = JSON.parse(readFileSync(SNAPSHOT, 'utf8'));
const failures = [];

// ── shape of the snapshot itself ────────────────────────────────────────────────
if (!Array.isArray(data.pairs) || data.pairs.length === 0) {
  console.error('[check-frame-twins] FAIL — frame-twins.json carries no pairs.');
  process.exit(1);
}
if (!data.baseline || typeof data.baseline !== 'object') {
  console.error('[check-frame-twins] FAIL — frame-twins.json carries no baseline.');
  process.exit(1);
}

const BUCKETS = ['rootSizeDiffers', 'nodeCountDiffers', 'innerShapeOnly'];
const baseline = new Map();
for (const bucket of BUCKETS) {
  for (const key of data.baseline[bucket] || []) {
    if (baseline.has(key)) {
      failures.push(`baseline lists ${key} twice (${baseline.get(key)} and ${bucket})`);
    }
    baseline.set(key, bucket);
  }
}

// ── the comparison ──────────────────────────────────────────────────────────────
/** Why a pair diverges, or null when it does not. Order matters: the most
 *  structural difference wins, so a pair is only ever in one bucket. */
function classify(row) {
  const [, , lw, lh, dw, dh, ln, dn, lsig, dsig] = row;
  if (lw !== dw || lh !== dh) return 'rootSizeDiffers';
  if (ln !== dn) return 'nodeCountDiffers';
  if (lsig !== dsig) return 'innerShapeOnly';
  return null;
}

const seen = new Set();
const counts = { rootSizeDiffers: 0, nodeCountDiffers: 0, innerShapeOnly: 0 };
let identical = 0;

for (const row of data.pairs) {
  if (!Array.isArray(row) || row.length !== 10) {
    failures.push(`malformed row: ${JSON.stringify(row)}`);
    continue;
  }
  const key = `${row[0]}|${row[1]}`;
  if (seen.has(key)) failures.push(`pair ${key} appears twice`);
  seen.add(key);

  const why = classify(row);
  if (!why) {
    identical++;
    if (baseline.has(key)) {
      failures.push(
        `${key} is in the baseline as ${baseline.get(key)} but no longer diverges — ` +
          'remove it from the list (the baseline can only shrink)'
      );
    }
    continue;
  }

  counts[why]++;
  const listed = baseline.get(key);
  if (!listed) {
    const [l, d, lw, lh, dw, dh, ln, dn] = row;
    failures.push(
      `NEW divergence ${l} (light) vs ${d} (dark): ${why} — ` +
        `${lw}x${lh}/${ln} nodes vs ${dw}x${dh}/${dn} nodes`
    );
  } else if (listed !== why) {
    failures.push(
      `${key} diverges as ${why} but the baseline files it under ${listed} — ` +
        'the frame changed; re-measure and move it'
    );
  }
}

// A baselined pair that is no longer in `pairs` at all is a silent drop.
for (const [key, bucket] of baseline) {
  if (!seen.has(key)) {
    failures.push(`baseline lists ${key} (${bucket}) but no such pair is in the snapshot`);
  }
}

// ── report ──────────────────────────────────────────────────────────────────────
const diverging = counts.rootSizeDiffers + counts.nodeCountDiffers + counts.innerShapeOnly;

if (failures.length) {
  console.error('[check-frame-twins] FAIL');
  for (const f of failures) console.error(`  - ${f}`);
  console.error(`${failures.length} problem(s).`);
  console.error(
    'A dark twin that has drifted from its light frame is a design question for the owner, ' +
      'not something to fix by editing an approved frame. Record it, then baseline it.'
  );
  process.exit(1);
}

console.log(
  `[check-frame-twins] OK — ${data.pairs.length} light/dark pairs (snapshot ${data._measuredOn}); ` +
    `${identical} structurally identical, ${diverging} diverging and all baselined ` +
    `(${counts.rootSizeDiffers} root size, ${counts.nodeCountDiffers} node count, ` +
    `${counts.innerShapeOnly} inner shape); ` +
    `${(data._unpairedDarkFrames || []).length} dark frames with no light twin, each with a reason.`
);
