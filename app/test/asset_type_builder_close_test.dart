import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/asset_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/widgets/app_text_field.dart';
import 'package:anvatrix_crm/widgets/asset_type_builder.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _TypeBuilderLauncher extends StatefulWidget {
  const _TypeBuilderLauncher();

  @override
  State<_TypeBuilderLauncher> createState() => _TypeBuilderLauncherState();
}

class _TypeBuilderLauncherState extends State<_TypeBuilderLauncher> {
  int closedCount = 0;

  Future<void> _open() async {
    await showAssetTypeBuilder(context);
    if (mounted) setState(() => closedCount += 1);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ElevatedButton(
            key: const Key('open-type-builder'),
            onPressed: _open,
            child: const Text('Open type builder'),
          ),
          Text('Closed $closedCount', key: const Key('builder-close-count')),
        ],
      ),
    ),
  );
}

Widget _host({bool dark = false}) => Provider<AssetApi>(
  create: (_) => AssetApi(_DummyClient()),
  child: MaterialApp(
    theme: dark ? buildDarkTheme() : buildLightTheme(),
    home: const _TypeBuilderLauncher(),
  ),
);

void _setViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(390, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Finder _typeNameField() {
  final shell = find.byWidgetPredicate(
    (widget) => widget is AppTextField && widget.label == 'Type name *',
  );
  return find.descendant(of: shell, matching: find.byType(TextField));
}

Future<void> _openBuilder(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('open-type-builder')));
  await tester.pumpAndSettle();
  expect(find.text('Create asset type'), findsOneWidget);
  expect(_typeNameField(), findsOneWidget);
}

void main() {
  testWidgets('dirty type builder cancel keeps input and discard closes once', (
    tester,
  ) async {
    _setViewport(tester);
    await tester.pumpWidget(_host());
    await _openBuilder(tester);

    await tester.enterText(_typeNameField(), 'Laptop');
    await tester.pump();
    expect(find.byTooltip('Close'), findsOneWidget);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();

    expect(find.text('Discard unsaved draft changes?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(find.text('Create asset type'), findsOneWidget);
    expect(
      tester.widget<TextField>(_typeNameField()).controller?.text,
      'Laptop',
    );

    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Discard changes'));
    await tester.pumpAndSettle();

    expect(find.text('Discard unsaved draft changes?'), findsNothing);
    expect(find.text('Create asset type'), findsNothing);
    expect(find.text('Closed 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('dirty type builder system back discards without re-entry', (
    tester,
  ) async {
    _setViewport(tester);
    await tester.pumpWidget(_host());
    await _openBuilder(tester);

    await tester.enterText(_typeNameField(), 'Mobile');
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.text('Discard unsaved draft changes?'), findsOneWidget);
    await tester.tap(find.text('Discard changes'));
    await tester.pumpAndSettle();

    expect(find.text('Discard unsaved draft changes?'), findsNothing);
    expect(find.text('Create asset type'), findsNothing);
    expect(find.text('Closed 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('clean type builder closes without confirmation', (tester) async {
    _setViewport(tester);
    await tester.pumpWidget(_host());
    await _openBuilder(tester);

    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();

    expect(find.text('Discard unsaved draft changes?'), findsNothing);
    expect(find.text('Create asset type'), findsNothing);
    expect(find.text('Closed 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'discard prompt is overflow-safe at all required widths and themes',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      tester.view.devicePixelRatio = 1;

      for (final dark in [false, true]) {
        for (final width in [320.0, 360.0, 390.0, 768.0, 1024.0, 1440.0]) {
          tester.view.physicalSize = Size(
            width,
            width < 768 ? 900 : (width == 768 ? 1024 : 1000),
          );
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpAndSettle();
          await tester.pumpWidget(_host(dark: dark));
          await _openBuilder(tester);

          await tester.enterText(_typeNameField(), 'Responsive type');
          await tester.pump();
          await tester.tap(find.byTooltip('Close'));
          await tester.pumpAndSettle();

          expect(find.text('Discard unsaved draft changes?'), findsOneWidget);
          expect(tester.takeException(), isNull);
          await tester.tap(find.text('Discard changes'));
          await tester.pumpAndSettle();

          expect(find.text('Create asset type'), findsNothing);
          expect(find.text('Closed 1'), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
      }
    },
  );
}
