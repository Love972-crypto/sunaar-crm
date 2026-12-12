import 'dart:async';

import 'package:anvatrix_crm/core/save_bytes.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/asset_tour.dart';
import '../../core/auto_refresh.dart';
import '../../core/date_format.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/asset_management.dart';
import '../../services/asset_api.dart';
import '../../state/app_state.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_confirm.dart';
import '../../widgets/app_paged_data_table.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/app_text_field.dart';
import '../../widgets/asset_guides.dart';
import '../../widgets/asset_import_sheets.dart';
import '../../widgets/asset_assignment_admin_sheet.dart';
import '../../widgets/asset_label_sheet.dart';
import '../../widgets/asset_record_sheets.dart';
import '../../widgets/asset_register_view_sheet.dart';
import '../../widgets/asset_request_admin_sheet.dart';
import '../../widgets/asset_type_builder.dart';
import '../../widgets/asset_ui.dart';
import '../../widgets/brand_date_range_picker.dart';
import '../../widgets/employee_assets_panel.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/filter_toolbar.dart';
import '../../widgets/page_header.dart';
import '../../widgets/paged_list_view.dart';
import '../../widgets/stat_grid.dart';
import '../../widgets/dynamic_schema_value.dart';
import 'app_shell.dart';

/// The page-level header inset. Carries `context.workforceHeaderPadding`, the
/// W4 workforce body contract (`D-401`) — the gutter the header shares with the
/// list/table body below it.
const Key assetManagementHeaderKey = ValueKey<String>(
  'asset-management-header',
);

/// Canonical Organization > Employees > Assets surface.
///
/// Query-opened entities are intentionally constructor inputs so the router can
/// keep URL parsing and role guards in one place while this page owns the shared
/// operational side sheets.
class AssetManagementPage extends StatefulWidget {
  const AssetManagementPage({
    super.key,
    this.workspace,
    this.assetId,
    this.requestId,
    this.recoveryId,
    this.typeId,
  });

  final String? workspace;
  final String? assetId;
  final String? requestId;
  final String? recoveryId;
  final String? typeId;

  @override
  State<AssetManagementPage> createState() => _AssetManagementPageState();
}

class _AssetManagementPageState extends State<AssetManagementPage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  final _searchController = TextEditingController();
  final _registerController = PagedListController();
  final _assignmentController = PagedListController();
  final _requestController = PagedListController();
  final _typeController = PagedListController();
  Timer? _searchDebounce;

  late AssetWorkspace _workspace;
  AssetMetrics _metrics = const AssetMetrics();
  List<AssetType> _typeOptions = const [];
  AssetFilterCatalog _registerFilterCatalog = const AssetFilterCatalog();
  AssetFilterCatalog _assignmentFilterCatalog = const AssetFilterCatalog();
  AssetFilterCatalog _requestFilterCatalog = const AssetFilterCatalog();
  List<AssetFieldDefinition> _customColumns = const [];
  Set<String> _visibleCustomColumnIds = <String>{};
  Map<String, Object?> _fieldFilters = <String, Object?>{};
  bool _metricsLoading = true;
  bool _refreshing = false;
  bool _initialEntityOpened = false;
  bool _tourChecked = false;
  bool _exporting = false;
  String _search = '';
  String? _assetTypeId;
  String? _branchId;
  String? _trackingMode;
  String? _status;
  String? _requestType;
  String? _returnPolicy;
  String? _typeActive;
  DateTimeRange? _activityRange;

  bool get _canWrite {
    final role = context.read<AppState>().currentUser?.role;
    return role == 'super_admin' || role == 'admin';
  }

  List<AssetWorkspace> get _workspaceOptions => [
    AssetWorkspace.register,
    AssetWorkspace.assignments,
    AssetWorkspace.requests,
    if (_canWrite) AssetWorkspace.types,
  ];

  PagedListController get _activeController => switch (_workspace) {
    AssetWorkspace.register => _registerController,
    AssetWorkspace.assignments => _assignmentController,
    AssetWorkspace.requests => _requestController,
    AssetWorkspace.types => _typeController,
  };

  bool get _hasFilters =>
      _assetTypeId != null ||
      _branchId != null ||
      _trackingMode != null ||
      _status != null ||
      _requestType != null ||
      _returnPolicy != null ||
      _typeActive != null ||
      _activityRange != null ||
      _fieldFilters.isNotEmpty;

  String get _refreshKey =>
      '${_workspace.api}|$_search|$_assetTypeId|$_branchId|$_trackingMode|$_status|$_requestType|'
      '$_returnPolicy|$_typeActive|${_activityRange == null ? '' : '${_ymd(_activityRange!.start)}:${_ymd(_activityRange!.end)}'}|'
      '${_fieldFilters.entries.map((entry) => '${entry.key}:${entry.value}').join('|')}';

  @override
  void initState() {
    super.initState();
    _workspace = AssetWorkspaceX.parse(widget.workspace);
    _searchController.addListener(_onSearchChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _bootstrap();
      startAutoRefresh();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_canWrite && _workspace == AssetWorkspace.types) {
      _workspace = AssetWorkspace.register;
    }
  }

  @override
  void didUpdateWidget(covariant AssetManagementPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.workspace != widget.workspace) {
      final next = AssetWorkspaceX.parse(widget.workspace);
      if ((next != AssetWorkspace.types || _canWrite) && next != _workspace) {
        _changeWorkspace(next);
      }
    }
    if (oldWidget.assetId != widget.assetId ||
        oldWidget.requestId != widget.requestId ||
        oldWidget.recoveryId != widget.recoveryId ||
        oldWidget.typeId != widget.typeId) {
      _initialEntityOpened = false;
      WidgetsBinding.instance.addPostFrameCallback((_) => _openInitialEntity());
    }
  }

  @override
  void dispose() {
    stopAutoRefresh();
    _searchDebounce?.cancel();
    _searchController
      ..removeListener(_onSearchChanged)
      ..dispose();
    _registerController.dispose();
    _assignmentController.dispose();
    _requestController.dispose();
    _typeController.dispose();
    super.dispose();
  }

  @override
  String? get realtimeResource => 'assets';

  @override
  Future<void> onAutoRefresh() async {
    if (_refreshing) return;
    await Future.wait([_loadSummary(silent: true), _loadFilterOptions()]);
    _activeController.refresh();
  }

  Future<void> _bootstrap() async {
    await Future.wait([_loadSummary(), _loadFilterOptions()]);
    await _openInitialEntity();
    await _maybeShowFirstRunGuide();
  }

  Future<void> _loadSummary({bool silent = false}) async {
    if (_refreshing) return;
    setState(() {
      _refreshing = true;
      if (!silent) _metricsLoading = true;
    });
    try {
      final api = context.read<AssetApi>();
      final results = await Future.wait([
        api.metrics(),
        api.listAllTypes(active: true),
      ]);
      if (!mounted) return;
      setState(() {
        _metrics = results[0] as AssetMetrics;
        _typeOptions = results[1] as List<AssetType>;
        _metricsLoading = false;
        _refreshing = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _metricsLoading = false;
        _refreshing = false;
      });
    }
  }

  Future<void> _loadFilterOptions() async {
    final api = context.read<AssetApi>();
    final results = await Future.wait<Object?>([
      _bestEffort(api.assetFilterOptions()),
      _bestEffort(api.assignmentFilterOptions()),
      _bestEffort(api.requestFilterOptions()),
    ]);
    if (!mounted) return;
    setState(() {
      if (results[0] case final AssetFilterCatalog catalog) {
        _registerFilterCatalog = catalog;
      }
      if (results[1] case final AssetFilterCatalog catalog) {
        _assignmentFilterCatalog = catalog;
      }
      if (results[2] case final AssetFilterCatalog catalog) {
        _requestFilterCatalog = catalog;
      }
    });
  }

  Future<void> _openInitialEntity() async {
    if (!mounted || _initialEntityOpened) return;
    final assetId = widget.assetId?.trim() ?? '';
    final requestId = widget.requestId?.trim() ?? '';
    final recoveryId = widget.recoveryId?.trim() ?? '';
    final typeId = widget.typeId?.trim() ?? '';
    if (assetId.isEmpty &&
        requestId.isEmpty &&
        recoveryId.isEmpty &&
        typeId.isEmpty) {
      return;
    }
    _initialEntityOpened = true;
    if (assetId.isNotEmpty) {
      await _openAsset(assetId);
    } else if (requestId.isNotEmpty) {
      await _openRequest(requestId);
    } else if (recoveryId.isNotEmpty) {
      await _openRecovery(recoveryId);
    } else if (typeId.isNotEmpty && _canWrite) {
      try {
        final type = await context.read<AssetApi>().getType(typeId);
        if (mounted) await _openType(type);
      } catch (_) {
        // The detail sheet/list retains the normal scoped not-found behavior.
      }
    }
  }

  Future<void> _maybeShowFirstRunGuide() async {
    if (_tourChecked || !mounted) return;
    _tourChecked = true;
    if ((widget.assetId ?? '').isNotEmpty ||
        (widget.requestId ?? '').isNotEmpty ||
        (widget.recoveryId ?? '').isNotEmpty ||
        (widget.typeId ?? '').isNotEmpty) {
      return;
    }
    final userId = context.read<AppState>().currentUser?.id ?? '';
    if (await AssetTour.isDone(userId) || !mounted) return;
    await showAssetManagementGuide(context);
    await AssetTour.markDone(userId);
  }

  void _onSearchChanged() {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 350), () {
      if (!mounted) return;
      final next = _searchController.text.trim();
      if (next != _search) setState(() => _search = next);
    });
  }

  void _changeWorkspace(AssetWorkspace value) {
    if (value == _workspace || (value == AssetWorkspace.types && !_canWrite)) {
      return;
    }
    _searchDebounce?.cancel();
    _searchController.clear();
    setState(() {
      _workspace = value;
      _search = '';
      _assetTypeId = null;
      _branchId = null;
      _trackingMode = null;
      _status = null;
      _requestType = null;
      _returnPolicy = null;
      _typeActive = null;
      _activityRange = null;
      _customColumns = const [];
      _visibleCustomColumnIds = <String>{};
      _fieldFilters = <String, Object?>{};
    });
  }

  void _clearFilters() {
    setState(() {
      _assetTypeId = null;
      _branchId = null;
      _trackingMode = null;
      _status = null;
      _requestType = null;
      _returnPolicy = null;
      _typeActive = null;
      _activityRange = null;
      _customColumns = const [];
      _visibleCustomColumnIds = <String>{};
      _fieldFilters = <String, Object?>{};
    });
  }

  List<FilterSpec> _filters() {
    return switch (_workspace) {
      AssetWorkspace.register => [
        FilterSpec(
          label: 'Asset type',
          allLabel: 'All asset types',
          icon: Icons.category_outlined,
          value: _assetTypeId,
          options: _registerAssetTypeOptions,
          onChanged: _changeAssetType,
        ),
        _branchFilter(_registerFilterCatalog.branches),
        FilterSpec(
          label: 'Tracking mode',
          allLabel: 'All tracking modes',
          icon: Icons.qr_code_2_rounded,
          value: _trackingMode,
          options:
              _catalogOrFallback(_registerFilterCatalog.trackingModes, const [
                AssetFilterOption(value: 'serialized', label: 'Serialized'),
                AssetFilterOption(value: 'quantity', label: 'Quantity'),
              ]),
          onChanged: (value) => setState(() => _trackingMode = value),
        ),
        FilterSpec(
          label: 'Operational status',
          allLabel: 'All operational statuses',
          icon: Icons.toggle_on_outlined,
          value: _status,
          options: _catalogOrFallback(
            _registerFilterCatalog.operationalStatuses,
            _registerStatusFallback,
          ),
          onChanged: (value) => setState(() => _status = value),
        ),
        _activityDateFilter('Updated on'),
      ],
      AssetWorkspace.assignments => [
        FilterSpec(
          label: 'Asset type',
          allLabel: 'All asset types',
          icon: Icons.category_outlined,
          value: _assetTypeId,
          options: _assignmentAssetTypeOptions,
          onChanged: (value) => setState(() => _assetTypeId = value),
        ),
        _branchFilter(_assignmentFilterCatalog.branches),
        _activityDateFilter('Issue date'),
        FilterSpec(
          label: 'Status',
          allLabel: 'All statuses',
          icon: Icons.toggle_on_outlined,
          value: _status,
          options: _catalogOrFallback(
            _assignmentFilterCatalog.statuses,
            _assignmentStatusFallback,
          ),
          onChanged: (value) => setState(() => _status = value),
        ),
      ],
      AssetWorkspace.requests => [
        FilterSpec(
          label: 'Request type',
          allLabel: 'All request types',
          icon: Icons.support_agent_outlined,
          value: _requestType,
          options: _catalogOrFallback(
            _requestFilterCatalog.requestTypes,
            _requestTypeFallback,
          ),
          onChanged: (value) => setState(() => _requestType = value),
        ),
        _branchFilter(_requestFilterCatalog.branches),
        _activityDateFilter('Requested on'),
        FilterSpec(
          label: 'Status',
          allLabel: 'All statuses',
          icon: Icons.toggle_on_outlined,
          value: _status,
          options: _catalogOrFallback(
            _requestFilterCatalog.statuses,
            _requestStatusFallback,
          ),
          onChanged: (value) => setState(() => _status = value),
        ),
      ],
      AssetWorkspace.types => [
        FilterSpec(
          label: 'Tracking mode',
          allLabel: 'All tracking modes',
          icon: Icons.qr_code_2_rounded,
          value: _trackingMode,
          options: const [
            AppSearchableItem<String?>('serialized', 'Serialized'),
            AppSearchableItem<String?>('quantity', 'Quantity'),
          ],
          onChanged: (value) => setState(() => _trackingMode = value),
        ),
        FilterSpec(
          label: 'Return policy',
          allLabel: 'All return policies',
          icon: Icons.assignment_return_outlined,
          value: _returnPolicy,
          options: const [
            AppSearchableItem<String?>('required', 'Return required'),
            AppSearchableItem<String?>('optional', 'Return optional'),
            AppSearchableItem<String?>('non_returnable', 'Non-returnable'),
          ],
          onChanged: (value) => setState(() => _returnPolicy = value),
        ),
        FilterSpec(
          label: 'Active / retired',
          allLabel: 'Active and retired',
          icon: Icons.toggle_on_outlined,
          value: _typeActive,
          options: const [
            AppSearchableItem<String?>('active', 'Active'),
            AppSearchableItem<String?>('retired', 'Retired'),
          ],
          onChanged: (value) => setState(() => _typeActive = value),
        ),
      ],
    };
  }

  static const _registerStatusFallback = <AssetFilterOption>[
    AssetFilterOption(value: 'available', label: 'Available'),
    AssetFilterOption(value: 'partially_assigned', label: 'Partially assigned'),
    AssetFilterOption(value: 'fully_assigned', label: 'Fully assigned'),
    AssetFilterOption(value: 'assigned', label: 'Assigned'),
    AssetFilterOption(value: 'return_pending', label: 'Return pending'),
    AssetFilterOption(value: 'in_repair', label: 'In repair'),
    AssetFilterOption(value: 'lost', label: 'Lost'),
    AssetFilterOption(value: 'written_off', label: 'Written off'),
    AssetFilterOption(value: 'retired', label: 'Retired'),
  ];

  static const _assignmentStatusFallback = <AssetFilterOption>[
    AssetFilterOption(
      value: 'pending_acknowledgement',
      label: 'Pending acknowledgement',
    ),
    AssetFilterOption(value: 'active', label: 'Active'),
    AssetFilterOption(value: 'return_pending', label: 'Return pending'),
    AssetFilterOption(
      value: 'replacement_pending',
      label: 'Replacement pending',
    ),
    AssetFilterOption(value: 'closed', label: 'Closed'),
  ];

  static const _requestTypeFallback = <AssetFilterOption>[
    AssetFilterOption(value: 'return', label: 'Return'),
    AssetFilterOption(value: 'repair', label: 'Repair'),
    AssetFilterOption(value: 'incident', label: 'Incident'),
    AssetFilterOption(value: 'replacement', label: 'Replacement'),
  ];

  static const _requestStatusFallback = <AssetFilterOption>[
    AssetFilterOption(value: 'pending', label: 'Pending'),
    AssetFilterOption(value: 'approved', label: 'Approved'),
    AssetFilterOption(value: 'rejected', label: 'Rejected'),
    AssetFilterOption(value: 'fulfilled', label: 'Fulfilled'),
    AssetFilterOption(value: 'cancelled', label: 'Cancelled'),
  ];

  List<AppSearchableItem<String?>> get _registerAssetTypeOptions {
    final catalog = _registerFilterCatalog.assetTypes;
    if (catalog.isNotEmpty) return _catalogItems(catalog);
    return [
      for (final type in _typeOptions)
        AppSearchableItem<String?>(type.id, type.name),
    ];
  }

  List<AppSearchableItem<String?>> get _assignmentAssetTypeOptions {
    final catalog = _assignmentFilterCatalog.assetTypes;
    if (catalog.isNotEmpty) return _catalogItems(catalog);
    if (_registerFilterCatalog.assetTypes.isNotEmpty) {
      return _catalogItems(_registerFilterCatalog.assetTypes);
    }
    return [
      for (final type in _typeOptions)
        AppSearchableItem<String?>(type.id, type.name),
    ];
  }

  List<AppSearchableItem<String?>> _catalogItems(
    List<AssetFilterOption> options,
  ) => [
    for (final option in options)
      AppSearchableItem<String?>(option.value, option.label),
  ];

  List<AppSearchableItem<String?>> _catalogOrFallback(
    List<AssetFilterOption> catalog,
    List<AssetFilterOption> fallback,
  ) => _catalogItems(catalog.isEmpty ? fallback : catalog);

  FilterSpec _branchFilter(List<AssetFilterOption> options) => FilterSpec(
    label: 'Branch',
    allLabel: 'All branches',
    icon: Icons.account_tree_outlined,
    value: _branchId,
    options: _catalogItems(options),
    onChanged: (value) => setState(() => _branchId = value),
  );

  FilterSpec _activityDateFilter(String label) {
    final value = _activityDateFilterValue;
    final range = _activityRange;
    return FilterSpec(
      label: label,
      allLabel: 'All dates',
      icon: Icons.date_range_outlined,
      value: value,
      options: [
        const AppSearchableItem<String?>('today', 'Today'),
        const AppSearchableItem<String?>('last_7_days', 'Last 7 days'),
        const AppSearchableItem<String?>('last_30_days', 'Last 30 days'),
        const AppSearchableItem<String?>('this_month', 'This month'),
        if (range != null && value?.startsWith('selected:') == true)
          AppSearchableItem<String?>(
            value,
            '${formatDate(range.start)} - ${formatDate(range.end)}',
          ),
        const AppSearchableItem<String?>('choose', 'Choose date range...'),
      ],
      onChanged: _setActivityDateFilter,
    );
  }

  DateTime get _today {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  DateTimeRange _presetActivityRange(String value) {
    final today = _today;
    return switch (value) {
      'today' => DateTimeRange(start: today, end: today),
      'last_7_days' => DateTimeRange(
        start: today.subtract(const Duration(days: 6)),
        end: today,
      ),
      'last_30_days' => DateTimeRange(
        start: today.subtract(const Duration(days: 29)),
        end: today,
      ),
      'this_month' => DateTimeRange(
        start: DateTime(today.year, today.month),
        end: today,
      ),
      _ => throw ArgumentError.value(value, 'value', 'Unknown date preset'),
    };
  }

  String? get _activityDateFilterValue {
    final range = _activityRange;
    if (range == null) return null;
    for (final preset in const [
      'today',
      'last_7_days',
      'last_30_days',
      'this_month',
    ]) {
      if (_sameDateRange(range, _presetActivityRange(preset))) return preset;
    }
    return 'selected:${_ymd(range.start)}:${_ymd(range.end)}';
  }

  void _setActivityDateFilter(String? value) {
    if (value == null) {
      if (_activityRange != null) setState(() => _activityRange = null);
      return;
    }
    if (value == 'choose') {
      unawaited(_pickActivityDateRange());
      return;
    }
    if (value.startsWith('selected:')) return;
    final next = _presetActivityRange(value);
    if (_activityRange != null && _sameDateRange(_activityRange!, next)) return;
    setState(() => _activityRange = next);
  }

  Future<void> _pickActivityDateRange() async {
    final today = _today;
    final label = switch (_workspace) {
      AssetWorkspace.register => 'Updated on',
      AssetWorkspace.assignments => 'Issue date',
      AssetWorkspace.requests => 'Requested on',
      AssetWorkspace.types => 'Date',
    };
    final picked = await showBrandDateRange(
      context,
      initial: _activityRange,
      firstDate: DateTime(today.year - 10),
      lastDate: today,
      title: '$label range',
    );
    if (picked == null || !mounted) return;
    if (_activityRange != null && _sameDateRange(_activityRange!, picked)) {
      return;
    }
    setState(() => _activityRange = picked);
  }

  bool _sameDateRange(DateTimeRange left, DateTimeRange right) =>
      _ymd(left.start) == _ymd(right.start) &&
      _ymd(left.end) == _ymd(right.end);

  static String _ymd(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}-'
      '${value.month.toString().padLeft(2, '0')}-'
      '${value.day.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final filters = _filters();
    return AppShell(
      activeNav: 'assets',
      floatingActionButton: context.useCompactDataFilters && filters.isNotEmpty
          ? FilterFab(
              filters: filters,
              onClearAll: _hasFilters ? _clearFilters : null,
              heroTag: 'asset-management-filter-fab',
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(),
          Expanded(child: _body(filters)),
        ],
      ),
    );
  }

  Widget _header() {
    return Padding(
      key: assetManagementHeaderKey,
      padding: context.workforceHeaderPadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeaderRow(
            title: Text(
              'Asset Management',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: context.colors.textPrimary,
                fontSize: context.pageTitleSize,
                fontWeight: FontWeight.w800,
              ),
            ),
            actions: [
              AppButton(
                label: 'Page guide',
                icon: Icons.help_outline_rounded,
                variant: AppButtonVariant.secondary,
                forceIconOnly: context.isCompact,
                onPressed: () => showAssetManagementGuide(context),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          StatGrid(
            children: [
              StatTile(
                label: 'Available units',
                value: _metric(_metrics.availableUnits),
                color: AppColors.success,
                icon: Icons.inventory_2_outlined,
                onTap: () => _changeWorkspace(AssetWorkspace.register),
              ),
              StatTile(
                label: 'Active assignments',
                value: _metric(_metrics.activeAssignments),
                color: AppColors.primary,
                icon: Icons.assignment_ind_outlined,
                onTap: () => _changeWorkspace(AssetWorkspace.assignments),
              ),
              StatTile(
                label: 'Pending acknowledgements',
                value: _metric(_metrics.pendingAcknowledgements),
                color: AppColors.warning,
                icon: Icons.schedule_rounded,
                onTap: () {
                  _changeWorkspace(AssetWorkspace.assignments);
                  setState(() => _status = 'pending_acknowledgement');
                },
              ),
              StatTile(
                label: 'Open requests',
                value: _metric(_metrics.openRequests),
                color: AppColors.accentViolet,
                icon: Icons.support_agent_outlined,
                onTap: () => _changeWorkspace(AssetWorkspace.requests),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          AssetWorkspaceSwitcher(
            value: _workspace,
            options: _workspaceOptions,
            onChanged: _changeWorkspace,
          ),
        ],
      ),
    );
  }

  String _metric(num value) => _metricsLoading ? '—' : assetQuantity(value);

  Widget _body(List<FilterSpec> filters) => switch (_workspace) {
    AssetWorkspace.register => _register(filters),
    AssetWorkspace.assignments => _assignments(filters),
    AssetWorkspace.requests => _requests(filters),
    AssetWorkspace.types => _types(filters),
  };

  Widget _toolbar(List<FilterSpec> filters, {required List<Widget> actions}) {
    return FilterToolbar(
      searchController: _searchController,
      searchHint: _searchHint,
      filters: filters,
      onClearAll: _hasFilters ? _clearFilters : null,
      actions: actions,
      externalCompactFilterTrigger: true,
    );
  }

  String get _searchHint => switch (_workspace) {
    AssetWorkspace.register => 'Search asset code, type or branch',
    AssetWorkspace.assignments =>
      'Search employee name, Emp code or asset code',
    AssetWorkspace.requests => 'Search employee name, Emp code or asset code',
    AssetWorkspace.types => 'Search asset types',
  };

  List<Widget> _workspaceActions() {
    if (!_canWrite) return const [];
    return switch (_workspace) {
      AssetWorkspace.register => [
        AppButton(
          label: 'Export',
          icon: Icons.download_outlined,
          variant: AppButtonVariant.secondary,
          forceIconOnly: context.isCompact,
          loading: _exporting,
          onPressed: _exporting ? null : _exportRegister,
        ),
        AppButton(
          label: 'Print labels',
          icon: Icons.qr_code_2_rounded,
          variant: AppButtonVariant.secondary,
          forceIconOnly: context.isCompact,
          onPressed: _openLabels,
        ),
        AppButton(
          label: 'Import',
          icon: Icons.upload_file_outlined,
          variant: AppButtonVariant.secondary,
          forceIconOnly: context.isCompact,
          onPressed: _selectedAssetType == null ? null : _openImport,
        ),
        AppButton(
          label: 'Import history',
          icon: Icons.history_rounded,
          variant: AppButtonVariant.secondary,
          forceIconOnly: context.isCompact,
          onPressed: _openImportHistory,
        ),
        if (_assetTypeId != null)
          AppButton(
            label: _fieldFilters.isEmpty
                ? 'Columns & filters'
                : 'Fields · ${_fieldFilters.length}',
            icon: Icons.view_column_outlined,
            variant: AppButtonVariant.secondary,
            forceIconOnly: context.isCompact,
            onPressed: _customColumns.isEmpty ? null : _openRegisterView,
          ),
        AppButton(
          label: 'Create asset',
          icon: Icons.add_rounded,
          onPressed: _createAsset,
        ),
      ],
      AssetWorkspace.assignments => [
        AppButton(
          label: 'Issue assets',
          icon: Icons.assignment_add,
          onPressed: _issueAssets,
        ),
      ],
      AssetWorkspace.requests => const [],
      AssetWorkspace.types => [
        AppButton(
          label: 'Create type',
          icon: Icons.add_rounded,
          onPressed: () => _openType(null),
        ),
      ],
    };
  }

  Widget _register(List<FilterSpec> filters) {
    Future<PagedResult<AssetRecord>> fetch(int page, int limit) async {
      final result = await context.read<AssetApi>().listAssets(
        search: _search,
        assetTypeId: _assetTypeId,
        branchId: _branchId,
        trackingMode: _trackingMode,
        status: _status,
        updatedFrom: _activityRange == null
            ? null
            : _ymd(_activityRange!.start),
        updatedTo: _activityRange == null ? null : _ymd(_activityRange!.end),
        fieldFilters: _fieldFilters,
        page: page,
        limit: limit,
      );
      _captureCustomColumns(result.customColumns);
      return PagedResult(result.data, result.total);
    }

    final visibleCustomColumns = _visibleCustomColumns;

    if (!context.useDataTable) {
      return PagedListView<AssetRecord>(
        controller: _registerController,
        refreshKey: _refreshKey,
        pageSize: 50,
        padding: context.workforceBodyPadding,
        header: Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.md),
          child: _toolbar(filters, actions: _workspaceActions()),
        ),
        preserveHeaderInInitialStates: true,
        fetch: fetch,
        emptyBuilder: (_) => _empty('asset'),
        errorBuilder: (_, _, retry) => _error(retry),
        itemBuilder: (_, asset, _) => AssetRecordCard(
          record: asset,
          customFields: visibleCustomColumns,
          onOpen: () => _openAsset(asset.id),
        ),
      );
    }
    return AppPagedDataTable<AssetRecord>(
      controller: _registerController,
      refreshKey: _refreshKey,
      pageSize: 50,
      padding: context.workforceBodyPadding,
      minTableWidth: 1320 + (visibleCustomColumns.length * 180),
      fetch: fetch,
      controlBand: _toolbar(filters, actions: _workspaceActions()),
      columnFilters: {
        1: filters[0],
        2: filters[1],
        3: filters[2],
        7: filters[3],
        8 + visibleCustomColumns.length: filters[4],
      },
      emptyBuilder: (_) => _empty('asset'),
      errorBuilder: (_, _, retry) => _error(retry),
      columns: [
        const DataColumn(label: Text('ASSET CODE')),
        const DataColumn(label: Text('ASSET TYPE')),
        const DataColumn(label: Text('BRANCH')),
        const DataColumn(label: Text('TRACKING MODE')),
        const DataColumn(label: Text('ON-HAND'), numeric: true),
        const DataColumn(label: Text('ASSIGNED QTY'), numeric: true),
        const DataColumn(label: Text('AVAILABILITY'), numeric: true),
        const DataColumn(label: Text('OPERATIONAL STATUS')),
        for (final field in visibleCustomColumns)
          DataColumn(
            label: Text(field.label.toUpperCase()),
            numeric: {
              AssetFieldType.integer,
              AssetFieldType.decimal,
              AssetFieldType.currencyInr,
            }.contains(field.type),
          ),
        const DataColumn(label: Text('UPDATED ON')),
        const DataColumn(label: Text('ACTION')),
      ],
      cellsBuilder: (_, asset, _) => [
        DataCell(_tableText(asset.assetCode, strong: true)),
        DataCell(_tableText(asset.assetTypeName)),
        DataCell(_tableText(asset.branchName)),
        DataCell(Text(asset.trackingMode.label)),
        DataCell(Text(assetQuantity(asset.onHandQuantity))),
        DataCell(Text(assetQuantity(asset.assignedQuantity))),
        DataCell(Text(assetQuantity(asset.availableQuantity))),
        DataCell(_statusChip(asset.operationalStatus)),
        for (final field in visibleCustomColumns)
          DataCell(
            _tableText(_customFieldDisplay(field, asset.fieldValues[field.id])),
          ),
        DataCell(Text(_date(asset.updatedAt))),
        DataCell(_openButton('Open asset', () => _openAsset(asset.id))),
      ],
    );
  }

  Widget _assignments(List<FilterSpec> filters) {
    Future<PagedResult<AssetAssignment>> fetch(int page, int limit) async {
      final result = await context.read<AssetApi>().listAssignments(
        search: _search,
        status: _status,
        assetTypeId: _assetTypeId,
        branchId: _branchId,
        issueFrom: _activityRange == null ? null : _ymd(_activityRange!.start),
        issueTo: _activityRange == null ? null : _ymd(_activityRange!.end),
        page: page,
        limit: limit,
      );
      return PagedResult(result.data, result.total);
    }

    if (!context.useDataTable) {
      return PagedListView<AssetAssignment>(
        controller: _assignmentController,
        refreshKey: _refreshKey,
        pageSize: 50,
        padding: context.workforceBodyPadding,
        header: Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.md),
          child: _toolbar(filters, actions: _workspaceActions()),
        ),
        preserveHeaderInInitialStates: true,
        fetch: fetch,
        emptyBuilder: (_) => _empty('assignment'),
        errorBuilder: (_, _, retry) => _error(retry),
        itemBuilder: (_, assignment, _) => AssetAssignmentCard(
          assignment: assignment,
          onOpen: () => _openAssignment(assignment.id),
        ),
      );
    }
    return AppPagedDataTable<AssetAssignment>(
      controller: _assignmentController,
      refreshKey: _refreshKey,
      pageSize: 50,
      padding: context.workforceBodyPadding,
      minTableWidth: 1300,
      fetch: fetch,
      controlBand: _toolbar(filters, actions: _workspaceActions()),
      columnFilters: {
        3: filters[0],
        4: filters[1],
        6: filters[2],
        7: filters[3],
      },
      emptyBuilder: (_) => _empty('assignment'),
      errorBuilder: (_, _, retry) => _error(retry),
      columns: const [
        DataColumn(label: Text('EMP CODE')),
        DataColumn(label: Text('EMPLOYEE')),
        DataColumn(label: Text('ASSET CODE')),
        DataColumn(label: Text('ASSET TYPE')),
        DataColumn(label: Text('BRANCH')),
        DataColumn(label: Text('QTY'), numeric: true),
        DataColumn(label: Text('ISSUE DATE')),
        DataColumn(label: Text('STATUS')),
        DataColumn(label: Text('ACTION')),
      ],
      cellsBuilder: (_, assignment, _) => [
        DataCell(_tableText(assignment.employeeCode, strong: true)),
        DataCell(_tableText(assignment.employeeName)),
        DataCell(_tableText(assignment.assetCode)),
        DataCell(_tableText(assignment.assetTypeName)),
        DataCell(_tableText(assignment.branchName)),
        DataCell(Text(assetQuantity(assignment.quantity))),
        DataCell(Text(_date(assignment.issueDate))),
        DataCell(_statusChip(assignment.status)),
        DataCell(
          _openButton('Open assignment', () => _openAssignment(assignment.id)),
        ),
      ],
    );
  }

  Widget _requests(List<FilterSpec> filters) {
    Future<PagedResult<AssetRequest>> fetch(int page, int limit) async {
      final result = await context.read<AssetApi>().listRequests(
        search: _search,
        status: _status,
        requestType: _requestType,
        branchId: _branchId,
        requestedFrom: _activityRange == null
            ? null
            : _ymd(_activityRange!.start),
        requestedTo: _activityRange == null ? null : _ymd(_activityRange!.end),
        page: page,
        limit: limit,
      );
      return PagedResult(result.data, result.total);
    }

    if (!context.useDataTable) {
      return PagedListView<AssetRequest>(
        controller: _requestController,
        refreshKey: _refreshKey,
        pageSize: 50,
        padding: context.workforceBodyPadding,
        header: Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.md),
          child: _toolbar(filters, actions: _workspaceActions()),
        ),
        preserveHeaderInInitialStates: true,
        fetch: fetch,
        emptyBuilder: (_) => _empty('request'),
        errorBuilder: (_, _, retry) => _error(retry),
        itemBuilder: (_, request, _) => AssetRequestCard(
          request: request,
          onOpen: () => _openRequest(request.id),
        ),
      );
    }
    return AppPagedDataTable<AssetRequest>(
      controller: _requestController,
      refreshKey: _refreshKey,
      pageSize: 50,
      padding: context.workforceBodyPadding,
      minTableWidth: 1250,
      fetch: fetch,
      controlBand: _toolbar(filters, actions: _workspaceActions()),
      columnFilters: {
        2: filters[0],
        4: filters[1],
        5: filters[2],
        6: filters[3],
      },
      emptyBuilder: (_) => _empty('request'),
      errorBuilder: (_, _, retry) => _error(retry),
      columns: const [
        DataColumn(label: Text('EMP CODE')),
        DataColumn(label: Text('EMPLOYEE')),
        DataColumn(label: Text('REQUEST TYPE')),
        DataColumn(label: Text('ASSET CODE')),
        DataColumn(label: Text('BRANCH')),
        DataColumn(label: Text('REQUESTED ON')),
        DataColumn(label: Text('STATUS')),
        DataColumn(label: Text('ACTION')),
      ],
      cellsBuilder: (_, request, _) => [
        DataCell(_tableText(request.employeeCode, strong: true)),
        DataCell(_tableText(request.employeeName)),
        DataCell(Text(assetRequestTypeLabel(request.requestType))),
        DataCell(_tableText(request.assetCode)),
        DataCell(_tableText(request.branchName)),
        DataCell(Text(_date(request.createdAt))),
        DataCell(_statusChip(request.status)),
        DataCell(_openButton('Open request', () => _openRequest(request.id))),
      ],
    );
  }

  Widget _types(List<FilterSpec> filters) {
    Future<PagedResult<AssetType>> fetch(int page, int limit) async {
      final result = await context.read<AssetApi>().listTypes(
        search: _search,
        active: switch (_typeActive) {
          'active' => true,
          'retired' => false,
          _ => null,
        },
        trackingMode: _trackingMode,
        returnPolicy: _returnPolicy,
        page: page,
        limit: limit,
      );
      return PagedResult(result.data, result.total);
    }

    return PagedListView<AssetType>(
      controller: _typeController,
      refreshKey: _refreshKey,
      pageSize: 50,
      columnCount: context.useDataTable ? 2 : 1,
      padding: context.workforceBodyPadding,
      header: Padding(
        padding: const EdgeInsets.only(bottom: AppSpacing.md),
        child: _toolbar(filters, actions: _workspaceActions()),
      ),
      preserveHeaderInInitialStates: true,
      fetch: fetch,
      emptyBuilder: (_) => _empty('asset type'),
      errorBuilder: (_, _, retry) => _error(retry),
      itemBuilder: (_, type, _) => AssetTypeCard(
        type: type,
        onEdit: () => _openType(type),
        onDuplicate: () => _duplicateType(type),
        onToggleActive: () => _toggleType(type),
      ),
    );
  }

  Widget _tableText(String? value, {bool strong = false}) {
    final text = (value ?? '').trim();
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 190),
      child: Text(
        text.isEmpty ? '—' : text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: strong ? const TextStyle(fontWeight: FontWeight.w700) : null,
      ),
    );
  }

  Widget _statusChip(String status) => AppChip(
    label: assetStatusLabel(status),
    variant: assetStatusVariant(status),
    dense: true,
  );

  Widget _openButton(String tooltip, VoidCallback onPressed) => IconButton(
    tooltip: tooltip,
    onPressed: onPressed,
    icon: const Icon(Icons.chevron_right_rounded, size: 20),
  );

  String _date(DateTime? value) {
    final formatted = formatDate(value);
    return formatted.isEmpty ? '—' : formatted;
  }

  Widget _empty(String noun) {
    final constrained = _search.isNotEmpty || _hasFilters;
    return EmptyState(
      embedded: true,
      title: constrained ? 'No matching ${noun}s' : 'No ${noun}s yet',
      message: constrained
          ? 'Clear search or filters to see the full server-scoped list.'
          : _canWrite
          ? 'Use the available action to create the first $noun.'
          : 'No records are available in your branch scope.',
      actionLabel: constrained ? 'Clear filters' : null,
      onAction: constrained
          ? () {
              _searchDebounce?.cancel();
              _searchController.clear();
              setState(() {
                _search = '';
                _assetTypeId = null;
                _branchId = null;
                _trackingMode = null;
                _status = null;
                _requestType = null;
                _returnPolicy = null;
                _typeActive = null;
                _activityRange = null;
                _customColumns = const [];
                _visibleCustomColumnIds = <String>{};
                _fieldFilters = <String, Object?>{};
              });
            }
          : null,
    );
  }

  Widget _error(VoidCallback retry) => EmptyState(
    embedded: true,
    icon: Icons.cloud_off_rounded,
    title: 'Could not load assets',
    message: 'Check your connection and retry. Loaded content stays unchanged.',
    actionLabel: 'Retry',
    onAction: retry,
  );

  Future<void> _createAsset() async {
    final changed = await showAssetCreateSheet(context);
    if (changed == true && mounted) _refreshAfterMutation();
  }

  Future<void> _exportRegister() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final bytes = await context.read<AssetApi>().exportAssetsCsv(
        search: _search,
        assetTypeId: _assetTypeId,
        branchId: _branchId,
        trackingMode: _trackingMode,
        status: _status,
        updatedFrom: _activityRange == null
            ? null
            : _ymd(_activityRange!.start),
        updatedTo: _activityRange == null ? null : _ymd(_activityRange!.end),
        fieldFilters: _fieldFilters,
      );
      await saveBytes(
        name: 'Anvatrix-Asset-Register',
        bytes: bytes,
        ext: 'csv',
        mime: 'text/csv',
      );
      if (mounted) AppSnack.success(context, 'Asset register exported.');
    } catch (_) {
      if (mounted) {
        AppSnack.error(context, 'Could not export the asset register.');
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _openLabels() async {
    await showAssetLabelSheet(context);
  }

  AssetType? get _selectedAssetType {
    final id = _assetTypeId;
    if (id == null) return null;
    for (final type in _typeOptions) {
      if (type.id == id && (type.currentPublishedVersionId ?? '').isNotEmpty) {
        return type;
      }
    }
    return null;
  }

  Future<void> _openImport() async {
    final type = _selectedAssetType;
    if (type == null) {
      AppSnack.error(context, 'Select a published asset type first.');
      return;
    }
    final changed = await showAssetImportSheet(
      context,
      api: context.read<AssetApi>(),
      assetType: type,
      onOpenErrorCsv: _downloadImportErrors,
    );
    if (changed == true && mounted) _refreshAfterMutation();
  }

  Future<void> _openImportHistory() async {
    final changed = await showAssetImportHistorySheet(
      context,
      api: context.read<AssetApi>(),
      onOpenErrorCsv: _downloadImportErrors,
      onChanged: _refreshAfterMutation,
    );
    if (changed == true && mounted) _refreshAfterMutation();
  }

  Future<void> _downloadImportErrors(String importId) async {
    final bytes = await context.read<AssetApi>().importErrorCsv(importId);
    await saveBytes(
      name: 'Anvatrix-Asset-Import-Errors',
      bytes: bytes,
      ext: 'csv',
      mime: 'text/csv',
    );
    if (mounted) AppSnack.success(context, 'Import errors downloaded.');
  }

  void _changeAssetType(String? value) {
    setState(() {
      _assetTypeId = value;
      _customColumns = const [];
      _visibleCustomColumnIds = <String>{};
      _fieldFilters = <String, Object?>{};
    });
  }

  void _captureCustomColumns(List<AssetFieldDefinition> fields) {
    if (!mounted || _assetTypeId == null) return;
    final currentIds = _customColumns.map((field) => field.id).join('|');
    final nextIds = fields.map((field) => field.id).join('|');
    if (currentIds == nextIds) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _assetTypeId == null) return;
      setState(() {
        _customColumns = fields;
        if (_visibleCustomColumnIds.isEmpty) {
          _visibleCustomColumnIds = fields
              .where((field) => field.showInList)
              .map((field) => field.id)
              .toSet();
        } else {
          _visibleCustomColumnIds = _visibleCustomColumnIds
              .where(fields.map((field) => field.id).toSet().contains)
              .toSet();
        }
      });
    });
  }

  List<AssetFieldDefinition> get _visibleCustomColumns => _customColumns
      .where((field) => _visibleCustomColumnIds.contains(field.id))
      .toList();

  Future<void> _openRegisterView() async {
    if (_customColumns.isEmpty) return;
    final result = await showAssetRegisterViewSheet(
      context,
      fields: _customColumns,
      visibleColumnIds: _visibleCustomColumnIds,
      fieldFilters: _fieldFilters,
    );
    if (result == null || !mounted) return;
    setState(() {
      _visibleCustomColumnIds = result.visibleColumnIds;
      _fieldFilters = result.fieldFilters;
    });
  }

  String _customFieldDisplay(AssetFieldDefinition field, Object? value) {
    if ((field.type == AssetFieldType.image ||
            field.type == AssetFieldType.privateDocument) &&
        value is Iterable) {
      final names = value
          .map(
            (item) =>
                item is Map ? item['file_name'] ?? item['name'] ?? '' : item,
          )
          .map((item) => item.toString().trim())
          .where((item) => item.isNotEmpty)
          .toList();
      return names.isEmpty ? '—' : names.join(', ');
    }
    return DynamicSchemaValueFormatter.display(field, value, empty: '—');
  }

  Future<void> _issueAssets() async {
    final changed = await showAssetIssueLauncher(context);
    if (changed == true && mounted) _refreshAfterMutation();
  }

  Future<void> _openAsset(String id) async {
    final changed = await showAssetDetailSheet(
      context,
      assetId: id,
      readOnly: !_canWrite,
    );
    if (changed == true && mounted) _refreshAfterMutation();
  }

  Future<void> _openAssignment(String id) async {
    final changed = await showAssetAssignmentAdminSheet(
      context,
      assignmentId: id,
      readOnly: !_canWrite,
    );
    if (changed == true && mounted) _refreshAfterMutation();
  }

  Future<void> _openRequest(String id) async {
    final changed = await showAssetRequestDetailSheet(
      context,
      requestId: id,
      readOnly: !_canWrite,
    );
    if (changed == true && mounted) _refreshAfterMutation();
  }

  Future<void> _openRecovery(String id) async {
    final changed = await showAssetRecoveryAdminSheet(
      context,
      recoveryId: id,
      readOnly: !_canWrite,
    );
    if (changed == true && mounted) _refreshAfterMutation();
  }

  Future<void> _openType(AssetType? type) async {
    if (!_canWrite) return;
    final changed = await showAssetTypeBuilder(context, assetType: type);
    if (changed == true && mounted) _refreshAfterMutation();
  }

  Future<void> _duplicateType(AssetType type) async {
    final input = await showAppFormDialog<_DuplicateAssetTypeInput>(
      context,
      child: _DuplicateAssetTypeDialog(type: type),
    );
    if (input == null || !mounted) return;
    try {
      await context.read<AssetApi>().duplicateType(
        type.id,
        name: input.name,
        typeCode: input.typeCode,
        codePrefix: input.codePrefix,
      );
      if (!mounted) return;
      AppSnack.success(context, 'Asset type duplicated as a new draft.');
      _refreshAfterMutation();
    } catch (_) {
      if (mounted) {
        AppSnack.error(
          context,
          'Could not duplicate this type. Check that the type code is unique.',
        );
      }
    }
  }

  Future<void> _toggleType(AssetType type) async {
    final activate = !type.isActive;
    final confirmation = await showAppConfirm(
      context,
      title: activate ? 'Activate asset type' : 'Deactivate asset type',
      message: activate
          ? 'Make ${type.name} available for new assets and assignments?'
          : 'Existing records and history remain available, but this type cannot be used for new assets while inactive.',
      confirmLabel: activate ? 'Activate' : 'Deactivate',
      danger: !activate,
      icon: activate ? Icons.toggle_on_outlined : Icons.toggle_off_outlined,
    );
    if (!confirmation.confirmed || !mounted) return;
    try {
      final api = context.read<AssetApi>();
      final revision = type.draftRevision ?? 0;
      final liveType = revision > 0 ? type : await api.getType(type.id);
      await api.setTypeActive(
        type.id,
        activate,
        expectedRevision: liveType.draftRevision ?? 1,
      );
      if (!mounted) return;
      AppSnack.success(
        context,
        activate ? 'Asset type activated.' : 'Asset type deactivated.',
      );
      _refreshAfterMutation();
    } catch (_) {
      if (mounted) {
        AppSnack.error(
          context,
          'This type changed in another session. Refresh and try again.',
        );
      }
    }
  }

  void _refreshAfterMutation() {
    _activeController.refresh();
    _loadSummary(silent: true);
    _loadFilterOptions();
  }
}

Future<T?> _bestEffort<T>(Future<T> request) async {
  try {
    return await request;
  } catch (_) {
    return null;
  }
}

class _DuplicateAssetTypeInput {
  const _DuplicateAssetTypeInput({
    required this.name,
    required this.typeCode,
    required this.codePrefix,
  });

  final String name;
  final String typeCode;
  final String codePrefix;
}

class _DuplicateAssetTypeDialog extends StatefulWidget {
  const _DuplicateAssetTypeDialog({required this.type});

  final AssetType type;

  @override
  State<_DuplicateAssetTypeDialog> createState() =>
      _DuplicateAssetTypeDialogState();
}

class _DuplicateAssetTypeDialogState extends State<_DuplicateAssetTypeDialog> {
  late final TextEditingController _name = TextEditingController(
    text: '${widget.type.name} copy',
  );
  late final TextEditingController _code = TextEditingController(
    text: '${widget.type.code}_COPY',
  );
  late final TextEditingController _prefix = TextEditingController(
    text: _suggestedPrefix(widget.type),
  );
  String? _nameError;
  String? _codeError;
  String? _prefixError;

  static String _suggestedPrefix(AssetType type) {
    final source = (type.codePrefix ?? type.code)
        .replaceAll(RegExp('[^A-Za-z0-9]'), '')
        .toUpperCase();
    final candidate = '${source.isEmpty ? 'ASSET' : source}C';
    return candidate.length > 16 ? candidate.substring(0, 16) : candidate;
  }

  @override
  void dispose() {
    _name.dispose();
    _code.dispose();
    _prefix.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _name.text.trim();
    final code = _code.text.trim();
    final prefix = _prefix.text.trim();
    final validCode = RegExp(r'^[A-Za-z][A-Za-z0-9_-]*$');
    setState(() {
      _nameError = name.isEmpty || name.length > 120
          ? 'Enter a name up to 120 characters.'
          : null;
      _codeError = code.isEmpty || code.length > 40 || !validCode.hasMatch(code)
          ? 'Use up to 40 letters, numbers, hyphens or underscores.'
          : null;
      _prefixError = prefix.length > 16
          ? 'Code prefix can contain up to 16 characters.'
          : null;
    });
    if (_nameError != null || _codeError != null || _prefixError != null) {
      return;
    }
    Navigator.of(context).pop(
      _DuplicateAssetTypeInput(name: name, typeCode: code, codePrefix: prefix),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Duplicate ${widget.type.name}',
            style: TextStyle(
              color: context.colors.textPrimary,
              fontSize: context.sectionTitleSize,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            'Fields and options are copied into a new editable draft.',
            style: TextStyle(color: context.colors.textSecondary),
          ),
          const SizedBox(height: AppSpacing.lg),
          AppTextField(
            controller: _name,
            label: 'Type name *',
            icon: Icons.category_outlined,
            errorText: _nameError,
          ),
          const SizedBox(height: AppSpacing.md),
          AppTextField(
            controller: _code,
            label: 'Stable type code *',
            icon: Icons.code_rounded,
            errorText: _codeError,
          ),
          const SizedBox(height: AppSpacing.md),
          AppTextField(
            controller: _prefix,
            label: 'Asset code prefix',
            icon: Icons.tag_outlined,
            errorText: _prefixError,
          ),
          const SizedBox(height: AppSpacing.lg),
          Row(
            children: [
              Expanded(
                child: AppButton(
                  label: 'Cancel',
                  variant: AppButtonVariant.secondary,
                  keepLabelOnMobile: true,
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: AppButton(
                  label: 'Create draft',
                  icon: Icons.copy_outlined,
                  keepLabelOnMobile: true,
                  onPressed: _submit,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
