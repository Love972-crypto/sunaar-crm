import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/widgets/app_search_field.dart';
import 'package:anvatrix_crm/widgets/attendance_ui.dart';
import 'package:anvatrix_crm/widgets/filter_toolbar.dart';

void _setViewport(WidgetTester tester, double width) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 720);
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

Widget _host({
  required Widget child,
  required ThemeMode themeMode,
  required bool clay,
}) {
  final body = clay ? HrmsClayScope(child: child) : child;
  return MaterialApp(
    theme: buildAppTheme(),
    darkTheme: buildDarkTheme(),
    themeMode: themeMode,
    home: Scaffold(
      body: Padding(padding: const EdgeInsets.all(16), child: body),
    ),
  );
}

Finder _surfaceFinder() => find.descendant(
  of: find.byType(AppSearchField),
  matching: find.byType(AnimatedContainer),
);

BoxDecoration _surfaceDecoration(WidgetTester tester) =>
    tester.widget<AnimatedContainer>(_surfaceFinder()).decoration!
        as BoxDecoration;

BorderSide _surfaceBorder(WidgetTester tester) =>
    (_surfaceDecoration(tester).border! as Border).top;

void _expectBorderlessEditable(WidgetTester tester) {
  final field = tester.widget<TextField>(
    find.descendant(
      of: find.byType(AppSearchField),
      matching: find.byType(TextField),
    ),
  );
  final decoration = field.decoration!;
  expect(decoration.filled, isFalse);
  expect(decoration.border, InputBorder.none);
  expect(decoration.enabledBorder, InputBorder.none);
  expect(decoration.focusedBorder, InputBorder.none);
  expect(decoration.disabledBorder, InputBorder.none);
  expect(decoration.errorBorder, InputBorder.none);
  expect(decoration.focusedErrorBorder, InputBorder.none);

  final perimeterOwners = tester
      .widgetList<AnimatedContainer>(_surfaceFinder())
      .where(
        (widget) =>
            widget.decoration is BoxDecoration &&
            (widget.decoration! as BoxDecoration).border != null,
      );
  expect(
    perimeterOwners,
    hasLength(1),
    reason: 'AppSearchField must paint exactly one visible perimeter.',
  );
}

void main() {
  for (final width in const [320.0, 360.0, 390.0]) {
    for (final themeMode in const [ThemeMode.light, ThemeMode.dark]) {
      for (final clay in const [false, true]) {
        testWidgets('single focus-aware perimeter at ${width.toInt()}px '
            '${themeMode.name} ${clay ? 'Clay' : 'standard'}', (tester) async {
          _setViewport(tester, width);
          final controller = TextEditingController();
          addTearDown(controller.dispose);
          await tester.pumpWidget(
            _host(
              themeMode: themeMode,
              clay: clay,
              child: AppSearchField(
                controller: controller,
                hintText: 'Search branches by name or city',
              ),
            ),
          );
          await tester.pump();

          expect(find.byType(AppSearchField), findsOneWidget);
          expect(_surfaceFinder(), findsOneWidget);
          _expectBorderlessEditable(tester);
          expect(
            tester.getSize(find.byType(AppSearchField)),
            Size(width - 32, 46),
          );

          final palette = themeMode == ThemeMode.dark
              ? AppPalette.dark
              : AppPalette.light;
          final clayTokens = themeMode == ThemeMode.dark
              ? HrmsClayTokens.dark
              : HrmsClayTokens.light;
          final restingBorder = _surfaceBorder(tester);
          expect(restingBorder.width, 1);
          expect(
            restingBorder.color,
            clay ? clayTokens.border : palette.border,
          );

          await tester.tap(find.byType(TextField));
          await tester.pump(AppDuration.fieldFocus);

          _expectBorderlessEditable(tester);
          final focusedBorder = _surfaceBorder(tester);
          expect(focusedBorder.width, 1.5);
          expect(
            focusedBorder.color,
            clay
                ? clayTokens.semanticInk(
                    AppColors.primary,
                    background: clayTokens.recessed,
                  )
                : AppColors.primary,
          );
          expect(tester.takeException(), isNull);
        });
      }
    }
  }

  testWidgets(
    'clear action updates controller and callback without a new box',
    (tester) async {
      _setViewport(tester, 360);
      final controller = TextEditingController(text: 'Pune');
      addTearDown(controller.dispose);
      final changes = <String>[];
      await tester.pumpWidget(
        _host(
          themeMode: ThemeMode.light,
          clay: true,
          child: AppSearchField(
            controller: controller,
            hintText: 'Search branches',
            onChanged: changes.add,
          ),
        ),
      );

      expect(find.byTooltip('Clear search'), findsOneWidget);
      await tester.tap(find.byTooltip('Clear search'));
      await tester.pump(AppDuration.fieldFocus);

      expect(controller.text, isEmpty);
      expect(changes, isNotEmpty);
      expect(changes.last, isEmpty);
      expect(find.byTooltip('Clear search'), findsNothing);
      _expectBorderlessEditable(tester);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'AttendanceSearchField preserves its API through AppSearchField',
    (tester) async {
      _setViewport(tester, 390);
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      const editableKey = ValueKey('attendance-search-editable');
      await tester.pumpWidget(
        _host(
          themeMode: ThemeMode.dark,
          clay: true,
          child: AttendanceSearchField(
            controller: controller,
            hintText: 'Search employees',
            valueKey: editableKey,
            height: 44,
          ),
        ),
      );

      expect(find.byType(AppSearchField), findsOneWidget);
      expect(find.byKey(editableKey), findsOneWidget);
      expect(tester.getSize(find.byType(AppSearchField)).height, 44);
      _expectBorderlessEditable(tester);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('FilterToolbar delegates its search box to AppSearchField', (
    tester,
  ) async {
    _setViewport(tester, 390);
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      _host(
        themeMode: ThemeMode.light,
        clay: true,
        child: FilterToolbar(
          searchController: controller,
          searchHint: 'Search records',
        ),
      ),
    );

    expect(find.byType(AppSearchField), findsOneWidget);
    expect(tester.getSize(find.byType(AppSearchField)).height, 44);
    _expectBorderlessEditable(tester);
    expect(tester.takeException(), isNull);
  });
}
