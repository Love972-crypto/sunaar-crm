'use strict';
// ============================================================================
// 14-Sep-2026 — a lead auto-created from an inbound WhatsApp message is ROUTED to an agent, the same
// way Facebook Lead Ads / website-form / lead-webhook leads are (services/leadRouter), and that agent
// is told about it. DB-free: logInbound runs against a scripted fake client and the router is mocked,
// so this suite needs no live database (the live webhook suite is whatsappWebhook.test.js).
// ============================================================================

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { adminPool } = require('../src/db');
const leadRouter = require('../src/services/leadRouter');
const consentManager = require('../src/services/consentManager');
const aiAgents = require('../src/services/aiAgents');
const { logInbound, notifyAgentBg } = require('../src/routes/webhooks');

const AGENT_ID = '20000000-0000-4000-8000-000000000002';
const BRANCH_ID = '20000000-0000-4000-8000-000000000003';
const CUSTOMER_ID = '20000000-0000-4000-8000-000000000004';
const KNOWN_ID = '20000000-0000-4000-8000-000000000005';

function inbound(messageId, text = 'hi, price?') {
  return { messageId, from: '919000011122', type: 'text', text, profileName: 'Ravi Sharma', timestamp: '1700000000' };
}

// A scripted tenant client. `known` = the sender already exists; `maxLeads`/`leadCount` drive the plan cap.
function fakeDb({ known = false, maxLeads = null, leadCount = 0 } = {}) {
  const state = { customerInsert: null, sourceInsert: null, commInsert: null };
  const client = {
    async query(sql, params = []) {
      const text = String(sql).replace(/\s+/g, ' ').trim();
      if (text.startsWith('SAVEPOINT') || text.startsWith('RELEASE SAVEPOINT') || text.startsWith('ROLLBACK TO')) return { rows: [] };
      if (text.includes('pg_advisory_xact_lock')) return { rows: [{}] };
      if (text.startsWith('SELECT 1 FROM anvatrix.customer_communications')) return { rows: [] };
      if (text.startsWith('SELECT id FROM anvatrix.customers')) return { rows: known ? [{ id: KNOWN_ID }] : [] };
      if (text.includes('FROM anvatrix.tenant_subscriptions')) {
        return { rows: [{ code: 'test', limits: { max_leads: maxLeads }, features: {} }] };
      }
      if (text.startsWith('SELECT count(*)::int AS n FROM anvatrix.customers')) return { rows: [{ n: leadCount }] };
      if (text.startsWith('INSERT INTO anvatrix.customers')) {
        state.customerInsert = { text, params };
        // upsertCustomerByPhone param order: tenant, name, phone, phoneType, email, emailNorm, agent, branch, …
        return { rows: [{ id: CUSTOMER_ID, name: params[1], assigned_agent_id: params[6], branch_id: params[7], inserted: true }] };
      }
      if (text.startsWith('INSERT INTO anvatrix.customer_sources')) {
        state.sourceInsert = { text, params };
        return { rows: [], rowCount: 1 };
      }
      if (text.startsWith('INSERT INTO anvatrix.customer_communications')) {
        state.commInsert = { text, params };
        return { rows: [{ id: 'comm-1' }] };
      }
      throw new Error(`unexpected WhatsApp inbound query: ${text}`);
    },
  };
  return { state, client };
}

function quietDeps(t) {
  t.mock.method(consentManager, 'isPhoneSuppressed', async () => false);
  t.mock.method(aiAgents, 'tablesReady', async () => false);
}

describe('WhatsApp inbound lead → routed + agent notified (14-Sep-2026)', { concurrency: false }, () => {
  it('an unknown number creates a lead OWNED by the routed agent + branch, and queues its notification', async (t) => {
    quietDeps(t);
    const routed = [];
    t.mock.method(leadRouter, 'assignLead', async (_db, args) => {
      routed.push(args);
      return { branchId: BRANCH_ID, agentId: AGENT_ID };
    });
    const tenantId = '20000000-0000-4000-8000-0000000000a1';
    const db = fakeDb();
    const newLeads = [];

    const logged = await logInbound(db.client, tenantId, inbound('wamid.route.1'), newLeads);

    assert.equal(logged, true);
    assert.deepEqual(routed, [{ tenantId, city: null, source: 'whatsapp_inbound' }], 'the lead went through the shared lead router once');
    assert.ok(db.state.customerInsert, 'a lead was created');
    assert.equal(db.state.customerInsert.params[6], AGENT_ID, 'assigned_agent_id = the routed agent');
    assert.equal(db.state.customerInsert.params[7], BRANCH_ID, 'branch_id = the routed branch');
    assert.equal(db.state.customerInsert.params[9], 'whatsapp_inbound');
    assert.ok(db.state.sourceInsert, 'source attribution still written');
    assert.equal(db.state.commInsert.params[1], CUSTOMER_ID, 'the message is linked to the new lead');
    assert.deepEqual(newLeads, [{ agentId: AGENT_ID, customerId: CUSTOMER_ID, leadName: 'Ravi Sharma' }]);
  });

  it('a message from an existing customer never re-routes or re-assigns', async (t) => {
    quietDeps(t);
    t.mock.method(leadRouter, 'assignLead', async () => {
      throw new Error('an existing customer must not enter lead routing');
    });
    const db = fakeDb({ known: true });
    const newLeads = [];

    const logged = await logInbound(db.client, '20000000-0000-4000-8000-0000000000a2', inbound('wamid.route.2'), newLeads);

    assert.equal(logged, true);
    assert.equal(db.state.customerInsert, null);
    assert.equal(db.state.commInsert.params[1], KNOWN_ID);
    assert.deepEqual(newLeads, []);
  });

  it('at the plan lead cap nothing is routed or created — the message is still logged', async (t) => {
    quietDeps(t);
    t.mock.method(leadRouter, 'assignLead', async () => {
      throw new Error('a capped tenant must not enter lead routing');
    });
    const db = fakeDb({ maxLeads: 10, leadCount: 10 });
    const newLeads = [];

    const logged = await logInbound(db.client, '20000000-0000-4000-8000-0000000000a3', inbound('wamid.route.3'), newLeads);

    assert.equal(logged, true);
    assert.equal(db.state.customerInsert, null);
    assert.equal(db.state.commInsert.params[1], null, 'logged without a customer');
    assert.deepEqual(newLeads, []);
  });

  it('a tenant with nobody to route to still gets the lead, just without a notification', async (t) => {
    quietDeps(t);
    t.mock.method(leadRouter, 'assignLead', async () => ({ branchId: null, agentId: null }));
    const db = fakeDb();
    const newLeads = [];

    await logInbound(db.client, '20000000-0000-4000-8000-0000000000a4', inbound('wamid.route.4'), newLeads);

    assert.ok(db.state.customerInsert, 'the lead is still created');
    assert.equal(db.state.customerInsert.params[6], null);
    assert.deepEqual(newLeads, [], 'no agent → nobody to notify');
  });

  it('the agent notification is a HIGH lead.assigned row that opens the lead', async (t) => {
    const calls = [];
    t.mock.method(adminPool, 'query', async (sql, params) => {
      calls.push({ text: String(sql).replace(/\s+/g, ' ').trim(), params });
      return { rows: [] }; // no device tokens → in-app row only, no push
    });
    const tenantId = '20000000-0000-4000-8000-0000000000a5';

    await notifyAgentBg(tenantId, AGENT_ID, CUSTOMER_ID, 'Ravi Sharma');

    const insert = calls.find((c) => c.text.startsWith('INSERT INTO anvatrix.notifications'));
    assert.ok(insert, 'an in-app notification row was written');
    assert.match(insert.text, /'lead\.assigned'/);
    assert.match(insert.text, /'HIGH'/);
    assert.equal(insert.params[0], tenantId);
    assert.equal(insert.params[1], AGENT_ID);
    assert.equal(insert.params[2], 'New WhatsApp lead');
    assert.match(insert.params[3], /^Ravi Sharma /);
    assert.equal(insert.params[4], `anvatrix://customers/${CUSTOMER_ID}`);
    assert.deepEqual(JSON.parse(insert.params[5]), { customer_id: CUSTOMER_ID, source: 'whatsapp_inbound' });
  });
});
