#!/usr/bin/env node
// Design-system gate (programme gate G6, decision D-011).
//
// The chain is Figma -> tools/foundations.mjs -> docs/programme/design-tokens.json
// -> packages/anvatrix_ds/lib/src/generated/*.g.dart. Each hop is generated, so
// each hop can be verified by regenerating and comparing bytes. This gate does
// that, and then checks the properties that bytes cannot express: that the
// package still cannot see the legacy theme, and that no value was introduced
// by hand anywhere along the way.
//
// It is deliberately not a style linter. It enforces WHERE values come from.
//
// Usage:  node tools/check-design-system.mjs [--update-frozen]

import { execFileSync } from 'node:child_process';
import { readFileSync, writeFileSync, existsSync, readdirSync, statSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join, resolve, relative } from 'node:path';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const PKG = join(root, 'packages', 'anvatrix_ds');
const GENERATED = join(PKG, 'lib', 'src', 'generated');
const FROZEN = join(root, 'tools', 'design-package-pubspec.frozen.yaml');
const UPDATE = process.argv.includes('--update-frozen');

const failures = [];
const reports = [];
const notes = [];
const fail = (stage, msg) => failures.push(`[${stage}] ${msg}`);
const node = (args) => execFileSync(process.execPath, args, { cwd: root, encoding: 'utf8', stdio: 'pipe' });

/** Every file under `dir`, recursively, as repo-relative paths. */
const walk = (dir, out = []) => {
  if (!existsSync(dir)) return out;
  for (const name of readdirSync(dir)) {
    const p = join(dir, name);
    if (statSync(p).isDirectory()) {
      if (name === '.dart_tool' || name === 'build') continue;
      walk(p, out);
    } else out.push(p);
  }
  return out;
};

/* ---- S0. The package manifest is frozen ---------------------------------
 * The package's isolation rests on it depending only on flutter. Adding
 * `dev_dependencies: anvatrix_crm: path: ../../app` would make the legacy
 * import resolve with zero diagnostics and silently delete the compile wall,
 * so the manifest is byte-frozen and a change must be a deliberate one. */
{
  const pubspec = join(PKG, 'pubspec.yaml');
  if (!existsSync(pubspec)) fail('S0', 'packages/anvatrix_ds/pubspec.yaml is missing');
  else if (UPDATE) {
    writeFileSync(FROZEN, readFileSync(pubspec, 'utf8'));
    console.log('[check-design-system] froze the current package pubspec.');
  } else if (!existsSync(FROZEN)) {
    fail('S0', 'tools/design-package-pubspec.frozen.yaml is missing. ' +
      'Create it with --update-frozen after reviewing the manifest.');
  } else if (readFileSync(pubspec, 'utf8') !== readFileSync(FROZEN, 'utf8')) {
    fail('S0', 'packages/anvatrix_ds/pubspec.yaml differs from the frozen copy. ' +
      'A dependency added here can undo the compile wall. Review the diff, then ' +
      're-freeze with: node tools/check-design-system.mjs --update-frozen');
  }
}

/* ---- S1. foundations.mjs -> design-tokens.json --------------------------- */
try {
  node(['tools/build-design-system-doc.mjs', '--check']);
} catch (e) {
  fail('S1', 'the token contract is out of date or hand-edited:\n' +
    String(e.stdout || '').trim() + String(e.stderr || '').trim());
}

/* ---- S2. design-tokens.json -> generated Dart ---------------------------- */
try {
  node(['tools/build-design-tokens-dart.mjs', '--check']);
} catch (e) {
  fail('S2', 'the generated Dart is out of date or hand-edited:\n' +
    String(e.stdout || '').trim() + String(e.stderr || '').trim());
}

/* ---- S3. Nothing in the package was authored by hand --------------------- */
{
  const pkgFiles = walk(PKG).filter((f) => /\.dart$/.test(f));
  const isGenerated = (f) => f.startsWith(GENERATED);
  const rel = (f) => relative(root, f).replace(/\\/g, '/');

  // Exactly the generated files carry the marker, and only they.
  const generatedOnDisk = pkgFiles.filter(isGenerated);
  for (const f of generatedOnDisk) {
    if (!readFileSync(f, 'utf8').startsWith('// GENERATED FILE - DO NOT EDIT.')) {
      fail('S3', `${rel(f)} sits in lib/src/generated/ but carries no @generated header`);
    }
  }
  for (const f of pkgFiles.filter((x) => !isGenerated(x))) {
    if (readFileSync(f, 'utf8').includes('@generated')) {
      fail('S3', `${rel(f)} claims to be @generated but is not produced by the generator`);
    }
  }

  /* Strip comments before scanning. These files EXPLAIN the prohibitions they
   * are subject to — radius.g.dart has to say why it is not named like
   * AppRadius, and the barrel has to say which theme it may not be seeded from.
   * A scanner that cannot tell code from prose flags its own documentation, and
   * a gate that cries wolf about its own comments gets switched off. */
  const stripComments = (src) => src
    .replace(/\/\*[\s\S]*?\*\//g, ' ')
    .split('\n')
    .map((line) => {
      // Drop // and /// comments, but not a // inside a string literal.
      let inS = null;
      for (let i = 0; i < line.length; i++) {
        const c = line[i];
        if (inS) { if (c === '\\') i++; else if (c === inS) inS = null; continue; }
        if (c === "'" || c === '"') { inS = c; continue; }
        if (c === '/' && line[i + 1] === '/') return line.slice(0, i);
      }
      return line;
    })
    .join('\n');

  const BANNED = [
    [/import\s+['"]package:anvatrix_crm/, 'imports the application'],
    [/import\s+[^;]*core\/theme\.dart/, 'imports the legacy theme'],
    [/\b(AppColors|AppRadius|AppSpacing|AppTheme)\s*\./, 'uses a legacy theme symbol'],
    [/\/\/\s*ignore(_for_file)?:/, 'suppresses a diagnostic — the package must not need one'],
    [/import\s+['"]\.\.\/\.\.\/\.\.\//, 'escapes the package with a relative import'],
  ];
  // Colour construction is allowed in generated files (that is their job) and
  // in tests (a fixture colour is not a design decision).
  const BANNED_IN_LIB = [
    [/\bColors\.[a-z]/, "uses Flutter's Colors palette instead of a token"],
    [/Color\.fromARGB|Color\.fromRGBO|\bColor\(0x/, 'constructs a colour literal'],
    [/\.withOpacity\(|\.withAlpha\(|\.withValues\(/, 'derives a colour at a call site'],
    [/#[0-9a-fA-F]{6}\b/, 'contains a raw hex value'],
  ];
  const isTest = (f) => f.startsWith(join(PKG, 'test'));
  for (const f of pkgFiles) {
    // The ignore-comment ban is the one rule that must see comments.
    const raw = readFileSync(f, 'utf8');
    if (/\/\/\s*ignore(_for_file)?:/.test(raw)) {
      fail('S3', `${rel(f)} suppresses a diagnostic — the package must not need one`);
    }
    const code = stripComments(raw);
    for (const [re, why] of BANNED) {
      if (why.startsWith('suppresses')) continue;
      if (re.test(code)) fail('S3', `${rel(f)} ${why}`);
    }
    if (isGenerated(f) || isTest(f)) continue;
    for (const [re, why] of BANNED_IN_LIB) if (re.test(code)) fail('S3', `${rel(f)} ${why}`);
  }

  const typeFile = join(GENERATED, 'type.g.dart');
  if (existsSync(typeFile) && /inherit:\s*true/.test(readFileSync(typeFile, 'utf8'))) {
    fail('S3', 'type.g.dart emits an inheriting TextStyle, which would merge the legacy DefaultTextStyle');
  }
}

/* ---- S4. Every family the contract names is actually bundled -------------
 * A family the app does not bundle falls back to a platform face at a different
 * metric, silently. That is a real defect, so it fails — unless it is recorded
 * in tools/design-deviations.json with a reason, a consequence and an owner, in
 * which case it is REPORTED on every run instead. The distinction matters: a
 * suppression list makes a gate weaker over time, a deviation list makes the
 * cost of each exception visible every time anyone runs it. */
{
  const contract = JSON.parse(readFileSync(join(root, 'docs/programme/design-tokens.json'), 'utf8'));
  const appPubspec = readFileSync(join(root, 'app', 'pubspec.yaml'), 'utf8');
  const devPath = join(root, 'tools', 'design-deviations.json');
  const deviations = existsSync(devPath) ? JSON.parse(readFileSync(devPath, 'utf8')) : {};
  const waived = new Map((deviations.fontsNotBundled || []).map((d) => [d.family, d]));
  for (const [role, def] of Object.entries(contract.font || {})) {
    const family = def.$value;
    if (new RegExp(`family:\\s*${family}\\b`).test(appPubspec)) continue;
    const w = waived.get(family);
    if (!w) {
      fail('S4', `contract font.${role} is "${family}", which app/pubspec.yaml does not declare. ` +
        'A missing family falls back to a platform face silently. Bundle it, or record ' +
        'the deviation in tools/design-deviations.json with a reason and an owner.');
      continue;
    }
    reports.push(`font.${role} = "${family}" is NOT bundled — recorded deviation (${w.tracked}, ` +
      `owner ${w.owner}). ${w.consequence}`);
  }
}

let adoptedCount = 0;

/* ---- S5. The adoption ratchet -------------------------------------------
 * Nothing in app/lib may import the package until it is listed. G6 ships with
 * an empty list on purpose: the package exists, no screen consumes it, so no
 * pixel can move. Adding an entry is the deliberate act of adopting a file. */
{
  const adoptionPath = join(root, 'tools', 'design-adoption.json');
  const adoption = existsSync(adoptionPath)
    ? JSON.parse(readFileSync(adoptionPath, 'utf8'))
    : { entries: [], seam: [] };
  const allowed = new Set([...(adoption.entries || []), ...(adoption.seam || [])]);
  adoptedCount = (adoption.entries || []).length;
  const appLib = walk(join(root, 'app', 'lib')).filter((f) => /\.dart$/.test(f));
  for (const f of appLib) {
    const r = relative(root, f).replace(/\\/g, '/');
    const src = readFileSync(f, 'utf8');
    if (/package:anvatrix_ds\b/.test(src) && !allowed.has(r)) {
      fail('S5', `${r} imports the design system but is not listed in tools/design-adoption.json`);
    }
    // Naming a mode, or a primitive, at a call site defeats the whole point.
    if (/AnvColors\.(light|dark)\b/.test(src)) {
      fail('S5', `${r} names a colour mode directly; use context.anv.colors`);
    }
    if (/\bAnvPrimitives\b/.test(src)) {
      fail('S5', `${r} uses a primitive, which has no mode; use a semantic token`);
    }
  }
}

/* ---- S6. The two edits that would silently delete the wall --------------- */
{
  const appAnalysis = join(root, 'app', 'analysis_options.yaml');
  if (existsSync(appAnalysis)) {
    const src = readFileSync(appAnalysis, 'utf8');
    if (/^\s*-\s*packages\/?\*{0,2}\s*$/m.test(src)) {
      fail('S6', 'app/analysis_options.yaml excludes packages/, which removes the design system from lint coverage');
    }
  }
  for (const p of ['app/pubspec.yaml', 'packages/anvatrix_ds/pubspec.yaml']) {
    const abs = join(root, p);
    if (existsSync(abs) && /^\s*resolution:\s*workspace\s*$/m.test(readFileSync(abs, 'utf8'))) {
      fail('S6', `${p} joins a pub workspace, which would put the app on the package's resolution path`);
    }
  }
}

/* ---- S7. Every state the ledger declares has a component that expresses it
 * The ledger says a route is not designed until every listed state has a named
 * Figma variant. That was checked by reading, against an 8-state set covering
 * 8 of the 30 states the ledger actually declares. tools/state-homes.json makes
 * the claim explicit and this stage fails when a state has no entry — so a
 * state added to the ledger cannot quietly go homeless. */
{
  const ledgerPath = join(root, 'docs', 'programme', 'route-ledger.json');
  const homesPath = join(root, 'tools', 'state-homes.json');
  if (!existsSync(ledgerPath)) fail('S7', 'docs/programme/route-ledger.json is missing');
  else if (!existsSync(homesPath)) fail('S7', 'tools/state-homes.json is missing');
  else {
    const ledger = JSON.parse(readFileSync(ledgerPath, 'utf8'));
    const homes = JSON.parse(readFileSync(homesPath, 'utf8')).states || {};
    const declared = new Map();
    for (const r of ledger.rows || []) {
      for (const st of r.states || []) declared.set(st, (declared.get(st) || 0) + 1);
    }
    const homeless = [];
    for (const [state, routes] of [...declared].sort((a, b) => b[1] - a[1])) {
      if (!(state in homes)) { fail('S7', `state \`${state}\` is declared on ${routes} route(s) and has no entry in tools/state-homes.json`); continue; }
      if (homes[state].home === null) homeless.push(`${state} (${routes} route${routes > 1 ? 's' : ''}) — ${homes[state].why || 'no reason recorded'}`);
    }
    for (const state of Object.keys(homes)) {
      if (!declared.has(state)) fail('S7', `tools/state-homes.json maps \`${state}\`, which the ledger no longer declares`);
    }
    for (const h of homeless) reports.push(`state without a component home: ${h}`);
    if (declared.size) notes.push(`${declared.size} declared states, ${declared.size - homeless.length} with a home`);
  }
}

/* ------------------------------------------------------------------ report */
if (failures.length) {
  console.error('[check-design-system] FAIL\n');
  for (const f of failures) console.error('  - ' + f + '\n');
  console.error(`${failures.length} problem(s).`);
  process.exit(1);
}
for (const r of reports) console.log('[check-design-system] DEVIATION — ' + r);
console.log('[check-design-system] OK — ' + (notes.length ? notes.join('; ') + '; ' : '') + 'contract regenerates identically, generated Dart matches it, ' +
  'the package names no legacy symbol, and ' + (adoptedCount === 0
    ? 'no app/lib file has adopted it yet'
    : `${adoptedCount} app/lib file(s) have adopted it, each listed in tools/design-adoption.json`) +
  (reports.length ? `; ${reports.length} recorded deviation(s) above.` : '.'));
