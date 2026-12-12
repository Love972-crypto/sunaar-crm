// ============================================================================
// Google Address Validation API — validate + standardise a postal address.
// ============================================================================
// Given a free-text branch address, returns Google's STANDARDISED address + precise coordinates + a
// verdict (complete? anything unconfirmed/corrected?). Used by the branch form's "Verify address" so the
// branch ANCHOR — which every attendance geofence + movement trip depends on — sits on a real, precise
// address. Server-side (key IP-restricted, never sent to the client). Best-effort → null on any failure.
// NOT cached (a one-off admin action, not a per-view read).
const { config } = require('../config');
const logger = require('../logger');

const URL = 'https://addressvalidation.googleapis.com/v1:validateAddress';
const TIMEOUT_MS = 8000;

async function fetchWithTimeout(url, options) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), TIMEOUT_MS);
  try {
    return await fetch(url, { ...options, signal: controller.signal });
  } finally {
    clearTimeout(timer);
  }
}

// Validate a free-text address (regionCode defaults 'IN'). Returns a normalised result or null.
async function validateAddress(addressLine, regionCode = 'IN') {
  // The one IP-restricted server key also carries the Address Validation API.
  const key = config.google.geocodeApiKey;
  const line = (addressLine || '').trim();
  if (!key || line.length < 4) return null;
  try {
    const r = await fetchWithTimeout(`${URL}?key=${encodeURIComponent(key)}`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ address: { regionCode, addressLines: [line] } }),
    });
    if (!r.ok) {
      const body = await r.text().catch(() => '');
      logger.warn({ status: r.status, body: body.slice(0, 200) }, '[address-validate] non-OK');
      return null;
    }
    const data = await r.json();
    const result = data.result || {};
    const addr = result.address || {};
    const postal = addr.postalAddress || {};
    const loc = (result.geocode && result.geocode.location) || {};
    const v = result.verdict || {};
    const issues = [];
    if (v.addressComplete !== true) issues.push('The address looks incomplete — add the missing parts.');
    if (v.hasUnconfirmedComponents) issues.push('Some parts could not be confirmed against real records.');
    if (v.hasReplacedComponents) issues.push('Some parts were corrected to their standard form.');
    return {
      formatted: addr.formattedAddress || null,
      address: (Array.isArray(postal.addressLines) && postal.addressLines.join(', ')) || null,
      city: postal.locality || null,
      state: postal.administrativeArea || null,
      pincode: postal.postalCode || null,
      lat: typeof loc.latitude === 'number' ? loc.latitude : null,
      lng: typeof loc.longitude === 'number' ? loc.longitude : null,
      complete: v.addressComplete === true && v.hasUnconfirmedComponents !== true,
      issues,
    };
  } catch (e) {
    logger.warn({ err: e.message }, '[address-validate] failed (soft)');
    return null;
  }
}

module.exports = { validateAddress };
