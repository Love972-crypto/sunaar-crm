'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const callsRouter = require('../src/routes/calls');
const { __test } = callsRouter;

const IDS = Object.freeze({
  tenant: '11111111-1111-4111-8111-111111111111',
  user: '22222222-2222-4222-8222-222222222222',
  managerBranch: '33333333-3333-4333-8333-333333333333',
  agent: '44444444-4444-4444-8444-444444444444',
  branch: '55555555-5555-4555-8555-555555555555',
});

function parseCsvLine(line) {
  const cells = [];
  let value = '';
  let quoted = false;
  for (let index = 0; index < line.length; index += 1) {
    const char = line[index];
    if (char === '"') {
      if (quoted && line[index + 1] === '"') {
        value += '"';
        index += 1;
      } else {
        quoted = !quoted;
      }
    } else if (char === ',' && !quoted) {
      cells.push(value);
      value = '';
    } else {
      value += char;
    }
  }
  cells.push(value);
  return cells;
}

describe('Call report All calls export', () => {
  it('accepts only the complete filter scope and rejects paging state', () => {
    const parsed = __test.callReportExportQuerySchema.parse({
      agent_id: IDS.agent,
      branch_id: IDS.branch,
      from: '2026-07-01',
      to: '2026-07-12',
      call_type: 'outgoing',
      duration_bucket: 'one_to_five_min',
      lead_state: 'linked',
      recording_state: 'ready',
      q: '  Acme  ',
    });
    assert.equal(parsed.q, 'Acme');
    assert.equal(
      __test.callReportExportQuerySchema.safeParse({ page: 2 }).success,
      false
    );
    assert.equal(
      __test.callReportExportQuerySchema.safeParse({ before: '2026-07-10T10:00:00Z' }).success,
      false
    );
  });

  it('uses tenant, exact role visibility, search and every selected filter in one predicate', () => {
    const filters = __test.callReportExportQuerySchema.parse({
      agent_id: IDS.agent,
      branch_id: IDS.branch,
      from: '2026-07-01',
      to: '2026-07-12',
      call_type: 'incoming',
      duration_bucket: 'five_plus_min',
      lead_state: 'not_linked',
      recording_state: 'none',
      q: 'Vipin',
    });
    const req = {
      auth: {
        tenantId: IDS.tenant,
        userId: IDS.user,
        branchId: IDS.managerBranch,
        role: 'manager',
      },
    };

    const built = __test.buildCallReportFilter(req, filters, {
      recordingsReady: true,
    });

    assert.match(built.where, /cl\.tenant_id = \$1/);
    assert.match(built.where, /cl\.agent_user_id IN \(SELECT id FROM anvatrix\.users/);
    assert.match(built.where, /cl\.agent_user_id = \$4/);
    assert.match(built.where, /ag\.branch_id = \$5/);
    assert.match(built.where, /AT TIME ZONE 'Asia\/Kolkata'/);
    assert.match(built.where, /cl\.call_type = \$8/);
    assert.match(built.where, /cl\.duration_seconds >= 300/);
    assert.match(built.where, /cl\.customer_id IS NULL/);
    assert.match(built.where, /NOT EXISTS \([\s\S]*anvatrix\.call_recordings/);
    assert.match(built.where, /COALESCE\(cl\.phone_e164, ''\) ILIKE \$9/);
    assert.match(built.where, /COALESCE\(cuphone\.name, ''\) ILIKE \$9/);
    assert.match(built.from, /LEFT JOIN anvatrix\.customers cuphone/);
    assert.deepEqual(built.params, [
      IDS.tenant,
      IDS.tenant,
      IDS.managerBranch,
      IDS.agent,
      IDS.branch,
      '2026-07-01',
      '2026-07-12',
      'incoming',
      '%Vipin%',
    ]);
  });

  it('writes atomic IST call rows, honest ends, HH:mm:ss and guarded CSV cells', () => {
    const csv = __test.buildCallReportCallsCsv([
      {
        call_type: 'incoming',
        occurred_at: new Date('2026-07-11T02:41:00.000Z'),
        duration_seconds: 90,
        customer_id: IDS.user,
        phone_e164: '+919358402382',
        raw_number: null,
        cached_name: null,
        agent_name: '+Agent',
        agent_emp_code: '=EMP-301',
        agent_branch_name: 'Mohali',
        customer_name: '@Vipin',
        recording_status: 'active',
      },
      {
        call_type: 'missed',
        occurred_at: new Date('2026-07-10T18:31:00.000Z'),
        duration_seconds: 0,
        customer_id: null,
        phone_e164: null,
        raw_number: '-private',
        cached_name: 'Unknown',
        agent_name: 'Asha',
        agent_emp_code: 'EMP-302',
        agent_branch_name: 'Pune',
        customer_name: null,
        recording_status: 'active',
      },
    ]);
    const lines = csv.trimEnd().split(/\r?\n/).map(parseCsvLine);
    const header = lines[0];
    const first = lines[1];
    const second = lines[2];

    assert.deepEqual(header, [
      'Emp code',
      'Agent',
      'Branch',
      'Contact',
      'Phone',
      'Type',
      'Date',
      'Call start time',
      'Call end time',
      'Duration',
      'Lead',
      'Recording',
    ]);
    assert.equal(first[header.indexOf('Emp code')], "'=EMP-301");
    assert.equal(first[header.indexOf('Agent')], "'+Agent");
    assert.equal(first[header.indexOf('Contact')], "'@Vipin");
    assert.equal(first[header.indexOf('Phone')], "'+919358402382");
    assert.equal(first[header.indexOf('Date')], '11-Jul-2026');
    assert.equal(first[header.indexOf('Call start time')], '08:11 AM');
    assert.equal(first[header.indexOf('Call end time')], '08:12 AM');
    assert.equal(first[header.indexOf('Duration')], '00:01:30');
    assert.equal(first[header.indexOf('Lead')], 'Lead');
    assert.equal(first[header.indexOf('Recording')], 'Ready');
    assert.equal(second[header.indexOf('Phone')], "'-private");
    assert.equal(second[header.indexOf('Date')], '11-Jul-2026');
    assert.equal(second[header.indexOf('Call start time')], '12:01 AM');
    assert.equal(second[header.indexOf('Call end time')], '—');
    assert.equal(second[header.indexOf('Duration')], '00:00:00');
    assert.equal(second[header.indexOf('Lead')], 'Not a lead');
    assert.equal(second[header.indexOf('Recording')], 'None');
  });

  it('Contact prefers the CRM name over the device cached name', () => {
    const csv = __test.buildCallReportCallsCsv([{
      call_type: 'outgoing',
      occurred_at: new Date('2026-07-11T02:41:00.000Z'),
      duration_seconds: 45,
      customer_id: null,
      phone_e164: '+919876543210',
      raw_number: '9876543210',
      cached_name: 'CNAP Junk',
      agent_name: 'Asha',
      agent_emp_code: 'EMP-1',
      agent_branch_name: 'Mohali',
      customer_name: 'Priya Sharma',
      recording_status: null,
    }]);
    assert.equal(__test.callReportContactName({
      customer_name: 'Priya Sharma',
      cached_name: 'CNAP Junk',
    }), 'Priya Sharma');
    assert.match(csv, /Priya Sharma/);
    assert.doesNotMatch(csv, /CNAP Junk/);
  });

  it('endpoint runs one unpaged ordered query and returns an honest CSV filename', async () => {
    const route = callsRouter.stack.find((layer) => layer.route?.path === '/report/export');
    assert.ok(route, 'export route is registered');
    const handler = route.route.stack.at(-1).handle;
    const statements = [];
    const req = {
      query: {
        agent_id: IDS.agent,
        branch_id: IDS.branch,
        from: '2026-07-01',
        to: '2026-07-12',
        call_type: 'outgoing',
        duration_bucket: 'under_1m',
        lead_state: 'linked',
        recording_state: 'ready',
        q: 'Vipin',
      },
      auth: {
        tenantId: IDS.tenant,
        userId: IDS.user,
        branchId: null,
        role: 'admin',
      },
      db: {
        query: async (sql, params = []) => {
          statements.push({ sql, params });
          if (sql.includes("to_regclass('anvatrix.call_logs')")) {
            return { rows: [{ t: 'anvatrix.call_logs' }] };
          }
          if (sql.includes("to_regclass('anvatrix.call_recordings')")) {
            return { rows: [{ t: 'anvatrix.call_recordings' }] };
          }
          return { rows: [] };
        },
      },
    };
    const headers = {};
    let body = null;
    const res = {
      set(name, value) {
        headers[name.toLowerCase()] = value;
        return this;
      },
      send(value) {
        body = value;
        return this;
      },
      status() {
        assert.fail('endpoint should not return an error status');
      },
      json() {
        assert.fail('endpoint should return CSV, not JSON');
      },
    };

    await handler(req, res, (error) => {
      throw error;
    });

    const exported = statements.at(-1);
    assert.match(
      exported.sql,
      /ORDER BY cl\.occurred_at DESC, cl\.id DESC\s*$/,
      'the outer export query has no current-page LIMIT/OFFSET'
    );
    assert.doesNotMatch(exported.sql, /\bOFFSET\b/);
    assert.match(exported.sql, /cl\.duration_seconds < 60/);
    assert.match(exported.sql, /cl\.customer_id IS NOT NULL/);
    assert.match(exported.sql, /anvatrix\.call_recordings/);
    assert.deepEqual(exported.params, [
      IDS.tenant,
      IDS.agent,
      IDS.branch,
      '2026-07-01',
      '2026-07-12',
      'outgoing',
      '%Vipin%',
    ]);
    assert.equal(headers['content-type'], 'text/csv; charset=utf-8');
    assert.equal(
      headers['content-disposition'],
      'attachment; filename="call-report-all-calls-2026-07-01_to_2026-07-12.csv"'
    );
    assert.equal(body.charCodeAt(0), 0xfeff, 'UTF-8 BOM so Excel keeps Indic names');
    assert.match(body.slice(1), /^"Emp code","Agent","Branch"/);
    assert.match(exported.sql, /cuphone\.phone_e164 = cl\.phone_e164/);
    assert.match(exported.sql, /COALESCE\(NULLIF\(BTRIM\(cu\.name\), ''\), NULLIF\(BTRIM\(cuphone\.name\), ''\)\)/);
  });
});
