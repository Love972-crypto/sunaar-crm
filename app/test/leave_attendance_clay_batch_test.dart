import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/widgets/app_table_styles.dart';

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

String _source(String name) => File('lib/pages/app/$name').readAsStringSync();

void main() {
  test('Leave and Attendance Clay ink clears AA on every batch surface', () {
    const clay = HrmsClayTokens.dark;
    final cases = <({Color accent, Color background, String label})>[
      (
        accent: AppColors.primary,
        background: clay.porcelain,
        label: 'primary on porcelain',
      ),
      (
        accent: AppColors.primary,
        background: clay.recessed,
        label: 'primary on recessed',
      ),
      for (final alpha in [0.10, 0.12, 0.14, 0.18])
        (
          accent: AppColors.primary,
          background: Color.alphaBlend(
            AppColors.primary.withValues(alpha: alpha),
            clay.porcelain,
          ),
          label: 'primary icon well $alpha',
        ),
      (
        accent: AppColors.primary,
        background: Color.alphaBlend(
          AppColors.primary.withValues(alpha: 0.18),
          clay.recessed,
        ),
        label: 'primary recessed icon well',
      ),
      for (final accent in [
        AppColors.error,
        AppColors.warning,
        AppColors.success,
      ])
        (
          accent: accent,
          background: clay.porcelain,
          label: 'status accent on porcelain',
        ),
      for (final background in [
        AppTableColors.row(AppPalette.dark, 0),
        AppTableColors.row(AppPalette.dark, 1),
        AppTableColors.hover(AppPalette.dark),
        AppTableColors.errorRow(AppPalette.dark),
        AppTableColors.warningRow(AppPalette.dark),
      ])
        (
          accent: AppColors.primary,
          background: background,
          label: 'attendance table action row',
        ),
    ];

    for (final item in cases) {
      final ink = clay.semanticInk(item.accent, background: item.background);
      expect(
        _contrast(ink, item.background),
        greaterThanOrEqualTo(4.5),
        reason: item.label,
      );
    }

    for (final theme in [
      (clay: HrmsClayTokens.dark, palette: AppPalette.dark),
      (clay: HrmsClayTokens.light, palette: AppPalette.light),
    ]) {
      final hover = AppTableColors.hover(theme.palette);
      for (final base in [
        AppTableColors.row(theme.palette, 0),
        AppTableColors.row(theme.palette, 1),
        AppTableColors.errorRow(theme.palette),
        AppTableColors.warningRow(theme.palette),
      ]) {
        final contrastBackground = theme.clay.isDark
            ? (base.computeLuminance() >= hover.computeLuminance()
                  ? base
                  : hover)
            : (base.computeLuminance() <= hover.computeLuminance()
                  ? base
                  : hover);
        final rowInk = theme.clay.semanticInk(
          AppColors.primary,
          background: contrastBackground,
        );
        expect(
          _contrast(rowInk, base),
          greaterThanOrEqualTo(4.5),
          reason: 'attendance action ink must clear its base row',
        );
        expect(
          _contrast(rowInk, hover),
          greaterThanOrEqualTo(4.5),
          reason: 'attendance action ink must clear the hover row',
        );
      }
    }
  });

  test('batch pages wire semantic ink and responsive compact gutters', () {
    final attendance = _source('attendance_register_page.dart');
    expect(attendance, contains('final actionInk = context.isHrmsClay'));
    expect(attendance, contains('final contrastBackground = clay.isDark'));
    expect(attendance, contains('background: contrastBackground'));
    expect(attendance, contains('color: actionInk'));

    final balance = _source('leave_balance_page.dart');
    expect(balance, contains('color: accentInk'));
    expect(balance, contains('color: emphasise ? primaryInk'));

    final summary = _source('leave_balance_summary_page.dart');
    for (final wiring in [
      'color: employeeIconInk',
      'color: metricInk',
      'color: iconInk',
      'color: accentInk',
    ]) {
      expect(summary, contains(wiring));
    }

    final history = _source('leave_history_page.dart');
    expect(RegExp('color: primaryInk').allMatches(history), hasLength(2));

    final corrections = _source('my_corrections_history_page.dart');
    expect(corrections, contains('color: iconInk'));
    expect(corrections, contains('color: headlineInk'));

    final queue = _source('pending_corrections_queue_page.dart');
    expect(queue, contains('child: Icon(icon, size: 20, color: iconInk)'));
    expect(RegExp(r'active \? activeInk').allMatches(queue), hasLength(2));

    final punch = _source('punch_in_out_page.dart');
    expect(
      punch,
      contains('Widget _shortcutIcon(BuildContext context, IconData icon)'),
    );
    // `D-401` — the punch body no longer rides the app-wide compact gutter
    // (`context.isCompact ? AppSpacing.lg : AppSpacing.xl`, whose edge is 900).
    // It carries the W4 workforce body contract, banded at 600/1024, and
    // `test/punch_render_test.dart` measures the inset at ten widths.
    expect(punch, contains('padding: context.workforceHeaderPadding'));
    expect(punch, contains('padding: context.workforceBodyPadding'));

    final payslips = _source('my_payslips_page.dart');
    expect(payslips, contains('color: iconInk'));
    // `D-401` — the PAGE gutter moved onto the W4 workforce body contract, so
    // one of the two old compact-gutter sites is gone. The survivor is
    // `_PayslipTile`'s row inset INSIDE the clay surface, which is component
    // geometry and still bands on 900; `test/my_payslips_render_test.dart`
    // measures the page inset at ten widths.
    expect(payslips, contains('padding: context.workforceHeaderPadding'));
    expect(payslips, contains('padding: context.workforceBodyPadding'));
    expect(
      RegExp(
        r'context\.isCompact \? AppSpacing\.lg : AppSpacing\.xl',
      ).allMatches(payslips),
      hasLength(1),
    );
  });
}
