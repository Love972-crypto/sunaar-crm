'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { beforeRls } = require('../db/migrate-all');

const TABLES = [
  'asset_types', 'asset_schema_versions', 'asset_field_definitions',
  'asset_field_options', 'asset_records', 'asset_assignments', 'asset_requests',
  'asset_stock_movements', 'asset_recoveries', 'asset_recovery_applications',
  'asset_events', 'asset_field_values', 'asset_attachments',
];

describe('asset management migration registration and RLS fence', () => {
  const migration = fs.readFileSync(
    path.join(__dirname, '..', 'db', 'migrate-asset-management.sql'), 'utf8',
  );
  const rls = fs.readFileSync(path.join(__dirname, '..', 'db', 'rls.sql'), 'utf8');

  it('runs the owner-executed migration before the RLS pass', () => {
    assert.ok(beforeRls.includes('migrate-asset-management.sql'));
    assert.ok(beforeRls.indexOf('migrate-asset-management.sql')
      > beforeRls.indexOf('migrate-fnf-settlements.sql'));
  });

  for (const table of TABLES) {
    it(`creates and RLS-registers ${table}`, () => {
      assert.match(migration, new RegExp(`CREATE TABLE IF NOT EXISTS\\s+anvatrix\\.${table}\\b`, 'i'));
      assert.match(rls, new RegExp(`'${table}'`));
    });
  }

  it('does not lazily or globally seed starter type rows', () => {
    assert.doesNotMatch(migration, /INSERT\s+INTO\s+anvatrix\.asset_types/i);
  });
});
