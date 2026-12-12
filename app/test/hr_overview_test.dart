import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/models/hr_overview.dart';

/// Pure-Dart parse guard for the Day-4 `GET /v1/dashboard/hr` payload. The
/// company `today` block is flattened to top-level fields, `by_branch` becomes
/// `branches`, and `by_shift` becomes `shifts`; sparse payloads must yield
/// zeros + empty breakdown lists with NO throw. `pending_biometrics` is a
/// documented null stub and must stay null rather than collapsing to a fake 0.
void main() {
  group('HrOverview.fromJson', () {
    test('parses the full payload with branch and shift breakdowns', () {
      final o = HrOverview.fromJson({
        'headcount': 42,
        'today': {'present': 30, 'absent': 5, 'on_leave': 4, 'not_yet': 3},
        'by_branch': [
          {
            'branch_id': 'b1',
            'name': 'Head Office',
            'headcount': 25,
            'present': 20,
            'absent': 2,
            'on_leave': 2,
            'not_yet': 1,
            'on_holiday': 0,
            'weekly_off': 0,
            'late': 4,
          },
          {
            'branch_id': 'b2',
            'name': 'Warehouse',
            'headcount': 17,
            'present': 10,
            'absent': 3,
            'on_leave': 2,
            'not_yet': 2,
            'on_holiday': 0,
            'weekly_off': 0,
            'late': 1,
          },
        ],
        'by_shift': [
          {
            'shift_id': 's1',
            'name': 'General',
            'headcount': 32,
            'present': 24,
            'absent': 4,
            'on_leave': 2,
            'not_yet': 2,
            'on_holiday': 0,
            'weekly_off': 0,
            'late': 3,
          },
          {
            'shift_id': 's2',
            'name': 'Morning',
            'headcount': 10,
            'present': 6,
            'absent': 1,
            'on_leave': 2,
            'not_yet': 1,
            'on_holiday': 0,
            'weekly_off': 0,
            'late': 2,
          },
        ],
        'pending_biometrics': null,
      });

      expect(o.headcount, 42);
      expect(o.present, 30);
      expect(o.absent, 5);
      expect(o.onLeave, 4);
      expect(o.notYet, 3);
      expect(o.liveNotYet, 8);
      expect(o.pendingBiometrics, isNull);

      expect(o.branches, hasLength(2));
      final b = o.branches.first;
      expect(b.branchId, 'b1');
      expect(b.name, 'Head Office');
      expect(b.headcount, 25);
      expect(b.present, 20);
      expect(b.absent, 2);
      expect(b.onLeave, 2);
      expect(b.notYet, 1);
      expect(b.onHoliday, 0);
      expect(b.weeklyOff, 0);
      expect(b.late, 4);
      expect(o.branches[1].name, 'Warehouse');

      expect(o.shifts, hasLength(2));
      final s = o.shifts.first;
      expect(s.shiftId, 's1');
      expect(s.name, 'General');
      expect(s.headcount, 32);
      expect(s.present, 24);
      expect(s.absent, 4);
      expect(s.onLeave, 2);
      expect(s.notYet, 2);
      expect(s.liveNotYet, 6);
      expect(s.onHoliday, 0);
      expect(s.weeklyOff, 0);
      expect(s.late, 3);
      expect(o.shifts[1].name, 'Morning');
    });

    test('a sparse / empty payload parses with zeros and no throw', () {
      late HrOverview o;
      expect(
        () {
          o = HrOverview.fromJson(<String, dynamic>{});
        },
        returnsNormally,
        reason: 'a missing today/by_branch/by_shift must not crash the parse',
      );
      expect(o.headcount, 0);
      expect(o.present, 0);
      expect(o.absent, 0);
      expect(o.onLeave, 0);
      expect(o.notYet, 0);
      expect(o.pendingBiometrics, isNull);
      expect(o.branches, isEmpty);
      expect(o.shifts, isEmpty);
    });

    test(
      'tolerates null today / null by_branch / null by_shift explicitly',
      () {
        final o = HrOverview.fromJson({
          'headcount': 7,
          'today': null,
          'by_branch': null,
          'by_shift': null,
          'pending_biometrics': null,
        });
        expect(o.headcount, 7);
        expect(o.present, 0);
        expect(o.branches, isEmpty);
        expect(o.shifts, isEmpty);
      },
    );

    test(
      'pending_biometrics: a real number parses, garbage/null stays null',
      () {
        expect(
          HrOverview.fromJson({'pending_biometrics': 12}).pendingBiometrics,
          12,
        );
        expect(
          HrOverview.fromJson({'pending_biometrics': '9'}).pendingBiometrics,
          9,
          reason: 'node-pg can serialise a count as a String',
        );
        expect(
          HrOverview.fromJson({'pending_biometrics': 'n/a'}).pendingBiometrics,
          isNull,
        );
        expect(
          HrOverview.fromJson(<String, dynamic>{}).pendingBiometrics,
          isNull,
          reason: 'the stub must read as null, never a fake 0',
        );
      },
    );

    test('counts survive node-pg String serialisation', () {
      final o = HrOverview.fromJson({
        'headcount': '5',
        'today': {
          'present': '3',
          'absent': '1',
          'on_leave': '1',
          'not_yet': '0',
        },
        'by_branch': [
          {
            'branch_id': 'b1',
            'name': 'X',
            'headcount': '5',
            'present': '3',
            'late': '2',
          },
        ],
        'by_shift': [
          {
            'shift_id': 's1',
            'name': 'Morning',
            'headcount': '5',
            'present': '3',
            'absent': '1',
            'late': '2',
          },
        ],
      });
      expect(o.headcount, 5);
      expect(o.present, 3);
      expect(o.absent, 1);
      expect(o.liveNotYet, 1);
      expect(o.branches.first.headcount, 5);
      expect(o.branches.first.present, 3);
      expect(o.branches.first.late, 2);
      expect(o.shifts.first.headcount, 5);
      expect(o.shifts.first.present, 3);
      expect(o.shifts.first.liveNotYet, 1);
      expect(o.shifts.first.late, 2);
    });
  });
}
