import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/models/attendance_register.dart';

/// Pure-Dart parse guard for the Phase-2 muster (Day 2). The page (Day 3) reads a wide
/// employee×day grid through these models, so a single null/numeric cell value or a
/// missing `summary`/`cells` on a sparse month must NEVER crash the parse — every field
/// defaults instead. Also pins the code→style adapter labels (no colour literals).
void main() {
  // A representative Day-1 payload: 2 employees, mixed statuses, merged (multi-branch),
  // with one employee in a half-day-leave month (a record beats leave → FD/HD, an
  // approved-leave working day with no record → one LWP cell).
  Map<String, dynamic> sampleRegister() => {
    'from': '2026-06-01',
    'to': '2026-06-05',
    'branches': [
      {'id': 'b1', 'name': 'HQ'},
      {'id': 'b2', 'name': 'Pune'},
    ],
    'days': [
      '2026-06-01',
      '2026-06-02',
      '2026-06-03',
      '2026-06-04',
      '2026-06-05',
    ],
    'rows': [
      {
        'user_id': 'u1',
        'name': 'Asha Rao',
        'emp_code': 'E-001',
        'branch': {'id': 'b1', 'name': 'HQ'},
        'department': 'Sales',
        'designation': 'Executive',
        'shift_id': 's-old',
        'shift_name': '09:00 AM To 06:00 PM',
        'shift_ids': {'2026-06-05': 's-new'},
        'shift_names': {'2026-06-05': '11:00 AM To 08:00 PM'},
        'shift_start_times': {'2026-06-05': '11:00'},
        'shift_end_times': {'2026-06-05': '20:00'},
        'punch_in_times': {'2026-06-01': '2026-06-01T09:02:00'},
        'punch_out_times': {'2026-06-01': '2026-06-01T18:04:00'},
        'worked_minutes': {'2026-06-01': 512},
        'break_minutes_actual': {'2026-06-01': '30'},
        'fine_amounts': {'2026-06-01': '50.00', '2026-06-02': 0},
        'cells': {
          '2026-06-01': 'FD',
          '2026-06-02': 'HD',
          '2026-06-03': 'A',
          '2026-06-04': 'WO',
          '2026-06-05': 'H',
        },
        'summary': {
          'full': 1,
          'half': 1,
          'absent': 1,
          'week_off': 1,
          'leave': 0,
          'holiday': 1,
        },
      },
      {
        'user_id': 'u2',
        'name': 'Bilal Khan',
        'emp_code': 'E-002',
        'branch': {'id': 'b2', 'name': 'Pune'},
        'department': 'Ops',
        'designation': 'Manager',
        'shiftName': '10:00 AM To 07:00 PM',
        'punchInTimes': {'2026-06-04': '2026-06-04T10:01:00'},
        'punchOutTimes': {'2026-06-04': '2026-06-04T19:02:00'},
        'cells': {
          '2026-06-01': 'LWP',
          '2026-06-02': 'LWP',
          // 06-03 future/non-elapsed → no cell (blank).
          '2026-06-04': 'FD',
          '2026-06-05': 'WO',
        },
        'summary': {
          'full': 1,
          'half': 0,
          'absent': 0,
          'week_off': 1,
          'leave': 2,
          'holiday': 0,
        },
      },
    ],
  };

  group('AttendanceRegister.fromJson', () {
    test('parses the axis + every employee row of a mixed-status matrix', () {
      final reg = AttendanceRegister.fromJson(sampleRegister());

      expect(reg.from, '2026-06-01');
      expect(reg.to, '2026-06-05');
      // Single-branch `branch` is absent on a merged payload → branchName is null.
      expect(reg.branchName, isNull);
      expect(reg.days, [
        '2026-06-01',
        '2026-06-02',
        '2026-06-03',
        '2026-06-04',
        '2026-06-05',
      ]);
      expect(reg.rows, hasLength(2));
    });

    test('cells round-trip and codeOn() reads the per-day code', () {
      final reg = AttendanceRegister.fromJson(sampleRegister());
      final asha = reg.rows[0];

      expect(asha.userId, 'u1');
      expect(asha.name, 'Asha Rao');
      expect(asha.empCode, 'E-001');
      expect(asha.branch, 'HQ'); // branch:{id,name} flattened to the name
      expect(asha.department, 'Sales');
      expect(asha.designation, 'Executive');
      expect(asha.shiftName, '09:00 AM To 06:00 PM');
      expect(asha.shiftId, 's-old');
      expect(asha.shiftNameOn('2026-06-01'), '09:00 AM To 06:00 PM');
      expect(asha.shiftIdOn('2026-06-05'), 's-new');
      expect(asha.shiftNameOn('2026-06-05'), '11:00 AM To 08:00 PM');
      expect(asha.shiftStartTimeOn('2026-06-05'), '11:00');
      expect(asha.shiftEndTimeOn('2026-06-05'), '20:00');
      expect(reg.rows[1].shiftName, '10:00 AM To 07:00 PM');
      expect(asha.punchInOn('2026-06-01')?.hour, 9);
      expect(asha.punchOutOn('2026-06-01')?.minute, 4);
      expect(asha.workedMinutesOn('2026-06-01'), 512);
      expect(asha.breakMinutesOn('2026-06-01'), 30);
      expect(asha.fineAmountOn('2026-06-01'), '50.00');
      expect(asha.fineAmountOn('2026-06-02'), '');
      expect(reg.rows[1].punchInOn('2026-06-04')?.hour, 10);

      expect(asha.cells, {
        '2026-06-01': 'FD',
        '2026-06-02': 'HD',
        '2026-06-03': 'A',
        '2026-06-04': 'WO',
        '2026-06-05': 'H',
      });
      expect(asha.codeOn('2026-06-01'), 'FD');
      expect(asha.codeOn('2026-06-05'), 'H');
      // A blank/future day (Bilal's 06-03) is simply absent → null.
      expect(reg.rows[1].codeOn('2026-06-03'), isNull);
    });

    test('whole-day summary totals parse and reconcile with emitted cells', () {
      final reg = AttendanceRegister.fromJson(sampleRegister());
      final asha = reg.rows[0];
      final bilal = reg.rows[1];

      expect(asha.fullDays, 1);
      expect(asha.halfDays, 1);
      expect(asha.absentDays, 1);
      expect(asha.weekOff, 1);
      expect(asha.leaves, 0);
      expect(asha.holidays, 1);

      // The half-day-leave row: two approved-leave working days → leave == 2 (integer).
      expect(bilal.leaves, 2);
      expect(bilal.fullDays, 1);

      // Every emitted cell is counted exactly once in the row summary.
      for (final r in reg.rows) {
        final byCode = <String, int>{};
        for (final c in r.cells.values) {
          byCode[c] = (byCode[c] ?? 0) + 1;
        }
        expect(r.fullDays, byCode['FD'] ?? 0);
        expect(r.halfDays, byCode['HD'] ?? 0);
        expect(r.absentDays, byCode['A'] ?? 0);
        expect(r.weekOff, byCode['WO'] ?? 0);
        expect(r.leaves, byCode['LWP'] ?? 0);
        expect(r.holidays, byCode['H'] ?? 0);
      }
    });

    test('summary totals tolerate string counts from node-pg', () {
      final reg = AttendanceRegister.fromJson({
        'rows': [
          {
            'summary': {
              'full': '2',
              'half': '1',
              'absent': '3',
              'week_off': '4',
              'leave': '5',
              'holiday': '6',
            },
          },
        ],
      });

      final row = reg.rows.single;
      expect(row.fullDays, 2);
      expect(row.halfDays, 1);
      expect(row.absentDays, 3);
      expect(row.weekOff, 4);
      expect(row.leaves, 5);
      expect(row.holidays, 6);
    });

    test(
      'half-day leave accounting preserves fractional absence and leave',
      () {
        final reg = AttendanceRegister.fromJson({
          'rows': [
            {
              'summary': {'absent': '0.5', 'leave': 0.5},
            },
          ],
        });

        final row = reg.rows.single;
        expect(row.absentDays, 0.5);
        expect(row.leaves, 0.5);
      },
    );

    test('single-branch payload surfaces branchName from branch.name', () {
      final reg = AttendanceRegister.fromJson({
        'from': '2026-06-01',
        'to': '2026-06-02',
        'branch': {'id': 'b1', 'name': 'HQ'},
        'days': ['2026-06-01', '2026-06-02'],
        'rows': const [],
      });
      expect(reg.branchName, 'HQ');
      expect(reg.rows, isEmpty);
    });
  });

  group('sparse / empty-month safety (must not throw)', () {
    test('a row with no cells/summary/strings yields {} + zeros', () {
      late MusterRow row;
      expect(
        () {
          row = MusterRow.fromJson(<String, dynamic>{});
        },
        returnsNormally,
        reason: 'a sparse employee row must parse without throwing',
      );

      expect(row.userId, '');
      expect(row.name, '');
      expect(row.empCode, '');
      expect(row.branch, '');
      expect(row.department, '');
      expect(row.designation, '');
      expect(row.shiftName, '');
      expect(row.punchInTimes, isEmpty);
      expect(row.punchOutTimes, isEmpty);
      expect(row.workedMinutes, isEmpty);
      expect(row.breakMinutesActual, isEmpty);
      expect(row.cells, isEmpty);
      expect(row.codeOn('2026-06-01'), isNull);
      expect(row.fullDays, 0);
      expect(row.halfDays, 0);
      expect(row.absentDays, 0);
      expect(row.weekOff, 0);
      expect(row.leaves, 0);
      expect(row.holidays, 0);
    });

    test('null cell value / numeric value / null branch do not crash', () {
      late MusterRow row;
      expect(() {
        row = MusterRow.fromJson({
          'user_id': 'u9',
          'name': 'Sparse Sam',
          'branch': null, // no branch object
          'shift': {'name': 'General'},
          'punch_in_times': {
            '2026-06-01': null,
            '2026-06-02': 'bad-time',
            '2026-06-03': '2026-06-03T09:00:00',
          },
          'worked_minutes': {
            '2026-06-01': null,
            '2026-06-02': 'bad-number',
            '2026-06-03': '480',
          },
          'break_minutes_actual': {'2026-06-03': 45},
          'fine_amounts': {'2026-06-03': 'Rs. 25.00', '2026-06-04': null},
          'cells': {
            '2026-06-01': null, // null value — a blind cast would throw here
            '2026-06-02': 1, // numeric value — coerced to its string form
            '2026-06-03': 'FD',
          },
          // no `summary` key at all
        });
      }, returnsNormally);

      expect(row.branch, '');
      expect(row.shiftName, 'General');
      expect(row.punchInTimes, {'2026-06-03': DateTime(2026, 6, 3, 9)});
      expect(row.workedMinutes, {'2026-06-03': 480});
      expect(row.breakMinutesActual, {'2026-06-03': 45});
      expect(row.fineAmounts, {'2026-06-03': '25.00'});
      expect(row.cells['2026-06-01'], '');
      expect(row.cells['2026-06-02'], '1');
      expect(row.cells['2026-06-03'], 'FD');
      expect(row.fullDays, 0);
    });

    test('a fully empty register parses to empty days/rows', () {
      late AttendanceRegister reg;
      expect(() {
        reg = AttendanceRegister.fromJson(<String, dynamic>{});
      }, returnsNormally);

      expect(reg.from, '');
      expect(reg.to, '');
      expect(reg.branchName, isNull);
      expect(reg.days, isEmpty);
      expect(reg.rows, isEmpty);
    });
  });

  group('musterCodeStyle adapter', () {
    test('maps each code to the canonical AttendanceStatusStyle label', () {
      expect(musterCodeStyle('FD').label, 'Present');
      expect(musterCodeStyle('HD').label, 'Half day');
      expect(musterCodeStyle('A').label, 'Absent');
      expect(musterCodeStyle('WO').label, 'Weekly off');
      expect(musterCodeStyle('LWP').label, 'On leave');
      expect(musterCodeStyle('H').label, 'Holiday');
    });

    test('is case-insensitive', () {
      expect(musterCodeStyle('fd').label, 'Present');
      expect(musterCodeStyle('lwp').label, 'On leave');
      expect(musterCodeStyle('h').label, 'Holiday');
    });

    test(
      'an unknown / null / blank code falls back to the "—" placeholder',
      () {
        expect(musterCodeStyle(null).label, '—');
        expect(musterCodeStyle('').label, '—');
        expect(musterCodeStyle('??').label, '—');
        expect(musterCodeStyle('XX').label, '—');
      },
    );
  });
}
