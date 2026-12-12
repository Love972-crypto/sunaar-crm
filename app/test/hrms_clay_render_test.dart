import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/widgets/app_chip.dart';
import 'package:anvatrix_crm/widgets/app_text_field.dart';
import 'package:anvatrix_crm/widgets/attendance_ui.dart';
import 'package:anvatrix_crm/widgets/form_section.dart';
import 'package:anvatrix_crm/widgets/page_backdrop.dart';
import 'package:anvatrix_crm/widgets/stat_grid.dart';

const _viewports = <Size>[
  Size(320, 720),
  Size(360, 800),
  Size(390, 844),
  Size(768, 1024),
  Size(900, 900),
  Size(901, 900),
  Size(1024, 768),
  Size(1440, 900),
];

void _useViewport(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

class _ClayShowcase extends StatefulWidget {
  const _ClayShowcase();

  @override
  State<_ClayShowcase> createState() => _ClayShowcaseState();
}

class _ClayShowcaseState extends State<_ClayShowcase> {
  final _search = TextEditingController(text: 'Employee code E001');

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final clay = context.hrmsClay;
    return Scaffold(
      body: PageBackdrop(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
          child: AttendanceContent(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  context.isHrmsClay
                      ? 'HRMS_CLAY_ACTIVE'
                      : 'HRMS_CLAY_INACTIVE',
                ),
                const SizedBox(height: AppSpacing.md),
                const AttendancePageHeader(
                  icon: Icons.people_alt_outlined,
                  title: 'HRMS clay verification',
                ),
                const SizedBox(height: AppSpacing.md),
                Container(
                  key: const ValueKey('clay-token-probe'),
                  padding: const EdgeInsets.all(AppSpacing.md),
                  decoration: clay.raisedDecoration(),
                  child: const Text('Raised token probe'),
                ),
                const SizedBox(height: AppSpacing.md),
                const StatGrid(
                  children: [
                    StatTile(
                      label: 'Employees',
                      value: '128',
                      color: AppColors.primary,
                      icon: Icons.groups_outlined,
                    ),
                    StatTile(
                      label: 'Present',
                      value: '119',
                      color: AppColors.success,
                      icon: Icons.check_circle_outline,
                    ),
                    StatTile(
                      label: 'Needs review',
                      value: '9',
                      color: AppColors.warning,
                      icon: Icons.warning_amber_rounded,
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),
                AttendanceCard(
                  title: 'Employee summary',
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  child: const Wrap(
                    spacing: AppSpacing.sm,
                    runSpacing: AppSpacing.sm,
                    children: [
                      AppChip(
                        label: 'Active',
                        variant: AppChipVariant.success,
                        icon: Icons.check_circle_outline,
                      ),
                      AppChip(
                        label: 'Payroll ready',
                        variant: AppChipVariant.info,
                        icon: Icons.payments_outlined,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                FormSection(
                  title: 'Search and filters',
                  icon: Icons.manage_search_outlined,
                  children: [
                    AppTextField(
                      controller: _search,
                      label: 'Search employees',
                      icon: Icons.search_rounded,
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),
                const HrmsClayControlBar(
                  padding: EdgeInsets.all(AppSpacing.md),
                  child: Text('Attached action band'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Widget _host(ThemeMode mode) => MaterialApp(
  theme: buildAppTheme(),
  darkTheme: buildDarkTheme(),
  themeMode: mode,
  home: const HrmsClayScope(child: _ClayShowcase()),
);

void main() {
  for (final mode in const [ThemeMode.light, ThemeMode.dark]) {
    for (final viewport in _viewports) {
      testWidgets(
        'HRMS clay ${mode.name} ${viewport.width.toInt()}px is active and overflow-free',
        (tester) async {
          _useViewport(tester, viewport);
          await tester.pumpWidget(_host(mode));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));

          expect(find.text('HRMS_CLAY_ACTIVE'), findsOneWidget);
          expect(find.byType(AttendancePageHeader), findsOneWidget);
          expect(find.byType(StatGrid), findsOneWidget);
          expect(find.byType(StatTile), findsNWidgets(3));
          expect(find.byType(AttendanceCard), findsOneWidget);
          expect(find.byType(FormSection), findsOneWidget);
          expect(find.byType(HrmsClayControlBar), findsOneWidget);
          expect(find.byType(AppTextField), findsOneWidget);
          expect(find.byType(AppChip), findsNWidgets(2));
          expect(
            find.byWidgetPredicate(
              (widget) =>
                  widget is CustomPaint &&
                  widget.painter is HrmsClayBackdropPainter,
            ),
            findsOneWidget,
          );

          final probe = tester.widget<Container>(
            find.byKey(const ValueKey('clay-token-probe')),
          );
          final decoration = probe.decoration! as BoxDecoration;
          final expectedTokens = mode == ThemeMode.dark
              ? HrmsClayTokens.dark
              : HrmsClayTokens.light;
          expect(decoration.color, expectedTokens.porcelain);
          expect(decoration.boxShadow, hasLength(2));
          expect(
            tester.takeException(),
            isNull,
            reason:
                'HRMS clay overflow/paint error at '
                '${viewport.width.toInt()}x${viewport.height.toInt()} '
                '(${mode.name})',
          );
        },
      );
    }
  }
}
