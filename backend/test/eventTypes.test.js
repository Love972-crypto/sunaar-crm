// ============================================================================
// Day 107 — frozen event catalogue (services/eventTypes.js). Pure unit, no DB.
// ============================================================================
// Locks the invariants the Day-107 review insisted on: code wire-strings win over the
// §7.8 spellings, the phantom strings never enter the catalogue, the critical-override
// flag is correct, and unknown events fall back to a safe (non-throwing) default.

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { EVENT_CATALOGUE, DEFAULT_META, eventMeta, bypassesQuietHours } = require('../src/services/eventTypes');

describe('eventTypes — canonical wire strings', () => {
  it('uses the CODE string customer.sla_breach, NOT the §7.8 spelling sla.breach', () => {
    assert.ok(EVENT_CATALOGUE['customer.sla_breach'], 'customer.sla_breach is canonical');
    assert.equal(EVENT_CATALOGUE['sla.breach'], undefined, 'sla.breach must NOT be a wire string');
  });

  it('excludes the phantom strings from the apptask T2 line', () => {
    for (const phantom of ['lead.replied', 'attendance.late', 'leave.approved']) {
      assert.equal(EVENT_CATALOGUE[phantom], undefined, `${phantom} is not a real event`);
    }
  });

  it('excludes the Resend email-audit strings (email_events, not notifications)', () => {
    assert.equal(EVENT_CATALOGUE['email.bounced'], undefined);
    assert.equal(EVENT_CATALOGUE['email.complained'], undefined);
  });
});

describe('eventTypes — critical override (§7.8 quiet-hours bypass)', () => {
  it('only sla.breach + task.overdue bypass quiet hours among the §7.8 set', () => {
    assert.equal(bypassesQuietHours('customer.sla_breach'), true);
    assert.equal(bypassesQuietHours('task.overdue'), true);
    assert.equal(bypassesQuietHours('lead.assigned'), false);
    assert.equal(bypassesQuietHours('task.due_now'), false);
  });
});

describe('eventTypes — behaviour preservation for the pre-107 request-time notifiers', () => {
  it('correction/leave/coaching events stay HIGH + quiet-hours-respected', () => {
    for (const e of [
      'attendance.correction_requested', 'attendance.correction_decided',
      'leave.leave_requested', 'leave.leave_decided', 'call.coaching_feedback',
    ]) {
      assert.equal(eventMeta(e).priority, 'HIGH', `${e} priority`);
      assert.equal(eventMeta(e).bypassesQuietHours, false, `${e} respects quiet hours`);
    }
  });

  it('lead.assigned is a HIGH producer with push+in_app channels', () => {
    const m = eventMeta('lead.assigned');
    assert.equal(m.priority, 'HIGH');
    assert.equal(m.producer, true);
    assert.deepEqual(m.channels, ['push', 'in_app']);
  });
});

describe('eventTypes — unknown events fall back safely (no throw, no strict guard)', () => {
  it('returns the DEFAULT_META for an uncatalogued string', () => {
    const m = eventMeta('something.brand_new');
    assert.equal(m, DEFAULT_META);
    assert.equal(m.priority, 'HIGH');
    assert.equal(m.bypassesQuietHours, false);
  });

  it('the deferred §7.8 events are catalogued but flagged producer:false', () => {
    for (const e of [
      'call.missed', 'whatsapp.reply', 'lead.temp_hot', 'task.overdue',
      'customer.birthday', 'customer.anniversary', 'lead.bulk_assigned', 'deal.won',
      'note.mention', 'target.milestone', 'email.bounce', 'daily.digest',
    ]) {
      assert.ok(EVENT_CATALOGUE[e], `${e} is enumerated`);
      assert.equal(EVENT_CATALOGUE[e].producer, false, `${e} has no producer yet`);
    }
  });

  it('followup.reminder is live: the morning follow-up list produces it', () => {
    const m = eventMeta('followup.reminder');
    assert.equal(m.producer, true);
    assert.equal(m.priority, 'MED');
    assert.deepEqual(m.channels, ['push', 'in_app']);
    assert.equal(m.bypassesQuietHours, false);
  });
});
