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

import 'support/app_text_field_finders.dart';

// Custom-fields admin screen (§7.23) render smoke — list, preset badge, empty state,
// and the Add dialog. Timed pump()s (BrandLoadingView animates → never pumpAndSettle).

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeCustomFieldApi extends CustomFieldApi {
  _FakeCustomFieldApi(this._fields) : super(_DummyClient());
  final List<CustomFieldDef> _fields;
  @override
  Future<List<CustomFieldDef>> list() async => _fields;
}

Widget _wrap(List<CustomFieldDef> fields) {
  final state = AppState();
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<CustomFieldApi>.value(value: _FakeCustomFieldApi(fields)),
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

void _size(WidgetTester t, double w, double h) {
  t.view.physicalSize = Size(w, h);
  t.view.devicePixelRatio = 1.0;
  addTearDown(() {
    t.view.resetPhysicalSize();
    t.view.resetDevicePixelRatio();
  });
}

void main() {
  testWidgets('renders the field list with type + preset badges', (t) async {
    _size(t, 420, 900);
    await t.pumpWidget(
      _wrap(const [
        CustomFieldDef(
          key: 'budget_min',
          label: 'Budget min',
          type: CustomFieldType.currencyInr,
          id: '1',
          isPreset: true,
        ),
        CustomFieldDef(
          key: 'config',
          label: 'Configuration',
          type: CustomFieldType.enumChoice,
          options: ['1BHK', '2BHK'],
          id: '2',
          required: true,
        ),
      ]),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    expect(find.text('Budget min'), findsOneWidget);
    expect(find.text('Configuration'), findsOneWidget);
    expect(find.text('Add field'), findsOneWidget); // FAB
    expect(find.text('Amount (₹)'), findsOneWidget); // currency type chip
    expect(find.text('Dropdown'), findsOneWidget); // enum type chip
    expect(find.text('Preset'), findsOneWidget); // budget_min is a preset
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'wide registry uses the AppShell workspace instead of a 720px clamp',
    (t) async {
      _size(t, 1440, 900);
      await t.pumpWidget(
        _wrap(const [
          CustomFieldDef(
            key: 'budget_min',
            label: 'Budget min',
            type: CustomFieldType.currencyInr,
            id: '1',
          ),
        ]),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));

      expect(
        t.getSize(find.byKey(const ValueKey('custom-field-row-1'))).width,
        greaterThan(900),
      );
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('empty state, then the Add dialog opens with name + type', (
    t,
  ) async {
    _size(t, 420, 900);
    await t.pumpWidget(_wrap(const []));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    expect(find.textContaining('No custom fields yet'), findsOneWidget);

    await t.tap(find.text('Add field'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    expect(find.text('Add custom field'), findsOneWidget); // dialog title
    expect(findAppTextField('Field name *'), findsOneWidget);
    expect(find.text('Add'), findsOneWidget); // dialog primary action
    expect(t.takeException(), isNull);
  });

  for (final width in [320.0, 360.0]) {
    testWidgets(
      'Add editor keeps submit above the keyboard at ${width.toInt()}px',
      (t) async {
        _size(t, width, 640);
        addTearDown(t.view.resetViewInsets);
        await t.pumpWidget(_wrap(const []));
        await t.pump();
        await t.pump(const Duration(milliseconds: 300));

        await t.tap(find.text('Add field'));
        await t.pump(const Duration(milliseconds: 300));
        await t.tap(find.byType(EditableText).first);
        t.view.viewInsets = const FakeViewPadding(bottom: 260);
        t.binding.handleMetricsChanged();
        await t.pump();
        await t.pump(const Duration(milliseconds: 220));

        expect(
          t.getRect(find.text('Add')).bottom,
          lessThanOrEqualTo(640 - 260),
        );
        expect(t.takeException(), isNull);
      },
    );
  }
}
