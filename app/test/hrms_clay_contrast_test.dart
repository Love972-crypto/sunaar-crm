import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/widgets/app_button.dart';
import 'package:anvatrix_crm/widgets/app_text_field.dart';
import 'package:anvatrix_crm/widgets/employee_label.dart';
import 'package:anvatrix_crm/widgets/form_section.dart';
import 'package:anvatrix_crm/widgets/stat_grid.dart';

double _contrast(Color foreground, Color background) {
  final foregroundLuminance = foreground.computeLuminance();
  final backgroundLuminance = background.computeLuminance();
  final lighter = foregroundLuminance > backgroundLuminance
      ? foregroundLuminance
      : backgroundLuminance;
  final darker = foregroundLuminance > backgroundLuminance
      ? backgroundLuminance
      : foregroundLuminance;
  return (lighter + 0.05) / (darker + 0.05);
}

void _useViewport(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

Widget _darkHost(Widget child, {bool clay = true}) => MaterialApp(
  theme: buildAppTheme(),
  darkTheme: buildDarkTheme(),
  themeMode: ThemeMode.dark,
  home: clay
      ? HrmsClayScope(child: Scaffold(body: child))
      : Scaffold(body: child),
);

void main() {
  group('HrmsClayTokens.semanticInk', () {
    const accents = <Color>[
      AppColors.primary,
      AppColors.secondary,
      AppColors.tertiary,
      AppColors.success,
      AppColors.warning,
      AppColors.error,
      AppColors.accentViolet,
    ];

    test('clears AA on every dark Clay surface and semantic wash', () {
      const clay = HrmsClayTokens.dark;
      for (final accent in accents) {
        final backgrounds = <Color>[
          clay.porcelain,
          clay.lilac,
          clay.recessed,
          clay.semanticSurface(accent),
          clay.semanticSurface(accent, strong: true),
        ];
        for (final background in backgrounds) {
          final ink = clay.semanticInk(accent, background: background);
          expect(
            _contrast(ink, background),
            greaterThanOrEqualTo(4.5),
            reason:
                'Accent ${accent.toARGB32().toRadixString(16)} on '
                '${background.toARGB32().toRadixString(16)}',
          );
        }
      }
    });
  });

  testWidgets('dark Clay shared components consume contrast-safe ink', (
    tester,
  ) async {
    _useViewport(tester, const Size(1024, 900));
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      _darkHost(
        SingleChildScrollView(
          child: Column(
            children: [
              const AppButton(
                key: ValueKey('secondary-button'),
                label: 'Refresh',
                icon: Icons.refresh_rounded,
                variant: AppButtonVariant.secondary,
                onPressed: _noop,
              ),
              const StatTile(
                label: 'Employees',
                value: '128',
                color: AppColors.primary,
                icon: Icons.groups_outlined,
              ),
              const FormSection(
                title: 'Employee details',
                icon: Icons.badge_outlined,
                children: [Text('Form content')],
              ),
              const EmployeeCodeChip('EMP-001'),
              AppTextField(
                controller: controller,
                label: 'Search',
                icon: Icons.search_rounded,
              ),
            ],
          ),
        ),
      ),
    );

    const clay = HrmsClayTokens.dark;
    final button = tester.widget<FilledButton>(
      find.descendant(
        of: find.byKey(const ValueKey('secondary-button')),
        matching: find.byType(FilledButton),
      ),
    );
    final buttonInk = button.style?.foregroundColor?.resolve({});
    expect(buttonInk, isNotNull);
    expect(_contrast(buttonInk!, clay.lilac), greaterThanOrEqualTo(4.5));

    final statValue = tester.widget<Text>(find.text('128'));
    expect(
      _contrast(
        statValue.style!.color!,
        clay.semanticSurface(AppColors.primary),
      ),
      greaterThanOrEqualTo(4.5),
    );

    final sectionIcon = tester.widget<Icon>(find.byIcon(Icons.badge_outlined));
    expect(
      _contrast(
        sectionIcon.color!,
        clay.semanticSurface(AppColors.primary, strong: true),
      ),
      greaterThanOrEqualTo(4.5),
    );

    final employeeCode = tester.widget<Text>(find.text('EMP-001'));
    expect(
      _contrast(
        employeeCode.style!.color!,
        clay.semanticSurface(AppColors.primary, strong: true),
      ),
      greaterThanOrEqualTo(4.5),
    );

    await tester.tap(find.byType(TextFormField));
    await tester.pump();
    final fieldIcon = tester.widget<Icon>(find.byIcon(Icons.search_rounded));
    expect(
      _contrast(fieldIcon.color!, clay.recessed),
      greaterThanOrEqualTo(4.5),
    );
  });

  testWidgets('non-Clay secondary button foreground is unchanged', (
    tester,
  ) async {
    await tester.pumpWidget(
      _darkHost(
        const AppButton(
          key: ValueKey('standard-secondary-button'),
          label: 'Refresh',
          variant: AppButtonVariant.secondary,
          onPressed: _noop,
        ),
        clay: false,
      ),
    );
    final button = tester.widget<FilledButton>(
      find.descendant(
        of: find.byKey(const ValueKey('standard-secondary-button')),
        matching: find.byType(FilledButton),
      ),
    );
    expect(button.style?.foregroundColor?.resolve({}), AppColors.primary);
  });

  for (final width in const [900.0, 901.0]) {
    testWidgets('HrmsClaySurface depth follows compact boundary at $width', (
      tester,
    ) async {
      _useViewport(tester, Size(width, 700));
      await tester.pumpWidget(
        _darkHost(
          const HrmsClaySurface(
            key: ValueKey('surface'),
            child: SizedBox(width: 120, height: 80),
          ),
        ),
      );
      final container = tester.widget<Container>(
        find.descendant(
          of: find.byKey(const ValueKey('surface')),
          matching: find.byType(Container),
        ),
      );
      final decoration = container.decoration! as BoxDecoration;
      expect(
        decoration.boxShadow!.first.blurRadius,
        width == 900 ? AppSpacing.sm : AppSpacing.lg,
      );
    });

    testWidgets('FormSection padding follows compact boundary at $width', (
      tester,
    ) async {
      _useViewport(tester, Size(width, 700));
      await tester.pumpWidget(
        _darkHost(
          const FormSection(
            key: ValueKey('form-section'),
            title: 'Employee details',
            icon: Icons.badge_outlined,
            children: [Text('Form content')],
          ),
        ),
      );
      final expected = width == 900 ? AppSpacing.lg : AppSpacing.xl;
      final matchingPadding = tester
          .widgetList<Padding>(
            find.descendant(
              of: find.byKey(const ValueKey('form-section')),
              matching: find.byType(Padding),
            ),
          )
          .where((padding) {
            final value = padding.padding;
            return value is EdgeInsets &&
                value.left == expected &&
                value.top == expected &&
                value.right == expected &&
                value.bottom == expected;
          });
      expect(matchingPadding, hasLength(1));
    });
  }

  testWidgets('StatGrid stretches mixed-caption KPI cards to equal height', (
    tester,
  ) async {
    _useViewport(tester, const Size(1024, 700));
    await tester.pumpWidget(
      _darkHost(
        const StatGrid(
          children: [
            StatTile(
              key: ValueKey('stat-short'),
              label: 'Active',
              value: '12',
              color: AppColors.success,
              icon: Icons.check_circle_outline,
            ),
            StatTile(
              key: ValueKey('stat-caption'),
              label: 'Employees',
              value: '128',
              color: AppColors.primary,
              icon: Icons.groups_outlined,
              caption: 'Direct and branch assignments',
            ),
            StatTile(
              key: ValueKey('stat-third'),
              label: 'Pending',
              value: '4',
              color: AppColors.warning,
              icon: Icons.schedule_outlined,
            ),
            StatTile(
              key: ValueKey('stat-fourth'),
              label: 'Closed',
              value: '9',
              color: AppColors.tertiary,
              icon: Icons.lock_outline,
              caption: 'Finalized records',
            ),
          ],
        ),
      ),
    );

    final heights = [
      'stat-short',
      'stat-caption',
      'stat-third',
      'stat-fourth',
    ].map((key) => tester.getSize(find.byKey(ValueKey(key))).height).toSet();
    expect(heights, hasLength(1));
    expect(tester.takeException(), isNull);
  });
}

void _noop() {}
