import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:visibility_detector/visibility_detector.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/app_shell.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/auth_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/integration_status_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/help_drawer.dart';
import 'package:anvatrix_crm/widgets/app_navigation_visual.dart';

/// App-chrome render guards.
///
/// Mobile (≤900px) now uses a bottom [NavigationBar] (not a side drawer): up to 4
/// role-aware primary destinations + a "More" tab that opens the full grouped
/// menu sheet (the same `_NavList` the desktop rail uses). Desktop (>900px) keeps
/// the collapsible floating rail.
///
/// These tests assert: nothing overflows while painting the bar / rail / sheet,
/// and the role-gated five-group structure is intact: Organization, CRM, Live
/// Tracking, Integration, Settings, with a role-aware bottom nav.
void main() {
  AppUser admin() => const AppUser(
    id: 'u1',
    tenantId: 't1',
    role: 'admin',
    name: 'Ada Admin',
    isCrmUser: true,
  );

  // A plain employee (role 'user', non-CRM). CRM tiles (isCrmOnly) and the
  // manager-tier Overview/Team/Employees/Payroll/HR-Config entries are gated out.
  // They keep Organization self-service, My trips, and Settings only.
  AppUser employee() => const AppUser(
    id: 'u0',
    tenantId: 't1',
    role: 'user',
    name: 'Uma User',
    isCrmUser: false,
  );

  // Routed harness: a real GoRouter so a nav-item tap (context.go) resolves to a
  // sentinel screen. We set the user WITHOUT tokens (updateCurrentUser) so
  // isAuthenticated stays false → the notification poll timer never starts.
  Widget host({
    AppUser? user,
    String activeNav = 'leads',
    IntegrationStatusController? integrationStatus,
    ThemeMode themeMode = ThemeMode.light,
    bool clayScope = false,
  }) {
    final appState = AppState();
    if (user != null) appState.updateCurrentUser(user);
    final api = ApiClient(appState);

    Widget shellRoute(String nav, String body) {
      final shell = AppShell(
        activeNav: nav,
        child: Center(child: Text(body)),
      );
      return clayScope ? HrmsClayScope(child: shell) : shell;
    }

    final router = GoRouter(
      initialLocation: '/host',
      routes: [
        GoRoute(
          path: '/host',
          builder: (_, _) => shellRoute(activeNav, 'HOST BODY'),
        ),
        GoRoute(
          path: '/app/branches',
          builder: (_, _) => shellRoute('branches', 'BRANCHES PAGE'),
        ),
        GoRoute(
          path: '/app/attendance',
          builder: (_, _) => shellRoute('attendance', 'ATTENDANCE PAGE'),
        ),
        GoRoute(
          path: '/app/org',
          builder: (_, _) => shellRoute('org-overview', 'ORG OVERVIEW PAGE'),
        ),
        GoRoute(
          path: '/app/integrations',
          builder: (_, _) => shellRoute('integrations', 'INTEGRATION PAGE'),
        ),
        GoRoute(
          path: '/app/attendance/register',
          builder: (_, _) => shellRoute('attendance-register', 'MUSTER PAGE'),
        ),
        GoRoute(
          path: '/app/settings',
          builder: (_, _) => shellRoute('settings', 'SETTINGS PAGE'),
        ),
        GoRoute(
          path: '/app/settings/audit-log',
          builder: (_, _) => shellRoute('audit-log', 'AUDIT LOG PAGE'),
        ),
        GoRoute(
          path: '/app/settings/security',
          builder: (_, _) => shellRoute('security', 'SECURITY PAGE'),
        ),
        GoRoute(
          path: '/app/settings/whatsapp-connect',
          builder: (_, _) => shellRoute('whatsapp-connect', 'WA CONNECT PAGE'),
        ),
        GoRoute(
          path: '/app/social/facebook-connect',
          builder: (_, _) =>
              shellRoute('facebook-connect', 'FACEBOOK CONNECT PAGE'),
        ),
        GoRoute(
          path: '/app/social/instagram-connect',
          builder: (_, _) =>
              shellRoute('instagram-connect', 'INSTAGRAM CONNECT PAGE'),
        ),
      ],
    );

    return MultiProvider(
      providers: [
        ChangeNotifierProvider<AppState>.value(value: appState),
        Provider<ApiClient>.value(value: api),
        Provider<AuthApi>.value(value: AuthApi(api)),
        Provider<NotificationApi>.value(value: NotificationApi(api)),
        ChangeNotifierProvider<NotificationsController>(
          create: (_) =>
              NotificationsController(NotificationApi(api), appState),
        ),
        ChangeNotifierProvider<ThemeController>(
          create: (_) => ThemeController.initial(),
        ),
        if (integrationStatus != null)
          ChangeNotifierProvider<IntegrationStatusController>.value(
            value: integrationStatus,
          ),
      ],
      child: MaterialApp.router(
        theme: buildAppTheme(),
        darkTheme: buildDarkTheme(),
        themeMode: themeMode,
        routerConfig: router,
      ),
    );
  }

  // Open the "More" bottom sheet (the full grouped menu) from the mobile bar.
  Future<void> openMore(WidgetTester tester) async {
    await tester.tap(find.text('More'));
    await tester.pump(); // start the sheet slide
    await tester.pump(const Duration(milliseconds: 300)); // finish (timed)
  }

  testWidgets(
    'AppShell gives every body Clay while frozen chrome stays outside at 900/901',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      for (final mode in const [ThemeMode.light, ThemeMode.dark]) {
        for (final width in const [900.0, 901.0]) {
          tester.view.physicalSize = Size(width, 900);
          await tester.pumpWidget(
            host(user: admin(), themeMode: mode, clayScope: false),
          );
          await tester.pump();

          expect(
            tester.element(find.text('HOST BODY')).isHrmsClay,
            isTrue,
            reason: 'body must be Clay at $width ${mode.name}',
          );
          expect(
            tester.element(find.byTooltip('Help')).isHrmsClay,
            isFalse,
            reason: 'frozen chrome must stay standard at $width ${mode.name}',
          );
          final bodyText = Theme.of(
            tester.element(find.text('HOST BODY')),
          ).textTheme;
          final authenticatedSizes = <double?>[
            bodyText.displayLarge?.fontSize,
            bodyText.displayMedium?.fontSize,
            bodyText.displaySmall?.fontSize,
            bodyText.headlineLarge?.fontSize,
            bodyText.headlineMedium?.fontSize,
            bodyText.headlineSmall?.fontSize,
            bodyText.titleLarge?.fontSize,
            bodyText.titleMedium?.fontSize,
            bodyText.titleSmall?.fontSize,
            bodyText.bodyLarge?.fontSize,
            bodyText.bodyMedium?.fontSize,
            bodyText.bodySmall?.fontSize,
            bodyText.labelLarge?.fontSize,
            bodyText.labelMedium?.fontSize,
            bodyText.labelSmall?.fontSize,
          ].whereType<double>();
          expect(
            authenticatedSizes.every((size) => size <= 16),
            isTrue,
            reason: 'inherited body typography must cap at 16sp',
          );
          expect(
            Theme.of(
              tester.element(find.byTooltip('Help')),
            ).textTheme.headlineSmall?.fontSize,
            greaterThan(16),
            reason: 'the frozen top bar stays outside the body typography cap',
          );
          expect(tester.takeException(), isNull);
        }
      }
    },
  );

  testWidgets(
    'Mobile "More" sheet: Instagram connection is independent from Facebook',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(420, 900);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        host(
          user: admin(),
          activeNav: 'integrations',
          integrationStatus: IntegrationStatusController.test(
            instagramConnected: true,
            facebookConnected: false,
          ),
        ),
      );
      await tester.pump();
      await openMore(tester);
      expect(tester.takeException(), isNull);

      expect(find.text('Instagram'), findsOneWidget);
      expect(find.text('Facebook'), findsNothing);
      expect(find.text('Connect Facebook'), findsNothing);

      await tester.tap(find.text('Instagram'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Connect Instagram'), findsOneWidget);

      await tester.drag(find.byType(Scrollable).last, const Offset(0, -160));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('Connect Instagram'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('INSTAGRAM CONNECT PAGE'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('frozen top-bar opens Help in the shared Clay side sheet', (
    tester,
  ) async {
    VisibilityDetectorController.instance.updateInterval = Duration.zero;
    addTearDown(
      () => VisibilityDetectorController.instance.updateInterval =
          const Duration(milliseconds: 500),
    );
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 720);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(host(user: admin(), clayScope: true));
    await tester.pump();
    expect(tester.element(find.text('HOST BODY')).isHrmsClay, isTrue);
    expect(tester.element(find.byTooltip('Help')).isHrmsClay, isFalse);

    await tester.tap(find.byTooltip('Help'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(HelpDrawer), findsOneWidget);
    expect(tester.element(find.byType(HelpDrawer)).isHrmsClay, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('frozen mobile bar opens More as an opaque Clay panel', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(host(user: admin(), clayScope: true));
    await tester.pump();
    expect(tester.element(find.text('HOST BODY')).isHrmsClay, isTrue);

    await openMore(tester);
    expect(find.text('Organization'), findsOneWidget);
    expect(tester.element(find.text('Organization')).isHrmsClay, isTrue);
    final decoration =
        tester
                .widget<Container>(
                  find.byKey(const ValueKey('more-nav-clay-surface')),
                )
                .decoration!
            as BoxDecoration;
    expect(decoration.color, HrmsClayTokens.light.porcelain);
    expect(decoration.boxShadow, hasLength(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Mobile bottom nav paints without overflow + shows role destinations',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(420, 900);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(host(user: employee()));
      await tester.pump();

      // The decisive assertion: painting the bar threw no overflow (or any) exception.
      expect(
        tester.takeException(),
        isNull,
        reason: 'bottom nav overflowed while painting',
      );

      // A bottom NavigationBar (not a Drawer) is the mobile chrome.
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.byType(Drawer), findsNothing);
      // Plain HR-only employee primaries: Attendance, My trips, Leave, Payslips.
      // Organization Overview is manager-tier and Settings stays in More.
      expect(
        find.byIcon(Icons.punch_clock_outlined),
        findsOneWidget,
      ); // My attendance
      expect(
        find.byIcon(Icons.directions_walk_outlined),
        findsOneWidget,
      ); // My trips
      expect(
        find.byIcon(Icons.event_available_outlined),
        findsOneWidget,
      ); // Leave
      expect(
        find.byIcon(Icons.receipt_long_outlined),
        findsOneWidget,
      ); // My Payslips
      expect(
        find.byIcon(Icons.settings_outlined),
        findsNothing,
      ); // demoted to More
      expect(find.text('Overview'), findsNothing);
      expect(find.text('More'), findsOneWidget);
    },
  );

  testWidgets('Desktop rail (collapsed) renders without an overflow', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(host(user: employee()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(tester.takeException(), isNull, reason: 'collapsed rail overflowed');
    expect(find.byType(NavigationBar), findsNothing); // rail, not a bottom bar
    // The role-filtered Organization group has only Me and is represented by its
    // icon; Live Tracking has only My trips; Settings is a promoted tile.
    expect(find.byIcon(Icons.person_outline_rounded), findsOneWidget);
    expect(find.byIcon(Icons.directions_walk_outlined), findsOneWidget);
    expect(find.byIcon(Icons.settings_outlined), findsOneWidget);
    // The punch tile is now nested inside the Me sub-group → not a top-level rail icon.
    expect(find.byIcon(Icons.punch_clock_outlined), findsNothing);
  });

  testWidgets(
    'Mobile "More" sheet shows the regrouped headers + a nested item navigates',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(420, 900);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      // Active = Leads (lives in CRM) so the CRM group auto-expands in the sheet.
      await tester.pumpWidget(host(user: admin(), activeNav: 'leads'));
      await tester.pump();
      await openMore(tester);

      expect(tester.takeException(), isNull);

      // The five top-level destinations render in the shared rail/More language.
      for (final header in [
        'Organization',
        'CRM',
        'Live Tracking',
        'Integration',
        'Settings',
      ]) {
        expect(
          find.text(header),
          findsOneWidget,
          reason: 'missing top-level entry: $header',
        );
      }
      expect(
        find.text('Attendance'),
        findsNothing,
      ); // dissolved into Organization

      // CRM is auto-open (active 'leads' is inside it) → its child 'Leads' is visible
      // (also appears as the bottom-bar label, so ≥1).
      expect(find.text('Leads'), findsWidgets);

      // Branches now lives nested: Organization → Employees → Branches. It's hidden
      // until we expand the Organization hub AND its Employees sub-section.
      expect(find.text('Branches'), findsNothing);
      await tester.ensureVisible(find.text('Organization'));
      await tester.pump();
      await tester.tap(find.text('Organization'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300)); // AnimatedSize open
      // The Employees sub-group header is now visible; expand it.
      await tester.ensureVisible(find.text('Employees'));
      await tester.pump();
      await tester.tap(find.text('Employees'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Branches'), findsOneWidget);

      // Tapping 'Branches' closes the sheet and routes to /app/branches.
      await tester.ensureVisible(find.text('Branches'));
      await tester.pump();
      await tester.tap(find.text('Branches'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        tester.takeException(),
        isNull,
        reason: 'navigating to a nested item threw',
      );
      expect(
        find.text('BRANCHES PAGE'),
        findsOneWidget,
        reason: 'nav item did not route to its destination',
      );
    },
  );

  testWidgets('Desktop rail renders the five groups in the locked order', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(host(user: admin(), activeNav: 'leads'));
    await tester.pump();

    // Hover the rail to expand it so group header labels render.
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: const Offset(16, 360));
    addTearDown(() => gesture.removePointer());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300)); // finish expand

    expect(tester.takeException(), isNull);
    final orderedLabels = [
      'Organization',
      'CRM',
      'Live Tracking',
      'Integration',
      'Settings',
    ];
    final positions = [
      for (final label in orderedLabels)
        tester.getTopLeft(find.text(label).first).dy,
    ];
    for (var i = 1; i < positions.length; i++) {
      expect(
        positions[i - 1],
        lessThan(positions[i]),
        reason: '${orderedLabels[i - 1]} must render above ${orderedLabels[i]}',
      );
    }
  });

  testWidgets('Hovered desktop rail (EXPANDED) does not overflow', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 720);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(host(user: admin(), activeNav: 'leads'));
    await tester.pump();

    // Hover over the left rail to trigger its MouseRegion.onEnter → expand.
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: const Offset(16, 360));
    addTearDown(() => gesture.removePointer());
    await tester.pump();
    await tester.pump(
      const Duration(milliseconds: 120),
    ); // mid expand animation
    expect(
      tester.takeException(),
      isNull,
      reason: 'rail overflowed mid expand-animation',
    );
    await tester.pump(const Duration(milliseconds: 250)); // finish expand
    expect(
      tester.takeException(),
      isNull,
      reason: 'expanded hovered rail overflowed',
    );
    expect(find.text('CRM'), findsOneWidget);
  });

  testWidgets(
    'desktop Governance subgroup auto-expands, selects its leaf, and routes',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1440, 900);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(host(user: admin(), activeNav: 'audit-log'));
      await tester.pump();
      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(location: const Offset(16, 360));
      addTearDown(() => gesture.removePointer());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Governance'), findsOneWidget);
      expect(find.text('Audit log'), findsOneWidget);
      expect(find.text('Security'), findsOneWidget);
      expect(find.byKey(const ValueKey('nav-active-bar')), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('Security'));
      await tester.pumpAndSettle();

      expect(find.text('SECURITY PAGE'), findsOneWidget);
      expect(find.byKey(const ValueKey('nav-active-bar')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Mobile "More": plain HR employee has self-service + My trips, no Overview/CRM/Integration',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(420, 900);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      const emp = AppUser(
        id: 'u2',
        tenantId: 't1',
        role: 'user',
        name: 'Eve Employee',
        isCrmUser: false,
      );
      await tester.pumpWidget(host(user: emp, activeNav: 'attendance'));
      await tester.pump();
      await openMore(tester);

      expect(tester.takeException(), isNull);

      // Overview is manager-tier. The remaining single-item groups are promoted,
      // so the employee sees their self-service leaves without empty captions.
      expect(find.text('Overview'), findsNothing);
      expect(find.text('My trips'), findsWidgets);
      expect(find.text('Approvals'), findsNothing);
      expect(find.text('Live map'), findsNothing);
      expect(find.text('Trip reports'), findsNothing);
      expect(find.text('Tracking settings'), findsNothing);
      expect(find.text('CRM'), findsNothing);
      expect(find.text('Integration'), findsNothing);
      expect(find.text('Settings'), findsWidgets); // also a bottom-bar label
      // The legacy 'Attendance' group header never appears.
      expect(find.text('Attendance'), findsNothing);
    },
  );

  testWidgets(
    'Mobile "More" sheet: Integration hub is admin-only and navigates',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(420, 900);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(host(user: admin(), activeNav: 'leads'));
      await tester.pump();
      await openMore(tester);
      expect(tester.takeException(), isNull);

      // The admin-only Integration entry is the single doorway to social/data/dev connectors.
      await tester.ensureVisible(find.text('Integration'));
      await tester.pump();
      expect(find.text('Connect WhatsApp'), findsNothing);
      expect(find.text('WA campaigns'), findsNothing);

      // Tapping the hub closes the sheet and routes to /app/integrations.
      await tester.tap(find.text('Integration'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        tester.takeException(),
        isNull,
        reason: 'integration nav item threw',
      );
      expect(
        find.text('INTEGRATION PAGE'),
        findsOneWidget,
        reason: 'Integration entry did not route to its destination',
      );
    },
  );

  testWidgets(
    'Mobile "More" sheet: connected WhatsApp expands under Integration',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(420, 900);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        host(
          user: admin(),
          activeNav: 'whatsapp-connect',
          integrationStatus: IntegrationStatusController.test(
            whatsAppConnected: true,
          ),
        ),
      );
      await tester.pump();
      await openMore(tester);
      expect(tester.takeException(), isNull);

      expect(find.text('Integration'), findsWidgets);
      expect(find.text('WhatsApp'), findsOneWidget);
      expect(find.text('Connect WhatsApp'), findsOneWidget);
      expect(find.text('WA campaigns'), findsOneWidget);
      expect(find.text('Facebook'), findsNothing);
      expect(find.text('Google Sheets'), findsNothing);
    },
  );

  // ——— 2026-07-05 rail redesign guards (dual-theme + §1.2 alignment grid) ———

  testWidgets(
    'DARK hovered rail with deep nesting (indent-12 rows) does not overflow',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 720);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      // Deepest nav shape: connected WhatsApp → Integration group open with an
      // indent-12 sub-leaf active — the widest fixed leading the rail can have.
      await tester.pumpWidget(
        host(
          user: admin(),
          activeNav: 'whatsapp-connect',
          integrationStatus: IntegrationStatusController.test(
            whatsAppConnected: true,
          ),
          themeMode: ThemeMode.dark,
        ),
      );
      await tester.pump();

      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(location: const Offset(16, 360));
      addTearDown(() => gesture.removePointer());
      await tester.pump();
      await tester.pump(
        const Duration(milliseconds: 120),
      ); // mid expand animation — nested rows lay out at narrow widths here
      expect(
        tester.takeException(),
        isNull,
        reason: 'dark rail overflowed mid expand-animation',
      );
      await tester.pump(const Duration(milliseconds: 250)); // finish expand
      expect(
        tester.takeException(),
        isNull,
        reason: 'dark expanded rail overflowed',
      );
      // The deepest (indent-12) row is PAINTED with its label revealed — an
      // AnimatedOpacity at 0 would hide a RenderFlex overflow.
      expect(find.text('Connect WhatsApp'), findsOneWidget);
    },
  );

  testWidgets(
    '§1.2: active accent bars share ONE left edge across nesting depths',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 720);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      // Depth 0: active = Leads (a group child at indent 0).
      await tester.pumpWidget(host(user: admin(), activeNav: 'leads'));
      await tester.pump();
      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(location: const Offset(16, 360));
      addTearDown(() => gesture.removePointer());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300)); // finish expand
      expect(find.text('Leads'), findsOneWidget); // expanded + painted
      final barTopLevel = tester
          .getTopLeft(find.byKey(const ValueKey('nav-active-bar')))
          .dx;

      // Depth 2: active = Connect WhatsApp (a sub-group child at indent 12).
      await tester.pumpWidget(
        host(
          user: admin(),
          activeNav: 'whatsapp-connect',
          integrationStatus: IntegrationStatusController.test(
            whatsAppConnected: true,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      expect(find.text('Connect WhatsApp'), findsOneWidget); // expanded
      final barNested = tester
          .getTopLeft(find.byKey(const ValueKey('nav-active-bar')))
          .dx;

      expect(
        barNested,
        barTopLevel,
        reason: 'active indicator must not shift with nesting depth (§1.2)',
      );
    },
  );

  testWidgets(
    'Icon columns: a promoted tile aligns with group children; sub-leaves sit exactly +12',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 720);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      // Pump 1 — nothing connected: Integration is a PROMOTED single tile.
      // It must share column A with the CRM group's Leads child.
      await tester.pumpWidget(host(user: admin(), activeNav: 'leads'));
      await tester.pump();
      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(location: const Offset(16, 360));
      addTearDown(() => gesture.removePointer());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final leadsDx = tester
          .getTopLeft(find.byIcon(Icons.person_search_outlined))
          .dx;
      final promotedDx = tester
          .getTopLeft(find.byIcon(Icons.extension_outlined))
          .dx;
      expect(
        promotedDx,
        leadsDx,
        reason: 'a promoted tile must align with sibling leaves (column A)',
      );

      // Pump 2 — WhatsApp connected: the Integration hub leaf stays in column A;
      // the Connect WhatsApp sub-leaf sits exactly one 12px step deeper.
      await tester.pumpWidget(
        host(
          user: admin(),
          activeNav: 'whatsapp-connect',
          integrationStatus: IntegrationStatusController.test(
            whatsAppConnected: true,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final hubDx = tester.getTopLeft(find.byIcon(Icons.extension_outlined)).dx;
      final subLeafDx = tester.getTopLeft(find.byIcon(Icons.link_rounded)).dx;
      expect(hubDx, leadsDx, reason: 'column A must be stable across pumps');
      expect(
        subLeafDx,
        hubDx + 12,
        reason: 'sub-leaf icons sit exactly one 12px step deeper (column B)',
      );
    },
  );

  for (final mode in [ThemeMode.light, ThemeMode.dark]) {
    testWidgets('More sheet at 360px (${mode.name}) paints without overflow', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(360, 780);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        host(user: admin(), activeNav: 'leads', themeMode: mode),
      );
      await tester.pump();
      await openMore(tester);
      expect(
        tester.takeException(),
        isNull,
        reason: 'More sheet overflowed at 360px (${mode.name})',
      );
      expect(find.text('Organization'), findsOneWidget);
      final clay = mode == ThemeMode.dark
          ? HrmsClayTokens.dark
          : HrmsClayTokens.light;
      final moreDecoration =
          tester
                  .widget<Container>(
                    find.byKey(const ValueKey('more-nav-clay-surface')),
                  )
                  .decoration!
              as BoxDecoration;
      expect(moreDecoration.color, clay.porcelain);
      expect(moreDecoration.boxShadow, hasLength(2));

      final sheetRight = tester
          .getTopRight(find.byKey(const ValueKey('more-nav-clay-surface')))
          .dx;
      final chevronRight = tester
          .getTopRight(
            find.byKey(const ValueKey('nav-section-chevron-organization')),
          )
          .dx;
      expect(
        sheetRight - chevronRight,
        greaterThanOrEqualTo(20),
        reason: 'group chevron must not hug the More-panel corner',
      );
    });
  }

  testWidgets(
    '§1.2: exactly ONE lit row (nav-active-bar) at a time — captions never light a pill',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 720);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      // Active = Leads (CRM child). CRM group auto-opens and owns the active
      // leaf; the CRM caption must NOT also light up (old code double-lit).
      await tester.pumpWidget(host(user: admin(), activeNav: 'leads'));
      await tester.pump();
      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(location: const Offset(16, 360));
      addTearDown(() => gesture.removePointer());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(
        find.byKey(const ValueKey('nav-active-bar')),
        findsOneWidget,
        reason: '§1.2: exactly one lit row per state (the active leaf)',
      );
    },
  );

  for (final mode in [ThemeMode.light, ThemeMode.dark]) {
    testWidgets('collapsed rail stays frozen and flat (${mode.name})', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 720);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(host(user: admin(), themeMode: mode));
      await tester.pump();

      final decoration =
          tester
                  .widget<Container>(
                    find.byKey(const ValueKey('nav-rail-surface')),
                  )
                  .decoration!
              as BoxDecoration;
      // The redesign's headline: the rail is NOT a fixed dark surface in both
      // modes — it follows the palette (light = white surface, dark = elevated
      // dark surface), never the old hardcoded near-black light bg.
      expect(
        decoration.color,
        mode == ThemeMode.dark
            ? AppPalette.dark.surfaceElevated
            : AppPalette.light.surface,
      );
      expect(decoration.color, isNot(const Color(0xFF111827)));
    });

    testWidgets('expanded rail uses the opaque Clay panel (${mode.name})', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 720);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(host(user: admin(), themeMode: mode));
      await tester.pump();
      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(location: const Offset(16, 360));
      addTearDown(() => gesture.removePointer());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final decoration =
          tester
                  .widget<Container>(
                    find.byKey(const ValueKey('nav-rail-surface')),
                  )
                  .decoration!
              as BoxDecoration;
      final clay = mode == ThemeMode.dark
          ? HrmsClayTokens.dark
          : HrmsClayTokens.light;
      expect(decoration.color, clay.porcelain);

      final railRight = tester
          .getTopRight(find.byKey(const ValueKey('nav-rail-surface')))
          .dx;
      final chevronRight = tester
          .getTopRight(
            find.byKey(const ValueKey('nav-section-chevron-organization')),
          )
          .dx;
      expect(railRight - chevronRight, greaterThanOrEqualTo(20));
      expect(tester.takeException(), isNull);
    });
  }

  test('AppNavColors floors any tenant brand to WCAG contrast on the pill', () {
    double contrast(Color a, Color b) {
      final la = a.computeLuminance();
      final lb = b.computeLuminance();
      final hi = la > lb ? la : lb;
      final lo = la > lb ? lb : la;
      return (hi + 0.05) / (lo + 0.05);
    }

    // Hostile brands a white-label tenant can actually enter (amber, gold,
    // teal, near-black 'ink' preset) plus the default indigo.
    const brands = [
      Color(0xFF3D5AFE), // default indigo
      Color(0xFFFFC107), // amber
      Color(0xFFFFD700), // gold
      Color(0xFF00B8A9), // teal
      Color(0xFF111827), // 'ink' preset (near-black)
    ];
    for (final palette in [AppPalette.light, AppPalette.dark]) {
      for (final brand in brands) {
        final pill = AppNavColors.activeFill(palette, brand);
        final ink = AppNavColors.activeInk(palette, brand);
        final icon = AppNavColors.activeIcon(palette, brand);
        expect(
          contrast(ink, pill),
          greaterThanOrEqualTo(4.4), // 4.5 target, tiny float tolerance
          reason:
              'active label ink must clear AA on ${palette.brightness} for $brand',
        );
        expect(
          contrast(icon, pill),
          greaterThanOrEqualTo(2.9), // 3.0 non-text target
          reason:
              'active icon/bar must clear 3:1 on ${palette.brightness} for $brand',
        );
      }
    }
  });

  testWidgets(
    'Caption toggle works: tapping the active-owning section collapses it',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(420, 900);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      // Active = Leads → CRM auto-opens in the More sheet, so the sheet's 'Leads'
      // leaf is visible IN ADDITION to the bottom-bar 'Leads' label behind it.
      await tester.pumpWidget(host(user: admin(), activeNav: 'leads'));
      await tester.pump();
      await openMore(tester);
      final leadsBefore = find.text('Leads').evaluate().length;
      expect(leadsBefore, greaterThanOrEqualTo(1));

      // Tapping the CRM caption (the group that owns the active page) must now
      // COLLAPSE it — before the _ensureActiveOpen fix, build re-opened it every
      // frame and the tap was a silent no-op. The sheet's 'Leads' leaf goes away
      // (the bottom-bar label persists, so we assert the count drops by one).
      await tester.tap(find.text('CRM'));
      await tester.pump();
      await tester.pump(
        const Duration(milliseconds: 300),
      ); // AnimatedSize close
      expect(
        find.text('Leads').evaluate().length,
        leadsBefore - 1,
        reason: 'caption tap must collapse the active-owning group',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('tapping the active More destination closes the sheet', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(host(user: admin(), activeNav: 'crm-settings'));
    await tester.pump();
    await openMore(tester);
    expect(find.text('Menu'), findsOneWidget);
    expect(find.text('CRM Settings'), findsOneWidget);

    await tester.ensureVisible(find.text('CRM Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('CRM Settings'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Menu'), findsNothing);
    expect(find.text('HOST BODY'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Active nav tile announces selected to assistive tech', (
    tester,
  ) async {
    // Desktop rail (expanded) has exactly ONE 'Leads' leaf — no bottom-bar
    // duplicate — so the semantics query is unambiguous.
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 720);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    // Dispose inline (NOT via addTearDown) — the framework's semantics-handle
    // leak check runs before tearDowns.
    final handle = tester.ensureSemantics();

    await tester.pumpWidget(host(user: admin(), activeNav: 'leads'));
    await tester.pump();
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: const Offset(16, 360));
    addTearDown(() => gesture.removePointer());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300)); // finish expand

    // The active 'Leads' leaf must expose selected=true + button role (color
    // alone is not an accessible active state — WCAG 1.4.1 / 4.1.2).
    final data = tester.getSemantics(find.text('Leads')).getSemanticsData();
    final flags = data.flagsCollection;
    expect(data.label, 'Leads');
    // Flag getters are mixed across Flutter versions — isButton is a bool
    // ('true'), isSelected a Tristate ('Tristate.isTrue'). Case-folded, both
    // contain 'true' when set (and 'false'/'isfalse'/'none' otherwise), so this
    // is the version-robust way to assert the flag is set.
    expect(
      flags.isButton.toString().toLowerCase(),
      contains('true'),
      reason: 'active nav tile must announce as a button',
    );
    expect(
      flags.isSelected.toString().toLowerCase(),
      contains('true'),
      reason: 'active nav tile must announce selected=true',
    );
    handle.dispose();
  });

  test(
    'AppNavColors.iconTint keeps every nav hue legible on the rail (≥3:1)',
    () {
      double contrast(Color a, Color b) {
        final la = a.computeLuminance();
        final lb = b.computeLuminance();
        final hi = la > lb ? la : lb;
        final lo = la > lb ? lb : la;
        return (hi + 0.05) / (lo + 0.05);
      }

      // The full nav palette + a hostile bright hue (gold) that MUST be floored.
      const hues = [
        AppColors.primary,
        AppColors.secondary,
        AppColors.tertiary,
        AppColors.accentBlue,
        AppColors.accentPink,
        AppColors.accentLime,
        AppColors.accentViolet,
        AppColors.whatsapp,
        AppColors.success,
        AppColors.warning,
        AppColors.error,
        Color(0xFF1877F2), // Facebook blue
        Color(0xFFFFD700), // gold — bright, must darken on white
      ];
      for (final palette in [AppPalette.light, AppPalette.dark]) {
        final bg = palette.isDark
            ? HrmsClayTokens.dark.porcelain
            : HrmsClayTokens.light.porcelain;
        for (final hue in hues) {
          expect(
            contrast(AppNavColors.iconTint(palette, hue, background: bg), bg),
            greaterThanOrEqualTo(2.9), // 3:1 non-text floor, float tolerance
            reason:
                'iconTint($hue) is illegible on the ${palette.brightness} rail',
          );
        }
      }
    },
  );

  testWidgets('Nav leaf icons render in their own per-item color', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 720);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(host(user: admin(), activeNav: 'leads'));
    await tester.pump();
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: const Offset(16, 360));
    addTearDown(() => gesture.removePointer());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300)); // finish expand

    // Pipeline (inactive CRM leaf) renders its per-item hue (accentViolet),
    // NOT the old neutral text tint.
    final pipelineIcon = tester.widget<Icon>(
      find.byIcon(Icons.view_kanban_outlined),
    );
    expect(
      pipelineIcon.color,
      AppNavColors.iconTint(
        AppPalette.light,
        AppColors.accentViolet,
        background: HrmsClayTokens.light.porcelain,
      ),
    );
    expect(pipelineIcon.color, isNot(AppPalette.light.textSecondary));
    // The active leaf keeps its hue too (icon color ≠ neutral); the pill+bar
    // carry "active".
    final leadsIcon = tester.widget<Icon>(
      find.byIcon(Icons.person_search_outlined),
    );
    expect(
      leadsIcon.color,
      AppNavColors.iconTint(
        AppPalette.light,
        AppColors.secondary,
        background: HrmsClayTokens.light.porcelain,
      ),
    );
  });

  test(
    'canonical visual registry covers representative nav and CRM child ids',
    () {
      const requiredIds = {
        'organization',
        'crm',
        'live-tracking',
        'integration',
        'account',
        'security-governance',
        'audit-log',
        'security',
        'sso',
        'dpdp',
        'data-export',
        'crm-settings',
        'import-leads',
        'import-history',
        'process-payroll',
        'finalized-payroll',
        'crm-custom-fields',
        'crm-automations',
        'crm-bounced-emails',
        'crm-whatsapp-templates',
        'crm-audit-log',
        'crm-recording-disclosure',
        'crm-device-sync',
        'crm-ai-agents',
      };
      expect(requiredIds.difference(AppNavVisuals.all.keys.toSet()), isEmpty);
    },
  );

  testWidgets('Integration is admin-only: a plain employee never sees it', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(420, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(host(user: employee(), activeNav: 'attendance'));
    await tester.pump();
    await openMore(tester);
    expect(tester.takeException(), isNull);

    // The Integration hub stays hidden for a non-admin — same effective access
    // as before because the underlying connector pages are admin-only.
    expect(find.text('Integration'), findsNothing);
    expect(find.text('WhatsApp'), findsNothing);
    expect(find.text('WA campaigns'), findsNothing);
  });
}
