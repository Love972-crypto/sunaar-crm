// ============================================================================
// Office-SIM-only call tracking — compliance logic (pure unit, NO DB / NO HTTP).
//
// compliance.js is constants + pure functions, so this exercises the tenant
// master-switch resolver and the regulated-industry default directly. It also
// guards the Day-? refactor that extracted `isRegulatedIndustry` out of
// recordingDisclosureRequired / recordingRetentionDays — those must behave
// EXACTLY as before.
// ============================================================================
const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const {
  officeSimFilteringEnabled,
  isRegulatedIndustry,
  recordingDisclosureRequired,
  recordingRetentionDays,
} = require('../src/services/compliance');

const tenant = (industry, settings) => ({ industry, settings });

describe('isRegulatedIndustry', () => {
  it('true for the three regulated industries (case/space-insensitive)', () => {
    assert.equal(isRegulatedIndustry(tenant('loan_dsa')), true);
    assert.equal(isRegulatedIndustry(tenant('  Collection_NBFC ')), true);
    assert.equal(isRegulatedIndustry(tenant('insurance')), true);
  });
  it('false for a normal industry, missing industry, or null row', () => {
    assert.equal(isRegulatedIndustry(tenant('real_estate')), false);
    assert.equal(isRegulatedIndustry(tenant(null)), false);
    assert.equal(isRegulatedIndustry(null), false);
  });
});

describe('officeSimFilteringEnabled', () => {
  it('defaults ON for a normal tenant', () => {
    assert.equal(officeSimFilteringEnabled(tenant('real_estate')), true);
    assert.equal(officeSimFilteringEnabled(tenant('real_estate', {})), true);
  });
  it('defaults OFF for a regulated tenant (may be obliged to capture all calls)', () => {
    assert.equal(officeSimFilteringEnabled(tenant('insurance')), false);
    assert.equal(officeSimFilteringEnabled(tenant('loan_dsa', {})), false);
  });
  it('explicit admin choice overrides the default in both directions', () => {
    assert.equal(
      officeSimFilteringEnabled(tenant('insurance', { office_sim_filtering_enabled: true })),
      true
    );
    assert.equal(
      officeSimFilteringEnabled(tenant('real_estate', { office_sim_filtering_enabled: false })),
      false
    );
  });
  it('null in settings resets to the industry default', () => {
    assert.equal(
      officeSimFilteringEnabled(tenant('insurance', { office_sim_filtering_enabled: null })),
      false
    );
    assert.equal(
      officeSimFilteringEnabled(tenant('real_estate', { office_sim_filtering_enabled: null })),
      true
    );
  });
});

describe('regulated refactor preserves prior behaviour', () => {
  it('recordingDisclosureRequired: regulated true; normal honours the settings opt-in', () => {
    assert.equal(recordingDisclosureRequired(tenant('insurance')), true);
    assert.equal(recordingDisclosureRequired(tenant('real_estate')), false);
    assert.equal(
      recordingDisclosureRequired(tenant('real_estate', { recording_disclosure_required: true })),
      true
    );
  });
  it('recordingRetentionDays: regulated exempt (null); normal clamps to [30, 3650] default 180', () => {
    assert.equal(recordingRetentionDays(tenant('insurance')), null);
    assert.equal(recordingRetentionDays(tenant('real_estate')), 180);
    assert.equal(recordingRetentionDays(tenant('real_estate', { recording_retention_days: 5 })), 30);
    assert.equal(
      recordingRetentionDays(tenant('real_estate', { recording_retention_days: 99999 })),
      3650
    );
  });
});
