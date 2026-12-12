import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/widgets/app_side_sheet.dart';

class _ScopeProbe extends StatelessWidget {
  const _ScopeProbe();

  @override
  Widget build(BuildContext context) =>
      Text(context.isHrmsClay ? 'CLAY_SCOPE_ACTIVE' : 'CLAY_SCOPE_MISSING');
}

class _KeyboardFormDialog extends StatelessWidget {
  const _KeyboardFormDialog();

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      key: const ValueKey('keyboard-form-content'),
      height: 520,
      child: Material(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            children: [
              const TextField(
                key: ValueKey('keyboard-form-field'),
                decoration: InputDecoration(hintText: 'Type a note'),
              ),
              const SizedBox(height: 12),
              const Expanded(
                child: SingleChildScrollView(
                  child: SizedBox(
                    height: 360,
                    child: Align(
                      alignment: Alignment.topLeft,
                      child: Text('Scrollable form content'),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              FilledButton(
                key: const ValueKey('keyboard-form-action'),
                onPressed: () {},
                child: const Text('Save'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Launcher extends StatelessWidget {
  const _Launcher();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(
        children: [
          TextButton(
            onPressed: () => showAppSideSheet<void>(
              context,
              child: AppSideSheetScaffold(
                title: 'Clay side sheet',
                onClose: () => Navigator.of(context).maybePop(),
                body: const _ScopeProbe(),
              ),
            ),
            child: const Text('Open side sheet'),
          ),
          TextButton(
            onPressed: () => showAppFormDialog<void>(
              context,
              child: const Material(child: _ScopeProbe()),
            ),
            child: const Text('Open form dialog'),
          ),
          TextButton(
            onPressed: () => showAppFormDialog<void>(
              context,
              child: const _KeyboardFormDialog(),
            ),
            child: const Text('Open keyboard form'),
          ),
          HrmsClayScope.disabled(
            child: Builder(
              builder: (standardContext) => TextButton(
                onPressed: () => showAppSideSheet<void>(
                  standardContext,
                  child: AppSideSheetScaffold(
                    title: 'Standard chrome side sheet',
                    onClose: () => Navigator.of(standardContext).maybePop(),
                    body: const _ScopeProbe(),
                  ),
                ),
                child: const Text('Open standard side sheet'),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

Widget _host({ThemeMode themeMode = ThemeMode.light}) => MaterialApp(
  theme: buildAppTheme(),
  darkTheme: buildDarkTheme(),
  themeMode: themeMode,
  home: const HrmsClayScope(child: _Launcher()),
);

void _useViewport(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void main() {
  testWidgets('side-sheet route preserves HrmsClayScope', (tester) async {
    await tester.pumpWidget(_host());
    await tester.tap(find.text('Open side sheet'));
    await tester.pumpAndSettle();

    expect(find.text('CLAY_SCOPE_ACTIVE'), findsOneWidget);
    expect(find.text('CLAY_SCOPE_MISSING'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('form-dialog route preserves HrmsClayScope', (tester) async {
    await tester.pumpWidget(_host());
    await tester.tap(find.text('Open form dialog'));
    await tester.pumpAndSettle();

    expect(find.text('CLAY_SCOPE_ACTIVE'), findsOneWidget);
    expect(find.text('CLAY_SCOPE_MISSING'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('form dialog stays above the keyboard with its action visible', (
    tester,
  ) async {
    _useViewport(tester, const Size(390, 720));
    addTearDown(() => tester.view.resetViewInsets());
    await tester.pumpWidget(_host());
    await tester.tap(find.text('Open keyboard form'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('keyboard-form-field')));
    await tester.pump();

    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    tester.binding.handleMetricsChanged();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));

    const visibleBottom = 720.0 - 280.0;
    expect(
      tester
          .getBottomRight(find.byKey(const ValueKey('keyboard-form-field')))
          .dy,
      lessThanOrEqualTo(visibleBottom),
    );
    expect(
      tester
          .getBottomRight(find.byKey(const ValueKey('keyboard-form-action')))
          .dy,
      lessThanOrEqualTo(visibleBottom),
    );
    expect(
      tester
          .getBottomRight(find.byKey(const ValueKey('keyboard-form-content')))
          .dy,
      lessThanOrEqualTo(visibleBottom),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('disabled chrome scope does not leak Clay into side sheet', (
    tester,
  ) async {
    await tester.pumpWidget(_host());
    await tester.tap(find.text('Open standard side sheet'));
    await tester.pumpAndSettle();

    expect(find.text('CLAY_SCOPE_MISSING'), findsOneWidget);
    expect(find.text('CLAY_SCOPE_ACTIVE'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('900px compact side sheet remains full width', (tester) async {
    _useViewport(tester, const Size(900, 800));
    await tester.pumpWidget(_host());
    await tester.tap(find.text('Open side sheet'));
    await tester.pumpAndSettle();

    expect(
      tester.getSize(find.byKey(const ValueKey('app-side-sheet-host'))).width,
      900,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('901px dark side sheet uses the clamped desktop width', (
    tester,
  ) async {
    _useViewport(tester, const Size(901, 800));
    await tester.pumpWidget(_host(themeMode: ThemeMode.dark));
    await tester.tap(find.text('Open side sheet'));
    await tester.pumpAndSettle();

    expect(
      tester.getSize(find.byKey(const ValueKey('app-side-sheet-host'))).width,
      480,
    );
    expect(tester.takeException(), isNull);
  });
}
