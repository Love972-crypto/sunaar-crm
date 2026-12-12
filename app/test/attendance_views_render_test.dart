import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/attendance_month.dart';
import 'package:anvatrix_crm/models/correction.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/attendance_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/pages/app/my_attendance_page.dart';
import 'package:anvatrix_crm/widgets/correction_request_dialog.dart';

// Render tests for the employee attendance view with a fake AttendanceApi.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeAttendanceApi extends AttendanceApi {
  _FakeAttendanceApi({this.month}) : super(_DummyClient());
  final AttendanceMonth? month;
  int? requestedRecordId;
  String? requestedReasonCategory;

  @override
  Future<AttendanceMonth> myMonth(String m) async =>
      month ??
      AttendanceMonth(
        month: m,
        records: const [],
        summary: const AttendanceSummary(),
      );

  @override
  Future<MyCorrections> myCorrections() async =>
      const MyCorrections(corrections: [], cap: CorrectionCap(used: 0, max: 5));

  @override
  Future<CorrectionCap> requestCorrection({
    required int attendanceRecordId,
    DateTime? requestedPunchInAt,
    DateTime? requestedPunchOutAt,
    required String reasonCategory,
    String? reason,
  }) async {
    requestedRecordId = attendanceRecordId;
    requestedReasonCategory = reasonCategory;
    return const CorrectionCap(used: 1, max: 5);
  }
}

AppState _state({String role = 'user', String? branchId}) {
  final s = AppState();
  s.setSession(
    user: AppUser(
      id: 'me',
      tenantId: 't1',
      branchId: branchId,
      role: role,
      name: 'Worker',
    ),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

void _wide(WidgetTester tester) {
  tester.view.physicalSize = const Size(1200, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void _size(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pump(const Duration(milliseconds: 50));
}

Future<void> _settleDialog(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(milliseconds: 50));
}

Widget _wrapMine(
  AttendanceMonth month, {
  _FakeAttendanceApi? api,
  ThemeMode themeMode = ThemeMode.light,
}) {
  final state = _state();
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<AttendanceApi>.value(
        value: api ?? _FakeAttendanceApi(month: month),
      ),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notifApi, state),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: themeMode,
      home: const MyAttendancePage(),
    ),
  );
}

void main() {
  final now = DateTime.now();
  String d(int day) =>
      '${now.year}-${now.month.toString().padLeft(2, '0')}-${day.toString().padLeft(2, '0')}';

  testWidgets('MyAttendancePage — records render a summary card + fine total', (
    tester,
  ) async {
    _wide(tester);
    final month = AttendanceMonth(
      month: '${now.year}-${now.month.toString().padLeft(2, '0')}',
      records: [
        AttendanceRecord(date: d(3), status: 'present'),
        AttendanceRecord(
          date: d(4),
          status: 'late_fined',
          lateFineAmount: '100.00',
        ),
      ],
      summary: const AttendanceSummary(
        presentDays: 1,
        lateDays: 1,
        halfDays: 0,
        recordedDays: 2,
        totalFine: '100.00',
      ),
    );
    await tester.pumpWidget(_wrapMine(month));
    await _settle(tester);
    expect(find.text('This month'), findsOneWidget);
    expect(find.text('₹100.00'), findsOneWidget);
    expect(find.textContaining('recorded'), findsOneWidget);
  });

  testWidgets(
    'MyAttendancePage — an empty month → EmptyState (no blank grid)',
    (tester) async {
      _wide(tester);
      final month = AttendanceMonth(
        month: '${now.year}-${now.month.toString().padLeft(2, '0')}',
        records: const [],
        summary: const AttendanceSummary(),
      );
      await tester.pumpWidget(_wrapMine(month));
      await _settle(tester);
      expect(find.textContaining('No attendance for'), findsOneWidget);
      expect(find.text('This month'), findsNothing);
    },
  );

  for (final config in const [
    (width: 320.0, theme: ThemeMode.light, synthetic: false),
    (width: 1024.0, theme: ThemeMode.dark, synthetic: true),
  ]) {
    testWidgets(
      'attendance day detail uses shared dialog at ${config.width.toInt()} '
      '${config.theme == ThemeMode.dark ? 'dark' : 'light'}',
      (tester) async {
        _size(tester, Size(config.width, 1000));
        final actualDate = d(1);
        final holidayDate = d(2);
        final month = AttendanceMonth(
          month: '${now.year}-${now.month.toString().padLeft(2, '0')}',
          records: [
            AttendanceRecord(
              id: '42',
              date: actualDate,
              status: 'present',
              punchInAt: DateTime(now.year, now.month, 1, 9),
              punchOutAt: DateTime(now.year, now.month, 1, 18),
              workedMinutes: 540,
            ),
          ],
          holidays: [HolidayMark(date: holidayDate, name: 'Founders Day')],
          summary: const AttendanceSummary(recordedDays: 1, presentDays: 1),
        );
        await tester.pumpWidget(_wrapMine(month, themeMode: config.theme));
        await _settle(tester);

        final targetDate = config.synthetic ? holidayDate : actualDate;
        final day = find.byKey(ValueKey('attendance-day-$targetDate'));
        await tester.ensureVisible(day);
        await tester.pump();
        await tester.tap(day);
        await _settleDialog(tester);

        expect(
          find.byKey(
            ValueKey(
              config.synthetic
                  ? 'attendance-synthetic-day-detail'
                  : 'attendance-day-detail',
            ),
          ),
          findsOneWidget,
        );
        expect(find.text(targetDate), findsOneWidget);
        expect(
          find.text(config.synthetic ? 'Holiday · Founders Day' : 'Punched in'),
          findsOneWidget,
        );
        expect(find.byType(BottomSheet), findsNothing);
        expect(find.byType(Dialog), findsNothing);
        expect(find.byType(AlertDialog), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('attendance detail preserves typed correction flow at 320', (
    tester,
  ) async {
    _size(tester, const Size(320, 900));
    addTearDown(tester.view.resetViewInsets);
    final date = d(1);
    final month = AttendanceMonth(
      month: '${now.year}-${now.month.toString().padLeft(2, '0')}',
      records: [
        AttendanceRecord(
          id: '42',
          date: date,
          status: 'present',
          punchInAt: DateTime(now.year, now.month, 1, 9),
          punchOutAt: DateTime(now.year, now.month, 1, 18),
        ),
      ],
      summary: const AttendanceSummary(recordedDays: 1, presentDays: 1),
    );
    final api = _FakeAttendanceApi(month: month);
    await tester.pumpWidget(_wrapMine(month, api: api));
    await _settle(tester);

    final day = find.byKey(ValueKey('attendance-day-$date'));
    await tester.ensureVisible(day);
    await tester.pump();
    await tester.tap(day);
    await _settleDialog(tester);
    await tester.tap(find.text('Request correction'));
    await _settleDialog(tester);

    expect(find.byType(CorrectionRequestDialog), findsOneWidget);
    expect(find.byKey(const ValueKey('attendance-day-detail')), findsNothing);

    tester.view.physicalSize = const Size(320, 640);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final correctionFields = find.descendant(
      of: find.byType(CorrectionRequestDialog),
      matching: find.byType(EditableText),
    );
    await tester.tap(correctionFields.last);
    tester.view.viewInsets = const FakeViewPadding(bottom: 260);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final media = MediaQuery.of(tester.element(find.byType(MyAttendancePage)));
    expect(
      tester.getRect(find.text('Submit')).bottom,
      lessThanOrEqualTo(media.size.height - media.viewInsets.bottom),
    );

    tester.view.resetViewInsets();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Submit'));
    await _settleDialog(tester);

    expect(api.requestedRecordId, 42);
    expect(api.requestedReasonCategory, 'forgot_punch');
    expect(find.byType(CorrectionRequestDialog), findsNothing);
    expect(find.text('Correction requested'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
