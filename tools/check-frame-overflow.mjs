#!/usr/bin/env node
// G5/G7 gate — does the text in a frame FIT the box it was drawn in?
//
// The nine gates before this one read what the frames PAINT (`check-frame-contrast`), which
// frames EXIST (`check-frame-coverage`), and whether a dark twin still MATCHES its light frame
// (`check-frame-twins`). None of them asks whether a text node is WIDER than the auto-layout
// parent that has to hold it.
//
// Measured 11-Sep-2026 (`D-383`): **21 frames** carry text that does not fit, and ten of them
// overflow by 50px or more. `New branch` and `New lead` at Mobile 390 keep the desktop's
// two-column `fields` row, giving each column **101px** to hold a 269px helper sentence — and
// both frames are approved, drawn, coverage-complete, contrast-clean and twin-baselined. The
// first screenshot of the mobile New branch frame shows labels cut mid-word.
//
// This gate reads `docs/programme/frame-overflow.json` — a committed, read-only export of every
// overflowing text node's measured width and its parent's inner content width — and recomputes
// the comparison offline, the same trick `figma-variables.json`, `frame-contrast.json` and
// `frame-twins.json` use so the check runs in CI.
//
//   node tools/check-frame-overflow.mjs
//
// It recomputes rather than reads: every recorded hit must still satisfy `w > inner`, and each
// frame's bucket is derived from its own worst overflow, so a snapshot edited to make a frame
// look fine fails instead of passing. It fails on any frame that is not in the dated baseline,
// on any baselined frame whose bucket has changed, and on any baselined frame that has stopped
// overflowing — the baseline can only shrink, so a frame that gets fixed must be removed from
// the list rather than left to rot.
//
// A frame that overflows is a design question for the owner. Fixing one means editing an
// approved Figma frame, which an agent does not do.

import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join, resolve } from 'node:path';

const HERE = dirname(fileURLToPath(import.meta.url));
const ROOT = resolve(HERE, '..');
const SNAPSHOT = join(ROOT, 'docs', 'programme', 'frame-overflow.json');
const CONTRAST = join(ROOT, 'docs', 'programme', 'frame-contrast.json');

const data = JSON.parse(readFileSync(SNAPSHOT, 'utf8'));
const failures = [];

// ── shape of the snapshot itself ────────────────────────────────────────────────
if (!Array.isArray(data.frames)) {
  console.error('[check-frame-overflow] FAIL — frame-overflow.json carries no frames array.');
  process.exit(1);
}
if (!data.baseline || typeof data.baseline !== 'object') {
  console.error('[check-frame-overflow] FAIL — frame-overflow.json carries no baseline.');
  process.exit(1);
}
if (!data._walked || !Array.isArray(data._walked.pages)) {
  console.error('[check-frame-overflow] FAIL — frame-overflow.json records no walk.');
  process.exit(1);
}

const BUCKETS = ['severe', 'moderate', 'hairline'];

/** Bucket is a pure function of the worst overflow on the frame. */
function classify(worst) {
  if (worst >= 50) return 'severe';
  if (worst >= 5) return 'moderate';
  return 'hairline';
}

// ── the walk really covered the file ────────────────────────────────────────────
// The per-page counts must sum to the recorded totals. A re-export that walked half the pages
// and still wrote "584" fails here rather than reporting a smaller census as an improvement.
{
  let frames = 0;
  let texts = 0;
  for (const row of data._walked.pages) {
    if (!Array.isArray(row) || row.length !== 3 || typeof row[1] !== 'number' || typeof row[2] !== 'number') {
      failures.push(`malformed page row: ${JSON.stringify(row)}`);
      continue;
    }
    frames += row[1];
    texts += row[2];
  }
  if (frames !== data._walked.frames) {
    failures.push(`the page rows sum to ${frames} frames but the walk claims ${data._walked.frames}`);
  }
  if (texts !== data._walked.textNodes) {
    failures.push(`the page rows sum to ${texts} text nodes but the walk claims ${data._walked.textNodes}`);
  }
  if (data._walked.effectivelyHidden > data._walked.textNodes) {
    failures.push('more text nodes are recorded hidden than were walked');
  }
}

// Cross-file: every page the contrast census scanned must also have been walked here. That
// file was measured independently on a different date, so this catches a walk that quietly
// stopped visiting a page.
try {
  const contrast = JSON.parse(readFileSync(CONTRAST, 'utf8'));
  const scanned = contrast?._scan?.pagesScanned;
  if (Array.isArray(scanned) && scanned.length) {
    // That file abbreviates a page to the token before its dash — "W2" for
    // "W2 - CRM & People (G5 wave)" — so match on that prefix rather than on equality.
    const walked = data._walked.pages.map((r) => r[0]);
    for (const page of scanned) {
      const hit = walked.some((w) => w === page || w.startsWith(`${page} -`) || w.startsWith(`${page} (`));
      if (!hit) {
        failures.push(`frame-contrast.json scanned page "${page}" but this walk never visited it`);
      }
    }
  }
} catch {
  failures.push('frame-contrast.json could not be read for the page cross-check');
}

// ── the baseline ────────────────────────────────────────────────────────────────
const baseline = new Map();
for (const bucket of BUCKETS) {
  for (const id of data.baseline[bucket] || []) {
    if (baseline.has(id)) {
      failures.push(`baseline lists ${id} twice (${baseline.get(id)} and ${bucket})`);
    }
    baseline.set(id, bucket);
  }
}

// ── the comparison ──────────────────────────────────────────────────────────────
const seen = new Set();
const counts = { severe: 0, moderate: 0, hairline: 0 };
let hitCount = 0;
let worstOverall = 0;
let worstFrame = null;

for (const frame of data.frames) {
  if (!frame || typeof frame.id !== 'string' || !Array.isArray(frame.hits) || !frame.hits.length) {
    failures.push(`malformed frame entry: ${JSON.stringify(frame).slice(0, 120)}`);
    continue;
  }
  if (seen.has(frame.id)) failures.push(`frame ${frame.id} appears twice`);
  seen.add(frame.id);

  let worst = 0;
  const hitIds = new Set();
  for (const hit of frame.hits) {
    if (typeof hit.w !== 'number' || typeof hit.inner !== 'number') {
      failures.push(`${frame.id}: hit ${hit && hit.id} carries no measurement`);
      continue;
    }
    // Recompute, never read. A hit edited to make the frame look fine fails here.
    if (hit.w <= hit.inner + 0.5) {
      failures.push(
        `${frame.id}: hit ${hit.id} does not actually overflow (${hit.w} <= ${hit.inner}) — ` +
          're-export the snapshot rather than editing it'
      );
      continue;
    }
    if (hitIds.has(hit.id)) failures.push(`${frame.id}: hit ${hit.id} appears twice`);
    hitIds.add(hit.id);
    hitCount++;
    worst = Math.max(worst, hit.w - hit.inner);
  }
  if (!worst) continue;

  if (worst > worstOverall) {
    worstOverall = worst;
    worstFrame = frame;
  }

  const bucket = classify(worst);
  counts[bucket]++;
  const listed = baseline.get(frame.id);
  if (!listed) {
    failures.push(
      `NEW overflow ${frame.id} "${frame.name}" (${frame.width}px wide): ${bucket}, ` +
        `worst ${Math.round(worst)}px — "${frame.hits[0].text}" is ${frame.hits[0].w} in a ` +
        `${frame.hits[0].inner} slot`
    );
  } else if (listed !== bucket) {
    failures.push(
      `${frame.id} "${frame.name}" now overflows by ${Math.round(worst)}px (${bucket}) but the ` +
        `baseline files it under ${listed} — the frame changed; re-measure and move it`
    );
  }
}

// A baselined frame that no longer appears at all has been fixed — say so, and make the fixer
// remove it, so the list cannot rot into a permanent excuse.
for (const [id, bucket] of baseline) {
  if (!seen.has(id)) {
    failures.push(
      `baseline lists ${id} (${bucket}) but the snapshot records no overflow for it — ` +
        'remove it from the list (the baseline can only shrink)'
    );
  }
}

// ── report ──────────────────────────────────────────────────────────────────────
if (failures.length) {
  console.error('[check-frame-overflow] FAIL');
  for (const f of failures) console.error(`  - ${f}`);
  console.error(`${failures.length} problem(s).`);
  console.error(
    'Text that does not fit its box is a design question for the owner, not something to fix ' +
      'by editing an approved frame. Record it, then baseline it.'
  );
  process.exit(1);
}

const total = counts.severe + counts.moderate + counts.hairline;
console.log(
  `[check-frame-overflow] OK — ${data._walked.frames} frames and ${data._walked.textNodes} text ` +
    `nodes walked (snapshot ${data._measuredOn}); ${total} frames carry ${hitCount} text node(s) ` +
    `wider than the slot they sit in, all baselined ` +
    `(${counts.severe} severe, ${counts.moderate} moderate, ${counts.hairline} hairline). ` +
    `Worst: "${worstFrame.name}" at ${Math.round(worstOverall)}px over.`
);
