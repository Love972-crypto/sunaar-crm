import 'package:flutter/material.dart';

import '../core/theme.dart';
import 'app_navigation_visual.dart';

/// The standard authenticated-app page title row.
///
/// [title] is pinned LEFT (and ellipsises when space runs out); an optional
/// cluster of [actions] — filter dropdowns first, then buttons like Export / Add
/// — is pinned to the RIGHT and evenly spaced. When the row gets too tight the
/// action cluster wraps to a second, still right-aligned line instead of
/// overflowing, so a page with several filters plus action buttons degrades
/// gracefully on a narrow desktop window.
///
/// This is the desktop header treatment where filters live IN the title row,
/// right-aligned (product direction, Vipin 2026-06-21). On compact / mobile
/// screens pages keep their existing FilterFab / "Filters" button path and pass
/// only their real action buttons here (or nothing) — the filter dropdowns are
/// NOT meant to stack inline on a phone.
class PageHeaderRow extends StatelessWidget {
  const PageHeaderRow({
    super.key,
    required this.title,
    this.actions = const [],
    this.actionsMaxWidthFactor = 0.74,
    this.showPageVisual = true,
  });

  /// The title block — pass the bare title content (e.g. a `Row` of the title
  /// text + a count pill); this widget supplies the surrounding [Expanded].
  final Widget title;

  /// Right-aligned cluster. Convention: filter dropdowns first, action buttons
  /// last (so the primary action sits at the far right). Give each filter a
  /// fixed width (e.g. `SizedBox(width: 170, child: …)`) so they read as evenly
  /// spread pills rather than cramped, content-hugging boxes.
  final List<Widget> actions;

  /// Cap on how much of the row width the action cluster may occupy before it
  /// starts wrapping — the rest is reserved for the title.
  final double actionsMaxWidthFactor;

  /// Adds the canonical scoped page icon/color before [title]. Actions-only
  /// rows and callers that already render [AppNavIconBadge] opt out.
  final bool showPageVisual;

  @override
  Widget build(BuildContext context) {
    final resolvedTitle = showPageVisual
        ? AppPageVisualTitle(child: title)
        : title;
    if (actions.isEmpty) return resolvedTitle;
    return LayoutBuilder(
      builder: (context, constraints) {
        final actionWrap = Wrap(
          alignment: WrapAlignment.end,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: actions,
        );
        if (constraints.maxWidth < 520) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              resolvedTitle,
              const SizedBox(height: AppSpacing.sm),
              Align(alignment: Alignment.centerRight, child: actionWrap),
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(child: resolvedTitle),
            const SizedBox(width: AppSpacing.md),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: constraints.maxWidth * actionsMaxWidthFactor,
              ),
              child: actionWrap,
            ),
          ],
        );
      },
    );
  }
}
