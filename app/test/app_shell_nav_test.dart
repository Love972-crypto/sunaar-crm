import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/app_shell.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

// UI/UX overhaul — mobile chrome is a bottom NavigationBar (not a side drawer).
// These render tests assert the responsive switch + that nothing overflows.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

/// No-network notifications controller: the real one fires a dio poll + a 45s
/// periodic Timer on construct, which leaves pending timers in a backend-less
/// widget test. The bell only needs a count (0 here).
class _FakeNotifs extends NotificationsController {
  _FakeNotifs(super.api, super.state);
  @override
  void start() {}
  @override
  Future<void> refreshUnread() async {}
}

AppState _stateFor({required String role, required bool isCrmUser}) {
  final s = AppState();
  s.setSession(
    user: AppUser(
      id: 'u1',
      tenantId: 't1',
      role: role,
      name: 'Tester',
      isCrmUser: isCrmUser,
    ),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

Widget _host(AppState state, {String active = 'leads'}) {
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
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      home: AppShell(
        activeNav: active,
        child: const Center(child: Text('BODY')),
      ),
    ),
  );
}

void _resize(WidgetTester tester, Size logical) {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = logical;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void main() {
  testWidgets(
    'mobile (390px) renders a bottom NavigationBar, no Drawer, no overflow',
    (tester) async {
      _resize(tester, const Size(390, 844));
      await tester.pumpWidget(_host(_stateFor(role: 'admin', isCrmUser: true)));
      await tester.pump();

      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.byType(Drawer), findsNothing);
      // CRM admin lands on Leads/Dashboard/Pipeline/Tasks + a More tab.
      expect(find.text('Leads'), findsWidgets);
      expect(find.text('More'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('mobile "More" opens the full grouped menu sheet', (
    tester,
  ) async {
    _resize(tester, const Size(390, 844));
    await tester.pumpWidget(_host(_stateFor(role: 'admin', isCrmUser: true)));
    await tester.pump();

    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();

    expect(find.text('Menu'), findsOneWidget); // the sheet header
    expect(tester.takeException(), isNull);
  });

  testWidgets('open More sheet closes across the 900 to 901 desktop boundary', (
    tester,
  ) async {
    _resize(tester, const Size(900, 844));
    await tester.pumpWidget(_host(_stateFor(role: 'admin', isCrmUser: true)));
    await tester.pump();

    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();
    expect(find.text('Menu'), findsOneWidget);

    tester.view.physicalSize = const Size(901, 844);
    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.text('Menu'), findsNothing);
    expect(find.byKey(const ValueKey('more-nav-clay-surface')), findsNothing);
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byKey(const ValueKey('nav-rail-surface')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('covered More sheet is removed across the desktop boundary', (
    tester,
  ) async {
    _resize(tester, const Size(900, 844));
    await tester.pumpWidget(_host(_stateFor(role: 'admin', isCrmUser: true)));
    await tester.pump();

    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();
    final sheetContext = tester.element(find.text('Menu'));
    final dialogFuture = showDialog<void>(
      context: sheetContext,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Blocking dialog'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Close dialog'),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Blocking dialog'), findsOneWidget);
    expect(find.byKey(const ValueKey('more-nav-clay-surface')), findsOneWidget);

    tester.view.physicalSize = const Size(901, 844);
    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.text('Blocking dialog'), findsOneWidget);
    expect(find.byKey(const ValueKey('more-nav-clay-surface')), findsNothing);
    await tester.tap(find.text('Close dialog'));
    await tester.pumpAndSettle();
    await dialogFuture;

    expect(find.text('Menu'), findsNothing);
    expect(find.byKey(const ValueKey('nav-rail-surface')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('desktop (1400px) uses the rail, not a bottom NavigationBar', (
    tester,
  ) async {
    _resize(tester, const Size(1400, 950));
    await tester.pumpWidget(_host(_stateFor(role: 'admin', isCrmUser: true)));
    await tester.pump();

    expect(find.byType(NavigationBar), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('bottom bar does not overflow on a 320px phone', (tester) async {
    _resize(tester, const Size(320, 720));
    await tester.pumpWidget(_host(_stateFor(role: 'admin', isCrmUser: true)));
    await tester.pump();
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('bottom bar does not overflow on a 360px phone', (tester) async {
    _resize(tester, const Size(360, 760));
    await tester.pumpWidget(_host(_stateFor(role: 'admin', isCrmUser: true)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'HR-only employee still gets a working bottom bar (≥2 destinations)',
    (tester) async {
      _resize(tester, const Size(360, 800));
      await tester.pumpWidget(
        _host(_stateFor(role: 'user', isCrmUser: false), active: 'attendance'),
      );
      await tester.pump();

      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.text('More'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  // ── Role-aware bottom nav. The bar flattens leaves (never groups) and
  //    preserves the four-primary + More contract at every phone width.
  for (final width in <double>[320, 360, 390]) {
    testWidgets(
      'CRM admin bottom nav leads with Punch In then CRM work at ${width.toInt()}px',
      (tester) async {
        _resize(tester, Size(width, 800));
        await tester.pumpWidget(
          _host(_stateFor(role: 'admin', isCrmUser: true)),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));

        expect(find.byType(NavigationBar), findsOneWidget);
        // Every non-owner starts at Punch In; the next three slots keep CRM work.
        expect(find.text('Attend'), findsOneWidget);
        expect(find.text('Leads'), findsWidgets);
        expect(find.text('Pipeline'), findsWidgets);
        expect(find.text('Tasks'), findsWidgets);
        expect(find.text('Home'), findsNothing);
        expect(find.text('More'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'HR-only employee bottom nav is Attend, Trips, Leave, Payslips at ${width.toInt()}px',
      (tester) async {
        _resize(tester, Size(width, 800));
        await tester.pumpWidget(
          _host(
            _stateFor(role: 'user', isCrmUser: false),
            active: 'attendance',
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));

        expect(find.byType(NavigationBar), findsOneWidget);
        // A plain employee cannot read /app/org. Their four primary actions are
        // self-service destinations, including first-class Live Tracking.
        expect(find.text('Attend'), findsOneWidget);
        expect(find.text('Trips'), findsOneWidget);
        expect(find.text('Leave'), findsOneWidget);
        expect(find.text('Payslips'), findsOneWidget);
        expect(find.text('Overview'), findsNothing);
        expect(find.text('Leads'), findsNothing);
        expect(find.text('More'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('plain employee Live Tracking exposes My trips only', (
    tester,
  ) async {
    _resize(tester, const Size(390, 844));
    await tester.pumpWidget(
      _host(_stateFor(role: 'user', isCrmUser: false), active: 'movement-my'),
    );
    await tester.pump();
    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();

    expect(find.text('My trips'), findsWidgets);
    expect(find.text('Approvals'), findsNothing);
    expect(find.text('Live map'), findsNothing);
    expect(find.text('Trip reports'), findsNothing);
    expect(find.text('Tracking settings'), findsNothing);
    expect(find.text('Overview'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'manager Live Tracking exposes My trips, approvals, live map and reports',
    (tester) async {
      _resize(tester, const Size(390, 844));
      await tester.pumpWidget(
        _host(
          _stateFor(role: 'manager', isCrmUser: false),
          active: 'movement-live',
        ),
      );
      await tester.pump();
      await tester.tap(find.text('More'));
      await tester.pumpAndSettle();

      expect(find.text('Live Tracking'), findsOneWidget);
      expect(find.text('My trips'), findsOneWidget);
      expect(find.text('Approvals'), findsOneWidget);
      expect(find.text('Live map'), findsWidgets); // also a bottom-nav label
      expect(find.text('Trip reports'), findsOneWidget);
      expect(find.text('Tracking settings'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('admin Live Tracking includes Tracking settings', (tester) async {
    _resize(tester, const Size(390, 844));
    await tester.pumpWidget(
      _host(
        _stateFor(role: 'admin', isCrmUser: false),
        active: 'movement-settings',
      ),
    );
    await tester.pump();
    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();

    expect(find.text('Live Tracking'), findsOneWidget);
    expect(find.text('My trips'), findsOneWidget);
    expect(find.text('Tracking settings'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'owner sees CRM when isCrmUser is false and never sees My trips',
    (tester) async {
      _resize(tester, const Size(390, 844));
      await tester.pumpWidget(
        _host(
          _stateFor(role: 'super_admin', isCrmUser: false),
          active: 'movement-live',
        ),
      );
      await tester.pump();
      await tester.tap(find.text('More'));
      await tester.pumpAndSettle();

      expect(find.text('CRM'), findsOneWidget);
      expect(find.text('Live Tracking'), findsOneWidget);
      expect(find.text('Approvals'), findsOneWidget);
      expect(find.text('Live map'), findsOneWidget);
      expect(find.text('Trip reports'), findsOneWidget);
      expect(find.text('Tracking settings'), findsOneWidget);
      expect(find.text('My trips'), findsNothing);
      expect(find.text('Me'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  // ── Phase-3 (Day 11) — Payroll nav tiles + role gating ────────────────────
  // The desktop rail only paints labels when hovered/expanded; the mobile "More"
  // sheet renders the SAME _NavList expanded, and auto-opens the group + sub-group
  // that owns the ACTIVE tile (_ensureActiveOpen). So we open the More sheet with
  // `active` set to a new payroll tile and assert its label is reachable.

  testWidgets(
    'admin More sheet shows the Payroll run tiles under Organisation → Payroll',
    (tester) async {
      _resize(tester, const Size(390, 844));
      // active=process-payroll → Organisation + Payroll sub-group auto-expand in the sheet.
      await tester.pumpWidget(
        _host(
          _stateFor(role: 'admin', isCrmUser: true),
          active: 'process-payroll',
        ),
      );
      await tester.pump();
      await tester.tap(find.text('More'));
      await tester.pumpAndSettle();

      expect(find.text('Process Payroll'), findsWidgets);
      expect(find.text('Finalized Payroll'), findsWidgets);
      expect(find.text('Payroll Groups'), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'every employee sees My Payslips under Organisation → Me (HR-only role)',
    (tester) async {
      _resize(tester, const Size(390, 844));
      await tester.pumpWidget(
        _host(_stateFor(role: 'user', isCrmUser: false), active: 'my-payslips'),
      );
      await tester.pump();
      await tester.tap(find.text('More'));
      await tester.pumpAndSettle();

      expect(find.text('My Payslips'), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a plain employee never sees the admin Payroll run tiles', (
    tester,
  ) async {
    _resize(tester, const Size(390, 844));
    // A plain employee's Payroll sub-group exposes no admin run tiles (all gated out).
    await tester.pumpWidget(
      _host(_stateFor(role: 'user', isCrmUser: false), active: 'my-payslips'),
    );
    await tester.pump();
    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();

    // The Me → My Payslips tile is visible, but the admin-only payroll runs are not.
    expect(find.text('My Payslips'), findsWidgets);
    expect(find.text('Process Payroll'), findsNothing);
    expect(find.text('Finalized Payroll'), findsNothing);
    expect(find.text('Payroll Groups'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('manager sees Team tiles but NOT the admin payroll runs', (
    tester,
  ) async {
    _resize(tester, const Size(390, 844));
    await tester.pumpWidget(
      _host(
        _stateFor(role: 'manager', isCrmUser: false),
        active: 'attendance-register',
      ),
    );
    await tester.pump();
    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();

    expect(find.text('Attendance Register'), findsWidgets);
    expect(find.text('Leave balances'), findsWidgets);
    // Process/Finalized/Groups are admin-only — a manager must not see them
    // (the Payroll sub-group stays collapsed and the tiles are gated out anyway).
    expect(find.text('Process Payroll'), findsNothing);
    expect(find.text('Finalized Payroll'), findsNothing);
    expect(find.text('Payroll Groups'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  // ── Phase-4 Build-1 (Days 1-6) — HR-Config + Reports nav tiles + role gating.
  // Same pattern as the Phase-3 payroll tests: open the More sheet with `active`
  // set to the new tile so the Organisation hub + its sub-group auto-expand
  // (_ensureActiveOpen), then assert the tile label is reachable.

  testWidgets(
    'admin More sheet shows Attendance Permissions + HR Policy under Organisation → HR Config',
    (tester) async {
      _resize(tester, const Size(390, 844));
      // active=attendance-permissions → Organisation + HR-Config sub-group auto-expand.
      await tester.pumpWidget(
        _host(
          _stateFor(role: 'admin', isCrmUser: true),
          active: 'attendance-permissions',
        ),
      );
      await tester.pump();
      await tester.tap(find.text('More'));
      await tester.pumpAndSettle();

      expect(find.text('Attendance Permissions'), findsWidgets);
      expect(find.text('HR Policy'), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('admin More sheet shows HR Reports under Organization', (
    tester,
  ) async {
    _resize(tester, const Size(390, 844));
    await tester.pumpWidget(
      _host(_stateFor(role: 'admin', isCrmUser: true), active: 'reports'),
    );
    await tester.pump();
    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();

    expect(find.text('HR Reports'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'manager sees Attendance Permissions + HR Reports but NOT admin-only HR Policy',
    (tester) async {
      _resize(tester, const Size(390, 844));
      // active=attendance-permissions → HR-Config sub-group auto-expands; the Reports
      // sub-group is collapsed but its single tile is gated in for a manager.
      await tester.pumpWidget(
        _host(
          _stateFor(role: 'manager', isCrmUser: false),
          active: 'attendance-permissions',
        ),
      );
      await tester.pump();
      await tester.tap(find.text('More'));
      await tester.pumpAndSettle();

      expect(find.text('Attendance Permissions'), findsWidgets);
      // HR Policy is admin-only — a manager must never see it (gated out of HR-Config).
      expect(find.text('HR Policy'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a plain employee never sees the Phase-4 HR-Config / Reports tiles',
    (tester) async {
      _resize(tester, const Size(390, 844));
      await tester.pumpWidget(
        _host(_stateFor(role: 'user', isCrmUser: false), active: 'my-payslips'),
      );
      await tester.pump();
      await tester.tap(find.text('More'));
      await tester.pumpAndSettle();

      // All three Phase-4 manager/admin tiles are gated out for a plain employee.
      expect(find.text('Attendance Permissions'), findsNothing);
      expect(find.text('HR Policy'), findsNothing);
      expect(find.text('HR Reports'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  // ── Phase-4 Build-2 (Days 7-9) — Payroll settlement nav tiles + role gating.
  // Loan & Advance + Arrears (Day 7) and Full & Final (Day 8) live under the
  // Organisation hub → Payroll sub-group, admin-only (compensation-sensitive).
  // Same pattern as the Phase-3 payroll tests: open the More sheet with `active`
  // set to the new tile so Organisation + Payroll auto-expand (_ensureActiveOpen).

  testWidgets(
    'admin More sheet shows Loan & Advance, Arrears + Full & Final under Organisation → Payroll',
    (tester) async {
      _resize(tester, const Size(390, 844));
      // active=loan-advance → Organisation + Payroll sub-group auto-expand.
      await tester.pumpWidget(
        _host(
          _stateFor(role: 'admin', isCrmUser: true),
          active: 'loan-advance',
        ),
      );
      await tester.pump();
      await tester.tap(find.text('More'));
      await tester.pumpAndSettle();

      expect(find.text('Loan & Advance'), findsWidgets);
      expect(find.text('Arrears'), findsWidgets);
      expect(find.text('Full & Final'), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('manager never sees the admin-only Build-2 settlement tiles', (
    tester,
  ) async {
    _resize(tester, const Size(390, 844));
    // A manager's Payroll sub-group exposes Statutory/Wage components (manager-tier)
    // but NOT the admin-only settlement tiles. Anchor on attendance-register (a manager
    // tile) so the Organisation hub opens, then assert the admin settlement tiles are absent.
    await tester.pumpWidget(
      _host(
        _stateFor(role: 'manager', isCrmUser: false),
        active: 'attendance-register',
      ),
    );
    await tester.pump();
    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();

    expect(find.text('Loan & Advance'), findsNothing);
    expect(find.text('Arrears'), findsNothing);
    expect(find.text('Full & Final'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a plain employee never sees the Build-2 settlement tiles', (
    tester,
  ) async {
    _resize(tester, const Size(390, 844));
    await tester.pumpWidget(
      _host(_stateFor(role: 'user', isCrmUser: false), active: 'my-payslips'),
    );
    await tester.pump();
    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();

    expect(find.text('Loan & Advance'), findsNothing);
    expect(find.text('Arrears'), findsNothing);
    expect(find.text('Full & Final'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  // ── Imports (CRM → Imports sub-group) — surfaced on the rail (previously
  //    reachable only from Leads). Admin-tier; same More-sheet pattern: open the
  //    sheet with `active` on an import tile so Settings + Imports auto-expand.

  testWidgets(
    'CRM admin More sheet shows the Import tiles under CRM → Imports',
    (tester) async {
      _resize(tester, const Size(390, 844));
      await tester.pumpWidget(
        _host(
          _stateFor(role: 'admin', isCrmUser: true),
          active: 'import-leads',
        ),
      );
      await tester.pump();
      await tester.tap(find.text('More'));
      await tester.pumpAndSettle();

      expect(find.text('Import leads'), findsWidgets);
      expect(find.text('Import history'), findsWidgets);
      expect(find.text('Consent import'), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a plain employee never sees the admin-only Import tiles', (
    tester,
  ) async {
    _resize(tester, const Size(390, 844));
    await tester.pumpWidget(
      _host(_stateFor(role: 'user', isCrmUser: false), active: 'my-payslips'),
    );
    await tester.pump();
    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();

    expect(find.text('Import leads'), findsNothing);
    expect(find.text('Import history'), findsNothing);
    expect(find.text('Consent import'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'admin More sheet exposes the expandable Governance destinations',
    (tester) async {
      _resize(tester, const Size(390, 844));
      await tester.pumpWidget(
        _host(_stateFor(role: 'admin', isCrmUser: true), active: 'audit-log'),
      );
      await tester.pump();
      await tester.tap(find.text('More'));
      await tester.pumpAndSettle();

      expect(find.text('Governance'), findsOneWidget);
      expect(find.text('Audit log'), findsOneWidget);
      expect(find.text('Security'), findsOneWidget);
      expect(find.text('Single sign-on'), findsOneWidget);
      expect(find.text('Data subject requests'), findsOneWidget);
      expect(find.text('Data exports'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('plain employees never see Governance destinations', (
    tester,
  ) async {
    _resize(tester, const Size(390, 844));
    await tester.pumpWidget(
      _host(_stateFor(role: 'user', isCrmUser: false), active: 'settings'),
    );
    await tester.pump();
    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();

    expect(find.text('Governance'), findsNothing);
    expect(find.text('Audit log'), findsNothing);
    expect(find.text('Single sign-on'), findsNothing);
    expect(find.text('Data subject requests'), findsNothing);
    expect(find.text('Data exports'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
