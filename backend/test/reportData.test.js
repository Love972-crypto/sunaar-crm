'use strict';
// Day 177 — the scheduled-report data formatters + CSV (pure, DB-free; the SQL/shaper path is covered
// by the reports.test.js shapers + the owner's integration DB).
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { tableToCsv, grp, money, moneyIndian, pct, dur, dmy } = require('../src/services/reportData');

test('reportData formatters: grp / money / pct / dur match the Flutter pages', () => {
  assert.equal(grp(1234567), '1,234,567');
  assert.equal(grp(0), '0');
  assert.equal(money(0), '₹0');
  assert.equal(money(150000), '₹1.5L');
  assert.equal(money(32000000), '₹3.20Cr');
  assert.equal(pct(null), '—');
  assert.equal(pct(18), '18%');
  assert.equal(pct(33.33), '33.3%');
  assert.equal(dur(0), '<1m');
  assert.equal(dur(45), '45m');
  assert.equal(dur(90), '1h 30m');
  assert.equal(dur(1560), '1d 2h');
});

test('reportData moneyIndian (agent-productivity): matches formatCompactMoney where coarse money() drifts', () => {
  assert.equal(moneyIndian(0), '₹0');
  assert.equal(moneyIndian(4000), '₹4K'); // money() coarse = ₹4.0K
  assert.equal(moneyIndian(45500), '₹45.5K'); // money() = ₹46K
  assert.equal(moneyIndian(200000), '₹2L'); // money() = ₹2.0L
  assert.equal(moneyIndian(1250000), '₹12.5L'); // money() = ₹13L
  assert.equal(moneyIndian(9990000), '₹99.9L'); // money() = ₹100L
  assert.equal(moneyIndian(32000000), '₹3.20Cr');
  // The coarse money() (used by source-performance, matching its page's _money) is intentionally unchanged.
  assert.equal(money(4000), '₹4.0K');
  assert.equal(money(1250000), '₹13L');
});

test('reportData CSV: BOM + Excel injection guard + quote-doubling + CRLF + footer', () => {
  const csv = tableToCsv({
    title: 'Funnel report',
    subtitle: '01-Apr-2026 - 29-Jun-2026',
    headers: ['Stage', 'Reached'],
    rows: [
      ['Lead', '100'],
      ['=cmd', '5'],
      ['HQ "Main"', '3'],
    ],
    footer: ['Total', '108'],
  });
  assert.ok(csv.startsWith('﻿')); // UTF-8 BOM so Excel decodes ₹/Indic names
  assert.ok(csv.includes('"Funnel report"'));
  assert.ok(csv.includes('"01-Apr-2026 - 29-Jun-2026"'));
  assert.ok(csv.includes('"Stage","Reached"'));
  assert.ok(csv.includes("\"'=cmd\"")); // formula-injection neutered with a leading quote
  assert.ok(csv.includes('"HQ ""Main"""')); // embedded quote doubled
  assert.ok(csv.includes('"Total","108"'));
  assert.ok(csv.includes('\r\n')); // CRLF line endings
});

// CF-002. The public embed prints the report's date range, and the approved W8
// frames read "31-May-2026 - 28-Aug-2026  ·  1,248 leads · …" on all five bands
// — the product-wide dd-MMM-yyyy contract (app/lib/core/date_format.dart:67-71),
// joined with a hyphen. The backend used to emit raw ISO joined by the word "to",
// and embed_public_view.dart renders payload.subtitle verbatim, so whatever this
// produces is what a stranger sees on a shared link.
//
// This guard is the thing whose absence let the divergence ship: reportData.js
// says its formatters "mirror the Flutter report pages", and grp()/pct() did —
// the dates were the one thing that did not, and nothing checked them.
test('reportData dmy: dd-MMM-yyyy for display, and ISO left alone for filenames', () => {
  assert.equal(dmy('2026-05-31'), '31-May-2026');
  assert.equal(dmy('2026-08-28'), '28-Aug-2026');
  assert.equal(dmy('2026-01-05'), '05-Jan-2026'); // zero-padded, like formatDate
  assert.equal(dmy('2026-12-01'), '01-Dec-2026');
  // Degrades to the input rather than throwing or inventing a date.
  assert.equal(dmy(''), '');
  assert.equal(dmy(null), '');
  assert.equal(dmy('not-a-date'), 'not-a-date');
});
