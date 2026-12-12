import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/website_forms_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/lead_forms_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_paged_data_table.dart';
import 'package:anvatrix_crm/widgets/app_side_sheet.dart';
import 'package:anvatrix_crm/widgets/filter_bar.dart';

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeLeadFormsApi extends LeadFormsApi {
  _FakeLeadFormsApi({this.forms}) : super(_DummyClient());

  final List<LeadForm>? forms;

  @override
  Future<List<LeadForm>> list() async =>
      forms ??
      const [
        LeadForm(
          id: 'form-1',
          publicKey: 'pk_website_form_1',
          name: 'Main website enquiry',
          isActive: true,
          submissionCount: 42,
          embedSnippet: '<script src="https://example.test/form.js"></script>',
          fields: [
            FormFieldConfig(
              key: 'name',
              label: 'Name',
              enabled: true,
              required: true,
            ),
            FormFieldConfig(
              key: 'phone',
              label: 'Phone',
              enabled: true,
              required: true,
            ),
          ],
        ),
      ];
}

class _FakeNotifications extends NotificationsController {
  _FakeNotifications(super.api, super.state);

  @override
  void start() {}

  @override
  Future<void> refreshUnread() async {}
}

Widget _host({required bool dark, List<LeadForm>? forms}) {
  final state = AppState();
  state.setSession(
    user: const AppUser(
      id: 'admin-1',
      tenantId: 'tenant-1',
      role: 'admin',
      name: 'Admin User',
      isCrmUser: true,
    ),
    accessToken: 'token',
    refreshToken: 'refresh',
  );
  final notificationApi = NotificationApi(_DummyClient());
  final notifications = _FakeNotifications(notificationApi, state);
  addTearDown(notifications.dispose);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<LeadFormsApi>.value(value: _FakeLeadFormsApi(forms: forms)),
      Provider<NotificationApi>.value(value: notificationApi),
      ChangeNotifierProvider<NotificationsController>.value(
        value: notifications,
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      home: const WebsiteFormsPage(),
    ),
  );
}

void _setSize(WidgetTester tester, double width) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 1100);
  addTearDown(() {
    tester.view.resetDevicePixelRatio();
    tester.view.resetPhysicalSize();
  });
}

void main() {
  for (final dark in [false, true]) {
    for (final width in [1023.0, 1024.0]) {
      testWidgets('website forms use ${width >= 1024 ? 'table' : 'cards'} at '
          '${width.toInt()} in ${dark ? 'dark' : 'light'} mode', (
        tester,
      ) async {
        _setSize(tester, width);
        await tester.pumpWidget(_host(dark: dark));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump();

        expect(
          find.byType(DataTable),
          width >= 1024 ? findsOneWidget : findsNothing,
        );
        expect(find.text('Main website enquiry'), findsOneWidget);
        expect(find.textContaining('42'), findsWidgets);
        if (width >= 1024) {
          final registry = tester.widget<AppPagedDataTable<LeadForm>>(
            find.byType(AppPagedDataTable<LeadForm>),
          );
          expect(registry.columnFilters.keys, [1, 2]);
          expect(registry.columnFilters[1]!.label, 'Submissions');
          expect(registry.columnFilters[2]!.label, 'Status');
        } else {
          final fab = tester.widget<FilterFab>(find.byType(FilterFab));
          expect(fab.filters.map((filter) => filter.label), [
            'Submissions',
            'Status',
          ]);
        }
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets(
    'submission-state filter applies to the complete bounded registry',
    (tester) async {
      _setSize(tester, 1024);
      const forms = [
        LeadForm(
          id: 'with-submissions',
          publicKey: 'pk_with',
          name: 'Used form',
          isActive: true,
          submissionCount: 4,
          fields: [],
        ),
        LeadForm(
          id: 'without-submissions',
          publicKey: 'pk_without',
          name: 'Unused form',
          isActive: true,
          submissionCount: 0,
          fields: [],
        ),
      ];
      await tester.pumpWidget(_host(dark: false, forms: forms));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      var registry = tester.widget<AppPagedDataTable<LeadForm>>(
        find.byType(AppPagedDataTable<LeadForm>),
      );
      registry.columnFilters[1]!.onChanged('no_submissions');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));

      expect(find.text('Unused form'), findsOneWidget);
      expect(find.text('Used form'), findsNothing);
      expect(find.text('Total pages: 1 | Records: 1'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('compact Website Forms reveals loaded forms 50 at a time', (
    tester,
  ) async {
    _setSize(tester, 390);
    final forms = List.generate(
      51,
      (index) => LeadForm(
        id: 'window-form-${index + 1}',
        publicKey: 'pk_window_${index + 1}',
        name: 'Website form ${index + 1}',
        isActive: true,
        submissionCount: index,
        embedSnippet: '<script data-form="${index + 1}"></script>',
        fields: const [
          FormFieldConfig(
            key: 'phone',
            label: 'Phone',
            enabled: true,
            required: true,
          ),
        ],
      ),
    );

    await tester.pumpWidget(_host(dark: false, forms: forms));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(find.text('Website form 51'), findsNothing);
    final scrollable = find.descendant(
      of: find.byKey(const ValueKey('in-memory-window-list-view')),
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is Scrollable &&
            widget.physics is AlwaysScrollableScrollPhysics,
      ),
    );
    expect(scrollable, findsOneWidget);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('in-memory-window-load-more')),
      2400,
      scrollable: scrollable,
    );
    await tester.tap(find.byKey(const ValueKey('in-memory-window-load-more')));
    await tester.pump();
    await tester.scrollUntilVisible(
      find.text('Website form 51'),
      800,
      scrollable: scrollable,
    );

    expect(find.text('Website form 51'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Customize form side sheet keeps Save above keyboard at 320', (
    tester,
  ) async {
    _setSize(tester, 320);
    addTearDown(tester.view.resetViewInsets);

    await tester.pumpWidget(_host(dark: false));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    final customize = find.byTooltip('Customize');
    await tester.ensureVisible(customize);
    await tester.pump();
    await tester.tap(customize);
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(AppSideSheetScaffold), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    tester.view.physicalSize = const Size(320, 640);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final sheetFields = find.descendant(
      of: find.byType(AppSideSheetScaffold),
      matching: find.byType(EditableText),
    );
    await tester.tap(sheetFields.first);
    tester.view.viewInsets = const FakeViewPadding(bottom: 260);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final media = MediaQuery.of(tester.element(find.byType(WebsiteFormsPage)));
    expect(
      tester.getRect(find.text('Save')).bottom,
      lessThanOrEqualTo(media.size.height - media.viewInsets.bottom),
    );
    expect(tester.takeException(), isNull);
  });
}
