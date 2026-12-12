import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/core/attendance_register_filters.dart';
import 'package:anvatrix_crm/core/org_today_logins_filters.dart';
import 'package:anvatrix_crm/core/report_export.dart';
import 'package:anvatrix_crm/models/hr_overview.dart';

void main() {
  group('Attendance Register filtered CSV parity', () {
    const matching = AttendanceRegisterExportRow(
      employeeCode: 'E001',
      employeeName: 'Ramesh Kumar',
      branch: 'HQ',
      department: 'Sales',
      designation: 'Executive',
      dateKey: '2026-07-11',
      date: '11-Jul-2026',
      status: 'Present',
      shiftName: 'General',
      shiftStart: '09:00 AM',
      shiftEnd: '06:00 PM',
      punchIn: '09:02 AM',
      punchOut: '06:04 PM',
      workingHours: '08:32:00',
      breakHours: '00:30:00',
      fine: '100.00',
    );
    const other = AttendanceRegisterExportRow(
      employeeCode: 'E002',
      employeeName: 'Sita Devi',
      branch: 'Pune',
      department: 'Support',
      designation: 'Manager',
      dateKey: '2026-07-12',
      date: '12-Jul-2026',
      status: 'Absent',
      shiftName: 'Morning',
      shiftStart: '08:00 AM',
      shiftEnd: '05:00 PM',
      punchIn: '-',
      punchOut: '-',
      workingHours: '00:00:00',
      breakHours: '00:00:00',
      fine: '',
    );

    test('search and every one of the eight filters use one predicate', () {
      final constraints = <String, AttendanceRegisterFilterState>{
        'search': const AttendanceRegisterFilterState(search: 'ramesh'),
        'Emp code': const AttendanceRegisterFilterState().copyWith(
          employeeCodes: {'E001'},
        ),
        'Emp name': const AttendanceRegisterFilterState().copyWith(
          employeeNames: {'Ramesh Kumar'},
        ),
        'Branch': const AttendanceRegisterFilterState().copyWith(
          branches: {'HQ'},
        ),
        'Department': const AttendanceRegisterFilterState().copyWith(
          departments: {'Sales'},
        ),
        'Designation': const AttendanceRegisterFilterState().copyWith(
          designations: {'Executive'},
        ),
        'Shift name': const AttendanceRegisterFilterState().copyWith(
          shiftNames: {'General'},
        ),
        'Date': const AttendanceRegisterFilterState().copyWith(
          dates: {'2026-07-11'},
        ),
        'Status': const AttendanceRegisterFilterState().copyWith(
          statuses: {'Present'},
        ),
      };

      for (final entry in constraints.entries) {
        final rows = filteredAttendanceRegisterRows(
          rows: const [matching, other],
          filters: entry.value,
        );
        expect(rows, const [matching], reason: entry.key);
      }
    });

    test(
      'combined constraints are intersected and counted by filter group',
      () {
        final filters = const AttendanceRegisterFilterState(search: 'hq')
            .copyWith(
              employeeCodes: {'E001'},
              employeeNames: {'Ramesh Kumar'},
              branches: {'HQ'},
              departments: {'Sales'},
              designations: {'Executive'},
              shiftNames: {'General'},
              dates: {'2026-07-11'},
              statuses: {'Present'},
            );

        expect(filters.activeFilterCount, 8);
        expect(filters.hasConstraints, isTrue);
        expect(
          filteredAttendanceRegisterRows(
            rows: const [matching, other],
            filters: filters,
          ),
          const [matching],
        );
        expect(
          filteredAttendanceRegisterRows(
            rows: const [matching, other],
            filters: filters.copyWith(statuses: {'Absent'}),
          ),
          isEmpty,
        );
      },
    );

    test('export includes every matching row beyond the 50-row UI window', () {
      final source = [
        for (var index = 0; index < 75; index++)
          _attendanceRow(
            code: 'E${index.toString().padLeft(3, '0')}',
            branch: index < 60 ? 'HQ' : 'Pune',
          ),
      ];
      final filters = const AttendanceRegisterFilterState().copyWith(
        branches: {'HQ'},
      );
      final table = buildAttendanceRegisterExportTable(
        rangeLabel: '01-Jul-2026 to 12-Jul-2026',
        rows: source,
        filters: filters,
      );

      expect(table.rows, hasLength(60));
      expect(table.rows.last.first, 'E059');
      expect(table.headers, containsAll(['Shift start', 'Shift end', 'Fine']));
      expect(
        attendanceRegisterExportFilename(
          from: '2026-07-01',
          to: '2026-07-12',
          filtered: true,
        ),
        'attendance-register-2026-07-01-to-2026-07-12-filtered',
      );
      expect(
        attendanceRegisterExportFilename(
          from: '2026-07-01',
          to: '2026-07-12',
          filtered: false,
        ),
        'attendance-register-2026-07-01-to-2026-07-12',
      );
    });

    test('CSV formula guard applies to every exported attendance cell', () {
      final rows = [
        _attendanceRow(code: '=1+1', name: '+SUM(A1:A2)'),
        _attendanceRow(code: '-2+3', name: '@cmd'),
      ];
      final csv = reportCsv(
        buildAttendanceRegisterExportTable(
          rangeLabel: '11-Jul-2026',
          rows: rows,
          filters: const AttendanceRegisterFilterState(),
        ),
      );

      for (final unsafe in ['=1+1', '+SUM(A1:A2)', '-2+3', '@cmd']) {
        expect(csv, contains('"\'$unsafe"'));
      }
    });
  });

  group('Organisation Today Logins filtered CSV parity', () {
    final now = DateTime(2026, 7, 13, 12);
    final matching = HrTodayLogin(
      userId: 'u1',
      employeeCode: 'E001',
      employeeName: 'Riya Sharma',
      designationName: 'Sales Executive',
      shiftName: 'General',
      branchName: 'HQ Bengaluru',
      attendanceStatus: 'late_fined',
      lateMinutes: 12,
      lateFineAmount: '25.00',
      punchInAt: DateTime(2026, 7, 13, 9, 58, 57),
    );
    final other = HrTodayLogin(
      userId: 'u2',
      employeeCode: 'E002',
      employeeName: 'Amit Verma',
      designationName: 'Support',
      shiftName: 'Morning',
      branchName: 'Pune Office',
      attendanceStatus: 'present',
      punchInAt: DateTime(2026, 7, 13, 8),
      punchOutAt: DateTime(2026, 7, 13, 11),
    );

    test('search and every one of the six filters use one predicate', () {
      final constraints = <String, OrgTodayLoginsFilterState>{
        'search': const OrgTodayLoginsFilterState(search: 'riya'),
        'Emp code': const OrgTodayLoginsFilterState().copyWith(
          employeeCodes: {'E001'},
        ),
        'Emp name': const OrgTodayLoginsFilterState().copyWith(
          employeeNames: {'Riya Sharma'},
        ),
        'Designation': const OrgTodayLoginsFilterState().copyWith(
          designations: {'Sales Executive'},
        ),
        'Branch': const OrgTodayLoginsFilterState().copyWith(
          branches: {'HQ Bengaluru'},
        ),
        'Shift': const OrgTodayLoginsFilterState().copyWith(
          shifts: {'General'},
        ),
        'Late': const OrgTodayLoginsFilterState().copyWith(late: {'late'}),
      };

      for (final entry in constraints.entries) {
        expect(entry.value.filter([matching, other]), [
          matching,
        ], reason: entry.key);
      }
    });

    test(
      'combined filters intersect and export uses the supplied timer instant',
      () {
        final filters = const OrgTodayLoginsFilterState(search: '09:58')
            .copyWith(
              employeeCodes: {'E001'},
              employeeNames: {'Riya Sharma'},
              designations: {'Sales Executive'},
              branches: {'HQ Bengaluru'},
              shifts: {'General'},
              late: {'late'},
            );
        final table = buildOrgTodayLoginsExportTable(
          rows: [matching, other],
          filters: filters,
          now: now,
          dateStamp: '2026-07-13',
        );

        expect(filters.activeFilterCount, 6);
        expect(table.rows, hasLength(1));
        expect(table.rows.single.last, '02:01:03');
        expect(
          filters.copyWith(late: {'on_time'}).filter([matching, other]),
          isEmpty,
        );
      },
    );

    test('export includes every matching row beyond the 50-row UI window', () {
      final source = [
        for (var index = 0; index < 75; index++)
          HrTodayLogin(
            userId: 'u$index',
            employeeCode: 'E${index.toString().padLeft(3, '0')}',
            employeeName: 'Employee $index',
            designationName: 'Executive',
            shiftName: 'General',
            branchName: index < 60 ? 'HQ Bengaluru' : 'Pune Office',
            attendanceStatus: 'present',
            punchInAt: DateTime(2026, 7, 13, 9),
          ),
      ];
      final filters = const OrgTodayLoginsFilterState().copyWith(
        branches: {'HQ Bengaluru'},
      );
      final table = buildOrgTodayLoginsExportTable(
        rows: source,
        filters: filters,
        now: now,
        dateStamp: '2026-07-13',
      );

      expect(table.rows, hasLength(60));
      expect(table.rows.last.first, 'E059');
      expect(
        orgTodayLoginsExportFilename(dateStamp: '2026-07-13', filtered: true),
        'organisation-today-logins-2026-07-13-filtered',
      );
      expect(
        orgTodayLoginsExportFilename(dateStamp: '2026-07-13', filtered: false),
        'organisation-today-logins-2026-07-13',
      );
    });

    test('CSV formula guard applies to every Today Logins export cell', () {
      final formulaRow = HrTodayLogin(
        employeeCode: '=1+1',
        employeeName: '+SUM(A1:A2)',
        designationName: '-2+3',
        branchName: '@cmd',
        shiftName: 'General',
        punchInAt: DateTime(2026, 7, 13, 9),
      );
      final csv = reportCsv(
        buildOrgTodayLoginsExportTable(
          rows: [formulaRow],
          filters: const OrgTodayLoginsFilterState(),
          now: now,
          dateStamp: '2026-07-13',
        ),
      );

      for (final unsafe in ['=1+1', '+SUM(A1:A2)', '-2+3', '@cmd']) {
        expect(csv, contains('"\'$unsafe"'));
      }
    });
  });
}

AttendanceRegisterExportRow _attendanceRow({
  required String code,
  String name = 'Employee',
  String branch = 'HQ',
}) {
  return AttendanceRegisterExportRow(
    employeeCode: code,
    employeeName: name,
    branch: branch,
    department: 'Sales',
    designation: 'Executive',
    dateKey: '2026-07-11',
    date: '11-Jul-2026',
    status: 'Present',
    shiftName: 'General',
    shiftStart: '09:00 AM',
    shiftEnd: '06:00 PM',
    punchIn: '09:00 AM',
    punchOut: '06:00 PM',
    workingHours: '09:00:00',
    breakHours: '00:00:00',
    fine: '',
  );
}
