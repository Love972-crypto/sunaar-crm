import 'package:flutter/material.dart';
import 'package:lottie/lottie.dart';

import '../core/hrms_clay.dart';
import '../core/theme.dart';
import 'app_button.dart';

/// The shared bundled "No Data" animation used by every genuine empty state
/// (the visual the Organisation overview table established). The artwork is
/// light-theme raster art, so dark mode softly dims it to sit on slate
/// surfaces instead of glaring; a static icon is the load-failure fallback.
class AppNoDataAnimation extends StatelessWidget {
  const AppNoDataAnimation({super.key, required this.size});

  final double size;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    Widget animation = Lottie.asset(
      'assets/animations/no-data.json',
      repeat: true,
      fit: BoxFit.contain,
      errorBuilder: (_, _, _) => Icon(
        Icons.inbox_outlined,
        size: size / 2.6,
        color: colors.textTertiary,
      ),
    );
    if (colors.isDark) {
      animation = ColorFiltered(
        colorFilter: const ColorFilter.mode(
          Color(0xFFB9C0CE),
          BlendMode.modulate,
        ),
        child: animation,
      );
    }
    return SizedBox(width: size, height: size, child: animation);
  }
}

/// Friendly, reusable empty-state block for lists and detail surfaces.
///
/// Genuine no-data (no [icon] passed) plays the shared bundled "No Data"
/// Lottie animation — the same visual as the Organisation overview table.
/// Passing an explicit [icon] keeps the static icon box for semantic states
/// (error, restricted, verification…), so Error never looks like Empty.
///
/// The block adapts to bounded hosts (a filtered-empty inside a table body):
/// the animation shrinks to the incoming height and the content scrolls as a
/// last resort, so the title and clear/create actions are always reachable
/// and nothing ever overflows a short viewport.
class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.title,
    this.message,
    this.icon,
    this.actionLabel,
    this.onAction,
    this.secondaryActionLabel,
    this.onSecondaryAction,
    this.embedded = false,
  });

  final String title;
  final String? message;
  final IconData? icon;
  final String? actionLabel;
  final VoidCallback? onAction;
  final String? secondaryActionLabel;
  final VoidCallback? onSecondaryAction;
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = context.colors;
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final iconSurface = clayEnabled
        ? clay.semanticSurface(AppColors.primary, strong: true)
        : AppColors.primary.withValues(alpha: 0.10);
    final iconInk = clayEnabled
        ? clay.semanticInk(AppColors.primary, background: iconSurface)
        : AppColors.primary;
    final hasPrimary = actionLabel != null && onAction != null;
    final hasSecondary =
        secondaryActionLabel != null && onSecondaryAction != null;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compact = MediaQuery.sizeOf(context).width < 520;
            final outer = compact ? AppSpacing.md : AppSpacing.xl;
            final inner = compact ? AppSpacing.lg : AppSpacing.xl;
            final iconSize = compact ? 62.0 : 72.0;
            final flattenSurface = embedded && context.isHrmsClay;

            // Shrink the animation to whatever height the host actually has
            // (title/message/actions are reserved first), and drop it
            // entirely when the leftover space would make it unreadable.
            final baseAnimationSize = compact ? 132.0 : 168.0;
            var animationSize = baseAnimationSize;
            if (icon == null && constraints.maxHeight.isFinite) {
              final reserved =
                  (outer + inner) * 2 +
                  38 + // title line
                  (message != null ? 58 : 0) +
                  (hasPrimary ? 48 + AppSpacing.xl : 0) +
                  (hasSecondary ? 48 + AppSpacing.md : 0) +
                  AppSpacing.sm;
              animationSize = (constraints.maxHeight - reserved).clamp(
                0.0,
                baseAnimationSize,
              );
            }
            final showAnimation = icon == null && animationSize >= 72;

            return Container(
              margin: EdgeInsets.all(outer),
              clipBehavior: flattenSurface ? Clip.none : Clip.antiAlias,
              decoration: flattenSurface
                  ? null
                  : context.isHrmsClay
                  ? context.hrmsClay.raisedDecoration()
                  : BoxDecoration(
                      color: colors.surface,
                      borderRadius: BorderRadius.circular(AppRadius.lg),
                      border: Border.all(color: colors.softBorder),
                      boxShadow: colors.isDark ? null : AppShadow.sm,
                    ),
              child: Padding(
                padding: EdgeInsets.all(inner),
                child: SingleChildScrollView(
                  // Last-resort guard: in a pathologically short host the
                  // block scrolls instead of overflowing (§1.5), keeping the
                  // clear/create action reachable (§11).
                  physics: const ClampingScrollPhysics(),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (showAnimation)
                        AppNoDataAnimation(size: animationSize)
                      else if (icon != null)
                        Container(
                          width: iconSize,
                          height: iconSize,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: iconSurface,
                            borderRadius: BorderRadius.circular(AppRadius.lg),
                          ),
                          child: Icon(
                            icon,
                            size: compact ? 30 : 34,
                            color: iconInk,
                          ),
                        ),
                      if (showAnimation || icon != null)
                        SizedBox(
                          height: icon == null ? AppSpacing.sm : AppSpacing.lg,
                        ),
                      Text(
                        title,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.titleMedium?.copyWith(
                          color: colors.textPrimary,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0,
                        ),
                      ),
                      if (message != null) ...[
                        const SizedBox(height: AppSpacing.sm),
                        Text(
                          message!,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colors.textSecondary,
                            height: 1.35,
                          ),
                        ),
                      ],
                      if (hasPrimary) ...[
                        const SizedBox(height: AppSpacing.xl),
                        AppButton(
                          label: actionLabel!,
                          fullWidth: true,
                          onPressed: onAction,
                        ),
                      ],
                      if (hasSecondary) ...[
                        SizedBox(
                          height: hasPrimary ? AppSpacing.md : AppSpacing.xl,
                        ),
                        AppButton(
                          label: secondaryActionLabel!,
                          variant: AppButtonVariant.secondary,
                          fullWidth: true,
                          onPressed: onSecondaryAction,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
