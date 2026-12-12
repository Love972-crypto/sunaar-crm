import 'package:flutter/material.dart';

import 'app_searchable_select.dart';
import 'filter_bar.dart';

/// Shared single-value filter trigger for an operational data-table column.
///
/// Desktop tables place this directly in the matching [DataColumn]. Compact
/// callers reuse the exact same [FilterSpec] list in one [FilterFab], which
/// keeps field count, option labels, active values, and callbacks in lockstep.
class AppTableHeaderFilter extends StatelessWidget {
  const AppTableHeaderFilter({
    super.key,
    required this.filter,
    this.headerLabel,
    this.height = 44,
    this.menuMinWidth = 296,
  });

  final FilterSpec filter;
  final String? headerLabel;
  final double height;
  final double menuMinWidth;

  @override
  Widget build(BuildContext context) => AppSearchableSelect<String?>(
    value: filter.value,
    label: filter.label,
    showLabel: false,
    icon: filter.icon,
    searchHint: 'Search',
    minTriggerHeight: height,
    menuMinWidth: menuMinWidth,
    tableHeaderTrigger: true,
    tableHeaderLabel: headerLabel,
    items: [
      if (filter.clearable) AppSearchableItem(null, filter.allLabel),
      ...filter.options,
    ],
    onChanged: filter.onChanged,
    onClear: filter.isActive ? () => filter.onChanged(null) : null,
  );
}

/// Preserves the [DataColumn]'s layout behavior while replacing only its
/// visible label with the shared searchable table-header filter trigger.
/// User-facing sorting is not a data-table affordance, so [DataColumn.onSort]
/// is intentionally not carried over.
DataColumn appTableFilteredColumn(DataColumn column, FilterSpec filter) =>
    DataColumn(
      label: AppTableHeaderFilter(
        filter: filter,
        headerLabel: column.label is Text
            ? (column.label as Text).data
            : filter.label,
      ),
      columnWidth: column.columnWidth,
      tooltip: column.tooltip,
      numeric: column.numeric,
      headingRowAlignment: column.headingRowAlignment,
    );
