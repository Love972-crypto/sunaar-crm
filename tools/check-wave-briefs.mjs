#!/usr/bin/env node
// Wave-brief consistency gate (programme gate G5, decision D-010).
//
// G2 and the route ledger are generated, so nothing could contradict them
// silently. The six G5 wave briefs are hand-written, and a pre-sign-off audit
// found the class of defect that produces: band tables that did not sum to their
// own totals, a README quoting different numbers from the briefs it links to,
// broken cross-references, and risk ids cited but never defined.
//
// This check is deliberately narrow. It does not read prose or judge design; it
// asserts the things a reader would otherwise have to add up by hand.
//
// Usage:  node tools/check-wave-briefs.mjs
// Docs:   docs/programme/README.md

import { readFileSync, readdirSync, existsSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join, resolve } from 'node:path';

const repoRoot = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const dir = join(repoRoot, 'docs', 'programme');
const read = (f) => readFileSync(join(dir, f), 'utf8');

const failures = [];
const notes = [];
const fail = (m) => failures.push(m);

const WAVES = readdirSync(dir).filter((f) => /^G5-W\d/.test(f)).sort();
// Eight since 28-Aug-2026. W7 — Public & legal was added when `Q-002` was
// answered (`D-020`); W8 — Public embed when `Q-003` was (`D-025`). Both
// families were in the route ledger and in no wave.
const EXPECTED_WAVES = 8;
if (WAVES.length !== EXPECTED_WAVES) {
  fail(`expected ${EXPECTED_WAVES} wave briefs, found ${WAVES.length}: ${WAVES.join(', ')}`);
}

/** "**Status:** **complete — 58 screens** across five bands" → 58 */
const statedTotal = (src) => {
  const m = src.match(/\*\*Status:\*\*[^\n]*?(\d[\d,]*)\s+screens/);
  return m ? Number(m[1].replace(/,/g, '')) : null;
};

/** Sum the right-hand column of the first band table. W1 heads it "Screens",
 *  the rest "Count" - accept either rather than forcing a cosmetic rewrite. */
const BAND_HEADS = ['| Band | Count |', '| Band | Screens |'];
const bandSum = (src) => {
  const i = BAND_HEADS.map((h) => src.indexOf(h)).filter((x) => x >= 0).sort((a, b) => a - b)[0];
  if (i === undefined) return null;
  let total = 0, seen = 0;
  for (const line of src.slice(i).split('\n').slice(2)) {
    if (!line.startsWith('|')) break;
    const cells = line.split('|').map((c) => c.trim()).filter(Boolean);
    if (cells.length < 2) break;
    const n = Number(cells[cells.length - 1].replace(/[^\d]/g, ''));
    if (!Number.isFinite(n) || cells[cells.length - 1] === '') break;
    total += n; seen++;
  }
  return seen ? { total, bands: seen } : null;
};

const perWave = {};
for (const f of WAVES) {
  const src = read(f);
  const wave = f.match(/^G5-(W\d)/)[1];
  const stated = statedTotal(src);
  const band = bandSum(src);
  if (stated === null) { fail(`${f}: no "N screens" figure in the Status line`); continue; }
  if (!band) { fail(`${f}: no band table found (expected a "${BAND_HEADS.join('" or "')}" header)`); continue; }
  if (stated !== band.total) {
    fail(`${f}: Status says ${stated} screens but the band table sums to ${band.total} (${band.bands} bands)`);
  }
  perWave[wave] = stated;

  // A brief must name the Figma file it describes.
  if (!/bIRI07j8SI8A8AOzCxHGfg/.test(src)) fail(`${f}: does not name the Figma file key`);

}

/* ---- Every id cited ANYWHERE in the programme must be defined somewhere.
 * This originally scanned only the wave briefs, and `Q-010` slipped through:
 * it was cited by a decision and by the G6 brief, defined by neither, and the
 * check stayed green because no wave brief mentioned it. An id is a promise
 * that something is written down; the check has to cover every document that
 * can make the promise. */
{
  // Risks and open questions are table rows; decisions are "## D-00N" headings.
  const defines = (text, id) =>
    new RegExp(`\\|\\s*(~~)?\\**${id}`).test(text) ||
    new RegExp(`^#{2,3}\\s+${id}\\b`, 'm').test(text);
  const docs = readdirSync(dir).filter((x) => x.endsWith('.md'));
  const corpus = docs.map((x) => read(x));
  const seen = new Map();
  docs.forEach((f, i) => {
    for (const id of new Set(corpus[i].match(/\b[QD]-\d{3}\b|\bG[3-6]-\d+\b|\bW\d-\d\b/g) || [])) {
      if (!seen.has(id)) seen.set(id, []);
      seen.get(id).push(f);
    }
  });
  for (const [id, citedIn] of seen) {
    if (corpus.some((text) => defines(text, id))) continue;
    fail(`${id} is cited in ${citedIn.join(', ')} but defined in no programme document`);
  }
  notes.push(`${seen.size} ids all resolve`);
}

// ---- README must agree with every brief it links to, and with their sum.
const readme = read('README.md');
const g5Row = readme.split('\n').find((l) => l.startsWith('| **G5**')) || '';
for (const [wave, n] of Object.entries(perWave)) {
  const m = g5Row.match(new RegExp(`${wave}\\s*\\((\\d+)\\)`));
  if (!m) fail(`README G5 row does not quote a count for ${wave}`);
  else if (Number(m[1]) !== n) fail(`README says ${wave} (${m[1]}) but ${wave}'s own brief says ${n}`);
}
const sum = Object.values(perWave).reduce((a, b) => a + b, 0);
const totalM = g5Row.match(/(\d[\d,]*)\s+screens/);
if (!totalM) fail('README G5 row states no grand total');
else if (Number(totalM[1].replace(/,/g, '')) !== sum) {
  fail(`README grand total is ${totalM[1]} but the ${WAVES.length} briefs sum to ${sum}`);
}
notes.push(`waves sum to ${sum} screens`);

// ---- Every relative link inside docs/programme must resolve.
for (const f of readdirSync(dir).filter((x) => x.endsWith('.md'))) {
  const src = read(f);
  for (const [, target] of src.matchAll(/\]\(([^)#:]+\.(?:md|json))(?:#[^)]*)?\)/g)) {
    if (target.startsWith('http')) continue;
    const p = target.startsWith('../') ? join(dir, target) : join(dir, target);
    if (!existsSync(p)) fail(`${f}: link to ${target} does not resolve`);
  }
}

// ---- The decision log must not claim blanket capability coverage: D-010 found
//      that exact sentence to be false while /embed/:token had no frame.
const log = read('UI-REBUILD-DECISION-LOG.md');
if (/[Ee]very capability in the IA model has at least one designed screen/.test(log)) {
  fail('UI-REBUILD-DECISION-LOG.md still claims every capability has a designed screen — ' +
       '`shared-dashboard` (/embed/:token) has none (see D-010).');
}

if (failures.length) {
  console.error('[check-wave-briefs] FAIL\n');
  for (const f of failures) console.error('  - ' + f);
  console.error(`\n${failures.length} problem(s). These are the checks a reader would ` +
                'otherwise have to do by hand before signing a wave off.');
  process.exit(1);
}
console.log('[check-wave-briefs] OK — ' + notes.join('; ') +
            '; band tables, README totals, risk ids and cross-links all agree.');
