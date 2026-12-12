'use strict';
// ============================================================================
// Pure mapper: Meta lead field_data → normalized customer fields (Day 111).
//
// Meta returns field_data as [{ name, values:[...] }] where names are localized/custom per form
// (full_name/first_name/last_name, email, phone_number, city, plus ARBITRARY custom questions).
// Canonical fields map to customers columns; every UNMAPPED question is preserved into
// custom_fields (never silently dropped). Tolerant of missing/extra/duplicate/multi-value; never
// throws — unit-testable like services/whatsapp.js parsers / classifyResendEvent.
// ============================================================================
const { normalizePhone, normalizeEmail } = require('./normalize');

const FULL_NAME = new Set(['full_name', 'name']);
const FIRST = new Set(['first_name']);
const LAST = new Set(['last_name']);
const EMAIL = new Set(['email', 'email_address']);
const PHONE = new Set(['phone_number', 'phone', 'mobile_number', 'mobile']);
const CITY = new Set(['city', 'town_city']);

function firstVal(values) {
  return Array.isArray(values) && values.length ? String(values[0]).trim() : '';
}

// fieldData → { name, email, emailNormalized, phoneE164, phoneType, city, customFields }.
// `customFields` holds every non-canonical question (raw key → single value or the values array).
function mapLeadFields(fieldData, { fallbackName = 'Facebook lead' } = {}) {
  let full = '';
  let first = '';
  let last = '';
  let email = '';
  let phone = '';
  let city = '';
  const custom = {};

  for (const f of Array.isArray(fieldData) ? fieldData : []) {
    if (!f || !f.name) continue;
    const key = String(f.name).toLowerCase();
    const v = firstVal(f.values);
    if (FULL_NAME.has(key)) full = full || v;
    else if (FIRST.has(key)) first = first || v;
    else if (LAST.has(key)) last = last || v;
    else if (EMAIL.has(key)) email = email || v;
    else if (PHONE.has(key)) phone = phone || v;
    else if (CITY.has(key)) city = city || v;
    else if (v) {
      // Keep the multi-value array when a question allows several answers; else the single value.
      custom[f.name] = Array.isArray(f.values) && f.values.length > 1 ? f.values : v;
    }
  }

  const name = (full || `${first} ${last}`.trim()).trim();
  const np = phone ? normalizePhone(phone) : null;
  const ne = email ? normalizeEmail(email) : null;

  return {
    name: name || fallbackName,
    email: email || null,
    emailNormalized: ne || null,
    phoneE164: np && np.e164 ? np.e164 : null,
    phoneType: np && np.type ? np.type : null,
    city: city || null,
    customFields: custom,
  };
}

module.exports = { mapLeadFields };
