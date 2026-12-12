import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/attendance_register_filters.dart';
import 'package:anvatrix_crm/core/date_format.dart';
import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/attendance_register.dart';
import 'package:anvatrix_crm/models/branch.dart';
import 'package:anvatrix_crm/models/shift.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/attendance_api.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/shift_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/pages/app/attendance_register_page.dart';
import 'package:anvatrix_crm/widgets/filter_bar.dart';

import 'support/hrms_visual_golden.dart';

// Render tests for the Day-3 Attendance Register / Muster page with a fake
// AttendanceApi/BranchApi — no network, no polling (the page has no timer, so
// takeException() must be null after settle at every breakpoint).

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeAttendanceApi extends AttendanceApi {
  _FakeAttendanceApi({this.data, this.registerError, this.saveResult})
    : super(_DummyClient());
  final AttendanceRegister? data;
  final Object? registerError;
  final BulkAdjustResult? saveResult;

  /// Records the last bulk-adjust payload so a test can assert which cells were sent.
  List<AttendanceAdjustment>? lastSaved;
  _RegisterDayPatch? lastDayPatch;
  _RegisterShiftPatch? lastShiftPatch;

  @override
  Future<AttendanceRegister> register({
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
  }) async {
    if (registerError != null) throw registerError!;
    return data ?? const AttendanceRegister();
  }

  @override
  Future<BulkAdjustResult> bulkAdjust(
    List<AttendanceAdjustment> adjustments,
  ) async {
    lastSaved = adjustments;
    return saveResult ??
        BulkAdjustResult(
          applied: adjustments.length,
          failed: 0,
          results: [
            for (final a in adjustments)
              AttendanceAdjustmentResult(
                userId: a.userId,
                date: a.date,
                ok: true,
              ),
          ],
        );
  }

  @override
  Future<void> updateRegisterDay({
    required String userId,
    required String date,
    DateTime? punchInAt,
    DateTime? punchOutAt,
  }) async {
    lastDayPatch = _RegisterDayPatch(
      userId: userId,
      date: date,
      punchInAt: punchInAt,
      punchOutAt: punchOutAt,
    );
  }

  @override
  Future<void> updateRegisterShift({
    required String userId,
    required String effectiveFrom,
    required String shiftId,
  }) async {
    lastShiftPatch = _RegisterShiftPatch(
      userId: userId,
      effectiveFrom: effectiveFrom,
      shiftId: shiftId,
    );
  }
}

class _RegisterDayPatch {
  const _RegisterDayPatch({
    required this.userId,
    required this.date,
    required this.punchInAt,
    required this.punchOutAt,
  });

  final String userId;
  final String date;
  final DateTime? punchInAt;
  final DateTime? punchOutAt;
}

class _RegisterShiftPatch {
  const _RegisterShiftPatch({
    required this.userId,
    required this.effectiveFrom,
    required this.shiftId,
  });

  final String userId;
  final String effectiveFrom;
  final String shiftId;
}

class _FakeShiftApi extends ShiftApi {
  _FakeShiftApi(this._shifts) : super(_DummyClient());
  final List<Shift> _shifts;

  @override
  Future<ShiftPage> list({
    String? search,
    bool? active,
    int page = 1,
    int limit = 200,
  }) async =>
      ShiftPage(items: _shifts, page: 1, limit: limit, total: _shifts.length);
}

class _FakeBranchApi extends BranchApi {
  _FakeBranchApi(this._branches) : super(_DummyClient());
  final List<Branch> _branches;

  @override
  Future<BranchPage> list({
    String? search,
    bool? active,
    int page = 1,
    int limit = 100,
  }) async => BranchPage(
    items: _branches,
    page: 1,
    limit: limit,
    total: _branches.length,
  );
}

AppState _state({String role = 'admin', String? branchId}) {
  final s = AppState();
  s.setSession(
    user: AppUser(
      id: 'me',
      tenantId: 't1',
      branchId: branchId,
      role: role,
      name: 'Owner',
    ),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

Widget _wrap({
  AttendanceRegister? register,
  Object? registerError,
  BulkAdjustResult? saveResult,
  List<Branch> branches = const [],
  List<Shift> shifts = const [
    Shift(
      id: 's1',
      name: '09:00 AM To 06:00 PM',
      startTime: '09:00',
      endTime: '18:00',
    ),
    Shift(
      id: 's2',
      name: '10:00 AM To 07:00 PM',
      startTime: '10:00',
      endTime: '19:00',
    ),
  ],
  String role = 'admin',
  _FakeAttendanceApi? api,
  ThemeMode themeMode = ThemeMode.light,
  ValueNotifier<AttendanceRegisterFilterState>? filterController,
  DateTime? initialFrom,
  DateTime? initialTo,
}) {
  final state = _state(role: role, branchId: role == 'manager' ? 'br-1' : null);
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<AttendanceApi>.value(
        value:
            api ??
            _FakeAttendanceApi(
              data: register,
              registerError: registerError,
              saveResult: saveResult,
            ),
      ),
      Provider<BranchApi>.value(value: _FakeBranchApi(branches)),
      Provider<ShiftApi>.value(value: _FakeShiftApi(shifts)),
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
      home: HrmsClayScope(
        child: AttendanceRegisterPage(
          filterController: filterController,
          initialFrom: initialFrom,
          initialTo: initialTo,
        ),
      ),
    ),
  );
}

/// Every visual capture goes through this instead of `_wrap` directly.
///
/// The page defaults its range to the CURRENT calendar month, and the range chip
/// is inside the captured area — so a golden taken in one month is red in every
/// other one. `attendance-register-1024-light-table.png` had been failing for
/// exactly that reason, long enough that "one known failure" became the suite's
/// normal state; that is how a second, real failure slips past unnoticed.
///
/// June matches `_sampleRegister()`'s own rows, so the captured chip and the
/// captured table finally agree — before this, the chip read the wall-clock
/// month above rows dated 01-Jun.
///
/// Non-capture tests deliberately keep calling `_wrap` directly: nothing
/// compares their pixels, so the default month is the more faithful thing for
/// them to exercise.
Widget _visualWrap({required ThemeMode themeMode}) => _wrap(
  register: _sampleRegister(),
  themeMode: themeMode,
  initialFrom: DateTime(2026, 6),
  initialTo: DateTime(2026, 6, 30),
);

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

Future<void> _settleSheet(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(milliseconds: 50));
}

AttendanceRegister _sampleRegister() {
  // 2 employees × 3 calendar days, with a mix of codes so a coloured cell renders.
  const days = ['2026-06-01', '2026-06-02', '2026-06-03'];
  return AttendanceRegister(
    from: '2026-06-01',
    to: '2026-06-03',
    days: days,
    rows: [
      MusterRow(
        userId: 'u1',
        name: 'Ramesh Kumar',
        empCode: 'E001',
        branch: 'HQ',
        shiftName: '09:00 AM To 06:00 PM',
        punchInTimes: {'2026-06-01': DateTime(2026, 6, 1, 9, 2)},
        punchOutTimes: {'2026-06-01': DateTime(2026, 6, 1, 18, 4)},
        workedMinutes: {'2026-06-01': 512},
        breakMinutesActual: {'2026-06-01': 30},
        fineAmounts: {'2026-06-01': '100.00'},
        cells: {'2026-06-01': 'FD', '2026-06-02': 'A', '2026-06-03': 'HD'},
        fullDays: 1,
        halfDays: 1,
        absentDays: 1,
      ),
      MusterRow(
        userId: 'u2',
        name: 'Sita Devi',
        empCode: 'E002',
        branch: 'HQ',
        shiftName: '10:00 AM To 07:00 PM',
        punchInTimes: {'2026-06-02': DateTime(2026, 6, 2, 10, 1)},
        punchOutTimes: {'2026-06-02': DateTime(2026, 6, 2, 19, 2)},
        cells: {'2026-06-01': 'WO', '2026-06-02': 'FD', '2026-06-03': 'LWP'},
        fullDays: 1,
        weekOff: 1,
        leaves: 1,
      ),
    ],
  );
}

Finder _tooltipWithMessage(String message) =>
    find.byWidgetPredicate((w) => w is Tooltip && w.message == message);

Finder _rowAction(String label, IconData icon, int index) => find
    .descendant(of: _tooltipWithMessage(label), matching: find.byIcon(icon))
    .at(index);

void main() {
  setUpAll(loadHrmsVisualFonts);

  testWidgets(
    'Muster — desktop renders row-wise names, shift column, status + Download',
    (tester) async {
      _size(tester, const Size(1560, 1000));
      await tester.pumpWidget(_wrap(register: _sampleRegister()));
      await _settle(tester);

      // Page identity belongs to the in-body header; AppShell keeps the frozen
      // logo chrome and must not add a duplicate title/back affordance.
      expect(find.text('Attendance register'), findsOneWidget);
      expect(find.byTooltip('Back'), findsNothing);

      // Employee identity in the frozen first column.
      expect(find.text('Ramesh Kumar'), findsNWidgets(3));
      expect(find.text('Sita Devi'), findsNWidgets(3));
      expect(find.text('SHIFT NAME'), findsOneWidget);
      expect(find.text('09:00 AM To 06:00 PM'), findsNWidgets(3));
      expect(find.text('PUNCH IN'), findsOneWidget);
      expect(find.text('PUNCH OUT'), findsOneWidget);
      expect(find.text('WORKING HOURS'), findsOneWidget);
      expect(find.text('BREAK HOURS'), findsOneWidget);
      expect(find.text('09:02 AM'), findsWidgets);
      expect(find.text('06:04 PM'), findsWidgets);
      expect(find.text('08:32:00'), findsWidgets);
      expect(find.text('00:30:00'), findsWidgets);
      expect(find.text('Rs. 100.00'), findsWidgets);

      // Row-wise status cells render the canonical labels.
      expect(find.text('Present'), findsWidgets);

      // Additional statuses from the row-wise register remain visible.
      expect(find.text('Absent'), findsWidgets);
      expect(find.text('On leave'), findsWidgets);

      // The Download action (label kept on this wide width).
      expect(find.text('Download'), findsOneWidget);
    },
  );

  testWidgets('Muster — mobile shows an infinite card list, not a table', (
    tester,
  ) async {
    _size(tester, const Size(360, 800));
    await tester.pumpWidget(_wrap(register: _sampleRegister()));
    await _settle(tester);

    // Both employees still listed as mobile cards.
    expect(find.text('Ramesh Kumar'), findsWidgets);
    expect(find.text('Sita Devi'), findsWidgets);
    expect(find.text('E001'), findsWidgets);
    expect(find.text('HQ'), findsWidgets);
    expect(find.text('Punch in'), findsWidgets);
    expect(find.text('Punch out'), findsWidgets);
    expect(find.text('Shift name'), findsNothing);
    expect(find.text('Working hours'), findsNothing);
    expect(find.text('Break hours'), findsNothing);
    expect(find.text('Absent'), findsWidgets);
    expect(_tooltipWithMessage('Edit'), findsWidgets);
  });

  testWidgets('Muster - mobile floating filters mirror table header filters', (
    tester,
  ) async {
    _size(tester, const Size(360, 800));
    await tester.pumpWidget(_wrap(register: _sampleRegister()));
    await _settle(tester);

    expect(find.byType(FilterFab), findsOneWidget);
    expect(find.byTooltip('Table filters'), findsNothing);
    await tester.tap(find.byTooltip('Filters'));
    await _settleSheet(tester);

    expect(find.text('Filters'), findsWidgets);
    for (final label in [
      'Emp code',
      'Emp name',
      'Branch',
      'Department',
      'Designation',
      'Shift name',
      'Date',
      'Status',
    ]) {
      expect(find.text(label), findsWidgets);
    }
  });

  testWidgets('Muster owns one shared filter FAB at 320/390 and none at 1024', (
    tester,
  ) async {
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    tester.view.devicePixelRatio = 1;

    for (final width in const [320.0, 390.0, 1024.0]) {
      tester.view.physicalSize = Size(width, 1000);
      await tester.pumpWidget(_wrap(register: _sampleRegister()));
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 400));

      expect(
        find.byType(FilterFab),
        width < 1024 ? findsOneWidget : findsNothing,
      );
      expect(
        find.byType(FloatingActionButton),
        width < 1024 ? findsOneWidget : findsNothing,
      );
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets(
    'Muster shared search + filter predicate is identical at 1024 and 390',
    (tester) async {
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1024, 1000);
      final filters = ValueNotifier<AttendanceRegisterFilterState>(
        const AttendanceRegisterFilterState(
          search: 'Ramesh',
          statuses: {'present'},
        ),
      );
      addTearDown(filters.dispose);

      await tester.pumpWidget(
        _wrap(register: _sampleRegister(), filterController: filters),
      );
      await _settle(tester);

      expect(find.text('Ramesh Kumar'), findsOneWidget);
      expect(find.text('Sita Devi'), findsNothing);
      expect(find.text('Present'), findsWidgets);
      expect(tester.takeException(), isNull);

      tester.view.physicalSize = const Size(390, 1000);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Ramesh Kumar'), findsOneWidget);
      expect(find.text('Sita Devi'), findsNothing);
      expect(find.text('Present'), findsWidgets);
      expect(find.byTooltip('Filters (1)'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Muster — mobile edit icon opens the attendance log drawer', (
    tester,
  ) async {
    _size(tester, const Size(360, 800));
    await tester.pumpWidget(_wrap(register: _sampleRegister()));
    await _settle(tester);

    await tester.tap(_rowAction('Edit', Icons.edit_outlined, 0));
    await _settleSheet(tester);

    expect(find.text('Attendance log'), findsOneWidget);
    expect(find.text('Save attendance'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Muster - 320 dark drawer footer clears the keyboard', (
    tester,
  ) async {
    _size(tester, const Size(320, 1000));
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpWidget(
      _wrap(register: _sampleRegister(), themeMode: ThemeMode.dark),
    );
    await _settle(tester);

    final edit = _rowAction('Edit', Icons.edit_outlined, 0);
    await tester.ensureVisible(edit);
    await tester.tap(edit);
    await _settleSheet(tester);

    tester.view.physicalSize = const Size(320, 640);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    tester.view.viewInsets = const FakeViewPadding(bottom: 260);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final media = MediaQuery.of(
      tester.element(find.byType(AttendanceRegisterPage)),
    );
    expect(
      tester.getRect(find.text('Save attendance')).bottom,
      lessThanOrEqualTo(media.size.height - media.viewInsets.bottom),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Muster — clean (takeException null) at 1560 / 900 / 360', (
    tester,
  ) async {
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1560, 1000);
    await tester.pumpWidget(_wrap(register: _sampleRegister()));
    await _settle(tester);

    const sizes = <Size>[Size(1560, 1000), Size(900, 1000), Size(360, 800)];
    for (final s in sizes) {
      tester.view.physicalSize = s;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      expect(
        tester.takeException(),
        isNull,
        reason:
            'paint/overflow error at ${s.width.toInt()}x${s.height.toInt()}',
      );
    }
  });

  testWidgets('Muster — future-dated rows are hidden (only up to today)', (
    tester,
  ) async {
    _size(tester, const Size(1560, 1000));

    // Dates relative to the REAL clock (the page filters on DateTime.now()), so
    // this stays correct on any run day: yesterday + today must show, tomorrow
    // (future) must be hidden.
    String ymd(DateTime d) =>
        '${d.year.toString().padLeft(4, '0')}-'
        '${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = today.subtract(const Duration(days: 1));
    final tomorrow = today.add(const Duration(days: 1));

    await tester.pumpWidget(
      _wrap(
        register: AttendanceRegister(
          from: ymd(yesterday),
          to: ymd(tomorrow),
          days: [ymd(yesterday), ymd(today), ymd(tomorrow)],
          rows: [
            MusterRow(
              userId: 'u1',
              name: 'Anu Bawa',
              empCode: '001',
              branch: 'Mohali',
              shiftName: '09:00 AM To 06:00 PM',
              cells: {ymd(yesterday): 'A', ymd(today): 'A', ymd(tomorrow): 'A'},
              absentDays: 3,
            ),
          ],
        ),
      ),
    );
    await _settle(tester);

    // Two day-rows (yesterday + today) render; the future row is dropped.
    expect(find.text('Anu Bawa'), findsNWidgets(2));
    expect(find.text(formatDate(ymd(today))), findsOneWidget);
    expect(
      find.text(formatDate(ymd(tomorrow))),
      findsNothing,
      reason: 'future-dated row must not render',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Muster — an empty register → EmptyState', (tester) async {
    _size(tester, const Size(1560, 1000));
    await tester.pumpWidget(
      _wrap(
        register: const AttendanceRegister(
          from: '2026-06-01',
          to: '2026-06-03',
          days: ['2026-06-01', '2026-06-02', '2026-06-03'],
          rows: [],
        ),
      ),
    );
    await _settle(tester);
    expect(find.textContaining('No employees'), findsOneWidget);
  });

  testWidgets('Muster — a load error → retry view', (tester) async {
    _size(tester, const Size(1560, 1000));
    await tester.pumpWidget(
      _wrap(
        registerError: DioException(
          requestOptions: RequestOptions(path: '/v1/attendance/register'),
          type: DioExceptionType.connectionError,
        ),
      ),
    );
    await _settle(tester);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets(
    'Muster — range_too_large shows an inline hint, not the error view',
    (tester) async {
      _size(tester, const Size(1560, 1000));
      await tester.pumpWidget(
        _wrap(
          registerError: DioException(
            requestOptions: RequestOptions(path: '/v1/attendance/register'),
            response: Response(
              requestOptions: RequestOptions(path: '/v1/attendance/register'),
              statusCode: 400,
              data: {'error': 'range_too_large'},
            ),
          ),
        ),
      );
      await _settle(tester);
      // No retry view; an inline nudge instead.
      expect(find.text('Retry'), findsNothing);
      expect(find.textContaining('shorter range'), findsOneWidget);
    },
  );

  // ── edit mode (bulk-adjust, merged in from the deleted page) ─────────────────
  testWidgets(
    'Muster — row actions are edit-only and open the attendance log drawer',
    (tester) async {
      _size(tester, const Size(1900, 1000));
      await tester.pumpWidget(_wrap(register: _sampleRegister()));
      await _settle(tester);
      expect(_tooltipWithMessage('View'), findsNothing);
      expect(find.text('Save changes'), findsNothing);

      await tester.tap(_rowAction('Edit', Icons.edit_outlined, 1));
      await _settleSheet(tester);
      expect(find.text('Attendance log'), findsOneWidget);
      expect(find.text('Save attendance'), findsOneWidget);
      expect(find.text('Quick actions'), findsOneWidget);
      expect(find.text('09:30 AM'), findsNothing);
      expect(find.text('Set status'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Muster — drawer Save updates punch-in/out for that register day',
    (tester) async {
      _size(tester, const Size(1900, 1000));
      final api = _FakeAttendanceApi(data: _sampleRegister());
      await tester.pumpWidget(_wrap(api: api));
      await _settle(tester);

      await tester.tap(
        _rowAction('Edit', Icons.edit_outlined, 0),
      ); // Ramesh, 1 June
      await _settleSheet(tester);
      expect(find.text('09:02 AM'), findsWidgets);
      expect(find.text('06:04 PM'), findsWidgets);
      expect(find.text('Total working hours'), findsOneWidget);
      expect(find.text('08:32:00'), findsWidgets);
      expect(find.text('Break time'), findsOneWidget);
      expect(find.text('00:30:00'), findsWidgets);

      await tester.tap(find.text('09:02 AM').last);
      await tester.pumpAndSettle();
      expect(find.byType(TimePickerDialog), findsOneWidget);
      await tester.tap(find.text('Cancel').last);
      await _settleSheet(tester);

      await tester.tap(find.text('Save attendance'));
      await _settleSheet(tester);

      expect(api.lastDayPatch, isNotNull);
      expect(api.lastDayPatch!.userId, 'u1');
      expect(api.lastDayPatch!.date, '2026-06-01');
      expect(api.lastDayPatch!.punchInAt?.hour, 9);
      expect(api.lastDayPatch!.punchInAt?.minute, 2);
      expect(api.lastDayPatch!.punchOutAt?.hour, 18);
      expect(api.lastDayPatch!.punchOutAt?.minute, 4);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Muster — quick action directly updates the row status', (
    tester,
  ) async {
    _size(tester, const Size(1900, 1000));
    final api = _FakeAttendanceApi(data: _sampleRegister());
    await tester.pumpWidget(_wrap(api: api));
    await _settle(tester);

    await tester.tap(_rowAction('Edit', Icons.edit_outlined, 1));
    await _settleSheet(tester);
    await tester.tap(find.text('Quick actions'));
    await _settle(tester);
    await tester.tap(find.text('Mark full day'));
    await _settleSheet(tester);

    expect(api.lastSaved, isNotNull);
    expect(api.lastSaved!.length, 1);
    expect(api.lastSaved!.single.userId, 'u1');
    expect(api.lastSaved!.single.date, '2026-06-02');
    expect(api.lastSaved!.single.status, 'FD');
    expect(tester.takeException(), isNull);
  });

  testWidgets('Muster — failed quick action keeps drawer open with an error', (
    tester,
  ) async {
    _size(tester, const Size(1900, 1000));
    final api = _FakeAttendanceApi(
      data: _sampleRegister(),
      saveResult: const BulkAdjustResult(
        applied: 0,
        failed: 1,
        results: [
          AttendanceAdjustmentResult(
            userId: 'u1',
            date: '2026-06-02',
            ok: false,
            error: 'out_of_scope',
          ),
        ],
      ),
    );
    await tester.pumpWidget(_wrap(api: api));
    await _settle(tester);

    await tester.tap(_rowAction('Edit', Icons.edit_outlined, 1));
    await _settleSheet(tester);
    await tester.tap(find.text('Quick actions'));
    await _settle(tester);
    await tester.tap(find.text('Mark full day'));
    await _settleSheet(tester);

    expect(find.text('Attendance log'), findsOneWidget);
    expect(find.textContaining('out_of_scope'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Muster - drawer Save shift updates effective-dated shift', (
    tester,
  ) async {
    _size(tester, const Size(1900, 1000));
    final api = _FakeAttendanceApi(data: _sampleRegister());
    await tester.pumpWidget(_wrap(api: api));
    await _settle(tester);

    await tester.tap(_rowAction('Edit', Icons.edit_outlined, 0));
    await _settleSheet(tester);
    expect(find.text('Shift assignment'), findsOneWidget);
    expect(find.text('01-Jun-2026'), findsWidgets);

    await tester.tap(find.text('Save shift'));
    await _settleSheet(tester);

    expect(api.lastShiftPatch, isNotNull);
    expect(api.lastShiftPatch!.userId, 'u1');
    expect(api.lastShiftPatch!.effectiveFrom, '2026-06-01');
    expect(api.lastShiftPatch!.shiftId, 's1');
    expect(tester.takeException(), isNull);
  });

  testWidgets('Muster — a plain employee never sees the Edit toggle', (
    tester,
  ) async {
    _size(tester, const Size(1560, 1000));
    await tester.pumpWidget(_wrap(register: _sampleRegister(), role: 'user'));
    await _settle(tester);
    expect(find.byIcon(Icons.edit_outlined), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('visual capture - attendance register table at 1024 light', (
    tester,
  ) async {
    await runHrmsVisualTest(tester, const Size(1024, 900), () async {
      await tester.pumpWidget(
        hrmsVisualBoundary(
          _visualWrap(themeMode: ThemeMode.light),
        ),
      );
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 30));

      expect(find.text('EMP CODE'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await expectLater(
        hrmsVisualFinder,
        matchesGoldenFile(
          'goldens/hrms/attendance-register-1024-light-table.png',
        ),
      );
    });
  });

  testWidgets('visual capture - attendance register cards at 900 dark', (
    tester,
  ) async {
    await runHrmsVisualTest(tester, const Size(900, 900), () async {
      await tester.pumpWidget(
        hrmsVisualBoundary(
          _visualWrap(themeMode: ThemeMode.dark),
        ),
      );
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 30));

      expect(find.text('EMP CODE'), findsNothing);
      expect(find.text('E001'), findsWidgets);
      expect(_tooltipWithMessage('Edit'), findsWidgets);
      final employeesTop = tester.getTopLeft(find.text('Employees')).dy;
      final presentTop = tester.getTopLeft(find.text('Present').first).dy;
      final absentTop = tester.getTopLeft(find.text('Absent').first).dy;
      final leaveTop = tester.getTopLeft(find.text('Off / leave')).dy;
      expect((employeesTop - presentTop).abs(), lessThan(2));
      expect((absentTop - leaveTop).abs(), lessThan(2));
      expect(absentTop, greaterThan(employeesTop));
      expect(tester.takeException(), isNull);
      await expectLater(
        hrmsVisualFinder,
        matchesGoldenFile(
          'goldens/hrms/attendance-register-900-dark-cards.png',
        ),
      );
    });
  });

  testWidgets('visual capture - attendance register cards at 360 light', (
    tester,
  ) async {
    await runHrmsVisualTest(tester, const Size(360, 844), () async {
      await tester.pumpWidget(
        hrmsVisualBoundary(
          _visualWrap(themeMode: ThemeMode.light),
        ),
      );
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 30));

      expect(find.text('EMP CODE'), findsNothing);
      expect(find.text('E001'), findsWidgets);
      expect(tester.takeException(), isNull);
      await expectLater(
        hrmsVisualFinder,
        matchesGoldenFile(
          'goldens/hrms/attendance-register-360-light-cards.png',
        ),
      );
    });
  });

  testWidgets('visual capture - attendance log side-sheet at 390 dark', (
    tester,
  ) async {
    await runHrmsVisualTest(tester, const Size(390, 844), () async {
      await tester.pumpWidget(
        hrmsVisualBoundary(
          _visualWrap(themeMode: ThemeMode.dark),
        ),
      );
      await _settle(tester);
      final editAction = _rowAction('Edit', Icons.edit_outlined, 0);
      await tester.ensureVisible(editAction);
      await tester.tap(editAction);
      await _settleSheet(tester);

      expect(find.text('Attendance log'), findsOneWidget);
      expect(find.text('Save attendance'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await expectLater(
        hrmsVisualFinder,
        matchesGoldenFile(
          'goldens/hrms/attendance-register-390-dark-log-sheet.png',
        ),
      );
    });
  });

  testWidgets('visual capture - attendance summary table at 1024 light', (
    tester,
  ) async {
    await runHrmsVisualTest(tester, const Size(1024, 900), () async {
      await tester.pumpWidget(
        hrmsVisualBoundary(
          _visualWrap(themeMode: ThemeMode.light),
        ),
      );
      await _settle(tester);
      await tester.ensureVisible(find.text('Summary'));
      await tester.tap(find.text('Summary'));
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 30));

      // Per-employee summary table: the "kitne din present" answer.
      expect(find.text('PRESENT'), findsOneWidget);
      expect(find.text('E001'), findsWidgets);
      expect(tester.takeException(), isNull);
      await expectLater(
        hrmsVisualFinder,
        matchesGoldenFile(
          'goldens/hrms/attendance-register-summary-1024-light-table.png',
        ),
      );
    });
  });

  testWidgets('visual capture - attendance summary cards at 360 light', (
    tester,
  ) async {
    await runHrmsVisualTest(tester, const Size(360, 844), () async {
      await tester.pumpWidget(
        hrmsVisualBoundary(
          _visualWrap(themeMode: ThemeMode.light),
        ),
      );
      await _settle(tester);
      await tester.ensureVisible(find.text('Summary'));
      await tester.tap(find.text('Summary'));
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 30));

      // Compact summary = labelled cards, never a data table (§10.2).
      expect(find.text('PRESENT'), findsNothing);
      // The card shows code + branch on one line ("E001 · HQ"), so match a substring.
      expect(find.textContaining('E001'), findsWidgets);
      expect(find.textContaining('present'), findsWidgets);
      expect(tester.takeException(), isNull);
      await expectLater(
        hrmsVisualFinder,
        matchesGoldenFile(
          'goldens/hrms/attendance-register-summary-360-light-cards.png',
        ),
      );
    });
  });
}
