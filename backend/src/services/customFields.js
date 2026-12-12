'use strict';
// ============================================================================
// Per-tenant custom field DEFINITIONS (§7.23 "Approach B"). The in-code industry
// presets (templates.js) are SEEDED into anvatrix.custom_field_definitions per
// tenant; the admin can then create / edit / delete them (routes/customFields.js).
// Lead VALUES are unchanged — they stay in customers.custom_fields (JSONB).
//
// Resolution: getFieldDefsForTenant() reads the tenant's rows; if a tenant has NO
// rows yet (an old tenant before the backfill / admin first-open), it falls back to
// the in-code presets so lead forms + validation never break.
//
// Every entry point is `to_regclass`-GUARDED: until migrate-custom-field-defs.sql has
// run the table does not exist, so seed = no-op and resolve = in-code presets. This is
// load-bearing — provisionTenant() + lead create/update call these inside live flows.
// ============================================================================
const { getFieldsForIndustry } = require('./templates');

const REG = "SELECT to_regclass('anvatrix.custom_field_definitions') AS t";

async function _tableExists(client) {
  const { rows } = await client.query(REG);
  return !!rows[0].t;
}

// Map a DB row → the def shape the app + the validator consume.
function rowToDef(r) {
  return {
    id: r.id,
    key: r.key,
    label: r.label,
    type: r.type,
    options: Array.isArray(r.options) ? r.options : [],
    required: r.required,
    sort_order: r.sort_order,
    is_active: r.is_active,
    is_preset: r.is_preset,
  };
}

// The in-code industry presets (the seed source + the pre-migration fallback).
function presetFieldDefs(industry) {
  return getFieldsForIndustry(industry).map((f, i) => ({
    id: null,
    key: f.key,
    label: f.label || f.key,
    type: f.type,
    options: f.options || [],
    required: !!f.required,
    sort_order: i,
    is_active: true,
    is_preset: true,
  }));
}

// Seed the industry presets into a tenant's definitions table — idempotent via
// ON CONFLICT (tenant_id, key) DO NOTHING. No-op when the table is absent (pre-migration).
async function seedFieldDefs(client, tenantId, industry) {
  if (!(await _tableExists(client))) return 0;
  const presets = getFieldsForIndustry(industry);
  for (let i = 0; i < presets.length; i += 1) {
    const f = presets[i];
    // eslint-disable-next-line no-await-in-loop
    await client.query(
      `INSERT INTO anvatrix.custom_field_definitions
         (tenant_id, key, label, type, options, required, sort_order, is_preset)
       VALUES ($1, $2, $3, $4, $5, $6, $7, TRUE)
       ON CONFLICT (tenant_id, key) DO NOTHING`,
      [tenantId, f.key, f.label || f.key, f.type,
        JSON.stringify(f.options || []), !!f.required, i],
    );
  }
  return presets.length;
}

// The tenant's ACTIVE definitions, ordered. Falls back to the in-code presets when the
// table is absent (pre-migration) OR the tenant has no rows (old tenant pre-backfill), so
// the lead form + validation keep working seamlessly through the rollout.
async function getFieldDefsForTenant(client, tenantId, industry) {
  if (await _tableExists(client)) {
    const { rows } = await client.query(
      `SELECT id, key, label, type, options, required, sort_order, is_active, is_preset
         FROM anvatrix.custom_field_definitions
        WHERE tenant_id = $1 AND is_active = TRUE
        ORDER BY sort_order, created_at`,
      [tenantId],
    );
    if (rows.length) return rows.map(rowToDef);
    // Zero ACTIVE rows. Distinguish a never-seeded tenant (→ fall back to the in-code presets
    // so lead forms work pre-backfill) from one whose admin deleted EVERY field (→ honour that:
    // return [], else the preset fallback would silently resurrect the fields they removed).
    const { rows: anyRow } = await client.query(
      'SELECT 1 FROM anvatrix.custom_field_definitions WHERE tenant_id = $1 LIMIT 1',
      [tenantId],
    );
    if (anyRow.length) return [];
  }
  return presetFieldDefs(industry);
}

module.exports = { presetFieldDefs, seedFieldDefs, getFieldDefsForTenant, rowToDef };
