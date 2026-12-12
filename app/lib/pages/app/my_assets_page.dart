import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/auto_refresh.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/asset_management.dart';
import '../../services/asset_api.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_confirm.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/asset_guides.dart';
import '../../widgets/asset_request_sheet.dart';
import '../../widgets/asset_request_admin_sheet.dart';
import '../../widgets/asset_ui.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/filter_toolbar.dart';
import '../../widgets/page_header.dart';
import '../../widgets/paged_list_view.dart';
import '../../widgets/stat_grid.dart';
import '../../widgets/my_asset_detail_sheets.dart';
import 'app_shell.dart';

enum _MyAssetView { assignments, requests, recoveries }

/// The page-level header inset. Carries `context.workforceHeaderPadding` — the
/// W4 workforce body contract (`D-401`) — the gutter the header shares with the
/// assignment / request / recovery list below it. Tests read the inset through
/// this key.
const Key myAssetsHeaderKey = ValueKey<String>('my-assets-header');

/// Employee self-service surface for custody acknowledgement, lifecycle
/// requests and recovery responses.
class MyAssetsPage extends StatefulWidget {
  const MyAssetsPage({
    super.key,
    this.assignmentId,
    this.requestId,
    this.recoveryId,
  });

  final String? assignmentId;
  final String? requestId;
  final String? recoveryId;

  @override
  State<MyAssetsPage> createState() => _MyAssetsPageState();
}

class _MyAssetsPageState extends State<MyAssetsPage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  final _assignmentController = PagedListController();
  final _requestController = PagedListController();
  final _recoveryController = PagedListController();
  final _searchController = TextEditingController();
  Timer? _searchDebounce;

  _MyAssetView _view = _MyAssetView.assignments;
  AssetMetrics _metrics = const AssetMetrics();
  int _recoveryCount = 0;
  bool _metricsLoading = true;
  bool _refreshing = false;
  bool _initialEntityOpened = false;
  String _search = '';
  String? _status;

  @override
  void initState() {
    super.initState();
    _searchController.addListener(_onSearchChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _loadMetrics();
      startAutoRefresh();
      _openInitialEntity();
    });
  }

  @override
  void didUpdateWidget(covariant MyAssetsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.assignmentId != widget.assignmentId ||
        oldWidget.requestId != widget.requestId ||
        oldWidget.recoveryId != widget.recoveryId) {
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
    _assignmentController.dispose();
    _requestController.dispose();
    _recoveryController.dispose();
    super.dispose();
  }

  @override
  String? get realtimeResource => 'assets';

  @override
  Future<void> onAutoRefresh() async {
    if (_refreshing) return;
    await _loadMetrics(silent: true);
    _activeController.refresh();
  }

  PagedListController get _activeController => switch (_view) {
    _MyAssetView.assignments => _assignmentController,
    _MyAssetView.requests => _requestController,
    _MyAssetView.recoveries => _recoveryController,
  };

  void _onSearchChanged() {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      final next = _searchController.text.trim();
      if (next != _search) setState(() => _search = next);
    });
  }

  Future<void> _loadMetrics({bool silent = false}) async {
    if (_refreshing) return;
    setState(() {
      _refreshing = true;
      if (!silent) _metricsLoading = true;
    });
    try {
      final api = context.read<AssetApi>();
      final results = await Future.wait<Object>([
        api.metrics(ownOnly: true),
        api.listRecoveries(ownOnly: true, page: 1, limit: 1),
      ]);
      if (!mounted) return;
      setState(() {
        _metrics = results[0] as AssetMetrics;
        _recoveryCount = (results[1] as AssetPage<AssetRecovery>).total;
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

  Future<void> _openInitialEntity() async {
    if (!mounted || _initialEntityOpened) return;
    final assignmentId = widget.assignmentId?.trim() ?? '';
    final requestId = widget.requestId?.trim() ?? '';
    final recoveryId = widget.recoveryId?.trim() ?? '';
    if (assignmentId.isEmpty && requestId.isEmpty && recoveryId.isEmpty) {
      return;
    }
    _initialEntityOpened = true;
    bool? changed;
    if (assignmentId.isNotEmpty) {
      if (_view != _MyAssetView.assignments) {
        setState(() => _view = _MyAssetView.assignments);
      }
      changed = await showMyAssetAssignmentDetailSheet(
        context,
        assignmentId: assignmentId,
      );
    } else if (requestId.isNotEmpty) {
      if (_view != _MyAssetView.requests) {
        setState(() => _view = _MyAssetView.requests);
      }
      changed = await showAssetRequestDetailSheet(
        context,
        requestId: requestId,
        readOnly: true,
      );
    } else if (recoveryId.isNotEmpty) {
      if (_view != _MyAssetView.recoveries) {
        setState(() => _view = _MyAssetView.recoveries);
      }
      changed = await showMyAssetRecoveryDetailSheet(
        context,
        recoveryId: recoveryId,
      );
    }
    if (changed == true && mounted) await _refreshAll();
  }

  void _changeView(_MyAssetView value) {
    if (value == _view) return;
    setState(() {
      _view = value;
      _status = null;
      _search = '';
      _searchController.clear();
    });
  }

  List<FilterSpec> _filters() => [
    FilterSpec(
      label: 'Status',
      allLabel: 'All statuses',
      icon: Icons.toggle_on_outlined,
      value: _status,
      options: switch (_view) {
        _MyAssetView.assignments => const [
          AppSearchableItem<String?>(
            'pending_acknowledgement',
            'Pending acknowledgement',
          ),
          AppSearchableItem<String?>('active', 'Active'),
          AppSearchableItem<String?>('return_pending', 'Return pending'),
          AppSearchableItem<String?>(
            'replacement_pending',
            'Replacement pending',
          ),
          AppSearchableItem<String?>('closed', 'Closed'),
        ],
        _MyAssetView.requests => const [
          AppSearchableItem<String?>('pending', 'Pending'),
          AppSearchableItem<String?>('approved', 'Approved'),
          AppSearchableItem<String?>('rejected', 'Rejected'),
          AppSearchableItem<String?>('fulfilled', 'Fulfilled'),
          AppSearchableItem<String?>('cancelled', 'Cancelled'),
        ],
        _MyAssetView.recoveries => const [
          AppSearchableItem<String?>('proposed', 'Proposed'),
          AppSearchableItem<String?>('acknowledged', 'Acknowledged'),
          AppSearchableItem<String?>('disputed', 'Disputed'),
          AppSearchableItem<String?>('approved', 'Approved'),
          AppSearchableItem<String?>('waived', 'Waived'),
          AppSearchableItem<String?>('settled', 'Settled'),
        ],
      },
      onChanged: (value) => setState(() => _status = value),
    ),
  ];

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'my-assets',
      floatingActionButton: FilterFab(
        filters: _filters(),
        heroTag: 'my-assets-filter-fab',
      ),
      // ONE scroll owner, as before: the header block scrolls with the cards.
      // The W4 siblings pin their header above an `Expanded` list instead, and
      // measured here that structure overflows this page's header — a title
      // row, four stat tiles, the section switcher AND the filter toolbar — by
      // 112px at 844x390 and 40px at 320x480. Keeping one scroll owner costs
      // nothing against the contract: the header carries
      // `workforceHeaderPadding` itself and the cards carry the same gutter
      // (`_bodyGutter`), so the page title and the cards still start at one x.
      child: _list(),
    );
  }

  /// The body's horizontal gutter — the same number the header block spends,
  /// spent per card because the list's own `padding` would otherwise stack on
  /// top of the header's (the header is a child of this list, not a sibling).
  Widget _bodyGutter(Widget child) => Padding(
    padding: EdgeInsets.symmetric(horizontal: context.workforceGutterX),
    child: child,
  );

  /// What the list itself is padded by: no gutter (the header and the cards
  /// each own it) and no top pad (the header block spent it), closing with the
  /// body's bottom pad from the contract.
  EdgeInsets get _listPadding => EdgeInsets.only(bottom: context.workforcePadY);

  Widget _list() => switch (_view) {
    _MyAssetView.assignments => PagedListView<AssetAssignment>(
      key: const ValueKey('my-assets-assignments'),
      controller: _assignmentController,
      refreshKey: '$_search|$_status',
      pageSize: 50,
      padding: _listPadding,
      header: _header(),
      preserveHeaderInInitialStates: true,
      fetch: _fetchAssignments,
      emptyBuilder: (_) => _bodyGutter(_empty()),
      errorBuilder: (_, _, retry) => _bodyGutter(_error(retry)),
      itemBuilder: (_, assignment, _) => _bodyGutter(
        AssetAssignmentCard(
          assignment: assignment,
          onOpen: () => _openAssignment(assignment.id),
          secondaryAction: assignment.acknowledgementPending
              ? AppButton(
                  label: 'Report issue',
                  icon: Icons.report_problem_outlined,
                  variant: AppButtonVariant.secondary,
                  onPressed: () => _respondHandover(assignment, false),
                )
              : null,
          primaryAction: assignment.acknowledgementPending
              ? AppButton(
                  label: 'Acknowledge',
                  icon: Icons.task_alt_rounded,
                  onPressed: () => _respondHandover(assignment, true),
                )
              : assignment.isOpen
              ? AppButton(
                  label: 'Raise request',
                  icon: Icons.support_agent_outlined,
                  onPressed: () => _request(assignment, null),
                )
              : null,
        ),
      ),
    ),
    _MyAssetView.requests => PagedListView<AssetRequest>(
      key: const ValueKey('my-assets-requests'),
      controller: _requestController,
      refreshKey: '$_search|$_status',
      pageSize: 50,
      padding: _listPadding,
      header: _header(),
      preserveHeaderInInitialStates: true,
      fetch: _fetchRequests,
      emptyBuilder: (_) => _bodyGutter(_empty()),
      errorBuilder: (_, _, retry) => _bodyGutter(_error(retry)),
      itemBuilder: (_, request, _) => _bodyGutter(
        AssetRequestCard(
          request: request,
          onOpen: () => _openRequest(request.id),
          actions: [
            if (request.status == 'pending')
              AppButton(
                label: 'Cancel request',
                icon: Icons.close_rounded,
                variant: AppButtonVariant.secondary,
                onPressed: () => _cancelRequest(request),
              ),
          ],
        ),
      ),
    ),
    _MyAssetView.recoveries => PagedListView<AssetRecovery>(
      key: const ValueKey('my-assets-recoveries'),
      controller: _recoveryController,
      refreshKey: '$_status',
      pageSize: 50,
      padding: _listPadding,
      header: _header(),
      preserveHeaderInInitialStates: true,
      fetch: _fetchRecoveries,
      emptyBuilder: (_) => _bodyGutter(_empty()),
      errorBuilder: (_, _, retry) => _bodyGutter(_error(retry)),
      itemBuilder: (_, recovery, _) => _bodyGutter(
        AssetRecoveryCard(
          recovery: recovery,
          onOpen: () => _openRecovery(recovery.id),
          actions: [
            if (recovery.status == 'proposed') ...[
              AppButton(
                label: 'Dispute',
                icon: Icons.report_problem_outlined,
                variant: AppButtonVariant.secondary,
                onPressed: () => _respondRecovery(recovery, false),
              ),
              AppButton(
                label: 'Acknowledge',
                icon: Icons.task_alt_rounded,
                onPressed: () => _respondRecovery(recovery, true),
              ),
            ],
          ],
        ),
      ),
    ),
  };

  Widget _header() {
    return Padding(
      key: myAssetsHeaderKey,
      // `D-401` — the W4 workforce body contract, NOT the bare `AppSpacing.lg /
      // md / xxl` the three lists used to carry. My assets is a phone-only
      // screen (`90:688` / DARK `93:1980`, both at 390), so the MOBILE row is
      // the frame-backed one — and the Today family's independently measured
      // body (pad 16, gap 12) came out identical to the workforce family's
      // mobile row, which is why one getter set serves both. Above 600 these
      // give the wave's 28 / 24 / 16: convention-backed rather than
      // frame-backed, and right, because the app really does render this route
      // in a desktop window inside the nav shell, where a 16px gutter would sit
      // wrong beside every other adopted screen.
      padding: context.workforceHeaderPadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeaderRow(
            title: Text(
              'My Assets',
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
                onPressed: () => showMyAssetsGuide(context),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          StatGrid(
            children: [
              StatTile(
                label: 'Active assignments',
                value: _metricsLoading ? '—' : '${_metrics.activeAssignments}',
                color: AppColors.success,
                icon: Icons.assignment_ind_outlined,
              ),
              StatTile(
                label: 'Pending acknowledgements',
                value: _metricsLoading
                    ? '—'
                    : '${_metrics.pendingAcknowledgements}',
                color: AppColors.warning,
                icon: Icons.schedule_rounded,
              ),
              StatTile(
                label: 'Open requests',
                value: _metricsLoading ? '—' : '${_metrics.openRequests}',
                color: AppColors.primary,
                icon: Icons.support_agent_outlined,
              ),
              StatTile(
                label: 'Recovery records',
                value: _metricsLoading ? '—' : '$_recoveryCount',
                color: AppColors.tertiary,
                icon: Icons.currency_rupee_rounded,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          AssetSectionSwitcher<_MyAssetView>(
            value: _view,
            options: const [
              AssetSectionOption(
                value: _MyAssetView.assignments,
                label: 'Assignments',
                icon: Icons.assignment_ind_outlined,
              ),
              AssetSectionOption(
                value: _MyAssetView.requests,
                label: 'Requests',
                icon: Icons.support_agent_outlined,
              ),
              AssetSectionOption(
                value: _MyAssetView.recoveries,
                label: 'Recoveries',
                icon: Icons.currency_rupee_rounded,
              ),
            ],
            onChanged: _changeView,
          ),
          const SizedBox(height: AppSpacing.md),
          FilterToolbar(
            searchController: _view == _MyAssetView.recoveries
                ? null
                : _searchController,
            searchHint: switch (_view) {
              _MyAssetView.assignments => 'Search asset code or type',
              _MyAssetView.requests => 'Search requests',
              _MyAssetView.recoveries => 'Search',
            },
            filters: _filters(),
            externalCompactFilterTrigger: true,
          ),
        ],
      ),
    );
  }

  Future<PagedResult<AssetAssignment>> _fetchAssignments(
    int page,
    int limit,
  ) async {
    final result = await context.read<AssetApi>().listAssignments(
      ownOnly: true,
      search: _search,
      status: _status,
      page: page,
      limit: limit,
    );
    return PagedResult(result.data, result.total);
  }

  Future<PagedResult<AssetRequest>> _fetchRequests(int page, int limit) async {
    final result = await context.read<AssetApi>().listRequests(
      ownOnly: true,
      search: _search,
      status: _status,
      page: page,
      limit: limit,
    );
    return PagedResult(result.data, result.total);
  }

  Future<PagedResult<AssetRecovery>> _fetchRecoveries(
    int page,
    int limit,
  ) async {
    final result = await context.read<AssetApi>().listRecoveries(
      ownOnly: true,
      status: _status,
      page: page,
      limit: limit,
    );
    return PagedResult(result.data, result.total);
  }

  Widget _empty() => EmptyState(
    title: _status != null || _search.isNotEmpty
        ? 'No matching records'
        : switch (_view) {
            _MyAssetView.assignments => 'No asset assignments',
            _MyAssetView.requests => 'No asset requests',
            _MyAssetView.recoveries => 'No asset recoveries',
          },
    message: _status != null || _search.isNotEmpty
        ? 'Clear the active search or status filter.'
        : switch (_view) {
            _MyAssetView.assignments =>
              'Your assigned company assets will appear here.',
            _MyAssetView.requests =>
              'Requests raised from an assignment will appear here.',
            _MyAssetView.recoveries =>
              'Any proposed or applied recovery will appear here.',
          },
  );

  Widget _error(VoidCallback retry) => EmptyState(
    icon: Icons.cloud_off_outlined,
    title: 'My Assets could not load',
    message: 'Check your connection and retry.',
    actionLabel: 'Retry',
    onAction: retry,
  );

  Future<void> _respondHandover(
    AssetAssignment assignment,
    bool acknowledge,
  ) async {
    final result = await showAppConfirm(
      context,
      title: acknowledge ? 'Acknowledge handover' : 'Report handover issue',
      message: acknowledge
          ? 'Confirm that ${assignment.assetCode} was received in the recorded condition.'
          : 'Describe what is incorrect or damaged in this handover.',
      confirmLabel: acknowledge ? 'Acknowledge' : 'Submit issue',
      danger: !acknowledge,
      requireNote: !acknowledge,
      noteLabel: 'Issue details',
      noteHint: 'Describe the discrepancy or damage',
      icon: acknowledge
          ? Icons.task_alt_rounded
          : Icons.report_problem_outlined,
    );
    if (!result.confirmed || !mounted) return;
    try {
      await context.read<AssetApi>().acknowledgeAssignment(
        assignment.id,
        expectedRevision: assignment.revision,
        response: acknowledge ? 'acknowledge' : 'dispute',
        note: result.note,
      );
      if (!mounted) return;
      AppSnack.success(
        context,
        acknowledge ? 'Asset handover acknowledged.' : 'Handover issue sent.',
      );
      await _refreshAll();
    } catch (_) {
      if (mounted) {
        AppSnack.error(context, 'Could not update the handover. Try again.');
      }
    }
  }

  Future<void> _openAssignment(String id) async {
    final changed = await showMyAssetAssignmentDetailSheet(
      context,
      assignmentId: id,
    );
    if (changed == true && mounted) await _refreshAll();
  }

  Future<void> _openRequest(String id) async {
    final changed = await showAssetRequestDetailSheet(
      context,
      requestId: id,
      readOnly: true,
    );
    if (changed == true && mounted) await _refreshAll();
  }

  Future<void> _openRecovery(String id) async {
    final changed = await showMyAssetRecoveryDetailSheet(
      context,
      recoveryId: id,
    );
    if (changed == true && mounted) await _refreshAll();
  }

  Future<void> _request(AssetAssignment assignment, String? type) async {
    final changed = await showEmployeeAssetRequestSheet(
      context,
      assignment: assignment,
      initialRequestType: type,
    );
    if (changed == true) await _refreshAll();
  }

  Future<void> _cancelRequest(AssetRequest request) async {
    final result = await showAppConfirm(
      context,
      title: 'Cancel request',
      message:
          'Cancel this ${assetRequestTypeLabel(request.requestType)} request?',
      confirmLabel: 'Cancel request',
      danger: true,
      icon: Icons.cancel_outlined,
    );
    if (!result.confirmed || !mounted) return;
    try {
      await context.read<AssetApi>().cancelRequest(
        request.id,
        expectedRevision: request.revision,
      );
      if (!mounted) return;
      AppSnack.success(context, 'Request cancelled.');
      await _refreshAll();
    } catch (_) {
      if (mounted) {
        AppSnack.error(context, 'Could not cancel the request. Try again.');
      }
    }
  }

  Future<void> _respondRecovery(
    AssetRecovery recovery,
    bool acknowledge,
  ) async {
    final result = await showAppConfirm(
      context,
      title: acknowledge ? 'Acknowledge recovery' : 'Dispute recovery',
      message: acknowledge
          ? 'Confirm that you have reviewed this asset recovery proposal.'
          : 'Explain why the amount or incident details are incorrect.',
      confirmLabel: acknowledge ? 'Acknowledge' : 'Submit dispute',
      danger: !acknowledge,
      requireNote: !acknowledge,
      noteLabel: 'Dispute reason',
      noteHint: 'Enter the reason for your dispute',
      icon: acknowledge
          ? Icons.task_alt_rounded
          : Icons.report_problem_outlined,
    );
    if (!result.confirmed || !mounted) return;
    try {
      await context.read<AssetApi>().respondToRecovery(
        recovery.id,
        expectedRevision: recovery.revision,
        acknowledge: acknowledge,
        note: result.note,
      );
      if (!mounted) return;
      AppSnack.success(
        context,
        acknowledge ? 'Recovery acknowledged.' : 'Recovery dispute submitted.',
      );
      await _refreshAll();
    } on DioException catch (error) {
      if (!mounted) return;
      AppSnack.error(
        context,
        AssetApi.errorCode(error) == 'recovery_locked'
            ? 'This recovery can no longer be changed.'
            : 'Could not update the recovery. Try again.',
      );
    }
  }

  Future<void> _refreshAll() async {
    _assignmentController.refresh();
    _requestController.refresh();
    _recoveryController.refresh();
    await _loadMetrics(silent: true);
  }
}
