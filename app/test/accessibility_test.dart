import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/punch_result.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/app_shell.dart';
import 'package:anvatrix_crm/pages/app/punch_in_out_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/attendance_api.dart';
import 'package:anvatrix_crm/services/auth_api.dart';
import 'package:anvatrix_crm/services/location_service.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_button.dart';
import 'package:anvatrix_crm/widgets/stat_grid.dart';

/// Build-D194 accessibility guards. Three things every screen-reader / large-font
/// user relies on:
///   1. Icon-only actions expose a SEMANTIC LABEL (tooltip alone isn't announced
///      as the control's name on every platform) — AppButton icon-only, the shell
///      top-bar actions, and the collapsed-rail group icons.
///   2. Dense screens survive a large accessibility font (textScaler 1.3) with NO
///      RenderFlex overflow — spot-checked on the punch hero + a KPI StatTile grid.
///   3. The KPI number inks to an AA-safe token on a light card (contrast ≥ 4.5:1).

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

// ── shared harness helpers ─────────────────────────────────────────────────────
void _size(WidgetTester t, double w, double h) {
  t.view.physicalSize = Size(w, h);
  t.view.devicePixelRatio = 1.0;
  addTearDown(() {
    t.view.resetPhysicalSize();
    t.view.resetDevicePixelRatio();
  });
}

/// Wrap [child] in a MediaQuery that forces a large accessibility text scale so we
/// can prove the dense layouts don't overflow at the top of the app-wide clamp.
Widget _scaled(Widget child, {double scale = 1.3}) => MediaQuery(
  data: MediaQueryData(textScaler: TextScaler.linear(scale)),
  child: child,
);

// ── punch page harness (mirrors punch_render_test) ─────────────────────────────
Position _pos() => Position(
  latitude: 12.9716,
  longitude: 77.5946,
  timestamp: DateTime(2026, 6, 7),
  accuracy: 8,
  altitude: 0,
  altitudeAccuracy: 0,
  heading: 0,
  headingAccuracy: 0,
  speed: 0,
  speedAccuracy: 0,
);

class _FakeAttendanceApi extends AttendanceApi {
  _FakeAttendanceApi(this._today) : super(_DummyClient());
  final TodayStatus _today;
  @override
  Future<TodayStatus> today() async => _today;
}

class _FakeLocation extends LocationService {
  const _FakeLocation();
  @override
  Future<bool> isServiceEnabled() async => true;
  @override
  Future<LocationPermission> checkPermission() async =>
      LocationPermission.whileInUse;
  @override
  Future<LocationPermission> requestPermission() async =>
      LocationPermission.whileInUse;
  @override
  Future<Position> currentFix({Duration? timeLimit}) async => _pos();
}

const _branchGeo = TodayStatus(
  state: 'not_punched_in',
  branchName: 'HQ Bengaluru',
  branchLat: 12.9716,
  branchLng: 77.5946,
  geofenceRadiusM: 150,
  shiftStart: '09:00',
  shiftEnd: '18:00',
);

AppState _state() {
  final s = AppState();
  s.setSession(
    user: const AppUser(id: 'me', tenantId: 't1', role: 'user', name: 'Worker'),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

Widget _wrapPunch(TodayStatus today, {double scale = 1.3}) {
  final state = _state();
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<AttendanceApi>.value(value: _FakeAttendanceApi(today)),
      Provider<LocationService>.value(value: const _FakeLocation()),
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
      // Force the large accessibility font over the whole subtree.
      builder: (context, child) => _scaled(child!, scale: scale),
      home: const PunchInOutPage(),
    ),
  );
}

Future<void> _settle(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 50));
  await t.pump(const Duration(milliseconds: 50));
}

// ── app-shell harness (mirrors app_shell_render_test) ──────────────────────────
Widget _shellHost({
  required AppUser user,
  String activeNav = 'leads',
  double scale = 1.0,
}) {
  final appState = AppState();
  appState.updateCurrentUser(user);
  final api = ApiClient(appState);

  Widget shellRoute(String nav, String body) => AppShell(
    activeNav: nav,
    child: Center(child: Text(body)),
  );

  final router = GoRouter(
    initialLocation: '/host',
    routes: [
      GoRoute(path: '/host', builder: (_, _) => shellRoute(activeNav, 'HOST')),
      GoRoute(
        path: '/app/settings',
        builder: (_, _) => shellRoute('settings', 'SETTINGS'),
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
        create: (_) => NotificationsController(NotificationApi(api), appState),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp.router(
      theme: buildAppTheme(),
      // Only interpose the scaling MediaQuery when actually scaling — an identity
      // MediaQuery wrapper here perturbs how bySemanticsLabel resolves the tree.
      builder: scale == 1.0
          ? null
          : (context, child) => _scaled(child!, scale: scale),
      routerConfig: router,
    ),
  );
}

void main() {
  const admin = AppUser(
    id: 'u1',
    tenantId: 't1',
    role: 'admin',
    name: 'Ada Admin',
    isCrmUser: true,
  );

  group('semantic labels on icon-only actions', () {
    testWidgets(
      'AppButton icon-only exposes a semantic label (not just a tooltip)',
      (t) async {
        _size(t, 400, 700);
        await t.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: Scaffold(
              body: Center(
                child: AppButton(
                  label: 'Export CSV',
                  icon: Icons.download_rounded,
                  forceIconOnly: true,
                  onPressed: () {},
                ),
              ),
            ),
          ),
        );
        await t.pump();
        // The collapsed action carries a real screen-reader NAME, so TalkBack
        // announces "Export CSV, button" — a tooltip alone would not.
        expect(find.bySemanticsLabel('Export CSV'), findsOneWidget);
        // And it's still a button in the a11y tree.
        expect(
          t.getSemantics(find.bySemanticsLabel('Export CSV')),
          isSemantics(isButton: true),
        );
      },
    );

    testWidgets('shell top-bar icon actions are screen-reader nameable', (
      t,
    ) async {
      final handle = t.ensureSemantics();
      _size(t, 1280, 900);
      await t.pumpWidget(_shellHost(user: admin));
      await t.pump();
      await t.pump(const Duration(milliseconds: 50));
      // The theme toggle / Help / Notifications IconButtons carry a `tooltip`,
      // which Flutter exposes as SemanticsProperties.tooltip (announced by
      // TalkBack/VoiceOver) — assert each node has that tooltip so the control is
      // never a nameless icon. (Tooltip lives in `tooltip`, not `label`, so
      // find.bySemanticsLabel would NOT match these — that's expected.)
      for (final tip in const [
        'Switch to dark mode',
        'Help',
        'Notifications',
      ]) {
        expect(
          t.getSemantics(find.byTooltip(tip)),
          isSemantics(tooltip: tip, isButton: true),
          reason: '$tip is not a nameable button for a screen reader',
        );
      }
      // The Account avatar is never a nameless control: it exposes an explicit
      // accessible name ('Account menu', announced alongside the user initials)
      // plus a Tooltip('Account'), and is an actionable button. The label also
      // carries the initials, so match the name by pattern, not an exact string.
      final account = find.bySemanticsLabel(RegExp('Account menu'));
      expect(
        account,
        findsOneWidget,
        reason: 'the Account avatar has no screen-reader name',
      );
      expect(t.getSemantics(account), isSemantics(isButton: true));
      handle.dispose();
    });

    testWidgets(
      'collapsed desktop rail exposes a semantic label per group icon',
      (t) async {
        final handle = t.ensureSemantics();
        _size(t, 1280, 900);
        await t.pumpWidget(_shellHost(user: admin));
        await t.pump();
        await t.pump(const Duration(milliseconds: 50));
        // The resting (collapsed) rail shows one icon per GROUP with NO visible
        // label text — so each carries an explicit semantic name + button role
        // (added in _collapsedIcon). For an admin these group icons are
        // Organization (first), CRM, Integration and Settings (the account group,
        // id 'account' but surfaced under the label 'Settings').
        for (final group in const ['Organization', 'CRM', 'Settings']) {
          expect(
            find.bySemanticsLabel(group),
            findsOneWidget,
            reason: 'collapsed rail icon "$group" has no screen-reader label',
          );
          expect(
            t.getSemantics(find.bySemanticsLabel(group)),
            isSemantics(isButton: true),
          );
        }
        handle.dispose();
      },
    );
  });

  group('large font (textScaler 1.3) — no overflow', () {
    testWidgets('punch hero renders at 1.3 with no RenderFlex overflow', (
      t,
    ) async {
      _size(t, 400, 900); // a phone at a large accessibility font
      await t.pumpWidget(_wrapPunch(_branchGeo));
      await _settle(t);
      expect(find.text('PUNCH IN'), findsOneWidget);
      expect(
        t.takeException(),
        isNull,
        reason: 'punch hero overflowed at textScaler 1.3',
      );
      // Cancel any page timers before teardown.
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('a KPI StatTile grid renders at 1.3 with no overflow', (
      t,
    ) async {
      _size(t, 360, 700); // a small phone — the tightest KPI grid
      await t.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: _scaled(
              SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: StatGrid(
                  children: const [
                    StatTile(
                      label: 'Present today',
                      value: '128',
                      color: AppColors.success,
                      icon: Icons.check_circle_outline,
                    ),
                    StatTile(
                      label: 'On leave',
                      value: '7',
                      color: AppColors.warning,
                      icon: Icons.beach_access_outlined,
                    ),
                    StatTile(
                      label: 'Absent',
                      value: '12',
                      color: AppColors.error,
                      icon: Icons.cancel_outlined,
                    ),
                    StatTile(
                      label: 'Late arrivals',
                      value: '3',
                      color: AppColors.tertiary,
                      icon: Icons.timelapse_outlined,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await t.pump();
      expect(find.text('128'), findsOneWidget);
      expect(
        t.takeException(),
        isNull,
        reason: 'KPI StatTile grid overflowed at textScaler 1.3',
      );
    });
  });

  group('KPI contrast', () {
    testWidgets('StatTile inks the value to an AA-safe token on a light card', (
      t,
    ) async {
      _size(t, 400, 400);
      await t.pumpWidget(
        MaterialApp(
          theme: buildLightTheme(),
          home: const Scaffold(
            body: StatTile(
              label: 'Absent',
              value: '12',
              color: AppColors.error,
              icon: Icons.cancel_outlined,
            ),
          ),
        ),
      );
      await t.pump();
      // The big number text is inked (errorInk), NOT the bright hue that fails
      // 4.5:1 on white; the icon keeps the bright hue.
      final valueText = t.widget<Text>(find.text('12'));
      expect(valueText.style!.color, AppColors.errorInk);
      final icon = t.widget<Icon>(find.byIcon(Icons.cancel_outlined));
      expect(icon.color, AppColors.error);
    });
  });
}
