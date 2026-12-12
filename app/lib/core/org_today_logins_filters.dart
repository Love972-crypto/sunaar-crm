import 'package:flutter/foundation.dart';

import '../models/hr_overview.dart';
import 'date_format.dart';
import 'report_export.dart';

/// Shared source of truth for the Today Logins desktop headers, compact filter
/// sheet/search, and the parent page's filtered CSV snapshot.
@immutable
class OrgTodayLoginsFilterState {
  const OrgTodayLoginsFilterState({
    this.search = '',
    this.employeeCodes = const {},
    this.employeeNames = const {},
    this.designations = const {},
    this.branches = const {},
    this.shifts = const {},
    this.late = const {},
  });

  final String search;
  final Set<String> employeeCodes;
  final Set<String> employeeNames;
  final Set<String> designations;
  final Set<String> branches;
  final Set<String> shifts;
  final Set<String> late;

  int get activeFilterCount =>
      (employeeCodes.isEmpty ? 0 : 1) +
      (employeeNames.isEmpty ? 0 : 1) +
      (designations.isEmpty ? 0 : 1) +
      (branches.isEmpty ? 0 : 1) +
      (shifts.isEmpty ? 0 : 1) +
      (late.isEmpty ? 0 : 1);

  bool get hasConstraints => search.trim().isNotEmpty || activeFilterCount > 0;

  OrgTodayLoginsFilterState copyWith({
    String? search,
    Set<String>? employeeCodes,
    Set<String>? employeeNames,
    Set<String>? designations,
    Set<String>? branches,
    Set<String>? shifts,
    Set<String>? late,
  }) {
    return OrgTodayLoginsFilterState(
      search: search ?? this.search,
      employeeCodes: _copy(employeeCodes ?? this.employeeCodes),
      employeeNames: _copy(employeeNames ?? this.employeeNames),
      designations: _copy(designations ?? this.designations),
      branches: _copy(branches ?? this.branches),
      shifts: _copy(shifts ?? this.shifts),
      late: _copy(late ?? this.late),
    );
  }

  bool matches(HrTodayLogin row) {
    final query = search.trim().toLowerCase();
    if (query.isNotEmpty) {
      final haystack = [
        row.employeeCode,
        row.employeeName,
        row.branchName,
        row.designationName,
        row.shiftName,
        formatTime(row.punchInAt),
      ].join(' ').toLowerCase();
      if (!haystack.contains(query)) return false;
    }
    return _matches(employeeCodes, row.employeeCode) &&
        _matches(employeeNames, row.employeeName) &&
        _matches(designations, row.designationName) &&
        _matches(branches, row.branchName) &&
        _matches(shifts, row.shiftName) &&
        (late.isEmpty || late.contains(row.isLate ? 'late' : 'on_time'));
  }

  List<HrTodayLogin> filter(Iterable<HrTodayLogin> rows) =>
      rows.where(matches).toList(growable: false);

  static String filterKey(String value) {
    final trimmed = value.trim();
    return trimmed.isEmpty ? '__empty__' : trimmed.toLowerCase();
  }

  static Set<String> _copy(Set<String> values) =>
      Set.unmodifiable(values.map(filterKey));

  static bool _matches(Set<String> selected, String value) =>
      selected.isEmpty || selected.contains(filterKey(value));

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is OrgTodayLoginsFilterState &&
          search == other.search &&
          setEquals(employeeCodes, other.employeeCodes) &&
          setEquals(employeeNames, other.employeeNames) &&
          setEquals(designations, other.designations) &&
          setEquals(branches, other.branches) &&
          setEquals(shifts, other.shifts) &&
          setEquals(late, other.late);

  @override
  int get hashCode => Object.hash(
    search,
    Object.hashAllUnordered(employeeCodes),
    Object.hashAllUnordered(employeeNames),
    Object.hashAllUnordered(designations),
    Object.hashAllUnordered(branches),
    Object.hashAllUnordered(shifts),
    Object.hashAllUnordered(late),
  );
}

ReportTable buildOrgTodayLoginsExportTable({
  required Iterable<HrTodayLogin> rows,
  required OrgTodayLoginsFilterState filters,
  required DateTime now,
  required String dateStamp,
}) {
  return ReportTable(
    title: 'Organisation today logins',
    subtitle: dateStamp,
    headers: const [
      'Emp code',
      'Emp name',
      'Designation',
      'Branch',
      'Shift name',
      'Late',
      'Late minutes',
      'Fine',
      'Punch in',
      'Punch out',
      'Timer',
    ],
    rows: filters
        .filter(rows)
        .map((row) => _orgTodayLoginCells(row, now))
        .toList(growable: false),
  );
}

List<String> _orgTodayLoginCells(HrTodayLogin row, DateTime now) => [
  row.employeeCode,
  row.employeeName,
  row.designationName,
  row.branchName,
  row.shiftName,
  row.isLate ? 'Late' : 'On time',
  row.lateMinutes.toString(),
  row.isLate ? 'Rs. ${row.lateFineAmount}' : '',
  formatTime(row.punchInAt),
  formatTime(row.punchOutAt),
  _durationLabel(row.durationUntil(now)),
];

String _durationLabel(Duration? duration) {
  if (duration == null) return '';
  return formatDurationHms(duration.inSeconds);
}

String orgTodayLoginsExportFilename({
  required String dateStamp,
  required bool filtered,
}) => 'organisation-today-logins-$dateStamp${filtered ? '-filtered' : ''}';
