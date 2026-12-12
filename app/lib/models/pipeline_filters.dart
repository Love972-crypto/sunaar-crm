/// How the pipeline "Date added" filter is expressed (Day-19 T3).
enum DateRangeMode { any, last7, last30, last90, custom }

/// Active filters for the pipeline board. [none] shows everything. Maps to the
/// `GET /v1/customers` query params: [assignedToMe] → `assigned_to=me`,
/// [createdFrom]/[createdTo] → `created_from`/`created_to`, [source] → `source`.
/// Kept UI-agnostic so the API layer takes plain params, not this model.
class PipelineFilters {
  const PipelineFilters({
    this.assignedToMe = false,
    this.dateMode = DateRangeMode.any,
    this.customFrom,
    this.customTo,
    this.source,
  });

  final bool assignedToMe;
  final DateRangeMode dateMode;
  final DateTime? customFrom; // only for DateRangeMode.custom (inclusive)
  final DateTime? customTo; // only for DateRangeMode.custom (inclusive)
  final String? source; // null/empty = any source

  static const PipelineFilters none = PipelineFilters();

  bool get _dateActive =>
      dateMode != DateRangeMode.any &&
      !(dateMode == DateRangeMode.custom &&
          customFrom == null &&
          customTo == null);

  bool get _sourceActive => source != null && source!.isNotEmpty;

  bool get isActive => assignedToMe || _dateActive || _sourceActive;

  /// How many filters are active — drives the count badge on the Filters button.
  int get activeCount =>
      (assignedToMe ? 1 : 0) + (_dateActive ? 1 : 0) + (_sourceActive ? 1 : 0);

  static DateTime _daysAgo(int n) {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day).subtract(Duration(days: n));
  }

  /// `created_from` for the API (inclusive lower bound), or null for "any time".
  DateTime? get createdFrom => switch (dateMode) {
        DateRangeMode.any => null,
        DateRangeMode.last7 => _daysAgo(7),
        DateRangeMode.last30 => _daysAgo(30),
        DateRangeMode.last90 => _daysAgo(90),
        DateRangeMode.custom => customFrom,
      };

  /// `created_to` for the API (inclusive upper bound) — only for a custom range.
  DateTime? get createdTo =>
      dateMode == DateRangeMode.custom ? customTo : null;
}
