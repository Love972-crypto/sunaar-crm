/// Canonical date/time formatters for the whole app UI.
///
/// The app already pins money formatting in `inr_format.dart`; this is the date/time
/// sibling so no widget hand-rolls its own `_fmtDate`/`_fmtTime`/`_mon` (which drifted into
/// `"24 Jun 2026"` / `"1 Jun 2025"` / raw ISO across pages). Use these everywhere a date or
/// time is shown — tables, cards, timelines, reports, chips, tooltips, detail headers.
///
/// All accept an `Object?` (a `DateTime`, an ISO-8601 string, or a `YYYY-MM-DD` date string)
/// and render in the tenant/user-local zone, returning `''` for null/unparseable input so a
/// missing value never paints `null` or throws.
library;

const List<String> _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

final RegExp _dateOnly = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$');

// A bare wall-clock time (a pg TIME / shift `HH:mm[:ss]` string) — no date, no zone.
final RegExp _timeOnly = RegExp(r'^(\d{1,2}):(\d{2})(?::(\d{2}))?$');

/// Coerce a [DateTime] / ISO string / `YYYY-MM-DD` string to a LOCAL [DateTime], or null.
DateTime? _toDate(Object? value) {
  if (value == null) return null;
  if (value is DateTime) return value.toLocal();
  if (value is String) {
    final s = value.trim();
    if (s.isEmpty) return null;
    // A bare DATE column (dob/doa, report day) must be a timezone-stable local date — a pg
    // `DATE` from an IST host serialises as `…T18:30:00Z` and naive parsing shows the day
    // BEFORE. Parse the YYYY-MM-DD prefix into a local DateTime.
    final m = _dateOnly.firstMatch(s);
    if (m != null) {
      return DateTime(
        int.parse(m.group(1)!),
        int.parse(m.group(2)!),
        int.parse(m.group(3)!),
      );
    }
    // A bare `HH:mm` wall-clock string (shift start/end, pg TIME) is timezone-stable —
    // pin it to an arbitrary local date so formatTime can render it as AM/PM (§4.7:
    // no 24-hour time in visible UI). Previously unparseable → returned ''.
    final t = _timeOnly.firstMatch(s);
    if (t != null) {
      final h = int.parse(t.group(1)!);
      final min = int.parse(t.group(2)!);
      if (h > 23 || min > 59) return null;
      return DateTime(2000, 1, 1, h, min, int.tryParse(t.group(3) ?? '') ?? 0);
    }
    return DateTime.tryParse(s)?.toLocal();
  }
  return null;
}

/// `dd-MMM-yyyy` → `24-Jun-2026`. Empty string for null/unparseable.
String formatDate(Object? value) {
  final d = _toDate(value);
  if (d == null) return '';
  return '${d.day.toString().padLeft(2, '0')}-${_months[d.month - 1]}-${d.year}';
}

/// `hh:mm AM/PM` → `07:45 PM`. Empty string for null/unparseable.
String formatTime(Object? value) {
  final d = _toDate(value);
  if (d == null) return '';
  final isPm = d.hour >= 12;
  final h12 = d.hour % 12 == 0 ? 12 : d.hour % 12;
  final mm = d.minute.toString().padLeft(2, '0');
  return '${h12.toString().padLeft(2, '0')}:$mm ${isPm ? 'PM' : 'AM'}';
}

/// Elapsed seconds as zero-padded `HH:mm:ss` → `01:02:03`.
///
/// This is a duration, not a wall-clock time, so hours are never converted to
/// AM/PM and may exceed 23. Negative backend values are displayed as zero.
String formatDurationHms(int totalSeconds) {
  final safeSeconds = totalSeconds < 0 ? 0 : totalSeconds;
  final hours = safeSeconds ~/ 3600;
  final minutes = (safeSeconds % 3600) ~/ 60;
  final seconds = safeSeconds % 60;
  return '${hours.toString().padLeft(2, '0')}:'
      '${minutes.toString().padLeft(2, '0')}:'
      '${seconds.toString().padLeft(2, '0')}';
}

/// `dd-MMM-yyyy, hh:mm AM/PM` → `24-Jun-2026, 07:45 PM`. Empty string for null/unparseable.
String formatDateTime(Object? value) {
  final d = _toDate(value);
  if (d == null) return '';
  return '${formatDate(d)}, ${formatTime(d)}';
}

/// `dd-MMM-yyyy - dd-MMM-yyyy` → `01-Jun-2026 - 24-Jun-2026`. Collapses to the one present
/// side when only one bound is known; empty when neither parses.
String formatDateRange(Object? start, Object? end) {
  final a = formatDate(start);
  final b = formatDate(end);
  if (a.isEmpty) return b;
  if (b.isEmpty) return a;
  return '$a - $b';
}
