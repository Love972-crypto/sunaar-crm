import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/app_shell.dart';
import 'package:anvatrix_crm/pages/app/crm_settings_page.dart';
import 'package:anvatrix_crm/pages/landing/landing_widgets.dart';
import 'package:anvatrix_crm/pages/landing/sections/footer_section.dart';
import 'package:anvatrix_crm/pages/legal/privacy_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/auth_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/attendance_ui.dart';
import 'package:anvatrix_crm/widgets/app_navigation_visual.dart';
import 'package:anvatrix_crm/widgets/page_backdrop.dart';

const _admin = AppUser(
  id: 'admin-1',
  tenantId: 'tenant-1',
  role: 'admin',
  name: 'Ada Admin',
  email: 'ada@example.com',
  isCrmUser: true,
);

Widget _authenticatedHost({
  required Widget home,
  required ThemeMode themeMode,
}) {
  final appState = AppState()..updateCurrentUser(_admin);
  final api = ApiClient(appState);
  final notificationApi = NotificationApi(api);

  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: appState),
      Provider<ApiClient>.value(value: api),
      Provider<AuthApi>.value(value: AuthApi(api)),
      Provider<NotificationApi>.value(value: notificationApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notificationApi, appState),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: themeMode,
      home: home,
    ),
  );
}

void _useSize(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

Finder _actionCard(String title) => find.byWidgetPredicate(
  (widget) => widget is AttendanceActionCard && widget.title == title,
  description: 'AttendanceActionCard titled "$title"',
);

void _expectEmbeddedLegalTextAtMost16(WidgetTester tester) {
  final bodyTexts = find.descendant(
    of: find.byType(PrivacyPage),
    matching: find.byType(Text),
  );
  expect(bodyTexts, findsWidgets);

  for (final element in bodyTexts.evaluate()) {
    final text = element.widget as Text;
    final effectiveStyle = DefaultTextStyle.of(element).style.merge(text.style);
    final size = effectiveStyle.fontSize;
    final copy = text.data ?? text.textSpan?.toPlainText() ?? '<text>';
    expect(
      size == null || size <= 16,
      isTrue,
      reason: 'Embedded legal text must be <=16px: "$copy" was $size',
    );
  }
}

void main() {
  const destinations = <String>[
    'Custom fields',
    'Automations',
    'Lead import',
    'Bounced emails',
    'WhatsApp templates',
    'Import history',
    'Audit log',
    'Recording disclosure',
    'Device call sync',
    'AI agents',
  ];
  const destinationVisuals = <String, String>{
    'Custom fields': 'crm-custom-fields',
    'Automations': 'crm-automations',
    'Lead import': 'import-leads',
    'Bounced emails': 'crm-bounced-emails',
    'WhatsApp templates': 'crm-whatsapp-templates',
    'Import history': 'import-history',
    'Audit log': 'crm-audit-log',
    'Recording disclosure': 'crm-recording-disclosure',
    'Device call sync': 'crm-device-sync',
    'AI agents': 'crm-ai-agents',
  };

  for (final scenario in const [
    (width: 390.0, mode: ThemeMode.light, label: 'light'),
    (width: 390.0, mode: ThemeMode.dark, label: 'dark'),
    (width: 1440.0, mode: ThemeMode.light, label: 'light'),
    (width: 1440.0, mode: ThemeMode.dark, label: 'dark'),
  ]) {
    testWidgets('CRM Settings keeps frozen shell + Clay body at '
        '${scenario.width.toInt()}px ${scenario.label}', (tester) async {
      _useSize(tester, Size(scenario.width, 900));
      await tester.pumpWidget(
        _authenticatedHost(
          home: const CrmSettingsPage(),
          themeMode: scenario.mode,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(AppShell), findsOneWidget);
      expect(find.byType(PageBackdrop), findsOneWidget);
      expect(find.byType(AttendancePageHeader), findsOneWidget);
      expect(
        tester.element(find.byType(AttendancePageHeader)).isHrmsClay,
        isTrue,
      );
      expect(tester.element(find.byTooltip('Help')).isHrmsClay, isFalse);
      expect(
        Theme.of(tester.element(find.byType(AttendancePageHeader))).brightness,
        scenario.mode == ThemeMode.dark ? Brightness.dark : Brightness.light,
      );

      final cards = tester
          .widgetList<AttendanceActionCard>(find.byType(AttendanceActionCard))
          .toList();
      expect(cards, hasLength(destinations.length));
      expect(cards.map((card) => card.title), containsAll(destinations));
      expect({
        for (final card in cards) card.title: card.visualId,
      }, destinationVisuals);
      for (final title in destinations) {
        expect(_actionCard(title), findsOneWidget);
        expect(tester.element(_actionCard(title)).isHrmsClay, isTrue);
      }

      final headerBadge = find.byKey(
        const ValueKey('page-visual-crm-settings'),
      );
      expect(headerBadge, findsOneWidget);
      final headerIcon = tester.widget<Icon>(
        find.descendant(of: headerBadge, matching: find.byType(Icon)),
      );
      final palette = scenario.mode == ThemeMode.dark
          ? AppPalette.dark
          : AppPalette.light;
      final clay = scenario.mode == ThemeMode.dark
          ? HrmsClayTokens.dark
          : HrmsClayTokens.light;
      expect(headerIcon.icon, AppNavVisuals.all['crm-settings']!.icon);
      expect(
        headerIcon.color,
        AppNavColors.iconTint(
          palette,
          AppNavVisuals.all['crm-settings']!.hue,
          background: clay.porcelain,
        ),
      );

      if (scenario.width <= 900) {
        expect(find.byType(NavigationBar), findsOneWidget);
        expect(tester.element(find.byType(NavigationBar)).isHrmsClay, isFalse);
      } else {
        expect(find.byType(NavigationBar), findsNothing);
      }

      await tester.ensureVisible(_actionCard('Device call sync'));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('CRM child visual does not replace the parent nav selection', (
    tester,
  ) async {
    _useSize(tester, const Size(390, 844));
    await tester.pumpWidget(
      _authenticatedHost(
        themeMode: ThemeMode.light,
        home: const AppShell(
          activeNav: 'crm-settings',
          pageVisualId: 'crm-custom-fields',
          title: 'Custom fields',
          showBack: true,
          child: Center(child: Text('CHILD BODY')),
        ),
      ),
    );
    await tester.pump();

    final scope = AppPageVisualScope.maybeOf(
      tester.element(find.text('CHILD BODY')),
    )!;
    expect(scope.activeNavId, 'crm-settings');
    expect(scope.pageVisualId, 'crm-custom-fields');
    final childBadge = find.byKey(
      const ValueKey('page-visual-crm-custom-fields'),
    );
    expect(childBadge, findsOneWidget);
    expect(
      tester
          .widget<Icon>(
            find.descendant(of: childBadge, matching: find.byType(Icon)),
          )
          .icon,
      AppNavVisuals.all['crm-custom-fields']!.icon,
    );

    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('CRM Settings'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('nav-active-bar')), findsOneWidget);
    expect(find.text('CRM Settings'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'authenticated Privacy embeds in AppShell without marketing chrome',
    (tester) async {
      _useSize(tester, const Size(390, 844));
      await tester.pumpWidget(
        _authenticatedHost(
          themeMode: ThemeMode.dark,
          home: const AppShell(
            activeNav: 'settings',
            title: 'Privacy Policy',
            showBack: true,
            child: PrivacyPage(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(AppShell), findsOneWidget);
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.byType(LandingLogo), findsNothing);
      expect(find.byType(FooterSection), findsNothing);
      expect(
        find.descendant(
          of: find.byType(PrivacyPage),
          matching: find.byType(Scaffold),
        ),
        findsNothing,
      );
      expect(tester.element(find.byType(PrivacyPage)).isHrmsClay, isTrue);
      expect(tester.element(find.byTooltip('Help')).isHrmsClay, isFalse);
      _expectEmbeddedLegalTextAtMost16(tester);

      expect(
        find.textContaining('This Privacy Policy explains'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('public Privacy retains its marketing Scaffold and chrome', (
    tester,
  ) async {
    _useSize(tester, const Size(1100, 1200));
    await tester.pumpWidget(
      MaterialApp(theme: buildAppTheme(), home: const PrivacyPage()),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.byType(AppShell), findsNothing);
    expect(find.byType(LandingLogo), findsWidgets);
    expect(find.byType(FooterSection), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(PrivacyPage),
        matching: find.byType(Scaffold),
      ),
      findsOneWidget,
    );
    expect(tester.element(find.byType(PrivacyPage)).isHrmsClay, isFalse);
    expect(tester.takeException(), isNull);
  });
}
