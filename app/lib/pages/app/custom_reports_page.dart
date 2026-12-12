import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/date_format.dart';
import '../../core/report_export.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../services/saved_report_api.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_table_pagination_footer.dart';
import '../../widgets/app_table_styles.dart';
import '../../widgets/app_text_field.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/report_export_button.dart';
import 'app_shell.dart';

/// The page's scroll view. Keyed so a test can prove it spends nothing of its
/// own: every page-level inset now lives on the two keyed blocks inside it.
const Key customReportsScrollKey = ValueKey<String>('custom-reports-scroll');

/// The leading page-level block — the saved-report chips and the builder card.
///
/// This screen has no in-body page title (the AppShell top bar carries "Custom
/// reports"), so the first content block takes the header slot of the shared
/// body contract: it carries `context.workforceHeaderPadding`, which spends the
/// body's top pad above itself and the section gap below itself. Tests read the
/// inset through this key AND measure the rectangle it renders as.
const Key customReportsHeaderKey = ValueKey<String>('custom-reports-header');

/// Everything under that block — the result card — at the SAME gutter
/// (`context.workforceBodyPadding`). The block above already spent the top pad
/// and the gap, so this one opens flush and spends only the bottom pad. It
/// stays in the tree with an empty child before a report has been run, so the
/// page's bottom pad does not appear and disappear with the result.
const Key customReportsBodyKey = ValueKey<String>('custom-reports-body');

/// The saved-report chip strip — first child of the header block, so the gap
/// between the page area's top edge and this card IS the contract's top pad.
const Key customReportsSavedCardKey = ValueKey<String>('custom-reports-saved');

/// The builder card — last child of the header block, so the gap between its
/// bottom edge and the block's bottom edge IS the contract's section gap.
const Key customReportsBuilderCardKey = ValueKey<String>(
  'custom-reports-builder',
);

/// The result card — only child of the body block, so its top edge and the
/// block's top edge coincide (the body opens flush).
const Key customReportsResultCardKey = ValueKey<String>(
  'custom-reports-result',
);

/// Custom report builder (Day 176) — admin picks columns + filters + an optional group-by over leads,
/// runs a preview, and saves the definition to re-run later. The backend builds injection-safe SQL.
///
/// Page gutter: the shared W4/W5/W6 body contract (`D-401`) —
/// [ResponsiveContext.workforceHeaderPadding] on the leading block and
/// [ResponsiveContext.workforceBodyPadding] on everything under it. Figma
/// Insight › Custom report (builder) Desktop `105:793` / DARK `107:3853`,
/// Tablet `107:1947`, Mobile `107:2972` / DARK `107:4465`: 28 across and 24
/// down at gap 16 on tablet and desktop, 16/16 at gap 12 on mobile. Banded by
/// `anvBandFor` (edges 600 and 1024), NOT by `Responsive` (edge 900).
///
/// The page used to inherit [AttendanceContent]'s app-wide compact-vs-wide
/// default, so a 700px window took a phone's inset where the frame asks for 28
/// and a 1000px window took a desktop's where it also asks for 28. (The old
/// expression is deliberately not quoted here: a source-text guard greps the
/// comment explaining a token's absence as happily as it greps the token.)
/// [AttendanceContent] keeps the centred content frame; its horizontal inset is
/// handed over with `horizontalPadding: 0` so the two keyed blocks own the one
/// banded gutter, and the scroll view itself carries none.
class CustomReportsPage extends StatefulWidget {
  const CustomReportsPage({super.key, this.api});

  final SavedReportApi? api;

  @override
  State<CustomReportsPage> createState() => _CustomReportsPageState();
}

class _CustomReportsPageState extends State<CustomReportsPage> {
  static const int _previewLimit = 200;
  static const int _resultPageSize = 50;

  SavedReportApi get _api => widget.api ?? context.read<SavedReportApi>();

  List<CatalogColumn> _catalog = const [];
  List<SavedReport> _saved = const [];
  bool _loading = true;
  String? _error;

  // builder state
  final Set<String> _columns = {};
  final List<ReportFilter> _filters = [];
  String? _groupBy;
  int _formVersion =
      0; // bumped on load → forces keyed filter-value fields to reseed from the new model
  final _nameCtl = TextEditingController();

  ReportRunResult? _result;
  bool _running = false;
  bool _saving = false;
  int _resultPage = 1;
  int _compactVisibleCount = _resultPageSize;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _nameCtl.dispose();
    super.dispose();
  }

  CatalogColumn? _col(String key) {
    for (final c in _catalog) {
      if (c.key == key) return c;
    }
    return null;
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait([_api.catalog(), _api.list()]);
      if (!mounted) return;
      setState(() {
        _catalog = results[0] as List<CatalogColumn>;
        _saved = results[1] as List<SavedReport>;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load the builder. Please try again.';
      });
    }
  }

  void _loadDefinition(SavedReport r) {
    setState(() {
      _columns
        ..clear()
        ..addAll(r.columns);
      _filters
        ..clear()
        ..addAll(
          r.filters.map(
            (f) => ReportFilter(column: f.column, op: f.op, value: f.value),
          ),
        );
      _groupBy = r.groupBy;
      _nameCtl.text = r.name;
      _result = null;
      _resetResultViewport();
      _formVersion++;
    });
  }

  void _resetResultViewport() {
    _resultPage = 1;
    _compactVisibleCount = _resultPageSize;
  }

  Future<void> _run() async {
    if (_groupBy == null && _columns.isEmpty) {
      AppSnack.error(
        context,
        'Pick at least one column (or group by a field).',
      );
      return;
    }
    setState(() {
      _running = true;
      _resetResultViewport();
    });
    try {
      final res = await _api.run(
        columns: _groupBy == null ? _columns.toList() : const <String>[],
        filters: _filters,
        groupBy: _groupBy,
      );
      if (!mounted) return;
      setState(() {
        _result = res;
        _running = false;
        _resetResultViewport();
      });
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _running = false);
      final code = e.response?.data is Map
          ? (e.response!.data as Map)['error']?.toString()
          : null;
      AppSnack.error(
        context,
        code == null ? 'Could not run the report.' : 'Could not run: $code',
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _running = false);
      AppSnack.error(context, 'Could not run the report.');
    }
  }

  Future<void> _save() async {
    final name = _nameCtl.text.trim();
    if (name.isEmpty) {
      AppSnack.error(context, 'Name the report before saving.');
      return;
    }
    if (_groupBy == null && _columns.isEmpty) {
      AppSnack.error(
        context,
        'Pick at least one column (or a group-by) before saving.',
      );
      return;
    }
    setState(() => _saving = true);
    try {
      await _api.create(
        name: name,
        columns: _groupBy == null ? _columns.toList() : const <String>[],
        filters: _filters,
        groupBy: _groupBy,
      );
      if (!mounted) return;
      setState(() => _saving = false);
      AppSnack.success(context, 'Report saved.');
      _load();
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      AppSnack.error(context, 'Could not save the report.');
    }
  }

  Future<void> _delete(SavedReport r) async {
    try {
      await _api.delete(r.id);
      if (mounted) _load();
    } catch (_) {
      if (mounted) AppSnack.error(context, 'Could not delete.');
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'crm-reports',
      title: 'Custom reports',
      showBack: true,
      backFallback: '/app/reports/crm',
      child: _body(),
    );
  }

  Widget _body() {
    if (_loading) return const BrandLoadingView();
    if (_error != null) {
      return EmptyState(
        icon: Icons.error_outline_rounded,
        title: 'Couldn’t load',
        message: _error!,
        actionLabel: 'Retry',
        onAction: _load,
      );
    }
    return ListView(
      key: customReportsScrollKey,
      physics: const AlwaysScrollableScrollPhysics(),
      // Zero on purpose: the two keyed blocks below own every page-level inset,
      // horizontal and vertical.
      padding: EdgeInsets.zero,
      children: [
        // Shared frame (centered, max-width) — matches the CRM Reports hub the user came from, instead of
        // hardcoded gutters that stretched full-bleed on a wide / 4K window.
        AttendanceContent(
          horizontalPadding: 0,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                key: customReportsHeaderKey,
                padding: context.workforceHeaderPadding,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_saved.isNotEmpty) ...[
                      _savedCard(),
                      const SizedBox(height: AppSpacing.lg),
                    ],
                    _builderCard(),
                  ],
                ),
              ),
              Padding(
                key: customReportsBodyKey,
                padding: context.workforceBodyPadding,
                // The block's own bottom pad is the page's bottom pad, so it
                // stays in the tree whether or not a report has been run.
                child: _result == null
                    ? const SizedBox.shrink()
                    : _resultCard(_result!),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _savedCard() {
    final colors = context.colors;
    return AttendanceCard(
      key: customReportsSavedCardKey,
      title: 'Saved reports',
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Wrap(
        spacing: AppSpacing.sm,
        runSpacing: AppSpacing.sm,
        children: [
          for (final r in _saved)
            InputChip(
              label: Text(r.name),
              avatar: Icon(
                r.groupBy != null
                    ? Icons.bar_chart_rounded
                    : Icons.table_rows_rounded,
                size: 16,
                color: colors.textSecondary,
              ),
              onPressed: () => _loadDefinition(r),
              onDeleted: () => _delete(r),
              deleteIcon: const Icon(Icons.close_rounded, size: 16),
            ),
        ],
      ),
    );
  }

  Widget _builderCard() {
    final colors = context.colors;
    final groupable = _catalog.where((c) => c.groupable).toList();
    return AttendanceCard(
      key: customReportsBuilderCardKey,
      title: 'Build a report',
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _sectionLabel('Group by (optional)'),
          AppSearchableSelect<String?>(
            value: _groupBy,
            label: 'Group by',
            showLabel: false,
            minTriggerHeight: 44,
            compactIconBoxed: false,
            searchHint: 'Search fields...',
            items: [
              const AppSearchableItem<String?>(null, 'No grouping — list rows'),
              for (final c in groupable)
                AppSearchableItem<String?>(c.key, 'Group by ${c.label}'),
            ],
            onChanged: (v) => setState(() => _groupBy = v),
          ),
          const SizedBox(height: AppSpacing.md),
          if (_groupBy == null) ...[
            _sectionLabel('Columns'),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.xs,
              children: [
                for (final c in _catalog)
                  FilterChip(
                    label: Text(c.label),
                    selected: _columns.contains(c.key),
                    onSelected: (on) => setState(
                      () => on ? _columns.add(c.key) : _columns.remove(c.key),
                    ),
                  ),
              ],
            ),
          ] else
            Text(
              'Grouped — the report shows each ${_col(_groupBy!)?.label ?? _groupBy} with its lead count and deal value.',
              style: TextStyle(color: colors.textTertiary, fontSize: 12.5),
            ),
          const SizedBox(height: AppSpacing.md),
          _sectionLabel('Filters'),
          for (var i = 0; i < _filters.length; i++) _filterRow(i),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => setState(
                () => _filters.add(
                  ReportFilter(
                    column: _catalog.first.key,
                    op: _catalog.first.ops.first,
                    value: '',
                  ),
                ),
              ),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('Add filter'),
            ),
          ),
          const Divider(height: AppSpacing.lg * 2),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: AppTextField(
                  controller: _nameCtl,
                  label: 'Report name',
                  hint: 'Enter a name to save',
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              OutlinedButton(
                onPressed: _saving ? null : _save,
                child: Text(_saving ? 'Saving…' : 'Save'),
              ),
              const SizedBox(width: AppSpacing.sm),
              FilledButton.icon(
                onPressed: _running ? null : _run,
                icon: const Icon(Icons.play_arrow_rounded, size: 18),
                label: Text(_running ? 'Running…' : 'Run'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _filterRow(int i) {
    final f = _filters[i];
    final col = _col(f.column) ?? _catalog.first;
    // The value editor is single-value, so the UI exposes every op EXCEPT 'in' (a multi-value op). A
    // loaded 'in' filter (a List value) is coerced down to a single 'eq' so it stays editable.
    final uiOps = col.ops.where((o) => o != 'in').toList();
    if (!uiOps.contains(f.op)) {
      f.op = uiOps.isNotEmpty ? uiOps.first : 'eq';
      if (f.value is List) {
        f.value = (f.value as List).isNotEmpty
            ? (f.value as List).first.toString()
            : '';
      }
    }

    final colDd = AppSearchableSelect<String>(
      value: col.key,
      label: 'Field',
      minTriggerHeight: 44,
      compactIconBoxed: false,
      searchHint: 'Search fields...',
      items: [
        for (final c in _catalog) AppSearchableItem<String>(c.key, c.label),
      ],
      onChanged: (v) => setState(() {
        f.column = v ?? f.column;
        final nc = _col(f.column)!;
        f.op = nc.ops.firstWhere((o) => o != 'in', orElse: () => nc.ops.first);
        f.value = '';
      }),
    );
    final opDd = AppSearchableSelect<String>(
      value: uiOps.contains(f.op)
          ? f.op
          : (uiOps.isNotEmpty ? uiOps.first : 'eq'),
      label: 'Condition',
      minTriggerHeight: 44,
      compactIconBoxed: false,
      searchHint: 'Search conditions...',
      items: [
        for (final op in uiOps) AppSearchableItem<String>(op, _opLabel(op)),
      ],
      onChanged: (v) => setState(() => f.op = v ?? f.op),
    );
    final valField = _filterValue(col, f, i);
    final removeBtn = IconButton(
      icon: const Icon(Icons.close_rounded, size: 18),
      tooltip: 'Remove filter',
      onPressed: () => setState(() => _filters.removeAt(i)),
    );

    if (context.isCompact) {
      // Stack vertically on a phone — three side-by-side dropdowns would render as illegible slivers.
      return Padding(
        padding: const EdgeInsets.only(bottom: AppSpacing.sm),
        child: Container(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.sm,
            AppSpacing.xs,
            AppSpacing.xs,
            AppSpacing.sm,
          ),
          decoration: BoxDecoration(
            border: Border.all(color: context.colors.softBorder),
            borderRadius: BorderRadius.circular(AppRadius.md),
          ),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(child: colDd),
                  removeBtn,
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              Row(
                children: [
                  Expanded(flex: 2, child: opDd),
                  const SizedBox(width: AppSpacing.xs),
                  Expanded(flex: 3, child: valField),
                ],
              ),
            ],
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(flex: 3, child: colDd),
          const SizedBox(width: AppSpacing.xs),
          Expanded(flex: 2, child: opDd),
          const SizedBox(width: AppSpacing.xs),
          Expanded(flex: 3, child: valField),
          removeBtn,
        ],
      ),
    );
  }

  Widget _filterValue(CatalogColumn col, ReportFilter f, int i) {
    if (col.type == 'enum' && col.enumVals != null) {
      final cur = (f.value is String && col.enumVals!.contains(f.value))
          ? f.value as String
          : null;
      return AppSearchableSelect<String?>(
        key: ValueKey('fval-$_formVersion-$i-${col.key}'),
        value: cur,
        label: 'Value',
        minTriggerHeight: 44,
        compactIconBoxed: false,
        searchHint: 'Search values...',
        items: [
          for (final v in col.enumVals!) AppSearchableItem<String?>(v, v),
        ],
        onChanged: (v) => setState(() => f.value = v ?? ''),
      );
    }
    return _ReportFilterValueField(
      // Identity key (form version + index + column) so a column change OR a loaded report reseeds the
      // field — a keyless field captures its initial value once and would otherwise show stale text.
      key: ValueKey('fval-$_formVersion-$i-${col.key}-${col.type}'),
      initialValue: f.value is String ? f.value as String : '',
      hint: col.type == 'date'
          ? 'YYYY-MM-DD'
          : (col.type == 'number' ? 'Amount' : 'Value'),
      keyboardType: col.type == 'number'
          ? TextInputType.number
          : TextInputType.text,
      onChanged: (v) => f.value = v,
    );
  }

  String _opLabel(String op) => switch (op) {
    'eq' => 'is',
    'contains' => 'contains',
    'in' => 'is any of',
    'gte' => '≥',
    'lte' => '≤',
    _ => op,
  };

  Widget _resultCard(ReportRunResult r) {
    final colors = context.colors;
    final exportTable = ReportTable(
      title: _nameCtl.text.trim().isEmpty
          ? 'Custom report'
          : _nameCtl.text.trim(),
      subtitle: '${r.rows.length} rows',
      headers: r.columns.map((c) => c.label).toList(),
      rows: [
        for (final row in r.rows)
          [for (final c in r.columns) _cell(row[c.key], c.type)],
      ],
    );
    return AttendanceCard(
      key: customReportsResultCardKey,
      title: r.rows.isEmpty ? 'Result' : 'Result · ${r.rows.length} rows',
      trailing: r.rows.isEmpty
          ? null
          : ReportExportButton(
              buildTable: () => exportTable,
              filenameBase: 'custom-report',
            ),
      child: r.rows.isEmpty
          ? const Padding(
              padding: EdgeInsets.symmetric(vertical: AppSpacing.md),
              child: EmptyState(
                embedded: true,
                title: 'No rows matched',
                message: 'Try different fields, filters or date range.',
              ),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // The on-screen table caps at 200 rows for performance — disclose it (Export carries all).
                if (r.rows.length > 200)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.lg,
                      AppSpacing.sm,
                      AppSpacing.lg,
                      0,
                    ),
                    child: Text(
                      r.rows.length >= 1000
                          ? 'On-screen preview is limited to 200 of 1,000+ rows. Narrow filters to inspect other records; Export includes all 1,000 returned rows.'
                          : 'On-screen preview is limited to the first 200 of ${r.rows.length} rows. Export includes all ${r.rows.length} rows.',
                      style: TextStyle(
                        color: colors.textTertiary,
                        fontSize: 11.5,
                      ),
                    ),
                  ),
                if (context.useDataTable) _resultTable(r) else _resultCards(r),
              ],
            ),
    );
  }

  Widget _resultTable(ReportRunResult result) {
    final colors = context.colors;
    final previewRows = result.rows.take(_previewLimit).toList(growable: false);
    final pageCount = math.max(
      1,
      (previewRows.length + _resultPageSize - 1) ~/ _resultPageSize,
    );
    final page = math.min(_resultPage, pageCount);
    final start = (page - 1) * _resultPageSize;
    final end = math.min(start + _resultPageSize, previewRows.length);
    final pageRows = previewRows.sublist(start, end);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // The brand header band and zebra rows must always reach the card
        // edge — a narrow (2-4 column) report stretches to the viewport like
        // the canonical table shells instead of stopping mid-card.
        LayoutBuilder(
          builder: (context, constraints) => SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: ConstrainedBox(
              constraints: BoxConstraints(minWidth: constraints.maxWidth),
              child: DataTable(
                key: ValueKey('custom-report-table-page-$page'),
                showCheckboxColumn: false,
                headingRowColor: WidgetStatePropertyAll(
                  AppTableColors.header(colors),
                ),
                headingRowHeight: 54,
                dataRowMinHeight: 74,
                dataRowMaxHeight: 74,
                horizontalMargin: AppSpacing.lg,
                columnSpacing: AppSpacing.xl,
                dividerThickness: 0,
                dataTextStyle: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
                columns: [
                  for (final column in result.columns)
                    DataColumn(
                      numeric: column.type == 'number',
                      label: Text(
                        column.label.toUpperCase(),
                        maxLines: 1,
                        style: const TextStyle(
                          color: AppTableColors.headerInk,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0,
                        ),
                      ),
                    ),
                ],
                rows: [
                  for (var index = 0; index < pageRows.length; index++)
                    DataRow(
                      color: WidgetStateProperty.resolveWith((states) {
                        if (states.contains(WidgetState.hovered)) {
                          return AppTableColors.hover(colors);
                        }
                        return AppTableColors.row(colors, start + index);
                      }),
                      cells: [
                        for (final column in result.columns)
                          DataCell(
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 240),
                              child: Text(
                                _displayCell(
                                  pageRows[index][column.key],
                                  column.type,
                                ),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ),
        AppTablePaginationFooter(
          page: page,
          pageCount: pageCount,
          totalRecords: previewRows.length,
          onPageChanged: (nextPage) => setState(() => _resultPage = nextPage),
        ),
      ],
    );
  }

  Widget _resultCards(ReportRunResult result) {
    final colors = context.colors;
    final previewRows = result.rows.take(_previewLimit).toList(growable: false);
    final visibleCount = math.min(_compactVisibleCount, previewRows.length);
    final hasMore = visibleCount < previewRows.length;

    return Padding(
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var index = 0; index < visibleCount; index++) ...[
            if (index > 0) const SizedBox(height: AppSpacing.sm),
            _resultRecordCard(
              row: previewRows[index],
              columns: result.columns,
              index: index,
            ),
          ],
          if (hasMore) ...[
            const SizedBox(height: AppSpacing.md),
            Text(
              'Showing $visibleCount of ${previewRows.length} preview rows',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            AppButton(
              label: 'Load 50 more',
              icon: Icons.expand_more_rounded,
              variant: AppButtonVariant.secondary,
              fullWidth: true,
              onPressed: () => setState(() {
                _compactVisibleCount = math.min(
                  _compactVisibleCount + _resultPageSize,
                  previewRows.length,
                );
              }),
            ),
          ],
        ],
      ),
    );
  }

  Widget _resultRecordCard({
    required Map<String, Object?> row,
    required List<CatalogColumn> columns,
    required int index,
  }) {
    final colors = context.colors;
    return Container(
      key: ValueKey('custom-report-record-$index'),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: AppTableColors.row(colors, index),
        border: Border.all(color: colors.softBorder),
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: Column(
        children: [
          for (
            var columnIndex = 0;
            columnIndex < columns.length;
            columnIndex++
          ) ...[
            if (columnIndex > 0)
              Divider(height: AppSpacing.lg, color: colors.softBorder),
            _resultCardField(
              label: columns[columnIndex].label,
              value: _displayCell(
                row[columns[columnIndex].key],
                columns[columnIndex].type,
              ),
              numeric: columns[columnIndex].type == 'number',
            ),
          ],
        ],
      ),
    );
  }

  Widget _resultCardField({
    required String label,
    required String value,
    required bool numeric,
  }) {
    final colors = context.colors;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          flex: 2,
          child: Text(
            label,
            style: TextStyle(
              color: colors.textTertiary,
              fontSize: 11.5,
              fontWeight: FontWeight.w800,
              height: 1.3,
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.md),
        Expanded(
          flex: 3,
          child: Text(
            value,
            textAlign: numeric ? TextAlign.right : TextAlign.left,
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 13,
              fontWeight: FontWeight.w600,
              height: 1.3,
            ),
          ),
        ),
      ],
    );
  }

  /// On-screen cell — same as [_cell] but dates render the canonical `dd-MMM-yyyy`
  /// (no raw ISO in visible UI). Export keeps the exact raw value.
  String _displayCell(Object? v, String type) {
    if (v != null && type == 'date') {
      final d = formatDate(v.toString());
      if (d.isNotEmpty) return d;
    }
    return _cell(v, type);
  }

  String _cell(Object? v, String type) {
    if (v == null) return '—';
    if (type == 'date') {
      // Postgres ::date serialises to an ISO timestamp in JSON — export the clean YYYY-MM-DD.
      return DateTime.tryParse(
            v.toString(),
          )?.toIso8601String().split('T').first ??
          v.toString();
    }
    if (type == 'number') {
      final n = num.tryParse(v.toString());
      if (n == null) return v.toString();
      final neg = n < 0;
      final abs = n.abs();
      final whole = abs.floor();
      final s = whole.toString();
      final buf = StringBuffer();
      for (var k = 0; k < s.length; k++) {
        if (k > 0 && (s.length - k) % 3 == 0) buf.write(',');
        buf.write(s[k]);
      }
      var out = buf.toString();
      final frac = abs - whole;
      if (frac > 0) {
        // keep up to 2 decimals (currency may carry paise), trailing zeros trimmed
        final fs = frac
            .toStringAsFixed(2)
            .substring(1)
            .replaceAll(RegExp(r'0+$'), '');
        if (fs != '.') out += fs;
      }
      return neg ? '-$out' : out;
    }
    return v.toString();
  }

  Widget _sectionLabel(String t) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text(
      t,
      style: TextStyle(
        color: context.colors.textSecondary,
        fontSize: 12.5,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}

class _ReportFilterValueField extends StatefulWidget {
  const _ReportFilterValueField({
    super.key,
    required this.initialValue,
    required this.hint,
    required this.keyboardType,
    required this.onChanged,
  });

  final String initialValue;
  final String hint;
  final TextInputType keyboardType;
  final ValueChanged<String> onChanged;

  @override
  State<_ReportFilterValueField> createState() =>
      _ReportFilterValueFieldState();
}

class _ReportFilterValueFieldState extends State<_ReportFilterValueField> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialValue,
  );

  @override
  void didUpdateWidget(covariant _ReportFilterValueField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialValue != widget.initialValue &&
        _controller.text != widget.initialValue) {
      _controller.text = widget.initialValue;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppTextField(
      controller: _controller,
      label: 'Value',
      hint: widget.hint,
      keyboardType: widget.keyboardType,
      onChanged: widget.onChanged,
    );
  }
}
