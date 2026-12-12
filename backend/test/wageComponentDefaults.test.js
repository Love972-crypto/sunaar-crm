'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const {
  DEFAULT_WAGE_COMPONENTS,
  seedWageComponents,
} = require('../src/services/wageComponentDefaults');

const TENANT_ID = '11111111-1111-4111-8111-111111111111';

function fakeClient({ tableExists = true, inserted = 7 } = {}) {
  const calls = [];
  return {
    calls,
    async query(sql, params) {
      calls.push({ sql, params });
      if (calls.length === 1) {
        return { rows: [{ t: tableExists ? 'anvatrix.wage_components' : null }] };
      }
      return { rowCount: inserted };
    },
  };
}

describe('seedWageComponents', () => {
  it('is a no-op before the wage component table exists', async () => {
    const client = fakeClient({ tableExists: false });

    assert.equal(await seedWageComponents(client, TENANT_ID), 0);
    assert.equal(client.calls.length, 1);
    assert.match(client.calls[0].sql, /to_regclass\('anvatrix\.wage_components'\)/);
  });

  it('seeds all defaults in one parent-locked, idempotent statement', async () => {
    const client = fakeClient();

    assert.equal(await seedWageComponents(client, TENANT_ID), 7);
    assert.equal(client.calls.length, 2, 'one table probe plus one atomic seed statement');

    const seed = client.calls[1];
    assert.match(seed.sql, /FROM anvatrix\.tenants/);
    assert.match(seed.sql, /FOR KEY SHARE/);
    assert.match(seed.sql, /jsonb_to_recordset/);
    assert.match(seed.sql, /INSERT INTO anvatrix\.wage_components/);
    assert.match(seed.sql, /CROSS JOIN preset_defaults/);
    assert.match(seed.sql, /ON CONFLICT \(tenant_id, key\) DO NOTHING/);
    assert.equal(seed.params[0], TENANT_ID);
    assert.deepEqual(JSON.parse(seed.params[1]), DEFAULT_WAGE_COMPONENTS);
    assert.equal(DEFAULT_WAGE_COMPONENTS.length, 7);
  });

  it('returns zero when a snapshotted tenant was deleted before seeding', async () => {
    const client = fakeClient({ inserted: 0 });

    assert.equal(await seedWageComponents(client, TENANT_ID), 0);
    assert.equal(client.calls.length, 2);
  });
});
