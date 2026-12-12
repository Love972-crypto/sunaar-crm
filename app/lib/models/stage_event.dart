/// A pipeline-stage change from `customer_stage_transitions`, returned by
/// `GET /v1/customers/:id` as `stage_transitions`. Stage names aren't joined in
/// V1, so the timeline shows the reason + when it changed.
class StageEvent {
  final String? reason;
  final int? durationMs;
  final DateTime? changedAt;

  const StageEvent({this.reason, this.durationMs, this.changedAt});

  factory StageEvent.fromJson(Map<String, dynamic> j) {
    return StageEvent(
      reason: j['reason'] as String?,
      durationMs: _int(j['duration_ms']),
      changedAt: _date(j['changed_at']),
    );
  }

  static DateTime? _date(Object? raw) =>
      raw is String && raw.isNotEmpty ? DateTime.tryParse(raw) : null;

  /// Parse an integer that node-pg may serialise as a STRING. `duration_ms` is a
  /// Postgres BIGINT, and node-pg returns BIGINT/INT8/NUMERIC as a String (only
  /// INT4 comes back as a JSON number) — so `value as num` THREW a CastError and
  /// crashed the whole 360° detail parse ("Could not load this lead") the moment a
  /// lead had ANY stage history. Tolerate String | num | null.
  static int? _int(Object? raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw is String) return int.tryParse(raw);
    return null;
  }
}
