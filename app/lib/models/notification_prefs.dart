/// Per-user notification preferences (GET/PUT `/v1/settings/notifications`).
/// `mutedPushEvents` holds the event_types whose PUSH the user turned off; quiet hours
/// suppress push within a window. In-app notifications are unaffected.
class NotificationPrefs {
  const NotificationPrefs({
    this.mutedPushEvents = const [],
    this.quietHoursEnabled = false,
    this.quietStart,
    this.quietEnd,
  });

  final List<String> mutedPushEvents;
  final bool quietHoursEnabled;
  final String? quietStart; // "HH:MM"
  final String? quietEnd;

  factory NotificationPrefs.fromJson(Map<String, dynamic> j) =>
      NotificationPrefs(
        mutedPushEvents: ((j['muted_push_events'] as List?) ?? const [])
            .map((e) => e.toString())
            .toList(),
        quietHoursEnabled: j['quiet_hours_enabled'] == true,
        quietStart: j['quiet_start'] as String?,
        quietEnd: j['quiet_end'] as String?,
      );
}

/// Friendly push categories → the backend event_types each one covers. Toggling a
/// category off mutes ALL its event_types (and on un-mutes them).
const List<({String label, List<String> events})> kNotifCategories = [
  (label: 'Task reminders', events: ['task.due_now', 'task.due_1h']),
  // The once-a-morning "Today's follow-ups" list (20-Dec-2026) — separate from the timed
  // reminders above so someone can keep those and switch only the morning list off.
  (label: 'Morning follow-up list', events: ['followup.reminder']),
  (label: 'SLA breach alerts', events: ['customer.sla_breach']),
  (
    label: 'Attendance reminders',
    events: ['attendance.punch_in_reminder', 'attendance.punch_out_reminder'],
  ),
  (
    label: 'Correction updates',
    events: [
      'attendance.correction_requested',
      'attendance.correction_decided',
    ],
  ),
  (
    label: 'Leave updates',
    events: ['leave.leave_requested', 'leave.leave_decided'],
  ),
  // Day 99 — manager coaching feedback (so an agent can mute it like any other category).
  (label: 'Coaching feedback', events: ['call.coaching_feedback']),
  // Day 107 — lead.assigned: an agent can mute "a new lead was assigned to you" pushes.
  (label: 'Lead assignments', events: ['lead.assigned']),
  // GPStacking Phase 1+4 — out-of-branch movement request/approval + tracking (offline/resumed) alerts.
  (
    label: 'Movement updates',
    events: [
      'movement.movement_requested',
      'movement.movement_decided',
      'movement.tracking_alert',
    ],
  ),
  (
    label: 'Asset custody',
    events: [
      'asset.issued',
      'asset.request_created',
      'asset.request_decided',
      'asset.recovery_proposed',
      'asset.recovery_decided',
    ],
  ),
];
