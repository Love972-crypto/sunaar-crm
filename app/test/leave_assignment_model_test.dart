import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/models/leave_assignment.dart';

LeaveAssignment assignment({
  String from = '2026-07-01',
  String? to,
  String? cancelledAt,
  String pattern = 'monthly',
  bool flexible = false,
}) => LeaveAssignment(
  id: 'a1',
  userId: 'u1',
  employeeName: 'Asha Rao',
  entitlementAmount: 4,
  effectiveFrom: from,
  effectiveTo: to,
  cancelledAt: cancelledAt,
  accrualPattern: pattern,
  isFlexibleOff: flexible,
);

void main() {
  final today = DateTime(2026, 7, 11);

  test('bounded assignments are active through their inclusive end date', () {
    final value = assignment(to: '2026-07-31');
    expect(value.stateOn(today), LeaveAssignmentState.active);
    expect(value.stateOn(DateTime(2026, 7, 31)), LeaveAssignmentState.active);
    expect(value.stateOn(DateTime(2026, 8)), LeaveAssignmentState.expired);
    expect(value.overlaps(DateTime(2026, 7, 31), null), isTrue);
    expect(value.overlaps(DateTime(2026, 8), DateTime(2026, 8, 31)), isFalse);
  });

  test('future and cancelled assignments have distinct states', () {
    final future = assignment(from: '2026-08-01');
    expect(future.stateOn(today), LeaveAssignmentState.scheduled);
    expect(future.overlaps(today, DateTime(2026, 7, 31)), isFalse);
    expect(future.overlaps(DateTime(2026, 8), null), isTrue);

    final cancelled = assignment(
      from: '2026-08-01',
      cancelledAt: '2026-07-10T10:00:00.000Z',
    );
    expect(cancelled.stateOn(today), LeaveAssignmentState.cancelled);
    expect(cancelled.overlaps(DateTime(2026, 8), null), isFalse);
  });

  test(
    'snapshot pattern and flexible flag parse independently of type defaults',
    () {
      final value = LeaveAssignment.fromJson({
        'id': 'a1',
        'user_id': 'u1',
        'employee_name': 'Asha Rao',
        'entitlement_amount': '2.00',
        'effective_from': '2026-07-01',
        'accrual_pattern': 'monthly',
        'is_flexible_off': true,
      });
      expect(value.entitlementAmount, 2);
      expect(value.accrualPattern, 'monthly');
      expect(value.isFlexibleOff, isTrue);
    },
  );
}
