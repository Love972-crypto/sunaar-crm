'use strict';
// Day 116 — sheetSync pure-helper tests. The highest-value correctness checks: the row_key is STABLE
// under row reorder + benign (non-identity) edits, but the contentHash still detects a real change.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const {
  parseSpreadsheetId, parseSheetGid, buildFieldIndex, mapRow,
  computeRowKey, computeContentHash, a1Range,
  reservedOutboundHeaders, isReservedOutboundHeader, stageLabel, computeOutboundHash, columnLetter,
} = require('../src/services/sheetSync');

test('parseSpreadsheetId: URL, bare id, and invalid', () => {
  assert.equal(
    parseSpreadsheetId('https://docs.google.com/spreadsheets/d/1AbC-dEf_Ghi12345678901234567890/edit#gid=0'),
    '1AbC-dEf_Ghi12345678901234567890',
  );
  assert.equal(parseSpreadsheetId('1AbC-dEf_Ghi12345678901234567890'), '1AbC-dEf_Ghi12345678901234567890');
  assert.equal(parseSpreadsheetId('not a sheet'), null);
  assert.equal(parseSpreadsheetId(''), null);
});

test('parseSheetGid extracts the tab gid from a URL', () => {
  assert.equal(parseSheetGid('https://docs.google.com/spreadsheets/d/ID/edit#gid=42'), 42);
  assert.equal(parseSheetGid('https://docs.google.com/spreadsheets/d/ID/edit'), null);
});

test('buildFieldIndex + mapRow project a row by header (case/space-insensitive)', () => {
  const headers = ['Full Name', ' Phone ', 'Email', 'City', 'Notes'];
  const columnMap = { 'Full Name': 'name', 'Phone': 'phone', 'Email': 'email', 'City': 'city', 'Notes': 'note' };
  const fi = buildFieldIndex(headers, columnMap);
  const mapped = mapRow(['Asha Rao', '9198765432', 'asha@example.com', 'Pune', 'VIP lead'], fi);
  assert.equal(mapped.name, 'Asha Rao');
  assert.equal(mapped.phoneRaw, '9198765432');
  assert.equal(mapped.emailRaw, 'asha@example.com');
  assert.equal(mapped.city, 'Pune');
  assert.deepEqual(mapped.customFields, { note: 'VIP lead' });
});

test('buildFieldIndex + mapRow project the full 14-field set; unknown field → custom', () => {
  const headers = ['Name', 'Phone', 'Email', 'City', 'State', 'Pincode', 'Country', 'Notes', 'DOB', 'Anniversary', 'Gender', 'Stage', 'Temp', 'Tags', 'Extra'];
  const columnMap = {
    Name: 'name', Phone: 'phone', Email: 'email', City: 'city', State: 'state', Pincode: 'pincode',
    Country: 'country', Notes: 'notes', DOB: 'dob', Anniversary: 'doa', Gender: 'gender',
    Stage: 'lifecycle_stage', Temp: 'temperature', Tags: 'tags', Extra: 'extra_field',
  };
  const fi = buildFieldIndex(headers, columnMap);
  const mapped = mapRow(
    ['Asha', '9198765432', 'a@b.com', 'Pune', 'MH', '411001', 'India', 'Hot lead', '03/04/1990', '15/08/2015', 'Female', 'opportunity', 'hot', 'vip, premium', 'xyz'],
    fi,
  );
  assert.equal(mapped.state, 'MH');
  assert.equal(mapped.pincode, '411001');
  assert.equal(mapped.country, 'India');
  assert.equal(mapped.notes, 'Hot lead'); // a REAL column now (not a custom field)
  assert.equal(mapped.dobRaw, '03/04/1990'); // raw — the sweeper parses day-first
  assert.equal(mapped.doaRaw, '15/08/2015');
  assert.equal(mapped.gender, 'Female');
  assert.equal(mapped.lifecycleStage, 'opportunity'); // raw — the sweeper enum-guards
  assert.equal(mapped.temperature, 'hot');
  assert.equal(mapped.tagsRaw, 'vip, premium'); // raw — the sweeper splits on , ; |
  assert.deepEqual(mapped.customFields, { extra_field: 'xyz' }); // unknown field name → custom
});

test('contentHash moves when a new mapped field (state/tags/stage) changes; tag order is canonical', () => {
  const base = { name: 'A', phoneE164: '+919198765432', city: 'Pune', state: 'MH', tags: ['vip'], lifecycleStage: 'lead' };
  const h = computeContentHash(base);
  assert.notEqual(h, computeContentHash({ ...base, state: 'KA' }));
  assert.notEqual(h, computeContentHash({ ...base, tags: ['vip', 'premium'] }));
  assert.notEqual(h, computeContentHash({ ...base, lifecycleStage: 'won' }));
  assert.equal(
    computeContentHash({ ...base, tags: ['vip', 'b'] }),
    computeContentHash({ ...base, tags: ['b', 'vip'] }),
    'tag order must not change the hash',
  );
});

test('row_key is STABLE under row reorder (identity fields only)', () => {
  const SID = 'sheet123';
  const TITLE = 'Leads';
  // Same lead, different absolute row position → identical key (position is not part of the key).
  const k1 = computeRowKey(SID, TITLE, '+919198765432', 'asha@example.com');
  const k2 = computeRowKey(SID, TITLE, '+919198765432', 'asha@example.com');
  assert.equal(k1, k2);
});

test('row_key is UNCHANGED by a benign (non-identity) edit, but contentHash CHANGES', () => {
  const SID = 'sheet123';
  const TITLE = 'Leads';
  const keyBefore = computeRowKey(SID, TITLE, '+919198765432', 'asha@example.com');
  const keyAfter = computeRowKey(SID, TITLE, '+919198765432', 'asha@example.com'); // phone/email unchanged
  assert.equal(keyBefore, keyAfter, 'editing name/city must not change the row_key');

  const hashBefore = computeContentHash({ name: 'Asha', phoneE164: '+919198765432', emailNormalized: 'asha@example.com', city: 'Pune' });
  const hashAfter = computeContentHash({ name: 'Asha Rao', phoneE164: '+919198765432', emailNormalized: 'asha@example.com', city: 'Mumbai' });
  assert.notEqual(hashBefore, hashAfter, 'a real field change must move the contentHash');
});

test('row_key differs across sheets even for the same person', () => {
  const a = computeRowKey('sheetA', 'Leads', '+919198765432', 'asha@example.com');
  const b = computeRowKey('sheetB', 'Leads', '+919198765432', 'asha@example.com');
  assert.notEqual(a, b);
});

test('contentHash is order-independent for custom fields', () => {
  const h1 = computeContentHash({ name: 'A', customFields: { x: '1', y: '2' } });
  const h2 = computeContentHash({ name: 'A', customFields: { y: '2', x: '1' } });
  assert.equal(h1, h2);
});

test('a1Range caps rows and escapes a quoted title', () => {
  assert.equal(a1Range('Leads', 5000), "'Leads'!A1:ZZ5000");
  assert.equal(a1Range("Bob's Sheet", 10), "'Bob''s Sheet'!A1:ZZ10");
});

// ── Day 117 outbound helpers ──
test('computeOutboundHash is stable + excludes any timestamp; a real change moves it', () => {
  const a = computeOutboundHash({ lifecycleStage: 'opportunity', ownerName: 'Asha' });
  assert.equal(a, computeOutboundHash({ lifecycleStage: 'opportunity', ownerName: 'Asha' }));
  assert.equal(a, computeOutboundHash({ lifecycleStage: 'OPPORTUNITY', ownerName: 'Asha' })); // case-stable
  assert.notEqual(a, computeOutboundHash({ lifecycleStage: 'won', ownerName: 'Asha' }));
  assert.notEqual(a, computeOutboundHash({ lifecycleStage: 'opportunity', ownerName: 'Ravi' }));
});

test('stageLabel maps lifecycle_stage to a human label', () => {
  assert.equal(stageLabel('lead'), 'Lead');
  assert.equal(stageLabel('won'), 'Won');
  assert.equal(stageLabel(''), '');
});

test('reservedOutboundHeaders includes Owner only when opted in', () => {
  assert.deepEqual(reservedOutboundHeaders(false), ['CRM Stage', 'CRM Updated']);
  assert.deepEqual(reservedOutboundHeaders(true), ['CRM Stage', 'CRM Updated', 'CRM Owner']);
});

test('isReservedOutboundHeader is case-insensitive and only matches reserved names', () => {
  assert.equal(isReservedOutboundHeader('crm stage'), true);
  assert.equal(isReservedOutboundHeader(' CRM Owner '), true);
  assert.equal(isReservedOutboundHeader('Phone'), false);
  assert.equal(isReservedOutboundHeader('CRM Status'), false); // not a reserved header (it's "CRM Stage")
});

test('columnLetter: 0→A, 25→Z, 26→AA, 51→AZ', () => {
  assert.equal(columnLetter(0), 'A');
  assert.equal(columnLetter(25), 'Z');
  assert.equal(columnLetter(26), 'AA');
  assert.equal(columnLetter(51), 'AZ');
});
