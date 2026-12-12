import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/payslip.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/payslip_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/pages/app/my_payslips_page.dart';

// Render tests for the Day-9 "My Payslips" self-service page (ZERO coverage before this
// file). Fake PayslipApi, no network — mirrors the Day-63 leave_render_test harness 1:1
// (the _wrap MultiProvider, the _state AppState, the _DummyClient/_FakePayslipApi pair,
// timed pump()). NEVER pumpAndSettle — BrandLoadingView carries a repeating animation
// that never settles. The page is mounted DIRECTLY (no GoRoute) per the Day-9 plan.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

Payslip _slip({
  String id = 'ps-1',
  String userId = 'me',
  String month = '2026-06',
  bool published = true,
  String? url = 'https://r2.example/payslip.pdf',
}) => Payslip.fromJson({
  'id': id,
  'user_id': userId,
  'run_line_id': 'rl-$id',
  'period_month': month,
  'published_at': published ? '2026-06-30T10:00:00Z' : null,
  'created_at': '2026-06-30T10:00:00Z',
  'download_url': url,
});

class _FakePayslipApi extends PayslipApi {
  _FakePayslipApi({this.mine = const [], this.listError})
    : super(_DummyClient());

  final List<Payslip> mine;
  final Object? listError;

  int downloadCalls = 0;
  String? lastDownloadId;

  @override
  Future<List<Payslip>> myPayslips({String? month}) async {
    if (listError != null) throw listError!;
    return mine;
  }

  @override
  Future<String?> downloadUrl(String payslipId) async {
    downloadCalls++;
    lastDownloadId = payslipId;
    return 'https://r2.example/fresh.pdf';
  }
}

AppState _state({String userId = 'me', String role = 'user'}) {
  final s = AppState();
  s.setSession(
    user: AppUser(id: userId, tenantId: 't1', role: role, name: 'Worker'),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

Widget _wrap(
  Widget page, {
  required _FakePayslipApi api,
  bool clay = false,
  ThemeMode themeMode = ThemeMode.light,
}) {
  final state = _state();
  final notifApi = NotificationApi(_DummyClient());
  final home = clay ? HrmsClayScope(child: page) : page;
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<PayslipApi>.value(value: api),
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
  final lighter = foreground.computeLuminance() > background.computeLuminance()
      ? foreground.computeLuminance()
      : background.computeLuminance();
  final darker = foreground.computeLuminance() > background.computeLuminance()
      ? background.computeLuminance()
      : foreground.computeLuminance();
  return (lighter + 0.05) / (darker + 0.05);
}

void _sized(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

// Let the async fetch (initState → myPayslips) settle. Timed pumps — NEVER
// pumpAndSettle (BrandLoadingView carries a repeating animation).
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 60));
  await tester.pump(const Duration(milliseconds: 60));
}

void main() {
  // 0 ─ pure model: an empty list / malformed month must not throw, and a missing
  // url must null-out (the page's null-check + the empty-state both lean on this).
  group('Payslip model parsing', () {
    test('PayslipApi-shaped empty list parses to []', () {
      final list = ((<String, dynamic>{'payslips': []})['payslips'] as List)
          .map((e) => Payslip.fromJson(e as Map<String, dynamic>))
          .toList();
      expect(list, isEmpty);
    });

    test('a row with no download_url → hasDownload=false, month preserved', () {
      final p = Payslip.fromJson({
        'id': 'x',
        'user_id': 'me',
        'period_month': '2026-06',
        'download_url': '',
      });
      expect(p.hasDownload, isFalse);
      expect(p.periodMonth, '2026-06');
    });
  });

  // 1 ─ list renders the human month label + a Download action per row.
  testWidgets('list: month label + Download per published row', (tester) async {
    _sized(tester, const Size(1200, 1600));
    await tester.pumpWidget(
      _wrap(
        const MyPayslipsPage(),
        api: _FakePayslipApi(
          mine: [
            _slip(id: 'ps-jun', month: '2026-06'),
            _slip(id: 'ps-may', month: '2026-05'),
          ],
        ),
      ),
    );
    await _settle(tester);

    expect(find.text('June 2026'), findsOneWidget);
    expect(find.text('May 2026'), findsOneWidget);
    // One Download action per row.
    expect(find.text('Download'), findsNWidgets(2));
    // Published rows carry the Published chip.
    expect(find.text('Published'), findsNWidgets(2));
  });

  // 2 ─ a not-yet-published row shows the Pending chip (state never by colour alone).
  testWidgets('list: an unpublished row → Pending chip', (tester) async {
    _sized(tester, const Size(1200, 1600));
    await tester.pumpWidget(
      _wrap(
        const MyPayslipsPage(),
        api: _FakePayslipApi(
          mine: [_slip(id: 'ps-pending', month: '2026-06', published: false)],
        ),
      ),
    );
    await _settle(tester);

    expect(find.text('June 2026'), findsOneWidget);
    expect(find.text('Pending'), findsOneWidget);
  });

  // 3 ─ empty: no payslips → the friendly EmptyState (no list, no Download).
  testWidgets('empty: no payslips → EmptyState', (tester) async {
    _sized(tester, const Size(1200, 1600));
    await tester.pumpWidget(
      _wrap(const MyPayslipsPage(), api: _FakePayslipApi(mine: const [])),
    );
    await _settle(tester);

    expect(find.text('No payslips yet'), findsOneWidget);
    expect(find.text('Download'), findsNothing);
  });

  // 4 ─ error: the list call fails → retryable error state.
  testWidgets('error: a failed fetch → retryable error state', (tester) async {
    _sized(tester, const Size(1200, 1600));
    await tester.pumpWidget(
      _wrap(
        const MyPayslipsPage(),
        api: _FakePayslipApi(
          listError: DioException(
            requestOptions: RequestOptions(path: '/v1/payslips'),
            response: Response(
              requestOptions: RequestOptions(path: '/v1/payslips'),
              statusCode: 500,
            ),
          ),
        ),
      ),
    );
    await _settle(tester);

    expect(find.text('Could not load your payslips'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });

  // 5 ─ tapping Download re-mints a FRESH presigned url via downloadUrl(id)
  // (the list url expires) — we assert the api was hit with the right id.
  testWidgets('download: tap re-mints a fresh url via downloadUrl(id)', (
    tester,
  ) async {
    _sized(tester, const Size(1200, 1600));
    final api = _FakePayslipApi(
      mine: [_slip(id: 'ps-jun', month: '2026-06')],
    );
    await tester.pumpWidget(_wrap(const MyPayslipsPage(), api: api));
    await _settle(tester);

    expect(api.downloadCalls, 0);
    await tester.tap(find.text('Download'));
    await _settle(tester);

    // The page re-minted a fresh url for the tapped row before launching it.
    expect(api.downloadCalls, 1);
    expect(api.lastDownloadId, 'ps-jun');
  });

  // 6 ─ mobile breakpoint: the page still renders the list without throwing
  // (no page-level overflow at 360 — Download collapses to an icon button).
  testWidgets('mobile (360): list renders cleanly', (tester) async {
    _sized(tester, const Size(360, 800));
    await tester.pumpWidget(
      _wrap(
        const MyPayslipsPage(),
        api: _FakePayslipApi(
          mine: [_slip(id: 'ps-jun', month: '2026-06')],
        ),
      ),
    );
    await _settle(tester);

    expect(find.text('June 2026'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('320 dark Clay keeps one 16px gutter and AA document ink', (
    tester,
  ) async {
    _sized(tester, const Size(320, 800));
    await tester.pumpWidget(
      _wrap(
        const MyPayslipsPage(),
        api: _FakePayslipApi(mine: [_slip(id: 'ps-jun')]),
        clay: true,
        themeMode: ThemeMode.dark,
      ),
    );
    await _settle(tester);

    // The page gutter now lives on the two keyed blocks (W4 contract, D-401),
    // not on the scroll view itself.
    expect(
      tester.widget<Padding>(find.byKey(myPayslipsHeaderKey)).padding,
      const EdgeInsets.fromLTRB(16, 16, 16, 12),
    );

    final listSurface = find.byType(HrmsClaySurface);
    expect(tester.getTopLeft(listSurface).dx, closeTo(AppSpacing.lg, 0.01));
    expect(
      tester.getSize(listSurface).width,
      closeTo(320 - (2 * AppSpacing.lg), 0.01),
    );

    final tilePadding = tester
        .widgetList<Padding>(
          find.ancestor(
            of: find.text('June 2026'),
            matching: find.byType(Padding),
          ),
        )
        .where(
          (padding) =>
              padding.padding ==
              const EdgeInsets.symmetric(
                horizontal: AppSpacing.lg,
                vertical: AppSpacing.md,
              ),
        );
    expect(tilePadding, isNotEmpty);

    final iconFinder = find.descendant(
      of: listSurface,
      matching: find.byIcon(Icons.receipt_long_outlined),
    );
    final icon = tester.widget<Icon>(iconFinder);
    final well = tester
        .widgetList<Container>(
          find.ancestor(of: iconFinder, matching: find.byType(Container)),
        )
        .firstWhere(
          (container) =>
              container.constraints?.maxWidth == 38 &&
              container.decoration is BoxDecoration,
        );
    final background = (well.decoration! as BoxDecoration).color!;
    expect(background.a, 1);
    expect(_contrast(icon.color!, background), greaterThanOrEqualTo(4.5));
    expect(tester.takeException(), isNull);
  });

  // 8 ─ W4 body contract (`D-401`): ONE page gutter for the header block and
  // the list, banded by `anvBandFor` — edges at 600 and 1024, NOT `Responsive`'s
  // 900. 700 and 1000 are precisely the widths the old
  // `isCompact ? AppSpacing.lg : AppSpacing.xl` inset got wrong in BOTH
  // directions: a phone's 16 at 700, a 24 that is not the contract's 28 at 1000.
  group('W4 body contract — page gutter by band', () {
    const headerByWidth = <(double, EdgeInsets)>[
      (320, EdgeInsets.fromLTRB(16, 16, 16, 12)),
      (390, EdgeInsets.fromLTRB(16, 16, 16, 12)),
      (599, EdgeInsets.fromLTRB(16, 16, 16, 12)),
      (600, EdgeInsets.fromLTRB(28, 24, 28, 16)),
      (700, EdgeInsets.fromLTRB(28, 24, 28, 16)),
      (834, EdgeInsets.fromLTRB(28, 24, 28, 16)),
      (1000, EdgeInsets.fromLTRB(28, 24, 28, 16)),
      (1023, EdgeInsets.fromLTRB(28, 24, 28, 16)),
      (1024, EdgeInsets.fromLTRB(28, 24, 28, 16)),
      (1280, EdgeInsets.fromLTRB(28, 24, 28, 16)),
    ];

    for (final entry in headerByWidth) {
      final width = entry.$1;
      final header = entry.$2;
      testWidgets('${width.toInt()} → header $header', (tester) async {
        _sized(tester, Size(width, 1000));
        await tester.pumpWidget(
          _wrap(
            const MyPayslipsPage(),
            api: _FakePayslipApi(
              mine: [
                _slip(id: 'ps-jun', month: '2026-06'),
                _slip(id: 'ps-may', month: '2026-05'),
              ],
            ),
          ),
        );
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }

        // Non-vacuity FIRST: the LOADED rows, not just the page title — a
        // still-loading page would otherwise let the geometry read pass on a
        // widget that isn't there.
        expect(find.text('June 2026'), findsOneWidget);
        expect(find.text('May 2026'), findsOneWidget);

        expect(
          tester.widget<Padding>(find.byKey(myPayslipsHeaderKey)).padding,
          header,
        );
        // The body block sits under that header: same gutter, no top pad (the
        // header already spent it), the body's pad-Y at the bottom.
        expect(
          tester.widget<Padding>(find.byKey(myPayslipsBodyKey)).padding,
          EdgeInsets.fromLTRB(header.left, 0, header.right, header.top),
        );
        expect(tester.takeException(), isNull);
      });
    }
  });
}
