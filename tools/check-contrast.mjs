#!/usr/bin/env node
// G3 gate - WCAG 2.2 AA contrast check for the design-system foundations.
//
// Every pair in CONTRACT is checked in BOTH the light and dark mode. A palette that
// only passes in light is not a passing palette (approved-baseline S10: "Target WCAG
// 2.2 AA ... contrast, focus, keyboard, target size").
//
//   node tools/check-contrast.mjs           # fail on any violation
//   node tools/check-contrast.mjs --report  # print the full matrix

import { SEMANTIC, CONTRACT, THRESHOLD, resolve, contrast } from './foundations.mjs';

const MODES = ['light', 'dark'];
const rows = [];
let failures = 0;

for (const [fgTok, bgTok, size] of CONTRACT) {
  for (let m = 0; m < MODES.length; m++) {
    const fgRef = SEMANTIC[fgTok]?.[m];
    const bgRef = SEMANTIC[bgTok]?.[m];
    if (!fgRef || !bgRef) {
      console.error('unknown token in contract: ' + fgTok + ' / ' + bgTok);
      process.exit(2);
    }
    const fg = resolve(fgRef);
    const bg = resolve(bgRef);
    const ratio = contrast(fg, bg);
    const need = THRESHOLD[size];
    const pass = ratio >= need;
    if (!pass) failures++;
    rows.push({ mode: MODES[m], fgTok, bgTok, size, fg, bg, ratio, need, pass });
  }
}

const report = process.argv.includes('--report');
if (report) {
  console.log('| Mode | Foreground | Background | Target | Ratio | Result |');
  console.log('|---|---|---|---:|---:|---|');
  for (const r of rows) {
    console.log(
      '| ' + r.mode + ' | `' + r.fgTok + '` ' + r.fg + ' | `' + r.bgTok + '` ' + r.bg +
        ' | ' + r.need.toFixed(1) + ':1 | ' + r.ratio.toFixed(2) + ':1 | ' + (r.pass ? 'PASS' : '**FAIL**') + ' |',
    );
  }
} else {
  for (const r of rows.filter((x) => !x.pass)) {
    console.error(
      'FAIL ' + r.mode.padEnd(5) + ' ' + r.fgTok + ' on ' + r.bgTok + '  ' +
        r.fg + ' / ' + r.bg + '  ' + r.ratio.toFixed(2) + ':1 < ' + r.need + ':1 (' + r.size + ')',
    );
  }
}

const worst = rows.reduce((a, b) => (b.ratio / b.need < a.ratio / a.need ? b : a));
console.log(
  '\n' + rows.length + ' pairs checked across ' + MODES.length + ' modes; ' +
    (rows.length - failures) + ' pass, ' + failures + ' fail.',
);
console.log(
  'Tightest margin: ' + worst.fgTok + ' on ' + worst.bgTok + ' (' + worst.mode + ') = ' +
    worst.ratio.toFixed(2) + ':1 against a ' + worst.need + ':1 target.',
);

process.exit(failures ? 1 : 0);
