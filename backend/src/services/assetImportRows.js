'use strict';

const crypto = require('node:crypto');

const FIXED_TARGETS = Object.freeze([
  { target: 'asset_code', label: 'Asset code', required: true },
  { target: 'branch', label: 'Branch (code or name)' },
  { target: 'location', label: 'Location' },
  { target: 'opening_quantity', label: 'Opening quantity' },
]);

function clean(value) {
  return String(value ?? '').trim();
}

function normalizedKey(value) {
  return clean(value).toLocaleLowerCase('en-IN');
}

function mappingTargets(fields) {
  return [
    ...FIXED_TARGETS,
    ...(fields || [])
      .filter((field) => field.scope === 'asset_details' && field.is_active)
      .map((field) => ({
        target: `field:${field.stable_field_id}`,
        field_id: field.stable_field_id,
        label: field.label,
        field_type: field.field_type,
        required: field.validation?.required === true,
      })),
  ];
}

function suggestMapping(headers, fields) {
  const suggestions = {};
  const aliases = new Map([
    ['asset code', 'asset_code'], ['asset id', 'asset_code'], ['code', 'asset_code'],
    ['branch', 'branch'], ['branch code', 'branch'], ['branch name', 'branch'],
    ['location', 'location'], ['asset location', 'location'],
    ['quantity', 'opening_quantity'], ['opening quantity', 'opening_quantity'],
    ['stock', 'opening_quantity'],
  ]);
  const fieldByLabel = new Map();
  for (const field of fields || []) {
    if (field.scope !== 'asset_details' || !field.is_active) continue;
    fieldByLabel.set(normalizedKey(field.label), `field:${field.stable_field_id}`);
    fieldByLabel.set(normalizedKey(field.field_key), `field:${field.stable_field_id}`);
  }
  const used = new Set();
  for (const header of headers || []) {
    const key = normalizedKey(header).replace(/[_-]+/g, ' ');
    const target = aliases.get(key) || fieldByLabel.get(key);
    if (target && !used.has(target)) {
      suggestions[header] = target;
      used.add(target);
    }
  }
  return suggestions;
}

function validateMapping(headers, mapping, fields) {
  const errors = [];
  const headerSet = new Set(headers || []);
  const allowed = new Set(mappingTargets(fields).map((target) => target.target));
  const seen = new Set();
  for (const [header, target] of Object.entries(mapping || {})) {
    if (!headerSet.has(header)) errors.push({ code: 'unknown_header', header });
    if (!allowed.has(target)) errors.push({ code: 'unknown_target', header, target });
    if (seen.has(target)) errors.push({ code: 'duplicate_target', header, target });
    seen.add(target);
  }
  if (!seen.has('asset_code')) errors.push({ code: 'asset_code_mapping_required' });
  return errors;
}

function optionLookup(field) {
  const lookup = new Map();
  for (const option of field.options || []) {
    if (!option.is_active) continue;
    for (const key of [option.stable_option_id, option.option_key, option.label]) {
      lookup.set(normalizedKey(key), option.stable_option_id);
    }
  }
  return lookup;
}

function customValue(field, raw) {
  const value = clean(raw);
  if (!value) return null;
  if (field.field_type === 'single_select') {
    return optionLookup(field).get(normalizedKey(value)) || value;
  }
  if (field.field_type === 'multi_select') {
    const lookup = optionLookup(field);
    return value.split(/[|;]/).map(clean).filter(Boolean)
      .map((part) => lookup.get(normalizedKey(part)) || part);
  }
  if (field.field_type === 'boolean') {
    const key = normalizedKey(value);
    if (['yes', 'y', 'true', '1'].includes(key)) return true;
    if (['no', 'n', 'false', '0'].includes(key)) return false;
  }
  return value;
}

function buildRow(headers, cells, mapping, fields) {
  const fieldById = new Map((fields || []).map((field) => [field.stable_field_id, field]));
  const built = { asset_code: '', branch: '', location: '', opening_quantity: '', field_values: {} };
  for (let index = 0; index < headers.length; index += 1) {
    const target = mapping[headers[index]];
    if (!target) continue;
    const raw = cells[index] ?? '';
    if (target.startsWith('field:')) {
      const fieldId = target.slice(6);
      const field = fieldById.get(fieldId);
      if (field) built.field_values[fieldId] = customValue(field, raw);
    } else {
      built[target] = clean(raw);
    }
  }
  return built;
}

function spreadsheetSafe(value) {
  const text = String(value ?? '');
  return /^[\u0000-\u0020]*[=+\-@]/.test(text) ? `'${text}` : text;
}

function fileSha256(bytes) {
  return crypto.createHash('sha256').update(bytes).digest('hex');
}

function csvCell(value) {
  const text = spreadsheetSafe(value).replace(/"/g, '""');
  return /[",\r\n]/.test(text) ? `"${text}"` : text;
}

function errorCsv(errors) {
  const rows = [['Row', 'Field', 'Code', 'Message']];
  for (const error of errors || []) {
    rows.push([
      error.row ?? '', error.field_id || error.field || '',
      error.code || 'invalid', error.message || '',
    ]);
  }
  return `${rows.map((row) => row.map(csvCell).join(',')).join('\r\n')}\r\n`;
}

module.exports = {
  FIXED_TARGETS,
  clean,
  normalizedKey,
  mappingTargets,
  suggestMapping,
  validateMapping,
  customValue,
  buildRow,
  spreadsheetSafe,
  fileSha256,
  errorCsv,
};
