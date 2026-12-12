'use strict';
// Day 176 — custom (saved) lead reports: the injection-SAFE query builder.
//
// A definition is { columns: [key…], filters: [{column, op, value}…], group_by: key? } over the leads
// entity (anvatrix.customers). The user only ever supplies column KEYS, an op from a fixed set, and
// filter VALUES. Every SQL expression comes from the server-controlled LEAD_COLUMNS catalog below;
// values are ALWAYS parameterised. So a saved-report definition can never inject SQL. Pure + unit-tested.
//
// Admin-only, WHOLE-TENANT (no req.scope) — like the funnel / source-performance strategic reports.

const TZ = 'Asia/Kolkata';
const MAX_ROWS = 1000; // a custom report is a table preview/export, never an unbounded dump

// expr is the ONLY SQL that references a column — it is fixed here, never built from user input.
const LEAD_COLUMNS = {
  name: { label: 'Name', expr: 'c.name', type: 'text', groupable: false },
  phone: { label: 'Phone', expr: 'c.phone_e164', type: 'text', groupable: false },
  email: { label: 'Email', expr: 'c.email::text', type: 'text', groupable: false },
  city: { label: 'City', expr: 'c.city', type: 'text', groupable: true },
  state: { label: 'State', expr: 'c.state', type: 'text', groupable: true },
  lifecycle_stage: {
    label: 'Stage', expr: 'c.lifecycle_stage', type: 'enum', groupable: true,
    enumVals: ['lead', 'opportunity', 'customer', 'won', 'lost'],
  },
  temperature: {
    label: 'Temperature', expr: 'c.temperature', type: 'enum', groupable: true,
    enumVals: ['cold', 'warm', 'hot'],
  },
  deal_value: { label: 'Deal value', expr: 'c.deal_value', type: 'number', groupable: false },
  agent: { label: 'Agent', expr: 'u.name', type: 'text', groupable: true, join: 'agent' },
  branch: { label: 'Branch', expr: 'b.name', type: 'text', groupable: true, join: 'branch' },
  created_at: { label: 'Created', expr: `(c.created_at AT TIME ZONE '${TZ}')::date`, type: 'date', groupable: true },
};

const OPS_BY_TYPE = {
  text: ['eq', 'contains'],
  enum: ['eq', 'in'],
  number: ['eq', 'gte', 'lte'],
  date: ['eq', 'gte', 'lte'],
};

// Own-property catalog membership — a plain `LEAD_COLUMNS[k]` would treat __proto__ / toString /
// constructor as valid columns (they resolve to Object.prototype members), passing validation and
// emitting `SELECT undefined ...`. hasCol() rejects every inherited key.
const hasCol = (k) => Object.prototype.hasOwnProperty.call(LEAD_COLUMNS, k);

// The serialisable catalog for the frontend builder (no SQL exprs leak).
function catalog() {
  return Object.entries(LEAD_COLUMNS).map(([key, c]) => ({
    key,
    label: c.label,
    type: c.type,
    groupable: !!c.groupable,
    ops: OPS_BY_TYPE[c.type] || [],
    enumVals: c.enumVals || null,
  }));
}

// Validate a definition against the catalog. Returns { error } or { columns, filters, groupBy }.
function validateDefinition(def) {
  const d = def || {};
  const columns = Array.isArray(d.columns) ? d.columns : [];
  const filters = Array.isArray(d.filters) ? d.filters : [];
  const groupBy = d.group_by || null;

  if (groupBy) {
    if (!hasCol(groupBy) || !LEAD_COLUMNS[groupBy].groupable) return { error: 'invalid_group_by' };
  }
  // columns: required only in list mode, but ALWAYS shape-validated (so a junk key can't be stored).
  if (!groupBy && columns.length === 0) return { error: 'no_columns' };
  if (columns.length > 12) return { error: 'too_many_columns' };
  for (const k of columns) if (!hasCol(k)) return { error: 'invalid_column' };

  if (filters.length > 12) return { error: 'too_many_filters' };
  for (const f of filters) {
    if (!f || !hasCol(f.column)) return { error: 'invalid_filter_column' };
    const col = LEAD_COLUMNS[f.column];
    if (!(OPS_BY_TYPE[col.type] || []).includes(f.op)) return { error: 'invalid_filter_op' };
    if (Array.isArray(f.value) && f.op !== 'in') return { error: 'invalid_filter_value' }; // arrays only for IN
    if (f.value === undefined || f.value === null || f.value === '' || (Array.isArray(f.value) && f.value.length === 0)) {
      return { error: 'empty_filter_value' };
    }
    if (col.type === 'enum' && col.enumVals) {
      const vals = Array.isArray(f.value) ? f.value : [f.value];
      for (const v of vals) if (!col.enumVals.includes(v)) return { error: 'invalid_enum_value' };
    }
    if (col.type === 'number' && f.op !== 'in' && Number.isNaN(Number(String(f.value).trim()))) {
      return { error: 'invalid_number_value' };
    }
    if (col.type === 'date') {
      const s = String(f.value);
      if (!/^\d{4}-\d{2}-\d{2}/.test(s) || Number.isNaN(Date.parse(s))) return { error: 'invalid_date_value' };
    }
  }
  return { columns: [...new Set(columns)], filters, groupBy }; // de-dupe a repeated column key
}

// Build parameterised SQL for a definition. tenant_id = $1. Returns { error } or { sql, params, columns, grouped }.
function buildLeadQuery(def, tenantId) {
  const v = validateDefinition(def);
  if (v.error) return v;

  const params = [tenantId];
  const joins = new Set();
  const where = ['c.tenant_id = $1', 'c.deleted_at IS NULL'];

  for (const f of v.filters) {
    const col = LEAD_COLUMNS[f.column];
    if (col.join) joins.add(col.join);
    if (f.op === 'contains') {
      // escape LIKE metacharacters so a literal % / _ in the value isn't treated as a wildcard
      const esc = String(f.value).replace(/[\\%_]/g, (m) => `\\${m}`);
      params.push(`%${esc}%`);
      where.push(`${col.expr} ILIKE $${params.length} ESCAPE '\\'`);
    } else if (f.op === 'in') {
      params.push(Array.isArray(f.value) ? f.value : [f.value]);
      where.push(`${col.expr} = ANY($${params.length})`);
    } else {
      const opSql = f.op === 'gte' ? '>=' : f.op === 'lte' ? '<=' : '=';
      params.push(col.type === 'number' ? Number(String(f.value).trim()) : f.value);
      where.push(`${col.expr} ${opSql} $${params.length}${col.type === 'date' ? '::date' : ''}`);
    }
  }

  let selectSql;
  let outColumns;
  let groupSql = '';
  let orderSql;
  if (v.groupBy) {
    const g = LEAD_COLUMNS[v.groupBy];
    if (g.join) joins.add(g.join);
    selectSql = `${g.expr} AS grp, count(*)::int AS count, COALESCE(sum(c.deal_value), 0) AS total_value`;
    groupSql = ` GROUP BY ${g.expr}`;
    orderSql = ' ORDER BY count DESC';
    outColumns = [
      { key: 'grp', label: g.label, type: g.type },
      { key: 'count', label: 'Count', type: 'number' },
      { key: 'total_value', label: 'Deal value', type: 'number' },
    ];
  } else {
    const sel = [];
    outColumns = [];
    for (const k of v.columns) {
      const col = LEAD_COLUMNS[k];
      if (col.join) joins.add(col.join);
      sel.push(`${col.expr} AS "${k}"`);
      outColumns.push({ key: k, label: col.label, type: col.type });
    }
    selectSql = sel.join(', ');
    orderSql = ' ORDER BY c.created_at DESC';
  }

  let joinSql = '';
  if (joins.has('agent')) joinSql += ' LEFT JOIN anvatrix.users u ON u.id = c.assigned_agent_id AND u.tenant_id = $1';
  if (joins.has('branch')) joinSql += ' LEFT JOIN anvatrix.branches b ON b.id = c.branch_id AND b.tenant_id = $1';

  const sql = `SELECT ${selectSql} FROM anvatrix.customers c${joinSql} WHERE ${where.join(' AND ')}${groupSql}${orderSql} LIMIT ${MAX_ROWS}`;
  return { sql, params, columns: outColumns, grouped: !!v.groupBy };
}

module.exports = { LEAD_COLUMNS, OPS_BY_TYPE, MAX_ROWS, catalog, validateDefinition, buildLeadQuery };
