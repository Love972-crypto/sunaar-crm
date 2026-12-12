const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { _test } = require('../src/routes/tasks');

const TENANT_ID = '00000000-0000-0000-0000-000000000001';
const USER_ID = '00000000-0000-0000-0000-000000000002';
const LEAD_ID = '00000000-0000-0000-0000-000000000003';

function responseRecorder() {
  return {
    statusCode: 200,
    body: null,
    status(code) {
      this.statusCode = code;
      return this;
    },
    json(body) {
      this.body = body;
      return this;
    },
  };
}

function normalizedWhere(sql, { count = false } = {}) {
  const normalized = sql.replace(/\s+/g, ' ').trim();
  const afterWhere = normalized.slice(normalized.indexOf(' WHERE ') + 7);
  return count ? afterWhere : afterWhere.slice(0, afterWhere.indexOf(' ORDER BY '));
}

describe('task list search/filter scope', () => {
  it('uses one exact filtered predicate for rows and COUNT, with base-scoped lead options', async () => {
    const calls = [];
    const req = {
      query: {
        assigned_to: 'me',
        due: 'upcoming',
        q: 'Acme',
        type: 'call',
        due_from: '2026-07-01',
        due_to: '2026-07-13',
        customer_id: LEAD_ID,
        page: '2',
        limit: '50',
      },
      auth: { tenantId: TENANT_ID, userId: USER_ID },
      scope: {
        taskClause(params) {
          params.push(USER_ID);
          return `assigned_to_user_id = $${params.length}`;
        },
      },
      db: {
        async query(sql, params) {
          calls.push({ sql, params: [...params] });
          if (sql.includes('SELECT count(*)::int AS total')) {
            return { rows: [{ total: 57 }] };
          }
          if (sql.includes('SELECT DISTINCT c.id, c.name')) {
            return { rows: [{ id: LEAD_ID, name: 'Acme Industries' }] };
          }
          return {
            rows: [{
              id: 'task-51',
              title: 'Call Acme',
              customer_id: LEAD_ID,
              customer_name: 'Acme Industries',
            }],
          };
        },
      },
    };
    const res = responseRecorder();
    let nextError = null;

    await _test.listTasks(req, res, (error) => { nextError = error; });

    assert.equal(nextError, null);
    assert.equal(res.statusCode, 200);
    assert.equal(res.body.total, 57);
    assert.equal(res.body.data[0].customer_name, 'Acme Industries');
    assert.deepEqual(res.body.filter_options.leads, [
      { id: LEAD_ID, name: 'Acme Industries' },
    ]);
    assert.equal(calls.length, 3);

    const rowCall = calls.find((call) => call.sql.includes('SELECT t.id'));
    const countCall = calls.find((call) => call.sql.includes('SELECT count(*)'));
    const leadCall = calls.find((call) => call.sql.includes('SELECT DISTINCT'));
    assert.ok(rowCall);
    assert.ok(countCall);
    assert.ok(leadCall);
    assert.equal(normalizedWhere(rowCall.sql), normalizedWhere(countCall.sql, { count: true }));
    assert.deepEqual(countCall.params, rowCall.params.slice(0, -2));
    assert.match(rowCall.sql, /t\.type = \$\d+/);
    assert.match(rowCall.sql, /t\.customer_id = \$\d+/);
    assert.match(rowCall.sql, /c\.name ILIKE \$\d+/);
    assert.match(rowCall.sql, /t\.due_at >=/);
    assert.match(rowCall.sql, /t\.due_at </);
    assert.match(rowCall.sql, /t\.id DESC/);
    assert.doesNotMatch(leadCall.sql, /ILIKE|t\.type =|t\.due_at >= \(\$/);
  });

  it('rejects invalid task type and date filters before querying', async () => {
    let queried = false;
    const req = {
      query: { type: 'phone_call', due_from: '13-07-2026' },
      auth: { tenantId: TENANT_ID, userId: USER_ID },
      scope: { taskClause: () => '' },
      db: { query: async () => { queried = true; return { rows: [] }; } },
    };
    const res = responseRecorder();

    await _test.listTasks(req, res, (error) => { throw error; });

    assert.equal(res.statusCode, 400);
    assert.equal(res.body.error, 'invalid_query');
    assert.equal(queried, false);
  });
});
