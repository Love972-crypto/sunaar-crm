import 'package:flutter/foundation.dart';

import 'report_export.dart';

/// Parent-owned filter state shared by the Attendance Register table, compact
/// filter sheet, and all-matching CSV export.
@immutable
class AttendanceRegisterFilterState {
  const AttendanceRegisterFilterState({
    this.search = '',
    this.employeeCodes = const {},
    this.employeeNames = const {},
    this.branches = const {},
    this.departments = const {},
    this.designations = const {},
    this.shiftNames = const {},
    this.dates = const {},
    this.statuses = const {},
  });

  final String search;
  final Set<String> employeeCodes;
  final Set<String> employeeNames;
  final Set<String> branches;
  final Set<String> departments;
  final Set<String> designations;
  final Set<String> shiftNames;
  final Set<String> dates;
  final Set<String> statuses;

  int get activeFilterCount =>
      (employeeCodes.isEmpty ? 0 : 1) +
      (employeeNames.isEmpty ? 0 : 1) +
      (branches.isEmpty ? 0 : 1) +
      (departments.isEmpty ? 0 : 1) +
      (designations.isEmpty ? 0 : 1) +
      (shiftNames.isEmpty ? 0 : 1) +
      (dates.isEmpty ? 0 : 1) +
      (statuses.isEmpty ? 0 : 1);

  bool get hasConstraints => search.trim().isNotEmpty || activeFilterCount > 0;

  AttendanceRegisterFilterState copyWith({
    String? search,
    Set<String>? employeeCodes,
    Set<String>? employeeNames,
    Set<String>? branches,
    Set<String>? departments,
    Set<String>? designations,
    Set<String>? shiftNames,
    Set<String>? dates,
    Set<String>? statuses,
  }) {
    return AttendanceRegisterFilterState(
      search: search ?? this.search,
      employeeCodes: _copy(employeeCodes ?? this.employeeCodes),
      employeeNames: _copy(employeeNames ?? this.employeeNames),
      branches: _copy(branches ?? this.branches),
      departments: _copy(departments ?? this.departments),
      designations: _copy(designations ?? this.designations),
      shiftNames: _copy(shiftNames ?? this.shiftNames),
      dates: Set.unmodifiable(dates ?? this.dates),
      statuses: _copy(statuses ?? this.statuses),
    );
  }

  bool matchesSearch({
    required String employeeCode,
    required String employeeName,
    required String branch,
    required String department,
    required String designation,
  }) {
    final query = search.trim().toLowerCase();
    if (query.isEmpty) return true;
    return [
      employeeCode,
      employeeName,
      branch,
      department,
      designation,
    ].join(' ').toLowerCase().contains(query);
  }

  bool matchesRecord(AttendanceRegisterExportRow row) {
    return matchesSearch(
          employeeCode: row.employeeCode,
          employeeName: row.employeeName,
          branch: row.branch,
          department: row.department,
          designation: row.designation,
        ) &&
        _matches(employeeCodes, row.employeeCode) &&
        _matches(employeeNames, row.employeeName) &&
        _matches(branches, row.branch) &&
        _matches(departments, row.department) &&
        _matches(designations, row.designation) &&
        _matches(shiftNames, row.shiftName) &&
        (dates.isEmpty || dates.contains(row.dateKey)) &&
        _matches(statuses, row.status);
  }

  static String filterKey(String value) {
    final trimmed = value.trim();
    return trimmed.isEmpty || trimmed == '-'
        ? '__empty__'
        : trimmed.toLowerCase();
  }

  static Set<String> _copy(Set<String> values) =>
      Set.unmodifiable(values.map(filterKey));

  static bool _matches(Set<String> selected, String value) =>
      selected.isEmpty || selected.contains(filterKey(value));

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AttendanceRegisterFilterState &&
          search == other.search &&
          setEquals(employeeCodes, other.employeeCodes) &&
          setEquals(employeeNames, other.employeeNames) &&
          setEquals(branches, other.branches) &&
          setEquals(departments, other.departments) &&
          setEquals(designations, other.designations) &&
          setEquals(shiftNames, other.shiftNames) &&
          setEquals(dates, other.dates) &&
          setEquals(statuses, other.statuses);

  @override
  int get hashCode => Object.hash(
    search,
    Object.hashAllUnordered(employeeCodes),
    Object.hashAllUnordered(employeeNames),
    Object.hashAllUnordered(branches),
    Object.hashAllUnordered(departments),
    Object.hashAllUnordered(designations),
    Object.hashAllUnordered(shiftNames),
    Object.hashAllUnordered(dates),
    Object.hashAllUnordered(statuses),
  );
}

/// One complete employee-day row used by both the filter predicate and export.
@immutable
class AttendanceRegisterExportRow {
  const AttendanceRegisterExportRow({
    required this.employeeCode,
    required this.employeeName,
    required this.branch,
    required this.department,
    required this.designation,
    required this.dateKey,
    required this.date,
    required this.status,
    required this.shiftName,
    required this.shiftStart,
    required this.shiftEnd,
    required this.punchIn,
    required this.punchOut,
    required this.workingHours,
    required this.breakHours,
    required this.fine,
  });

  final String employeeCode;
  final String employeeName;
  final String branch;
  final String department;
  final String designation;
  final String dateKey;
  final String date;
  final String status;
  final String shiftName;
  final String shiftStart;
  final String shiftEnd;
  final String punchIn;
  final String punchOut;
  final String workingHours;
  final String breakHours;
  final String fine;

  List<String> get cells => [
    employeeCode,
    employeeName,
    branch,
    department,
    designation,
    date,
    status,
    shiftName,
    shiftStart,
    shiftEnd,
    punchIn,
    punchOut,
    workingHours,
    breakHours,
    fine,
  ];
}

List<AttendanceRegisterExportRow> filteredAttendanceRegisterRows({
  required Iterable<AttendanceRegisterExportRow> rows,
  required AttendanceRegisterFilterState filters,
}) => rows.where(filters.matchesRecord).toList(growable: false);

ReportTable buildAttendanceRegisterExportTable({
  required String rangeLabel,
  required Iterable<AttendanceRegisterExportRow> rows,
  required AttendanceRegisterFilterState filters,
}) {
  final matching = filteredAttendanceRegisterRows(rows: rows, filters: filters);
  return ReportTable(
    title: 'Attendance register',
    subtitle: rangeLabel,
    headers: const [
      'Emp code',
      'Emp name',
      'Branch',
      'Department',
      'Designation',
      'Date',
      'Status',
      'Shift name',
      'Shift start',
      'Shift end',
      'Punch in',
      'Punch out',
      'Total working hours',
      'Break time',
      'Fine',
    ],
    rows: matching.map((row) => row.cells).toList(growable: false),
  );
}

String attendanceRegisterExportFilename({
  required String from,
  required String to,
  required bool filtered,
  bool summary = false,
}) =>
    'attendance-${summary ? 'summary' : 'register'}-$from-to-$to${filtered ? '-filtered' : ''}';
