import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/hrms_clay.dart';
import '../core/theme.dart';
import 'app_button.dart';
import 'app_table_styles.dart';

/// Shared free-text ("contains") filter trigger for an operational data-table
/// column whose values are not an enumerable catalog — Emp code, Name, Email,
/// Mobile, Phone.
///
/// Desktop tables place this directly in the matching [DataColumn] header,
/// exactly like [AppTableHeaderFilter] places the searchable select: the same
/// uppercase caption + funnel trigger on the solid brand header, opening a
/// small anchored panel with one input and attached Clear/Apply actions. The
/// applied text must be forwarded to the SERVER as a per-column contains
/// predicate (never client-side filtering of the visible page).
class AppTableHeaderTextFilter extends StatefulWidget {
  const AppTableHeaderTextFilter({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.headerLabel,
    this.hint,
    this.height = 44,
    this.menuWidth = 296,
  });

  /// Semantic filter name, e.g. `Email` (used in the tooltip + hint).
  final String label;

  /// The currently applied contains-text; null/empty = no filter.
  final String? value;

  /// Called with the trimmed text on Apply, or null on Clear.
  final ValueChanged<String?> onChanged;

  /// Optional atomic column caption when it differs from [label].
  final String? headerLabel;

  final String? hint;
  final double height;
  final double menuWidth;

  @override
  State<AppTableHeaderTextFilter> createState() =>
      _AppTableHeaderTextFilterState();
}

class _AppTableHeaderTextFilterState extends State<AppTableHeaderTextFilter> {
  final _portal = OverlayPortalController();
  final _link = LayerLink();
  final _targetKey = GlobalKey();
  late final TextEditingController _text = TextEditingController(
    text: widget.value ?? '',
  );

  bool get _active => (widget.value ?? '').trim().isNotEmpty;

  @override
  void didUpdateWidget(covariant AppTableHeaderTextFilter oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value && !_portal.isShowing) {
      _text.text = widget.value ?? '';
    }
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _toggle() {
    if (_portal.isShowing) {
      _portal.hide();
    } else {
      _text.text = widget.value ?? '';
      _portal.show();
    }
    setState(() {});
  }

  void _close() {
    _portal.hide();
    setState(() {});
  }

  void _apply() {
    final next = _text.text.trim();
    _close();
    widget.onChanged(next.isEmpty ? null : next);
  }

  void _clear() {
    _text.clear();
    _close();
    widget.onChanged(null);
  }

  @override
  Widget build(BuildContext context) {
    return CompositedTransformTarget(
      key: _targetKey,
      link: _link,
      child: OverlayPortal(
        controller: _portal,
        overlayChildBuilder: _buildOverlay,
        child: _trigger(),
      ),
    );
  }

  // Identical geometry/ink to the searchable select's table-header trigger so
  // value-set and text funnels are indistinguishable in the heading row.
  Widget _trigger() {
    const inkColor = AppTableColors.headerInk;
    final headerLabel = widget.headerLabel ?? widget.label;
    return Tooltip(
      message: '${widget.label} filter',
      child: SizedBox(
        height: widget.height,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: _toggle,
            borderRadius: BorderRadius.circular(AppRadius.sm),
            hoverColor: Colors.white.withValues(alpha: 0.12),
            focusColor: Colors.white.withValues(alpha: 0.16),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    headerLabel.toUpperCase(),
                    maxLines: 1,
                    style: const TextStyle(
                      color: inkColor,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Icon(
                    _active
                        ? Icons.filter_alt_rounded
                        : Icons.filter_list_rounded,
                    size: 16,
                    color: inkColor,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildOverlay(BuildContext context) {
    final size = _link.leaderSize ?? const Size(120, 44);
    final screenSize = MediaQuery.sizeOf(context);
    final maxOverlayWidth = math.max(
      160.0,
      screenSize.width - (AppSpacing.md * 2),
    );
    final width = math.min(
      math.max(size.width, widget.menuWidth),
      maxOverlayWidth,
    );

    // Flip above when the trigger sits too close to the bottom, and keep the
    // panel inside the horizontal viewport (same behavior as the select menu).
    final box = _targetKey.currentContext?.findRenderObject() as RenderBox?;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    const panelHeight = 148.0;
    var openUp = false;
    double horizontalOffset = 0;
    if (box != null && box.hasSize) {
      final topLeft = box.localToGlobal(Offset.zero);
      final spaceBelow =
          screenSize.height - keyboard - (topLeft.dy + size.height) - 8;
      openUp = spaceBelow < panelHeight && topLeft.dy > spaceBelow;
      final rightEdge = topLeft.dx + width;
      final viewportRight = screenSize.width - AppSpacing.md;
      if (rightEdge > viewportRight) {
        horizontalOffset = viewportRight - rightEdge;
      }
      final shiftedLeft = topLeft.dx + horizontalOffset;
      if (shiftedLeft < AppSpacing.md) {
        horizontalOffset += AppSpacing.md - shiftedLeft;
      }
    }

    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _close,
          ),
        ),
        CompositedTransformFollower(
          link: _link,
          showWhenUnlinked: false,
          targetAnchor: openUp ? Alignment.topLeft : Alignment.bottomLeft,
          followerAnchor: openUp ? Alignment.bottomLeft : Alignment.topLeft,
          offset: Offset(horizontalOffset, openUp ? -6 : 6),
          child: Align(
            alignment: openUp ? Alignment.bottomLeft : Alignment.topLeft,
            child: SizedBox(width: width, child: _panel()),
          ),
        ),
      ],
    );
  }

  Widget _panel() {
    final colors = context.colors;
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final surface = clayEnabled ? clay.porcelain : colors.surface;
    return Material(
      color: surface,
      elevation: 0,
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: Container(
        clipBehavior: Clip.antiAlias,
        decoration: clayEnabled
            ? clay.raisedDecoration(radius: AppRadius.md)
            : BoxDecoration(
                color: surface,
                borderRadius: BorderRadius.circular(AppRadius.md),
                border: Border.all(color: colors.border),
                boxShadow: colors.isDark
                    ? const [
                        BoxShadow(
                          color: Color(0x66000000),
                          blurRadius: 26,
                          offset: Offset(0, 14),
                        ),
                      ]
                    : AppShadow.menu,
              ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: 3,
              child: DecoratedBox(
                decoration: BoxDecoration(gradient: AppGradients.action),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
              child: TextField(
                controller: _text,
                autofocus: true,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => _apply(),
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                ),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: widget.hint ?? '${widget.label} contains…',
                  hintStyle: TextStyle(color: colors.hintText, fontSize: 13),
                  prefixIcon: Icon(
                    Icons.filter_alt_outlined,
                    size: 18,
                    color: colors.fieldIconIdle,
                  ),
                  filled: true,
                  fillColor: clayEnabled ? clay.recessed : colors.fieldFill,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md,
                    vertical: AppSpacing.sm,
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                    borderSide: BorderSide(
                      color: clayEnabled ? clay.border : colors.softBorder,
                    ),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                    borderSide: const BorderSide(color: AppColors.primary),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
              child: Row(
                children: [
                  if (_active)
                    Expanded(
                      child: AppButton(
                        label: 'Clear',
                        variant: AppButtonVariant.secondary,
                        keepLabelOnMobile: true,
                        onPressed: _clear,
                      ),
                    ),
                  if (_active) const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: AppButton(
                      label: 'Apply',
                      keepLabelOnMobile: true,
                      onPressed: _apply,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Replaces a [DataColumn]'s visible label with the shared text-filter trigger
/// while keeping its layout behavior (numeric alignment, tooltip, width).
DataColumn appTableTextFilteredColumn(
  DataColumn column, {
  required String label,
  required String? value,
  required ValueChanged<String?> onChanged,
  String? hint,
}) => DataColumn(
  label: AppTableHeaderTextFilter(
    label: label,
    value: value,
    onChanged: onChanged,
    hint: hint,
    headerLabel: column.label is Text ? (column.label as Text).data : label,
  ),
  columnWidth: column.columnWidth,
  tooltip: column.tooltip,
  numeric: column.numeric,
  headingRowAlignment: column.headingRowAlignment,
);
