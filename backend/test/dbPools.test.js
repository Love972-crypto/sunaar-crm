'use strict';

const { after, test } = require('node:test');
const assert = require('node:assert/strict');

const { config } = require('../src/config');
const { pool, adminPool, metaSessionPool } = require('../src/db');

after(async () => {
  await Promise.allSettled([pool.end(), adminPool.end(), metaSessionPool.end()]);
});

test('Meta session work has a distinct pool built from the direct runtime descriptor', () => {
  assert.notEqual(metaSessionPool, pool);
  assert.notEqual(metaSessionPool, adminPool);
  assert.equal(metaSessionPool.options.max, config.dbMetaSession.max);
  assert.equal(
    metaSessionPool.options.connectionTimeoutMillis,
    config.dbMetaSession.connTimeoutMs,
  );
  assert.equal(
    metaSessionPool.options.application_name,
    config.dbMetaSession.applicationName,
  );

  if (config.dbMetaSession.host) {
    assert.equal(metaSessionPool.options.host, config.dbMetaSession.host);
    assert.equal(metaSessionPool.options.user, config.dbMetaSession.user);
  } else {
    assert.equal(
      metaSessionPool.options.connectionString,
      config.dbMetaSession.connectionString,
    );
  }
});
