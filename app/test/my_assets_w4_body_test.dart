import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/asset_management.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/my_assets_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/asset_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/asset_ui.dart';
import 'package:anvatrix_crm/widgets/paged_list_view.dart';

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeNotificationsController extends NotificationsController {
  _FakeNotificationsController(super.api, super.state);

  @override
  void start() {}

  @override
  Future<void> refreshUnread() async {}
}

const _assignment = AssetAssignment(
  id: 'assignment-1',
  assetId: 'asset-1',
  assetCode: 'MYA-001',
  assetTypeId: 'type-laptop',
  assetTypeName: 'Laptop',
  employeeId: 'me',
  employeeName: 'Asset Tester',
  employeeCode: 'EMP-1',
  branchName: 'Head Office',
  status: 'active',
  acknowledgementState: 'acknowledged',
  revision: 2,
);

class _FakeAssetApi extends AssetApi {
  _FakeAssetApi() : super(_DummyClient());

  @override
  Future<AssetMetrics> metrics({
    bool ownOnly = false,
    String? employeeId,
  }) async => const AssetMetrics(
    availableUnits: 0,
    activeAssignments: 7,
    pendingAcknowledgements: 3,
    openRequests: 4,
  );

  @override
  Future<AssetPage<AssetAssignment>> listAssignments({
    String? search,
    String? status,
    String? assetTypeId,
    String? branchId,
    String? issueFrom,
    String? issueTo,
    String? employeeId,
    bool ownOnly = false,
    int page = 1,
    int limit = 50,
  }) async => AssetPage<AssetAssignment>(
    data: const [_assignment],
    page: page,
    limit: limit,
    total: 1,
  );

  @override
  Future<AssetPage<AssetRequest>> listRequests({
    String? search,
    String? status,
    String? requestType,
    String? branchId,
    String? requestedFrom,
    String? requestedTo,
    String? employeeId,
    bool ownOnly = false,
    int page = 1,
    int limit = 50,
  }) async => AssetPage<AssetRequest>(
    data: const [],
    page: page,
    limit: limit,
    total: 0,
  );

  @override
  Future<AssetPage<AssetRecovery>> listRecoveries({
    String? employeeId,
    String? status,
    bool ownOnly = false,
    int page = 1,
    int limit = 50,
  }) async => AssetPage<AssetRecovery>(
    data: const [],
    page: page,
    limit: limit,
    total: 0,
  );
}

AppState _employeeState() {
  final state = AppState();
  state.setSession(
    user: AppUser(
      id: 'me',
      tenantId: 'tenant-1',
      branchId: 'branch-1',
      role: 'user',
      name: 'Asset Tester',
      isCrmUser: true,
    ),
    accessToken: 'access-token',
    refreshToken: 'refresh-token',
  );
  return state;
}

Widget _pageHost(AssetApi api) {
  final state = _employeeState();
  final notificationApi = NotificationApi(_DummyClient());
  final notifications = _FakeNotificationsController(notificationApi, state);
  addTearDown(notifications.dispose);

  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<NotificationApi>.value(value: notificationApi),
      ChangeNotifierProvider<NotificationsController>.value(
        value: notifications,
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
      Provider<AssetApi>.value(value: api),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      home: const MyAssetsPage(),
    ),
  );
}

Future<void> _disposePage(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  // ── W4 workforce body contract (`D-401`) ────────────────────────────────
  //
  // My assets — `90:688` / DARK `93:1980`, both at 390. A phone-only screen:
  // the MOBILE row (16 / 16 / 12) is the frame-backed one, and it is identical
  // to the Today family's independently measured body, which is why one getter
  // set serves both. The 600+ rows (28 / 24 / 16) are the wave's convention,
  // which the route needs because it really does render in a desktop window
  // inside the nav shell.
  //
  // The widths separate the contract's bands (599→600, 1023→1024) from the
  // `Responsive` switch at 900 that the app's legacy page insets key off.
  // 700 and 1000 are the decisive pair: the old page carried a flat
  // `EdgeInsets.fromLTRB(16, 12, 16, 32)` and every `Responsive`-banded
  // alternative (`pageHeaderPadding`, `isCompact ? 16 : 24`) flips at 900, so
  // at 700 it hands out a phone's inset and at 1000 a desktop's — both wrong
  // against band edges of 600 and 1024.
  group('W4 workforce body contract', () {
    const bandWidths = <double>[
      320,
      390,
      599, // mobile band: 16 / 16 / 12
      600,
      700,
      834,
      1000,
      1023, // tablet band: 28 / 24 / 16
      1024,
      1280, // desktop band: identical to tablet
    ];

    EdgeInsets expectedHeaderPadding(double width) => width < 600
        ? const EdgeInsets.fromLTRB(16, 16, 16, 12)
        : const EdgeInsets.fromLTRB(28, 24, 28, 16);

    testWidgets('page header gutter is banded on 600/1024, not on 900', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // Measured first, compared once. Asserting inside the loop would abort on
      // the first bad width and hide the rest; the whole point of the width
      // list is to show WHICH band edges a regression moved.
      final measured = <String, EdgeInsetsGeometry>{};
      final expected = <String, EdgeInsetsGeometry>{};

      for (final width in bandWidths) {
        final label = '${width.toInt()}px';
        tester.view.physicalSize = Size(width, 1000);
        await tester.pumpWidget(_pageHost(_FakeAssetApi()));
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }

        // Non-vacuity, INSIDE the loop and BEFORE any geometry: a screen stuck
        // on its spinner throws nothing and would let every padding assertion
        // below pass against a page that never loaded. `MYA-001` is the title
        // of the one assignment card the fake API returns, and `7` is the
        // loaded metric behind "Active assignments" — both only exist once the
        // page's two fetches have landed.
        expect(
          find.text('MYA-001'),
          findsWidgets,
          reason: 'loaded assignment row at $label',
        );
        expect(find.text('7'), findsWidgets, reason: 'loaded metric at $label');

        measured[label] = tester
            .widget<Padding>(find.byKey(myAssetsHeaderKey))
            .padding;
        expected[label] = expectedHeaderPadding(width);

        expect(tester.takeException(), isNull, reason: 'overflow at $label');
        await _disposePage(tester);
      }

      expect(measured, expected);
    });

    testWidgets('the list body shares the header gutter on every band', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final measured = <String, EdgeInsetsGeometry?>{};
      final expected = <String, EdgeInsetsGeometry?>{};

      for (final width in bandWidths) {
        final label = '${width.toInt()}px';
        tester.view.physicalSize = Size(width, 1000);
        await tester.pumpWidget(_pageHost(_FakeAssetApi()));
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }

        expect(
          find.text('MYA-001'),
          findsWidgets,
          reason: 'loaded assignment row at $label',
        );

        // One scroll owner: the header is a child of this list, so the gutter
        // sits on the cards and the list itself only closes the body with the
        // contract's bottom pad. Composed, a card is inset from the window by
        // exactly the gutter the header block above it spends, and the body
        // ends on the same pad the header opened with.
        final header = expectedHeaderPadding(width);
        final listPadding = tester
            .widget<ListView>(
              find
                  .descendant(
                    of: find.byType(PagedListView<AssetAssignment>),
                    matching: find.byType(ListView),
                  )
                  .first,
            )
            .padding;
        final cardGutter = tester
            .widget<Padding>(
              find
                  .ancestor(
                    of: find.byType(AssetAssignmentCard),
                    matching: find.byType(Padding),
                  )
                  .first,
            )
            .padding;
        measured[label] = (listPadding ?? EdgeInsets.zero)
            .add(cardGutter)
            .resolve(TextDirection.ltr);
        expected[label] = EdgeInsets.fromLTRB(
          header.left,
          0,
          header.right,
          header.top,
        );

        expect(tester.takeException(), isNull, reason: 'overflow at $label');
        await _disposePage(tester);
      }

      expect(measured, expected);
    });

    // The W4 siblings pin their header above an `Expanded` list. Adopting that
    // structure here was measured and REJECTED: this page's header is a title
    // row + four stat tiles + the section switcher + the filter toolbar, and
    // pinning it overflowed by 112px at 844x390, 127px at 667x375 (any modern
    // phone in landscape — the app sets no orientation lock) and 40px at
    // 320x480. Keeping one scroll owner costs the contract nothing, and this
    // test is what stops the pinned structure coming back.
    testWidgets('short viewports stay overflow-safe', (tester) async {
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final overflows = <String, Object?>{};

      for (final size in const [
        Size(844, 390), // landscape phone
        Size(667, 375), // landscape phone, narrower
        Size(320, 480), // small portrait phone
        Size(390, 600), // short portrait / split window
      ]) {
        final label = '${size.width.toInt()}x${size.height.toInt()}';
        tester.view.physicalSize = size;
        await tester.pumpWidget(_pageHost(_FakeAssetApi()));
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }

        // Non-vacuity: the card can sit below the fold on a 390px-tall
        // viewport and a lazy list never builds it, so prove the LOADED page
        // with the metric the header paints — `7` only exists once
        // `AssetApi.metrics` has returned.
        expect(find.text('7'), findsWidgets, reason: 'loaded metric at $label');

        overflows[label] = tester.takeException();
        await _disposePage(tester);
      }

      expect(overflows, {
        '844x390': null,
        '667x375': null,
        '320x480': null,
        '390x600': null,
      });
    });
  });
}
