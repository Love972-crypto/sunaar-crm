// ============================================================================
// Frozen notification event catalogue (Day 107 · §7.8)
// ============================================================================
// The SINGLE source of truth for every notification `event_type`'s metadata.
// The Day-107 dispatcher (services/notify.js) reads `priority` + `bypassesQuietHours`
// from here, slaSweeper reads `bypassesQuietHours`, and the Flutter mirror
// (notification_prefs.dart kNotifCategories + notifications_panel.dart _iconFor)
// must enumerate the SAME wire strings. Three rules:
//
//   1. CODE STRINGS WIN. Where an event already ships, the wire string here is the
//      one the running code + Flutter already use — NOT the §7.8 spelling. §7.8 spells
//      the SLA event `sla.breach`; the live wire string is `customer.sla_breach`
//      (slaSweeper.js + Flutter mute/icon). Adopting the blueprint spelling would
//      silently un-mute SLA for every existing user, so we keep the code string and
//      treat the blueprint name as a human label only.
//   2. `bypassesQuietHours` is the §7.8 "critical override". Only the dispatcher /
//      sweeper reads it (via notifyPrefs.pushAllowed's `ignoreQuietHours`), so a caller
//      can never forget it. An explicit MUTE still wins even on a bypass event
//      (pushAllowed returns `!muted` when ignoreQuietHours).
//   3. `producer: true` = an event SOURCE exists in the codebase today. The rest are
//      §7.8 events with NO producer yet — listed so the dispatcher catalogue, the
//      Flutter mirror, and future days share ONE enumeration. Do NOT add Flutter
//      icon/mute/route arms for `producer: false` events (that is dead UI for events
//      that never fire).
//
// NOTE: `email.bounced` / `email.complained` (routes/webhooks.js) are Resend webhook
// AUDIT rows in the `email_events` table — NOT notification events — and are
// deliberately ABSENT here to avoid a third naming scheme. §7.8's notification-style
// `email.bounce` (in-app to the sender) has no producer and is listed as deferred.
//
// `channels` is documentation of the §7.8 intent (used to scope future email/SMS work).
// Day 107 delivers PUSH + IN-APP only; the 'email'/'sms' entries are not wired yet.

const HIGH = 'HIGH';
const MED = 'MED';
const LOW = 'LOW';

const EVENT_CATALOGUE = {
  // ── Live request-time events — flow through dispatch() in services/notify.js ──
  'lead.assigned': { priority: HIGH, channels: ['push', 'in_app'], bypassesQuietHours: false, producer: true, label: 'Lead assigned' },
  // 22-Aug-2026 — AI agents: a customer asked for a human (or the agent could not help); the bot paused.
  'ai.handoff': { priority: HIGH, channels: ['push', 'in_app'], bypassesQuietHours: true, producer: true, label: 'AI handoff to human' },
  // 26-Sep-2026 — Meta flagged or restricted the WhatsApp account; the bot switched its WhatsApp replies off.
  'ai.whatsapp_paused': { priority: HIGH, channels: ['push', 'in_app'], bypassesQuietHours: true, producer: true, label: 'WhatsApp AI paused by Meta' },
  'attendance.correction_requested': { priority: HIGH, channels: ['push', 'in_app'], bypassesQuietHours: false, producer: true, label: 'Correction requested' },
  'attendance.correction_decided': { priority: HIGH, channels: ['push', 'in_app'], bypassesQuietHours: false, producer: true, label: 'Correction decided' },
  'leave.leave_requested': { priority: HIGH, channels: ['push', 'in_app'], bypassesQuietHours: false, producer: true, label: 'Leave requested' },
  'leave.leave_decided': { priority: HIGH, channels: ['push', 'in_app'], bypassesQuietHours: false, producer: true, label: 'Leave decided' },
  'call.coaching_feedback': { priority: HIGH, channels: ['push', 'in_app'], bypassesQuietHours: false, producer: true, label: 'Coaching feedback' },
  // Android call-metadata health transition alerts. payload.kind is degraded|recovered
  // and payload.audience is employee|manager; the background sweeper owns delivery.
  'call.sync_health_alert': { priority: HIGH, channels: ['push', 'in_app'], bypassesQuietHours: false, producer: true, label: 'Call sync health alert' },
  // GPStacking Phase 1 — out-of-branch movement request/approval (outcome carried in payload.final_status).
  'movement.movement_requested': { priority: HIGH, channels: ['push', 'in_app'], bypassesQuietHours: false, producer: true, label: 'Movement requested' },
  'movement.movement_decided': { priority: HIGH, channels: ['push', 'in_app'], bypassesQuietHours: false, producer: true, label: 'Movement decided' },
  // GPStacking Phase 4 — watcher alerts (payload.kind: gps_offline | resumed | auto_completed).
  'movement.tracking_alert': { priority: HIGH, channels: ['push', 'in_app'], bypassesQuietHours: false, producer: true, label: 'Movement tracking alert' },
  // Asset custody. Notification payloads carry identifiers and state only;
  // private schema values, serials, attachments and financial amounts stay in
  // the scope-enforced asset APIs.
  'asset.issued': { priority: HIGH, channels: ['push', 'in_app'], bypassesQuietHours: false, producer: true, label: 'Asset assigned' },
  'asset.request_created': { priority: HIGH, channels: ['push', 'in_app'], bypassesQuietHours: false, producer: true, label: 'Asset request created' },
  'asset.request_decided': { priority: HIGH, channels: ['push', 'in_app'], bypassesQuietHours: false, producer: true, label: 'Asset request decided' },
  'asset.recovery_proposed': { priority: HIGH, channels: ['push', 'in_app'], bypassesQuietHours: false, producer: true, label: 'Asset recovery proposed' },
  'asset.recovery_decided': { priority: HIGH, channels: ['push', 'in_app'], bypassesQuietHours: false, producer: true, label: 'Asset recovery decided' },
  // Day 124 — the workflow automation 'escalate' action's in-app + push notification (to the
  // matched customer's assigned agent + branch manager). Background producer (the dispatcher), so
  // it writes the notifications row the sweeper way + post-commit FCM (NOT the request-time dispatch).
  'automation.escalation': { priority: HIGH, channels: ['push', 'in_app'], bypassesQuietHours: false, producer: true, label: 'Escalation' },

  // ── Live background-sweeper events — each sweeper owns its own delivery ──
  // §7.8 calls this 'sla.breach'; the live wire string is 'customer.sla_breach'. Critical override.
  'customer.sla_breach': { priority: HIGH, channels: ['push', 'in_app'], bypassesQuietHours: true, producer: true, label: 'SLA breach' },
  'task.due_now': { priority: HIGH, channels: ['push', 'in_app'], bypassesQuietHours: false, producer: true, label: 'Task due now' },
  'task.due_1h': { priority: MED, channels: ['push', 'in_app'], bypassesQuietHours: false, producer: true, label: 'Task due soon' },
  // Punch reminders are only useful at the exact shift boundary → attendanceReminderSweeper
  // already passes ignoreQuietHours:true; recorded here so the catalogue stays accurate.
  'attendance.punch_in_reminder': { priority: MED, channels: ['push', 'in_app'], bypassesQuietHours: true, producer: true, label: 'Punch-in reminder' },
  'attendance.punch_out_reminder': { priority: MED, channels: ['push', 'in_app'], bypassesQuietHours: true, producer: true, label: 'Punch-out reminder' },

  // ── §7.8 events with NO producer yet — DEFERRED (named future days). `channels` = §7.8 spec. ──
  'call.missed': { priority: HIGH, channels: ['push', 'in_app'], bypassesQuietHours: false, producer: false, label: 'Missed call' },
  'whatsapp.reply': { priority: HIGH, channels: ['push', 'in_app'], bypassesQuietHours: false, producer: false, label: 'WhatsApp reply' },
  'lead.temp_hot': { priority: HIGH, channels: ['push', 'in_app'], bypassesQuietHours: false, producer: false, label: 'Lead turned hot' },
  'task.overdue': { priority: HIGH, channels: ['push', 'in_app', 'email'], bypassesQuietHours: true, producer: false, label: 'Task overdue' },
  'customer.birthday': { priority: MED, channels: ['push', 'in_app'], bypassesQuietHours: false, producer: false, label: 'Customer birthday' },
  'customer.anniversary': { priority: MED, channels: ['push', 'in_app'], bypassesQuietHours: false, producer: false, label: 'Customer anniversary' },
  'lead.bulk_assigned': { priority: MED, channels: ['push', 'in_app'], bypassesQuietHours: false, producer: false, label: 'Leads bulk-assigned' },
  'deal.won': { priority: MED, channels: ['push', 'in_app'], bypassesQuietHours: false, producer: false, label: 'Deal won' },
  'note.mention': { priority: MED, channels: ['push', 'in_app'], bypassesQuietHours: false, producer: false, label: 'Mentioned in a note' },
  // LIVE since 20-Dec-2026: jobs/followupDigestSweeper.js sends the morning "Today's follow-ups"
  // list under this event (it owns its own delivery, like the other sweepers).
  'followup.reminder': { priority: MED, channels: ['push', 'in_app'], bypassesQuietHours: false, producer: true, label: 'Follow-up reminder' },
  'target.milestone': { priority: LOW, channels: ['push', 'in_app'], bypassesQuietHours: false, producer: false, label: 'Target milestone' },
  'email.bounce': { priority: LOW, channels: ['in_app'], bypassesQuietHours: false, producer: false, label: 'Email bounced' },
  'daily.digest': { priority: LOW, channels: ['push'], bypassesQuietHours: false, producer: false, label: 'Daily digest' },
};

// Safe default for any string not in the catalogue: preserve the historical
// "in-app + push, quiet-hours respected, HIGH" behaviour rather than throwing — a strict
// unknown-event guard would regress the moment a new producer ships an as-yet-uncatalogued
// event. HIGH matches the priority the three pre-107 request-time notifiers hardcoded.
const DEFAULT_META = Object.freeze({
  priority: HIGH,
  channels: ['push', 'in_app'],
  bypassesQuietHours: false,
  producer: false,
  label: null,
});

function eventMeta(eventType) {
  return EVENT_CATALOGUE[eventType] || DEFAULT_META;
}

// Convenience for callers that only need the critical-override flag (e.g. slaSweeper).
function bypassesQuietHours(eventType) {
  return eventMeta(eventType).bypassesQuietHours;
}

module.exports = { EVENT_CATALOGUE, DEFAULT_META, eventMeta, bypassesQuietHours };
