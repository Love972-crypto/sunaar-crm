import 'package:flutter/material.dart';

import '../core/hrms_clay.dart';
import '../core/theme.dart';

/// The single shared free-text search control for authenticated app surfaces.
///
/// One outer [AnimatedContainer] owns the fill, depth and only visible
/// perimeter. The nested [TextField] is deliberately borderless in every state,
/// preventing the global [InputDecorationTheme] from painting a second box.
/// Focus changes only the shared perimeter/depth recipe, never the control's
/// size, so compact toolbar layouts do not jump.
class AppSearchField extends StatefulWidget {
  const AppSearchField({
    super.key,
    required this.hintText,
    this.controller,
    this.onChanged,
    this.onSubmitted,
    this.textFieldKey,
    this.focusNode,
    this.height = 46,
    this.autofocus = false,
    this.enabled = true,
    this.clearTooltip = 'Clear search',
  }) : assert(height >= 40);

  final String hintText;
  final TextEditingController? controller;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  /// Optional key applied to the nested [TextField]. This preserves callers
  /// that key the editable control rather than the shared surface.
  final Key? textFieldKey;

  final FocusNode? focusNode;
  final double height;
  final bool autofocus;
  final bool enabled;
  final String clearTooltip;

  @override
  State<AppSearchField> createState() => _AppSearchFieldState();
}

class _AppSearchFieldState extends State<AppSearchField> {
  late final TextEditingController _internalController =
      TextEditingController();
  late final FocusNode _internalFocusNode = FocusNode();

  TextEditingController get _controller =>
      widget.controller ?? _internalController;
  FocusNode get _focusNode => widget.focusNode ?? _internalFocusNode;

  late bool _hasQuery;
  late bool _focused;

  @override
  void initState() {
    super.initState();
    _hasQuery = _controller.text.trim().isNotEmpty;
    _focused = _focusNode.hasFocus;
    _controller.addListener(_handleControllerTextChanged);
    _focusNode.addListener(_handleFocusChanged);
  }

  @override
  void didUpdateWidget(covariant AppSearchField oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldController = oldWidget.controller ?? _internalController;
    if (oldController != _controller) {
      oldController.removeListener(_handleControllerTextChanged);
      _controller.addListener(_handleControllerTextChanged);
      _hasQuery = _controller.text.trim().isNotEmpty;
    }

    final oldFocusNode = oldWidget.focusNode ?? _internalFocusNode;
    if (oldFocusNode != _focusNode) {
      oldFocusNode.removeListener(_handleFocusChanged);
      _focusNode.addListener(_handleFocusChanged);
      _focused = _focusNode.hasFocus;
    }
    if (oldWidget.enabled && !widget.enabled) _focusNode.unfocus();
  }

  @override
  void dispose() {
    _controller.removeListener(_handleControllerTextChanged);
    _focusNode.removeListener(_handleFocusChanged);
    _internalController.dispose();
    _internalFocusNode.dispose();
    super.dispose();
  }

  void _handleControllerTextChanged() {
    final next = _controller.text.trim().isNotEmpty;
    if (next == _hasQuery || !mounted) return;
    setState(() => _hasQuery = next);
  }

  void _handleFocusChanged() {
    final next = _focusNode.hasFocus;
    if (next == _focused || !mounted) return;
    setState(() => _focused = next);
  }

  void _clear() {
    _controller.clear();
    widget.onChanged?.call('');
    _focusNode.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final focusInk = clayEnabled
        ? clay.semanticInk(AppColors.primary, background: clay.recessed)
        : AppColors.primary;
    final focused = widget.enabled && _focused;
    final decoration = clayEnabled
        ? clay.recessedDecoration(focused: focused, focusColor: focusInk)
        : BoxDecoration(
            color: widget.enabled ? colors.surface : colors.surfaceMuted,
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(
              color: focused ? focusInk : colors.border,
              width: focused ? 1.5 : 1,
            ),
            boxShadow: colors.isDark
                ? null
                : (focused ? AppShadow.fieldFocus : AppShadow.fieldRest),
          );

    return AnimatedContainer(
      duration: AppDuration.fieldFocus,
      curve: AppCurve.standard,
      height: widget.height,
      decoration: decoration,
      child: MouseRegion(
        cursor: widget.enabled
            ? SystemMouseCursors.text
            : SystemMouseCursors.basic,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.enabled ? _focusNode.requestFocus : null,
          child: Padding(
            padding: EdgeInsets.only(
              left: AppSpacing.md,
              right: _hasQuery ? 2 : AppSpacing.md,
            ),
            child: Row(
              children: [
                Icon(
                  Icons.search_rounded,
                  size: 20,
                  color: focused ? focusInk : colors.fieldIconIdle,
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: TextField(
                    key: widget.textFieldKey,
                    controller: _controller,
                    focusNode: _focusNode,
                    autofocus: widget.autofocus,
                    enabled: widget.enabled,
                    onChanged: widget.onChanged,
                    onSubmitted: widget.onSubmitted,
                    textInputAction: TextInputAction.search,
                    maxLines: 1,
                    cursorColor: focusInk,
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                    decoration: InputDecoration(
                      isCollapsed: true,
                      filled: false,
                      contentPadding: EdgeInsets.zero,
                      hintText: widget.hintText,
                      hintStyle: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      disabledBorder: InputBorder.none,
                      errorBorder: InputBorder.none,
                      focusedErrorBorder: InputBorder.none,
                    ),
                  ),
                ),
                if (_hasQuery)
                  SizedBox.square(
                    dimension: 40,
                    child: IconButton(
                      tooltip: widget.clearTooltip,
                      onPressed: widget.enabled ? _clear : null,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints.tightFor(
                        width: 40,
                        height: 40,
                      ),
                      icon: Icon(
                        Icons.close_rounded,
                        size: 18,
                        color: colors.textTertiary,
                      ),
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
