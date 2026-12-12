import 'package:flutter/material.dart';

import '../core/hrms_clay.dart';
import '../core/responsive.dart';
import '../core/theme.dart';
import 'app_navigation_visual.dart';
import 'app_search_field.dart';
import 'brand_date_range_picker.dart';

/// Shared, design-system-locked building blocks for the Attendance / Leave module
/// (design tokens + responsive rules). Centralising these keeps every
/// attendance surface — the punch hero, reports, corrections, leave —
/// visually uniform (same cards, paddings, radii, stat strip, action tiles) and
/// kills the per-page copy-paste that drifted out of alignment.

/// Operational page frame width.
///
/// Tables, maps, KPI workspaces and reports use the full AppShell body width;
/// the shared 16/24px gutters are the only desktop side inset. Forms and read
/// panels opt into an explicit 560/720/760px max width at their call site.
const double kAttendanceMaxWidth = double.infinity;

/// A top-aligned, horizontally-centred, max-width column with consistent page
/// gutters — the responsive frame every attendance page body sits in.
class AttendanceContent extends StatelessWidget {
  const AttendanceContent({
    super.key,
    required this.child,
    this.maxWidth = kAttendanceMaxWidth,
    // The default follows the locked responsive gutter: 16px through the
    // compact range and 24px once the desktop shell is active. Callers that
    // already own their inset (for example, a side-sheet body) may override it.
    this.horizontalPadding,
  });

  final Widget child;
  final double maxWidth;
  final double? horizontalPadding;

  @override
  Widget build(BuildContext context) {
    final resolvedHorizontalPadding =
        horizontalPadding ??
        (context.isCompact ? AppSpacing.lg : AppSpacing.xl);
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Padding(
          padding: EdgeInsets.only(
            left: resolvedHorizontalPadding + 8,
            right: resolvedHorizontalPadding,
          ),
          child: child,
        ),
      ),
    );
  }
}

/// Section eyebrow above a block of content (e.g. "Today", "Employees", "This month").
/// Small, tracked, uppercase — gives scannable structure without heavy headings.
class AttendanceSectionLabel extends StatelessWidget {
  const AttendanceSectionLabel(this.label, {super.key, this.trailing});

  final String label;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Row(
      children: [
        Expanded(
          child: Text(
            label.toUpperCase(),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.textTertiary,
              fontSize: 11.5,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.8,
            ),
          ),
        ),
        ?trailing,
      ],
    );
  }
}

/// A compact page-level header for Attendance-linked operational screens.
/// Keeps queues, reports and history pages aligned without changing their logic.
class AttendancePageHeader extends StatelessWidget {
  const AttendancePageHeader({
    super.key,
    required this.icon,
    required this.title,
    this.trailing,
    this.trailingWidth,
    this.trailingStackBreakpoint = 520,
    this.accent = AppColors.primary,
  });

  final IconData icon;
  final String title;
  final Widget? trailing;
  final double? trailingWidth;
  final double trailingStackBreakpoint;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    // No card: the page header sits on the plain page background (like Call report
    // / Users), so its left/right edge lines up with the body — not boxed-in.
    return LayoutBuilder(
      builder: (context, constraints) {
        final narrow = constraints.maxWidth < trailingStackBreakpoint;
        final titleBlock = Row(
          children: [
            AppNavIconBadge(fallbackIcon: icon, fallbackHue: accent),
            const SizedBox(width: AppSpacing.sm),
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
                      color: colors.textPrimary,
                      fontSize: context.pageTitleSize,
                      height: 1.05,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0,
                    ),
                  ),
                  // Descriptive subtitle removed app-wide (product direction):
                  // the tagline line is gone on every device and page. The dead
                  // `subtitle` parameter was removed in D-325 — 17 call sites
                  // were still building strings (some interpolating live values)
                  // that this widget never read.
                ],
              ),
            ),
          ],
        );

        if (trailing == null) return titleBlock;
        if (narrow) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              titleBlock,
              const SizedBox(height: AppSpacing.md),
              trailing!,
            ],
          );
        }
        final trailingChild = trailingWidth == null
            ? trailing!
            : SizedBox(width: trailingWidth, child: trailing!);
        return Row(
          children: [
            Expanded(child: titleBlock),
            const SizedBox(width: AppSpacing.md),
            trailingChild,
          ],
        );
      },
    );
  }
}

class AttendanceSearchField extends StatelessWidget {
  const AttendanceSearchField({
    super.key,
    required this.controller,
    required this.hintText,
    this.valueKey,
    this.onChanged,
    this.height = 46,
  });

  final TextEditingController controller;
  final String hintText;
  final Key? valueKey;
  final ValueChanged<String>? onChanged;
  final double height;

  @override
  Widget build(BuildContext context) => AppSearchField(
    controller: controller,
    hintText: hintText,
    textFieldKey: valueKey,
    onChanged: onChanged,
    height: height,
  );
}

/// A dashboard-style KPI stat card: icon, number, label.
/// Sized by its parent so it can sit in an equal-width grid.
class AttendanceStatCard extends StatefulWidget {
  const AttendanceStatCard({
    super.key,
    required this.label,
    required this.value,
    required this.color,
    required this.icon,
    this.compact = false,
  });

  final String label;
  final String value;
  final Color color;
  final IconData icon;
  final bool compact;

  @override
  State<AttendanceStatCard> createState() => _AttendanceStatCardState();
}

class _AttendanceStatCardState extends State<AttendanceStatCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final compact = widget.compact;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: AppDuration.hover,
        curve: AppCurve.standard,
        constraints: BoxConstraints(minHeight: compact ? 58 : 104),
        padding: compact
            ? const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: AppSpacing.sm,
              )
            : const EdgeInsets.all(AppSpacing.md),
        decoration: clayEnabled
            ? clay.raisedDecoration(
                accent: widget.color,
                hovered: _hover,
                compact: compact,
                radius: compact ? AppRadius.md : AppRadius.lg,
              )
            : BoxDecoration(
                color: colors.surface,
                borderRadius: BorderRadius.circular(
                  compact ? AppRadius.md : AppRadius.lg,
                ),
                border: Border.all(
                  color: _hover
                      ? widget.color.withValues(alpha: 0.30)
                      : colors.border,
                ),
                boxShadow: colors.isDark
                    ? [
                        BoxShadow(
                          color: Colors.black.withValues(
                            alpha: _hover ? 0.45 : 0.30,
                          ),
                          blurRadius: _hover ? 26 : 16,
                          offset: Offset(0, _hover ? 12 : 7),
                          spreadRadius: -12,
                        ),
                      ]
                    : (_hover ? AppShadow.lg : AppShadow.sm),
              ),
        child: compact
            ? Row(
                children: [
                  _iconTile(colors, compact: true),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(child: _valueBlock(colors, compact: true)),
                ],
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _iconTile(colors, compact: false),
                  const SizedBox(height: AppSpacing.md),
                  _valueBlock(colors, compact: false),
                ],
              ),
      ),
    );
  }

  Widget _iconTile(AppPalette colors, {required bool compact}) {
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final iconSurface = clayEnabled
        ? clay.semanticSurface(widget.color, strong: true)
        : widget.color;
    return Container(
      width: compact ? 30 : 32,
      height: compact ? 30 : 32,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: iconSurface,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        border: clayEnabled
            ? Border.all(color: clay.semanticBorder(widget.color))
            : null,
        // The KPI card is the one raised surface. Its nested semantic icon
        // well stays flat so Clay depth does not become card-inside-card noise.
        boxShadow: clayEnabled
            ? null
            : (colors.isDark
                  ? null
                  : [
                      BoxShadow(
                        color: widget.color.withValues(
                          alpha: _hover ? 0.40 : 0.26,
                        ),
                        blurRadius: 14,
                        offset: const Offset(0, 5),
                        spreadRadius: -4,
                      ),
                    ]),
      ),
      child: Icon(
        widget.icon,
        size: compact ? 15 : 17,
        color: clayEnabled
            ? clay.semanticInk(widget.color, background: iconSurface)
            : Colors.white,
      ),
    );
  }

  Widget _valueBlock(AppPalette colors, {required bool compact}) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          widget.value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: colors.textPrimary,
            fontSize: context.prominentValueSize,
            height: 1.0,
            fontWeight: FontWeight.w800,
            letterSpacing: 0,
          ),
        ),
        SizedBox(height: compact ? 3 : 6),
        Text(
          widget.label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: colors.textSecondary,
            fontSize: compact ? 11 : 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

/// Shared labelled switch row for dense HR/attendance cards.
class AttendanceSwitchRow extends StatelessWidget {
  const AttendanceSwitchRow({
    super.key,
    required this.value,
    required this.title,
    required this.subtitle,
    required this.onChanged,
  });

  final bool value;
  final String title;
  final String subtitle;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final clayEnabled = context.isHrmsClay;
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.sm),
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.md,
        ),
        decoration: clayEnabled
            ? context.hrmsClay.recessedDecoration(
                focused: value,
                focusColor: AppColors.primary,
              )
            : BoxDecoration(
                color: value
                    ? AppColors.primary.withValues(alpha: 0.045)
                    : colors.surfaceMuted,
                borderRadius: BorderRadius.circular(AppRadius.md),
                border: Border.all(
                  color: value
                      ? AppColors.primary.withValues(alpha: 0.20)
                      : colors.softBorder,
                ),
              ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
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
                      color: colors.textPrimary,
                      fontWeight: FontWeight.w700,
                      fontSize: 14,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontSize: 12.5,
                      height: 1.3,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            Switch(
              value: value,
              activeThumbColor: AppColors.primary,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              onChanged: onChanged,
            ),
          ],
        ),
      ),
    );
  }
}

/// A tappable navigation action card: an accent icon tile + title + subtitle +
/// chevron. Keeps attendance, reports, and CRM hub entry cards byte-identical.
class AttendanceActionCard extends StatefulWidget {
  const AttendanceActionCard({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.accent = AppColors.primary,
    this.visualId,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final Color accent;
  final String? visualId;

  @override
  State<AttendanceActionCard> createState() => _AttendanceActionCardState();
}

class _AttendanceActionCardState extends State<AttendanceActionCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final visual = AppNavVisuals.maybeOf(widget.visualId);
    final visualColor = visual == null
        ? widget.accent
        : appNavVisualColor(context, visual);
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: widget.onTap,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            constraints: const BoxConstraints(minHeight: 72),
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.sm,
            ),
            decoration: clayEnabled
                ? clay.raisedDecoration(accent: widget.accent, hovered: _hover)
                : BoxDecoration(
                    color: colors.surface,
                    borderRadius: BorderRadius.circular(AppRadius.lg),
                    border: Border.all(
                      color: _hover
                          ? widget.accent.withValues(alpha: 0.36)
                          : colors.border,
                    ),
                    boxShadow: colors.isDark
                        ? null
                        : [
                            BoxShadow(
                              color: widget.accent.withValues(
                                alpha: _hover ? 0.16 : 0.08,
                              ),
                              blurRadius: _hover ? 22 : 16,
                              offset: Offset(0, _hover ? 10 : 7),
                              spreadRadius: -8,
                            ),
                          ],
                  ),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: clayEnabled
                        ? clay.semanticSurface(widget.accent, strong: true)
                        : widget.accent.withValues(
                            alpha: colors.isDark ? 0.22 : 0.12,
                          ),
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    border: clayEnabled
                        ? Border.all(color: clay.semanticBorder(widget.accent))
                        : null,
                  ),
                  child: visual == null
                      ? Icon(widget.icon, size: 20, color: widget.accent)
                      : AppNavGlyph(spec: visual, color: visualColor, size: 20),
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontSize: 14.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        widget.subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.textSecondary,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.xs),
                Icon(
                  Icons.chevron_right_rounded,
                  color: _hover ? widget.accent : colors.textTertiary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The shared large circular punch action used by the attendance hero.
///
/// Clay scope changes paint/depth only. Size, hit testing, disabled opacity,
/// and the standard non-HRMS appearance stay identical for every caller.
class AttendancePunchAction extends StatelessWidget {
  const AttendancePunchAction({
    super.key,
    required this.size,
    required this.accent,
    required this.enabled,
    required this.onPressed,
    required this.child,
  });

  final double size;
  final Color accent;
  final bool enabled;
  final VoidCallback onPressed;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final decoration = context.isHrmsClay
        ? _clayDecoration(context)
        : _standardDecoration();

    return Opacity(
      opacity: enabled ? 1 : 0.6,
      child: Container(
        width: size,
        height: size,
        decoration: decoration,
        child: Material(
          color: Colors.transparent,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: enabled ? onPressed : null,
            child: child,
          ),
        ),
      ),
    );
  }

  BoxDecoration _clayDecoration(BuildContext context) {
    final clay = context.hrmsClay;
    return BoxDecoration(
      shape: BoxShape.circle,
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [accent, Color.lerp(accent, clay.porcelain, 0.18) ?? accent],
      ),
      border: Border.all(color: clay.semanticBorder(accent)),
      boxShadow: enabled ? clay.accentRaisedShadows(accent) : null,
    );
  }

  BoxDecoration _standardDecoration() => BoxDecoration(
    shape: BoxShape.circle,
    gradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [accent, Color.lerp(accent, Colors.white, 0.18) ?? accent],
    ),
    boxShadow: enabled
        ? [
            BoxShadow(
              color: accent.withValues(alpha: 0.38),
              blurRadius: 30,
              offset: const Offset(0, 14),
              spreadRadius: -8,
            ),
          ]
        : null,
  );
}

/// Lays a set of equal-priority cards out responsively: a single column when the
/// available width is below [breakpoint], otherwise an evenly-spread row.
class AttendanceResponsiveRow extends StatelessWidget {
  const AttendanceResponsiveRow({
    super.key,
    required this.children,
    this.spacing = AppSpacing.md,
    this.breakpoint = 720,
  });

  final List<Widget> children;
  final double spacing;
  final double breakpoint;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < breakpoint) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < children.length; i++) ...[
                if (i > 0) SizedBox(height: spacing),
                children[i],
              ],
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0) SizedBox(width: spacing),
              Expanded(child: children[i]),
            ],
          ],
        );
      },
    );
  }
}

/// A surface card that frames a titled block (e.g. the roster list, a month grid).
/// Header row (title + optional trailing) over a hairline, then [child].
class AttendanceCard extends StatelessWidget {
  const AttendanceCard({
    super.key,
    this.title,
    this.trailing,
    required this.child,
    this.padding = EdgeInsets.zero,
  });

  final String? title;
  final Widget? trailing;
  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final clayEnabled = context.isHrmsClay;
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: clayEnabled
          ? context.hrmsClay.raisedDecoration()
          : BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(color: colors.border),
              boxShadow: colors.isDark ? null : AppShadow.sm,
            ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null)
            Container(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.lg,
                AppSpacing.md,
                AppSpacing.md,
                AppSpacing.md,
              ),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: colors.softBorder)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      title!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  ?trailing,
                ],
              ),
            ),
          Padding(padding: padding, child: child),
        ],
      ),
    );
  }
}

Future<DateTimeRange?> showAttendanceDateRangeDialog({
  required BuildContext context,
  required DateTimeRange initialRange,
  required DateTime firstDate,
  required DateTime lastDate,
  String title = 'Select date range',
}) {
  return showBrandDateRange(
    context,
    title: title,
    initial: initialRange,
    firstDate: firstDate,
    lastDate: lastDate,
  );
}
