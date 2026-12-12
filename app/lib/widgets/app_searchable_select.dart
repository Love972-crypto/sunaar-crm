import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/hrms_clay.dart';
import '../core/theme.dart';
import '../pages/landing/landing_style.dart';
import 'app_table_styles.dart';
import 'field_label.dart';

/// An item in an [AppSearchableSelect]: a [value] plus its display [label]
/// (used for both the row text and the live filter match).
class AppSearchableItem<T> {
  const AppSearchableItem(
    this.value,
    this.label, {
    this.icon,
    this.leading,
    this.key,
    this.searchText,
  }) : assert(icon == null || leading == null);
  final T value;
  final String label;
  final IconData? icon;
  final Widget? leading;
  final Key? key;
  final String? searchText;

  String get searchableText => '$label ${searchText ?? ''}'.toLowerCase();
}

/// A premium SEARCHABLE dropdown. The trigger matches [AppTextField] (height 52,
/// radius 12, indigo focus glow); tapping it opens a rounded, elevated overlay
/// anchored to the field with a search box on top that live-filters the items.
/// Arrow up/down move a highlight, Enter selects, Esc / tap-outside closes.
/// Mounts on the nearest ancestor [Overlay]; works inside side-sheets /
/// bottom-sheets that run under the root Navigator. The menu flips above the
/// field when there isn't room below, and clamps its height to the viewport.
/// Generic over [T].
///
/// [dark] restyles the trigger + menu for the dark "premium glow" auth surface
/// (signup wizard); default `false` keeps the light app look everywhere else.
class AppSearchableSelect<T> extends StatefulWidget {
  const AppSearchableSelect({
    super.key,
    required this.value,
    required this.label,
    required this.items,
    required this.onChanged,
    this.icon,
    this.searchHint = 'Search...',
    this.dark = false,
    this.showLabel = true,
    this.minTriggerHeight,
    this.compactSubtitle,
    this.menuMinWidth,
    this.autofocusSearch = true,
    this.compactIconBoxed = true,
    this.onClear,
    this.tableHeaderTrigger = false,
    this.tableHeaderLabel,
  });

  final T value;
  final String label;
  final List<AppSearchableItem<T>> items;
  final ValueChanged<T?> onChanged;
  final IconData? icon;
  final String searchHint;
  final bool dark;
  final bool showLabel;
  final double? minTriggerHeight;
  final String? compactSubtitle;
  final double? menuMinWidth;
  final bool autofocusSearch;

  /// Renders the trigger as a plain table-column label plus a funnel icon on
  /// the shared solid table header. The searchable anchored menu is unchanged.
  /// Use this only inside a large-screen data-table header; compact filters
  /// continue to use the shared [FilterFab] sheet.
  final bool tableHeaderTrigger;

  /// Optional atomic column caption. The searchable menu still uses [label]
  /// as its semantic filter name, while the table keeps its original heading.
  final String? tableHeaderLabel;

  /// In the compact (minTriggerHeight) trigger, draw the leading icon inside a
  /// tinted rounded box (true, default — the chunky picker look) or as a plain
  /// inline icon (false — the clean toolbar look that reads as part of the pill).
  final bool compactIconBoxed;

  /// When non-null, a small clear (×) affordance shows in the trigger (before the
  /// chevron) and tapping it runs this WITHOUT opening the menu. Pass it ONLY while a
  /// clearable value is selected — so the × appears exactly when there's something to
  /// reset (e.g. a filter on a real value vs its "All …" default). This replaces the
  /// old separate "Clear" button so applying a filter never shifts the surrounding UI.
  final VoidCallback? onClear;

  @override
  State<AppSearchableSelect<T>> createState() => _AppSearchableSelectState<T>();
}

class _AppSearchableSelectState<T> extends State<AppSearchableSelect<T>> {
  final OverlayPortalController _portal = OverlayPortalController();
  final LayerLink _link = LayerLink();
  final GlobalKey _targetKey = GlobalKey();
  final TextEditingController _search = TextEditingController();
  late final FocusNode _searchFocus = FocusNode(
    onKeyEvent: (_, e) => _onKey(e),
  );
  final ScrollController _scroll = ScrollController();

  bool _open = false;
  int _highlight = 0;

  static const double _maxMenuHeight = 280;
  static const double _rowHeight = 44;

  List<AppSearchableItem<T>> get _filtered {
    final q = _search.text.trim().toLowerCase();
    if (q.isEmpty) return widget.items;
    return widget.items.where((i) => i.searchableText.contains(q)).toList();
  }

  AppSearchableItem<T>? get _selected {
    for (final i in widget.items) {
      if (i.value == widget.value) return i;
    }
    return null;
  }

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _toggle() => _open ? _close() : _openMenu();

  void _openMenu() {
    // Preselect the current value so Enter doesn't silently pick the first row.
    var initial = widget.items.indexWhere((i) => i.value == widget.value);
    if (initial < 0) initial = 0;
    setState(() {
      _open = true;
      _search.clear();
      _highlight = initial;
    });
    _portal.show();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_open) return;
      if (widget.autofocusSearch) _searchFocus.requestFocus();
      _ensureVisible(); // scroll the selected row into view
    });
  }

  void _close() {
    if (!_open) return;
    setState(() => _open = false);
    _portal.hide();
  }

  void _pick(AppSearchableItem<T> item) {
    widget.onChanged(item.value);
    _close();
  }

  /// Handles menu navigation keys. Returns true only for the keys it actually
  /// consumes, so Tab / key-up / unrelated keys keep propagating.
  KeyEventResult _onKey(KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    final list = _filtered;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.escape) {
      _close();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowDown) {
      if (list.isEmpty) return KeyEventResult.handled;
      setState(
        () => _highlight = (_highlight + 1).clamp(0, list.length - 1).toInt(),
      );
      _ensureVisible();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowUp) {
      if (list.isEmpty) return KeyEventResult.handled;
      setState(
        () => _highlight = (_highlight - 1).clamp(0, list.length - 1).toInt(),
      );
      _ensureVisible();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.enter) {
      if (list.isEmpty) return KeyEventResult.ignored;
      _pick(list[_highlight.clamp(0, list.length - 1).toInt()]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _ensureVisible() {
    if (!_scroll.hasClients) return;
    final target = (_highlight * _rowHeight).clamp(
      0.0,
      _scroll.position.maxScrollExtent,
    );
    _scroll.animateTo(
      target,
      duration: const Duration(milliseconds: 120),
      curve: Curves.easeOut,
    );
  }

  @override
  Widget build(BuildContext context) {
    final sel = _selected;
    final trigger = CompositedTransformTarget(
      key: _targetKey,
      link: _link,
      child: OverlayPortal(
        controller: _portal,
        overlayChildBuilder: _buildOverlay,
        child: widget.tableHeaderTrigger
            ? _tableHeaderTrigger()
            : _trigger(sel),
      ),
    );
    if (widget.tableHeaderTrigger) return trigger;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        // Tapping the label (now above the field) opens the menu too — a nicer target.
        if (widget.showLabel)
          GestureDetector(
            onTap: _toggle,
            behavior: HitTestBehavior.opaque,
            child: FieldLabel(widget.label, dark: widget.dark),
          ),
        trigger,
      ],
    );
  }

  Widget _tableHeaderTrigger() {
    final active = widget.onClear != null;
    const inkColor = AppTableColors.headerInk;
    final headerLabel = widget.tableHeaderLabel ?? widget.label;
    return Tooltip(
      message: '${widget.label} filter',
      child: SizedBox(
        height: widget.minTriggerHeight ?? 44,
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

  // ── trigger (matches AppTextField / AppSelect) ─────────────────────────────
  Widget _trigger(AppSearchableItem<T>? sel) {
    final dark = widget.dark;
    final colors = context.colors;
    final clayEnabled = !dark && context.isHrmsClay;
    final clay = context.hrmsClay;
    final clayFocusInk = clay.semanticInk(
      AppColors.primary,
      background: clay.recessed,
    );
    final selectedLabel = sel?.label ?? 'Select ${widget.label}';
    final hasSelection = sel != null;
    final compactTrigger = widget.minTriggerHeight != null;
    final fill = dark
        ? LandingStyle.glassFill
        : (clayEnabled
              ? clay.recessed
              : (compactTrigger ? colors.surface : colors.fieldFill));
    final borderColor = _open
        ? (dark
              ? LandingStyle.glowPurple.withValues(alpha: 0.85)
              : (clayEnabled
                    ? clayFocusInk
                    : AppColors.primary.withValues(alpha: 0.42)))
        : (dark
              ? LandingStyle.glassBorder
              : (clayEnabled ? clay.border : colors.softBorder));
    final iconColor = _open
        ? (dark
              ? LandingStyle.glowPurple
              : (clayEnabled ? clayFocusInk : AppColors.primary))
        : (dark ? LandingStyle.textMuted : colors.fieldIconIdle);
    return AnimatedContainer(
      duration: AppDuration.fieldFocus,
      curve: AppCurve.standard,
      constraints: widget.minTriggerHeight == null
          ? null
          : BoxConstraints(minHeight: widget.minTriggerHeight!),
      decoration: clayEnabled
          ? clay.recessedDecoration(focused: _open, focusColor: clayFocusInk)
          : BoxDecoration(
              color: fill,
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(
                color: borderColor,
                width: dark && _open ? 1.5 : 1,
              ),
              boxShadow: dark || colors.isDark
                  ? null
                  : (_open ? AppShadow.fieldFocus : AppShadow.fieldRest),
            ),
      child: Material(
        color: Colors.transparent,
        // Clip the InkWell ripple + the InputDecorator's (square) fill to the rounded corners —
        // without this the square fill paints OVER the rounded border at the 4 corners (corners
        // look "cut"). Matches the field's md radius so the trigger reads as one clean rounded box.
        clipBehavior: Clip.antiAlias,
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: InkWell(
          onTap: _toggle,
          hoverColor: Colors.transparent,
          focusColor: Colors.transparent,
          highlightColor: Colors.transparent,
          splashColor: Colors.transparent,
          borderRadius: BorderRadius.circular(AppRadius.md),
          child: SizedBox(
            height: widget.minTriggerHeight,
            child: compactTrigger
                ? Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.md,
                    ),
                    child: Row(
                      children: [
                        if (widget.icon != null) ...[
                          if (widget.compactIconBoxed)
                            Container(
                              width: 40,
                              height: 40,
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
                                borderRadius: BorderRadius.circular(
                                  AppRadius.md,
                                ),
                              ),
                              child: Icon(
                                widget.icon,
                                size: 20,
                                color: _open
                                    ? (clayEnabled
                                          ? clayFocusInk
                                          : AppColors.primary)
                                    : colors.fieldIconIdle,
                              ),
                            )
                          else
                            Icon(
                              widget.icon,
                              size: 20,
                              color: _open
                                  ? (clayEnabled
                                        ? clayFocusInk
                                        : AppColors.primary)
                                  : colors.fieldIconIdle,
                            ),
                          SizedBox(
                            width: widget.compactIconBoxed
                                ? AppSpacing.md
                                : AppSpacing.sm,
                          ),
                        ],
                        Expanded(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                selectedLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: hasSelection
                                      ? colors.textPrimary
                                      : colors.hintText,
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              if (widget.compactSubtitle != null) ...[
                                const SizedBox(height: 2),
                                Text(
                                  widget.compactSubtitle!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: colors.textSecondary,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        // Per-field clear (×) — shows only when a value is set, clears
                        // in place (no separate Clear button, so the row never shifts).
                        if (widget.onClear != null)
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: widget.onClear,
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
                                ? (clayEnabled
                                      ? clayFocusInk
                                      : AppColors.primary)
                                : colors.textTertiary,
                          ),
                        ),
                      ],
                    ),
                  )
                : InputDecorator(
                    isFocused: _open,
                    decoration: InputDecoration(
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      disabledBorder: InputBorder.none,
                      // A touch more than the field's own lg so the value text sits comfortably
                      // off the corner (fixed-width filters otherwise hug the left edge).
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: AppSpacing.lg,
                      ),
                      filled: true,
                      fillColor: fill,
                      prefixIcon: widget.icon == null
                          ? null
                          : Icon(widget.icon, size: 20, color: iconColor),
                      suffixIcon: widget.onClear == null
                          ? AnimatedRotation(
                              turns: _open ? 0.5 : 0,
                              duration: AppDuration.menuOpen,
                              child: Icon(
                                Icons.keyboard_arrow_down_rounded,
                                color: dark
                                    ? (_open
                                          ? LandingStyle.glowPurple
                                          : LandingStyle.textMuted)
                                    : (_open
                                          ? (clayEnabled
                                                ? clayFocusInk
                                                : AppColors.primary)
                                          : colors.fieldIconIdle),
                              ),
                            )
                          : Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                // Per-field clear (×) — clears in place, no menu.
                                GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: widget.onClear,
                                  child: Tooltip(
                                    message: 'Clear',
                                    child: Padding(
                                      padding: const EdgeInsets.all(2),
                                      child: Icon(
                                        Icons.close_rounded,
                                        size: 18,
                                        color: dark
                                            ? LandingStyle.textMuted
                                            : colors.textTertiary,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 2),
                                AnimatedRotation(
                                  turns: _open ? 0.5 : 0,
                                  duration: AppDuration.menuOpen,
                                  child: Icon(
                                    Icons.keyboard_arrow_down_rounded,
                                    color: dark
                                        ? (_open
                                              ? LandingStyle.glowPurple
                                              : LandingStyle.textMuted)
                                        : (_open
                                              ? (clayEnabled
                                                    ? clayFocusInk
                                                    : AppColors.primary)
                                              : colors.fieldIconIdle),
                                  ),
                                ),
                              ],
                            ),
                    ),
                    child: Text(
                      selectedLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: hasSelection
                            ? (dark
                                  ? LandingStyle.textPrimary
                                  : colors.textPrimary)
                            : (dark ? LandingStyle.textMuted : colors.hintText),
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  // ── overlay menu ───────────────────────────────────────────────────────────
  Widget _buildOverlay(BuildContext context) {
    final size = _link.leaderSize ?? const Size(280, 52);
    final screenSize = MediaQuery.sizeOf(context);
    final maxOverlayWidth = math.max(
      160.0,
      screenSize.width - (AppSpacing.md * 2),
    );
    final minWidth = widget.menuMinWidth ?? size.width;
    final width = math.min(math.max(size.width, minWidth), maxOverlayWidth);

    // Measure where the trigger sits to decide flip + height clamp.
    final box = _targetKey.currentContext?.findRenderObject() as RenderBox?;
    final screenH = screenSize.height;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    double spaceBelow = screenH, spaceAbove = screenH;
    double horizontalOffset = 0;
    if (box != null && box.hasSize) {
      final topLeft = box.localToGlobal(Offset.zero);
      final fieldTop = topLeft.dy;
      final fieldBottom = topLeft.dy + size.height;
      spaceBelow = screenH - keyboard - fieldBottom - 8;
      spaceAbove = fieldTop - 8;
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
    // Desired menu height ≈ search box (56) + a few rows, capped at _maxMenuHeight.
    const chromeHeight = 64.0;
    const desired = _maxMenuHeight + chromeHeight;
    final openUp = spaceBelow < desired && spaceAbove > spaceBelow;
    final avail = math.max(0.0, openUp ? spaceAbove : spaceBelow);
    final menuMax = math.min(
      _maxMenuHeight,
      math.max(_rowHeight, avail - chromeHeight),
    );

    return Stack(
      children: [
        // Tap-outside barrier.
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
    final dark = widget.dark;
    final colors = context.colors;
    final clayEnabled = !dark && context.isHrmsClay;
    final clay = context.hrmsClay;
    final clayFocusInk = clay.semanticInk(
      AppColors.primary,
      background: clay.recessed,
    );
    final list = _filtered;
    final surface = dark
        ? LandingStyle.surface
        : (clayEnabled ? clay.porcelain : colors.surface);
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
                border: Border.all(
                  color: dark ? LandingStyle.glassBorder : colors.border,
                ),
                boxShadow: dark
                    ? [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.45),
                          blurRadius: 30,
                          offset: const Offset(0, 16),
                        ),
                      ]
                    : (colors.isDark
                          ? const [
                              BoxShadow(
                                color: Color(0x66000000),
                                blurRadius: 26,
                                offset: Offset(0, 14),
                              ),
                            ]
                          : AppShadow.menu),
              ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: 3,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: dark
                      ? LandingStyle.brandGradient
                      : AppGradients.action,
                ),
              ),
            ),
            // Search box.
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
              child: TextField(
                controller: _search,
                focusNode: _searchFocus,
                onChanged: (_) {
                  setState(() => _highlight = 0);
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (!mounted || !_open || !_scroll.hasClients) return;
                    _scroll.jumpTo(0);
                  });
                },
                cursorColor: dark
                    ? LandingStyle.glowPurple
                    : (clayEnabled ? clayFocusInk : null),
                style: TextStyle(
                  color: dark ? LandingStyle.textPrimary : colors.textPrimary,
                  fontSize: 14,
                ),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: widget.searchHint,
                  hintStyle: TextStyle(
                    color: dark ? LandingStyle.textMuted : colors.hintText,
                  ),
                  prefixIcon: Icon(
                    Icons.search,
                    size: 18,
                    color: dark ? LandingStyle.textMuted : colors.fieldIconIdle,
                  ),
                  filled: true,
                  fillColor: dark
                      ? Colors.white.withValues(alpha: 0.04)
                      : (clayEnabled ? clay.recessed : colors.surfaceElevated),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 8,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                    borderSide: BorderSide(
                      color: dark
                          ? LandingStyle.glassBorder
                          : (clayEnabled ? clay.border : colors.border),
                    ),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                    borderSide: BorderSide(
                      color: dark
                          ? LandingStyle.glassBorder
                          : (clayEnabled ? clay.border : colors.border),
                    ),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                    borderSide: BorderSide(
                      color: dark
                          ? LandingStyle.glowPurple
                          : (clayEnabled ? clayFocusInk : AppColors.primary),
                      width: 1.5,
                    ),
                  ),
                ),
              ),
            ),
            if (list.isEmpty)
              Padding(
                padding: const EdgeInsets.all(AppSpacing.lg),
                child: Text(
                  'No matches',
                  style: TextStyle(
                    color: dark
                        ? LandingStyle.textSecondary
                        : colors.textSecondary,
                    fontSize: 13,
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
                    itemBuilder: (context, i) => _row(list[i], i),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _row(AppSearchableItem<T> item, int i) {
    final dark = widget.dark;
    final colors = context.colors;
    final clayEnabled = !dark && context.isHrmsClay;
    final clay = context.hrmsClay;
    final isSelected = item.value == widget.value;
    final isHighlight = i == _highlight;
    final accent = dark ? LandingStyle.glowPurple : AppColors.primary;
    final selectedSurface = clayEnabled
        ? clay.semanticSurface(accent, strong: true)
        : accent.withValues(alpha: dark ? 0.18 : 0.10);
    final selectedInk = clayEnabled
        ? clay.semanticInk(accent, background: selectedSurface)
        : accent;
    return InkWell(
      onTap: () => _pick(item),
      child: Container(
        key: item.key,
        height: _rowHeight,
        margin: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: isSelected
              ? selectedSurface
              : (isHighlight
                    ? (dark
                          ? Colors.white.withValues(alpha: 0.06)
                          : (clayEnabled ? clay.recessed : colors.surfaceMuted))
                    : Colors.transparent),
          borderRadius: BorderRadius.circular(AppRadius.sm),
          border: isSelected
              ? Border.all(
                  color: clayEnabled
                      ? clay.semanticBorder(accent)
                      : accent.withValues(alpha: dark ? 0.34 : 0.20),
                )
              : null,
        ),
        child: Row(
          children: [
            if (item.icon != null || item.leading != null) ...[
              IconTheme(
                data: IconThemeData(
                  size: 18,
                  color: isSelected
                      ? selectedInk
                      : (dark ? LandingStyle.textMuted : colors.textSecondary),
                ),
                child: item.leading ?? Icon(item.icon, size: 18),
              ),
              const SizedBox(width: AppSpacing.sm),
            ],
            Expanded(
              child: Text(
                item.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: isSelected
                      ? selectedInk
                      : (dark ? LandingStyle.textPrimary : colors.textPrimary),
                  fontSize: 14.5,
                  fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ),
            if (isSelected)
              Container(
                width: 22,
                height: 22,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: clayEnabled
                      ? selectedSurface
                      : accent.withValues(alpha: dark ? 0.18 : 0.12),
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                ),
                child: Icon(Icons.check_rounded, size: 16, color: selectedInk),
              ),
          ],
        ),
      ),
    );
  }
}
