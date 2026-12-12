import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/dpdp_dsr_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/dpdp_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/paged_list_view.dart';

// `D-401` — Data-subject requests (DPDP, `/app/settings/dpdp`) on the shared
// body contract. Frames: Desktop `3906:12455` (DARK `103:2550`) · Tablet
// `101:1727` · Mobile `102:2133` (DARK `103:3489`).
//
// This file is deliberately written with `//` and not `///`: a dartdoc block
// here would bind itself to the first declaration below it (the fake API), so
// the page's contract would end up documenting a test double.
//
// The page used to take its page-level gutter from the app-wide compact header
// inset, which bands on **900**. The contract's bands are 320-599 / 600-1023 /
// 1024+ and pad **28 across on BOTH the tablet and desktop bands**, 16 on
// mobile. The two schemes therefore disagree over a wide stretch, and the
// widths that expose it are 700 (old scheme: a phone's 16/12/16/8, contract:
// 28/24/28/16) and 1000 (old scheme: a desktop's 24/22/24/12, contract:
// 28/24/28/16) — so both are in the width list below and neither may be
// dropped. 599->600 is the one edge where the numbers actually move.
class _Client extends ApiClient {
  _Client() : super(AppState());
}

class _Notifications extends NotificationsController {
  _Notifications(super.api, super.state);

  @override
  void start() {}

  @override
  Future<void> refreshUnread() async {}
}

class _DpdpApi extends DpdpApi {
  _DpdpApi() : super(_Client());

  static final _rows = [
    DsrEntry(
      id: 'dsr-1',
      requestType: 'access',
      status: 'pending',
      requestedBy: 'admin-1',
      subjectName: 'Asha Rao',
      subjectEmail: 'asha@example.com',
      createdAt: DateTime(2026, 7, 10),
    ),
  ];

  @override
  Future<DsrListResponse> listDsr({
    String? status,
    String? requestType,
    String? query,
    String? from,
    String? to,
    String? cursor,
    int limit = 50,
  }) async => DsrListResponse(items: _rows, nextCursor: null);

  @override
  Future<PagedResult<DsrEntry>> listDsrPage({
    String? status,
    String? requestType,
    String? query,
    String? from,
    String? to,
    required int page,
    required int limit,
  }) async => PagedResult<DsrEntry>(_rows, _rows.length);
}

Widget _host() {
  final state = AppState()
    ..setSession(
      user: const AppUser(
        id: 'admin-1',
        tenantId: 'tenant-1',
        role: 'admin',
        name: 'Admin',
        isCrmUser: true,
      ),
      accessToken: 'access',
      refreshToken: 'refresh',
    );
  final notificationApi = NotificationApi(_Client());
  final notifications = _Notifications(notificationApi, state);
  addTearDown(notifications.dispose);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider(create: (_) => LoadingController()),
      Provider<NotificationApi>.value(value: notificationApi),
      ChangeNotifierProvider<NotificationsController>.value(
        value: notifications,
      ),
      ChangeNotifierProvider(create: (_) => ThemeController.initial()),
      Provider<DpdpApi>.value(value: _DpdpApi()),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: ThemeMode.light,
      home: const DpdpDsrPage(),
    ),
  );
}

void main() {
  const cases = <({double width, EdgeInsets header})>[
    (width: 320, header: EdgeInsets.fromLTRB(16, 16, 16, 12)),
    (width: 390, header: EdgeInsets.fromLTRB(16, 16, 16, 12)),
    (width: 599, header: EdgeInsets.fromLTRB(16, 16, 16, 12)),
    (width: 600, header: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 700, header: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 834, header: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 1000, header: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 1023, header: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 1024, header: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 1280, header: EdgeInsets.fromLTRB(28, 24, 28, 16)),
  ];

  group('DpdpDsrPage · shared body contract', () {
    for (final c in cases) {
      testWidgets('page gutter is ${c.header} @ ${c.width.toInt()}px', (
        tester,
      ) async {
        tester.view.physicalSize = Size(c.width, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(_host());
        // Entrance animations leave pending timers that fail at teardown if the
        // frames are not pumped out.
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));

          // Non-vacuity, asserted inside the loop so a screen that never left
          // its spinner cannot pass. The compact branch shows a centred
          // "Loading privacy requests..." view and the desktop branch shows the
          // table's own loader; neither can contain a subject name, so a real
          // row is proof the LOADED page is on screen at this width.
          expect(
            find.text('Asha Rao'),
            findsWidgets,
            reason: 'a loaded DSR row is on screen @ ${c.width.toInt()}px',
          );
        }

        expect(
          tester.widget<Padding>(find.byKey(dpdpDsrHeaderKey)).padding,
          c.header,
          reason: 'header gutter @ ${c.width.toInt()}px',
        );

        expect(
          tester.takeException(),
          isNull,
          reason: 'DpdpDsrPage overflowed @ ${c.width.toInt()}px',
        );
      });
    }
  });
}
