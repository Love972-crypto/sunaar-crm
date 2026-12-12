import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/shift.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/shifts_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/shift_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_paged_data_table.dart';
import 'package:anvatrix_crm/widgets/in_memory_windowed_list.dart';

// NOTE: file-level rationale, deliberately written with `//` and not `///`.
// A `///` block binds to the next declaration, so an explanation of the
// contract would silently become the dartdoc of `_DummyClient` below.
//
// Shifts (/app/shifts) on the shared W4/W5 body contract. The page header and
// the body under it share ONE page gutter, banded by `anvBandFor` at the
// contract's 600 and 1024 edges:
//
//   320 / 390 / 599  -> fromLTRB(16, 16, 16, 12) header, (16, 0, 16, 16) body
//   600 .. 1280      -> fromLTRB(28, 24, 28, 16) header, (28, 0, 28, 24) body
//
// The padding edge that moves is 599 -> 600. 700 and 1000 are the decisive
// pair: the page used to take its header inset from a getter banded on the
// mobile-nav switch at 900, so a 700px window got a phone's gutter and a
// 1000px window a desktop's — both wrong against edges of 600 and 1024.
// Those two widths are why this file asserts a ten-width sweep instead of one
// phone and one desktop.
//
// Figma Shifts — Desktop `3906:12550` / DARK `103:2719`, Tablet `101:2105`,
// Mobile `102:2382` / DARK `103:3627`.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

const _shift = Shift(
  id: '11111111-1111-1111-1111-111111111111',
  name: 'General',
  startTime: '09:30',
  endTime: '18:30',
  weeklyOffDays: [0],
  employeeCount: 5,
);

class _FakeShiftApi extends ShiftApi {
  _FakeShiftApi() : super(_DummyClient());

  @override
  Future<ShiftPage> listRegistry({
    String? search,
    bool? active,
    bool? overnight,
    String? weeklyOffDay,
    String? staffing,
    int page = 1,
    int limit = 200,
  }) async => const ShiftPage(items: [_shift], page: 1, limit: 200, total: 1);
}

AppState _adminState() {
  final state = AppState();
  state.setSession(
    user: AppUser(id: 'me', tenantId: 't1', role: 'admin', name: 'Tester'),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return state;
}

Widget _wrap(Widget child, ShiftApi api) {
  final state = _adminState();
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<ShiftApi>.value(value: api),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notifApi, state),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(theme: buildAppTheme(), home: child),
  );
}

// The contract's two answers. 599 takes the phone's, 600 the wide band's.
EdgeInsets _expectedHeader(double width) => width < 600
    ? const EdgeInsets.fromLTRB(16, 16, 16, 12)
    : const EdgeInsets.fromLTRB(28, 24, 28, 16);

EdgeInsets _expectedBody(double width) => width < 600
    ? const EdgeInsets.fromLTRB(16, 0, 16, 16)
    : const EdgeInsets.fromLTRB(28, 0, 28, 24);

const _widths = <double>[320, 390, 599, 600, 700, 834, 1000, 1023, 1024, 1280];

void main() {
  for (final width in _widths) {
    testWidgets(
      'Shifts header and body share the contract gutter at ${width.toInt()}px',
      (tester) async {
        tester.view.physicalSize = Size(width, 1600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(_wrap(const ShiftsPage(), _FakeShiftApi()));

        // Non-vacuity: the shift NAME only exists once rows are laid out —
        // the loading branch is a BrandLoadingView (compact) or the table
        // shell's own spinner (>=1024), and neither can render 'General'.
        var loaded = false;
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
          if (find.text('General').evaluate().isNotEmpty) loaded = true;
        }
        expect(
          loaded,
          isTrue,
          reason: 'Shifts never left its loading state at ${width}px',
        );

        expect(
          tester.widget<Padding>(find.byKey(shiftsHeaderKey)).padding,
          _expectedHeader(width),
          reason: 'header gutter at ${width}px',
        );

        if (width >= 1024) {
          final table = tester.widget<AppPagedDataTable<Shift>>(
            find.byType(AppPagedDataTable<Shift>),
          );
          expect(
            table.padding,
            _expectedBody(width),
            reason: 'table shell gutter at ${width}px',
          );
        } else {
          final list = tester.widget<InMemoryWindowedListView<Shift>>(
            find.byKey(shiftsBodyKey),
          );
          expect(
            list.padding,
            _expectedBody(width),
            reason: 'card registry gutter at ${width}px',
          );
        }

        expect(tester.takeException(), isNull);
      },
    );
  }
}
