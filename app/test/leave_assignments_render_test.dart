import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/leave_assignment.dart';
import 'package:anvatrix_crm/models/leave_type.dart';
import 'package:anvatrix_crm/models/managed_user.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/leave_type_api.dart';
import 'package:anvatrix_crm/services/user_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/widgets/leave_assignment_sheet.dart';

String _iso(DateTime value) =>
    '${value.year.toString().padLeft(4, '0')}-'
    '${value.month.toString().padLeft(2, '0')}-'
    '${value.day.toString().padLeft(2, '0')}';

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeUserApi extends UserApi {
  _FakeUserApi() : super(_DummyClient());

  @override
  Future<UserPage> list({
    String? branchId,
    String? departmentId,
    String? designationId,
    String? shiftId,
    String? role,
    String? search,
    String? empCode,
    String? name,
    String? email,
    String? mobile,
    String? status,
    bool? active,
    bool excludeOwner = false,
    bool unassigned = false,
    String? payrollGroupId,
    int page = 1,
    int limit = 200,
    dynamic cancelToken,
  }) async => const UserPage(
    items: [
      ManagedUser(
        id: 'u1',
        name: 'Asha Rao',
        empCode: 'E001',
        branchName: 'HQ',
        email: 'asha@example.com',
      ),
      ManagedUser(
        id: 'u2',
        name: 'Ramesh Kumar With A Long Name',
        empCode: 'EMPLOYEE-000002',
        branchName: 'Manufacturing North',
      ),
    ],
    page: 1,
    limit: 200,
    total: 2,
  );
}

class _FakeLeaveTypeApi extends LeaveTypeApi {
  _FakeLeaveTypeApi() : super(_DummyClient());

  @override
  Future<LeaveAssignmentPage> listAssignments(
    String leaveTypeId, {
    String? search,
    int page = 1,
    int limit = 200,
  }) async {
    final today = DateTime.now();
    return LeaveAssignmentPage(
      items: [
        LeaveAssignment(
          id: 'a1',
          userId: 'u1',
          employeeName: 'Asha Rao',
          employeeCode: 'E001',
          branchName: 'HQ',
          entitlementAmount: 4,
          effectiveFrom: _iso(today.subtract(const Duration(days: 10))),
          effectiveTo: _iso(today.add(const Duration(days: 10))),
          accrualPattern: 'monthly',
          isFlexibleOff: true,
        ),
        LeaveAssignment(
          id: 'a2',
          userId: 'u2',
          employeeName: 'Ramesh Kumar With A Long Name',
          employeeCode: 'EMPLOYEE-000002',
          branchName: 'Manufacturing North',
          entitlementAmount: 2,
          effectiveFrom: _iso(today.add(const Duration(days: 20))),
          accrualPattern: 'monthly',
        ),
        LeaveAssignment(
          id: 'a3',
          userId: 'u3',
          employeeName: 'Previous Employee',
          employeeCode: 'E003',
          entitlementAmount: 4,
          effectiveFrom: _iso(today.subtract(const Duration(days: 30))),
          effectiveTo: _iso(today.subtract(const Duration(days: 20))),
          accrualPattern: 'monthly',
        ),
      ],
      page: 1,
      limit: 200,
      total: 3,
    );
  }
}

const _type = LeaveType(
  id: 'lt1',
  key: 'FLEX_OFF',
  name: 'Flexible Off',
  isPaid: true,
  isActive: true,
  defaultAnnualQuota: 48,
  defaultEntitlementAmount: 4,
  accrualPattern: 'monthly',
  isFlexibleOff: true,
  assignedCount: 1,
);

Widget _host({required bool dark}) => MultiProvider(
  providers: [
    Provider<UserApi>.value(value: _FakeUserApi()),
    Provider<LeaveTypeApi>.value(value: _FakeLeaveTypeApi()),
  ],
  child: MaterialApp(
    theme: buildAppTheme(),
    darkTheme: buildDarkTheme(),
    themeMode: dark ? ThemeMode.dark : ThemeMode.light,
    home: const HrmsClayScope(child: LeaveAssignmentSheet(leaveType: _type)),
  ),
);

void _size(WidgetTester tester, double width) {
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void main() {
  for (final width in const [320.0, 360.0, 390.0, 768.0, 1024.0, 1440.0]) {
    for (final dark in const [false, true]) {
      testWidgets(
        'assignment states are overflow-safe at ${width.toInt()}px ${dark ? 'dark' : 'light'}',
        (tester) async {
          _size(tester, width);
          await tester.pumpWidget(_host(dark: dark));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 80));

          expect(find.text('Assign Flexible Off'), findsOneWidget);
          expect(find.text('4 / month'), findsOneWidget);
          expect(find.text('Payroll flexible off'), findsNWidgets(2));
          expect(find.text('Assign employees'), findsOneWidget);
          expect(find.text('Choose employees'), findsWidgets);
          expect(find.text('Days per month'), findsOneWidget);
          expect(find.text('Currently assigned'), findsOneWidget);
          expect(find.text('E001'), findsOneWidget);
          expect(find.text('Asha Rao'), findsOneWidget);

          await tester.scrollUntilVisible(
            find.text('EMPLOYEE-000002'),
            250,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pump();
          expect(find.text('Scheduled'), findsWidgets);
          expect(find.text('EMPLOYEE-000002'), findsOneWidget);
          expect(find.text('Ramesh Kumar With A Long Name'), findsOneWidget);
          expect(find.text('1 assignment'), findsWidgets);

          await tester.scrollUntilVisible(
            find.text('Previous Employee'),
            300,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pump();
          expect(find.text('History'), findsOneWidget);
          expect(find.text('Previous Employee'), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
