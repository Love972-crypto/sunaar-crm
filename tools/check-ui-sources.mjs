#!/usr/bin/env node
// Prohibited UI design-source scanner (programme gate G0, decision D-004).
//
// Figma is the sole visual authority. This check fails the build when a NEW
// reference to a prohibited legacy UI design source appears outside the frozen
// legacy baseline. It is deliberately a reference scan, not a style linter:
// it enforces WHERE design decisions may come from, nothing about how code looks.
//
// Usage:  node tools/check-ui-sources.mjs [--update-baseline]
// Docs:   docs/programme/PROHIBITED-UI-SOURCES.md

import { execFileSync } from 'node:child_process';
import { readFileSync, writeFileSync, existsSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join, resolve } from 'node:path';

const repoRoot = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const baselinePath = join(repoRoot, 'tools', 'ui-sources-baseline.json');

/** Prohibited design sources. `id` is stable; `re` must be global. */
const PROHIBITED = [
  { id: 'UIUX.md', re: /\bUIUX\.md\b/g },
  { id: 'FinalUIrule', re: /\bFinalUIrule(\.md)?\b/gi },
  { id: 'UI Designe MD', re: /UI\s+Designe\s+MD\.md/gi },
  { id: 'UI Designe Code', re: /UI\s+Designe\s+Code\.MD/gi },
  { id: 'UI-UX-STANDARDS', re: /UI-UX-STANDARDS/g },
];

/**
 * Paths permitted to mention prohibited sources. Three kinds:
 *  - governance files that must NAME the ban to enforce it,
 *  - the historical record (archive, decisions, legacy planning docs),
 *  - this gate's own files.
 */
const ALLOW_PREFIXES = [
  // Governance — these state the prohibition.
  'AGENTS.md',
  'AGENT.md',
  'CLAUDE.md',
  '.windsurfrules',
  '.cursor/rules/agent.mdc',
  '.agents/rules/agent.md',
  '.github/copilot-instructions.md',
  '.claude/settings.json',
  '.claude/workflows/',
  'docs/programme/',
  // Historical record — never a design source (see PROHIBITED-UI-SOURCES.md §2).
  'docs/archive/',
  'backend/decisions/',
  'apptask.md',
  'application.md',
  'Finalblueprint.md',
  'docs/Anvatrix_AI_CRM_Figma_First_Full_UI_Rebuild_Plan.docx',
  '.claude/worktrees/',
  // This gate.
  'tools/check-ui-sources.mjs',
  'tools/ui-sources-baseline.json',
];

const TEXT_EXT = /\.(dart|js|mjs|cjs|ts|tsx|json|md|yaml|yml|sql|kts|gradle|html|sh|ps1)$/i;

function trackedFiles() {
  const out = execFileSync('git', ['ls-files', '-z'], { cwd: repoRoot, maxBuffer: 64 << 20 });
  return out.toString('utf8').split('\0').filter(Boolean);
}

function isAllowed(path) {
  return ALLOW_PREFIXES.some((p) => path === p || path.startsWith(p));
}

const findings = [];
for (const file of trackedFiles()) {
  if (isAllowed(file) || !TEXT_EXT.test(file)) continue;
  const abs = join(repoRoot, file);
  let text;
  try {
    text = readFileSync(abs, 'utf8');
  } catch {
    continue; // unreadable or binary-ish; nothing to enforce
  }
  const lines = text.split('\n');
  for (const { id, re } of PROHIBITED) {
    lines.forEach((line, i) => {
      re.lastIndex = 0;
      if (re.test(line)) {
        findings.push({ file, line: i + 1, source: id, text: line.trim().slice(0, 160) });
      }
    });
  }
}

const key = (f) => `${f.file}::${f.source}`;
const current = [...new Set(findings.map(key))].sort();

if (process.argv.includes('--update-baseline')) {
  writeFileSync(
    baselinePath,
    `${JSON.stringify(
      {
        note: 'Frozen legacy references at programme gate G0. Entries may only be REMOVED (as legacy code retires), never added. See docs/programme/PROHIBITED-UI-SOURCES.md.',
        frozenAt: '2026-08-28',
        entries: current,
      },
      null,
      2,
    )}\n`,
  );
  console.log(`[check-ui-sources] baseline written: ${current.length} frozen entries`);
  process.exit(0);
}

if (!existsSync(baselinePath)) {
  console.error('[check-ui-sources] missing tools/ui-sources-baseline.json — run with --update-baseline once at G0.');
  process.exit(2);
}

const baseline = new Set(JSON.parse(readFileSync(baselinePath, 'utf8')).entries);
const added = findings.filter((f) => !baseline.has(key(f)));
const removed = [...baseline].filter((k) => !current.includes(k));

for (const k of removed) console.log(`[check-ui-sources] cleared (baseline can shrink): ${k}`);

if (added.length === 0) {
  console.log(
    `[check-ui-sources] OK — no new prohibited design-source references (${baseline.size} frozen legacy entries remain).`,
  );
  process.exit(0);
}

console.error('\n[check-ui-sources] FAILED — new references to prohibited UI design sources:\n');
for (const f of added) {
  console.error(`  ${f.file}:${f.line}  [${f.source}]`);
  console.error(`    ${f.text}`);
}
console.error(
  '\nFigma is the sole visual authority. Use docs/programme/FIGMA-SOURCE-MANIFEST.md and name an\n' +
    'approved frame ID + version instead. See docs/programme/PROHIBITED-UI-SOURCES.md.\n',
);
process.exit(1);
