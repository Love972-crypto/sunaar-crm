import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/attendance_status.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/attendance_register.dart';
import 'package:anvatrix_crm/models/branch.dart';
import 'package:anvatrix_crm/models/shift.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/attendance_register_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/attendance_api.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/shift_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

// HRMS Phase-4 Day-6 — the MUSTER LEGEND FIX. The shipped bug: a backend `PL` (paid-leave)
// cell fell through to `of(null)` → a grey "—" indistinguishable from no-data, and the
// old register legend hardcoded a 6-code list that omitted PL. These tests lock the fix:
//   • musterCodeStyle('PL') resolves to the dedicated `paid_leave` style (never '—'),
//   • that style's colour is DISTINCT from LWP ('leave'),
//   • the shared kMusterLegendCodes is the canonical 7-code key (incl. PL),
//   • the row-wise register still renders PL as the "Paid leave" status while the
//     removed old legend no longer adds standalone code chips.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeAttendanceApi extends AttendanceApi {
  _FakeAttendanceApi(this.data) : super(_DummyClient());
  final AttendanceRegister data;
  @override
  Future<AttendanceRegister> register({
    required String from,
    required String to,
    String? branchId,
    String? employeeId,
  }) async => data;
}

class _FakeBranchApi extends BranchApi {
  _FakeBranchApi() : super(_DummyClient());
  @override
  Future<BranchPage> list({
    String? search,
    bool? active,
    int page = 1,
    int limit = 100,
  }) async =>
      const BranchPage(items: <Branch>[], page: 1, limit: 100, total: 0);
}

class _FakeShiftApi extends ShiftApi {
  _FakeShiftApi() : super(_DummyClient());
  @override
  Future<ShiftPage> list({
    String? search,
    bool? active,
    int page = 1,
    int limit = 200,
  }) async => const ShiftPage(items: <Shift>[], page: 1, limit: 200, total: 0);
}

AppState _state() {
  final s = AppState();
  s.setSession(
    user: AppUser(
      id: 'me',
      tenantId: 't1',
      branchId: null,
      role: 'admin',
      name: 'Owner',
    ),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

Widget _wrap(AttendanceRegister register) {
  final state = _state();
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<AttendanceApi>.value(value: _FakeAttendanceApi(register)),
      Provider<BranchApi>.value(value: _FakeBranchApi()),
      Provider<ShiftApi>.value(value: _FakeShiftApi()),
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
      home: const AttendanceRegisterPage(),
    ),
  );
}

void _size(WidgetTester t, Size s) {
  t.view.physicalSize = s;
  t.view.devicePixelRatio = 1.0;
  addTearDown(() {
    t.view.resetPhysicalSize();
    t.view.resetDevicePixelRatio();
  });
}

Future<void> _settle(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 50));
  await t.pump(const Duration(milliseconds: 50));
}

void main() {
  group('musterCodeStyle PL fix', () {
    test(
      'PL resolves to a distinct paid_leave style — never the "—" fallback',
      () {
        final pl = musterCodeStyle('PL');
        final blank = musterCodeStyle(null);
        final unknown = musterCodeStyle('ZZ');
        // The bug was PL == the grey fallback. It must now be its own labelled style.
        expect(pl.label, 'Paid leave');
        expect(pl.label, isNot(blank.label));
        expect(pl.color, isNot(blank.color));
        expect(pl.color, isNot(unknown.color));
      },
    );

    test('PL colour is distinct from LWP (on leave)', () {
      final pl = musterCodeStyle('PL');
      final lwp = musterCodeStyle('LWP');
      expect(pl.color, isNot(lwp.color));
      expect(pl.label, isNot(lwp.label));
    });

    test('lowercase pl still resolves (case-insensitive)', () {
      expect(musterCodeStyle('pl').label, 'Paid leave');
    });

    test('the paid_leave style is registered on AttendanceStatusStyle', () {
      final s = AttendanceStatusStyle.of('paid_leave');
      expect(s.label, 'Paid leave');
      expect(s.color, isNot(AttendanceStatusStyle.of(null).color));
    });
  });

  group('kMusterLegendCodes', () {
    test(
      'is the canonical 8-code key including PL between WO and LWP + MP after A',
      () {
        expect(kMusterLegendCodes, [
          'FD',
          'HD',
          'A',
          'MP',
          'WO',
          'PL',
          'LWP',
          'H',
        ]);
        expect(kMusterLegendCodes.contains('PL'), isTrue);
        expect(kMusterLegendCodes.contains('MP'), isTrue);
        // Every legend code resolves to a non-fallback style (no code renders as "—").
        final fallback = musterCodeStyle(null).label;
        for (final code in kMusterLegendCodes) {
          expect(
            musterCodeStyle(code).label,
            isNot(fallback),
            reason: '$code must have a real style',
          );
        }
      },
    );
  });

  testWidgets(
    'row-wise register renders PL as a status without old legend chips',
    (t) async {
      _size(t, const Size(1560, 1000));
      await t.pumpWidget(
        _wrap(
          const AttendanceRegister(
            from: '2026-06-01',
            to: '2026-06-02',
            days: ['2026-06-01', '2026-06-02'],
            rows: [
              MusterRow(
                userId: 'u1',
                name: 'Asha Rao',
                empCode: 'E001',
                branch: 'HQ',
                cells: {'2026-06-01': 'PL', '2026-06-02': 'LWP'},
                leaves: 2,
              ),
            ],
          ),
        ),
      );
      await _settle(t);

      // PL still has its own readable status, distinct from LWP's "On leave".
      expect(find.text('Paid leave'), findsWidgets);
      expect(find.text('On leave'), findsWidgets);
      // The old status legend was removed from the register page.
      expect(find.text('PL'), findsNothing);
      expect(t.takeException(), isNull);
    },
  );
}
