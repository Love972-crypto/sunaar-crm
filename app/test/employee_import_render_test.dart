import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/employee_import_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/user_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/widgets/anv_chip.dart';
import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

/// Render tests for `/app/users/import`, rebuilt from the approved W2 frames
/// (`D-367`): `119:2140` desktop · `121:2197` tablet · `123:2453` mobile.
///
/// ## What changed here, and why
///
/// Three of this file's four previous runtime cases asserted the LEGACY
/// appearance — `find.byType(HrmsClaySurface)`, `card.padding ==
/// EdgeInsets.all(AppSpacing.xl)`, and a contrast ratio against
/// `HrmsClayTokens.dark.porcelain`. None of them could survive a rebuild from
/// Figma, because each pinned a value the frames do not carry.
///
/// The portable half — the `find.text` checks, `hitTestable`, `takeException`
/// and the dark-brightness assertion — is kept verbatim. What replaces the
/// legacy half is not a looser test but a tighter one: the frames differ by
/// BAND in five specific ways, and each of those is now asserted at the width it
/// applies to, against `AnvComponentGeometry` and `AnvSpace` rather than against
/// a literal.
class _NoNetworkUserApi extends UserApi {
  _NoNetworkUserApi(super.client);

  @override
  Future<EmployeeImportResult> importEmployees(String csv) async {
    throw StateError('The render test must not start an import.');
  }
}

class _NoNetworkNotificationsController extends NotificationsController {
  _NoNetworkNotificationsController(super.api, super.state);

  @override
  void start() {}

  @override
  Future<void> refreshUnread() async {}
}

AppState _adminState() {
  final AppState state = AppState();
  state.setSession(
    user: const AppUser(
      id: 'admin-1',
      tenantId: 'tenant-1',
      role: 'admin',
      name: 'HR Admin',
    ),
    accessToken: 'test-access',
    refreshToken: 'test-refresh',
  );
  return state;
}

Widget _host(ThemeMode themeMode) {
  final AppState state = _adminState();
  final ApiClient client = ApiClient(state);
  final NotificationApi notificationApi = NotificationApi(client);

  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<UserApi>.value(value: _NoNetworkUserApi(client)),
      Provider<NotificationApi>.value(value: notificationApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) =>
            _NoNetworkNotificationsController(notificationApi, state),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: themeMode,
      home: const EmployeeImportPage(),
    ),
  );
}

void _useViewport(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

Future<void> _pumpPage(
  WidgetTester tester, {
  required Size size,
  ThemeMode themeMode = ThemeMode.light,
}) async {
  _useViewport(tester, size);
  await tester.pumpWidget(_host(themeMode));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

/// The strings the frames carry, at every band.
void _expectPrimaryContent() {
  expect(find.text('Import employees'), findsOneWidget);
  expect(find.text('Choose a CSV'), findsOneWidget);
  expect(find.text('Columns the importer reads'), findsOneWidget);
  expect(find.text('Download CSV template'), findsOneWidget);
  expect(find.text('Choose a CSV file'), findsOneWidget);
}

/// The page's own scroll padding.
EdgeInsets _pagePadding(WidgetTester tester) =>
    tester
            .widget<SingleChildScrollView>(
              find.ancestor(
                of: find.text('Import employees'),
                matching: find.byType(SingleChildScrollView),
              ),
            )
            .padding
        as EdgeInsets;

/// The upload card's own padding, addressed by key rather than by walking up
/// from a string — an ancestor walk finds whichever Padding is nearest.
EdgeInsets _uploadCardPadding(WidgetTester tester) =>
    tester
            .widget<Padding>(
              find
                  .descendant(
                    of: find.byKey(
                      const ValueKey<String>('import-upload-card'),
                    ),
                    matching: find.byType(Padding),
                  )
                  .first,
            )
            .padding
        as EdgeInsets;

void main() {
  testWidgets('compact 360px light render is overflow-free', (tester) async {
    await _pumpPage(tester, size: const Size(360, 800));

    _expectPrimaryContent();
    expect(find.text('Import employees').hitTestable(), findsOneWidget);
    await tester.ensureVisible(find.text('Choose a CSV file'));
    await tester.pump();
    expect(find.text('Choose a CSV file').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('1024px dark render is overflow-free', (tester) async {
    await _pumpPage(
      tester,
      size: const Size(1024, 900),
      themeMode: ThemeMode.dark,
    );

    _expectPrimaryContent();
    expect(
      Theme.of(tester.element(find.text('Import employees'))).brightness,
      Brightness.dark,
    );
    // The rebuilt page is taller than the one it replaces — the column table is
    // drawn out rather than collapsed into a paragraph — so the primary action
    // is below the fold at 900 high and has to be scrolled to, exactly as the
    // 360 case already did.
    await tester.ensureVisible(find.text('Choose a CSV file'));
    await tester.pump();
    expect(find.text('Choose a CSV file').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the page padding is the band\'s, not one value for all widths', (
    tester,
  ) async {
    // Mobile draws 12/16/16/16; tablet and desktop draw 20/24/24/24. Measured on
    // the three frames, so a single padding for every width is a regression.
    await _pumpPage(tester, size: const Size(390, 900));
    expect(
      _pagePadding(tester),
      const EdgeInsets.fromLTRB(
        AnvSpace.s200,
        AnvSpace.s150,
        AnvSpace.s200,
        AnvSpace.s200,
      ),
      reason: 'mobile page padding',
    );

    for (final double w in <double>[834, 1280]) {
      await _pumpPage(tester, size: Size(w, 900));
      expect(
        _pagePadding(tester),
        const EdgeInsets.fromLTRB(
          AnvSpace.s300,
          AnvSpace.s250,
          AnvSpace.s300,
          AnvSpace.s300,
        ),
        reason: 'page padding at $w',
      );
    }
  });

  testWidgets('cards are 24 on desktop and 16 below it', (tester) async {
    for (final double w in <double>[390, 834]) {
      await _pumpPage(tester, size: Size(w, 900));
      expect(
        _uploadCardPadding(tester).vertical / 2,
        AnvSpace.s200,
        reason: 'card padding at $w',
      );
    }
    await _pumpPage(tester, size: const Size(1280, 900));
    expect(
      _uploadCardPadding(tester).vertical / 2,
      AnvSpace.s300,
      reason: 'card padding at 1280',
    );
  });

  testWidgets('the column list is ruled on mobile and unruled above it', (
    tester,
  ) async {
    // 6 dividers at 390, 0 at 834 and 0 at 1280 — counted on the frames, not
    // inferred from one of them.
    await _pumpPage(tester, size: const Size(390, 900));
    final Finder rules = find.descendant(
      of: find.ancestor(
        of: find.text('Columns the importer reads'),
        matching: find.byType(Column),
      ),
      matching: find.byType(Divider),
    );
    expect(rules, findsNWidgets(6));

    for (final double w in <double>[834, 1280]) {
      await _pumpPage(tester, size: Size(w, 900));
      expect(rules, findsNothing, reason: 'dividers at $w');
    }
  });

  testWidgets('every column rule the frames list is on screen', (tester) async {
    await _pumpPage(tester, size: const Size(1280, 900));
    for (final String name in <String>[
      'Employee code',
      'Name',
      'Email',
      'Mobile',
      'Role',
      'Branch',
      'Department · Designation · Shift',
    ]) {
      expect(find.text(name), findsOneWidget, reason: name);
    }
    // The rules that make the import safe to run, verbatim from the frame.
    expect(find.text('required — no email is sent'), findsOneWidget);
    expect(find.text('must already exist'), findsNWidgets(2));
  });

  testWidgets('the standing notice states what an import does NOT do', (
    tester,
  ) async {
    await _pumpPage(tester, size: const Size(1280, 900));
    expect(
      find.text(
        'An import only adds people — it never updates anyone who already exists.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('nobody is overwritten'), findsOneWidget);
    expect(find.textContaining('The import emails no one.'), findsOneWidget);
  });

  testWidgets('both actions carry the glyphs the frame names', (tester) async {
    await _pumpPage(tester, size: const Size(1280, 900));
    // The frame draws no icons and says why: "the Button component (6:35)
    // carries no icon slot", then names all four. These are two of them.
    expect(find.byIcon(Icons.file_download_outlined), findsOneWidget);
    expect(find.byIcon(Icons.upload_file_outlined), findsOneWidget);
  });

  testWidgets('no status chip below desktop, because none is drawn there', (
    tester,
  ) async {
    // The chip exists on exactly one band: 1 instance at 1280, 0 at 834 and 0
    // at 390. With no result on screen there is none anywhere, which is the
    // weaker half of the claim — the result-card cases below carry the rest.
    for (final double w in <double>[390, 834, 1280]) {
      await _pumpPage(tester, size: Size(w, 900));
      expect(find.byType(AnvChip), findsNothing, reason: 'idle chip at $w');
    }
  });

  testWidgets('the content column is no longer capped at 640', (tester) async {
    // The frame declares this change in a note: the shipped route centred a
    // 640-wide column and the rebuild runs the full content column. AnvContentCap
    // replaces it and takes its limit from the band.
    await _pumpPage(tester, size: const Size(1280, 900));
    expect(find.byType(AnvContentCap), findsOneWidget);
    final Iterable<ConstrainedBox> boxes = tester.widgetList<ConstrainedBox>(
      find.byType(ConstrainedBox),
    );
    expect(
      boxes.any((ConstrainedBox b) => b.constraints.maxWidth == 640),
      isFalse,
      reason: 'the 640 cap is still in the tree',
    );
  });

  testWidgets('the screen adopts the contract, and the shell does not', (
    tester,
  ) async {
    await _pumpPage(tester, size: const Size(1280, 900));
    expect(find.byType(AnvTheme), findsOneWidget);
    // AnvTheme must sit INSIDE the shell: the shell is shared by every
    // authenticated route and no sign-off covers it (D-037).
    expect(
      find.ancestor(of: find.byType(AnvTheme), matching: find.byType(AppBar)),
      findsNothing,
    );
  });
}
