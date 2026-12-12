import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/punch_result.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/attendance_api.dart';
import 'package:anvatrix_crm/services/location_service.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/pages/app/punch_in_out_page.dart';

// Render-verifies the Day-53 hero punch page in its key states (button state, GPS-permission,
// dead-ends, load error) with fake AttendanceApi + LocationService — no real GPS, no network.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

Position _pos({
  double lat = 12.9716,
  double lng = 77.5946,
  double accuracy = 8,
}) => Position(
  latitude: lat,
  longitude: lng,
  timestamp: DateTime(2026, 6, 7),
  accuracy: accuracy,
  altitude: 0,
  altitudeAccuracy: 0,
  heading: 0,
  headingAccuracy: 0,
  speed: 0,
  speedAccuracy: 0,
);

class _FakeAttendanceApi extends AttendanceApi {
  _FakeAttendanceApi(this._today, {this.error, this.punchError})
    : super(_DummyClient());
  final TodayStatus _today;
  final Object? error;
  // When set, a punchIn/punchOut call throws this instead of succeeding —
  // used to exercise the 429 rate-limit countdown.
  final Object? punchError;

  @override
  Future<TodayStatus> today() async {
    if (error != null) throw error!;
    return _today;
  }

  @override
  Future<PunchResult> punchIn({
    required double lat,
    required double lng,
    double? accuracyM,
    required bool isMock,
    String? deviceId,
  }) async {
    if (punchError != null) throw punchError!;
    return const PunchResult(id: '1', status: 'present');
  }

  @override
  Future<PunchResult> punchOut({
    required double lat,
    required double lng,
    double? accuracyM,
    required bool isMock,
    String? deviceId,
  }) async {
    if (punchError != null) throw punchError!;
    // A punch-out during the shift starts a break (the accidental-punch-out recovery).
    return const PunchResult(
      id: '1',
      status: 'present',
      state: 'on_break',
      source: 'auto_punch_out',
    );
  }

  @override
  Future<PunchResult> breakStart({
    required double lat,
    required double lng,
    double? accuracyM,
    required bool isMock,
    String? deviceId,
  }) async {
    if (punchError != null) throw punchError!;
    return const PunchResult(
      id: '1',
      status: 'present',
      state: 'on_break',
      source: 'explicit',
    );
  }

  @override
  Future<PunchResult> endDay({
    required double lat,
    required double lng,
    double? accuracyM,
    required bool isMock,
    String? deviceId,
  }) async {
    if (punchError != null) throw punchError!;
    return const PunchResult(
      id: '1',
      status: 'present',
      state: 'punched_out',
      workedMinutes: 480,
      overtimeMinutes: 0,
      breakMinutesActual: 0,
    );
  }
}

class _FakeLocation extends LocationService {
  const _FakeLocation({
    this.perm = LocationPermission.whileInUse,
    this.servicesOn = true,
    this.fixError,
  });
  final LocationPermission perm;
  final bool servicesOn;
  // When set, currentFix() throws this instead of returning a position — drives the
  // GPS-failure / web-block paths (a denied browser, a timeout, an unresolved fix).
  final Object? fixError;

  @override
  Future<bool> isServiceEnabled() async => servicesOn;
  @override
  Future<LocationPermission> checkPermission() async => perm;
  @override
  Future<LocationPermission> requestPermission() async => perm;
  @override
  Future<Position> currentFix({Duration? timeLimit}) async {
    if (fixError != null) throw fixError!;
    return _pos();
  }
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

AppState _state({String role = 'user'}) {
  final s = AppState();
  s.setSession(
    user: AppUser(id: 'me', tenantId: 't1', role: role, name: 'Worker'),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

Widget _wrap(
  TodayStatus today, {
  LocationService? loc,
  AppState? appState,
  Object? error,
  Object? punchError,
  bool? forceWeb,
  bool clay = false,
  ThemeMode themeMode = ThemeMode.light,
}) {
  final state = appState ?? _state();
  final notifApi = NotificationApi(_DummyClient());
  final page = PunchInOutPage(forceWeb: forceWeb);
  final home = clay ? HrmsClayScope(child: page) : page;
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<AttendanceApi>.value(
        value: _FakeAttendanceApi(today, error: error, punchError: punchError),
      ),
      Provider<LocationService>.value(value: loc ?? const _FakeLocation()),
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
      home: home,
    ),
  );
}

double _contrast(Color foreground, Color background) {
  final foregroundLuminance = foreground.computeLuminance();
  final backgroundLuminance = background.computeLuminance();
  final lighter = foregroundLuminance > backgroundLuminance
      ? foregroundLuminance
      : backgroundLuminance;
  final darker = foregroundLuminance > backgroundLuminance
      ? backgroundLuminance
      : foregroundLuminance;
  return (lighter + 0.05) / (darker + 0.05);
}

void _wide(WidgetTester tester) {
  tester.view.physicalSize = const Size(1200, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void _sized(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

// Let the chained init futures (today → services → permission → fix) settle. Timed pumps —
// NEVER pumpAndSettle (BrandLoadingView + ConfettiWidget carry repeating animations).
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  testWidgets(
    'not punched in + a GPS fix → PUNCH IN button + at-branch distance',
    (tester) async {
      _wide(tester);
      await tester.pumpWidget(_wrap(_branchGeo));
      await _settle(tester);
      expect(find.text('PUNCH IN'), findsOneWidget);
      expect(find.textContaining('at your branch'), findsOneWidget);
    },
  );

  testWidgets('punched in → PUNCH OUT button', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        const TodayStatus(
          state: 'punched_in',
          branchName: 'HQ',
          branchLat: 12.9716,
          branchLng: 77.5946,
          geofenceRadiusM: 150,
          shiftStart: '09:00',
          shiftEnd: '18:00',
        ),
      ),
    );
    await _settle(tester);
    expect(find.text('PUNCH OUT'), findsOneWidget);
  });

  testWidgets('working → "Take a break" + "End day early" secondary actions', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        TodayStatus(
          state: 'punched_in',
          branchName: 'HQ',
          branchLat: 12.9716,
          branchLng: 77.5946,
          geofenceRadiusM: 150,
          shiftStart: '09:00',
          shiftEnd: '18:00',
          punchInAt: DateTime.now().subtract(const Duration(hours: 2)),
        ),
      ),
    );
    await _settle(tester);
    expect(find.text('PUNCH OUT'), findsOneWidget);
    expect(find.text('Take a break'), findsOneWidget);
    expect(find.text('End day early'), findsOneWidget);
    // Cancel the live work-timer ticker before teardown.
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('on break → PUNCH IN (resume) + ON BREAK timer + End day', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        TodayStatus(
          state: 'on_break',
          branchName: 'HQ',
          branchLat: 12.9716,
          branchLng: 77.5946,
          geofenceRadiusM: 150,
          shiftStart: '09:00',
          shiftEnd: '18:00',
          punchInAt: DateTime.now().subtract(const Duration(hours: 2)),
          onBreakStartedAt: DateTime.now().subtract(
            const Duration(minutes: 10),
          ),
        ),
      ),
    );
    await _settle(tester);
    expect(find.text('PUNCH IN'), findsOneWidget); // big button = resume
    expect(find.text('ON BREAK'), findsOneWidget);
    expect(find.text('End day'), findsOneWidget);
    // Cancel the live break-timer ticker before teardown.
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('no branch location → actionable dead-end (not the button)', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        const TodayStatus(
          state: 'not_punched_in',
          shiftStart: '09:00',
          shiftEnd: '18:00',
        ),
      ),
    );
    await _settle(tester);
    expect(find.textContaining('Branch location not set'), findsOneWidget);
    expect(find.text('PUNCH IN'), findsNothing);
  });

  testWidgets('location permission denied → Grant access (not the button)', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        _branchGeo,
        loc: const _FakeLocation(perm: LocationPermission.denied),
      ),
    );
    await _settle(tester);
    expect(find.text('Grant access'), findsOneWidget);
    expect(find.text('PUNCH IN'), findsNothing);
  });

  testWidgets('device location services off → Turn on location', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(_branchGeo, loc: const _FakeLocation(servicesOn: false)),
    );
    await _settle(tester);
    expect(find.text('Turn on location'), findsOneWidget);
    expect(find.text('PUNCH IN'), findsNothing);
  });

  testWidgets('today() fails → Retry', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        _branchGeo,
        error: DioException(
          requestOptions: RequestOptions(path: '/v1/attendance/today'),
        ),
      ),
    );
    await _settle(tester);
    expect(find.text('Retry'), findsWidgets);
  });

  testWidgets(
    'punch 429 → button flips to a live WAIT countdown (no stale PUNCH IN)',
    (tester) async {
      _wide(tester);
      // Mirrors what the ApiClient 429 interceptor stashes on the request before
      // re-throwing: a 429 response + the parsed/clamped Retry-After.
      final ro = RequestOptions(path: '/v1/attendance/punch')
        ..extra['__429_retry_after'] = 30
        ..extra['__429_toasted'] = true;
      final punch429 = DioException(
        requestOptions: ro,
        response: Response<dynamic>(requestOptions: ro, statusCode: 429),
      );
      await tester.pumpWidget(_wrap(_branchGeo, punchError: punch429));
      await _settle(tester);
      expect(find.text('PUNCH IN'), findsOneWidget);

      // Tap to punch → 429 → countdown starts.
      await tester.tap(find.text('PUNCH IN'));
      // Let the punch future reject + _handleError run (timed pumps — the page
      // carries repeating animations, so never pumpAndSettle).
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // Label flips from 'PUNCH IN' to the WAIT countdown. The seconds come from
      // the stashed Retry-After=30 measured against the REAL WALL CLOCK, so the
      // exact value is asserted loosely — which is what the comment here always
      // claimed and what the assertion below it did not do. It pinned
      // `WAIT 30s` exactly, and on 13-Sep-2026 it failed inside a full-suite run
      // (`Found 0 widgets with text "WAIT 30s"`) while passing on its own: under
      // parallel load enough real milliseconds pass between the 429 and this
      // line for the countdown to have ticked. One intermittently red test is
      // worse than none, because it stops anyone trusting the suite's baseline.
      //
      // Loose is not weak. The shape is still pinned to one widget, and the
      // NUMBER is still checked against the Retry-After it must come from — a
      // countdown that showed 0, or 900, or the wrong unit still fails.
      expect(find.text('PUNCH IN'), findsNothing);
      final Finder waitLabel = find.textContaining(RegExp(r'^WAIT \d+s$'));
      expect(waitLabel, findsOneWidget);
      final int shown = int.parse(
        RegExp(r'\d+').firstMatch(tester.widget<Text>(waitLabel).data!)!.group(0)!,
      );
      expect(
        shown,
        inInclusiveRange(27, 30),
        reason: 'the countdown must start from the stashed Retry-After of 30, '
            'give or take the wall-clock time this test itself burns',
      );
      // …and the disabled-state Semantics announces it as temporarily unavailable.
      expect(
        find.bySemanticsLabel(RegExp('temporarily unavailable')),
        findsOneWidget,
      );

      // Cancel the page's periodic ticker before the test tears down.
      await tester.pumpWidget(const SizedBox());
    },
  );

  // ── web geolocation flow (the "Grant access does nothing" launch bug) ──────────────────
  // On web the browser prompts INLINE at getCurrentPosition, so a denied/slow/blocked fix must
  // surface an ACTIONABLE state — never a silent return to the "Grant access" card. forceWeb
  // drives the web branches because kIsWeb is a const `false` under `flutter test`.

  testWidgets(
    'web · Grant access → a fix returns → PUNCH IN (permission flips via the fix)',
    (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        _wrap(
          _branchGeo,
          forceWeb: true,
          loc: const _FakeLocation(perm: LocationPermission.denied),
        ),
      );
      await _settle(tester);
      expect(find.text('Grant access'), findsOneWidget);

      await tester.tap(find.text('Grant access'));
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('PUNCH IN'), findsOneWidget);
    },
  );

  testWidgets(
    'web · Grant access → a failed fix → actionable error + Retry (NOT a silent dead-end)',
    (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        _wrap(
          _branchGeo,
          forceWeb: true,
          loc: const _FakeLocation(
            perm: LocationPermission.denied,
            fixError: 'no-fix',
          ),
        ),
      );
      await _settle(tester);
      expect(find.text('Grant access'), findsOneWidget);

      await tester.tap(find.text('Grant access'));
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 50));
      // The failure is SURFACED (not swallowed): an error card with a Retry, not the bare
      // "Grant access" card the user was stuck on. (The wide layout's right history panel
      // renders its own Retry, so assert the punch card's message specifically + ≥1 Retry.)
      expect(
        find.textContaining('Allow location for this site'),
        findsOneWidget,
      );
      expect(find.text('Retry'), findsWidgets);
      expect(find.text('Grant access'), findsNothing);
    },
  );

  testWidgets(
    'web · permission blocked → site-unblock guidance (not the no-op Open settings)',
    (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        _wrap(
          _branchGeo,
          forceWeb: true,
          loc: const _FakeLocation(perm: LocationPermission.deniedForever),
        ),
      );
      await _settle(tester);
      expect(find.textContaining('blocked for this site'), findsOneWidget);
      expect(find.text('Retry'), findsWidgets);
      expect(find.text('Open settings'), findsNothing);
    },
  );

  testWidgets(
    'a failed GPS fix surfaces an error + Retry (no blank / stuck screen)',
    (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        _wrap(
          _branchGeo,
          loc: const _FakeLocation(
            perm: LocationPermission.whileInUse,
            fixError: 'no-fix',
          ),
        ),
      );
      await _settle(tester);
      expect(find.text("Couldn't get your location"), findsOneWidget);
      expect(find.text('Retry'), findsWidgets);
    },
  );

  testWidgets('320 dark Clay uses one 16px gutter and AA shortcut icons', (
    tester,
  ) async {
    _sized(tester, const Size(320, 900));
    await tester.pumpWidget(
      _wrap(_branchGeo, clay: true, themeMode: ThemeMode.dark),
    );
    await _settle(tester);

    // `D-401` — the page gutter now rides on the keyed W4 header pad (the scroll
    // view itself pads nothing), so the "one 16px gutter" this test guards is
    // read off that block instead of off a flat `EdgeInsets.all(AppSpacing.lg)`.
    expect(
      tester.widget<Padding>(find.byKey(punchHeaderKey)).padding,
      const EdgeInsets.fromLTRB(16, 16, 16, 12),
    );
    final pageLists = tester
        .widgetList<ListView>(find.byType(ListView))
        .where((list) => list.padding == EdgeInsets.zero);
    expect(pageLists, hasLength(1));

    final headerSurface = find.byType(HrmsClaySurface).first;
    expect(tester.getTopLeft(headerSurface).dx, closeTo(AppSpacing.lg, 0.01));
    expect(
      tester.getSize(headerSurface).width,
      closeTo(320 - (2 * AppSpacing.lg), 0.01),
    );

    for (final iconData in const [
      Icons.calendar_month_rounded,
      Icons.event_available_rounded,
    ]) {
      final iconFinder = find.byIcon(iconData);
      final icon = tester.widget<Icon>(iconFinder);
      final well = tester
          .widgetList<Container>(
            find.ancestor(of: iconFinder, matching: find.byType(Container)),
          )
          .firstWhere(
            (container) =>
                container.constraints?.maxWidth == 40 &&
                container.decoration is BoxDecoration,
          );
      final background = (well.decoration! as BoxDecoration).color!;
      expect(background.a, 1);
      expect(_contrast(icon.color!, background), greaterThanOrEqualTo(4.5));
    }
    expect(tester.takeException(), isNull);
  });

  // ── D-401 · the W4 workforce body ─────────────────────────────────────────────
  //
  // Punch (`88:3` + the eight state frames — WORKING `88:44`, ON BREAK `88:92`,
  // OUTSIDE GEOFENCE `88:138`, LOCATION BLOCKED `88:177`, SAVED OFFLINE `88:219`,
  // DAY ENDED `88:259`, LATE WITH FINE `88:310`, RATE LIMITED `551:2901`) is drawn
  // only at 390, so the MOBILE row is the frame-backed one: 16 across, 16 down.
  // The wide rows are the wave's convention (28 / 24 / 16), which this route needs
  // because it really does render inside the desktop nav shell.
  //
  // The widths are not decorative. The page used to pad its scroll view with
  // `context.isCompact ? AppSpacing.lg : AppSpacing.xl` — a two-way switch on
  // `Responsive`, whose edge is 900 — while the contract's edges are 600 and 1024.
  // The two schemes only disagree BETWEEN those: at 700 the old code gives a
  // phone's 16 where the contract asks 28/24, and at 1000 it gives a desktop's 24
  // where the contract asks 28/24 with a 16 gap. Drop 700 and 1000 and this group
  // can no longer tell the two schemes apart.
  group('D-401 Punch pads the W4 workforce body, not the nav switch', () {
    for (final band in const <({double width, EdgeInsets expected})>[
      (width: 320, expected: EdgeInsets.fromLTRB(16, 16, 16, 12)),
      (width: 390, expected: EdgeInsets.fromLTRB(16, 16, 16, 12)),
      (width: 599, expected: EdgeInsets.fromLTRB(16, 16, 16, 12)),
      (width: 600, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
      (width: 700, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
      (width: 834, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
      (width: 1000, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
      (width: 1023, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
      (width: 1024, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
      (width: 1280, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    ]) {
      final double width = band.width;
      final EdgeInsets expected = band.expected;

      testWidgets('body pads $expected at ${width.toInt()}w', (tester) async {
        tester.view.physicalSize = Size(width, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(_wrap(_branchGeo));
        // The init chain is today() → services → permission → fix, each on its
        // own microtask, and the shell runs an entrance animation; one short
        // pump can leave the page on its spinner.
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }

        // Non-vacuity: a page still spinning (or stuck on a GPS card) pads
        // nothing, so prove the LOADED punch UI is on stage at THIS width first.
        // Both markers come from the fetched status: the branch name inside the
        // header block, and the big button's live label.
        expect(
          find.descendant(
            of: find.byKey(punchHeaderKey),
            matching: find.text('HQ Bengaluru'),
          ),
          findsOneWidget,
          reason:
              'the loaded branch header is not on stage at '
              '${width.toInt()}w',
        );
        expect(
          find.text('PUNCH IN'),
          findsOneWidget,
          reason: 'the punch button is not on stage at ${width.toInt()}w',
        );

        expect(
          tester.widget<Padding>(find.byKey(punchHeaderKey)).padding,
          expected,
          reason:
              'workforceHeaderPadding must stay banded at ${width.toInt()}w; '
              'the old `isCompact ? AppSpacing.lg : AppSpacing.xl` turns over '
              'at 900, not at 600/1024, so a revert shows up at 700 and 1000 '
              'first.',
        );

        // The gutter must be applied exactly ONCE — the scroll view above the
        // header block carries no inset of its own.
        expect(
          tester
              .widget<ListView>(
                find.ancestor(
                  of: find.byKey(punchHeaderKey),
                  matching: find.byType(ListView),
                ),
              )
              .padding,
          EdgeInsets.zero,
          reason:
              'the scroll view must not add a second gutter at '
              '${width.toInt()}w',
        );

        // The body under the header: the same gutter, no top pad (the header
        // block already spent it), the band's vertical pad at the bottom.
        expect(
          tester.widget<Padding>(find.byKey(punchBodyKey)).padding,
          EdgeInsets.fromLTRB(
            expected.left,
            0,
            expected.right,
            width < 600 ? 16 : 24,
          ),
          reason:
              'the body under the header must share the gutter at '
              '${width.toInt()}w',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });
}
