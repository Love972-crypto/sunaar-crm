import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/hrms_clay.dart';
import '../core/theme.dart';
import 'app_searchable_select.dart';
import 'app_table_styles.dart';

/// Shared searchable multi-select trigger for filter bars and table control
/// bands. It stores selected option IDs in [values] and shows a compact trigger
/// label: all, one selected label, or "N selected".
class AppSearchableMultiSelect<T> extends StatefulWidget {
  const AppSearchableMultiSelect({
    super.key,
    required this.values,
    required this.label,
    required this.allLabel,
    required this.items,
    required this.onChanged,
    this.icon,
    this.searchHint = 'Search...',
    this.showLabel = false,
    this.minTriggerHeight = 42,
    this.menuMinWidth,
    this.compactIconBoxed = false,
    this.showSelectAll = false,
    this.showClearButton = true,
    this.showFooterActions = true,
    this.tableHeaderTrigger = false,
  });

  final Set<T> values;
  final String label;
  final String allLabel;
  final List<AppSearchableItem<T>> items;
  final ValueChanged<Set<T>> onChanged;
  final IconData? icon;
  final String searchHint;
  final bool showLabel;
  final double minTriggerHeight;
  final double? menuMinWidth;
  final bool compactIconBoxed;
  final bool showSelectAll;
  final bool showClearButton;
  final bool showFooterActions;
  final bool tableHeaderTrigger;

  bool get isActive => values.isNotEmpty;

  @override
  State<AppSearchableMultiSelect<T>> createState() =>
      _AppSearchableMultiSelectState<T>();
}

class _AppSearchableMultiSelectState<T>
    extends State<AppSearchableMultiSelect<T>> {
  final OverlayPortalController _portal = OverlayPortalController();
  final LayerLink _link = LayerLink();
  final GlobalKey _targetKey = GlobalKey();
  final TextEditingController _search = TextEditingController();
  late final FocusNode _searchFocus = FocusNode(
    onKeyEvent: (_, event) => _onKey(event),
  );
  final ScrollController _scroll = ScrollController();

  bool _open = false;
  Set<T>? _draftValues;

  static const double _maxMenuHeight = 280;
  static const double _rowHeight = 44;

  Set<T> get _menuValues => widget.showFooterActions
      ? (_draftValues ?? widget.values)
      : widget.values;

  List<AppSearchableItem<T>> get _filtered {
    final q = _search.text.trim().toLowerCase();
    if (q.isEmpty) return widget.items;
    return widget.items.where((i) => i.searchableText.contains(q)).toList();
  }

  String get _triggerLabel {
    if (widget.values.isEmpty) return widget.allLabel;
    final selected = widget.items
        .where((item) => widget.values.contains(item.value))
        .toList();
    if (selected.length == 1) return selected.first.label;
    return '${selected.length} selected';
  }

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _close();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _toggle() => _open ? _close() : _openMenu();

  void _openMenu() {
    setState(() {
      _open = true;
      _draftValues = {...widget.values};
      _search.clear();
    });
    _portal.show();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_open) return;
      _searchFocus.requestFocus();
    });
  }

  void _close() {
    if (!_open) return;
    setState(() {
      _open = false;
      _draftValues = null;
    });
    _portal.hide();
  }

  void _toggleValue(T value) {
    final next = <T>{..._menuValues};
    if (!next.add(value)) next.remove(value);
    if (widget.showFooterActions) {
      setState(() => _draftValues = next);
    } else {
      widget.onChanged(next);
    }
  }

  void _clear() {
    widget.onChanged(<T>{});
    _close();
  }

  void _apply() {
    widget.onChanged(<T>{..._menuValues});
    _close();
  }

  void _toggleSelectAllFiltered() {
    final filtered = _filtered;
    final selected = _menuValues;
    final allSelected =
        filtered.isNotEmpty &&
        filtered.every((item) => selected.contains(item.value));
    final next = <T>{...selected};
    for (final item in filtered) {
      if (allSelected) {
        next.remove(item.value);
      } else {
        next.add(item.value);
      }
    }
    if (widget.showFooterActions) {
      setState(() => _draftValues = next);
    } else {
      widget.onChanged(next);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.showLabel)
          Padding(
            padding: const EdgeInsets.only(bottom: 5),
            child: Text(
              widget.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: context.colors.textSecondary,
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
                letterSpacing: 0,
              ),
            ),
          ),
        CompositedTransformTarget(
          key: _targetKey,
          link: _link,
          child: OverlayPortal(
            controller: _portal,
            overlayChildBuilder: _buildOverlay,
            child: _trigger(),
          ),
        ),
      ],
    );
  }

  Widget _trigger() {
    if (widget.tableHeaderTrigger) return _tableHeaderTrigger();

    final colors = context.colors;
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final clayFocusInk = clay.semanticInk(
      AppColors.primary,
      background: clay.recessed,
    );
    final active = widget.values.isNotEmpty;
    final borderColor = _open
        ? (clayEnabled
              ? clayFocusInk
              : AppColors.primary.withValues(alpha: 0.42))
        : (clayEnabled ? clay.border : colors.softBorder);
    return AnimatedContainer(
      duration: AppDuration.fieldFocus,
      curve: AppCurve.standard,
      height: widget.minTriggerHeight,
      decoration: clayEnabled
          ? clay.recessedDecoration(focused: _open, focusColor: clayFocusInk)
          : BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: borderColor),
              boxShadow: colors.isDark
                  ? null
                  : (_open ? AppShadow.fieldFocus : AppShadow.fieldRest),
            ),
      child: Material(
        color: Colors.transparent,
        clipBehavior: Clip.antiAlias,
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: InkWell(
          onTap: _toggle,
          hoverColor: Colors.transparent,
          focusColor: Colors.transparent,
          highlightColor: Colors.transparent,
          splashColor: Colors.transparent,
          borderRadius: BorderRadius.circular(AppRadius.md),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
            child: Row(
              children: [
                if (widget.icon != null) ...[
                  if (widget.compactIconBoxed)
                    Container(
                      width: 32,
                      height: 32,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: clayEnabled
                            ? clay.semanticSurface(
                                AppColors.primary,
                                strong: true,
                              )
                            : AppColors.primary.withValues(
                                alpha: colors.isDark ? 0.22 : 0.12,
                              ),
                        borderRadius: BorderRadius.circular(AppRadius.sm),
                      ),
                      child: Icon(
                        widget.icon,
                        size: 17,
                        color: _open
                            ? (clayEnabled ? clayFocusInk : AppColors.primary)
                            : colors.fieldIconIdle,
                      ),
                    )
                  else
                    Icon(
                      widget.icon,
                      size: 18,
                      color: _open
                          ? (clayEnabled ? clayFocusInk : AppColors.primary)
                          : colors.fieldIconIdle,
                    ),
                  SizedBox(
                    width: widget.compactIconBoxed
                        ? AppSpacing.md
                        : AppSpacing.sm,
                  ),
                ],
                Expanded(
                  child: Text(
                    _triggerLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: active ? colors.textPrimary : colors.hintText,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0,
                    ),
                  ),
                ),
                if (active && widget.showClearButton)
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _clear,
                    child: Tooltip(
                      message: 'Clear',
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 2,
                          vertical: 4,
                        ),
                        child: Icon(
                          Icons.close_rounded,
                          size: 17,
                          color: colors.textTertiary,
                        ),
                      ),
                    ),
                  ),
                const SizedBox(width: AppSpacing.xs),
                AnimatedRotation(
                  turns: _open ? 0.5 : 0,
                  duration: AppDuration.menuOpen,
                  child: Icon(
                    Icons.keyboard_arrow_down_rounded,
                    color: _open
                        ? (clayEnabled ? clayFocusInk : AppColors.primary)
                        : colors.textTertiary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _tableHeaderTrigger() {
    final active = widget.values.isNotEmpty;
    // This trigger renders ON the solid brand-blue table header, so its label
    // and funnel icon are FULL white (a translucent white read as "not white").
    // An active filter is signalled by a FILLED funnel glyph, not by dimming —
    // blue can't be used to tint "active" on a blue band.
    const inkColor = AppTableColors.headerInk;

    return Tooltip(
      message: '${widget.label} filter',
      child: SizedBox(
        width: double.infinity,
        height: widget.minTriggerHeight,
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
                mainAxisSize: MainAxisSize.max,
                children: [
                  Expanded(
                    child: Text(
                      widget.label.toUpperCase(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: inkColor,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0,
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Icon(
                    active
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
    final size = _link.leaderSize ?? Size(240, widget.minTriggerHeight);
    final screenSize = MediaQuery.sizeOf(context);
    final maxOverlayWidth = math.max(
      180.0,
      screenSize.width - (AppSpacing.md * 2),
    );
    final minWidth = widget.menuMinWidth ?? size.width;
    final width = math.min(math.max(size.width, minWidth), maxOverlayWidth);

    final box = _targetKey.currentContext?.findRenderObject() as RenderBox?;
    final screenH = screenSize.height;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    double spaceBelow = screenH;
    double spaceAbove = screenH;
    double horizontalOffset = 0;
    if (box != null && box.hasSize) {
      final topLeft = box.localToGlobal(Offset.zero);
      final fieldBottom = topLeft.dy + size.height;
      spaceBelow = screenH - keyboard - fieldBottom - 8;
      spaceAbove = topLeft.dy - 8;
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

    final chromeHeight =
        76.0 +
        (widget.showSelectAll ? _rowHeight : 0) +
        (widget.showFooterActions ? 52.0 : 0);
    final openUp =
        spaceBelow < _maxMenuHeight + chromeHeight && spaceAbove > spaceBelow;
    final available = math.max(0.0, openUp ? spaceAbove : spaceBelow);
    final menuMax = math.min(
      _maxMenuHeight,
      math.max(_rowHeight, available - chromeHeight),
    );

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
            child: SizedBox(width: width, child: _menuCard(menuMax)),
          ),
        ),
      ],
    );
  }

  Widget _menuCard(double menuMax) {
    final colors = context.colors;
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final clayFocusInk = clay.semanticInk(
      AppColors.primary,
      background: clay.recessed,
    );
    final list = _filtered;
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
                color: colors.surface,
                borderRadius: BorderRadius.circular(AppRadius.md),
                border: Border.all(color: colors.border),
                boxShadow: colors.isDark ? null : AppShadow.menu,
              ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!widget.tableHeaderTrigger)
              SizedBox(
                height: 3,
                child: DecoratedBox(
                  decoration: const BoxDecoration(
                    gradient: AppGradients.action,
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
              child: TextField(
                controller: _search,
                focusNode: _searchFocus,
                onChanged: (_) => setState(() {}),
                style: TextStyle(color: colors.textPrimary, fontSize: 14),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: widget.searchHint,
                  hintStyle: TextStyle(color: colors.hintText),
                  prefixIcon: Icon(
                    Icons.search,
                    size: 18,
                    color: colors.fieldIconIdle,
                  ),
                  filled: true,
                  fillColor: clayEnabled
                      ? clay.recessed
                      : colors.surfaceElevated,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 8,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                    borderSide: BorderSide(
                      color: clayEnabled ? clay.border : colors.border,
                    ),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                    borderSide: BorderSide(
                      color: clayEnabled ? clay.border : colors.border,
                    ),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                    borderSide: BorderSide(
                      color: clayEnabled ? clayFocusInk : AppColors.primary,
                      width: 1.5,
                    ),
                  ),
                ),
              ),
            ),
            if (widget.showSelectAll && list.isNotEmpty) _selectAllRow(list),
            if (list.isEmpty)
              Padding(
                padding: const EdgeInsets.all(AppSpacing.lg),
                child: Text(
                  'No matches',
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              )
            else
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: menuMax),
                child: Scrollbar(
                  controller: _scroll,
                  child: ListView.builder(
                    controller: _scroll,
                    shrinkWrap: true,
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    itemCount: list.length,
                    itemBuilder: (context, index) => _row(list[index]),
                  ),
                ),
              ),
            if (widget.showFooterActions)
              Container(
                decoration: BoxDecoration(
                  border: Border(top: BorderSide(color: colors.softBorder)),
                ),
                padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
                child: Row(
                  children: [
                    TextButton(
                      onPressed: _menuValues.isEmpty && widget.values.isEmpty
                          ? null
                          : _clear,
                      child: const Text('Clear'),
                    ),
                    const Spacer(),
                    FilledButton(onPressed: _apply, child: const Text('Apply')),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _selectAllRow(List<AppSearchableItem<T>> list) {
    final colors = context.colors;
    final selectedCount = list
        .where((item) => _menuValues.contains(item.value))
        .length;
    final allSelected = selectedCount == list.length;
    final someSelected = selectedCount > 0 && !allSelected;

    return InkWell(
      onTap: _toggleSelectAllFiltered,
      child: Container(
        height: _rowHeight,
        margin: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
        padding: const EdgeInsets.only(left: 4, right: 8),
        child: Row(
          children: [
            Checkbox(
              value: allSelected ? true : (someSelected ? null : false),
              tristate: true,
              onChanged: (_) => _toggleSelectAllFiltered(),
              visualDensity: VisualDensity.compact,
            ),
            Expanded(
              child: Text(
                'Select All',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(AppSearchableItem<T> item) {
    final colors = context.colors;
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final selected = _menuValues.contains(item.value);
    final selectedSurface = clayEnabled
        ? clay.semanticSurface(AppColors.primary, strong: true)
        : AppColors.primary.withValues(alpha: colors.isDark ? 0.18 : 0.10);
    final selectedInk = clayEnabled
        ? clay.semanticInk(AppColors.primary, background: selectedSurface)
        : AppColors.primary;
    return InkWell(
      onTap: () => _toggleValue(item.value),
      child: Container(
        key: item.key,
        height: _rowHeight,
        margin: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
        padding: const EdgeInsets.only(left: 4, right: 8),
        decoration: BoxDecoration(
          color: selected ? selectedSurface : Colors.transparent,
          borderRadius: BorderRadius.circular(AppRadius.sm),
          border: selected
              ? Border.all(
                  color: clayEnabled
                      ? clay.semanticBorder(AppColors.primary)
                      : AppColors.primary.withValues(alpha: 0.22),
                )
              : null,
        ),
        child: Row(
          children: [
            Checkbox(
              value: selected,
              onChanged: (_) => _toggleValue(item.value),
              visualDensity: VisualDensity.compact,
            ),
            if (item.icon != null) ...[
              Icon(
                item.icon,
                size: 17,
                color: selected ? selectedInk : colors.textSecondary,
              ),
              const SizedBox(width: AppSpacing.xs),
            ],
            Expanded(
              child: Text(
                item.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: selected ? selectedInk : colors.textPrimary,
                  fontSize: 14,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                  letterSpacing: 0,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
