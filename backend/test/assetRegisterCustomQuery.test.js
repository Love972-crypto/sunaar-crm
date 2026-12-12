'use strict';

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const assets = require('../src/services/assets');
const assetsRouter = require('../src/routes/assets');

const TENANT = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0001';
const BRANCH = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbb0002';
const TYPE = 'cccccccc-cccc-4ccc-8ccc-cccccccc0003';
const FIELD = 'dddddddd-dddd-4ddd-8ddd-dddddddd0004';

function registerField(overrides = {}) {
  return {
    id: FIELD,
    stable_field_id: FIELD,
    field_key: 'serial_number',
    label: 'Serial number',
    field_type: 'short_text',
    validation: {},
    visibility: 'manager_admin',
    sort_order: 0,
    show_in_list: true,
    is_filterable: true,
    is_searchable: true,
    is_exportable: true,
    options: [],
    ...overrides,
  };
}

describe('asset register custom query contract', () => {
  it('parses stable-ID filters in array and object-map forms', () => {
    const array = assetsRouter.__assetTest.listSchema.safeParse({
      asset_type_id: TYPE,
      field_filters: JSON.stringify([{
        field_id: FIELD,
        operator: 'contains',
        value: 'ABC',
      }]),
      sort_field_id: FIELD,
      sort_direction: 'desc',
    });
    assert.equal(array.success, true);
    assert.deepEqual(array.data.field_filters, [{
      field_id: FIELD,
      operator: 'contains',
      value: 'ABC',
    }]);

    const map = assetsRouter.__assetTest.listSchema.safeParse({
      asset_type_id: TYPE,
      field_filters: JSON.stringify({
        [FIELD]: { operator: 'equals', value: 'ABC-1' },
      }),
    });
    assert.equal(map.success, true);
    assert.deepEqual(map.data.field_filters, [{
      field_id: FIELD,
      operator: 'equals',
      value: 'ABC-1',
    }]);
  });

  it('rejects malformed filters and custom operations without a selected type', () => {
    assert.equal(assetsRouter.__assetTest.listSchema.safeParse({
      asset_type_id: TYPE,
      field_filters: '{bad json',
    }).success, false);
    assert.equal(assetsRouter.__assetTest.listSchema.safeParse({
      field_filters: JSON.stringify([{ field_id: FIELD, operator: 'is_set' }]),
    }).success, false);
    assert.equal(assetsRouter.__assetTest.listSchema.safeParse({
      sort_field_id: FIELD,
    }).success, false);
    assert.equal(assetsRouter.__assetTest.listSchema.safeParse({
      sort_direction: 'desc',
    }).success, false);
  });

  it('parameterizes custom values and IDs while enforcing manager branch scope', () => {
    const injection = "x%' OR TRUE--";
    const built = assets._registerTest.buildAssetRegisterWhere(
      { tenantId: TENANT, branchId: BRANCH, role: 'manager' },
      {
        asset_type_id: TYPE,
        q: '%_needle',
        field_filters: [{ field_id: FIELD, operator: 'contains', value: injection }],
      },
      [registerField()],
    );
    const sql = built.where.join(' ');
    assert.match(sql, /ar\.branch_id=\$2/);
    assert.match(sql, /fv\.text_value ILIKE \$\d+ ESCAPE/);
    assert.match(sql, /sfv\.stable_field_id=ANY\(\$\d+::uuid\[\]\)/);
    assert.doesNotMatch(sql, /OR TRUE--/);
    assert.doesNotMatch(sql, new RegExp(FIELD));
    assert.ok(built.params.includes(BRANCH));
    assert.ok(built.params.includes(TYPE));
    assert.ok(built.params.includes(FIELD));
    assert.ok(built.params.some((value) => typeof value === 'string' && value.includes('OR TRUE--')));
    assert.ok(built.params.some((value) => value === '%\\%\\_needle%'));
  });

  it('rejects fields not enabled for filtering or list sorting', () => {
    assert.throws(
      () => assets._registerTest.buildAssetRegisterWhere(
        { tenantId: TENANT, role: 'admin' },
        {
          asset_type_id: TYPE,
          field_filters: [{ field_id: FIELD, operator: 'equals', value: 'ABC' }],
        },
        [registerField({ is_filterable: false })],
      ),
      (error) => error.status === 400
        && error.code === 'invalid_custom_field_filter'
        && error.details.code === 'field_not_filterable',
    );
    assert.throws(
      () => assets._registerTest.customSortExpression(
        registerField({ show_in_list: false }), '$2',
      ),
      (error) => error.status === 400
        && error.code === 'invalid_custom_field_sort'
        && error.details.code === 'field_not_in_list',
    );
  });

  it('uses the exact same base predicates for paged rows and count', async () => {
    const calls = [];
    const db = {
      async query(sql, params) {
        calls.push({ sql, params });
        if (sql.includes('SELECT count(*)::int AS total')) return { rows: [{ total: 7 }] };
        return { rows: [{ id: FIELD }] };
      },
    };
    const result = await assets._registerTest.executeAssetRegisterRows(
      db,
      { tenantId: TENANT, role: 'admin' },
      { asset_type_id: TYPE, page: 3, limit: 50 },
      [],
    );
    assert.equal(result.total, 7);
    assert.equal(result.page, 3);
    assert.match(calls[0].sql, /LIMIT \$\d+ OFFSET \$\d+/);
    assert.match(calls[1].sql, /SELECT count\(\*\)::int AS total/);
    assert.deepEqual(calls[1].params, [TENANT, TYPE]);
    assert.deepEqual(calls[0].params.slice(0, 2), calls[1].params);
  });

  it('exports all matching rows without paging clauses', async () => {
    const calls = [];
    const db = {
      async query(sql, params) {
        calls.push({ sql, params });
        return { rows: [] };
      },
    };
    const result = await assets._registerTest.executeAssetRegisterRows(
      db,
      { tenantId: TENANT, role: 'admin' },
      { asset_type_id: TYPE, page: 9, limit: 1 },
      [],
      { all: true },
    );
    assert.equal(result.limit, null);
    assert.equal(calls.length, 1);
    assert.doesNotMatch(calls[0].sql, /\bLIMIT\b|\bOFFSET\b/);
  });
});

describe('asset register CSV and permissions', () => {
  it('guards spreadsheet formulas and escapes CSV quotes', () => {
    assert.equal(assets.csvCell('=2+2'), '"\'=2+2"');
    assert.equal(assets.csvCell('  @SUM(A1)'), '"\'  @SUM(A1)"');
    assert.equal(assets.csvCell('\tformula'), '"\'\tformula"');
    assert.equal(assets.csvCell('hello "team"'), '"hello ""team"""');

    const line = assets._registerTest.assetExportLine({
      asset_code: '=HYPERLINK("bad")',
      asset_type_name: 'Laptop',
      branch_name: 'HQ',
      tracking_mode: 'serialized',
      on_hand_quantity: 1,
      assigned_quantity: 0,
      availability: 1,
      operational_status: 'available',
      updated_at: '2026-07-13T00:00:00.000Z',
      custom_field_values: { [FIELD]: '+cmd' },
    }, [registerField()]);
    assert.match(line, /^"'=HYPERLINK\(""bad""\)"/);
    assert.match(line, /,"'\+cmd"$/);
  });

  it('keeps export admin-only at middleware and service boundaries', async () => {
    await assert.rejects(
      () => assets.prepareAssetExport({}, { tenantId: TENANT, role: 'manager' }, {}),
      (error) => error.status === 403 && error.code === 'forbidden',
    );

    const response = {
      statusCode: null,
      body: null,
      status(code) { this.statusCode = code; return this; },
      json(body) { this.body = body; return this; },
    };
    let nextCalled = false;
    assetsRouter.__assetTest.exportAdminGuard(
      { auth: { role: 'manager' } },
      response,
      () => { nextCalled = true; },
    );
    assert.equal(response.statusCode, 403);
    assert.deepEqual(response.body, { error: 'forbidden' });
    assert.equal(nextCalled, false);
  });

  it('registers the literal export path before the asset ID route', () => {
    const paths = assetsRouter.stack
      .filter((layer) => layer.route)
      .map((layer) => layer.route.path);
    assert.ok(paths.indexOf('/export.csv') >= 0);
    assert.ok(paths.indexOf('/export.csv') < paths.indexOf('/:id'));
  });
});
