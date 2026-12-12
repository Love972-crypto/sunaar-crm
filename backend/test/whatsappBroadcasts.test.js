'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');

const {
  categoryMatchesMessageType,
  inferredMessageType,
  paramsForCustomer,
  renderTemplateBody,
  validateBulkTemplate,
  applyBroadcastDeliveryStatus,
  receiptTimestamp,
  receiptFailure,
} = require('../src/services/whatsappBroadcasts');
const broadcastRouter = require('../src/routes/whatsappBroadcasts');

test('WhatsApp broadcasts infer message type from Meta category', () => {
  assert.equal(inferredMessageType('MARKETING'), 'promo');
  assert.equal(inferredMessageType('UTILITY'), 'transactional');
  assert.equal(inferredMessageType('AUTHENTICATION'), 'transactional');
  assert.equal(categoryMatchesMessageType('MARKETING', 'promo'), true);
  assert.equal(categoryMatchesMessageType('MARKETING', 'transactional'), false);
  assert.equal(categoryMatchesMessageType('UTILITY', 'transactional'), true);
});

test('WhatsApp broadcasts require every body variable to be mapped', () => {
  const missing = validateBulkTemplate({
    body: 'Hi {{1}}, your plan is {{2}}.',
    variable_map: { 1: 'name', 2: '__manual__' },
  });
  assert.deepEqual(missing, ['{{2}}']);

  const ok = validateBulkTemplate({
    body: 'Hi {{1}}, your city is {{2}}.',
    variable_map: { 1: 'name', 2: 'city' },
  });
  assert.equal(ok, null);
});

test('WhatsApp broadcasts fill template params from customer fields and custom fields', () => {
  const template = {
    body: 'Hi {{1}}, budget {{2}}, city {{3}}.',
    variable_map: { 1: 'first_name', 2: 'cf:budget', 3: 'city' },
  };
  const customer = {
    name: 'Vipin Kumar',
    first_name: null,
    city: 'Jaipur',
    custom_fields: { budget: '50000' },
  };

  const params = paramsForCustomer(template, customer);
  assert.deepEqual(params, ['Vipin', '50000', 'Jaipur']);
  assert.equal(renderTemplateBody(template.body, params), 'Hi Vipin, budget 50000, city Jaipur.');
});

test('WhatsApp broadcasts render spaced template variables in the logged body', () => {
  assert.equal(
    renderTemplateBody('Hi {{ 1 }}, budget {{2}}.', ['Vipin', '50000']),
    'Hi Vipin, budget 50000.',
  );
});

test('WhatsApp broadcasts reject a recipient when a mapped value is empty', () => {
  assert.throws(
    () => paramsForCustomer({ body: 'Hi {{1}}', variable_map: { 1: 'city' } }, { name: 'A', custom_fields: {} }),
    /Missing template value/,
  );
});

test('WhatsApp broadcast receipt helpers preserve provider time and safe failure detail', () => {
  assert.equal(receiptTimestamp('1700000100').toISOString(), '2023-11-14T22:15:00.000Z');
  const failure = receiptFailure([{
    code: 131026,
    title: 'Message undeliverable',
    error_data: { details: 'Recipient cannot receive this message' },
  }]);
  assert.deepEqual(failure, {
    code: '131026',
    detail: 'Message undeliverable · Recipient cannot receive this message',
  });
  assert.equal(
    receiptFailure([{ message: 'Could not deliver to +91 98765 43210' }]).detail,
    'Could not deliver to [redacted number]',
  );
  // Meta answers 131049 with the SAME sentence as title, message and details — the report must
  // carry it once, not three times.
  const echoed = receiptFailure([{
    code: 131049,
    title: 'This message was not delivered to maintain healthy ecosystem engagement.',
    message: 'This message was not delivered to maintain healthy ecosystem engagement.',
    error_data: { details: 'In order to maintain a healthy ecosystem engagement, the message failed to be delivered.' },
  }]);
  assert.equal(echoed.code, '131049');
  assert.equal(
    echoed.detail,
    'This message was not delivered to maintain healthy ecosystem engagement. · In order to maintain a healthy ecosystem engagement, the message failed to be delivered.',
  );
});

test('WhatsApp broadcast delivery persistence is a no-op on the legacy schema', async () => {
  const db = { query: async () => { throw new Error('legacy path must not query outcome columns'); } };
  const updated = await applyBroadcastDeliveryStatus(db, 'tenant', {
    messageId: 'wamid.legacy',
    status: 'delivered',
    timestamp: '1700000100',
  }, { ready: false });
  assert.equal(updated, false);
});

test('WhatsApp broadcast delivery persistence updates the recipient and job rollup', async () => {
  const calls = [];
  const db = {
    async query(sql, params) {
      calls.push({ sql, params });
      if (sql.includes('UPDATE anvatrix.wa_broadcast_recipients')) {
        return { rows: [{ job_id: 'job-1' }] };
      }
      if (sql.includes('FROM anvatrix.wa_broadcast_recipients')) {
        return { rows: [{ delivered: 0, read: 0, unknown: 0, delivery_failed: 1 }] };
      }
      return { rows: [] };
    },
  };
  const updated = await applyBroadcastDeliveryStatus(db, 'tenant-1', {
    messageId: 'wamid.failed',
    status: 'failed',
    timestamp: '1700000100',
    errors: [{ code: 131026, title: 'Undeliverable' }],
  }, { ready: true });

  assert.equal(updated, true);
  assert.equal(calls.length, 3);
  assert.match(calls[0].sql, /delivery_status = \$3/);
  assert.deepEqual(calls[0].params.slice(0, 3), ['tenant-1', 'wamid.failed', 'failed']);
  assert.equal(calls[0].params[3].toISOString(), '2023-11-14T22:15:00.000Z');
  assert.equal(calls[0].params[4], '131026');
  assert.equal(calls[2].params[5], 1);
});

test('WhatsApp broadcast reporting queries keep stored-counter fallback and tenant paging', () => {
  const history = broadcastRouter._test.jobsQuery({
    tenantId: 'tenant-1',
    limit: 25,
    range: { from: '2026-07-01', to: '2026-07-31' },
    page: 2,
  });
  assert.match(history.sql, /GREATEST\(j\.total_count/);
  assert.match(history.sql, /to_jsonb\(j\)->>'delivered_count'/);
  assert.match(history.sql, /ORDER BY j\.created_at DESC, j\.id DESC/);
  assert.match(history.sql, /LIMIT \$4 OFFSET \$5/);
  assert.deepEqual(history.params, ['tenant-1', '2026-07-01', '2026-07-31', 25, 25]);

  const historyCount = broadcastRouter._test.historyCountQuery({
    tenantId: 'tenant-1',
    range: { from: '2026-07-01', to: '2026-07-31' },
  });
  assert.match(historyCount.sql, /COUNT\(\*\)::int AS total/);
  assert.match(historyCount.sql, /tenant_id = \$1/);
  assert.deepEqual(historyCount.params, ['tenant-1', '2026-07-01', '2026-07-31']);

  const recipients = broadcastRouter._test.recipientQuery({
    tenantId: 'tenant-1',
    jobId: 'job-1',
    status: 'read',
    search: 'Ravi',
    page: 2,
    limit: 50,
  });
  assert.match(recipients.sql, /r\.tenant_id = \$1/);
  assert.match(recipients.sql, /r\.job_id = \$2/);
  assert.match(recipients.sql, /LEFT JOIN anvatrix\.customers/);
  assert.match(recipients.sql, /LIMIT \$5 OFFSET \$6/);
  assert.deepEqual(recipients.filterParams, ['tenant-1', 'job-1', 'read', '%Ravi%']);
  assert.deepEqual(recipients.params, ['tenant-1', 'job-1', 'read', '%Ravi%', 50, 50]);
});

test('WhatsApp campaign history applies one scoped filter set to rows, count, and export', () => {
  const scope = {
    tenantId: 'tenant-1',
    search: 'July update',
    template: 'july_offer',
    status: 'completed',
    range: { from: '2026-07-01', to: '2026-07-13' },
  };
  const history = broadcastRouter._test.jobsQuery({
    ...scope,
    page: 2,
    limit: 50,
  });
  const count = broadcastRouter._test.historyCountQuery(scope);
  const exported = broadcastRouter._test.jobsQuery({ ...scope, limit: null });

  for (const query of [history, count, exported]) {
    assert.match(query.sql, /j\.tenant_id = \$1/);
    assert.match(query.sql, /COALESCE\(NULLIF\(j\.name, ''\), j\.template_name\) ILIKE \$2/);
    assert.match(query.sql, /j\.template_name = \$3/);
    assert.match(query.sql, /j\.status = \$4/);
    assert.match(query.sql, /j\.created_at >= \$5::date/);
    assert.match(query.sql, /j\.created_at < \(\$6::date \+ INTERVAL '1 day'\)/);
  }
  assert.match(history.sql, /ORDER BY j\.created_at DESC, j\.id DESC/);
  assert.match(history.sql, /LIMIT \$7 OFFSET \$8/);
  assert.deepEqual(history.params, [
    'tenant-1', '%July update%', 'july_offer', 'completed',
    '2026-07-01', '2026-07-13', 50, 50,
  ]);
  assert.deepEqual(count.params, history.params.slice(0, 6));
  assert.deepEqual(exported.params, history.params.slice(0, 6));
  assert.doesNotMatch(exported.sql, /\n\s+LIMIT \$\d+ OFFSET \$\d+/);
});

test('WhatsApp campaign history validates filter and paging query parameters', () => {
  const valid = broadcastRouter._test.historyListQuerySchema.safeParse({
    q: ' July update ',
    template: 'july_offer',
    status: 'completed',
    from: '2026-07-01',
    to: '2026-07-13',
    page: '2',
    limit: '50',
  });
  assert.equal(valid.success, true);
  assert.equal(valid.data.q, 'July update');
  assert.deepEqual(broadcastRouter._test.historyFilters(valid.data), {
    search: 'July update',
    template: 'july_offer',
    status: 'completed',
    range: { from: '2026-07-01', to: '2026-07-13' },
  });

  for (const query of [
    { status: 'done' },
    { from: '2026-02-30' },
    { from: '2026-07-13', to: '2026-07-01' },
    { page: '0' },
    { limit: '101' },
    { unknown: 'value' },
  ]) {
    assert.equal(
      broadcastRouter._test.historyListQuerySchema.safeParse(query).success,
      false,
    );
  }
  assert.equal(
    broadcastRouter._test.historyExportQuerySchema.safeParse({ page: '1' }).success,
    false,
  );
});

test('WhatsApp campaign Template options come from the complete tenant history', () => {
  const options = broadcastRouter._test.historyTemplateOptionsQuery('tenant-1');
  assert.deepEqual(options.params, ['tenant-1']);
  assert.match(options.sql, /FROM anvatrix\.wa_broadcast_jobs/);
  assert.match(options.sql, /WHERE tenant_id = \$1/);
  assert.match(options.sql, /GROUP BY template_name/);
  assert.match(options.sql, /ORDER BY lower\(template_name\), template_name/);
  assert.doesNotMatch(options.sql, /LIMIT|OFFSET/);
});

test('WhatsApp campaign launch preflight requires a send-ready Cloud API config', () => {
  const ready = broadcastRouter._test.whatsappConfigReady;
  assert.equal(ready(null), false);
  assert.equal(ready({ activeBsp: 'cloud_api', cloudAccessToken: 'token' }), false);
  assert.equal(ready({ activeBsp: 'cloud_api', cloudPhoneNumberId: 'phone' }), false);
  assert.equal(ready({
    activeBsp: 'cloud_api',
    cloudAccessToken: 'token',
    cloudPhoneNumberId: 'phone',
  }), true);
});
