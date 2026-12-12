'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const { adminPool } = require('../src/db');
const socialEventSweeper = require('../src/jobs/socialEventSweeper');

describe('social message connection-generation deployment contract', { concurrency: false }, () => {
  it('keeps the additive migration and strict checker generation-aware', () => {
    const migration = fs.readFileSync(
      path.join(__dirname, '../db/migrate-social-inbox.sql'),
      'utf8',
    );
    assert.match(migration,
      /ALTER TABLE anvatrix\.social_messages\s+ADD COLUMN IF NOT EXISTS connection_id UUID/);
    assert.match(migration,
      /CONSTRAINT social_messages_connection_id_fkey[\s\S]*ON DELETE SET NULL/);
    assert.match(migration,
      /CREATE INDEX IF NOT EXISTS ix_social_messages_connection[\s\S]*WHERE connection_id IS NOT NULL/);

    const checker = fs.readFileSync(
      path.join(__dirname, '../db/check-migrations.js'),
      'utf8',
    );
    assert.match(checker, /social_messages: \['id', 'tenant_id', 'connection_id'/);
    assert.match(checker, /social_messages_connection_id_fkey/);
    assert.match(checker, /ix_social_messages_connection/);
  });

  it('fails closed unless runtime readiness sees the message column, FK, and index', async (t) => {
    let call = 0;
    t.mock.method(adminPool, 'query', async (sql, params = []) => {
      call += 1;
      const text = String(sql);
      if (call === 1) {
        assert.match(text, /to_regclass\('anvatrix\.social_messages'\)/);
        return { rows: [{
          inbound_events: 'anvatrix.social_inbound_events',
          identities: 'anvatrix.social_identities',
          threads: 'anvatrix.social_threads',
          messages: 'anvatrix.social_messages',
          outbound_operations: 'anvatrix.social_outbound_operations',
        }] };
      }
      if (call === 2) {
        assert.ok(params[0].includes('social_messages.connection_id'));
        return { rows: [{ matched: params[0].length }] };
      }
      assert.equal(call, 3);
      assert.match(text, /social_messages_connection_id_fkey/);
      assert.match(text, /ix_social_messages_connection/);
      return { rows: [{
        inbound_unique: true,
        identity_unique: true,
        thread_unique: true,
        message_unique: true,
        outbound_unique: true,
        inbound_preserved: true,
        thread_preserved: true,
        message_preserved: true,
        inbound_index: true,
        thread_index: true,
        message_index: true,
        message_connection_index: true,
        outbound_index: true,
      }] };
    });

    assert.equal(await socialEventSweeper.tableReady(), true);
    assert.equal(call, 3);
  });
});
