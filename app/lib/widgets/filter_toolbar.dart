import 'package:flutter/material.dart';

import '../core/hrms_clay.dart';
import '../core/responsive.dart';
import '../core/theme.dart';
import 'app_search_field.dart';
import 'app_searchable_select.dart';
import 'app_table_styles.dart';
import 'filter_bar.dart' show FilterFab, FilterSpec, showFilterSheet;

/// The ONE standard "search + filters + actions" toolbar row for authenticated
/// list/report pages. Goals (Vipin, 2026-06-22):
///  • search box + filter dropdowns + action buttons live on ONE row at the SAME
///    height ([fieldHeight]) — never a search on a separate row at a different
///    height, never mismatched pill heights.
///  • RESPONSIVE per page: on a wide window it's a single row (search flexes, the
///    filter/action cluster is right-aligned and wraps INSIDE a bounded box so it
///    can never overflow — the same Expanded + ConstrainedBox(Wrap) idiom as
///    [PageHeaderRow]); on a compact window (≤900, mobile nav) the dropdowns
///    collapse behind a single "Filters · N" button (they never stack inline) and
///    the search keeps the rest of the row.
///  • NO layout shift ("gichmich phir theek"): every field is a FIXED width, so
///    async-loaded options never re-measure the row, and the layout is driven by
///    [LayoutBuilder] constraints (stable from the first frame) — not by a
///    MediaQuery value that only settles after layout.
///
/// Pass only what a page has — [search], [filters] and [actions] are all
/// optional, so the same widget serves a search-only page, a filters-only page,
/// or the full trio.
class FilterToolbar extends StatelessWidget {
  const FilterToolbar({
    super.key,
    this.searchController,
    this.searchHint = 'Search',
    this.onSearchChanged,
    this.filters = const [],
    this.onClearAll,
    this.actions = const [],
    this.externalCompactFilterTrigger = false,
    this.fieldHeight = 44,
    this.fieldWidth = 200,
    this.searchMinWidth = 200,
  });

  /// Search box: provide a controller and/or an onChanged to show it. Omit both
  /// to render a filters/actions-only toolbar.
  final TextEditingController? searchController;
  final String searchHint;
  final ValueChanged<String>? onSearchChanged;

  /// Searchable filter dropdowns. On compact these collapse into a Filters sheet.
  final List<FilterSpec> filters;
  final VoidCallback? onClearAll;

  /// Trailing action buttons (Export / Add / …). Kept at [fieldHeight] so they
  /// line up with the search box and dropdowns.
  final List<Widget> actions;

  /// The page supplies these filters through an external compact [FilterFab].
  /// Wide layouts still render the searchable dropdowns inline; compact layouts
  /// suppress the toolbar's second trigger so there is exactly one way to open
  /// the same filter sheet.
  final bool externalCompactFilterTrigger;

  final double fieldHeight;
  final double fieldWidth;
  final double searchMinWidth;

  bool get _hasSearch => searchController != null || onSearchChanged != null;
  int get _activeCount => filters.where((f) => f.isActive).length;

  @override
  Widget build(BuildContext context) {
    final compactFilterLayout =
        context.isCompact ||
        (externalCompactFilterTrigger && context.useCompactDataFilters);
    if (compactFilterLayout) return _compact(context);

    final visibleFilters = AppTableControlBandScope.hideInlineFiltersOf(context)
        ? const <FilterSpec>[]
        : filters;

    // The right-aligned cluster: fixed-width dropdowns + clear + actions. The
    // dropdowns self-size to [fieldHeight] (via _dropdown's border-compensated
    // minTriggerHeight); clear/actions keep their natural height, centre-aligned.
    final cluster = <Widget>[
      for (final f in visibleFilters)
        SizedBox(width: fieldWidth, child: _dropdown(f)),
      ...actions,
    ];

    if (!_hasSearch) {
      // Filters/actions only — right-aligned Wrap that degrades gracefully.
      return Align(
        alignment: Alignment.centerRight,
        child: Wrap(
          alignment: WrapAlignment.end,
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: cluster,
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, c) {
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: _searchBox()),
            if (cluster.isNotEmpty) ...[
              const SizedBox(width: AppSpacing.sm),
              // Cap the cluster so the search box always keeps ≥ a third of the row;
              // the Wrap absorbs any overflow by flowing to a second line instead.
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: c.maxWidth * 0.66),
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.sm,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: cluster,
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _compact(BuildContext context) {
    final n = _activeCount;
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final activeInk = clayEnabled
        ? clay.semanticInk(AppColors.primary, background: clay.recessed)
        : AppColors.primary;
    final Widget? standardFiltersBtn =
        filters.isEmpty || externalCompactFilterTrigger
        ? null
        : SizedBox(
            height: fieldHeight,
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
                side: BorderSide(
                  color: clayEnabled
                      ? Colors.transparent
                      : (n > 0 ? AppColors.primary : context.colors.border),
                ),
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
              ),
            ),
          );
    final Widget? filtersBtn = standardFiltersBtn == null
        ? null
        : (clayEnabled
              ? DecoratedBox(
                  decoration: clay.recessedDecoration(
                    focused: n > 0,
                    focusColor: activeInk,
                  ),
                  child: standardFiltersBtn,
                )
              : standardFiltersBtn);

    final searchRow = <Widget>[
      if (_hasSearch) ...[
        Expanded(child: _searchBox()),
        if (filtersBtn != null) const SizedBox(width: AppSpacing.sm),
      ],
      ?filtersBtn,
    ];

    // Actions (date range / download / …) get their own right-aligned wrapping
    // line on compact — a phone-width row can NEVER fit search + Filters + a
    // data-labelled date button + export inline (zero-overflow, mobile filter
    // density). The Wrap flows to extra lines instead of
    // clipping, and each AppButton keeps its own icon-only/label rules.
    final Widget? actionsWrap = actions.isEmpty
        ? null
        : Align(
            alignment: Alignment.centerRight,
            child: Wrap(
              alignment: WrapAlignment.end,
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: actions,
            ),
          );

    if (searchRow.isEmpty) return actionsWrap ?? const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(children: searchRow),
        if (actionsWrap != null) ...[
          const SizedBox(height: AppSpacing.sm),
          actionsWrap,
        ],
      ],
    );
  }

  // The compact trigger draws a 1px border that insets its content, so it renders
  // 2px TALLER than minTriggerHeight — subtract 2 so the dropdown's OUTER height
  // lands exactly on [fieldHeight], flush with the search box. A PLAIN inline icon
  // (compactIconBoxed:false) reads as part of the pill and frees room for the label.
  Widget _dropdown(FilterSpec f) => AppSearchableSelect<String?>(
    value: f.value,
    label: f.label,
    showLabel: false,
    icon: f.icon,
    compactIconBoxed: false,
    minTriggerHeight: fieldHeight - 2,
    menuMinWidth: 240,
    items: [if (f.clearable) AppSearchableItem(null, f.allLabel), ...f.options],
    onChanged: f.onChanged,
    // The in-field × (shown only while a real value is set) resets this filter to
    // its "All …" default — replaces the old separate Clear button.
    onClear: f.isActive ? () => f.onChanged(null) : null,
  );

  /// Shared focus-aware search field. [AppSearchField] owns the one visible
  /// perimeter and keeps its nested editable borderless in every theme/state.
  Widget _searchBox() => AppSearchField(
    controller: searchController,
    hintText: searchHint,
    onChanged: onSearchChanged,
    height: fieldHeight,
  );
}
