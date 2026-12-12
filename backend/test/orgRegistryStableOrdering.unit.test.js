'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const contracts = [
  ['branches.js', 'ORDER BY b.is_active DESC, b.is_default DESC, b.name ASC, b.id ASC'],
  ['departments.js', 'ORDER BY d.is_active DESC, d.name ASC, d.id ASC'],
  [
    'designations.js',
    'ORDER BY g.is_active DESC, g.level ASC NULLS LAST, g.name ASC, g.id ASC',
  ],
  ['shifts.js', 'ORDER BY s.is_active DESC, s.start_time ASC, s.name ASC, s.id ASC'],
  ['users.js', 'ORDER BY u.is_active DESC, u.name ASC, u.id ASC'],
];

describe('Organisation registry paging order', () => {
  for (const [file, order] of contracts) {
    it(`${file} ends the paged order with its UUID`, () => {
      const source = fs.readFileSync(
        path.join(__dirname, '..', 'src', 'routes', file),
        'utf8',
      );
      assert.ok(source.includes(order), `${file} is missing: ${order}`);
    });
  }
});
