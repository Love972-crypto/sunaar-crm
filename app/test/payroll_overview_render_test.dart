import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/payroll_run.dart';
import 'package:anvatrix_crm/pages/app/payroll_overview_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/payroll_run_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/models/user.dart';

import 'support/hrms_visual_golden.dart';

// Render smoke for the Payroll Overview HOME (PayrollOverviewPage). NON-golden on
// purpose: the "This month" label derives from DateTime.now(), so a pixel golden
// would drift monthly. These assert the structure + overflow-safety at desktop /
// mobile in light + dark, all takeException()-clean.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

/// AppShell's bell needs a controller, but the render test must never start the
/// real polling timer or touch the network.
class _FakeNotifs extends NotificationsController {
  _FakeNotifs(super.api, super.state);
  @override
  void start() {}
  @override
  Future<void> refreshUnread() async {}
}

class _FakeRunApi extends PayrollRunApi {
  _FakeRunApi(this.runs) : super(_DummyClient());
  final List<PayrollRun> runs;
  @override
  Future<List<PayrollRun>> list({
    String? status,
    DateTime? periodStartFrom,
    DateTime? periodStartTo,
    String? module,
    String? groupScope,
    int page = 1,
    int limit = 100,
  }) async => runs;
}

AppState _adminState() {
  final s = AppState();
  s.setSession(
    user: const AppUser(id: 'me', tenantId: 't1', role: 'admin', name: 'Owner'),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

String _ymd(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// A current-month run + an older paid run — the page's `_thisMonthRun` matches
/// against the same clock the test uses, so the assertions stay deterministic.
List<PayrollRun> _sampleRuns([DateTime? clock]) {
  final now = clock ?? DateTime.now();
  return [
    PayrollRun(
      id: 'r-cur',
      periodStart: _ymd(DateTime(now.year, now.month, 1)),
      periodEnd: _ymd(DateTime(now.year, now.month + 1, 0)),
      type: 'Monthly Payroll',
      status: 'draft',
      totals: const RunTotals(employeeCount: 12, netPayable: 512000),
    ),
    PayrollRun(
      id: 'r-prev',
      periodStart: _ymd(DateTime(now.year, now.month - 1, 1)),
      periodEnd: _ymd(DateTime(now.year, now.month, 0)),
      type: 'Monthly Payroll',
      status: 'paid',
      totals: const RunTotals(employeeCount: 12, netPayable: 498000),
    ),
  ];
}

Widget _wrap({
  ThemeMode themeMode = ThemeMode.light,
  List<PayrollRun>? runs,
  DateTime? now,
  String workspace = 'overview',
}) {
  final state = _adminState();
  final notifApi = NotificationApi(_DummyClient());
  final notifs = _FakeNotifs(notifApi, state);
  addTearDown(notifs.dispose);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>.value(value: notifs),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
      Provider<PayrollRunApi>.value(
        value: _FakeRunApi(runs ?? _sampleRuns(now)),
      ),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: themeMode,
      home: HrmsClayScope(
        child: PayrollOverviewPage(now: now, workspace: workspace),
      ),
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
  await t.pump(); // fires the post-frame fetch
  await t.pump(const Duration(milliseconds: 50));
  await t.pump(const Duration(milliseconds: 50));
}

void main() {
  setUpAll(loadHrmsVisualFonts);

  for (final size in const [Size(1024, 900), Size(360, 844)]) {
    for (final mode in const [ThemeMode.light, ThemeMode.dark]) {
      testWidgets(
        'Payroll overview overflow-safe at ${size.width.toInt()} ${mode.name}',
        (t) async {
          _size(t, size);
          await t.pumpWidget(_wrap(themeMode: mode));
          await _settle(t);

          expect(find.text('Payroll'), findsWidgets); // in-body page title
          expect(find.text('QUICK ACTIONS'), findsOneWidget);
          expect(
            find.text('Run payroll'),
            findsWidgets,
          ); // action card (+ button)
          expect(find.text('Attendance'), findsOneWidget);
          expect(find.text('RECENT PAYROLL RUNS'), findsOneWidget);
          expect(t.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('Payroll overview — no runs shows the not-started state', (
    t,
  ) async {
    _size(t, const Size(1024, 900));
    await t.pumpWidget(_wrap(runs: const []));
    await _settle(t);

    expect(find.text('Not started'), findsOneWidget);
    expect(find.textContaining('No payroll run started yet'), findsOneWidget);
    expect(find.textContaining('No payroll runs yet'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('Payroll overview — a current-month run shows a status chip', (
    t,
  ) async {
    _size(t, const Size(1024, 900));
    await t.pumpWidget(_wrap());
    await _settle(t);

    // Draft chip on the This-month card (and the recent-runs row for it).
    expect(find.text('Draft'), findsWidgets);
    expect(find.text('EMPLOYEES'), findsWidgets);
    expect(t.takeException(), isNull);
  });

  // Deterministic goldens use an injected clock so the "This month" label
  // (July 2026) never drifts.
  testWidgets('visual capture - payroll overview at 1024 light', (t) async {
    await runHrmsVisualTest(t, const Size(1024, 900), () async {
      await t.pumpWidget(hrmsVisualBoundary(_wrap(now: DateTime(2026, 7, 15))));
      await _settle(t);
      await t.pump(const Duration(milliseconds: 30));

      expect(find.text('July 2026'), findsOneWidget);
      expect(t.takeException(), isNull);
      await expectLater(
        hrmsVisualFinder,
        matchesGoldenFile('goldens/hrms/payroll-overview-1024-light.png'),
      );
    });
  });

  testWidgets('visual capture - payroll overview at 360 light', (t) async {
    await runHrmsVisualTest(t, const Size(360, 844), () async {
      await t.pumpWidget(hrmsVisualBoundary(_wrap(now: DateTime(2026, 7, 15))));
      await _settle(t);
      await t.pump(const Duration(milliseconds: 30));

      expect(find.text('July 2026'), findsOneWidget);
      expect(t.takeException(), isNull);
      await expectLater(
        hrmsVisualFinder,
        matchesGoldenFile('goldens/hrms/payroll-overview-360-light.png'),
      );
    });
  });

  testWidgets('Payroll Setup workspace renders overflow-safe (1024 + 360)', (
    t,
  ) async {
    for (final size in const [Size(1024, 900), Size(360, 844)]) {
      _size(t, size);
      await t.pumpWidget(_wrap(workspace: 'setup'));
      await _settle(t);

      expect(find.text('PAYROLL SETUP'), findsOneWidget);
      expect(find.text('Employee salaries'), findsOneWidget);
      expect(find.text('Payroll groups'), findsOneWidget);
      expect(find.text('Leave types'), findsOneWidget);
      expect(find.text('Setup'), findsWidgets); // active tab label
      expect(t.takeException(), isNull);
    }
  });

  testWidgets('visual capture - payroll setup workspace at 1024 light', (
    t,
  ) async {
    await runHrmsVisualTest(t, const Size(1024, 900), () async {
      await t.pumpWidget(
        hrmsVisualBoundary(
          _wrap(workspace: 'setup', now: DateTime(2026, 7, 15)),
        ),
      );
      await _settle(t);
      await t.pump(const Duration(milliseconds: 30));

      expect(find.text('PAYROLL SETUP'), findsOneWidget);
      expect(t.takeException(), isNull);
      await expectLater(
        hrmsVisualFinder,
        matchesGoldenFile('goldens/hrms/payroll-setup-1024-light.png'),
      );
    });
  });
}
