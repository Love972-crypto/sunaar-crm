import 'package:flutter/material.dart';

import '../core/hrms_clay.dart';
import '../core/theme.dart';
import 'app_button.dart';
import 'app_table_pagination_footer.dart';
import 'app_table_header_filter.dart';
import 'app_table_styles.dart';
import 'brand_loading_view.dart';
import 'empty_state.dart';
import 'filter_bar.dart';
import 'paged_list_view.dart';

/// Shared server-paged data-table shell for authenticated large-screen lists.
///
/// Search, filters, date controls and export are supplied through
/// [controlBand] and remain attached to the same raised shell as the atomic
/// column grid and pagination footer. Compact callers must render their card
/// list instead; this widget intentionally owns only the >=1024 table mode.
///
/// Canonical geometry mirrors the Organisation overview "Today logins" table:
/// 54px solid brand header with 10.5px uppercase white labels, roomy uniform
/// 74px rows, attached `Total pages | Records` footer, and the shared Lottie
/// "No Data" empty state. Data tables never expose user-facing sorting.
class AppPagedDataTable<T> extends StatefulWidget {
  const AppPagedDataTable({
    super.key,
    required this.fetch,
    required this.columns,
    required this.cellsBuilder,
    this.emptyBuilder,
    this.controlBand,
    this.columnFilters = const {},
    this.refreshKey,
    this.controller,
    this.onTotalChanged,
    this.pageSize = 50,
    this.minTableWidth = 960,
    this.dataRowMinHeight = 74,
    this.dataRowMaxHeight = 74,
    this.loadErrorMessage = 'Could not load this page. Please retry.',
    this.errorBuilder,
    this.naturalHeight = false,
    this.padding = const EdgeInsets.fromLTRB(
      AppSpacing.xl,
      0,
      AppSpacing.xl,
      AppSpacing.xl,
    ),
  });

  final PagedFetcher<T> fetch;
  final List<DataColumn> columns;
  final List<DataCell> Function(BuildContext context, T item, int index)
  cellsBuilder;

  /// Optional page-specific empty view (contextual titles + create/clear
  /// actions). When omitted the shared animated no-data state renders.
  final WidgetBuilder? emptyBuilder;
  final Widget? controlBand;
  final Map<int, FilterSpec> columnFilters;
  final Object? refreshKey;
  final PagedListController? controller;
  final ValueChanged<int>? onTotalChanged;
  final int pageSize;
  final double minTableWidth;
  final double dataRowMinHeight;
  final double dataRowMaxHeight;
  final String loadErrorMessage;
  final PagedErrorBuilder? errorBuilder;

  /// Lets bounded, in-memory registries shrink to their current page instead
  /// of painting a tall empty table body. Server-paged operational tables keep
  /// the default bounded-height behavior and own their internal vertical scroll.
  final bool naturalHeight;

  /// Outer page gutter owned by the table shell. Pass [EdgeInsets.zero] only
  /// when the parent workspace already supplies the canonical 16/24px inset;
  /// this prevents nested operational workspaces from doubling their gutters.
  final EdgeInsetsGeometry padding;

  @override
  State<AppPagedDataTable<T>> createState() => _AppPagedDataTableState<T>();
}

class _AppPagedDataTableState<T> extends State<AppPagedDataTable<T>> {
  List<T> _items = const [];
  int _page = 1;
  int _total = 0;
  int _requestSequence = 0;
  bool _loading = true;
  Object? _error;
  // Shared by the sideways Scrollbar and the row viewport — a bar cannot show a thumb without it.
  final ScrollController _hScroll = ScrollController();
  int? _failedPage;
  bool _hasCompletedRequest = false;

  int get _pageCount => _total == 0
      ? 1
      : ((_total + widget.pageSize - 1) / widget.pageSize).floor();

  @override
  void initState() {
    super.initState();
    widget.controller?.addListener(_refresh);
    _load(1);
  }

  @override
  void didUpdateWidget(covariant AppPagedDataTable<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?.removeListener(_refresh);
      widget.controller?.addListener(_refresh);
    }
    if (oldWidget.refreshKey != widget.refreshKey ||
        oldWidget.pageSize != widget.pageSize) {
      _load(1, clearItems: true);
    }
  }

  @override
  void dispose() {
    widget.controller?.removeListener(_refresh);
    _hScroll.dispose();
    super.dispose();
  }

  void _refresh() => _load(_page);

  Future<void> _load(int requestedPage, {bool clearItems = false}) async {
    final requestId = ++_requestSequence;
    setState(() {
      _loading = true;
      _error = null;
      _failedPage = null;
      if (clearItems) {
        _items = const [];
        _page = 1;
        _total = 0;
      }
    });
    try {
      final result = await widget.fetch(requestedPage, widget.pageSize);
      if (!mounted || requestId != _requestSequence) return;
      final resultPageCount = result.total == 0
          ? 1
          : ((result.total + widget.pageSize - 1) / widget.pageSize).floor();
      if (requestedPage > resultPageCount) {
        await _load(resultPageCount);
        return;
      }
      setState(() {
        _items = result.items;
        _total = result.total;
        _page = requestedPage;
        _loading = false;
        _hasCompletedRequest = true;
      });
      widget.onTotalChanged?.call(_total);
    } catch (error) {
      if (!mounted || requestId != _requestSequence) return;
      setState(() {
        _loading = false;
        _error = error;
        _failedPage = requestedPage;
        _hasCompletedRequest = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: widget.padding,
      child: DecoratedBox(
        decoration: context.isHrmsClay
            ? context.hrmsClay.raisedDecoration()
            : BoxDecoration(
                color: context.colors.surface,
                borderRadius: BorderRadius.circular(AppRadius.lg),
                border: Border.all(color: context.colors.border),
                boxShadow: AppShadow.cardRest,
              ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppRadius.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.controlBand != null)
                _AttachedControlBand(
                  hideInlineFilters: widget.columnFilters.isNotEmpty,
                  child: widget.controlBand!,
                ),
              if (_error != null && _items.isNotEmpty)
                _RetainedRowsError(
                  message: widget.loadErrorMessage,
                  onRetry: () => _load(_failedPage ?? _page),
                ),
              if (widget.naturalHeight)
                _naturalHeightContent(context)
              else
                Expanded(child: _content(context)),
              if (_hasCompletedRequest &&
                  (_error == null || _items.isNotEmpty) &&
                  (!_loading || _items.isNotEmpty))
                AppTablePaginationFooter(
                  page: _page,
                  pageCount: _pageCount,
                  totalRecords: _total,
                  onPageChanged: _load,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _naturalHeightContent(BuildContext context) {
    if (_loading && _items.isEmpty) {
      return const SizedBox(height: 220, child: BrandLoadingView());
    }
    if (_error != null || _items.isEmpty) {
      return _content(context);
    }
    return _content(context);
  }

  Widget _content(BuildContext context) {
    if (_loading && _items.isEmpty) {
      return _stateWithFilterHeader(context, const BrandLoadingView());
    }
    if (_error != null) {
      if (_items.isNotEmpty) {
        final table = _dataTable(context, includeRows: true);
        return widget.naturalHeight
            ? table
            : SingleChildScrollView(child: table);
      }
      void retry() => _load(_failedPage ?? _page);
      return _stateWithFilterHeader(
        context,
        Center(
          child:
              widget.errorBuilder?.call(context, _error!, retry) ??
              EmptyState(
                embedded: true,
                icon: Icons.cloud_off_rounded,
                title: 'Something went wrong',
                message: widget.loadErrorMessage,
                actionLabel: 'Retry',
                onAction: retry,
              ),
        ),
      );
    }
    if (_items.isEmpty) {
      return _stateWithFilterHeader(
        context,
        widget.emptyBuilder?.call(context) ??
            const EmptyState(
              embedded: true,
              title: 'No records found',
              message: 'There is nothing to show here yet.',
            ),
      );
    }

    final table = _dataTable(context, includeRows: true);
    return widget.naturalHeight ? table : SingleChildScrollView(child: table);
  }

  /// Column filters remain reachable even when a filtered request is loading,
  /// empty, or failed. Without this header-only grid the attached toolbar has
  /// already suppressed its duplicate selects, leaving no desktop reset path.
  Widget _stateWithFilterHeader(BuildContext context, Widget state) {
    if (widget.columnFilters.isEmpty) return state;
    final header = _dataTable(context, includeRows: false);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header,
        if (widget.naturalHeight)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
            child: state,
          )
        else
          Expanded(child: state),
      ],
    );
  }

  Widget _dataTable(BuildContext context, {required bool includeRows}) {
    final colors = context.colors;
    return LayoutBuilder(
      builder: (context, constraints) {
        final tableWidth = constraints.maxWidth > widget.minTableWidth
            ? constraints.maxWidth
            : widget.minTableWidth;
        // The sideways bar stays visible whenever the columns are wider than the screen — otherwise
        // nothing tells the user there are more columns to the right. It only renders when the row
        // actually overflows (tableWidth > available), so a table that fits keeps a clean edge.
        final overflows = tableWidth > constraints.maxWidth;
        return Scrollbar(
          controller: _hScroll,
          thumbVisibility: overflows,
          trackVisibility: overflows,
          scrollbarOrientation: ScrollbarOrientation.bottom,
          child: SingleChildScrollView(
          controller: _hScroll,
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.only(bottom: overflows ? 10 : 0),
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: tableWidth),
            child: DataTable(
              headingRowHeight: 54,
              dataRowMinHeight: widget.dataRowMinHeight,
              dataRowMaxHeight: widget.dataRowMaxHeight,
              horizontalMargin: AppSpacing.lg,
              columnSpacing: AppSpacing.xl,
              dividerThickness: 0,
              headingRowColor: WidgetStatePropertyAll(
                AppTableColors.header(colors),
              ),
              headingTextStyle: const TextStyle(
                color: AppTableColors.headerInk,
                fontSize: 10.5,
                fontWeight: FontWeight.w800,
                letterSpacing: 0,
              ),
              columns: _resolvedColumns(),
              rows: includeRows
                  ? [
                      for (var index = 0; index < _items.length; index++)
                        DataRow(
                          color: WidgetStateProperty.resolveWith((states) {
                            if (states.contains(WidgetState.hovered)) {
                              return AppTableColors.hover(colors);
                            }
                            return AppTableColors.row(colors, index);
                          }),
                          cells: widget.cellsBuilder(
                            context,
                            _items[index],
                            index,
                          ),
                        ),
                    ]
                  : const [],
            ),
          ),
          ),
        );
      },
    );
  }

  List<DataColumn> _resolvedColumns() => [
    for (var index = 0; index < widget.columns.length; index++)
      if (widget.columnFilters[index] case final filter?)
        appTableFilteredColumn(widget.columns[index], filter)
      else
        _plainColumn(widget.columns[index]),
  ];

  /// Plain (unfiltered) column captions render UPPERCASE so they match the
  /// shared table-header filter triggers sitting in the same heading row.
  /// User-facing sorting is not a data-table affordance, so [DataColumn.onSort]
  /// is intentionally dropped here.
  DataColumn _plainColumn(DataColumn column) {
    final label = column.label;
    return DataColumn(
      label: label is Text && label.data != null
          ? Text(
              label.data!.toUpperCase(),
              maxLines: 1,
              overflow: label.overflow ?? TextOverflow.ellipsis,
            )
          : label,
      columnWidth: column.columnWidth,
      tooltip: column.tooltip,
      numeric: column.numeric,
      headingRowAlignment: column.headingRowAlignment,
    );
  }
}

class _AttachedControlBand extends StatelessWidget {
  const _AttachedControlBand({
    required this.child,
    required this.hideInlineFilters,
  });

  final Widget child;
  final bool hideInlineFilters;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: context.isHrmsClay
            ? context.hrmsClay.porcelain
            : context.colors.surface,
        border: Border(bottom: BorderSide(color: context.colors.softBorder)),
      ),
      child: AppTableControlBandScope(
        hideInlineFilters: hideInlineFilters,
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: child,
        ),
      ),
    );
  }
}

class _RetainedRowsError extends StatelessWidget {
  const _RetainedRowsError({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: AppColors.error.withValues(
          alpha: context.colors.isDark ? 0.14 : 0.06,
        ),
        border: Border(
          bottom: BorderSide(color: AppColors.error.withValues(alpha: 0.20)),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.sm,
        ),
        child: Row(
          children: [
            const Icon(
              Icons.cloud_off_outlined,
              size: 18,
              color: AppColors.error,
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Text(
                message,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: AppColors.error,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            AppButton(
              label: 'Retry',
              icon: Icons.refresh_rounded,
              variant: AppButtonVariant.secondary,
              keepLabelOnMobile: true,
              onPressed: onRetry,
            ),
          ],
        ),
      ),
    );
  }
}
