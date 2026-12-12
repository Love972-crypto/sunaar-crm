'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const {
  DEFAULT_LEAVE_TYPES,
  SYSTEM_LEAVE_KEYS,
  seedLeaveTypes,
} = require('../src/services/leaveDefaults');
const leaveTypesRouter = require('../src/routes/leaveTypes');
const {
  isCanonicalCompoffAssignment,
  isCanonicalCompoffType,
} = require('../src/routes/payrollRuns');

function seedClient(columns) {
  const inserts = [];
  return {
    inserts,
    async query(sql, params) {
      if (sql.includes("to_regclass('anvatrix.leave_types')")) {
        return { rows: [{ t: 'anvatrix.leave_types' }] };
      }
      if (sql.includes('information_schema.columns')) {
        return { rows: columns.map((column_name) => ({ column_name })) };
      }
      if (sql.includes('INSERT INTO anvatrix.leave_types')) {
        inserts.push({ sql, params });
        return { rowCount: 1, rows: [] };
      }
      throw new Error(`unexpected seed query: ${sql}`);
    },
  };
}

function permanentDeleteHandler() {
  const layer = leaveTypesRouter.stack.find(
    (candidate) => candidate.route?.path === '/:id/permanent',
  );
  assert.ok(layer, 'permanent-delete route is registered');
  return layer.route.stack.at(-1).handle;
}

async function invokePermanentDelete({
  type = { id: '11111111-1111-4111-8111-111111111111', key: 'TMP', is_active: false },
  history = { requests: 0, assignments: 0, monthly_credits: 0, balances: 0 },
  safetyReady = true,
  deleteError,
} = {}) {
  const queries = [];
  const db = {
    async query(sql) {
      const normalized = String(sql).trim();
      queries.push(normalized);
      if (normalized.includes('information_schema.columns') &&
          normalized.includes("column_name='accrual_every_n_present_days'")) {
        return { rows: [{}] };
      }
      if (normalized.startsWith('SELECT id, key, is_active')) {
        return { rows: type == null ? [] : [type] };
      }
      if (normalized.includes('FROM pg_constraint AS fk') &&
          normalized.includes('leave_requests_tenant_leave_type_fk')) {
        return { rows: [{ ready: safetyReady }] };
      }
      if (normalized.startsWith('SELECT') && normalized.includes('AS requests')) {
        return { rows: [history] };
      }
      if (normalized.startsWith('DELETE FROM anvatrix.leave_types')) {
        if (deleteError) throw deleteError;
        return { rowCount: 1, rows: [{ id: type.id }] };
      }
      if (/^(SAVEPOINT|RELEASE SAVEPOINT|ROLLBACK TO SAVEPOINT)/.test(normalized)) {
        return { rowCount: 0, rows: [] };
      }
      throw new Error(`unexpected delete query: ${normalized}`);
    },
  };
  const req = {
    db,
    auth: { tenantId: '22222222-2222-4222-8222-222222222222' },
    params: { id: type?.id ?? '11111111-1111-4111-8111-111111111111' },
  };
  const response = { statusCode: 200, body: null };
  const res = {
    status(code) {
      response.statusCode = code;
      return this;
    },
    json(body) {
      response.body = body;
      return body;
    },
  };
  let nextError;
  await permanentDeleteHandler()(req, res, (error) => {
    nextError = error;
  });
  if (nextError) throw nextError;
  return { ...response, queries };
}

function routeHandler(method, routePath) {
  const layer = leaveTypesRouter.stack.find(
    (candidate) => candidate.route?.path === routePath && candidate.route.methods[method],
  );
  assert.ok(layer, `${method.toUpperCase()} ${routePath} route is registered`);
  return layer.route.stack.at(-1).handle;
}

async function invokeHandler(handler, req) {
  const response = { statusCode: 200, body: null };
  const res = {
    status(code) {
      response.statusCode = code;
      return this;
    },
    json(body) {
      response.body = body;
      return body;
    },
  };
  let nextError;
  await handler(req, res, (error) => { nextError = error; });
  if (nextError) throw nextError;
  return response;
}

function systemTypeRow(key, { isActive = true } = {}) {
  const compOff = key === 'COMP_OFF';
  return {
    id: '11111111-1111-4111-8111-111111111111',
    key,
    name: compOff ? 'Comp Off' : 'Unpaid Leave (LWP)',
    is_paid: compOff,
    is_active: isActive,
    default_annual_quota: 0,
    default_entitlement_amount: compOff ? 1 : 0,
    is_flexible_off: false,
    accrual_pattern: compOff ? 'on_earn' : 'annual',
    accrual_every_n_present_days: null,
    requires_doc_above_days: null,
    gender_restriction: null,
    min_service_months: 0,
    encashable_on_exit: false,
    is_encashable: false,
    is_compoff: compOff,
  };
}

function systemRouteDb(type) {
  const queries = [];
  const calls = [];
  return {
    queries,
    calls,
    async query(sql, params) {
      const normalized = String(sql).trim();
      queries.push(normalized);
      calls.push({ sql: normalized, params });
      if (normalized.includes('information_schema.columns') &&
          normalized.includes("column_name='accrual_every_n_present_days'")) {
        return { rows: [{}] };
      }
      if (normalized.includes("to_regclass('anvatrix.employee_leave_assignments')") &&
          !normalized.includes("to_regclass('anvatrix.leave_requests')")) {
        return { rows: [{ ready: true }] };
      }
      if (normalized.includes('count(*)::int = 4 AS ready') &&
          normalized.includes("'is_compoff'")) {
        return { rows: [{ ready: true }] };
      }
      if (normalized.includes('FROM pg_constraint AS fk') &&
          normalized.includes('leave_requests_tenant_leave_type_fk')) {
        return { rows: [{ ready: true }] };
      }
      if (normalized.startsWith('INSERT INTO anvatrix.leave_types')) {
        return { rowCount: 1, rows: [{ id: type.id }] };
      }
      if (normalized.startsWith('SELECT lt.id')) return { rows: [type] };
      if (normalized.startsWith('SELECT id FROM')) {
        return { rows: [{ id: type.id }] };
      }
      if (normalized.startsWith('UPDATE anvatrix.leave_types')) {
        return { rowCount: 1, rows: [{ id: type.id }] };
      }
      throw new Error(`unexpected system route query: ${normalized}`);
    },
  };
}

describe('leave type starter-template policy', () => {
  it('seeds only inactive COMP_OFF in production and keeps full active bootstrap fixtures', () => {
    const provision = fs.readFileSync(
      path.join(__dirname, '..', 'src', 'services', 'provisionTenant.js'),
      'utf8',
    );
    const bootstrap = fs.readFileSync(
      path.join(__dirname, '..', 'db', 'seed-leave-types-bootstrap-tenant.js'),
      'utf8',
    );
    assert.match(
      provision,
      /seedLeaveTypes\(client, tenantId, \{[\s\S]*isActive: false,[\s\S]*keys: SYSTEM_LEAVE_KEYS/,
    );
    assert.match(
      bootstrap,
      /seedLeaveTypes\(client, t\.id, \{ isActive: true \}\)/,
    );
  });

  it('seeds exactly one inactive COMP_OFF identity for production', async () => {
    const client = seedClient([
      'is_active', 'is_compoff', 'is_encashable',
      'default_entitlement_amount', 'is_flexible_off',
    ]);
    const count = await seedLeaveTypes(client, 'tenant-1', {
      isActive: false,
      keys: SYSTEM_LEAVE_KEYS,
    });
    assert.deepEqual(SYSTEM_LEAVE_KEYS, ['COMP_OFF']);
    assert.equal(count, 1);
    assert.deepEqual(client.inserts.map((insert) => insert.params[1]), ['COMP_OFF']);
    for (const insert of client.inserts) {
      assert.match(insert.sql, /\bis_active\b/);
      assert.equal(insert.params[11], false);
    }
  });

  it('rejects an unknown internal seed key instead of silently provisioning a partial policy', async () => {
    const client = seedClient(['is_active']);
    await assert.rejects(
      seedLeaveTypes(client, 'tenant-1', { keys: ['UL', 'TYPO'] }),
      /unknown_leave_type_seed_key/,
    );
  });

  it('keeps the explicit bootstrap/dev opt-in active', async () => {
    const client = seedClient(['is_active']);
    assert.equal(
      await seedLeaveTypes(client, 'tenant-1', { isActive: true }),
      DEFAULT_LEAVE_TYPES.length,
    );
    assert.ok(client.inserts.every((insert) => insert.params[11] === true));
  });
});

describe('payroll-owned leave type API guards without an external database', () => {
  it('reserves COMP_OFF but lets a company create its own UL policy', async () => {
    const handler = routeHandler('post', '/');
    const tenantId = '22222222-2222-4222-8222-222222222222';
    const reservedDb = systemRouteDb(systemTypeRow('COMP_OFF'));
    const reserved = await invokeHandler(handler, {
      db: reservedDb,
      auth: { tenantId },
      body: {
        key: 'COMP_OFF',
        name: 'Comp Off',
        default_entitlement_amount: 1,
        accrual_pattern: 'annual',
      },
    });
    assert.equal(reserved.statusCode, 400);
    assert.equal(reserved.body.error, 'reserved_key');
    assert.ok(!reservedDb.queries.some((sql) => sql.startsWith('INSERT INTO')));

    const unpaidDb = systemRouteDb(systemTypeRow('UL'));
    const unpaid = await invokeHandler(handler, {
      db: unpaidDb,
      auth: { tenantId },
      body: {
        key: 'UL',
        name: 'Company Unpaid Leave',
        is_paid: false,
        default_entitlement_amount: 0,
        accrual_pattern: 'annual',
      },
    });
    assert.equal(unpaid.statusCode, 201);
    assert.ok(unpaidDb.queries.some((sql) => sql.startsWith('INSERT INTO')));
  });

  it('blocks COMP_OFF accounting mutation and reconciles every critical field on restore', async () => {
    const handler = routeHandler('patch', '/:id');
    const tenantId = '22222222-2222-4222-8222-222222222222';
    const type = systemTypeRow('COMP_OFF');
    const mutationDb = systemRouteDb(type);
    const mutation = await invokeHandler(handler, {
      db: mutationDb,
      auth: { tenantId },
      params: { id: type.id },
      body: { default_annual_quota: 5 },
    });
    assert.equal(mutation.statusCode, 409);
    assert.equal(mutation.body.error, 'system_leave_type');
    assert.ok(!mutationDb.queries.some((sql) => sql.startsWith('UPDATE')));

    const legacy = {
      ...systemTypeRow('COMP_OFF', { isActive: false }),
      is_paid: false,
      default_annual_quota: 9,
      default_entitlement_amount: 9,
      is_flexible_off: true,
      accrual_pattern: 'annual',
      accrual_every_n_present_days: 7,
      encashable_on_exit: true,
      is_encashable: true,
      is_compoff: false,
    };
    const restoreDb = systemRouteDb(legacy);
    const restore = await invokeHandler(handler, {
      db: restoreDb,
      auth: { tenantId },
      params: { id: legacy.id },
      body: { is_active: true },
    });
    assert.equal(restore.statusCode, 200);
    assert.equal(restore.body.system_policy_reconciled, true);
    const update = restoreDb.calls.find((call) => call.sql.startsWith('UPDATE anvatrix.leave_types'));
    assert.ok(update);
    for (const column of [
      'is_paid', 'is_active', 'default_annual_quota', 'default_entitlement_amount',
      'is_flexible_off', 'accrual_pattern', 'accrual_every_n_present_days',
      'encashable_on_exit', 'is_encashable', 'is_compoff',
    ]) {
      assert.match(update.sql, new RegExp(`${column} = \\$\\d+`), column);
    }
    assert.deepEqual(update.params.slice(0, 10), [
      true, true, 0, 'on_earn', null, 1, false, false, false, true,
    ]);
  });

  it('allows COMP_OFF to be soft-archived without deleting its reserved identity', async () => {
    const handler = routeHandler('delete', '/:id');
    const type = systemTypeRow('COMP_OFF');
    const db = systemRouteDb(type);
    const result = await invokeHandler(handler, {
      db,
      auth: { tenantId: '22222222-2222-4222-8222-222222222222' },
      params: { id: type.id },
    });
    assert.equal(result.statusCode, 200);
    assert.equal(result.body.ok, true);
    assert.ok(db.queries.some((sql) => sql.startsWith('UPDATE anvatrix.leave_types')));
    assert.ok(!db.queries.some((sql) => sql.startsWith('DELETE FROM')));
  });
});

describe('leave type permanent-delete contract without an external database', () => {
  it('requires archive, protects only COMP_OFF, and treats UL as company-authored', async () => {
    const active = await invokePermanentDelete({
      type: {
        id: '11111111-1111-4111-8111-111111111111',
        key: 'TMP',
        is_active: true,
      },
    });
    assert.equal(active.statusCode, 409);
    assert.equal(active.body.error, 'leave_type_must_be_archived');

    const compoff = await invokePermanentDelete({
      type: {
        id: '11111111-1111-4111-8111-111111111111',
        key: 'COMP_OFF',
        is_active: true,
      },
    });
    assert.equal(compoff.statusCode, 409);
    assert.equal(compoff.body.error, 'system_leave_type');

    const unpaid = await invokePermanentDelete({
      type: {
        id: '11111111-1111-4111-8111-111111111111',
        key: 'UL',
        is_active: false,
      },
    });
    assert.equal(unpaid.statusCode, 200);
    assert.equal(unpaid.body.deleted, true);
  });

  it('blocks each history source independently', async () => {
    for (const source of ['requests', 'assignments', 'monthly_credits', 'balances']) {
      const history = { requests: 0, assignments: 0, monthly_credits: 0, balances: 0 };
      history[source] = 1;
      // eslint-disable-next-line no-await-in-loop
      const blocked = await invokePermanentDelete({ history });
      assert.equal(blocked.statusCode, 409, source);
      assert.equal(blocked.body.error, 'leave_type_has_history', source);
      assert.equal(blocked.body.details[source], 1, source);
      assert.ok(!blocked.queries.some((sql) => sql.startsWith('DELETE FROM')), source);
    }
  });

  it('deletes only the tenant-owned type row', async () => {

    const deleted = await invokePermanentDelete();
    assert.equal(deleted.statusCode, 200);
    assert.equal(deleted.body.deleted, true);
    assert.equal(
      deleted.queries.filter((sql) => sql.startsWith('DELETE FROM')).length,
      1,
      'no child/audit row is cascaded or cleaned up by the API',
    );
    assert.match(
      deleted.queries.find((sql) => sql.startsWith('DELETE FROM')),
      /WHERE tenant_id=\$1 AND id=\$2/,
    );
  });

  it('returns 503 before locking/deleting when destructive-safety schema is incomplete', async () => {
    const result = await invokePermanentDelete({ safetyReady: false });
    assert.equal(result.statusCode, 503);
    assert.equal(result.body.error, 'leave_delete_safety_not_ready');
    assert.ok(!result.queries.some((sql) => sql.startsWith('SELECT id, key, is_active')));
    assert.ok(!result.queries.some((sql) => sql.startsWith('DELETE FROM')));
  });

  it('lists safely with can_delete=false when destructive-safety schema is incomplete', async () => {
    const queries = [];
    const db = {
      async query(sql) {
        const normalized = String(sql).trim();
        queries.push(normalized);
        if (normalized.includes('information_schema.columns') &&
            normalized.includes("column_name='accrual_every_n_present_days'")) {
          return { rows: [{}] };
        }
        if (normalized.includes("to_regclass('anvatrix.employee_leave_assignments')") &&
            !normalized.includes("to_regclass('anvatrix.leave_requests')")) {
          return { rows: [{ ready: true }] };
        }
        if (normalized.includes('FROM pg_constraint AS fk') &&
            normalized.includes('leave_requests_tenant_leave_type_fk')) {
          return { rows: [{ ready: false }] };
        }
        if (normalized.startsWith('SELECT lt.id')) {
          assert.match(normalized, /FALSE AS can_delete/);
          return { rows: [{ ...systemTypeRow('UL'), can_delete: false }] };
        }
        throw new Error(`unexpected list query: ${normalized}`);
      },
    };
    const result = await invokeHandler(routeHandler('get', '/'), {
      db,
      auth: { tenantId: '22222222-2222-4222-8222-222222222222' },
      query: {},
    });
    assert.equal(result.statusCode, 200);
    assert.equal(result.body.leave_types[0].can_delete, false);
    assert.ok(queries.some((sql) => sql.includes('leave_requests_tenant_leave_type_fk')));
  });

  it('maps a last-moment FK race to 409 inside a savepoint', async () => {
    const result = await invokePermanentDelete({
      deleteError: Object.assign(new Error('fk race'), { code: '23503' }),
    });
    assert.equal(result.statusCode, 409);
    assert.equal(result.body.error, 'leave_type_has_history');
    assert.ok(result.queries.some((sql) => sql.startsWith('ROLLBACK TO SAVEPOINT')));
  });

  it('list safety covers every history table and requires exact restrictive composite FKs', () => {
    const source = fs.readFileSync(
      path.join(__dirname, '..', 'src', 'routes', 'leaveTypes.js'),
      'utf8',
    );
    for (const table of [
      'leave_requests',
      'employee_leave_assignments',
      'leave_assignment_monthly_credits',
      'leave_balances',
    ]) {
      assert.match(source, new RegExp(`NOT EXISTS \\(\\s*SELECT 1 FROM anvatrix\\.${table}`));
    }
    assert.match(source, /lt\.key <> 'COMP_OFF'/);
    assert.match(source, /const canDeleteSql = \(deleteSafetyReady\) => deleteSafetyReady \?/);
    assert.match(source, /: 'FALSE'/);
    assert.match(source, /FROM pg_constraint AS fk/);
    assert.match(source, /fk\.confdeltype='r'/);
    assert.match(source, /fk\.confupdtype='a'/);
    assert.match(source, /NOT fk\.condeferrable/);
    assert.match(source, /NOT fk\.condeferred/);
    assert.match(source, /fk\.convalidated/);
    assert.match(source, /fk\.conkey=ARRAY\[/);
    assert.match(source, /fk\.confkey=ARRAY\[/);
    for (const constraint of [
      'leave_requests_tenant_leave_type_fk',
      'leave_balances_tenant_leave_type_fk',
      'ela_tenant_leave_type_fk',
      'lamc_tenant_leave_type_fk',
    ]) {
      assert.match(source, new RegExp(constraint), constraint);
    }
    assert.match(
      source,
      /DELETE FROM anvatrix\.leave_types[\s\S]*WHERE tenant_id=\$1 AND id=\$2 AND \$\{NOT_SYS\}/,
    );
  });
});

describe('payroll COMP_OFF policy validators', () => {
  it('accepts only the canonical active COMP_OFF type contract', () => {
    const canonical = systemTypeRow('COMP_OFF');
    assert.equal(isCanonicalCompoffType(canonical), true);

    const corruptions = {
      is_active: false,
      is_paid: false,
      default_annual_quota: 1,
      default_entitlement_amount: 2,
      is_flexible_off: true,
      accrual_pattern: 'annual',
      accrual_every_n_present_days: 10,
      encashable_on_exit: true,
      is_encashable: true,
      is_compoff: false,
    };
    for (const [field, value] of Object.entries(corruptions)) {
      assert.equal(isCanonicalCompoffType({ ...canonical, [field]: value }), false, field);
    }
    assert.equal(isCanonicalCompoffType(null), false);
  });

  it('accepts only canonical on-earn assignment snapshots', () => {
    const canonical = {
      entitlement_amount: 1,
      accrual_pattern: 'on_earn',
      accrual_every_n_present_days: null,
      is_flexible_off: false,
    };
    assert.equal(isCanonicalCompoffAssignment(canonical), true);
    for (const [field, value] of Object.entries({
      entitlement_amount: 2,
      accrual_pattern: 'annual',
      accrual_every_n_present_days: 10,
      is_flexible_off: true,
    })) {
      assert.equal(
        isCanonicalCompoffAssignment({ ...canonical, [field]: value }),
        false,
        field,
      );
    }
    assert.equal(isCanonicalCompoffAssignment(null), false);
  });
});
