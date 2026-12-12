import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/embed_manager_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/embed_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_button.dart';

// Day 179 — embed manager render test (list + mint dialog) with a FAKE api.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeNotifs extends NotificationsController {
  _FakeNotifs(super.api, super.state);
  @override
  void start() {}
  @override
  Future<void> refreshUnread() async {}
}

class _FakeEmbedApi extends EmbedApi {
  _FakeEmbedApi() : super(_DummyClient());

  int mintCalls = 0;

  @override
  Future<List<EmbedToken>> list() async => [
    EmbedToken(
      id: 'e1',
      reportKey: 'funnel',
      token: 'tok_abc123def456',
      label: 'Investor deck',
      isActive: true,
      allowedDomains: const [],
      viewCount: 5,
      createdAt: DateTime(2026, 6, 29),
    ),
  ];

  @override
  Future<EmbedToken> mint({
    required String reportKey,
    String? label,
    List<String>? allowedDomains,
    DateTime? expiresAt,
  }) async {
    mintCalls++;
    return EmbedToken(
      id: 'e2',
      reportKey: reportKey,
      token: 'tok_new',
      isActive: true,
      allowedDomains: const [],
      viewCount: 0,
    );
  }
}

AppState _adminState() {
  final s = AppState();
  s.setSession(
    user: const AppUser(
      id: 'u1',
      tenantId: 't1',
      role: 'admin',
      name: 'Tester',
      isCrmUser: true,
    ),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

Widget _host(EmbedApi api, {ThemeMode themeMode = ThemeMode.light}) {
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
      Provider<EmbedApi>.value(value: api),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>.value(value: notifs),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: themeMode,
      home: EmbedManagerPage(api: api),
    ),
  );
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

void _size(WidgetTester tester, double width, {double height = 720}) {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = Size(width, height);
  addTearDown(() {
    tester.view.resetViewInsets();
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

Future<void> _openMintDialog(WidgetTester tester) async {
  final create = find.byWidgetPredicate(
    (widget) => widget is AppButton && widget.label == 'Create embed',
  );
  expect(create, findsOneWidget);
  tester.widget<AppButton>(create).onPressed!();
  await _settle(tester);
}

void main() {
  testWidgets('lists a token + opens the mint dialog', (tester) async {
    _size(tester, 1100, height: 2000);
    await tester.pumpWidget(_host(_FakeEmbedApi()));
    await _settle(tester);

    expect(find.text('Public embeds'), findsOneWidget);
    expect(
      find.textContaining('Investor deck'),
      findsOneWidget,
    ); // token card title
    expect(find.text('Active'), findsOneWidget); // status chip
    expect(find.text('Copy snippet'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Open the mint dialog (tap the header "Create embed" button).
    await _openMintDialog(tester);
    expect(find.byType(Dialog), findsNothing);
    expect(find.text('Cancel'), findsOneWidget); // dialog action
    // D-040 changed the default from "Never" to 90 days: a public, login-less
    // link that never expires is not a safe thing to hand out by accident.
    // "Never" is still offered, but the reader has to choose it.
    expect(
      find.text('90 days'),
      findsOneWidget,
    ); // the expiry dropdown's default
    expect(
      find.text('Never (revoke-only)'),
      findsNothing,
      reason: 'a never-expiring embed link must not be the default',
    );
    expect(tester.takeException(), isNull);
  });

  for (final mode in const [ThemeMode.light, ThemeMode.dark]) {
    for (final width in const [320.0, 1024.0]) {
      testWidgets(
        'mint form is keyboard-safe at ${width.toInt()} in ${mode.name}',
        (tester) async {
          _size(tester, width);
          final api = _FakeEmbedApi();
          await tester.pumpWidget(_host(api, themeMode: mode));
          await _settle(tester);
          await _openMintDialog(tester);

          expect(find.byType(Dialog), findsNothing);
          expect(find.text('90 days'), findsOneWidget); // D-040 default
          expect(find.text('Never (revoke-only)'), findsNothing);
          final titles = tester.widgetList<Text>(find.text('Create embed'));
          expect(titles.any((text) => text.style?.fontSize == 16), isTrue);
          expect(tester.takeException(), isNull);

          if (width == 320) {
            await tester.tap(find.byType(TextFormField).first);
            await tester.pump();
            tester.view.viewInsets = const FakeViewPadding(bottom: 260);
            tester.binding.handleMetricsChanged();
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 220));
            expect(
              tester.getRect(find.text('Create')).bottom,
              lessThanOrEqualTo(720 - 260),
            );
            expect(tester.takeException(), isNull);
          }

          await tester.tap(find.text('Create'));
          await _settle(tester);
          expect(api.mintCalls, 1);
          expect(find.text('90 days'), findsNothing); // the dialog closed
          expect(find.text('Never (revoke-only)'), findsNothing);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
