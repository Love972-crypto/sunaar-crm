'use strict';
// Day 176 — the custom-report query builder (pure, DB-free). The security-critical bit is that user
// input (column keys, ops, filter values) can never reach the SQL string except as a catalog lookup or
// a bound parameter.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { catalog, validateDefinition, buildLeadQuery, MAX_ROWS } = require('../src/services/customReportQuery');

test('validateDefinition: rejects unknown column / non-groupable group_by / bad op / bad enum / empty value', () => {
  assert.equal(validateDefinition({ columns: [] }).error, 'no_columns');
  assert.equal(validateDefinition({ columns: ['nope'] }).error, 'invalid_column');
  assert.equal(validateDefinition({ group_by: 'name' }).error, 'invalid_group_by'); // name is not groupable
  assert.equal(validateDefinition({ group_by: 'deal_value' }).error, 'invalid_group_by');
  assert.equal(validateDefinition({ columns: ['name'], filters: [{ column: 'evil', op: 'eq', value: 'x' }] }).error, 'invalid_filter_column');
  assert.equal(validateDefinition({ columns: ['name'], filters: [{ column: 'name', op: 'gte', value: 'x' }] }).error, 'invalid_filter_op'); // text has no gte
  assert.equal(validateDefinition({ columns: ['name'], filters: [{ column: 'lifecycle_stage', op: 'eq', value: 'nope' }] }).error, 'invalid_enum_value');
  assert.equal(validateDefinition({ columns: ['name'], filters: [{ column: 'city', op: 'eq', value: '' }] }).error, 'empty_filter_value');
  assert.deepEqual(validateDefinition({ columns: ['name', 'city'] }).columns, ['name', 'city']);
});

test('validateDefinition: hardened — prototype keys, bad dates, scalar-array, group-mode columns, dedupe', () => {
  // prototype-chain keys must never count as real columns (own-property check)
  assert.equal(validateDefinition({ columns: ['__proto__'] }).error, 'invalid_column');
  assert.equal(validateDefinition({ columns: ['constructor'] }).error, 'invalid_column');
  assert.equal(validateDefinition({ group_by: 'toString' }).error, 'invalid_group_by');
  // a bad date value is a clean validation error, not a Postgres 500
  assert.equal(validateDefinition({ columns: ['name'], filters: [{ column: 'created_at', op: 'gte', value: 'banana' }] }).error, 'invalid_date_value');
  // an array on a scalar op is rejected (only 'in' takes a list)
  assert.equal(validateDefinition({ columns: ['name'], filters: [{ column: 'lifecycle_stage', op: 'eq', value: ['won', 'lost'] }] }).error, 'invalid_filter_value');
  // columns are shape-validated even in group mode (can't store a junk column)
  assert.equal(validateDefinition({ group_by: 'city', columns: ['__bogus__'] }).error, 'invalid_column');
  // duplicate column keys are de-duped
  assert.deepEqual(validateDefinition({ columns: ['name', 'name', 'city'] }).columns, ['name', 'city']);
});

test('buildLeadQuery: column mode — chosen columns, joins, parameterised filters, LIMIT', () => {
  const q = buildLeadQuery(
    {
      columns: ['name', 'agent', 'branch', 'deal_value'],
      filters: [
        { column: 'lifecycle_stage', op: 'in', value: ['won', 'opportunity'] },
        { column: 'city', op: 'contains', value: 'Pune' },
        { column: 'deal_value', op: 'gte', value: '50000' },
      ],
    },
    't1'
  );
  assert.equal(q.error, undefined);
  assert.match(q.sql, /SELECT c\.name AS "name", u\.name AS "agent", b\.name AS "branch", c\.deal_value AS "deal_value"/);
  assert.match(q.sql, /LEFT JOIN anvatrix\.users u ON u\.id = c\.assigned_agent_id AND u\.tenant_id = \$1/);
  assert.match(q.sql, /LEFT JOIN anvatrix\.branches b ON b\.id = c\.branch_id AND b\.tenant_id = \$1/);
  assert.match(q.sql, /c\.lifecycle_stage = ANY\(\$2\)/);
  assert.match(q.sql, /c\.city ILIKE \$3/);
  assert.match(q.sql, /c\.deal_value >= \$4/);
  assert.match(q.sql, new RegExp(`LIMIT ${MAX_ROWS}`));
  assert.deepEqual(q.params, ['t1', ['won', 'opportunity'], '%Pune%', 50000]); // number coerced, others bound
  assert.deepEqual(q.columns.map((c) => c.key), ['name', 'agent', 'branch', 'deal_value']);
});

test('buildLeadQuery: group mode — grouped count + sum(deal_value)', () => {
  const q = buildLeadQuery({ group_by: 'lifecycle_stage' }, 't1');
  assert.match(q.sql, /c\.lifecycle_stage AS grp, count\(\*\)::int AS count, COALESCE\(sum\(c\.deal_value\), 0\) AS total_value/);
  assert.match(q.sql, /GROUP BY c\.lifecycle_stage/);
  assert.match(q.sql, /ORDER BY count DESC/);
  assert.equal(q.grouped, true);
  assert.deepEqual(q.params, ['t1']);
});

test('buildLeadQuery: injection-safe — a crafted column key is rejected, never interpolated into SQL', () => {
  const q = buildLeadQuery({ columns: ['name); DROP TABLE anvatrix.customers;--'] }, 't1');
  assert.equal(q.error, 'invalid_column'); // never reaches the SQL
  const q2 = buildLeadQuery({ columns: ['name'], filters: [{ column: 'c.name=1;--', op: 'eq', value: 'x' }] }, 't1');
  assert.equal(q2.error, 'invalid_filter_column');
});

test('catalog(): serialisable for the frontend, no SQL exprs leak', () => {
  const c = catalog();
  const stage = c.find((x) => x.key === 'lifecycle_stage');
  assert.deepEqual(stage.enumVals, ['lead', 'opportunity', 'customer', 'won', 'lost']);
  assert.deepEqual(stage.ops, ['eq', 'in']);
  assert.ok(c.every((x) => x.expr === undefined)); // the SQL expr is never serialised
  assert.ok(c.find((x) => x.key === 'agent').groupable);
});
