import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/custom_field_def.dart';
import 'package:anvatrix_crm/pages/app/custom_fields_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/custom_field_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

// `D-401` — CustomFieldsPage (`/app/settings/custom-fields`) adopts the shared
// workforce body: 28 across and 24 down on BOTH wide bands, 16/16 on a phone,
// with the header's bottom carrying the body's section gap (16 / 12).
//
// Frames: Custom fields Desktop `99:710` / DARK `103:2797`, Tablet `101:2247`,
// Mobile `102:2444` / DARK `103:3670`.
//
// The widths below are not decorative. The page used to compute its gutter as
// `context.useMobileNav ? AppSpacing.lg : AppSpacing.xl` — 16 or 24, banded on
// `Responsive`, whose edge is 900. The contract's edges are 600 and 1024, so
// **700 and 1000 are the decisive pair**: at 700 the old code handed a phone's
// 16 and at 1000 a desktop's 24, where the contract asks 28 at both. Drop 700
// and 1000 and this test can no longer tell a 900-boundary regression from the
// real thing.
//
// This file is page-dedicated ON PURPOSE. `test/custom_fields_render_test.dart`
// is the screen's functional smoke (list, dialog, keyboard clearance) and is
// shared ground in a wave where six agents are editing at once; the band group
// lives here so neither file has to be merged by two owners.
class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeCustomFieldApi extends CustomFieldApi {
  _FakeCustomFieldApi(this._fields) : super(_DummyClient());
  final List<CustomFieldDef> _fields;
  @override
  Future<List<CustomFieldDef>> list() async => _fields;
}

const List<CustomFieldDef> _fields = [
  CustomFieldDef(
    key: 'budget_min',
    label: 'Budget min',
    type: CustomFieldType.currencyInr,
    id: '1',
    isPreset: true,
  ),
];

Widget _host() {
  final state = AppState();
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<CustomFieldApi>.value(value: _FakeCustomFieldApi(_fields)),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notifApi, state),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(theme: buildAppTheme(), home: const CustomFieldsPage()),
  );
}

void main() {
  group('D-401 Custom fields pads the workforce body, not a 900-banded 16/24', () {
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

      testWidgets('header pads $expected at ${width.toInt()}w', (tester) async {
        tester.view.physicalSize = Size(width, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(_host());
        // The shell runs an entrance animation and the page opens on
        // BrandLoadingView, which animates forever — one short pump leaves the
        // fake `list()` future unlanded and pumpAndSettle would never return.
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }

        // Non-vacuity: a page still on its spinner carries NO keyed Padding at
        // all, and `find.byKey` on nothing would make every geometry
        // expectation below vacuous. Prove the LOADED screen is on stage at
        // THIS width first — the intro line is pinned inside the keyed header,
        // and the field row only exists once the fake `list()` has landed and
        // been laid out.
        expect(
          find.descendant(
            of: find.byKey(customFieldsHeaderKey),
            matching: find.textContaining('under "Industry details" on every'),
          ),
          findsOneWidget,
          reason: 'the keyed page header is not on stage at ${width.toInt()}w',
        );
        expect(
          find.descendant(
            of: find.byKey(customFieldsBodyKey),
            matching: find.text('Budget min'),
          ),
          findsOneWidget,
          reason: 'no custom-field row rendered at ${width.toInt()}w',
        );

        expect(
          tester.widget<Padding>(find.byKey(customFieldsHeaderKey)).padding,
          expected,
          reason:
              'workforceHeaderPadding must stay banded at ${width.toInt()}w; '
              'the useMobileNav ? 16 : 24 this replaced turns over at 900, not '
              'at 600/1024 — so it shows up at 700 and 1000 first.',
        );

        // The contract's promise is that the header and the list below it sit
        // at the SAME x. The body spends no top pad (the header already did)
        // and closes the block with the body's own bottom pad.
        expect(
          tester.widget<Padding>(find.byKey(customFieldsBodyKey)).padding,
          EdgeInsets.fromLTRB(expected.left, 0, expected.right, expected.top),
          reason:
              'the field list must share the header gutter at '
              '${width.toInt()}w',
        );
        // A phone-width RenderFlex overflow used to fire here: the metadata
        // chip row wanted 248px inside 236 on a 390px preset row. That was
        // NEVER a gutter bug (this page's mobile gutter was 16 before the
        // contract and is 16 after it) — it is why `_fieldRow`'s type chip is
        // `Flexible` now. Keep this assertion: it is the only thing standing
        // between that stripe and a phone.
        expect(tester.takeException(), isNull);
      });
    }
  });
}
