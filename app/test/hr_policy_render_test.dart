import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/hr_policy_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/config_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/settings_list.dart';

// Render tests for the Phase-4 Day-2 HR Policy screen. Fake ConfigApi, no network.
// Mounts the page DIRECTLY via MultiProvider (no GoRoute). Timed pump() — NEVER
// pumpAndSettle (BrandLoadingView carries a repeating animation).

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

/// A baseline policy = exactly today's behaviour (R8/R13): corrections on, OT off,
/// auto-approve unset, photo-punch on, daily-wage default = calendar_days.
HrPolicy _baseline() => HrPolicy.fromJson(const {
  'corrections_enabled': true,
  'correction_max_per_month': 5,
  'correction_window_days': 7,
  'correction_auto_approve_max_min': null,
  'overtime_enabled': false,
  'overtime_threshold_min': null,
  'overtime_pre_approval': false,
  'overtime_monthly_cap_hours': null,
  'compoff_enabled': false,
  'photo_punch_enabled': true,
  'daily_wage_basis_default': 'calendar_days',
});

class _FakeConfigApi extends ConfigApi {
  _FakeConfigApi({this.policy, this.loadError, this.onPatch})
    : super(_DummyClient());
  final HrPolicy? policy;
  final Object? loadError;
  final void Function(Map<String, Object?> args)? onPatch;

  @override
  Future<HrPolicy> getHrPolicy() async {
    if (loadError != null) throw loadError!;
    return policy ?? _baseline();
  }

  @override
  Future<HrPolicy> updateHrPolicy({
    bool? correctionsEnabled,
    int? correctionMaxPerMonth,
    int? correctionWindowDays,
    int? correctionAutoApproveMaxMin,
    bool clearAutoApprove = false,
    bool? overtimeEnabled,
    int? overtimeThresholdMin,
    bool clearOvertimeThreshold = false,
    bool? overtimePreApproval,
    int? overtimeMonthlyCapHours,
    bool clearOvertimeCap = false,
    bool? compoffEnabled,
    bool? photoPunchEnabled,
    String? dailyWageBasisDefault,
  }) async {
    onPatch?.call({
      'corrections_enabled': correctionsEnabled,
      'correction_max_per_month': correctionMaxPerMonth,
      'correction_window_days': correctionWindowDays,
      'correction_auto_approve_max_min': correctionAutoApproveMaxMin,
      'clear_auto_approve': clearAutoApprove,
      'overtime_enabled': overtimeEnabled,
      'overtime_threshold_min': overtimeThresholdMin,
      'overtime_pre_approval': overtimePreApproval,
      'overtime_monthly_cap_hours': overtimeMonthlyCapHours,
    });
    return policy ?? _baseline();
  }
}

AppState _state({String role = 'admin'}) {
  final s = AppState();
  s.setSession(
    user: AppUser(id: 'me', tenantId: 't1', role: role, name: 'Boss'),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

Widget _wrap(Widget page, {String role = 'admin', _FakeConfigApi? api}) {
  final state = _state(role: role);
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<ConfigApi>.value(value: api ?? _FakeConfigApi()),
      // AppShell's top-bar + bottom-nav read these — supply the same minimal set the
      // other AppShell-wrapped render tests use (settings/corrections).
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notifApi, state),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(theme: buildAppTheme(), home: page),
  );
}

void _wide(WidgetTester tester) {
  tester.view.physicalSize = const Size(1200, 2000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void _compact(WidgetTester tester) {
  tester.view.physicalSize = const Size(390, 1200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

// Let the async fetch (didChangeDependencies → getHrPolicy) settle. Timed pumps —
// NEVER pumpAndSettle (BrandLoadingView animates forever).
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 60));
  await tester.pump(const Duration(milliseconds: 60));
}

void main() {
  testWidgets('renders row-wise policy sections after load', (tester) async {
    _wide(tester);
    await tester.pumpWidget(_wrap(const HrPolicyPage()));
    await _settle(tester);

    expect(find.text('HR Policy'), findsOneWidget);
    expect(find.text('Corrections'), findsOneWidget);
    expect(find.text('Overtime'), findsOneWidget);
    expect(find.byType(SettingsListSection), findsNWidgets(2));
    expect(find.text('Late-fine ladder'), findsNothing);
    expect(find.text('Leave types'), findsNothing);
    expect(find.text('Statutory & wage basis'), findsNothing);
  });

  testWidgets('compact width keeps the HR Policy list renderable', (
    tester,
  ) async {
    _compact(tester);
    await tester.pumpWidget(_wrap(const HrPolicyPage()));
    await _settle(tester);

    expect(find.byType(ListView), findsWidgets);
    expect(find.byType(SettingsListSection), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('duplicate nav shortcut cards are hidden from HR Policy', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(_wrap(const HrPolicyPage()));
    await _settle(tester);

    // These settings already have first-class nav destinations.
    expect(find.text('Edit in Payroll Groups'), findsNothing);
    expect(find.text('Edit in Shifts'), findsNothing);
    expect(find.text('Open Leave'), findsNothing);
    expect(find.text('Photo on punch'), findsNothing);
    expect(find.text('Default daily-wage basis'), findsNothing);
  });

  testWidgets('baseline: corrections on, cap 5 / window 7 prefilled', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(_wrap(const HrPolicyPage()));
    await _settle(tester);

    // The cap + window fields prefill from the loaded snapshot (default behaviour).
    expect(find.widgetWithText(TextField, '5'), findsWidgets);
    expect(find.widgetWithText(TextField, '7'), findsWidgets);
    // The live-effect helper sentence reflects the current cap.
    expect(
      find.textContaining('up to 5 corrections per calendar month'),
      findsOneWidget,
    );
    expect(find.text('Save corrections'), findsOneWidget);
  });

  testWidgets('a non-default policy (corrections off, custom cap) renders', (
    tester,
  ) async {
    _wide(tester);
    final custom = HrPolicy.fromJson(const {
      'corrections_enabled': false,
      'correction_max_per_month': 3,
      'correction_window_days': 14,
      'correction_auto_approve_max_min': null,
      'overtime_enabled': true,
      'overtime_threshold_min': 60,
      'overtime_pre_approval': true,
      'overtime_monthly_cap_hours': null,
      'compoff_enabled': false,
      'photo_punch_enabled': true,
      'daily_wage_basis_default': 'fixed_26',
    });
    await tester.pumpWidget(
      _wrap(const HrPolicyPage(), api: _FakeConfigApi(policy: custom)),
    );
    await _settle(tester);

    // Corrections OFF → the cap/window fields are hidden, the off-state helper shows.
    expect(find.textContaining('cannot file new corrections'), findsOneWidget);
    // Overtime ON → its threshold field is visible with the loaded value.
    expect(find.widgetWithText(TextField, '60'), findsWidgets);
  });

  testWidgets('admin sees Save buttons; a plain member does not (read-only)', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(_wrap(const HrPolicyPage(), role: 'user'));
    await _settle(tester);

    // Cards still render for a member (read-only), but no editable Save action.
    expect(find.text('Corrections'), findsOneWidget);
    expect(find.text('Save corrections'), findsNothing);
    expect(find.text('Save overtime'), findsNothing);
    expect(find.text('Read-only'), findsOneWidget);
  });

  testWidgets('R13: cap=0 shows an inline range error and blocks save', (
    tester,
  ) async {
    _wide(tester);
    var patched = false;
    await tester.pumpWidget(
      _wrap(
        const HrPolicyPage(),
        api: _FakeConfigApi(onPatch: (_) => patched = true),
      ),
    );
    await _settle(tester);

    // Clear the cap field and enter 0 — the client validator must reject it.
    final capField = find.widgetWithText(TextField, '5').first;
    await tester.enterText(capField, '0');
    await tester.pump();

    await tester.tap(find.text('Save corrections'));
    await tester.pump();

    expect(find.text('Must be at least 1'), findsOneWidget);
    expect(patched, isFalse, reason: 'a cap=0 must never reach the PATCH');
  });

  testWidgets('a load failure shows an error + Retry (no blank editable form)', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        const HrPolicyPage(),
        api: _FakeConfigApi(
          loadError: DioException(
            requestOptions: RequestOptions(path: '/v1/settings/hr-policy'),
            response: Response(
              requestOptions: RequestOptions(path: '/v1/settings/hr-policy'),
              statusCode: 500,
            ),
          ),
        ),
      ),
    );
    await _settle(tester);

    expect(find.text('Couldn\'t load HR policy'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    // The form must NOT be present (saving a blank would PATCH nulls over real data).
    expect(find.text('Save corrections'), findsNothing);
  });
}
