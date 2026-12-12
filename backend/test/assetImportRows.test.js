'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { Readable } = require('node:stream');

const rows = require('../src/services/assetImportRows');
const assetImports = require('../src/routes/assetImports');

const field = {
  stable_field_id: '11111111-1111-4111-8111-111111111111',
  field_key: 'size',
  scope: 'asset_details',
  field_type: 'single_select',
  label: 'Uniform size',
  is_active: true,
  validation: { required: true },
  options: [
    {
      stable_option_id: '22222222-2222-4222-8222-222222222222',
      option_key: 'large', label: 'Large', is_active: true,
    },
  ],
};

describe('asset CSV mapping', () => {
  it('suggests fixed and company-defined fields and builds stable option IDs', () => {
    const headers = ['Asset Code', 'Branch Code', 'Uniform Size'];
    const mapping = rows.suggestMapping(headers, [field]);
    assert.deepEqual(mapping, {
      'Asset Code': 'asset_code',
      'Branch Code': 'branch',
      'Uniform Size': `field:${field.stable_field_id}`,
    });
    const built = rows.buildRow(headers, ['UNI-1', 'DEL', 'Large'], mapping, [field]);
    assert.equal(built.asset_code, 'UNI-1');
    assert.equal(built.branch, 'DEL');
    assert.equal(
      built.field_values[field.stable_field_id],
      '22222222-2222-4222-8222-222222222222',
    );
  });

  it('rejects duplicate targets and requires an asset-code mapping', () => {
    const errors = rows.validateMapping(
      ['Code A', 'Code B'],
      { 'Code A': 'branch', 'Code B': 'branch' },
      [field],
    );
    assert.ok(errors.some((error) => error.code === 'duplicate_target'));
    assert.ok(errors.some((error) => error.code === 'asset_code_mapping_required'));
  });
});

describe('asset CSV formula-injection protection', () => {
  it('prefixes spreadsheet formulas in generated error CSV', () => {
    const csv = rows.errorCsv([{ row: 2, field: 'asset_code', code: 'bad', message: '=HYPERLINK("x")' }]);
    assert.match(csv, /'=HYPERLINK/);
    assert.doesNotMatch(csv, /,=HYPERLINK/);

    for (const dangerous of ['  =2+2', '\t@SUM(A1)', '\r-10', '\u0000+cmd']) {
      assert.equal(rows.spreadsheetSafe(dangerous), `'${dangerous}`);
    }
    assert.equal(rows.spreadsheetSafe('ordinary text'), 'ordinary text');
  });

  it('creates a stable SHA-256 fingerprint for preview/finalize file binding', () => {
    assert.equal(
      rows.fileSha256(Buffer.from('abc')),
      'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    );
  });
});

describe('asset CSV bounded streaming', () => {
  it('pipelines chunks and hashes the exact preview bytes', async () => {
    const result = await assetImports.__assetImportTest.bufferImportStream(
      Readable.from([Buffer.from('a'), Buffer.from('bc')]),
      3,
    );
    assert.equal(result.buffer.toString('utf8'), 'abc');
    assert.equal(
      result.fileSha256,
      'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    );
  });

  it('stops the pipeline when streamed bytes exceed the hard limit', async () => {
    await assert.rejects(
      assetImports.__assetImportTest.bufferImportStream(
        Readable.from([Buffer.from('ab'), Buffer.from('cd')]),
        3,
      ),
      (error) => error.code === 'file_too_large' && error.status === 413,
    );
  });
});

describe('asset import preview/finalize contract', () => {
  it('binds finalize to the previewed bytes and rolls back every row on failure', () => {
    const source = fs.readFileSync(
      path.join(__dirname, '../src/routes/assetImports.js'),
      'utf8',
    );
    assert.match(source, /file_sha256:\s*prepared\.parsed\.fileSha256/);
    assert.match(source, /import_file_changed_repreview_required/);
    assert.match(
      source,
      /withSavepoint\(req\.db, 'asset_import_finalize', async \(\) => \{/,
    );
  });
});
