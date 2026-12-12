#!/usr/bin/env node
// Figma <-> foundations.mjs parity gate (programme gate G3/G6, risk G3-10).
//
// The chain is Figma -> foundations.mjs -> design-tokens.json -> Dart. Every hop
// after the first is generated and byte-verifiable. The FIRST hop was not: nobody
// could tell whether tools/foundations.mjs still matched the design file, because
// foundations.mjs is hand-authored and the file was only ever read by eye.
//
// docs/programme/figma-variables.json is a literal export of the design file's
// variables. This diffs the two, so a value edited in Figma and forgotten in code
// - or the reverse - fails a command instead of surviving a review.
//
// The first run of this check found `family/mono`: Figma said "Roboto Mono",
// foundations.mjs said "Inter".
//
// TO RE-EXPORT after the design file changes, run this through the Figma Plugin
// API and write the result to docs/programme/figma-variables.json:
//
//   const cols = await figma.variables.getLocalVariableCollectionsAsync();
//   const hex = (c) => '#' + [c.r, c.g, c.b].map((v) =>
//     Math.round(v * 255).toString(16).toUpperCase().padStart(2, '0')).join('');
//   // for each collection, for each variable, for each mode:
//   //   VARIABLE_ALIAS -> { alias: <target variable name> }
//   //   colour         -> hex(raw)
//   //   number         -> rounded to 3dp
//   // Sort collections and variable names so the file diffs cleanly.
//
// Usage:  node tools/check-figma-variables.mjs

import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join, resolve } from 'node:path';
import { PRIMITIVES, SEMANTIC, CHART, SPACE, RADIUS, TYPE, BREAKPOINTS, MOTION, FONT, OVERLAY,
  resolve as resolvePrimitive } from './foundations.mjs';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const exported = JSON.parse(readFileSync(join(root, 'docs/programme/figma-variables.json'), 'utf8'));
const C = exported.collections;

const failures = [];
const notes = [];
const fail = (m) => failures.push(m);
const near = (a, b) => Math.abs(a - b) < 0.0005;

/* Values that exist in foundations.mjs with NO Figma variable behind them. Each
 * needs a stated reason, because "the code has a number the design file does not"
 * is exactly the drift this gate exists to surface. */
const NO_FIGMA_SOURCE = {
  'breakpoint.*.design':
    'the reference width a band is drawn at (390/834/1280). Figma stores min-width, columns, ' +
    'gutter and margin but not the design width; it lives in the frame names.',
  'breakpoint.*.max':
    'derived: each band ends one pixel below the next band\'s min-width, and the widest has none.',
  'breakpoint.desktop.contentMax':
    'a layout rule INSIDE the desktop band, not a band of its own: above 1439 the content ' +
    'centres at 1440 rather than stretching. Added when `wide` was removed (Q-009, D-016). ' +
    'Figma has no variable for it because it is not a breakpoint.',
  'elevation.*':
    'no Figma variable COLLECTION - elevation is drawn as specimens on the Figma `Elevation` ' +
    'page instead, because a shadow is geometry plus ink and Figma has no variable type for ' +
    'the geometry. The ink IS decided there and mirrored in `ELEVATION_INK` (Q-012, D-021): ' +
    'neutral/1000 in light, and null in dark, where a shadow measures 1.047:1 and a surface ' +
    'step measures 1.299:1.',
  'component.*':
    'MEASURED off the component frames with the Plugin API rather than stored as variables. ' +
    'Figma has no variable type for a component\'s padding or height.',
};

/* ---- Primitives: name-for-name, value-for-value -------------------------- */
{
  const figma = C.Primitives.variables;
  const code = new Map();
  for (const [family, ramp] of Object.entries(PRIMITIVES)) {
    for (const [step, hex] of Object.entries(ramp)) code.set(`${family}/${step}`, hex.toUpperCase());
  }
  for (const [name, def] of Object.entries(figma)) {
    const want = def.values.Value.toUpperCase();
    if (!code.has(name)) { fail(`Primitives: Figma has \`${name}\` = ${want}; foundations.mjs has no such primitive`); continue; }
    if (code.get(name) !== want) fail(`Primitives \`${name}\`: Figma ${want}, foundations.mjs ${code.get(name)}`);
    code.delete(name);
  }
  for (const [name, hex] of code) fail(`Primitives: foundations.mjs has \`${name}\` = ${hex} with no Figma variable behind it`);
  notes.push(`${Object.keys(figma).length} primitives`);
}

/* ---- Semantic: compare the ALIAS, not the resolved hex -------------------
 * Comparing resolved colours would pass even if a token were re-pointed at a
 * different primitive that happened to hold the same value today. The alias is
 * the decision; the hex is its consequence. */
{
  const figma = C.Semantic.variables;
  const code = new Map(Object.entries(SEMANTIC).map(([k, v]) => [k, v]));
  const chartNames = new Set();
  for (const [group, entries] of Object.entries(CHART)) {
    if (group === 'rules') continue;
    for (const step of Object.keys(entries)) chartNames.add(`chart/${group}/${step}`);
  }

  for (const [name, def] of Object.entries(figma)) {
    if (chartNames.has(name)) {
      const [, group, step] = name.split('/');
      const pair = CHART[group][step];
      const light = String(def.values.Light).toUpperCase();
      const dark = String(def.values.Dark).toUpperCase();
      if (pair[0].toUpperCase() !== light || pair[1].toUpperCase() !== dark) {
        fail(`Chart \`${name}\`: Figma [${light}, ${dark}], foundations.mjs [${pair[0].toUpperCase()}, ${pair[1].toUpperCase()}]`);
      }
      chartNames.delete(name);
      continue;
    }
    if (!code.has(name)) { fail(`Semantic: Figma has \`${name}\`; foundations.mjs has no such token`); continue; }
    const [l, d] = code.get(name);
    const fl = def.values.Light, fd = def.values.Dark;
    const asRef = (v) => (v && typeof v === 'object' && v.alias) ? v.alias.replace('/', '.') : `RAW ${v}`;
    if (asRef(fl) !== l) fail(`Semantic \`${name}\` light: Figma -> \`${asRef(fl)}\`, foundations.mjs -> \`${l}\``);
    if (asRef(fd) !== d) fail(`Semantic \`${name}\` dark: Figma -> \`${asRef(fd)}\`, foundations.mjs -> \`${d}\``);
    code.delete(name);
  }
  for (const name of code.keys()) fail(`Semantic: foundations.mjs has \`${name}\` with no Figma variable behind it`);
  for (const name of chartNames) fail(`Chart: foundations.mjs has \`${name}\` with no Figma variable behind it`);
  notes.push(`${Object.keys(figma).length} semantic + chart`);
}

/* ---- Scale --------------------------------------------------------------- */
{
  const figma = C.Scale.variables;
  const code = new Map();
  for (const [k, v] of Object.entries(SPACE)) code.set(`space/${k}`, v);
  for (const [k, v] of Object.entries(RADIUS)) code.set(`radius/${k}`, v);
  for (const [name, def] of Object.entries(figma)) {
    const want = def.values.Value;
    if (!code.has(name)) { fail(`Scale: Figma has \`${name}\` = ${want}; foundations.mjs has no such step`); continue; }
    if (!near(code.get(name), want)) fail(`Scale \`${name}\`: Figma ${want}, foundations.mjs ${code.get(name)}`);
    code.delete(name);
  }
  for (const [name, v] of code) fail(`Scale: foundations.mjs has \`${name}\` = ${v} with no Figma variable behind it`);
  notes.push(`${Object.keys(figma).length} scale steps`);
}

/* ---- Type ---------------------------------------------------------------- */
{
  const figma = C.Type.variables;
  const code = new Map();
  for (const [name, t] of Object.entries(TYPE)) {
    code.set(`size/${name}`, t.size);
    code.set(`line/${name}`, t.line);
    code.set(`track/${name}`, t.track ?? 0);
  }
  code.set('family/ui', FONT.ui);
  code.set('family/ui-devanagari', FONT.uiDevanagari);
  code.set('family/mono', FONT.mono);
  for (const [name, def] of Object.entries(figma)) {
    const want = def.values.Value;
    if (!code.has(name)) { fail(`Type: Figma has \`${name}\` = ${JSON.stringify(want)}; foundations.mjs has no such value`); continue; }
    const got = code.get(name);
    const same = typeof want === 'number' ? near(got, want) : got === want;
    if (!same) fail(`Type \`${name}\`: Figma ${JSON.stringify(want)}, foundations.mjs ${JSON.stringify(got)}`);
    code.delete(name);
  }
  for (const [name, v] of code) fail(`Type: foundations.mjs has \`${name}\` = ${JSON.stringify(v)} with no Figma variable behind it`);
  notes.push(`${Object.keys(figma).length} type values`);
}

/* ---- Breakpoint ---------------------------------------------------------- */
{
  const figma = C.Breakpoint.variables;
  for (const [name, def] of Object.entries(figma)) {
    const [band, prop] = name.split('/');
    const b = BREAKPOINTS[band];
    if (!b) { fail(`Breakpoint: Figma has band \`${band}\`; foundations.mjs has no such band`); continue; }
    const key = prop === 'min-width' ? 'min' : prop;
    if (!(key in b)) { fail(`Breakpoint \`${name}\`: foundations.mjs band \`${band}\` has no \`${key}\``); continue; }
    if (!near(b[key], def.values.Value)) {
      fail(`Breakpoint \`${name}\`: Figma ${def.values.Value}, foundations.mjs ${b[key]}`);
    }
  }
  // `design` and `max` are code-only by design; the reasons are declared above.
  notes.push(`${Object.keys(figma).length} breakpoint values`);
}

/* ---- Motion -------------------------------------------------------------- */
{
  const figma = C.Motion.variables;
  for (const [name, def] of Object.entries(figma)) {
    const want = def.values.Value;
    let got;
    if (name.startsWith('easing/')) got = MOTION.easing[name.split('/')[1]];
    else if (name.startsWith('duration/')) got = MOTION[name];
    else if (name === 'reduced-motion/rule') got = MOTION.reducedMotion;
    if (got === undefined) { fail(`Motion: Figma has \`${name}\`; foundations.mjs has no such value`); continue; }
    const same = typeof want === 'number' ? near(got, want) : got === want;
    if (!same) fail(`Motion \`${name}\`: Figma ${JSON.stringify(want)}, foundations.mjs ${JSON.stringify(got)}`);
  }
  notes.push(`${Object.keys(figma).length} motion values`);
}

/* ---- Overlay ------------------------------------------------------------- */
// The scrim is the one colour whose ALPHA is part of the contract, so it is
// compared as 8-digit hex. It was added after a dark-mode drawer bound its scrim
// to `bg/inverse` and painted a near-white sheet over the page (D-042).
{
  const figma = C.Overlay?.variables;
  if (!figma) {
    fail('Overlay: the design file has no Overlay collection; foundations.mjs declares OVERLAY');
  } else {
    const ink = resolvePrimitive(OVERLAY.scrim);
    if (!ink) fail(`OVERLAY.scrim: unresolved primitive \`${OVERLAY.scrim}\``);
    const a2 = (a) => Math.round(a * 255).toString(16).toUpperCase().padStart(2, '0');
    for (const [name, def] of Object.entries(figma)) {
      if (name !== 'scrim') {
        fail(`Overlay: Figma has \`${name}\`; foundations.mjs declares only \`scrim\``);
        continue;
      }
      for (const mode of ['Light', 'Dark']) {
        const want = def.values[mode];
        const got = ink.toUpperCase() + a2(OVERLAY.scrimAlpha[mode.toLowerCase()]);
        if (String(want).toUpperCase() !== got) {
          fail(`Overlay \`scrim\` (${mode}): Figma ${want}, foundations.mjs ${got}`);
        }
      }
      // The whole point of the token: the ink must NOT flip with the mode.
      if (String(def.values.Light).slice(0, 7).toUpperCase() !==
          String(def.values.Dark).slice(0, 7).toUpperCase()) {
        fail('Overlay `scrim`: the ink differs between modes — a scrim is the same ink in both');
      }
    }
    notes.push(`${Object.keys(figma).length} overlay value`);
  }
}

/* ------------------------------------------------------------------ report */
if (failures.length) {
  console.error('[check-figma-variables] FAIL — the design file and tools/foundations.mjs disagree\n');
  for (const f of failures) console.error('  - ' + f);
  console.error('\nFigma is the visual authority (AGENTS.md, UI Source Rule): where they differ,');
  console.error('foundations.mjs is what changes, unless the design file is itself wrong — in');
  console.error('which case fix the frame and re-export. Do not "fix" this by editing the export.');
  process.exit(1);
}
console.log('[check-figma-variables] OK — ' + notes.join(', ') + ' all match the design file. ' +
  `${Object.keys(NO_FIGMA_SOURCE).length} code-only value groups, each with a stated reason.`);
