'use strict';

// Asset inventory + custody domain service.
//
// Every mutating entry point owns a SAVEPOINT even though callers already run
// inside tenantContext. tenantContext intentionally commits 4xx responses, so a
// domain validation/conflict discovered after the first write must explicitly
// roll back the complete asset operation before the route returns that 4xx.

const OPEN_ASSIGNMENT_STATUSES = Object.freeze([
  'pending_acknowledgement',
  'active',
  'return_pending',
  'replacement_pending',
]);
const REUSABLE_OUTCOMES = new Set(['returned_to_stock']);
const RETURN_OUTCOMES = new Set([
  'returned_to_stock',
  'sent_for_repair',
  'written_off',
  'lost',
  'employee_keeps',
]);
const REQUEST_TYPES = new Set(['return', 'repair', 'incident', 'replacement']);
const ASSET_OPERATIONAL_STATUSES = Object.freeze([
  'available',
  'partially_assigned',
  'fully_assigned',
  'assigned',
  'return_pending',
  'in_repair',
  'lost',
  'written_off',
  'retired',
]);
const ASSIGNMENT_STATUSES = Object.freeze([
  ...OPEN_ASSIGNMENT_STATUSES,
  'closed',
]);
const REQUEST_STATUSES = Object.freeze([
  'pending',
  'approved',
  'rejected',
  'fulfilled',
  'cancelled',
]);

function catalogOption(value) {
  return {
    value,
    label: value.split('_').map((part) =>
      `${part.charAt(0).toUpperCase()}${part.slice(1)}`).join(' '),
  };
}

class AssetDomainError extends Error {
  constructor(status, code, details) {
    super(code);
    this.name = 'AssetDomainError';
    this.status = status;
    this.code = code;
    if (details !== undefined) this.details = details;
  }
}

function domainError(status, code, details) {
  throw new AssetDomainError(status, code, details);
}

function quantity(value, { allowZero = false } = {}) {
  const n = Number(value);
  if (!Number.isFinite(n) || n < 0 || (!allowZero && n === 0) || n > 999999999) {
    domainError(422, 'invalid_quantity');
  }
  const rounded = Math.round(n * 1000) / 1000;
  if (Math.abs(n - rounded) > 1e-9) domainError(422, 'quantity_precision_exceeded');
  return rounded;
}

function money(value) {
  const n = Number(value);
  if (!Number.isFinite(n) || n <= 0 || n > 99999999.99) {
    domainError(422, 'invalid_amount');
  }
  return (Math.round((n + Number.EPSILON) * 100) / 100).toFixed(2);
}

function assertExpectedRevision(actual, expected, code) {
  if (!Number.isInteger(expected) || expected < 1) domainError(400, 'expected_revision_required');
  if (Number(actual) !== expected) {
    domainError(409, code, { expected_revision: expected, current_revision: Number(actual) });
  }
}

function assertRenderedSchemaVersion(input, {
  valuesKey = 'field_values',
  versionKey = 'schema_version_id',
  expected,
  fallback = expected,
  context,
  details = {},
} = {}) {
  const hasValues = Object.prototype.hasOwnProperty.call(input, valuesKey)
    && input[valuesKey] !== undefined;
  const hasVersion = Object.prototype.hasOwnProperty.call(input, versionKey)
    && input[versionKey] !== undefined;
  if (!hasValues && !hasVersion) return fallback;
  if (!hasVersion) {
    domainError(400, 'schema_version_id_required', {
      field: versionKey,
      values_field: valuesKey,
    });
  }
  const supplied = input[versionKey];
  if (supplied !== expected) {
    const conflict = {
      ...details,
      schema_version_id: supplied,
      expected_schema_version_id: expected,
      current_schema_version_id: expected,
    };
    if (context) conflict.schema_context = context;
    domainError(409, 'schema_version_conflict', conflict);
  }
  return supplied;
}

function assignmentStatusAfterIssue(acknowledgementPolicy) {
  return acknowledgementPolicy === 'required' ? 'pending_acknowledgement' : 'active';
}

function acknowledgementStateAfterIssue(acknowledgementPolicy) {
  return acknowledgementPolicy === 'required' ? 'pending' : 'not_required';
}

function operationalStatus(trackingMode, onHand, current, hasOpenAssignment = false) {
  if (['in_repair', 'lost', 'written_off', 'retired'].includes(current)) return current;
  if (trackingMode === 'serialized') {
    if (onHand >= 1) return 'available';
    return hasOpenAssignment ? 'assigned' : 'fully_assigned';
  }
  if (onHand <= 0) return 'fully_assigned';
  return hasOpenAssignment ? 'partially_assigned' : 'available';
}

function lifecycleScopeForRequest(requestType) {
  return requestType === 'incident' || requestType === 'replacement'
    ? 'incident_replacement'
    : 'return_inspection';
}

function recoveryApprovalMode(role, currentStatus, decision, overrideReason) {
  if (decision !== 'approve' || currentStatus === 'acknowledged') return false;
  if (role !== 'super_admin') domainError(409, 'employee_acknowledgement_required');
  if (!overrideReason) domainError(422, 'override_reason_required');
  return true;
}

function assertWaiverReason(outcome, reason) {
  if (outcome === 'employee_keeps'
      && (typeof reason !== 'string' || reason.trim().length < 2)) {
    domainError(422, 'waiver_reason_required');
  }
}

async function withSavepoint(db, name, fn) {
  const safe = String(name).replace(/[^a-z0-9_]/gi, '_').slice(0, 48);
  await db.query(`SAVEPOINT ${safe}`);
  try {
    const value = await fn();
    await db.query(`RELEASE SAVEPOINT ${safe}`);
    return value;
  } catch (error) {
    await db.query(`ROLLBACK TO SAVEPOINT ${safe}`).catch(() => {});
    throw error;
  }
}

async function tablesReady(db) {
  const { rows } = await db.query(
    `SELECT to_regclass('anvatrix.asset_records') AS records,
            to_regclass('anvatrix.asset_assignments') AS assignments,
            to_regclass('anvatrix.asset_events') AS events`,
  );
  return !!(rows[0] && rows[0].records && rows[0].assignments && rows[0].events);
}

function requireTables(ready) {
  if (!ready) domainError(503, 'not_migrated');
}

function schemaService() {
  // Lazy on purpose: assetSchemas.js can deploy independently, while every route
  // still returns a controlled rollout error before the migration/service lands.
  try {
    // eslint-disable-next-line global-require
    return require('./assetSchemas');
  } catch (error) {
    if (error && error.code === 'MODULE_NOT_FOUND' && /assetSchemas/.test(error.message)) {
      domainError(503, 'asset_schema_service_unavailable');
    }
    throw error;
  }
}

async function validateValues(db, options) {
  if (options.values === undefined) return [];
  const service = schemaService();
  try {
    return await service.validateRuntimeValues(db, options);
  } catch (error) {
    if (error instanceof AssetDomainError) throw error;
    if (error && Number.isInteger(error.status) && error.code) {
      throw new AssetDomainError(error.status, error.code, error.details);
    }
    throw error;
  }
}

async function persistValues(db, options) {
  if (!options.values) return;
  if (options.values.length === 0 && !options.values.clearFieldIds?.length) return;
  const service = schemaService();
  try {
    await service.persistRuntimeValues(db, options);
  } catch (error) {
    if (error instanceof AssetDomainError) throw error;
    if (error && Number.isInteger(error.status) && error.code) {
      throw new AssetDomainError(error.status, error.code, error.details);
    }
    if (error && error.code === '23505') {
      domainError(409, 'custom_value_not_unique');
    }
    throw error;
  }
}

async function readValues(db, options) {
  const service = schemaService();
  if (typeof service.getRuntimeValues !== 'function') return [];
  try {
    return await service.getRuntimeValues(db, options);
  } catch (error) {
    if (error && Number.isInteger(error.status) && error.code) {
      throw new AssetDomainError(error.status, error.code, error.details);
    }
    throw error;
  }
}

async function readFrozenSchema(db, {
  tenantId, schemaVersionId, actorRole, scope, inputOnly = false,
}) {
  const service = schemaService();
  if (typeof service.getSchemaByVersion !== 'function') {
    domainError(503, 'asset_schema_service_unavailable');
  }
  try {
    return await service.getSchemaByVersion(
      db, tenantId, schemaVersionId, actorRole, { scope, inputOnly },
    );
  } catch (error) {
    if (error && Number.isInteger(error.status) && error.code) {
      throw new AssetDomainError(error.status, error.code, error.details);
    }
    throw error;
  }
}

async function writeAssetEvent(db, auth, {
  assetId = null,
  assignmentId = null,
  requestId = null,
  recoveryId = null,
  eventType,
  payload = {},
}) {
  // eslint-disable-next-line global-require
  const { safeAssetEventPayload } = require('./assetEventPayload');
  const safePayload = safeAssetEventPayload(payload);
  const { rows } = await db.query(
    `INSERT INTO anvatrix.asset_events
       (tenant_id, asset_record_id, assignment_id, request_id, recovery_id,
        event_type, actor_user_id, payload)
     VALUES ($1,$2,$3,$4,$5,$6,$7,$8::jsonb)
     RETURNING id, created_at`,
    [auth.tenantId, assetId, assignmentId, requestId, recoveryId,
      eventType, auth.userId || null, JSON.stringify(safePayload)],
  );
  return rows[0];
}

async function writeStockMovement(db, auth, {
  assetId,
  assignmentId = null,
  movementType,
  quantityDelta,
  balanceAfter,
  reason = null,
  relatedAssetId = null,
}) {
  const { rows } = await db.query(
    `INSERT INTO anvatrix.asset_stock_movements
       (tenant_id, asset_record_id, assignment_id, movement_type, quantity_delta,
        balance_after, reason, related_asset_record_id, actor_user_id)
     VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9)
     RETURNING id, created_at`,
    [auth.tenantId, assetId, assignmentId, movementType, quantityDelta,
      balanceAfter, reason, relatedAssetId, auth.userId || null],
  );
  return rows[0];
}

async function loadEmployee(db, auth, employeeId, { lock = false } = {}) {
  const { rows } = await db.query(
    `SELECT u.id, u.name,
            COALESCE(NULLIF(btrim(u.emp_code),''),
              'EMP-' || upper(left(replace(u.id::text,'-',''),8))) AS emp_code,
            u.branch_id, b.name AS branch_name
       FROM anvatrix.users u
       LEFT JOIN anvatrix.branches b
         ON b.tenant_id=u.tenant_id AND b.id=u.branch_id
      WHERE u.tenant_id=$1 AND u.id=$2
      ${lock ? 'FOR UPDATE OF u' : ''}`,
    [auth.tenantId, employeeId],
  );
  if (!rows[0]) domainError(404, 'employee_not_found');
  return rows[0];
}

async function ensureBranch(db, auth, branchId) {
  if (!branchId) return;
  const { rows } = await db.query(
    'SELECT 1 FROM anvatrix.branches WHERE tenant_id=$1 AND id=$2',
    [auth.tenantId, branchId],
  );
  if (!rows.length) domainError(404, 'branch_not_found');
}

const ASSET_SELECT = `ar.id, ar.tenant_id, ar.asset_type_id, ar.schema_version_id,
  ar.asset_code, ar.branch_id, ar.location, ar.operational_status, ar.revision,
  ar.on_hand_quantity, ar.created_at, ar.updated_at, ar.retired_at,
  at.name AS asset_type_name, at.type_code, at.tracking_mode, at.return_policy,
  at.acknowledgement_policy, at.current_published_version_id,
  b.name AS branch_name`;

const REGISTER_FILTER_OPERATORS = Object.freeze([
  'equals', 'not_equals', 'contains', 'greater_than', 'greater_than_or_equal',
  'less_than', 'less_than_or_equal', 'is_set', 'is_not_set', 'any_of',
]);
const REGISTER_SORTABLE_TYPES = new Set([
  'short_text', 'long_text', 'integer', 'decimal', 'currency_inr', 'boolean',
  'date', 'datetime', 'single_select',
]);

function registerColumn(field) {
  return {
    field_id: field.stable_field_id,
    field_key: field.field_key,
    label: field.label,
    field_type: field.field_type,
    sort_order: Number(field.sort_order),
    show_in_list: field.show_in_list === true,
    is_filterable: field.is_filterable === true,
    is_searchable: field.is_searchable === true,
    is_exportable: field.is_exportable === true,
    options: (field.options || []).filter((option) => option.is_active).map((option) => ({
      id: option.stable_option_id,
      label: option.label,
      sort_order: Number(option.sort_order),
    })),
  };
}

async function loadRegisterFieldContext(db, auth, assetTypeId) {
  if (!assetTypeId) return { type: null, fields: [] };
  const typeResult = await db.query(
    `SELECT id, name, current_published_version_id
       FROM anvatrix.asset_types
      WHERE tenant_id=$1 AND id=$2`,
    [auth.tenantId, assetTypeId],
  );
  const type = typeResult.rows[0];
  if (!type) domainError(404, 'asset_type_not_found');
  if (!type.current_published_version_id) return { type, fields: [] };
  const params = [auth.tenantId, type.current_published_version_id];
  const visibility = auth.role === 'manager'
    ? "AND fd.visibility <> 'admin_only'" : '';
  const { rows } = await db.query(
    `SELECT fd.id, fd.stable_field_id, fd.field_key, fd.label, fd.field_type,
            fd.validation, fd.visibility, fd.sort_order, fd.show_in_list,
            fd.is_filterable, fd.is_searchable, fd.is_exportable
       FROM anvatrix.asset_field_definitions fd
      WHERE fd.tenant_id=$1 AND fd.schema_version_id=$2
        AND fd.scope='asset_details' AND fd.is_active=TRUE ${visibility}
      ORDER BY fd.sort_order, fd.field_key, fd.id`,
    params,
  );
  if (!rows.length) return { type, fields: [] };
  const definitionIds = rows.map((field) => field.id);
  const options = await db.query(
    `SELECT field_definition_id, stable_option_id, label, sort_order, is_active
       FROM anvatrix.asset_field_options
      WHERE tenant_id=$1 AND field_definition_id=ANY($2::uuid[])
      ORDER BY field_definition_id, sort_order, id`,
    [auth.tenantId, definitionIds],
  );
  const byDefinition = new Map();
  for (const option of options.rows) {
    if (!byDefinition.has(option.field_definition_id)) {
      byDefinition.set(option.field_definition_id, []);
    }
    byDefinition.get(option.field_definition_id).push(option);
  }
  return {
    type,
    fields: rows.map((field) => ({
      ...field,
      validation: field.validation || {},
      options: byDefinition.get(field.id) || [],
    })),
  };
}

function escapeLike(value) {
  return String(value).replace(/[\\%_]/g, (match) => `\\${match}`);
}

function appendDateRange(where, params, {
  column,
  exact,
  from,
  to,
  timestamp = false,
}) {
  if (exact) {
    params.push(exact);
    const placeholder = `$${params.length}`;
    if (timestamp) {
      where.push(`${column} >= ${placeholder}::date`);
      where.push(`${column} < (${placeholder}::date + INTERVAL '1 day')`);
    } else {
      where.push(`${column} = ${placeholder}::date`);
    }
    return;
  }
  if (from) {
    params.push(from);
    where.push(`${column} >= $${params.length}::date`);
  }
  if (to) {
    params.push(to);
    where.push(timestamp
      ? `${column} < ($${params.length}::date + INTERVAL '1 day')`
      : `${column} <= $${params.length}::date`);
  }
}

function fieldFilterError(fieldId, code) {
  domainError(400, 'invalid_custom_field_filter', { field_id: fieldId, code });
}

function normalizeRegisterFilter(field, filter) {
  const operator = filter.operator;
  if (!REGISTER_FILTER_OPERATORS.includes(operator)) {
    fieldFilterError(field.stable_field_id, 'operator_not_supported');
  }
  if (operator === 'is_set' || operator === 'is_not_set') return { operator };
  if (filter.value === undefined || filter.value === null || filter.value === '') {
    fieldFilterError(field.stable_field_id, 'value_required');
  }
  const type = field.field_type;
  if (operator === 'contains') {
    if (['short_text', 'long_text'].includes(type)) {
      const value = String(filter.value).trim();
      if (!value || value.length > 500) fieldFilterError(field.stable_field_id, 'invalid_value');
      return { operator, value };
    }
    if (type !== 'multi_select') fieldFilterError(field.stable_field_id, 'operator_not_supported');
  }
  if (operator === 'any_of' || (operator === 'contains' && type === 'multi_select')) {
    if (!['single_select', 'multi_select'].includes(type) || !Array.isArray(filter.value)
        || filter.value.length === 0 || filter.value.length > 100) {
      fieldFilterError(field.stable_field_id, 'invalid_value');
    }
    const active = new Set((field.options || [])
      .filter((option) => option.is_active).map((option) => option.stable_option_id));
    const values = [...new Set(filter.value.map(String))];
    if (values.some((value) => !active.has(value))) {
      fieldFilterError(field.stable_field_id, 'invalid_option');
    }
    return { operator: 'any_of', value: values };
  }
  if (['greater_than', 'greater_than_or_equal', 'less_than', 'less_than_or_equal']
    .includes(operator)
      && !['integer', 'decimal', 'currency_inr', 'date', 'datetime'].includes(type)) {
    fieldFilterError(field.stable_field_id, 'operator_not_supported');
  }
  if (['image', 'private_document', 'multi_select'].includes(type)) {
    fieldFilterError(field.stable_field_id, 'operator_not_supported');
  }
  const schemas = schemaService();
  const checked = schemas.normalizeFieldValue(field, filter.value, { mode: 'admin' });
  if (!checked.ok) fieldFilterError(field.stable_field_id, checked.code || 'invalid_value');
  return { operator, value: checked.value, slot: checked.slot };
}

function filterComparisonSql(field, normalized, valuePlaceholder) {
  const operatorSql = {
    equals: '=',
    not_equals: '<>',
    greater_than: '>',
    greater_than_or_equal: '>=',
    less_than: '<',
    less_than_or_equal: '<=',
  }[normalized.operator];
  if (normalized.operator === 'contains' && ['short_text', 'long_text'].includes(field.field_type)) {
    return `fv.text_value ILIKE ${valuePlaceholder} ESCAPE '\\'`;
  }
  if (normalized.operator === 'any_of') {
    return `fv.option_value_ids && ${valuePlaceholder}::uuid[]`;
  }
  if (field.field_type === 'single_select') {
    const contains = `fv.option_value_ids @> ${valuePlaceholder}::uuid[]`;
    return normalized.operator === 'not_equals' ? `NOT (${contains})` : contains;
  }
  const column = {
    short_text: 'fv.text_value',
    long_text: 'fv.text_value',
    integer: 'fv.numeric_value',
    decimal: 'fv.numeric_value',
    currency_inr: 'fv.numeric_value',
    boolean: 'fv.boolean_value',
    date: 'fv.date_value',
    datetime: 'fv.timestamp_value',
  }[field.field_type];
  if (!column || !operatorSql) fieldFilterError(field.stable_field_id, 'operator_not_supported');
  if (['short_text', 'long_text'].includes(field.field_type)
      && ['equals', 'not_equals'].includes(normalized.operator)) {
    return `lower(${column}) ${operatorSql} lower(${valuePlaceholder})`;
  }
  const cast = field.field_type === 'date' ? '::date'
    : (field.field_type === 'datetime' ? '::timestamptz' : '');
  return `${column} ${operatorSql} ${valuePlaceholder}${cast}`;
}

function buildAssetRegisterWhere(auth, query, fields) {
  const params = [auth.tenantId];
  const where = ['ar.tenant_id=$1'];
  if (auth.role === 'manager') {
    if (!auth.branchId) where.push('FALSE');
    else {
      params.push(auth.branchId);
      where.push(`ar.branch_id=$${params.length}`);
    }
  } else if (query.branch_id) {
    params.push(query.branch_id);
    where.push(`ar.branch_id=$${params.length}`);
  }
  if (query.asset_type_id) {
    params.push(query.asset_type_id);
    where.push(`ar.asset_type_id=$${params.length}`);
  }
  if (query.tracking_mode) {
    params.push(query.tracking_mode);
    where.push(`at.tracking_mode=$${params.length}`);
  }
  if (query.available_only) {
    where.push('ar.on_hand_quantity > 0');
    where.push("ar.operational_status IN ('available','partially_assigned')");
  }
  if (query.operational_status) {
    params.push(query.operational_status);
    where.push(`ar.operational_status=$${params.length}`);
  }
  appendDateRange(where, params, {
    column: 'ar.updated_at',
    exact: query.updated_on,
    from: query.updated_from,
    to: query.updated_to,
    timestamp: true,
  });
  const fieldMap = new Map(fields.map((field) => [field.stable_field_id, field]));
  for (const filter of query.field_filters || []) {
    const field = fieldMap.get(filter.field_id);
    if (!field || !field.is_filterable) fieldFilterError(filter.field_id, 'field_not_filterable');
    const normalized = normalizeRegisterFilter(field, filter);
    params.push(field.stable_field_id);
    const fieldPlaceholder = `$${params.length}`;
    if (normalized.operator === 'is_set' || normalized.operator === 'is_not_set') {
      const exists = `EXISTS (SELECT 1 FROM anvatrix.asset_field_values fv
        WHERE fv.tenant_id=ar.tenant_id AND fv.asset_record_id=ar.id
          AND fv.stable_field_id=${fieldPlaceholder})`;
      where.push(normalized.operator === 'is_not_set' ? `NOT (${exists})` : exists);
      continue;
    }
    let value = normalized.value;
    if (normalized.operator === 'contains' && ['short_text', 'long_text'].includes(field.field_type)) {
      value = `%${escapeLike(value)}%`;
    } else if (field.field_type === 'single_select') {
      value = Array.isArray(value) ? value : [value];
    }
    params.push(value);
    const comparison = filterComparisonSql(field, normalized, `$${params.length}`);
    where.push(`EXISTS (SELECT 1 FROM anvatrix.asset_field_values fv
      WHERE fv.tenant_id=ar.tenant_id AND fv.asset_record_id=ar.id
        AND fv.stable_field_id=${fieldPlaceholder} AND ${comparison})`);
  }
  if (query.q) {
    params.push(`%${escapeLike(query.q)}%`);
    const q = `$${params.length}`;
    const search = [
      `ar.asset_code ILIKE ${q} ESCAPE '\\'`,
      `at.name ILIKE ${q} ESCAPE '\\'`,
      `COALESCE(b.name,'') ILIKE ${q} ESCAPE '\\'`,
      `COALESCE(ar.location,'') ILIKE ${q} ESCAPE '\\'`,
    ];
    const searchableIds = fields.filter((field) => field.is_searchable)
      .map((field) => field.stable_field_id);
    if (searchableIds.length) {
      params.push(searchableIds);
      const ids = `$${params.length}`;
      search.push(`EXISTS (
        SELECT 1 FROM anvatrix.asset_field_values sfv
         WHERE sfv.tenant_id=ar.tenant_id AND sfv.asset_record_id=ar.id
           AND sfv.stable_field_id=ANY(${ids}::uuid[])
           AND (
             concat_ws(' ', sfv.text_value, sfv.numeric_value::text,
               CASE WHEN sfv.boolean_value IS TRUE THEN 'Yes true'
                    WHEN sfv.boolean_value IS FALSE THEN 'No false' END,
               sfv.date_value::text, sfv.timestamp_value::text) ILIKE ${q} ESCAPE '\\'
             OR EXISTS (
               SELECT 1 FROM anvatrix.asset_field_options sfo
                WHERE sfo.tenant_id=sfv.tenant_id
                  AND sfo.field_definition_id=sfv.field_definition_id
                  AND sfo.stable_option_id=ANY(sfv.option_value_ids)
                  AND sfo.label ILIKE ${q} ESCAPE '\\'
             )
           )
      )`);
    }
    where.push(`(${search.join(' OR ')})`);
  }
  return { params, where };
}

function customSortExpression(field, placeholder) {
  if (!field || !field.show_in_list || !REGISTER_SORTABLE_TYPES.has(field.field_type)) {
    domainError(400, 'invalid_custom_field_sort', {
      field_id: field?.stable_field_id || null,
      code: field && !field.show_in_list ? 'field_not_in_list' : 'field_not_sortable',
    });
  }
  if (field.field_type === 'single_select') {
    return `(SELECT min(so.label)
      FROM anvatrix.asset_field_values sv
      JOIN anvatrix.asset_field_options so
        ON so.tenant_id=sv.tenant_id AND so.field_definition_id=sv.field_definition_id
       AND so.stable_option_id=ANY(sv.option_value_ids)
     WHERE sv.tenant_id=ar.tenant_id AND sv.asset_record_id=ar.id
       AND sv.stable_field_id=${placeholder})`;
  }
  const column = {
    short_text: 'sv.text_value',
    long_text: 'sv.text_value',
    integer: 'sv.numeric_value',
    decimal: 'sv.numeric_value',
    currency_inr: 'sv.numeric_value',
    boolean: 'sv.boolean_value',
    date: 'sv.date_value',
    datetime: 'sv.timestamp_value',
  }[field.field_type];
  return `(SELECT ${column} FROM anvatrix.asset_field_values sv
    WHERE sv.tenant_id=ar.tenant_id AND sv.asset_record_id=ar.id
      AND sv.stable_field_id=${placeholder} LIMIT 1)`;
}

const ASSET_REGISTER_FROM = `FROM anvatrix.asset_records ar
  JOIN anvatrix.asset_types at ON at.tenant_id=ar.tenant_id AND at.id=ar.asset_type_id
  LEFT JOIN anvatrix.branches b ON b.tenant_id=ar.tenant_id AND b.id=ar.branch_id`;

async function fetchAsset(db, auth, assetId, {
  lock = false,
  lockType = false,
  managerScope = true,
} = {}) {
  const params = [auth.tenantId, assetId];
  let scope = '';
  if (managerScope && auth.role === 'manager') {
    if (!auth.branchId) return null;
    params.push(auth.branchId);
    scope = `AND ar.branch_id=$${params.length}`;
  }
  const { rows } = await db.query(
    `SELECT ${ASSET_SELECT}
       FROM anvatrix.asset_records ar
       JOIN anvatrix.asset_types at
         ON at.tenant_id=ar.tenant_id AND at.id=ar.asset_type_id
       LEFT JOIN anvatrix.branches b
         ON b.tenant_id=ar.tenant_id AND b.id=ar.branch_id
      WHERE ar.tenant_id=$1 AND ar.id=$2 ${scope}
      ${lock ? `FOR UPDATE OF ar${lockType ? ', at' : ''}` : ''}`,
    params,
  );
  return rows[0] || null;
}

async function fetchAssignment(db, auth, assignmentId, {
  lock = false,
  lockAsset = true,
  ownOnly = false,
  managerScope = true,
} = {}) {
  const params = [auth.tenantId, assignmentId];
  const where = ['aa.tenant_id=$1', 'aa.id=$2'];
  if (ownOnly) {
    params.push(auth.userId);
    where.push(`aa.employee_id=$${params.length}`);
  } else if (managerScope && auth.role === 'manager') {
    if (!auth.branchId) return null;
    params.push(auth.branchId);
    where.push(`aa.branch_id=$${params.length}`);
  }
  const { rows } = await db.query(
    `SELECT aa.*, ar.asset_code, ar.asset_type_id, ar.schema_version_id AS asset_schema_version_id,
            ar.revision AS asset_revision, ar.on_hand_quantity, ar.operational_status,
            at.name AS asset_type_name, at.tracking_mode, at.return_policy,
            at.acknowledgement_policy, at.current_published_version_id
       FROM anvatrix.asset_assignments aa
       JOIN anvatrix.asset_records ar
         ON ar.tenant_id=aa.tenant_id AND ar.id=aa.asset_record_id
       JOIN anvatrix.asset_types at
         ON at.tenant_id=ar.tenant_id AND at.id=ar.asset_type_id
      WHERE ${where.join(' AND ')}
      ${lock ? `FOR UPDATE OF aa${lockAsset ? ', ar' : ''}` : ''}`,
    params,
  );
  return rows[0] || null;
}

function formatRegisterFieldValue(value, field, optionLabels, attachmentNames) {
  switch (field.field_type) {
    case 'short_text':
    case 'long_text': return value.text_value;
    case 'integer': return value.numeric_value == null ? null : Number(value.numeric_value);
    case 'decimal': return value.numeric_value;
    case 'currency_inr': return value.numeric_value == null ? null
      : schemaService().formatRuntimeValue({
        field_type: 'currency_inr',
        numeric_value: value.numeric_value,
      });
    case 'boolean': return value.boolean_value;
    case 'date': return value.date_value;
    case 'datetime': return value.timestamp_value;
    case 'single_select': {
      const id = value.option_value_ids?.[0];
      return id ? (optionLabels.get(`${field.stable_field_id}:${id}`) || 'Retired option') : null;
    }
    case 'multi_select': return (value.option_value_ids || []).map((id) =>
      optionLabels.get(`${field.stable_field_id}:${id}`) || 'Retired option');
    case 'image':
    case 'private_document': return (value.json_value || []).map((id) =>
      attachmentNames.get(id) || 'Private file');
    default: return null;
  }
}

async function attachRegisterCustomValues(db, tenantId, rows, fields) {
  const fieldIds = fields.map((field) => field.stable_field_id);
  for (const row of rows) {
    row.custom_field_values = Object.fromEntries(fieldIds.map((id) => [id, null]));
  }
  if (!rows.length || !fieldIds.length) return rows;
  const assetIds = rows.map((row) => row.id);
  const values = await db.query(
    `SELECT asset_record_id, stable_field_id, text_value, numeric_value,
            boolean_value, date_value, timestamp_value, option_value_ids, json_value
       FROM anvatrix.asset_field_values
      WHERE tenant_id=$1 AND asset_record_id=ANY($2::uuid[])
        AND stable_field_id=ANY($3::uuid[])`,
    [tenantId, assetIds, fieldIds],
  );
  const attachmentIds = [...new Set(values.rows.flatMap((value) =>
    Array.isArray(value.json_value) ? value.json_value : []))];
  let attachmentNames = new Map();
  if (attachmentIds.length) {
    const attachments = await db.query(
      `SELECT id, file_name FROM anvatrix.asset_attachments
        WHERE tenant_id=$1 AND id=ANY($2::uuid[]) AND status='confirmed'`,
      [tenantId, attachmentIds],
    );
    attachmentNames = new Map(attachments.rows.map((item) => [item.id, item.file_name]));
  }
  const optionLabels = new Map();
  for (const field of fields) {
    for (const option of field.options || []) {
      optionLabels.set(`${field.stable_field_id}:${option.stable_option_id}`, option.label);
    }
  }
  const rowMap = new Map(rows.map((row) => [row.id, row]));
  const fieldMap = new Map(fields.map((field) => [field.stable_field_id, field]));
  for (const value of values.rows) {
    const row = rowMap.get(value.asset_record_id);
    const field = fieldMap.get(value.stable_field_id);
    if (!row || !field) continue;
    row.custom_field_values[field.stable_field_id] = formatRegisterFieldValue(
      value, field, optionLabels, attachmentNames,
    );
  }
  return rows;
}

async function executeAssetRegisterRows(db, auth, query, fields, { all = false } = {}) {
  const page = query.page || 1;
  const limit = query.limit || 50;
  const base = buildAssetRegisterWhere(auth, query, fields);
  const listParams = [...base.params];
  let orderBy = 'ar.updated_at DESC, ar.id DESC';
  if (query.sort_field_id) {
    const field = fields.find((candidate) => candidate.stable_field_id === query.sort_field_id);
    if (!field) {
      domainError(400, 'invalid_custom_field_sort', {
        field_id: query.sort_field_id,
        code: 'unknown_or_hidden_field',
      });
    }
    listParams.push(field.stable_field_id);
    const expression = customSortExpression(field, `$${listParams.length}`);
    const direction = query.sort_direction === 'desc' ? 'DESC' : 'ASC';
    orderBy = `${expression} ${direction} NULLS LAST, ar.updated_at DESC, ar.id DESC`;
  }
  listParams.push(OPEN_ASSIGNMENT_STATUSES);
  const openStatuses = `$${listParams.length}`;
  let paging = '';
  if (!all) {
    listParams.push(limit, (page - 1) * limit);
    paging = `LIMIT $${listParams.length - 1} OFFSET $${listParams.length}`;
  }
  const listQuery = db.query(
    `SELECT ${ASSET_SELECT},
            COALESCE(open_assign.assigned_quantity,0) AS assigned_quantity,
            GREATEST(ar.on_hand_quantity,0) AS availability
       ${ASSET_REGISTER_FROM}
       LEFT JOIN LATERAL (
         SELECT COALESCE(sum(aa.quantity),0) AS assigned_quantity
           FROM anvatrix.asset_assignments aa
          WHERE aa.tenant_id=ar.tenant_id AND aa.asset_record_id=ar.id
            AND aa.status=ANY(${openStatuses}::text[])
       ) open_assign ON TRUE
      WHERE ${base.where.join(' AND ')}
      ORDER BY ${orderBy}
      ${paging}`,
    listParams,
  );
  if (all) return { rows: (await listQuery).rows, page: 1, limit: null, total: null };
  const [list, count] = await Promise.all([
    listQuery,
    db.query(
      `SELECT count(*)::int AS total ${ASSET_REGISTER_FROM}
        WHERE ${base.where.join(' AND ')}`,
      base.params,
    ),
  ]);
  return {
    rows: list.rows,
    page,
    limit,
    total: Number(count.rows[0]?.total || 0),
  };
}

async function listAssets(db, auth, query) {
  const context = await loadRegisterFieldContext(db, auth, query.asset_type_id);
  // Return the union required by the chooser: list fields start visible while
  // filter-only fields start hidden but can be promoted to atomic columns.
  const displayFields = context.fields.filter(
    (field) => field.show_in_list || field.is_filterable,
  );
  const result = await executeAssetRegisterRows(db, auth, query, context.fields);
  await attachRegisterCustomValues(db, auth.tenantId, result.rows, displayFields);
  return {
    data: result.rows,
    page: result.page,
    limit: result.limit,
    total: result.total,
    custom_columns: displayFields.map(registerColumn),
  };
}

/**
 * Complete filter catalogues for the caller's visible asset surface. These are
 * intentionally independent of the current 50-row page: a value present only
 * on page 51 must still be available from the desktop header and compact FAB.
 */
async function assetFilterOptions(db, auth, surface) {
  const params = [auth.tenantId];
  let from;
  let branchColumn;
  let employeeColumn = null;
  let typeSelect = true;

  if (surface === 'register') {
    from = `FROM anvatrix.asset_records ar
      JOIN anvatrix.asset_types at
        ON at.tenant_id=ar.tenant_id AND at.id=ar.asset_type_id`;
    branchColumn = 'ar.branch_id';
  } else if (surface === 'assignments') {
    from = `FROM anvatrix.asset_assignments aa
      JOIN anvatrix.asset_records ar
        ON ar.tenant_id=aa.tenant_id AND ar.id=aa.asset_record_id
      JOIN anvatrix.asset_types at
        ON at.tenant_id=ar.tenant_id AND at.id=ar.asset_type_id`;
    branchColumn = 'aa.branch_id';
    employeeColumn = 'aa.employee_id';
  } else if (surface === 'requests') {
    from = `FROM anvatrix.asset_requests rq
      LEFT JOIN anvatrix.asset_records ar
        ON ar.tenant_id=rq.tenant_id AND ar.id=rq.asset_record_id`;
    branchColumn = 'rq.branch_id';
    employeeColumn = 'rq.employee_id';
    typeSelect = false;
  } else {
    domainError(400, 'invalid_asset_filter_surface');
  }

  const tenantColumn = surface === 'register' ? 'ar.tenant_id'
    : (surface === 'assignments' ? 'aa.tenant_id' : 'rq.tenant_id');
  const where = [`${tenantColumn}=$1`];
  if (auth.role === 'manager') {
    if (!auth.branchId) where.push('FALSE');
    else {
      params.push(auth.branchId);
      where.push(`${branchColumn}=$${params.length}`);
    }
  } else if (employeeColumn && !['super_admin', 'admin'].includes(auth.role)) {
    params.push(auth.userId);
    where.push(`${employeeColumn}=$${params.length}`);
  }

  const queries = [
    db.query(
      `SELECT b.id, b.name
         ${from}
         JOIN anvatrix.branches b
           ON b.tenant_id=${tenantColumn} AND b.id=${branchColumn}
        WHERE ${where.join(' AND ')}
        GROUP BY b.id, b.name
        ORDER BY lower(b.name), b.id`,
      params,
    ),
  ];
  if (typeSelect) {
    queries.push(db.query(
      `SELECT at.id, at.name
         ${from}
        WHERE ${where.join(' AND ')}
        GROUP BY at.id, at.name
        ORDER BY lower(at.name), at.id`,
      params,
    ));
  }
  const [branches, assetTypes] = await Promise.all(queries);
  const common = {
    branches: branches.rows.map((row) => ({ id: row.id, name: row.name })),
  };
  if (surface === 'register') {
    return {
      asset_types: assetTypes.rows.map((row) => ({ id: row.id, name: row.name })),
      ...common,
      tracking_modes: ['serialized', 'quantity'].map(catalogOption),
      operational_statuses: ASSET_OPERATIONAL_STATUSES.map(catalogOption),
    };
  }
  if (surface === 'assignments') {
    return {
      asset_types: assetTypes.rows.map((row) => ({ id: row.id, name: row.name })),
      ...common,
      statuses: ASSIGNMENT_STATUSES.map(catalogOption),
    };
  }
  return {
    ...common,
    request_types: [...REQUEST_TYPES].map(catalogOption),
    statuses: REQUEST_STATUSES.map(catalogOption),
  };
}

function csvCell(value) {
  let text = Array.isArray(value) ? value.join('; ') : String(value ?? '');
  if (/^[\t\r\n]/.test(text) || /^\s*[=+\-@]/.test(text)) text = `'${text}`;
  return `"${text.replace(/"/g, '""')}"`;
}

function assetExportLine(row, fields) {
  const fixed = [
    row.asset_code,
    row.asset_type_name,
    row.branch_name || '',
    row.tracking_mode,
    row.on_hand_quantity,
    row.assigned_quantity,
    row.availability,
    row.operational_status,
    row.updated_at instanceof Date ? row.updated_at.toISOString() : row.updated_at,
  ];
  const custom = fields.map((field) => row.custom_field_values?.[field.stable_field_id]);
  return [...fixed, ...custom].map(csvCell).join(',');
}

async function prepareAssetExport(db, auth, query) {
  if (!['super_admin', 'admin'].includes(auth.role)) domainError(403, 'forbidden');
  const context = await loadRegisterFieldContext(db, auth, query.asset_type_id);
  const fields = context.fields.filter((field) => field.is_exportable);
  const result = await executeAssetRegisterRows(db, auth, query, context.fields, { all: true });
  await attachRegisterCustomValues(db, auth.tenantId, result.rows, fields);
  const headers = [
    'Asset code', 'Asset type', 'Branch', 'Tracking mode', 'On-hand',
    'Assigned quantity', 'Availability', 'Operational status', 'Updated on',
    ...fields.map((field) => field.label),
  ];
  return {
    header: headers.map(csvCell).join(','),
    rows: result.rows,
    fields,
    line: (row) => assetExportLine(row, fields),
  };
}

async function assetMetrics(db, auth, query = {}) {
  const requestedOwn = query.own_only === true;
  const ownOnly = auth.role === 'user'
    || (requestedOwn && ['admin', 'manager'].includes(auth.role));
  if (ownOnly) {
    const { rows } = await db.query(
      `SELECT
         COALESCE((SELECT sum(aa.quantity)
                     FROM anvatrix.asset_assignments aa
                    WHERE aa.tenant_id=$1 AND aa.employee_id=$3
                      AND aa.status=ANY($2::text[])),0) AS available_units,
         (SELECT count(*)::int FROM anvatrix.asset_assignments aa
           WHERE aa.tenant_id=$1 AND aa.employee_id=$3
             AND aa.status=ANY($2::text[])) AS active_assignments,
         (SELECT count(*)::int FROM anvatrix.asset_assignments aa
           WHERE aa.tenant_id=$1 AND aa.employee_id=$3
             AND aa.status='pending_acknowledgement') AS pending_acknowledgements,
         (SELECT count(*)::int FROM anvatrix.asset_requests rq
           WHERE rq.tenant_id=$1 AND rq.employee_id=$3
             AND rq.status IN ('pending','approved')) AS open_requests`,
      [auth.tenantId, OPEN_ASSIGNMENT_STATUSES, auth.userId],
    );
    return rows[0];
  }

  const params = [auth.tenantId, OPEN_ASSIGNMENT_STATUSES];
  let branchFilter = '';
  if (auth.role === 'manager') {
    if (!auth.branchId) {
      return { available_units: '0', active_assignments: 0, pending_acknowledgements: 0, open_requests: 0 };
    }
    params.push(auth.branchId);
    branchFilter = `AND ar.branch_id=$${params.length}`;
  }
  const { rows } = await db.query(
    `SELECT
       COALESCE((SELECT sum(ar.on_hand_quantity) FROM anvatrix.asset_records ar
                 WHERE ar.tenant_id=$1 AND ar.retired_at IS NULL ${branchFilter}),0) AS available_units,
       (SELECT count(*)::int FROM anvatrix.asset_assignments aa
         JOIN anvatrix.asset_records ar ON ar.tenant_id=aa.tenant_id AND ar.id=aa.asset_record_id
        WHERE aa.tenant_id=$1 AND aa.status=ANY($2::text[]) ${branchFilter}) AS active_assignments,
       (SELECT count(*)::int FROM anvatrix.asset_assignments aa
         JOIN anvatrix.asset_records ar ON ar.tenant_id=aa.tenant_id AND ar.id=aa.asset_record_id
        WHERE aa.tenant_id=$1 AND aa.status='pending_acknowledgement' ${branchFilter}) AS pending_acknowledgements,
       (SELECT count(*)::int FROM anvatrix.asset_requests rq
         JOIN anvatrix.asset_records ar ON ar.tenant_id=rq.tenant_id AND ar.id=rq.asset_record_id
        WHERE rq.tenant_id=$1 AND rq.status IN ('pending','approved') ${branchFilter}) AS open_requests`,
    params,
  );
  return rows[0];
}

async function getAssetDetail(db, auth, assetId) {
  const asset = await fetchAsset(db, auth, assetId);
  if (!asset) domainError(404, 'not_found');
  const [{ rows: assignments }, customValues, schema] = await Promise.all([
    db.query(
    `SELECT id, employee_id, employee_code_snapshot, employee_name_snapshot,
            branch_id, branch_name_snapshot, quantity,
            to_char(issue_date,'YYYY-MM-DD') AS issue_date,
            to_char(expected_return_date,'YYYY-MM-DD') AS expected_return_date,
            acknowledgement_state, status, closure_reason, closed_at, revision, created_at
       FROM anvatrix.asset_assignments
      WHERE tenant_id=$1 AND asset_record_id=$2
      ORDER BY created_at DESC LIMIT 100`,
    [auth.tenantId, assetId],
    ),
    readValues(db, {
      tenantId: auth.tenantId,
      ownerType: 'asset',
      ownerId: assetId,
      actorRole: auth.role,
      scope: 'asset_details',
    }),
    readFrozenSchema(db, {
      tenantId: auth.tenantId,
      schemaVersionId: asset.schema_version_id,
      actorRole: auth.role,
      scope: 'asset_details',
    }),
  ]);
  return { ...asset, field_values: customValues, assignments, schema };
}

async function attachTimelineFieldValues(db, auth, rows) {
  return Promise.all((rows || []).map(async (event) => ({
    ...event,
    field_values: await readValues(db, {
      tenantId: auth.tenantId,
      ownerType: 'event',
      ownerId: event.id,
      actorRole: auth.role,
    }),
  })));
}

async function getAssetTimeline(db, auth, assetId, { page = 1, limit = 50 } = {}) {
  const asset = await fetchAsset(db, auth, assetId);
  if (!asset) domainError(404, 'not_found');
  const offset = (page - 1) * limit;
  const [list, count] = await Promise.all([
    db.query(
      `SELECT id, asset_record_id, assignment_id, request_id, recovery_id,
              event_type, actor_user_id, payload, created_at
         FROM anvatrix.asset_events
        WHERE tenant_id=$1 AND asset_record_id=$2
        ORDER BY created_at DESC, id DESC LIMIT $3 OFFSET $4`,
      [auth.tenantId, assetId, limit, offset],
    ),
    db.query(
      'SELECT count(*)::int AS total FROM anvatrix.asset_events WHERE tenant_id=$1 AND asset_record_id=$2',
      [auth.tenantId, assetId],
    ),
  ]);
  const data = await attachTimelineFieldValues(db, auth, list.rows);
  return { data, page, limit, total: count.rows[0].total };
}

async function nextAssetCode(db, auth, type) {
  const prefix = String(type.code_prefix || type.type_code || 'AST')
    .toUpperCase().replace(/[^A-Z0-9]/g, '').slice(0, 12) || 'AST';
  await db.query('SELECT pg_advisory_xact_lock(hashtext($1))',
    [`asset-code:${auth.tenantId}:${type.id}`]);
  const { rows } = await db.query(
    `SELECT COALESCE(max((regexp_match(asset_code, '([0-9]+)$'))[1]::bigint),0)+1 AS next_no
       FROM anvatrix.asset_records
      WHERE tenant_id=$1 AND asset_type_id=$2 AND asset_code ~ '[0-9]+$'`,
    [auth.tenantId, type.id],
  );
  return `${prefix}-${String(rows[0].next_no).padStart(6, '0')}`;
}

async function createAsset(db, auth, input) {
  return withSavepoint(db, 'asset_create', async () => {
    const { rows } = await db.query(
      `SELECT id, name, type_code, tracking_mode, return_policy, code_prefix,
              acknowledgement_policy, is_active, current_published_version_id
         FROM anvatrix.asset_types
        WHERE tenant_id=$1 AND id=$2 FOR UPDATE`,
      [auth.tenantId, input.asset_type_id],
    );
    const type = rows[0];
    if (!type || !type.is_active) domainError(404, 'asset_type_not_found');
    if (!type.current_published_version_id) domainError(409, 'asset_type_not_published');
    const schemaVersionId = assertRenderedSchemaVersion(input, {
      expected: type.current_published_version_id,
      context: 'asset_details',
      details: { asset_type_id: type.id },
    });
    let opening = type.tracking_mode === 'serialized'
      ? 1
      : quantity(input.opening_quantity ?? 0, { allowZero: true });
    if (type.tracking_mode === 'serialized' && input.opening_quantity != null
        && Number(input.opening_quantity) !== 1) {
      domainError(422, 'serialized_quantity_must_be_one');
    }
    const normalized = await validateValues(db, {
      tenantId: auth.tenantId,
      assetTypeId: type.id,
      schemaVersionId,
      scope: 'asset_details',
      values: input.field_values || {},
      actorRole: auth.role,
      employeeInput: false,
      actorUserId: auth.userId,
    });
    await ensureBranch(db, auth, input.branch_id);
    const assetCode = input.asset_code || await nextAssetCode(db, auth, type);
    const initialStatus = opening > 0 ? 'available' : 'fully_assigned';
    let inserted;
    try {
      ({ rows: [inserted] } = await db.query(
        `INSERT INTO anvatrix.asset_records
           (tenant_id, asset_type_id, schema_version_id, asset_code, branch_id, location,
            operational_status, revision, on_hand_quantity, created_by, updated_by)
         VALUES ($1,$2,$3,$4,$5,$6,$7,1,$8,$9,$9)
         RETURNING id, revision, asset_code, on_hand_quantity, operational_status`,
        [auth.tenantId, type.id, schemaVersionId, assetCode, input.branch_id || null,
          input.location || null, initialStatus, opening, auth.userId],
      ));
    } catch (error) {
      if (error && error.code === '23505') domainError(409, 'asset_code_exists');
      throw error;
    }
    await persistValues(db, {
      tenantId: auth.tenantId,
      ownerType: 'asset',
      ownerId: inserted.id,
      values: normalized,
      actorUserId: auth.userId,
    });
    if (opening > 0) {
      await writeStockMovement(db, auth, {
        assetId: inserted.id,
        movementType: 'opening_balance',
        quantityDelta: opening,
        balanceAfter: opening,
        reason: input.opening_reason || 'Opening balance',
      });
    }
    await writeAssetEvent(db, auth, {
      assetId: inserted.id,
      eventType: 'asset.created',
      payload: { status: initialStatus },
    });
    return inserted;
  });
}

async function patchAsset(db, auth, assetId, input) {
  return withSavepoint(db, 'asset_patch', async () => {
    const asset = await fetchAsset(db, auth, assetId, {
      lock: true, lockType: true, managerScope: false,
    });
    if (!asset) domainError(404, 'not_found');
    assertExpectedRevision(Number(asset.revision), input.expected_revision, 'asset_revision_conflict');
    if (asset.retired_at) domainError(409, 'asset_retired');
    if (input.operational_status && ['assigned', 'partially_assigned', 'fully_assigned', 'retired']
      .includes(input.operational_status)) {
      domainError(422, 'lifecycle_status_is_system_managed');
    }
    if (asset.operational_status === 'in_repair' && input.operational_status === 'available') {
      domainError(409, 'repair_complete_required');
    }
    const schemaVersionId = assertRenderedSchemaVersion(input, {
      expected: asset.current_published_version_id,
      fallback: asset.schema_version_id,
      context: 'asset_details',
      details: { asset_id: asset.id },
    });
    if (schemaVersionId !== asset.schema_version_id && input.field_values === undefined) {
      domainError(422, 'asset_details_required_for_schema_upgrade');
    }
    if (Object.prototype.hasOwnProperty.call(input, 'branch_id')) {
      await ensureBranch(db, auth, input.branch_id);
    }
    const normalized = await validateValues(db, {
      tenantId: auth.tenantId,
      assetTypeId: asset.asset_type_id,
      schemaVersionId,
      scope: 'asset_details',
      values: input.field_values,
      actorRole: auth.role,
      employeeInput: false,
      ownerType: 'asset',
      ownerId: assetId,
      actorUserId: auth.userId,
    });
    const { rows } = await db.query(
      `UPDATE anvatrix.asset_records
          SET branch_id=CASE WHEN $3 THEN $4 ELSE branch_id END,
              location=CASE WHEN $5 THEN $6 ELSE location END,
              operational_status=COALESCE($7,operational_status), schema_version_id=$8,
              revision=revision+1, updated_by=$9, updated_at=now()
        WHERE tenant_id=$1 AND id=$2 AND revision=$10
        RETURNING id, revision, asset_code, branch_id, location, operational_status, schema_version_id`,
      [auth.tenantId, assetId,
        Object.prototype.hasOwnProperty.call(input, 'branch_id'), input.branch_id || null,
        Object.prototype.hasOwnProperty.call(input, 'location'), input.location || null,
        input.operational_status || null, schemaVersionId, auth.userId, input.expected_revision],
    );
    if (!rows[0]) domainError(409, 'asset_revision_conflict');
    await persistValues(db, {
      tenantId: auth.tenantId,
      ownerType: 'asset',
      ownerId: assetId,
      values: normalized,
      actorUserId: auth.userId,
    });
    await writeAssetEvent(db, auth, {
      assetId,
      eventType: 'asset.updated',
      payload: { status: rows[0].operational_status },
    });
    return rows[0];
  });
}

async function adjustStock(db, auth, assetId, input) {
  return withSavepoint(db, 'asset_stock_adjust', async () => {
    const asset = await fetchAsset(db, auth, assetId, { lock: true, managerScope: false });
    if (!asset) domainError(404, 'not_found');
    if (asset.retired_at) domainError(409, 'asset_retired');
    assertExpectedRevision(Number(asset.revision), input.expected_revision, 'asset_revision_conflict');
    const delta = Number(input.quantity_delta);
    if (!Number.isFinite(delta) || delta === 0) domainError(422, 'invalid_quantity_delta');
    quantity(Math.abs(delta));
    if (asset.operational_status === 'in_repair' && delta > 0) {
      // A positive generic adjustment cannot prove which closed repair assignment
      // it restores. Repair completion is the only path that may add that quantity.
      domainError(409, 'repair_stock_adjustment_forbidden');
    }
    const before = Number(asset.on_hand_quantity);
    const after = Math.round((before + delta) * 1000) / 1000;
    if (after < 0) domainError(409, 'insufficient_stock', { available: before });
    if (asset.tracking_mode === 'serialized' && ![0, 1].includes(after)) {
      domainError(422, 'serialized_quantity_must_be_zero_or_one');
    }
    if (asset.tracking_mode === 'serialized' && after === 1) {
      const open = await db.query(
        `SELECT 1 FROM anvatrix.asset_assignments
          WHERE tenant_id=$1 AND asset_record_id=$2 AND status=ANY($3::text[]) LIMIT 1`,
        [auth.tenantId, assetId, OPEN_ASSIGNMENT_STATUSES],
      );
      if (open.rows.length) domainError(409, 'asset_currently_assigned');
    }
    const nextStatus = input.movement_type === 'write_off' && after === 0
      ? 'written_off'
      : operationalStatus(asset.tracking_mode, after, asset.operational_status, false);
    const { rows } = await db.query(
      `UPDATE anvatrix.asset_records
          SET on_hand_quantity=$3, operational_status=$4, revision=revision+1,
              updated_by=$5, updated_at=now()
        WHERE tenant_id=$1 AND id=$2 AND revision=$6
        RETURNING id, on_hand_quantity, operational_status, revision`,
      [auth.tenantId, assetId, after, nextStatus, auth.userId, input.expected_revision],
    );
    if (!rows[0]) domainError(409, 'asset_revision_conflict');
    await writeStockMovement(db, auth, {
      assetId,
      movementType: input.movement_type,
      quantityDelta: delta,
      balanceAfter: after,
      reason: input.reason,
    });
    await writeAssetEvent(db, auth, {
      assetId,
      eventType: 'asset.stock_adjusted',
      payload: { reason_category: input.movement_type, status: nextStatus },
    });
    return rows[0];
  });
}

async function completeRepair(db, auth, assetId, input) {
  return withSavepoint(db, 'asset_repair_complete', async () => {
    // The asset lock serializes completion attempts for quantity SKUs as well as
    // serialized units before any stock or proof-ledger state is changed.
    const asset = await fetchAsset(db, auth, assetId, { lock: true, managerScope: false });
    if (!asset) domainError(404, 'not_found');
    if (asset.retired_at) domainError(409, 'asset_retired');
    assertExpectedRevision(Number(asset.revision), input.expected_revision, 'asset_revision_conflict');
    const assignment = await fetchAssignment(db, auth, input.assignment_id, {
      lock: true, lockAsset: false, managerScope: false,
    });
    if (!assignment || assignment.asset_record_id !== assetId) {
      domainError(404, 'repair_assignment_not_found');
    }
    if (assignment.status !== 'closed') domainError(409, 'repair_assignment_not_closed');

    const proof = await db.query(
      `SELECT
         EXISTS (
           SELECT 1 FROM anvatrix.asset_events started
            WHERE started.tenant_id=$1 AND started.asset_record_id=$2
              AND started.assignment_id=$3
              AND started.event_type IN ('asset.returned','asset.replaced')
              AND started.payload->>'reason_category'='sent_for_repair'
         ) AS sent_for_repair,
         EXISTS (
           SELECT 1 FROM anvatrix.asset_events completed
            WHERE completed.tenant_id=$1 AND completed.asset_record_id=$2
              AND completed.assignment_id=$3
              AND completed.event_type='asset.repair_completed'
         ) AS repair_completed`,
      [auth.tenantId, assetId, assignment.id],
    );
    if (proof.rows[0].repair_completed) domainError(409, 'repair_already_completed');
    if (!proof.rows[0]?.sent_for_repair) domainError(409, 'assignment_not_sent_for_repair');
    if (asset.operational_status !== 'in_repair') domainError(409, 'asset_not_in_repair');

    const restored = quantity(assignment.quantity);
    const before = Number(asset.on_hand_quantity);
    const after = quantity(before + restored, { allowZero: true });
    if (asset.tracking_mode === 'serialized' && after !== 1) {
      domainError(409, 'repair_stock_conflict', { on_hand_quantity: before });
    }

    const open = await db.query(
      `SELECT 1 FROM anvatrix.asset_assignments
        WHERE tenant_id=$1 AND asset_record_id=$2 AND status=ANY($3::text[]) LIMIT 1`,
      [auth.tenantId, assetId, OPEN_ASSIGNMENT_STATUSES],
    );
    const hasOpenAssignment = open.rows.length > 0;
    if (asset.tracking_mode === 'serialized' && hasOpenAssignment) {
      domainError(409, 'asset_currently_assigned');
    }

    const pendingRepairs = await db.query(
      `SELECT 1
         FROM anvatrix.asset_events started
        WHERE started.tenant_id=$1 AND started.asset_record_id=$2
          AND started.assignment_id IS NOT NULL AND started.assignment_id<>$3
          AND started.event_type IN ('asset.returned','asset.replaced')
          AND started.payload->>'reason_category'='sent_for_repair'
          AND NOT EXISTS (
            SELECT 1 FROM anvatrix.asset_events completed
             WHERE completed.tenant_id=started.tenant_id
               AND completed.asset_record_id=started.asset_record_id
               AND completed.assignment_id=started.assignment_id
               AND completed.event_type='asset.repair_completed'
          )
        LIMIT 1`,
      [auth.tenantId, assetId, assignment.id],
    );
    const nextStatus = pendingRepairs.rows.length
      ? 'in_repair'
      : operationalStatus(asset.tracking_mode, after, 'available', hasOpenAssignment);
    const { rows } = await db.query(
      `UPDATE anvatrix.asset_records
          SET on_hand_quantity=$3, operational_status=$4, revision=revision+1,
              updated_by=$5, updated_at=now()
        WHERE tenant_id=$1 AND id=$2 AND revision=$6
        RETURNING id, on_hand_quantity, operational_status, revision`,
      [auth.tenantId, assetId, after, nextStatus, auth.userId, input.expected_revision],
    );
    if (!rows[0]) domainError(409, 'asset_revision_conflict');
    await writeStockMovement(db, auth, {
      assetId,
      assignmentId: assignment.id,
      movementType: 'return',
      quantityDelta: restored,
      balanceAfter: after,
      reason: input.reason,
    });
    await writeAssetEvent(db, auth, {
      assetId,
      assignmentId: assignment.id,
      eventType: 'asset.repair_completed',
      payload: {
        assignment_id: assignment.id,
        reason_category: 'repair_completed',
        status: nextStatus,
      },
    });
    return {
      asset: rows[0],
      repair: { assignment_id: assignment.id, restored_quantity: restored },
    };
  });
}

async function retireAsset(db, auth, assetId, input) {
  return withSavepoint(db, 'asset_retire', async () => {
    const asset = await fetchAsset(db, auth, assetId, { lock: true, managerScope: false });
    if (!asset) domainError(404, 'not_found');
    assertExpectedRevision(Number(asset.revision), input.expected_revision, 'asset_revision_conflict');
    if (asset.retired_at) return asset;
    const open = await db.query(
      `SELECT 1 FROM anvatrix.asset_assignments
        WHERE tenant_id=$1 AND asset_record_id=$2 AND status=ANY($3::text[]) LIMIT 1`,
      [auth.tenantId, assetId, OPEN_ASSIGNMENT_STATUSES],
    );
    if (open.rows.length) domainError(409, 'asset_currently_assigned');
    const { rows } = await db.query(
      `UPDATE anvatrix.asset_records
          SET operational_status='retired', retired_at=now(), revision=revision+1,
              updated_by=$3, updated_at=now()
        WHERE tenant_id=$1 AND id=$2 AND revision=$4
        RETURNING id, revision, operational_status, retired_at`,
      [auth.tenantId, assetId, auth.userId, input.expected_revision],
    );
    if (!rows[0]) domainError(409, 'asset_revision_conflict');
    if (Number(asset.on_hand_quantity) > 0) {
      await writeStockMovement(db, auth, {
        assetId,
        movementType: 'write_off',
        quantityDelta: -Number(asset.on_hand_quantity),
        balanceAfter: 0,
        reason: input.reason,
      });
      await db.query(
        'UPDATE anvatrix.asset_records SET on_hand_quantity=0 WHERE tenant_id=$1 AND id=$2',
        [auth.tenantId, assetId],
      );
    }
    await writeAssetEvent(db, auth, {
      assetId,
      eventType: 'asset.retired',
      payload: { reason_category: input.reason_category || 'retired' },
    });
    return rows[0];
  });
}

async function listAssignments(db, auth, query) {
  const page = query.page || 1;
  const limit = query.limit || 50;
  const params = [auth.tenantId];
  const where = ['aa.tenant_id=$1'];
  if (query.own_only || !['super_admin', 'admin', 'manager'].includes(auth.role)) {
    params.push(auth.userId);
    where.push(`aa.employee_id=$${params.length}`);
  } else if (auth.role === 'manager') {
    if (!auth.branchId) return { data: [], page, limit, total: 0 };
    params.push(auth.branchId);
    where.push(`aa.branch_id=$${params.length}`);
  } else if (query.branch_id) {
    params.push(query.branch_id);
    where.push(`aa.branch_id=$${params.length}`);
  }
  for (const [key, column] of [
    ['employee_id', 'aa.employee_id'],
    ['asset_record_id', 'aa.asset_record_id'],
    ['asset_type_id', 'ar.asset_type_id'],
    ['status', 'aa.status'],
  ]) {
    if (query[key]) { params.push(query[key]); where.push(`${column}=$${params.length}`); }
  }
  appendDateRange(where, params, {
    column: 'aa.issue_date',
    exact: query.issue_date,
    from: query.issue_from,
    to: query.issue_to,
  });
  if (query.q) {
    params.push(`%${escapeLike(query.q)}%`);
    where.push(`(aa.employee_name_snapshot ILIKE $${params.length} ESCAPE '\\'
      OR aa.employee_code_snapshot ILIKE $${params.length} ESCAPE '\\'
      OR ar.asset_code ILIKE $${params.length} ESCAPE '\\')`);
  }
  const from = `FROM anvatrix.asset_assignments aa
    JOIN anvatrix.asset_records ar ON ar.tenant_id=aa.tenant_id AND ar.id=aa.asset_record_id
    JOIN anvatrix.asset_types at ON at.tenant_id=ar.tenant_id AND at.id=ar.asset_type_id`;
  const listParams = params.slice();
  listParams.push(limit, (page - 1) * limit);
  const [list, count] = await Promise.all([
    db.query(
      `SELECT aa.*, ar.asset_code, at.name AS asset_type_name, at.tracking_mode,
              at.return_policy, ar.operational_status
         ${from} WHERE ${where.join(' AND ')}
        ORDER BY aa.created_at DESC, aa.id DESC
        LIMIT $${listParams.length - 1} OFFSET $${listParams.length}`,
      listParams,
    ),
    db.query(`SELECT count(*)::int AS total ${from} WHERE ${where.join(' AND ')}`, params),
  ]);
  return { data: list.rows, page, limit, total: count.rows[0].total };
}

async function getAssignmentDetail(db, auth, assignmentId, { forceOwn = false } = {}) {
  const privileged = ['super_admin', 'admin', 'manager'].includes(auth.role) && !forceOwn;
  const assignment = await fetchAssignment(db, auth, assignmentId, {
    ownOnly: !privileged,
    managerScope: privileged,
  });
  if (!assignment) domainError(404, 'not_found');
  const [customValues, assetValues, schema] = await Promise.all([
    readValues(db, {
      tenantId: auth.tenantId,
      ownerType: 'assignment',
      ownerId: assignmentId,
      actorRole: auth.role,
      scope: 'issue_handover',
    }),
    readValues(db, {
      tenantId: auth.tenantId,
      ownerType: 'asset',
      ownerId: assignment.asset_record_id,
      actorRole: auth.role,
      scope: 'asset_details',
    }),
    readFrozenSchema(db, {
      tenantId: auth.tenantId,
      schemaVersionId: assignment.schema_version_id,
      actorRole: auth.role,
    }),
  ]);
  return {
    ...assignment,
    field_values: customValues,
    asset_field_values: assetValues,
    schema,
  };
}

async function issueBatch(db, auth, input) {
  return withSavepoint(db, 'asset_issue_batch', async () => {
    const ids = input.lines.map((line) => line.asset_record_id);
    if (new Set(ids).size !== ids.length) domainError(422, 'duplicate_asset_line');
    const { rows: assets } = await db.query(
      `SELECT ${ASSET_SELECT}
         FROM anvatrix.asset_records ar
         JOIN anvatrix.asset_types at
           ON at.tenant_id=ar.tenant_id AND at.id=ar.asset_type_id
         LEFT JOIN anvatrix.branches b
           ON b.tenant_id=ar.tenant_id AND b.id=ar.branch_id
        WHERE ar.tenant_id=$1 AND ar.id=ANY($2::uuid[])
        ORDER BY ar.id FOR UPDATE OF ar, at`,
      [auth.tenantId, ids.slice().sort()],
    );
    if (assets.length !== ids.length) domainError(404, 'asset_not_found');
    const employee = await loadEmployee(db, auth, input.employee_id, { lock: true });
    const byId = new Map(assets.map((asset) => [asset.id, asset]));
    const prepared = [];
    for (const line of input.lines) {
      const asset = byId.get(line.asset_record_id);
      if (asset.retired_at) domainError(409, 'asset_retired', { asset_id: asset.id });
      assertExpectedRevision(Number(asset.revision), line.expected_revision, 'asset_revision_conflict');
      if (!asset.current_published_version_id) {
        domainError(409, 'asset_schema_upgrade_required', {
          asset_id: asset.id,
          current_schema_version_id: asset.current_published_version_id,
        });
      }
      assertRenderedSchemaVersion(line, {
        expected: asset.current_published_version_id,
        context: 'issue_handover',
        details: { asset_id: asset.id },
      });
      if (asset.schema_version_id !== asset.current_published_version_id) {
        domainError(409, 'asset_schema_upgrade_required', {
          asset_id: asset.id,
          current_schema_version_id: asset.current_published_version_id,
        });
      }
      const qty = asset.tracking_mode === 'serialized' ? 1 : quantity(line.quantity ?? 1);
      if (asset.tracking_mode === 'serialized' && line.quantity != null && Number(line.quantity) !== 1) {
        domainError(422, 'serialized_quantity_must_be_one', { asset_id: asset.id });
      }
      if (Number(asset.on_hand_quantity) < qty) {
        domainError(409, 'insufficient_stock', { asset_id: asset.id, available: Number(asset.on_hand_quantity) });
      }
      if (asset.tracking_mode === 'serialized') {
        const open = await db.query(
          `SELECT 1 FROM anvatrix.asset_assignments
            WHERE tenant_id=$1 AND asset_record_id=$2 AND status=ANY($3::text[]) LIMIT 1`,
          [auth.tenantId, asset.id, OPEN_ASSIGNMENT_STATUSES],
        );
        if (open.rows.length) domainError(409, 'serialized_asset_already_assigned', { asset_id: asset.id });
      }
      const normalized = await validateValues(db, {
        tenantId: auth.tenantId,
        assetTypeId: asset.asset_type_id,
        schemaVersionId: asset.schema_version_id,
        scope: 'issue_handover',
        values: line.field_values || {},
        actorRole: auth.role,
        employeeInput: false,
        actorUserId: auth.userId,
      });
      prepared.push({ line, asset, qty, normalized });
    }

    const created = [];
    for (const item of prepared) {
      const { asset, line, qty } = item;
      const status = assignmentStatusAfterIssue(asset.acknowledgement_policy);
      const acknowledgementState = acknowledgementStateAfterIssue(asset.acknowledgement_policy);
      const after = Math.round((Number(asset.on_hand_quantity) - qty) * 1000) / 1000;
      const nextAssetStatus = operationalStatus(asset.tracking_mode, after, asset.operational_status, true);
      const { rows } = await db.query(
        `INSERT INTO anvatrix.asset_assignments
           (tenant_id, asset_record_id, schema_version_id, employee_id,
            employee_code_snapshot, employee_name_snapshot, branch_id, branch_name_snapshot,
            quantity, issue_date, expected_return_date, acknowledgement_state, status,
            revision, created_by, updated_by)
         VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,1,$14,$14)
         RETURNING *`,
        [auth.tenantId, asset.id, asset.schema_version_id, employee.id,
          employee.emp_code, employee.name, employee.branch_id, employee.branch_name,
          qty, input.issue_date, line.expected_return_date || input.expected_return_date || null,
          acknowledgementState, status, auth.userId],
      );
      const assignment = rows[0];
      await db.query(
        `UPDATE anvatrix.asset_records
            SET on_hand_quantity=$3, operational_status=$4, revision=revision+1,
                branch_id=CASE WHEN $5 THEN $6 ELSE branch_id END,
                updated_by=$7, updated_at=now()
          WHERE tenant_id=$1 AND id=$2`,
        [auth.tenantId, asset.id, after, nextAssetStatus,
          asset.tracking_mode === 'serialized', employee.branch_id, auth.userId],
      );
      await persistValues(db, {
        tenantId: auth.tenantId,
        ownerType: 'assignment',
        ownerId: assignment.id,
        values: item.normalized,
        actorUserId: auth.userId,
      });
      await writeStockMovement(db, auth, {
        assetId: asset.id,
        assignmentId: assignment.id,
        movementType: 'issue',
        quantityDelta: -qty,
        balanceAfter: after,
        reason: input.note || null,
      });
      await writeAssetEvent(db, auth, {
        assetId: asset.id,
        assignmentId: assignment.id,
        eventType: 'asset.issued',
        payload: { assignment_id: assignment.id, status },
      });
      created.push(assignment);
    }
    return { employee, assignments: created };
  });
}

async function acknowledgeAssignment(db, auth, assignmentId, input) {
  return withSavepoint(db, 'asset_acknowledge', async () => {
    const assignment = await fetchAssignment(db, auth, assignmentId, {
      lock: true, ownOnly: true, managerScope: false,
    });
    if (!assignment) domainError(404, 'not_found');
    assertExpectedRevision(Number(assignment.revision), input.expected_revision, 'assignment_revision_conflict');
    if (assignment.status !== 'pending_acknowledgement' || assignment.acknowledgement_state !== 'pending') {
      domainError(409, 'invalid_assignment_state');
    }
    const state = input.response === 'acknowledge' ? 'acknowledged' : 'disputed';
    const status = state === 'acknowledged' ? 'active' : 'return_pending';
    const { rows } = await db.query(
      `UPDATE anvatrix.asset_assignments
          SET acknowledgement_state=$3, acknowledged_at=now(), status=$4,
              revision=revision+1, updated_by=$5, updated_at=now()
        WHERE tenant_id=$1 AND id=$2 AND revision=$6
        RETURNING *`,
      [auth.tenantId, assignmentId, state, status, auth.userId, input.expected_revision],
    );
    if (!rows[0]) domainError(409, 'assignment_revision_conflict');
    await writeAssetEvent(db, auth, {
      assetId: assignment.asset_record_id,
      assignmentId,
      eventType: state === 'acknowledged' ? 'asset.acknowledged' : 'asset.handover_disputed',
      payload: { assignment_id: assignmentId, status: state },
    });
    return rows[0];
  });
}

function outcomeAssetStatus(outcome) {
  if (outcome === 'returned_to_stock') return 'available';
  if (outcome === 'sent_for_repair') return 'in_repair';
  if (outcome === 'written_off') return 'written_off';
  if (outcome === 'lost') return 'lost';
  return 'fully_assigned';
}

function outcomeClosureReason(outcome) {
  if (outcome === 'lost') return 'lost';
  if (outcome === 'written_off') return 'written_off';
  if (outcome === 'employee_keeps') return 'waived';
  return 'returned';
}

async function returnAssignment(db, auth, assignmentId, input) {
  return withSavepoint(db, 'asset_return', async () => {
    if (!RETURN_OUTCOMES.has(input.outcome)) domainError(422, 'invalid_return_outcome');
    assertWaiverReason(input.outcome, input.note);
    const assignment = await fetchAssignment(db, auth, assignmentId, {
      lock: true, lockAsset: false, managerScope: false,
    });
    if (!assignment) domainError(404, 'not_found');
    assertExpectedRevision(Number(assignment.revision), input.expected_revision, 'assignment_revision_conflict');
    assertExpectedRevision(Number(assignment.asset_revision), input.expected_asset_revision, 'asset_revision_conflict');
    if (!OPEN_ASSIGNMENT_STATUSES.includes(assignment.status)) domainError(409, 'assignment_already_closed');
    assertRenderedSchemaVersion(input, {
      expected: assignment.schema_version_id,
      context: 'return_inspection',
      details: { assignment_id: assignment.id },
    });
    const normalized = await validateValues(db, {
      tenantId: auth.tenantId,
      assetTypeId: assignment.asset_type_id,
      schemaVersionId: assignment.schema_version_id,
      scope: 'return_inspection',
      values: input.field_values || {},
      actorRole: auth.role,
      employeeInput: false,
      actorUserId: auth.userId,
    });
    const qty = Number(assignment.quantity);
    const restore = REUSABLE_OUTCOMES.has(input.outcome) ? qty : 0;
    const after = Math.round((Number(assignment.on_hand_quantity) + restore) * 1000) / 1000;
    const otherOpen = assignment.tracking_mode === 'quantity'
      ? (await db.query(
        `SELECT 1 FROM anvatrix.asset_assignments
          WHERE tenant_id=$1 AND asset_record_id=$2 AND id<>$3
            AND status=ANY($4::text[]) LIMIT 1`,
        [auth.tenantId, assignment.asset_record_id, assignmentId, OPEN_ASSIGNMENT_STATUSES],
      )).rows.length > 0
      : false;
    const status = input.outcome === 'returned_to_stock'
      ? operationalStatus(assignment.tracking_mode, after, 'available', otherOpen)
      : outcomeAssetStatus(input.outcome);
    const { rows } = await db.query(
      `UPDATE anvatrix.asset_assignments
          SET status='closed', closure_reason=$3, closed_at=now(), revision=revision+1,
              updated_by=$4, updated_at=now()
        WHERE tenant_id=$1 AND id=$2 AND revision=$5
        RETURNING *`,
      [auth.tenantId, assignmentId, outcomeClosureReason(input.outcome), auth.userId, input.expected_revision],
    );
    if (!rows[0]) domainError(409, 'assignment_revision_conflict');
    const updatedAsset = await db.query(
      `UPDATE anvatrix.asset_records
          SET on_hand_quantity=$3, operational_status=$4, revision=revision+1,
              updated_by=$5, updated_at=now()
        WHERE tenant_id=$1 AND id=$2 AND revision=$6
        RETURNING id, revision, on_hand_quantity, operational_status`,
      [auth.tenantId, assignment.asset_record_id, after, status, auth.userId, input.expected_asset_revision],
    );
    if (!updatedAsset.rows[0]) domainError(409, 'asset_revision_conflict');
    if (restore > 0) {
      await writeStockMovement(db, auth, {
        assetId: assignment.asset_record_id,
        assignmentId,
        movementType: 'return',
        quantityDelta: restore,
        balanceAfter: after,
        reason: input.note || null,
      });
    } else if (input.outcome === 'written_off' || input.outcome === 'lost') {
      await writeStockMovement(db, auth, {
        assetId: assignment.asset_record_id,
        assignmentId,
        movementType: 'write_off',
        quantityDelta: 0,
        balanceAfter: after,
        reason: input.note || null,
      });
    }
    const event = await writeAssetEvent(db, auth, {
      assetId: assignment.asset_record_id,
      assignmentId,
      eventType: 'asset.returned',
      payload: { assignment_id: assignmentId, reason_category: input.outcome, status },
    });
    await persistValues(db, {
      tenantId: auth.tenantId,
      ownerType: 'event',
      ownerId: event.id,
      values: normalized,
      actorUserId: auth.userId,
    });
    return { assignment: rows[0], asset: updatedAsset.rows[0] };
  });
}

async function transferAssignment(db, auth, assignmentId, input) {
  return withSavepoint(db, 'asset_transfer', async () => {
    const assignment = await fetchAssignment(db, auth, assignmentId, {
      lock: true, managerScope: false,
    });
    if (!assignment) domainError(404, 'not_found');
    assertExpectedRevision(Number(assignment.revision), input.expected_revision, 'assignment_revision_conflict');
    assertExpectedRevision(Number(assignment.asset_revision), input.expected_asset_revision, 'asset_revision_conflict');
    if (!OPEN_ASSIGNMENT_STATUSES.includes(assignment.status)) domainError(409, 'assignment_already_closed');
    if (assignment.employee_id === input.employee_id) domainError(422, 'same_employee_transfer');
    const employee = await loadEmployee(db, auth, input.employee_id, { lock: true });
    const nextStatus = assignmentStatusAfterIssue(assignment.acknowledgement_policy);
    const nextAck = acknowledgementStateAfterIssue(assignment.acknowledgement_policy);
    const closed = await db.query(
      `UPDATE anvatrix.asset_assignments
          SET status='closed', closure_reason='transferred', closed_at=now(),
              revision=revision+1, updated_by=$3, updated_at=now()
        WHERE tenant_id=$1 AND id=$2 AND revision=$4 RETURNING *`,
      [auth.tenantId, assignmentId, auth.userId, input.expected_revision],
    );
    if (!closed.rows[0]) domainError(409, 'assignment_revision_conflict');
    const { rows } = await db.query(
      `INSERT INTO anvatrix.asset_assignments
         (tenant_id, asset_record_id, schema_version_id, employee_id,
          employee_code_snapshot, employee_name_snapshot, branch_id, branch_name_snapshot,
          quantity, issue_date, expected_return_date, acknowledgement_state, status,
          transferred_from_assignment_id, revision, created_by, updated_by)
       VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,CURRENT_DATE,$10,$11,$12,$13,1,$14,$14)
       RETURNING *`,
      [auth.tenantId, assignment.asset_record_id, assignment.schema_version_id, employee.id,
        employee.emp_code, employee.name, employee.branch_id, employee.branch_name,
        assignment.quantity, input.expected_return_date || null, nextAck, nextStatus,
        assignmentId, auth.userId],
    );
    await db.query(
      `UPDATE anvatrix.asset_records
          SET branch_id=CASE WHEN $3 THEN $4 ELSE branch_id END,
              revision=revision+1, updated_by=$5, updated_at=now()
        WHERE tenant_id=$1 AND id=$2 AND revision=$6`,
      [auth.tenantId, assignment.asset_record_id,
        assignment.tracking_mode === 'serialized', employee.branch_id,
        auth.userId, input.expected_asset_revision],
    );
    await writeStockMovement(db, auth, {
      assetId: assignment.asset_record_id,
      assignmentId: rows[0].id,
      movementType: 'transfer',
      quantityDelta: 0,
      balanceAfter: Number(assignment.on_hand_quantity),
      reason: input.note || null,
    });
    await writeAssetEvent(db, auth, {
      assetId: assignment.asset_record_id,
      assignmentId: rows[0].id,
      eventType: 'asset.transferred',
      payload: { from_assignment_id: assignmentId, assignment_id: rows[0].id, status: nextStatus },
    });
    return { previous_assignment: closed.rows[0], assignment: rows[0], employee };
  });
}

async function createRecoveryInternal(db, auth, assignment, input) {
  const amount = money(input.amount);
  const { rows } = await db.query(
    `INSERT INTO anvatrix.asset_recoveries
       (tenant_id, assignment_id, employee_id, employee_code_snapshot,
        employee_name_snapshot, branch_id, branch_name_snapshot,
        amount, outstanding_amount, status, reason, revision, proposed_by)
     VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$8,'proposed',$9,1,$10)
     RETURNING *`,
    [auth.tenantId, assignment.id, assignment.employee_id,
      assignment.employee_code_snapshot, assignment.employee_name_snapshot,
      assignment.branch_id, assignment.branch_name_snapshot,
      amount, input.reason, auth.userId],
  );
  const recovery = rows[0];
  await writeAssetEvent(db, auth, {
    assetId: assignment.asset_record_id,
    assignmentId: assignment.id,
    recoveryId: recovery.id,
    eventType: 'asset.recovery_proposed',
    payload: { recovery_id: recovery.id, status: 'proposed' },
  });
  return recovery;
}

async function replaceAssignment(db, auth, assignmentId, input) {
  return withSavepoint(db, 'asset_replace', async () => {
    if (!RETURN_OUTCOMES.has(input.old_item_outcome)) domainError(422, 'invalid_return_outcome');
    assertWaiverReason(input.old_item_outcome, input.note);
    if (input.new_asset_record_id === input.old_asset_record_id) domainError(422, 'replacement_asset_must_differ');
    const assignment = await fetchAssignment(db, auth, assignmentId, {
      lock: true, lockAsset: false, managerScope: false,
    });
    if (!assignment) domainError(404, 'not_found');
    assertExpectedRevision(Number(assignment.revision), input.expected_revision, 'assignment_revision_conflict');
    if (assignment.asset_record_id !== input.old_asset_record_id) domainError(409, 'assignment_asset_mismatch');
    if (!OPEN_ASSIGNMENT_STATUSES.includes(assignment.status)) domainError(409, 'assignment_already_closed');
    assertRenderedSchemaVersion(input, {
      valuesKey: 'return_field_values',
      versionKey: 'return_schema_version_id',
      expected: assignment.schema_version_id,
      context: 'return_inspection',
      details: { assignment_id: assignment.id },
    });
    const assetIds = [assignment.asset_record_id, input.new_asset_record_id].sort();
    const { rows: lockedAssets } = await db.query(
      `SELECT ${ASSET_SELECT}
         FROM anvatrix.asset_records ar
         JOIN anvatrix.asset_types at
           ON at.tenant_id=ar.tenant_id AND at.id=ar.asset_type_id
         LEFT JOIN anvatrix.branches b
           ON b.tenant_id=ar.tenant_id AND b.id=ar.branch_id
        WHERE ar.tenant_id=$1 AND ar.id=ANY($2::uuid[])
        ORDER BY ar.id FOR UPDATE OF ar, at`,
      [auth.tenantId, assetIds],
    );
    if (lockedAssets.length !== 2) domainError(404, 'replacement_asset_not_found');
    const byId = new Map(lockedAssets.map((row) => [row.id, row]));
    const oldAsset = byId.get(assignment.asset_record_id);
    const newAsset = byId.get(input.new_asset_record_id);
    assertExpectedRevision(Number(oldAsset.revision), input.expected_old_asset_revision, 'asset_revision_conflict');
    assertExpectedRevision(Number(newAsset.revision), input.expected_new_asset_revision, 'asset_revision_conflict');
    if (oldAsset.asset_type_id !== newAsset.asset_type_id) domainError(422, 'replacement_type_mismatch');
    if (newAsset.retired_at) domainError(409, 'replacement_asset_retired');
    if (!newAsset.current_published_version_id) {
      domainError(409, 'asset_schema_upgrade_required', { asset_id: newAsset.id });
    }
    assertRenderedSchemaVersion(input, {
      valuesKey: 'replacement_field_values',
      versionKey: 'replacement_schema_version_id',
      expected: newAsset.current_published_version_id,
      context: 'incident_replacement',
      details: { asset_id: newAsset.id },
    });
    if (newAsset.schema_version_id !== newAsset.current_published_version_id) {
      domainError(409, 'asset_schema_upgrade_required', {
        asset_id: newAsset.id,
        current_schema_version_id: newAsset.current_published_version_id,
      });
    }
    const qty = Number(assignment.quantity);
    if (Number(newAsset.on_hand_quantity) < qty) {
      domainError(409, 'insufficient_stock', { asset_id: newAsset.id, available: Number(newAsset.on_hand_quantity) });
    }
    if (newAsset.tracking_mode === 'serialized') {
      const open = await db.query(
        `SELECT 1 FROM anvatrix.asset_assignments
          WHERE tenant_id=$1 AND asset_record_id=$2 AND status=ANY($3::text[]) LIMIT 1`,
        [auth.tenantId, newAsset.id, OPEN_ASSIGNMENT_STATUSES],
      );
      if (open.rows.length) domainError(409, 'serialized_asset_already_assigned');
    }
    const returnValues = await validateValues(db, {
      tenantId: auth.tenantId,
      assetTypeId: oldAsset.asset_type_id,
      schemaVersionId: assignment.schema_version_id,
      scope: 'return_inspection',
      values: input.return_field_values || {},
      actorRole: auth.role,
      employeeInput: false,
      actorUserId: auth.userId,
    });
    const replacementValues = await validateValues(db, {
      tenantId: auth.tenantId,
      assetTypeId: newAsset.asset_type_id,
      schemaVersionId: newAsset.schema_version_id,
      scope: 'incident_replacement',
      values: input.replacement_field_values || {},
      actorRole: auth.role,
      employeeInput: false,
      actorUserId: auth.userId,
    });
    const oldAfter = Math.round((Number(oldAsset.on_hand_quantity)
      + (REUSABLE_OUTCOMES.has(input.old_item_outcome) ? qty : 0)) * 1000) / 1000;
    const newAfter = Math.round((Number(newAsset.on_hand_quantity) - qty) * 1000) / 1000;
    const oldHasOtherOpen = oldAsset.tracking_mode === 'quantity'
      ? (await db.query(
        `SELECT 1 FROM anvatrix.asset_assignments
          WHERE tenant_id=$1 AND asset_record_id=$2 AND id<>$3
            AND status=ANY($4::text[]) LIMIT 1`,
        [auth.tenantId, oldAsset.id, assignmentId, OPEN_ASSIGNMENT_STATUSES],
      )).rows.length > 0
      : false;
    const oldStatus = input.old_item_outcome === 'returned_to_stock'
      ? operationalStatus(oldAsset.tracking_mode, oldAfter, 'available', oldHasOtherOpen)
      : outcomeAssetStatus(input.old_item_outcome);
    const newStatus = operationalStatus(newAsset.tracking_mode, newAfter, newAsset.operational_status, true);
    const closed = await db.query(
      `UPDATE anvatrix.asset_assignments
          SET status='closed', closure_reason='replaced', closed_at=now(),
              revision=revision+1, updated_by=$3, updated_at=now()
        WHERE tenant_id=$1 AND id=$2 AND revision=$4 RETURNING *`,
      [auth.tenantId, assignmentId, auth.userId, input.expected_revision],
    );
    if (!closed.rows[0]) domainError(409, 'assignment_revision_conflict');
    await db.query(
      `UPDATE anvatrix.asset_records
          SET on_hand_quantity=$3, operational_status=$4, revision=revision+1,
              updated_by=$5, updated_at=now()
        WHERE tenant_id=$1 AND id=$2 AND revision=$6`,
      [auth.tenantId, oldAsset.id, oldAfter, oldStatus, auth.userId, input.expected_old_asset_revision],
    );
    await db.query(
      `UPDATE anvatrix.asset_records
          SET on_hand_quantity=$3, operational_status=$4, revision=revision+1,
              branch_id=CASE WHEN $5 THEN $6 ELSE branch_id END,
              updated_by=$7, updated_at=now()
        WHERE tenant_id=$1 AND id=$2 AND revision=$8`,
      [auth.tenantId, newAsset.id, newAfter, newStatus,
        newAsset.tracking_mode === 'serialized', assignment.branch_id,
        auth.userId, input.expected_new_asset_revision],
    );
    const nextStatus = assignmentStatusAfterIssue(newAsset.acknowledgement_policy);
    const nextAck = acknowledgementStateAfterIssue(newAsset.acknowledgement_policy);
    const created = await db.query(
      `INSERT INTO anvatrix.asset_assignments
         (tenant_id, asset_record_id, schema_version_id, employee_id,
          employee_code_snapshot, employee_name_snapshot, branch_id, branch_name_snapshot,
          quantity, issue_date, expected_return_date, acknowledgement_state, status,
          replaces_assignment_id, revision, created_by, updated_by)
       VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,CURRENT_DATE,$10,$11,$12,$13,1,$14,$14)
       RETURNING *`,
      [auth.tenantId, newAsset.id, newAsset.schema_version_id, assignment.employee_id,
        assignment.employee_code_snapshot, assignment.employee_name_snapshot,
        assignment.branch_id, assignment.branch_name_snapshot, qty,
        input.expected_return_date || assignment.expected_return_date,
        nextAck, nextStatus, assignmentId, auth.userId],
    );
    const newAssignment = created.rows[0];
    if (REUSABLE_OUTCOMES.has(input.old_item_outcome)) {
      await writeStockMovement(db, auth, {
        assetId: oldAsset.id,
        assignmentId,
        movementType: 'replacement',
        quantityDelta: qty,
        balanceAfter: oldAfter,
        reason: input.note || null,
        relatedAssetId: newAsset.id,
      });
    }
    await writeStockMovement(db, auth, {
      assetId: newAsset.id,
      assignmentId: newAssignment.id,
      movementType: 'replacement',
      quantityDelta: -qty,
      balanceAfter: newAfter,
      reason: input.note || null,
      relatedAssetId: oldAsset.id,
    });
    const oldEvent = await writeAssetEvent(db, auth, {
      assetId: oldAsset.id,
      assignmentId,
      eventType: 'asset.replaced',
      payload: {
        assignment_id: assignmentId,
        replacement_assignment_id: newAssignment.id,
        reason_category: input.old_item_outcome,
        status: oldStatus,
      },
    });
    const newEvent = await writeAssetEvent(db, auth, {
      assetId: newAsset.id,
      assignmentId: newAssignment.id,
      eventType: 'asset.replacement_issued',
      payload: { replaced_assignment_id: assignmentId, assignment_id: newAssignment.id, status: nextStatus },
    });
    await persistValues(db, {
      tenantId: auth.tenantId, ownerType: 'event', ownerId: oldEvent.id, values: returnValues,
      actorUserId: auth.userId,
    });
    await persistValues(db, {
      tenantId: auth.tenantId, ownerType: 'event', ownerId: newEvent.id, values: replacementValues,
      actorUserId: auth.userId,
    });
    let recovery = null;
    if (input.recovery) recovery = await createRecoveryInternal(db, auth, assignment, input.recovery);
    return {
      previous_assignment: closed.rows[0],
      assignment: newAssignment,
      employee: { id: assignment.employee_id },
      recovery,
    };
  });
}

async function listRequests(db, auth, query) {
  const page = query.page || 1;
  const limit = query.limit || 50;
  const params = [auth.tenantId];
  const where = ['rq.tenant_id=$1'];
  if (query.own_only || !['super_admin', 'admin', 'manager'].includes(auth.role)) {
    params.push(auth.userId);
    where.push(`rq.employee_id=$${params.length}`);
  } else if (auth.role === 'manager') {
    if (!auth.branchId) return { data: [], page, limit, total: 0 };
    params.push(auth.branchId);
    where.push(`rq.branch_id=$${params.length}`);
  } else if (query.branch_id) {
    params.push(query.branch_id);
    where.push(`rq.branch_id=$${params.length}`);
  }
  for (const [key, col] of [['status', 'rq.status'], ['request_type', 'rq.request_type'], ['employee_id', 'rq.employee_id']]) {
    if (query[key]) { params.push(query[key]); where.push(`${col}=$${params.length}`); }
  }
  appendDateRange(where, params, {
    column: 'rq.created_at',
    exact: query.requested_on,
    from: query.requested_from,
    to: query.requested_to,
    timestamp: true,
  });
  if (query.q) {
    params.push(`%${escapeLike(query.q)}%`);
    where.push(`(rq.employee_name_snapshot ILIKE $${params.length} ESCAPE '\\'
      OR rq.employee_code_snapshot ILIKE $${params.length} ESCAPE '\\'
      OR COALESCE(ar.asset_code,'') ILIKE $${params.length} ESCAPE '\\')`);
  }
  const from = `FROM anvatrix.asset_requests rq
    LEFT JOIN anvatrix.asset_assignments aa ON aa.tenant_id=rq.tenant_id AND aa.id=rq.assignment_id
    LEFT JOIN anvatrix.asset_records ar ON ar.tenant_id=rq.tenant_id AND ar.id=rq.asset_record_id
    LEFT JOIN anvatrix.asset_types at ON at.tenant_id=ar.tenant_id AND at.id=ar.asset_type_id`;
  const listParams = params.slice();
  listParams.push(limit, (page - 1) * limit);
  const [list, count] = await Promise.all([
    db.query(
      `SELECT rq.*, ar.asset_code, at.name AS asset_type_name
         ${from} WHERE ${where.join(' AND ')}
        ORDER BY rq.created_at DESC, rq.id DESC
        LIMIT $${listParams.length - 1} OFFSET $${listParams.length}`,
      listParams,
    ),
    db.query(`SELECT count(*)::int AS total ${from} WHERE ${where.join(' AND ')}`, params),
  ]);
  return { data: list.rows, page, limit, total: count.rows[0].total };
}

async function fetchRequest(db, auth, requestId, { lock = false, ownOnly = false } = {}) {
  const params = [auth.tenantId, requestId];
  const where = ['rq.tenant_id=$1', 'rq.id=$2'];
  if (ownOnly || !['super_admin', 'admin', 'manager'].includes(auth.role)) {
    params.push(auth.userId);
    where.push(`rq.employee_id=$${params.length}`);
  } else if (auth.role === 'manager') {
    if (!auth.branchId) return null;
    params.push(auth.branchId);
    where.push(`rq.branch_id=$${params.length}`);
  }
  const { rows } = await db.query(
    `SELECT rq.*, aa.status AS assignment_status, aa.revision AS assignment_revision,
            ar.asset_code, at.name AS asset_type_name
       FROM anvatrix.asset_requests rq
       LEFT JOIN anvatrix.asset_assignments aa
         ON aa.tenant_id=rq.tenant_id AND aa.id=rq.assignment_id
       LEFT JOIN anvatrix.asset_records ar
         ON ar.tenant_id=rq.tenant_id AND ar.id=rq.asset_record_id
       LEFT JOIN anvatrix.asset_types at
         ON at.tenant_id=ar.tenant_id AND at.id=ar.asset_type_id
      WHERE ${where.join(' AND ')} ${lock ? 'FOR UPDATE OF rq' : ''}`,
    params,
  );
  return rows[0] || null;
}

async function getRequestDetail(db, auth, requestId, { forceOwn = false } = {}) {
  const row = await fetchRequest(db, auth, requestId, { ownOnly: forceOwn });
  if (!row) domainError(404, 'not_found');
  const scope = lifecycleScopeForRequest(row.request_type);
  const [customValues, schema] = await Promise.all([
    readValues(db, {
      tenantId: auth.tenantId,
      ownerType: 'request',
      ownerId: requestId,
      actorRole: auth.role,
      scope,
    }),
    readFrozenSchema(db, {
      tenantId: auth.tenantId,
      schemaVersionId: row.schema_version_id,
      actorRole: auth.role,
      scope,
      inputOnly: auth.role === 'user',
    }),
  ]);
  return { ...row, field_values: customValues, schema };
}

async function createRequest(db, auth, input) {
  return withSavepoint(db, 'asset_request_create', async () => {
    if (!REQUEST_TYPES.has(input.request_type)) domainError(422, 'invalid_request_type');
    const assignment = await fetchAssignment(db, auth, input.assignment_id, {
      lock: true, ownOnly: true, managerScope: false,
    });
    if (!assignment) domainError(404, 'assignment_not_found');
    if (!OPEN_ASSIGNMENT_STATUSES.includes(assignment.status)) domainError(409, 'assignment_closed');
    assertExpectedRevision(Number(assignment.revision), input.expected_assignment_revision,
      'assignment_revision_conflict');
    assertRenderedSchemaVersion(input, {
      expected: assignment.schema_version_id,
      context: lifecycleScopeForRequest(input.request_type),
      details: { assignment_id: assignment.id },
    });
    await db.query('SELECT pg_advisory_xact_lock(hashtext($1))',
      [`asset-request:${auth.tenantId}:${assignment.id}:${input.request_type}`]);
    const duplicate = await db.query(
      `SELECT 1 FROM anvatrix.asset_requests
        WHERE tenant_id=$1 AND assignment_id=$2 AND request_type=$3
          AND status IN ('pending','approved') LIMIT 1`,
      [auth.tenantId, assignment.id, input.request_type],
    );
    if (duplicate.rows.length) domainError(409, 'open_request_exists');
    const normalized = await validateValues(db, {
      tenantId: auth.tenantId,
      assetTypeId: assignment.asset_type_id,
      schemaVersionId: assignment.schema_version_id,
      scope: lifecycleScopeForRequest(input.request_type),
      values: input.field_values || {},
      // Admins/managers may use My Assets, but this submission is still the
      // employee-input channel and must not unlock their wider role visibility.
      actorRole: 'user',
      employeeInput: true,
      actorUserId: auth.userId,
    });
    const { rows } = await db.query(
      `INSERT INTO anvatrix.asset_requests
         (tenant_id, assignment_id, asset_record_id, schema_version_id, employee_id,
          employee_code_snapshot, employee_name_snapshot, branch_id, branch_name_snapshot,
          request_type, status, revision, created_by)
       VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,'pending',1,$5)
       RETURNING *`,
      [auth.tenantId, assignment.id, assignment.asset_record_id, assignment.schema_version_id,
        assignment.employee_id, assignment.employee_code_snapshot,
        assignment.employee_name_snapshot, assignment.branch_id,
        assignment.branch_name_snapshot, input.request_type],
    );
    const request = rows[0];
    await persistValues(db, {
      tenantId: auth.tenantId, ownerType: 'request', ownerId: request.id, values: normalized,
      actorUserId: auth.userId,
    });
    const pendingStatus = input.request_type === 'replacement'
      ? 'replacement_pending'
      : (input.request_type === 'return' || input.request_type === 'repair'
        ? 'return_pending' : assignment.status);
    if (pendingStatus !== assignment.status) {
      await db.query(
        `UPDATE anvatrix.asset_assignments
            SET status=$3, revision=revision+1, updated_by=$4, updated_at=now()
          WHERE tenant_id=$1 AND id=$2`,
        [auth.tenantId, assignment.id, pendingStatus, auth.userId],
      );
    }
    await writeAssetEvent(db, auth, {
      assetId: assignment.asset_record_id,
      assignmentId: assignment.id,
      requestId: request.id,
      eventType: 'asset.request_created',
      payload: { request_id: request.id, reason_category: request.request_type, status: 'pending' },
    });
    return { request, assignment };
  });
}

async function resetAssignmentAfterRequest(db, auth, assignmentId) {
  if (!assignmentId) return;
  const open = await db.query(
    `SELECT 1 FROM anvatrix.asset_requests
      WHERE tenant_id=$1 AND assignment_id=$2 AND status IN ('pending','approved') LIMIT 1`,
    [auth.tenantId, assignmentId],
  );
  if (!open.rows.length) {
    await db.query(
      `UPDATE anvatrix.asset_assignments
          SET status=CASE WHEN acknowledgement_state='pending'
                          THEN 'pending_acknowledgement' ELSE 'active' END,
              revision=revision+1, updated_by=$3, updated_at=now()
        WHERE tenant_id=$1 AND id=$2 AND status IN ('return_pending','replacement_pending')`,
      [auth.tenantId, assignmentId, auth.userId],
    );
  }
}

async function cancelRequest(db, auth, requestId, input) {
  return withSavepoint(db, 'asset_request_cancel', async () => {
    const request = await fetchRequest(db, auth, requestId, { lock: true, ownOnly: true });
    if (!request) domainError(404, 'not_found');
    assertExpectedRevision(Number(request.revision), input.expected_revision, 'request_revision_conflict');
    if (request.status !== 'pending') domainError(409, 'invalid_request_state');
    const { rows } = await db.query(
      `UPDATE anvatrix.asset_requests
          SET status='cancelled', cancelled_at=now(), revision=revision+1, updated_at=now()
        WHERE tenant_id=$1 AND id=$2 AND revision=$3 AND status='pending'
        RETURNING *`,
      [auth.tenantId, requestId, input.expected_revision],
    );
    if (!rows[0]) domainError(409, 'request_revision_conflict');
    await resetAssignmentAfterRequest(db, auth, request.assignment_id);
    await writeAssetEvent(db, auth, {
      assetId: request.asset_record_id,
      assignmentId: request.assignment_id,
      requestId,
      eventType: 'asset.request_cancelled',
      payload: { request_id: requestId, status: 'cancelled' },
    });
    return rows[0];
  });
}

async function decideRequest(db, auth, requestId, input) {
  return withSavepoint(db, 'asset_request_decide', async () => {
    const request = await fetchRequest(db, auth, requestId, { lock: true });
    if (!request) domainError(404, 'not_found');
    assertExpectedRevision(Number(request.revision), input.expected_revision, 'request_revision_conflict');
    if (request.status !== 'pending') domainError(409, 'invalid_request_state');
    if (input.decision === 'reject' && !input.reason) domainError(422, 'reason_required');
    const status = input.decision === 'approve' ? 'approved' : 'rejected';
    const { rows } = await db.query(
      `UPDATE anvatrix.asset_requests
          SET status=$3, decision_reason=$4, decided_by=$5, decided_at=now(),
              revision=revision+1, updated_at=now()
        WHERE tenant_id=$1 AND id=$2 AND revision=$6 AND status='pending'
        RETURNING *`,
      [auth.tenantId, requestId, status, input.reason || null, auth.userId, input.expected_revision],
    );
    if (!rows[0]) domainError(409, 'request_revision_conflict');
    if (status === 'rejected') await resetAssignmentAfterRequest(db, auth, request.assignment_id);
    await writeAssetEvent(db, auth, {
      assetId: request.asset_record_id,
      assignmentId: request.assignment_id,
      requestId,
      eventType: 'asset.request_decided',
      payload: { request_id: requestId, status },
    });
    return rows[0];
  });
}

async function fulfilRequest(db, auth, requestId, input) {
  return withSavepoint(db, 'asset_request_fulfil', async () => {
    const request = await fetchRequest(db, auth, requestId, { lock: true });
    if (!request) domainError(404, 'not_found');
    assertExpectedRevision(Number(request.revision), input.expected_revision, 'request_revision_conflict');
    if (request.status !== 'approved') domainError(409, 'invalid_request_state');
    if (['return', 'replacement'].includes(request.request_type)
        && request.assignment_status !== 'closed') {
      domainError(409, 'lifecycle_action_required_before_fulfilment');
    }
    const { rows } = await db.query(
      `UPDATE anvatrix.asset_requests
          SET status='fulfilled', fulfilment_note=$3, fulfilled_by=$4,
              fulfilled_at=now(), revision=revision+1, updated_at=now()
        WHERE tenant_id=$1 AND id=$2 AND revision=$5 AND status='approved'
        RETURNING *`,
      [auth.tenantId, requestId, input.note || null, auth.userId, input.expected_revision],
    );
    if (!rows[0]) domainError(409, 'request_revision_conflict');
    await writeAssetEvent(db, auth, {
      assetId: request.asset_record_id,
      assignmentId: request.assignment_id,
      requestId,
      eventType: 'asset.request_fulfilled',
      payload: { request_id: requestId, status: 'fulfilled' },
    });
    return rows[0];
  });
}

async function listRecoveries(db, auth, query) {
  const page = query.page || 1;
  const limit = query.limit || 50;
  const params = [auth.tenantId];
  const where = ['rc.tenant_id=$1'];
  const isManager = auth.role === 'manager';
  const isAdmin = ['super_admin', 'admin'].includes(auth.role);
  if (isManager && query.own_only) {
    params.push(auth.userId);
    where.push(`rc.employee_id=$${params.length}`);
  } else if (isManager) {
    if (!auth.branchId) return { data: [], page, limit, total: 0 };
    params.push(auth.branchId);
    where.push(`rc.branch_id=$${params.length}`);
    if (query.employee_id) {
      params.push(query.employee_id);
      where.push(`rc.employee_id=$${params.length}`);
    }
  } else if (!isAdmin || query.own_only) {
    params.push(auth.userId);
    where.push(`rc.employee_id=$${params.length}`);
  } else if (query.employee_id) {
    params.push(query.employee_id);
    where.push(`rc.employee_id=$${params.length}`);
  }
  if (query.status) { params.push(query.status); where.push(`rc.status=$${params.length}`); }
  const recoveryColumns = isManager
    ? `rc.id, rc.tenant_id, rc.assignment_id, rc.employee_id,
       rc.employee_code_snapshot, rc.employee_name_snapshot, rc.branch_id,
       rc.branch_name_snapshot, rc.status, rc.employee_response, rc.revision,
       rc.employee_responded_at, rc.employee_acknowledged_at, rc.approved_at,
       rc.waived_at, rc.created_at, rc.updated_at`
    : 'rc.*';
  const listParams = params.slice();
  listParams.push(limit, (page - 1) * limit);
  const [list, count] = await Promise.all([
    db.query(
      `SELECT ${recoveryColumns}, aa.asset_record_id, ar.asset_code, at.name AS asset_type_name
         FROM anvatrix.asset_recoveries rc
         JOIN anvatrix.asset_assignments aa
           ON aa.tenant_id=rc.tenant_id AND aa.id=rc.assignment_id
         JOIN anvatrix.asset_records ar
           ON ar.tenant_id=aa.tenant_id AND ar.id=aa.asset_record_id
         JOIN anvatrix.asset_types at
           ON at.tenant_id=ar.tenant_id AND at.id=ar.asset_type_id
        WHERE ${where.join(' AND ')}
        ORDER BY rc.created_at DESC, rc.id DESC
        LIMIT $${listParams.length - 1} OFFSET $${listParams.length}`,
      listParams,
    ),
    db.query(
      `SELECT count(*)::int AS total FROM anvatrix.asset_recoveries rc
        WHERE ${where.join(' AND ')}`,
      params,
    ),
  ]);
  return { data: list.rows, page, limit, total: count.rows[0].total };
}

async function fetchRecovery(db, auth, recoveryId, { lock = false, ownOnly = false } = {}) {
  const params = [auth.tenantId, recoveryId];
  const where = ['rc.tenant_id=$1', 'rc.id=$2'];
  const isManager = auth.role === 'manager';
  if (isManager && ownOnly) {
    params.push(auth.userId);
    where.push(`rc.employee_id=$${params.length}`);
  } else if (isManager) {
    if (!auth.branchId) return null;
    params.push(auth.branchId);
    where.push(`rc.branch_id=$${params.length}`);
  } else if (ownOnly || !['super_admin', 'admin'].includes(auth.role)) {
    params.push(auth.userId);
    where.push(`rc.employee_id=$${params.length}`);
  }
  const recoveryColumns = isManager
    ? `rc.id, rc.tenant_id, rc.assignment_id, rc.employee_id,
       rc.employee_code_snapshot, rc.employee_name_snapshot, rc.branch_id,
       rc.branch_name_snapshot, rc.status, rc.employee_response, rc.revision,
       rc.employee_responded_at, rc.employee_acknowledged_at, rc.approved_at,
       rc.waived_at, rc.created_at, rc.updated_at`
    : 'rc.*';
  const { rows } = await db.query(
    `SELECT ${recoveryColumns}, aa.asset_record_id, ar.asset_code, at.name AS asset_type_name
       FROM anvatrix.asset_recoveries rc
       JOIN anvatrix.asset_assignments aa
         ON aa.tenant_id=rc.tenant_id AND aa.id=rc.assignment_id
       JOIN anvatrix.asset_records ar
         ON ar.tenant_id=aa.tenant_id AND ar.id=aa.asset_record_id
       JOIN anvatrix.asset_types at
         ON at.tenant_id=ar.tenant_id AND at.id=ar.asset_type_id
      WHERE ${where.join(' AND ')} ${lock ? 'FOR UPDATE OF rc' : ''}`,
    params,
  );
  return rows[0] || null;
}

async function getRecoveryDetail(db, auth, recoveryId, { forceOwn = false } = {}) {
  const row = await fetchRecovery(db, auth, recoveryId, { ownOnly: forceOwn });
  if (!row) domainError(404, 'not_found');
  return row;
}

async function createRecovery(db, auth, input) {
  return withSavepoint(db, 'asset_recovery_create', async () => {
    const assignment = await fetchAssignment(db, auth, input.assignment_id, {
      lock: true, managerScope: false,
    });
    if (!assignment) domainError(404, 'assignment_not_found');
    assertExpectedRevision(Number(assignment.revision), input.expected_assignment_revision,
      'assignment_revision_conflict');
    const open = await db.query(
      `SELECT 1 FROM anvatrix.asset_recoveries
        WHERE tenant_id=$1 AND assignment_id=$2
          AND status NOT IN ('waived','settled','cancelled') LIMIT 1`,
      [auth.tenantId, assignment.id],
    );
    if (open.rows.length) domainError(409, 'open_recovery_exists');
    return createRecoveryInternal(db, auth, assignment, input);
  });
}

async function respondRecovery(db, auth, recoveryId, input) {
  return withSavepoint(db, 'asset_recovery_respond', async () => {
    const recovery = await fetchRecovery(db, auth, recoveryId, { lock: true, ownOnly: true });
    if (!recovery) domainError(404, 'not_found');
    assertExpectedRevision(Number(recovery.revision), input.expected_revision, 'recovery_revision_conflict');
    if (recovery.status !== 'proposed') domainError(409, 'invalid_recovery_state');
    if (input.response === 'dispute' && !input.note) domainError(422, 'note_required');
    const status = input.response === 'acknowledge' ? 'acknowledged' : 'disputed';
    const { rows } = await db.query(
      `UPDATE anvatrix.asset_recoveries
          SET status=$3, employee_response=$3, employee_response_note=$4,
              employee_responded_at=now(),
              employee_acknowledged_at=CASE WHEN $3='acknowledged' THEN now()
                                            ELSE employee_acknowledged_at END,
              revision=revision+1, updated_at=now()
        WHERE tenant_id=$1 AND id=$2 AND revision=$5 AND status='proposed'
        RETURNING *`,
      [auth.tenantId, recoveryId, status, input.note || null, input.expected_revision],
    );
    if (!rows[0]) domainError(409, 'recovery_revision_conflict');
    await writeAssetEvent(db, auth, {
      assetId: recovery.asset_record_id,
      assignmentId: recovery.assignment_id,
      recoveryId,
      eventType: 'asset.recovery_employee_responded',
      payload: { recovery_id: recoveryId, status },
    });
    return rows[0];
  });
}

async function decideRecovery(db, auth, recoveryId, input) {
  return withSavepoint(db, 'asset_recovery_decide', async () => {
    const recovery = await fetchRecovery(db, auth, recoveryId, { lock: true });
    if (!recovery) domainError(404, 'not_found');
    assertExpectedRevision(Number(recovery.revision), input.expected_revision, 'recovery_revision_conflict');
    if (!['proposed', 'acknowledged', 'disputed'].includes(recovery.status)) {
      domainError(409, 'invalid_recovery_state');
    }
    const isOverride = recoveryApprovalMode(
      auth.role, recovery.employee_response || recovery.status,
      input.decision, input.override_reason,
    );
    if (input.decision === 'waive' && !input.reason) domainError(422, 'reason_required');
    const status = input.decision === 'approve' ? 'approved' : 'waived';
    const outstanding = status === 'waived' ? '0.00' : recovery.amount;
    const { rows } = await db.query(
      `UPDATE anvatrix.asset_recoveries
          SET status=$3, outstanding_amount=$4, admin_reason=$5,
              approved_by=$6, override_by=CASE WHEN $8 THEN $6 ELSE NULL END,
              approved_at=CASE WHEN $3='approved' THEN now() ELSE approved_at END,
              waived_at=CASE WHEN $3='waived' THEN now() ELSE waived_at END,
              revision=revision+1, updated_at=now()
        WHERE tenant_id=$1 AND id=$2 AND revision=$7
        RETURNING *`,
      [auth.tenantId, recoveryId, status, outstanding,
        input.override_reason || input.reason || null, auth.userId, input.expected_revision,
        isOverride],
    );
    if (!rows[0]) domainError(409, 'recovery_revision_conflict');
    await writeAssetEvent(db, auth, {
      assetId: recovery.asset_record_id,
      assignmentId: recovery.assignment_id,
      recoveryId,
      eventType: 'asset.recovery_decided',
      payload: {
        recovery_id: recoveryId,
        status,
        reason_category: isOverride ? 'super_admin_override' : input.decision,
      },
    });
    return rows[0];
  });
}

module.exports = {
  AssetDomainError,
  OPEN_ASSIGNMENT_STATUSES,
  RETURN_OUTCOMES,
  tablesReady,
  requireTables,
  quantity,
  money,
  assertExpectedRevision,
  assertRenderedSchemaVersion,
  assignmentStatusAfterIssue,
  acknowledgementStateAfterIssue,
  operationalStatus,
  lifecycleScopeForRequest,
  recoveryApprovalMode,
  assertWaiverReason,
  withSavepoint,
  listAssets,
  assetFilterOptions,
  prepareAssetExport,
  csvCell,
  assetMetrics,
  getAssetDetail,
  attachTimelineFieldValues,
  getAssetTimeline,
  createAsset,
  patchAsset,
  adjustStock,
  completeRepair,
  retireAsset,
  listAssignments,
  getAssignmentDetail,
  issueBatch,
  acknowledgeAssignment,
  returnAssignment,
  transferAssignment,
  replaceAssignment,
  listRequests,
  getRequestDetail,
  createRequest,
  cancelRequest,
  decideRequest,
  fulfilRequest,
  listRecoveries,
  getRecoveryDetail,
  createRecovery,
  respondRecovery,
  decideRecovery,
  _registerTest: {
    registerColumn,
    normalizeRegisterFilter,
    buildAssetRegisterWhere,
    customSortExpression,
    assetExportLine,
    loadRegisterFieldContext,
    executeAssetRegisterRows,
  },
};
