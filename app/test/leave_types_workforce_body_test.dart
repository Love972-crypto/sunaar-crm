import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/leave_type.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/leave_types_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/leave_type_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

/// `/app/leave-types` — the shared W4/W5 body contract.
///
/// The page-level gutter is banded by `anvBandFor` (edges 600 and 1024), NOT by
/// `Responsive` (edge 900). 700 and 1000 are in the width list precisely because
/// they are the two widths where the two schemes disagree: the old code took
/// `context.pageHeaderPadding` for the header and
/// `context.isCompact ? AppSpacing.lg : AppSpacing.xl` for the list, both of
/// which turn over at 900 — so 700 got a phone's inset and 1000 a desktop's.
///
/// Figma Leave types Desktop `99:837` / DARK `103:2959`, Tablet `101:2577`,
/// Mobile `102:2630` / DARK `103:3781`.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

LeaveType _type({
  String id = 'lt-1',
  String key = 'CL',
  String name = 'Casual Leave',
  bool isActive = true,
}) => LeaveType.fromJson({
  'id': id,
  'key': key,
  'name': name,
  'accrual_pattern': 'annual',
  'default_annual_quota': '12',
  'accrual_every_n_present_days': null,
  'is_paid': true,
  'is_active': isActive,
  'min_service_months': 0,
  'requests_count': 0,
  'pending_count': 0,
  'default_entitlement_amount': null,
  'is_flexible_off': false,
  'assigned_count': 0,
  'can_delete': false,
});

class _FakeLeaveTypeApi extends LeaveTypeApi {
  _FakeLeaveTypeApi({List<LeaveType> types = const []})
    : types = List<LeaveType>.of(types),
      super(_DummyClient());

  final List<LeaveType> types;

  @override
  Future<List<LeaveType>> list({bool? active}) async =>
      types.where((type) => active == null || type.isActive == active).toList();
}

Widget _wrap(LeaveTypeApi api) {
  final state = AppState()
    ..setSession(
      user: AppUser(id: 'me', tenantId: 't1', role: 'admin', name: 'Boss'),
      accessToken: 'tok',
      refreshToken: 'ref',
    );
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<LeaveTypeApi>.value(value: api),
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
      home: const LeaveTypesPage(),
    ),
  );
}

void main() {
  // Tablet and desktop are deliberately IDENTICAL here (28/24/28/16); the band
  // edge that moves is 599 -> 600. 700 and 1000 are the disagreement widths
  // against the old `Responsive`-banded (900) scheme.
  const expectedHeaderPadding = <({double width, EdgeInsets padding})>[
    (width: 320, padding: EdgeInsets.fromLTRB(16, 16, 16, 12)),
    (width: 390, padding: EdgeInsets.fromLTRB(16, 16, 16, 12)),
    (width: 599, padding: EdgeInsets.fromLTRB(16, 16, 16, 12)),
    (width: 600, padding: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 700, padding: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 834, padding: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 1000, padding: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 1023, padding: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 1024, padding: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 1280, padding: EdgeInsets.fromLTRB(28, 24, 28, 16)),
  ];

  // gutterX per band, padY at the bottom — fromLTRB(gutterX, 0, gutterX, padY).
  // The top is 0 because the header above already spent the top pad and the
  // section gap below itself.
  const expectedBodyPadding = <({double width, EdgeInsets padding})>[
    (width: 320, padding: EdgeInsets.fromLTRB(16, 0, 16, 16)),
    (width: 390, padding: EdgeInsets.fromLTRB(16, 0, 16, 16)),
    (width: 599, padding: EdgeInsets.fromLTRB(16, 0, 16, 16)),
    (width: 600, padding: EdgeInsets.fromLTRB(28, 0, 28, 24)),
    (width: 700, padding: EdgeInsets.fromLTRB(28, 0, 28, 24)),
    (width: 834, padding: EdgeInsets.fromLTRB(28, 0, 28, 24)),
    (width: 1000, padding: EdgeInsets.fromLTRB(28, 0, 28, 24)),
    (width: 1023, padding: EdgeInsets.fromLTRB(28, 0, 28, 24)),
    (width: 1024, padding: EdgeInsets.fromLTRB(28, 0, 28, 24)),
    (width: 1280, padding: EdgeInsets.fromLTRB(28, 0, 28, 24)),
  ];

  /// One pump per width, with the loaded-page assertions every band shares.
  /// Each width is its OWN test so a regression names every width it breaks,
  /// not just the first one the loop reached.
  Future<void> pumpAt(WidgetTester tester, double width) async {
    tester.view.physicalSize = Size(width, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_wrap(_FakeLeaveTypeApi(types: [_type()])));
    // Entrance animations leave pending timers that fail at teardown; NEVER
    // pumpAndSettle here — `BrandLoadingView` carries a repeating animation.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    // Non-vacuity: a screen stuck on its spinner throws nothing, so prove the
    // LOADED page is on screen before measuring any geometry. Both strings
    // exist only after the active list resolved.
    expect(
      find.text('Casual Leave'),
      findsOneWidget,
      reason: 'policy card missing at ${width}px — page not loaded',
    );
    expect(
      find.text('1 active'),
      findsOneWidget,
      reason: 'header count chip missing at ${width}px — page not loaded',
    );
  }

  group('LeaveTypesPage — workforce header gutter', () {
    for (final entry in expectedHeaderPadding) {
      testWidgets('header inset at ${entry.width}px is ${entry.padding}', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        expect(
          tester.widget<Padding>(find.byKey(leaveTypesHeaderKey)).padding,
          entry.padding,
          reason: 'header padding at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('LeaveTypesPage — workforce body gutter', () {
    for (final entry in expectedBodyPadding) {
      testWidgets('body inset at ${entry.width}px is ${entry.padding}', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        expect(
          tester.widget<ListView>(find.byKey(leaveTypesBodyKey)).padding,
          entry.padding,
          reason: 'policy list gutter at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });
}
