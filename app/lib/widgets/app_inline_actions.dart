import 'package:flutter/material.dart';

import '../core/theme.dart';

/// One compact action inside an [AppInlineActions] strip.
class AppInlineAction {
  const AppInlineAction({
    required this.label,
    required this.icon,
    required this.onPressed,
    this.key,
    this.primary = false,
    this.loading = false,
  });

  final String label;
  final IconData icon;

  /// null disables the action (kept visible, dimmed — never hidden, so the row
  /// never reflows).
  final VoidCallback? onPressed;
  final Key? key;

  /// The one action that starts the flow (tinted); the rest read as quiet text.
  final bool primary;
  final bool loading;
}

/// A single-line strip of small text actions that scrolls sideways when it does
/// not fit — for a section header's actions where full-size [AppButton]s would
/// dominate the card ("Add text · Add FAQ · Add web page · Upload files").
///
/// Contract: exactly ONE line at every width (never wraps, never stacks), the
/// row itself scrolls horizontally with a fading edge, each action keeps a 44px
/// tap target, and a disabled action stays in place at 45% opacity. Use it for
/// secondary/section actions; page-level primary actions stay `AppButton`s and
/// card action groups stay [AppActionRow].
class AppInlineActions extends StatefulWidget {
  const AppInlineActions({super.key, required this.items});

  final List<AppInlineAction> items;

  @override
  State<AppInlineActions> createState() => _AppInlineActionsState();
}

class _AppInlineActionsState extends State<AppInlineActions> {
  final _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final visible = widget.items.where((i) => i.label.isNotEmpty).toList();
    if (visible.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: 44,
      child: ShaderMask(
        // Fade the trailing edge so a cut-off action reads as "scroll for more".
        shaderCallback: (rect) => LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          stops: const [0.0, 0.88, 1.0],
          colors: [
            colors.surface,
            colors.surface,
            colors.surface.withValues(alpha: 0),
          ],
        ).createShader(rect),
        blendMode: BlendMode.dstIn,
        child: SingleChildScrollView(
          controller: _controller,
          scrollDirection: Axis.horizontal,
          physics: const ClampingScrollPhysics(),
          // A Row (not a lazy list): every action stays in the tree, so screen readers reach them
          // all and ensureVisible can scroll one into view.
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < visible.length; i += 1) ...[
                if (i > 0)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.xs,
                      vertical: 12,
                    ),
                    child: SizedBox(
                      width: 1,
                      child: ColoredBox(color: colors.softBorder),
                    ),
                  ),
                _action(visible[i]),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _action(AppInlineAction item) {
    final colors = context.colors;
    final enabled = item.onPressed != null && !item.loading;
    final tint = item.primary ? AppColors.primary : colors.textPrimary;
    return Semantics(
      button: true,
      enabled: enabled,
      label: item.label,
      child: Opacity(
        opacity: enabled ? 1 : 0.45,
        child: InkWell(
          key: item.key,
          onTap: enabled ? item.onPressed : null,
          borderRadius: BorderRadius.circular(AppRadius.sm),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm,
              vertical: 10,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (item.loading)
                  const SizedBox(
                    width: 15,
                    height: 15,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else
                  Icon(item.icon, size: 17, color: tint),
                const SizedBox(width: 6),
                Text(
                  item.label,
                  maxLines: 1,
                  style: TextStyle(
                    color: tint,
                    fontSize: 13,
                    fontWeight: item.primary
                        ? FontWeight.w800
                        : FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
