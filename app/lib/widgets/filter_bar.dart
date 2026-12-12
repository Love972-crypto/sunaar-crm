import 'package:flutter/material.dart';

import '../core/hrms_clay.dart';
import '../core/responsive.dart';
import '../core/theme.dart';
import 'app_button.dart';
import 'app_searchable_select.dart';

/// One searchable filter in a [FilterBar] / [FilterFab].
class FilterSpec {
  const FilterSpec({
    required this.label,
    required this.allLabel,
    required this.value,
    required this.options,
    required this.onChanged,
    this.icon,
    this.clearable = true,
  });

  /// Field label, e.g. "Branch".
  final String label;

  /// The "no filter" option label, e.g. "All branches".
  final String allLabel;

  final String? value;
  final List<AppSearchableItem<String?>> options;
  final ValueChanged<String?> onChanged;
  final IconData? icon;
  final bool clearable;

  bool get isActive => clearable && value != null;
}

/// Opens the shared filter sheet (a bottom sheet of full-width searchable
/// selects). Used by both the mobile [FilterBar] trigger and the [FilterFab].
void showFilterSheet(
  BuildContext context, {
  required List<FilterSpec> filters,
  VoidCallback? onClearAll,
}) {
  final clayEnabled = context.isHrmsClay;
  final hostView = View.of(context);
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: clayEnabled ? Colors.transparent : context.colors.surface,
    elevation: clayEnabled ? 0 : null,
    barrierColor: AppColors.scrim,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.lg)),
    ),
    builder: (sheetCtx) => _FilterSheet(
      filters: filters,
      onClearAll: onClearAll,
      hostKeyboardInset: () =>
          hostView.viewInsets.bottom / hostView.devicePixelRatio,
    ),
  );
}

/// Keyboard-safe filter surface shared by every compact list/report screen.
/// The controls scroll while the title and primary action remain visible.
class _FilterSheet extends StatefulWidget {
  const _FilterSheet({
    required this.filters,
    required this.hostKeyboardInset,
    this.onClearAll,
  });

  final List<FilterSpec> filters;
  final double Function() hostKeyboardInset;
  final VoidCallback? onClearAll;

  @override
  State<_FilterSheet> createState() => _FilterSheetState();
}

class _FilterSheetState extends State<_FilterSheet>
    with WidgetsBindingObserver {
  /// The sheet captures its [FilterSpec] list when opened, but the specs'
  /// values are final and the host page rebuilds NEW specs on setState that
  /// this modal never receives. Selections made inside the open sheet are
  /// therefore mirrored here so the user immediately sees what they picked
  /// (value, in-field ✕, Clear all) without closing and reopening.
  final Map<int, String?> _liveValues = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeMetrics() {
    if (mounted) setState(() {});
  }

  void _refreshAfter(VoidCallback change) {
    change();
    if (mounted) setState(() {});
  }

  String? _valueOf(int index) => _liveValues.containsKey(index)
      ? _liveValues[index]
      : widget.filters[index].value;

  bool _isActive(int index) =>
      widget.filters[index].clearable && _valueOf(index) != null;

  void _select(int index, String? value) {
    _refreshAfter(() {
      _liveValues[index] = value;
      widget.filters[index].onChanged(value);
    });
  }

  void _clearAll() {
    _refreshAfter(() {
      for (var i = 0; i < widget.filters.length; i++) {
        if (widget.filters[i].clearable) _liveValues[i] = null;
      }
      widget.onClearAll!();
    });
  }

  @override
  Widget build(BuildContext context) =>
      SafeArea(top: false, child: Builder(builder: _buildKeyboardAware));

  Widget _buildKeyboardAware(BuildContext context) {
    final media = MediaQuery.of(context);
    // Some modal routes remove viewInsets from their local MediaQuery. Read the
    // root View as a fallback so the pinned action still clears a real IME.
    final rawViewInset = widget.hostKeyboardInset();
    final keyboardInset = media.viewInsets.bottom > rawViewInset
        ? media.viewInsets.bottom
        : rawViewInset;
    final maxHeight = (media.size.height - keyboardInset - media.padding.top)
        .clamp(240.0, media.size.height * 0.9)
        .toDouble();

    return TweenAnimationBuilder<double>(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
      tween: Tween<double>(end: keyboardInset),
      builder: (context, inset, child) =>
          Transform.translate(offset: Offset(0, -inset), child: child),
      child: DecoratedBox(
        decoration: context.isHrmsClay
            ? context.hrmsClay.raisedDecoration()
            : BoxDecoration(color: context.colors.surface),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.md,
              AppSpacing.lg,
              AppSpacing.md,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: context.colors.border,
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Filters',
                        style: TextStyle(
                          fontSize: context.sectionTitleSize,
                          fontWeight: FontWeight.w800,
                          color: context.colors.textPrimary,
                        ),
                      ),
                    ),
                    if (widget.onClearAll != null)
                      TextButton(
                        onPressed: _clearAll,
                        child: const Text('Clear all'),
                      ),
                  ],
                ),
                const SizedBox(height: AppSpacing.sm),
                Flexible(
                  child: SingleChildScrollView(
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (
                          var index = 0;
                          index < widget.filters.length;
                          index++
                        )
                          Padding(
                            padding: const EdgeInsets.only(
                              bottom: AppSpacing.md,
                            ),
                            child: AppSearchableSelect<String?>(
                              value: _valueOf(index),
                              label: widget.filters[index].label,
                              icon: widget.filters[index].icon,
                              items: [
                                if (widget.filters[index].clearable)
                                  AppSearchableItem(
                                    null,
                                    widget.filters[index].allLabel,
                                  ),
                                ...widget.filters[index].options,
                              ],
                              onChanged: (value) => _select(index, value),
                              onClear: _isActive(index)
                                  ? () => _select(index, null)
                                  : null,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                AppButton(
                  label: 'Done',
                  fullWidth: true,
                  keepLabelOnMobile: true,
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A small accent badge showing the active-filter count, for the FAB / triggers.
Widget _countBadge(BuildContext context, int n) {
  if (n <= 0) return const SizedBox.shrink();
  return Positioned(
    right: -4,
    top: -4,
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      constraints: const BoxConstraints(minWidth: 16, minHeight: 16),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: AppColors.error,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(color: context.colors.surface, width: 1.5),
      ),
      child: Text(
        '$n',
        style: const TextStyle(
          color: Colors.white,
          fontSize: 9.5,
          fontWeight: FontWeight.w700,
          height: 1,
        ),
      ),
    ),
  );
}

/// A floating filter button (use as a mobile `floatingActionButton`). Tapping it
/// opens the filter sheet — so the dropdowns don't stack inline and eat the
/// screen. Shows a badge with the active-filter count.
class FilterFab extends StatelessWidget {
  const FilterFab({
    super.key,
    required this.filters,
    this.onClearAll,
    this.heroTag = 'filter-fab',
    this.compactOnly = true,
    this.tooltip = 'Filters',
  }) : onPressed = null,
       activeCount = null;

  /// Shared floating filter owner for pages whose existing filter sheet carries
  /// non-select controls (for example a date range or a boolean assignment
  /// toggle) that cannot be represented honestly as [FilterSpec]s.
  const FilterFab.custom({
    super.key,
    required this.onPressed,
    this.activeCount = 0,
    this.heroTag = 'filter-fab',
    this.compactOnly = true,
    this.tooltip = 'Filters',
  }) : filters = const [],
       onClearAll = null;

  final List<FilterSpec> filters;
  final VoidCallback? onClearAll;
  final Object heroTag;
  final VoidCallback? onPressed;
  final int? activeCount;
  final String tooltip;

  /// Normal filter FABs belong to the card/expandable data mode below the
  /// 1024px table breakpoint. This intentionally includes 901â€“1023px desktop-
  /// rail windows: they still render cards, so the complete filter set must not
  /// disappear merely because the navigation already switched to a rail.
  /// Set this false only for a deliberately non-responsive preview host.
  final bool compactOnly;

  @override
  Widget build(BuildContext context) {
    if (compactOnly && context.useDataTable) return const SizedBox.shrink();
    final n = activeCount ?? filters.where((f) => f.isActive).length;
    final clayEnabled = context.isHrmsClay;
    final button = FloatingActionButton(
      heroTag: heroTag,
      tooltip: tooltip,
      backgroundColor: AppColors.primary,
      foregroundColor: Colors.white,
      elevation: clayEnabled ? 0 : null,
      focusElevation: clayEnabled ? 0 : null,
      hoverElevation: clayEnabled ? 0 : null,
      highlightElevation: clayEnabled ? 0 : null,
      onPressed:
          onPressed ??
          () => showFilterSheet(
            context,
            filters: filters,
            onClearAll: onClearAll,
          ),
      child: Stack(
        clipBehavior: Clip.none,
        children: [const Icon(Icons.tune_rounded), _countBadge(context, n)],
      ),
    );
    return clayEnabled
        ? DecoratedBox(
            decoration: context.hrmsClay.raisedDecoration(
              accent: AppColors.primary,
              compact: true,
              radius: AppRadius.pill,
            ),
            child: button,
          )
        : button;
  }
}

/// A responsive filter row: inline searchable dropdowns on a wide screen; on a
/// phone a single "Filters (N)" button that opens the same sheet (so four
/// dropdowns don't stack into a giant header). Prefer a [FilterFab] on mobile
/// list pages where a floating button reads cleaner; use this inline variant on
/// desktop or where a FAB doesn't fit. Always uses [AppSearchableSelect].
class FilterBar extends StatelessWidget {
  const FilterBar({
    super.key,
    required this.filters,
    this.onClearAll,
    this.trailing,
    this.fieldWidth = 188,
  });

  final List<FilterSpec> filters;
  final VoidCallback? onClearAll;
  final List<Widget>? trailing;
  final double fieldWidth;

  int get _activeCount => filters.where((f) => f.isActive).length;

  @override
  Widget build(BuildContext context) {
    if (context.isCompact) return _compact(context);
    return Wrap(
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.sm,
      crossAxisAlignment: WrapCrossAlignment.end,
      children: [
        for (final f in filters)
          SizedBox(width: fieldWidth, child: _dropdown(f)),
        ...?trailing,
      ],
    );
  }

  Widget _dropdown(FilterSpec f) => AppSearchableSelect<String?>(
    value: f.value,
    label: f.label,
    icon: f.icon,
    items: [if (f.clearable) AppSearchableItem(null, f.allLabel), ...f.options],
    onChanged: f.onChanged,
    // In-field × resets to "All …" (replaces the old separate Clear button).
    onClear: f.isActive ? () => f.onChanged(null) : null,
  );

  Widget _compact(BuildContext context) {
    final n = _activeCount;
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final activeInk = clayEnabled
        ? clay.semanticInk(AppColors.primary, background: clay.recessed)
        : AppColors.primary;
    return Row(
      children: [
        Expanded(
          child: Container(
            decoration: clayEnabled
                ? clay.recessedDecoration(focused: n > 0, focusColor: activeInk)
                : null,
            child: OutlinedButton.icon(
              onPressed: () => showFilterSheet(
                context,
                filters: filters,
                onClearAll: onClearAll,
              ),
              icon: const Icon(Icons.tune_rounded, size: 18),
              label: Text(n > 0 ? 'Filters · $n' : 'Filters'),
              style: OutlinedButton.styleFrom(
                foregroundColor: n > 0
                    ? activeInk
                    : context.colors.textSecondary,
                backgroundColor: clayEnabled ? Colors.transparent : null,
                side: clayEnabled
                    ? BorderSide.none
                    : BorderSide(
                        color: n > 0
                            ? AppColors.primary
                            : context.colors.border,
                      ),
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: 14,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
              ),
            ),
          ),
        ),
        if (trailing != null)
          for (final w in trailing!) ...[
            const SizedBox(width: AppSpacing.sm),
            w,
          ],
      ],
    );
  }
}
