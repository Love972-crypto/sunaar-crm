'use strict';

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { adminPool } = require('../src/db');
const { publicRouter } = require('../src/routes/leadWebhooks');
const consentManager = require('../src/services/consentManager');
const leadRouter = require('../src/services/leadRouter');
const planCache = require('../src/services/planCache');
const realtime = require('../src/services/realtime');

test('configured webhook appends one note to an existing lead even after a failed delivery', async (t) => {
  const tenantId = 'tenant-1';
  const customerId = 'customer-1';
  const publicKey = 'wh_test_event_note';
  const eventId = 'sunaar-erp:floor-non-purchase:123';
  const eventNote = 'Showroom visit without a purchase';
  const manualNote = 'Existing manual note';
  const combinedNote = [manualNote, eventNote].join('\n\n');
  let notes = manualNote;
  let receipt = null;
  let failReceiptWrite = true;

  t.mock.method(consentManager, 'isPhoneSuppressed', async () => false);
  t.mock.method(leadRouter, 'assignLead', async () => ({ branchId: null, agentId: null }));
  t.mock.method(planCache, 'getPlan', async () => ({ limits: {} }));
  const emit = t.mock.method(realtime, 'emit', () => {});
  t.mock.method(adminPool, 'query', async (sql) => {
    if (sql.includes('to_regclass')) return { rows: [{ t: 'anvatrix.lead_webhooks' }] };
    if (sql.includes('FROM anvatrix.lead_webhooks')) {
      return {
        rows: [{
          id: 'webhook-1',
          tenant_id: tenantId,
          public_key: publicKey,
          is_active: true,
          field_map: { event_note: 'event_note' },
        }],
      };
    }
    assert.match(sql, /UPDATE anvatrix.lead_webhooks/);
    return { rows: [] };
  });
  const connect = t.mock.method(adminPool, 'connect', async () => {
    let pendingNote = notes;
    let pendingReceipt = null;
    return {
      async query(sql, values) {
        if (sql === 'BEGIN' || sql === 'ROLLBACK') return { rows: [] };
        if (sql === 'COMMIT') {
          notes = pendingNote;
          if (pendingReceipt) receipt = pendingReceipt;
        } else if (sql.includes('pg_advisory_xact_lock')) {
          assert.deepEqual(values, [[tenantId, 'webhook', eventId].join(':')]);
        } else if (sql.includes('SELECT customer_id FROM anvatrix.customer_sources')) {
          assert.deepEqual(values, [tenantId, 'webhook', eventId]);
          return { rows: receipt ? [{ customer_id: customerId }] : [] };
        } else if (sql.includes('INSERT INTO anvatrix.customers')) {
          assert.equal(values[2], '+919876543210');
          return { rows: [{ id: customerId, inserted: false }] };
        } else if (sql.includes('UPDATE anvatrix.customers')) {
          assert.match(sql, /notes = concat_ws/);
          assert.deepEqual(values, [tenantId, customerId, eventNote]);
          pendingNote = [pendingNote, eventNote].join('\n\n');
        } else if (sql.includes('INSERT INTO anvatrix.customer_sources')) {
          if (failReceiptWrite) {
            failReceiptWrite = false;
            throw new Error('simulated receipt write failure');
          }
          pendingReceipt = JSON.parse(values[10]);
        } else {
          assert.match(sql, /UPDATE anvatrix.customer_sources/);
        }
        return { rows: [] };
      },
      release() {},
    };
  });

  const submit = publicRouter.stack.find((layer) => layer.route?.path === '/:publicKey')
    .route.stack.at(-1).handle;
  const deliver = async (body) => {
    const response = {
      code: 200,
      status(code) { this.code = code; return this; },
      json(payload) { return { code: this.code, payload }; },
    };
    return submit({ params: { publicKey }, body }, response);
  };
  const body = { name: 'Test Lead', phone: '+919876543210', event_note: eventNote };

  assert.deepEqual(await deliver(body), { code: 400, payload: { error: 'event_id_required' } });
  assert.deepEqual(await deliver({ ...body, event_id: eventId, event_note: '' }), {
    code: 400, payload: { error: 'event_note_required' },
  });
  assert.equal(connect.mock.callCount(), 0);

  body.event_id = eventId;
  assert.deepEqual(await deliver(body), { code: 500, payload: { error: 'ingest_failed' } });
  assert.equal(notes, manualNote);
  assert.equal(receipt, null);

  assert.deepEqual(await deliver(body), { code: 200, payload: { ok: true, status: 'merged' } });
  assert.equal(notes, combinedNote);
  assert.equal(receipt.event_note, eventNote);

  assert.deepEqual(await deliver(body), { code: 200, payload: { ok: true, status: 'deduped' } });
  assert.equal(notes, combinedNote);
  assert.equal(emit.mock.callCount(), 1);
});
