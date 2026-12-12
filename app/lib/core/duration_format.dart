import 'dart:math' as math;

/// Returns a non-negative elapsed duration for an operational session.
///
/// Server timestamps remain the source of truth. [now] should already be
/// corrected with the latest server clock offset when the API provides one.
/// [authoritativeSeconds] is preferred for a completed/frozen session.
int elapsedSessionSeconds({
  required DateTime? startedAt,
  required DateTime? endedAt,
  required DateTime now,
  int? authoritativeSeconds,
}) {
  if (endedAt != null && authoritativeSeconds != null) {
    return math.max(0, authoritativeSeconds);
  }
  if (startedAt == null) return 0;
  final end = endedAt ?? now;
  return math.max(0, end.toUtc().difference(startedAt.toUtc()).inSeconds);
}

/// Compact field-trip duration used by movement stats and timeline metadata.
/// A just-started trip reads `0 min`; a clock-skew artifact is never exposed as
/// a negative value or a confusing `<1 min` label.
String formatElapsedMinutes(int totalSeconds) {
  final seconds = math.max(0, totalSeconds);
  final minutes = seconds ~/ 60;
  if (minutes < 60) return '$minutes min';
  final hours = minutes ~/ 60;
  final remainder = minutes % 60;
  return remainder == 0 ? '${hours}h' : '${hours}h ${remainder}m';
}
