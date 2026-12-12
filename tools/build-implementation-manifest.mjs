// Phase 2 step 1 (RESUME-PROMPT §14.1) — build the implementation manifest by joining
// the live route ledger, the frame-coverage inventory, the measured band coverage and
// the design-system adoption registry.
//
// D-327 settled the binding: File 00 IS the approved source, so approvedFrameId is DERIVED
// here from preMoveFrameIds rather than left null. It used to be hardcoded null with a note
// saying it "stays null until the D-053 transfer" — which meant that re-running this file,
// exactly as the worklist's own B-1.afterThis instructed, silently reverted D-327 on all 115
// surfaces and deleted _binding. Measured before the fix: 115/115 wiped. The rule below
// reproduces every hand-written binding exactly, so a regen is now idempotent.
//
// Usage: node tools/build-implementation-manifest.mjs [--out <path>]
//   --out writes elsewhere, so the binding can be verified without touching the committed
//   record — the same filesystem-only habit as `npm run migrate:all -- --check-manifest`.
import { readFileSync, writeFileSync, readdirSync } from 'node:fs';
import { join } from 'node:path';

const OUT_DEFAULT = 'docs/programme/G5-IMPLEMENTATION-MANIFEST.json';
const outArg = process.argv.indexOf('--out');
const OUT = outArg !== -1 ? process.argv[outArg + 1] : OUT_DEFAULT;
if (outArg !== -1 && !OUT) {
  console.error('--out needs a path');
  process.exit(1);
}

// D-327's binding rule, verbatim: "taken from the primary band available
// (d1280 → x → t834 → m390 → dark twins)". Light bands outrank their dark twins because a
// twin is a restatement of the same screen, never the screen's only drawing.
const BAND_PRIORITY = ['d1280', 'x', 't834', 'm390', 'd1280D', 'xD', 't834D', 'm390D'];
const APPROVED_FILE_KEY = 'bIRI07j8SI8A8AOzCxHGfg';
const APPROVED_VERSION = 'File 00 as audited 5 Sep 2026 — 297 classes, 0 open (D-326)';

// Returns the band whose id this surface is bound to, or null when no band drew it.
// Pick the band a batch cites. `prefer`, when given, restricts the choice to
// bands drawn on the base family — so a role/state variant is never cited as THE
// approved frame while an unqualified frame exists for this surface.
function primaryBand(preIds, prefer) {
  if (prefer && prefer.size) {
    const only = Object.fromEntries(Object.entries(preIds).filter(([b]) => prefer.has(b)));
    if (Object.keys(only).length) return primaryBand(only);
  }
  return primaryBandRaw(preIds);
}
function primaryBandRaw(preIds) {
  const keys = Object.keys(preIds || {});
  if (!keys.length) return null;
  return BAND_PRIORITY.find(b => preIds[b]) || keys[0];
}

const ledger = JSON.parse(readFileSync('docs/programme/route-ledger.json', 'utf8'));
const coverage = JSON.parse(readFileSync('docs/programme/frame-coverage.json', 'utf8'));
const adoption = JSON.parse(readFileSync('tools/design-adoption.json', 'utf8'));

const BANDS = JSON.parse(readFileSync('docs/programme/frame-bands.json', 'utf8')).families;

// The coverage inventory is keyed BY PAGE, so it states the wave outright. Use it, rather
// than inferring a wave from a name match — an earlier attempt did that and put AI agents,
// the webhook screens and SSO config into W1.
const WAVE_OF_FAMILY = {};
for (const [page, fams] of Object.entries(coverage.inventory)) {
  const w = /^W(\d)/.test(page) ? 'W' + page[1] : (/Pilot/.test(page) ? 'G4' : page);
  for (const f of fams) WAVE_OF_FAMILY[normFam(f)] = w;
}
function normFam(s) {
  return String(s).replace(/[—–‒-]/g, '-').replace(/[’‘ʼ]/g, "'")
    .replace(/[›»]/g, '-').replace(/\s*-\s*/g, ' - ')
    .replace(/\s+/g, ' ').trim().toLowerCase();
}
// Two Figma families can normalise to the same key — "Insight › Funnel" and "Insight - Funnel"
// are the same surface drawn in different bands. UNION them; assigning would silently drop
// whichever came second, which is how the light mobile band went missing from six reports.
const BAND_BY_NORM = {};
for (const [k, v] of Object.entries(BANDS)) {
  const n = normFam(k);
  if (!BAND_BY_NORM[n]) BAND_BY_NORM[n] = { wave: v.wave, bands: [], preMoveIds: {} };
  for (const b of v.bands) if (!BAND_BY_NORM[n].bands.includes(b)) BAND_BY_NORM[n].bands.push(b);
  for (const [b, id] of Object.entries(v.preMoveIds || {})) BAND_BY_NORM[n].preMoveIds[b] = id;
}

// D-329's join: a surface names the frame-bands family it belongs to by FRAME ID, never by
// name — the two records spell the same family differently (an em dash against a chevron),
// which is what made 15 surfaces unjoinable as RF-006. An id belongs to more than one family
// only where the design deliberately draws several routes from one template (the five legal
// pages share 175:317), so the first match is the family and the rest are its re-uses.
// Routes that render as a segment of a parent screen at desktop, so their own
// drawn frame exists only at mobile. Keyed by widget.
const SEGMENTED_ON_DESKTOP = {
  // D-345 removed DesignationsPage from this map. It WAS true - on desktop the route was drawn as a
  // segment of a single "Org structure" screen. That screen no longer exists: the design now draws
  // /app/departments and /app/designations as the two separate routes the product actually ships,
  // and DesignationsPage has its own desktop frame (4034:148) and dark twin (4036:148).
};

const KEY_BY_ID = new Map();
for (const [k, v] of Object.entries(BANDS)) {
  for (const id of Object.values(v.preMoveIds || {})) {
    if (!KEY_BY_ID.has(id)) KEY_BY_ID.set(id, k);
  }
}

// widget -> defining file
const widgetFile = {};
(function walk(dir) {
  for (const e of readdirSync(dir, { withFileTypes: true })) {
    const p = join(dir, e.name);
    if (e.isDirectory()) { walk(p); continue; }
    if (!e.name.endsWith('.dart')) continue;
    const src = readFileSync(p, 'utf8');
    for (const m of src.matchAll(/^class\s+([A-Z]\w*)\s+extends\s+(StatelessWidget|StatefulWidget)/gm)) {
      const rel = p.replace(/\\/g, '/');
      if (!widgetFile[m[1]]) widgetFile[m[1]] = rel.slice(rel.indexOf('app/lib/'));
    }
  }
})('app/lib');

const adopted = new Set(adoption.entries);
const BAND_LABEL = { d1440: 'Desktop 1440', d1280: 'Desktop 1280', t834: 'Tablet 834', m390: 'Mobile 390', x: 'single-band' };
function bandLabels(bs) {
  return bs.map(b => {
    const dark = b.endsWith('D');
    const key = dark ? b.slice(0, -1) : b;
    return (BAND_LABEL[key] || key) + (dark ? ' · dark' : '');
  });
}

// route rows keyed by page widget
const rowsByWidget = {};
for (const r of ledger.rows) for (const w of (r.pages || [])) (rowsByWidget[w] = rowsByWidget[w] || []).push(r);

const PERSONAS = ledger.personas || [];
const surfaces = [];
for (const [widget, cov] of Object.entries(coverage.coverage)) {
  const rows = rowsByWidget[widget] || [];
  const personas = new Set();
  const states = new Set();
  const families = new Set();
  for (const r of rows) {
    for (const [p, v] of Object.entries(r.access || {})) if (v === 'YES' && p !== 'anon') personas.add(p);
    for (const s of (r.states || [])) states.add(s);
    if (r.family) families.add(r.family);
  }
  // Bands: a surface's family appears under several Figma names — the coverage inventory
  // drops the band, some Figma names carry it as a prefix or a bracketed suffix, and role
  // or state variants are separate families. Match ONLY those shapes; arbitrary containment
  // over-matches badly (a short family like "Settings" sits inside a dozen longer keys).
  const key = normFam(cov.frame);
  const isVariantOf = (k) =>
    k === key ||
    k.startsWith(key + ' ·') || k.startsWith(key + ' -') || k.startsWith(key + ' (') ||
    k.endsWith(' - ' + key) ||
    key.endsWith(' - ' + k) ||       // mobile frames drop the zone prefix: "Settings" for "Account - Settings"
    key.startsWith(k + ' (');        // and drop the coverage name's parenthetical: "Setup - Audit log"          // the mobile frames drop the zone prefix: "Settings" for "Account - Settings"
  const hits = Object.entries(BAND_BY_NORM).filter(([k]) => isVariantOf(k));
  // The EXACT family is the surface itself; the others are its state and role
  // variants. Take the exact family's ids first so a base frame is never masked
  // by a variant of it, then fill only the bands it does not cover.
  const bs = new Set(); const variants = []; const preIds = {};
  // Bands whose id comes from the EXACT family, not from one of its role/state
  // variants. approvedFrameId must prefer these: D-302 fixed exactly this bug
  // once already (LoginPage bound to `Sign in · INVALID CREDENTIALS` rather than
  // `Sign in`), and citing `Account › Settings · ADMIN` as THE frame for
  // /app/settings silently privileges one role over the other.
  const baseBands = new Set();
  const ordered = [...hits].sort(([a], [b]) => (a === key ? -1 : 0) - (b === key ? -1 : 0));
  for (const [k, v] of ordered) {
    v.bands.forEach(b => bs.add(b));
    variants.push(k);
    for (const [b, id] of Object.entries(v.preMoveIds || {})) {
      if (b in preIds) continue;
      preIds[b] = id;
      if (k === key) baseBands.add(b);
    }
  }
  const band = hits.length ? { bands: [...bs].sort(), variants: variants.length, preIds, baseBands } : null;
  const wave = WAVE_OF_FAMILY[key] || (hits.length ? BANDS[Object.keys(BANDS).find(f => normFam(f) === variants[0])]?.wave : null) || null;
  const file = widgetFile[widget] || null;
  surfaces.push({
    widget,
    file,
    routes: cov.routes,
    routeFamily: [...families],
    frameFamily: cov.frame,
    frameStatus: cov.status,
    wave,
    bandsDrawn: band ? bandLabels(band.bands) : [],
    frameFamilyVariants: band ? band.variants : 0,
    personas: [...personas].sort(),
    requiredStates: [...states].sort(),
    adopted: file ? adopted.has(file) : false,
    // What a code batch cites under §14.5. preMoveFrameIds are every band's id in File 00;
    // approvedFrameId is the one a batch names, picked by BAND_PRIORITY (D-327).
    preMoveFrameIds: band ? band.preIds : {},
    approvedFrameId: band ? band.preIds[primaryBand(band.preIds, band.baseBands)] ?? null : null,
    approvedVersion: band && primaryBand(band.preIds, band.baseBands) ? APPROVED_VERSION : null,
    approvedBand: band ? primaryBand(band.preIds, band.baseBands) : null,
    approvedFileKey: band && primaryBand(band.preIds, band.baseBands) ? APPROVED_FILE_KEY : null,
    frameIdNote: 'approvedFrameId is the File 00 id for approvedBand (D-327). If the D-053 transfer ever runs it replaces every id (§13.9) — preMoveFrameIds are retained so that remap stays mechanical.',
    bandsKey: band ? KEY_BY_ID.get(band.preIds[primaryBand(band.preIds, band.baseBands)]) ?? null : null,
    // A route whose desktop rendering is a SEGMENT of a parent screen has no
    // desktop frame of its own by design — the family name says so. Recorded so
    // the binding's band is not misread as a gap. (D-329)
    ...(SEGMENTED_ON_DESKTOP[widget] ? { desktopNote: SEGMENTED_ON_DESKTOP[widget] } : {}),
  });
}
surfaces.sort((a, b) => String(a.wave).localeCompare(String(b.wave)) || a.widget.localeCompare(b.widget));

const byWave = {};
for (const s of surfaces) { const w = s.wave || 'unmapped'; (byWave[w] = byWave[w] || []).push(s.widget); }

// The ledger's own summary counts a pair as reachable when access is 'YES' OR contains
// 'only' — the platform-gated cells (Android only / web only). Both figures are recorded
// so neither is mistaken for the other: build-route-ledger.mjs:287-289.
const authRows = (pred) => ledger.rows.reduce((n, r) =>
  n + Object.entries(r.access || {}).filter(([p, v]) => p !== 'anon' && pred(v)).length, 0);
const authPairsPlain = authRows(v => v === 'YES');
const authPairsPlatformGated = authRows(v => v !== 'YES' && String(v).includes('only'));
const authPairs = authPairsPlain + authPairsPlatformGated;

const manifest = {
  _note: 'Phase 2 implementation manifest (RESUME-PROMPT §14.1). Generated by joining the live route ledger, the frame-coverage inventory, measured Figma band coverage and the design-system adoption registry. Frame ids and the named version are DERIVED here, not hand-filled: File 00 is the approved source (D-327), so approvedFrameId is the preMoveFrameIds entry for approvedBand, and bandsKey joins frame-bands.json by id (D-329).',
  _generatedOn: '2026-09-05',
  _sources: ['docs/programme/route-ledger.json', 'docs/programme/frame-coverage.json', 'tools/design-adoption.json', 'docs/programme/frame-bands.json'],
  _gate: 'G5 owner sign-off recorded in D-294. The D-053 move stays open as owner work (library publish, File 03 page move, File 01 archive) — it is no longer a gate on the application (D-327).',
  totals: {
    declaredRoutes: ledger.routeCount,
    pageWidgets: surfaces.length,
    authenticatedPersonaRoutePairs: authPairs,
    authenticatedPersonaRoutePairsUnconditional: authPairsPlain,
    authenticatedPersonaRoutePairsPlatformGated: authPairsPlatformGated,
    personas: PERSONAS.length,
    adoptedFiles: adoption.entries.length,
    surfacesAdopted: surfaces.filter(s => s.adopted).length,
    surfacesWithNoFrameFamily: surfaces.filter(s => !s.frameFamily).length,
    surfacesWithNoBandData: surfaces.filter(s => s.bandsDrawn.length === 0).length,
  },
  waveOrder: ['W1', 'W2', 'W3', 'W4', 'W5', 'W6', 'W7', 'W8'],
  countsByWave: Object.fromEntries(Object.keys(byWave).sort().map(w => [w, byWave[w].length])),
  surfaces,
  _binding: {
    decidedOn: '2026-09-05',
    by: 'D-327',
    rule: 'File 00 (bIRI07j8SI8A8AOzCxHGfg) is the approved source, as every programme record already names it. approvedFrameId is the surface id in File 00, taken from the primary band available (d1280 > x > t834 > m390 > dark twins).',
    whyNotAfterTheTransfer: 'The Figma Plugin API cannot publish a library or move pages between files — figma.teamLibrary exposes no methods and there is no cross-file move. B-1 is therefore a Figma UI action only. It remains worth doing for component REUSE across files, but it was never what made a frame "approved", and holding the binding for it left 115 surfaces unbound against a file that had already been audited to zero open defects.',
    ifTheTransferHappensLater: 'Re-run this generator against the new file key and ids. preMoveFrameIds are retained on every surface precisely so that remap is mechanical.',
    joinRule: 'Every surface carries bandsKey — the frame-bands.json family it belongs to, resolved by FRAME ID, not by name. Neither record now depends on the other spelling a family the same way. Added by D-329 after RF-006 found 15 surfaces unjoinable because the manifest writes an em dash where frame-bands uses a chevron.',
    derivedNotHandFilled: 'D-327 and D-329 were applied to the JSON by hand while this generator still hardcoded approvedFrameId: null. Re-running it therefore reverted both — measured at 115/115 bindings wiped. The rule and the join are now derived here, so a regen reproduces them instead of erasing them.',
  },
};

writeFileSync(OUT, JSON.stringify(manifest, null, 1) + '\n');

// A binding taken from a ROLE/STATE VARIANT rather than from the surface's own family is
// legitimate — the base family often draws only one band — but it is a judgment the record
// should state rather than bury: where a screen is drawn once per role, "the" approved frame
// is one of several equally valid ones. Printed, never silently baked (AGENTS.md: no silent
// drift; the programme's own rule is that a screen may be undrawn but not SILENTLY undrawn).
const fromVariant = surfaces.filter(s =>
  s.approvedFrameId && s.bandsKey && normFam(s.bandsKey) !== normFam(s.frameFamily || ''));
if (fromVariant.length) {
  console.log(`\nbindings taken from a variant family: ${fromVariant.length}`);
  for (const s of fromVariant) {
    console.log(`  ${s.widget}: ${s.approvedFrameId} (${s.approvedBand}) from "${s.bandsKey}", not "${s.frameFamily}"`);
  }
}
const bandIdGap = surfaces.filter(s => s.bandsDrawn.length !== Object.keys(s.preMoveFrameIds || {}).length);
console.log(`band/id mismatches: ${bandIdGap.length}${bandIdGap.length ? ' — ' + bandIdGap.map(s => s.widget).join(', ') : ''}`);
console.log('routes', manifest.totals.declaredRoutes, '| widgets', manifest.totals.pageWidgets,
  '| persona-route pairs', manifest.totals.authenticatedPersonaRoutePairs,
  '| adopted', manifest.totals.surfacesAdopted);
console.log('by wave:', JSON.stringify(manifest.countsByWave));
console.log('no band data:', manifest.totals.surfacesWithNoBandData);
