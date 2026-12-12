import 'package:flutter/material.dart';

import '../core/hrms_clay.dart';
import '../core/responsive.dart';
import '../core/theme.dart';
import '../pages/landing/landing_style.dart';

/// Shared titled section used by resource forms.
///
/// [dark] swaps the white card for the dark "premium glow" glass panel used by
/// the signup wizard; default `false` keeps the light app look everywhere else.
class FormSection extends StatelessWidget {
  const FormSection({
    super.key,
    required this.title,
    required this.icon,
    required this.children,
    this.subtitle,
    this.trailing,
    this.dark = false,
    this.embedded = false,
  });

  final String title;
  final String? subtitle;
  final IconData icon;
  final List<Widget> children;
  final bool dark;

  /// Optional header-status widget (almost always a shared [AppChip]) shown at
  /// the right of the title row. On narrow section widths (< 420px inner) it
  /// stacks below the title block — same idiom as `AttendancePageHeader`'s
  /// trailing — so the title never ellipsizes against a wide chip.
  final Widget? trailing;

  /// Flat/recessed composition for a section already hosted by one raised
  /// dialog surface. This preserves grouping without stacking a second shadow.
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final accent = dark ? LandingStyle.glowPurple : AppColors.primary;
    final clayEnabled = !dark && context.isHrmsClay;
    final clay = context.hrmsClay;
    final clayIconSurface = clay.semanticSurface(accent, strong: true);
    final clayIconInk = clay.semanticInk(accent, background: clayIconSurface);
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: embedded && !dark
          ? BoxDecoration(
              color: clayEnabled ? clay.recessed : colors.surfaceMuted,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(
                color: clayEnabled ? clay.border : colors.softBorder,
              ),
            )
          : clayEnabled
          ? clay.raisedDecoration(
              tone: HrmsClayTone.lilac,
              compact: context.isCompact,
            )
          : BoxDecoration(
              color: dark
                  ? LandingStyle.surface.withValues(alpha: 0.55)
                  : colors.surface,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(
                color: dark ? LandingStyle.glassBorder : colors.softBorder,
              ),
              boxShadow: dark
                  ? [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.30),
                        blurRadius: 30,
                        offset: const Offset(0, 14),
                      ),
                    ]
                  : (colors.isDark ? null : AppShadow.sm),
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: EdgeInsets.all(
              context.isCompact ? AppSpacing.lg : AppSpacing.xl,
            ),
            child: LayoutBuilder(
              builder: (context, constraints) {
                // Wide chips must never squeeze/ellipsize the title — below a
                // narrow inner width the trailing stacks under the title block,
                // left-aligned with the title text column.
                final stackTrailing =
                    trailing != null && constraints.maxWidth < 420;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 38,
                          height: 38,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: clayEnabled
                                ? clayIconSurface
                                : accent.withValues(alpha: dark ? 0.16 : 0.10),
                            borderRadius: BorderRadius.circular(AppRadius.md),
                          ),
                          child: Icon(
                            icon,
                            size: 20,
                            color: clayEnabled ? clayIconInk : accent,
                          ),
                        ),
                        const SizedBox(width: AppSpacing.md),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: dark
                                      ? LandingStyle.textPrimary
                                      : colors.textPrimary,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0,
                                ),
                              ),
                              if (subtitle != null)
                                Padding(
                                  padding: const EdgeInsets.only(top: 2),
                                  child: Text(
                                    subtitle!,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: dark
                                          ? LandingStyle.textSecondary
                                          : colors.textSecondary,
                                      fontSize: 12.5,
                                      height: 1.25,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        if (trailing != null && !stackTrailing) ...[
                          const SizedBox(width: AppSpacing.md),
                          trailing!,
                        ],
                      ],
                    ),
                    if (stackTrailing)
                      Padding(
                        // 38px badge + 12px gap — the chip lines up with the
                        // title text column, not the card edge.
                        padding: const EdgeInsets.only(
                          left: 38 + AppSpacing.md,
                          top: AppSpacing.sm,
                        ),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: trailing!,
                        ),
                      ),
                    if (children.isNotEmpty) ...[
                      const SizedBox(height: AppSpacing.lg),
                      ...children,
                    ],
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
