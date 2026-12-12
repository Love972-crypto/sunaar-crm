import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/responsive.dart';
import '../../core/theme.dart';
import '../../models/branch.dart';
import '../../models/movement_request.dart';
import '../../services/branch_api.dart';
import '../../services/movement_api.dart';
import '../../services/realtime_service.dart';
import '../../state/app_state.dart';
import '../../state/movement_live_controller.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/employee_label.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/filter_toolbar.dart';
import '../../widgets/movement_live_map.dart';
import '../../widgets/movement_ui.dart';
import '../../widgets/stat_grid.dart';
import 'app_shell.dart';
import 'sheets.dart';

/// The page-level header inset — W4 workforce body contract
/// (`context.workforceHeaderPadding`, Figma Live map Desktop `92:739` /
/// Tablet `93:1059`). Keyed so the render test can read the resolved gutter.
const Key movementLiveHeaderKey = ValueKey<String>('movement-live-header');

/// Operational live board. SSE invalidates RBAC REST views immediately, while
/// independent recovery timers keep the board and selected route convergent.
class MovementLivePage extends StatefulWidget {
  const MovementLivePage({super.key});

  @override
  State<MovementLivePage> createState() => _MovementLivePageState();
}

class _MovementLivePageState extends State<MovementLivePage>
    with WidgetsBindingObserver {
  MovementLiveController? _controller;
  List<Branch> _branches = const [];
  bool _didInit = false;
  bool _isAdmin = false;
  final GlobalKey _mapPanelKey = GlobalKey();

  MovementLiveController get _live => _controller!;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didInit) return;
    _didInit = true;
    final role = context.read<AppState>().currentUser?.role ?? '';
    _isAdmin = role == 'super_admin' || role == 'admin';
    final controller = MovementLiveController(
      context.read<MovementApi>(),
      RealtimeService.instance.changes,
    );
    _controller = controller;
    controller.addListener(_onLiveChanged);
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadBranches());
    controller.start();
  }

  void _onLiveChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _controller?.setForeground(state == AppLifecycleState.resumed);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller?.removeListener(_onLiveChanged);
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _loadBranches() async {
    if (!_isAdmin) return;
    try {
      final page = await context.read<BranchApi>().list(
        active: true,
        limit: 200,
      );
      if (mounted) setState(() => _branches = page.items);
    } catch (_) {
      // Filtering convenience only; the server still applies the caller scope.
    }
  }

  Future<void> _refreshAll() async {
    final live = _live;
    await Future.wait([
      live.refreshBoard(),
      if (live.selectedTrip != null) live.refreshSelected(),
    ]);
  }

  List<FilterSpec> _filters() {
    final live = _live;
    return [
      if (_isAdmin)
        FilterSpec(
          label: 'Branch',
          allLabel: 'All branches',
          icon: Icons.apartment_outlined,
          value: live.branchId,
          options: [
            for (final branch in _branches)
              AppSearchableItem<String?>(branch.id, branch.name),
          ],
          onChanged: (value) => unawaited(live.setBranch(value)),
        ),
      if (live.trips.isNotEmpty)
        FilterSpec(
          label: 'Employee route',
          allLabel: 'Show all employees',
          icon: Icons.person_pin_circle_outlined,
          value: live.selectedRequestId,
          options: [
            for (final trip in live.trips)
              AppSearchableItem<String?>(trip.requestId, _employeeOption(trip)),
          ],
          onChanged: (value) {
            if (value == null) {
              live.clearSelection();
              return;
            }
            for (final trip in live.trips) {
              if (trip.requestId == value) {
                _selectTrip(trip, revealMap: context.isCompact);
                return;
              }
            }
          },
        ),
    ];
  }

  String _employeeOption(MovementLiveTrip trip) {
    final parts = <String>[
      if ((trip.employeeCode ?? '').trim().isNotEmpty)
        trip.employeeCode!.trim(),
      (trip.employeeName ?? 'Employee').trim(),
      if ((trip.branchName ?? '').trim().isNotEmpty) trip.branchName!.trim(),
    ];
    return parts.join(' · ');
  }

  void _selectTrip(MovementLiveTrip trip, {required bool revealMap}) {
    unawaited(_live.selectTrip(trip));
    if (!revealMap) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final mapContext = _mapPanelKey.currentContext;
      if (!mounted || mapContext == null) return;
      final media = MediaQuery.of(context);
      unawaited(
        Scrollable.ensureVisible(
          mapContext,
          duration: media.disableAnimations || media.accessibleNavigation
              ? Duration.zero
              : const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
          alignment: 0.08,
        ),
      );
    });
  }

  Future<void> _openDetails(MovementLiveTrip trip) async {
    await openMovementSheet(
      context,
      trip.requestId,
      onChanged: () {
        unawaited(_live.refreshBoard(silent: true));
        if (_live.selectedRequestId == trip.requestId) {
          unawaited(_live.refreshSelected(silent: true));
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final live = _controller;
    final readyForFilters =
        live != null &&
        !(live.initialLoading && live.trips.isEmpty) &&
        !(live.boardError != null && live.trips.isEmpty);
    final filters = readyForFilters ? _filters() : const <FilterSpec>[];
    return AppShell(
      activeNav: 'movement-live',
      floatingActionButton: context.useCompactDataFilters && filters.isNotEmpty
          ? FilterFab(filters: filters, heroTag: 'movement-live-filters')
          : null,
      child: _body(),
    );
  }

  Widget _body() {
    final live = _controller;
    if (live == null || (live.initialLoading && live.trips.isEmpty)) {
      return const BrandLoadingView();
    }
    if (live.boardError != null && live.trips.isEmpty) {
      return AppErrorState(
        message: live.boardError!,
        onRetry: live.refreshBoard,
      );
    }
    final trips = live.trips;
    return RefreshIndicator(
      onRefresh: _refreshAll,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        // The page-level inset lives on the header/body Paddings below
        // (W4 workforce body contract), not on the scroll view.
        padding: EdgeInsets.zero,
        children: [
          AttendanceContent(
            horizontalPadding: 0,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  key: movementLiveHeaderKey,
                  padding: context.workforceHeaderPadding,
                  child: MovementPageHeader(
                    title: 'Live map',
                    icon: Icons.radar_rounded,
                    countLabel: '${trips.length} active',
                    actions: [
                      AppButton(
                        label: 'Refresh',
                        icon: Icons.refresh_rounded,
                        variant: AppButtonVariant.secondary,
                        forceIconOnly: context.isCompact,
                        loading: live.boardRefreshing,
                        onPressed: live.boardRefreshing ? null : _refreshAll,
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: context.workforceBodyPadding,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const MovementWorkspaceNav(active: 'movement-live'),
                      const SizedBox(height: AppSpacing.md),
                      const MovementWorkflowStrip(currentStep: 2),
                      const SizedBox(height: AppSpacing.md),
                      _stats(trips),
                      if (live.boardDelayed) ...[
                        const SizedBox(height: AppSpacing.md),
                        MovementNextAction(
                          title: 'Live board refresh is delayed',
                          message: live.lastBoardSuccessAt == null
                              ? 'Retry to confirm the current employee positions.'
                              : 'Showing the last successful board from ${_ago(live.lastBoardSuccessAt)}.',
                          icon: Icons.sync_problem_outlined,
                          accent: AppColors.warning,
                          action: AppButton(
                            label: 'Retry',
                            icon: Icons.refresh_rounded,
                            variant: AppButtonVariant.secondary,
                            forceIconOnly: context.isCompact,
                            onPressed: live.refreshBoard,
                          ),
                        ),
                      ],
                      const SizedBox(height: AppSpacing.md),
                      _workspace(trips),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _stats(List<MovementLiveTrip> trips) {
    final fresh = trips.where((trip) {
      final last = trip.lastPointAt ?? trip.lastRecordedAt;
      return last != null &&
          _live.currentTime.difference(last.toUtc()).inMinutes < 2 &&
          !_needsIntegrityReview(trip);
    }).length;
    final noFix = trips
        .where(
          (trip) => trip.lastPointAt == null && trip.lastRecordedAt == null,
        )
        .length;
    final stale = trips.length - fresh - noFix;
    final integrityReview = trips.where(_needsIntegrityReview).length;
    final branches = trips
        .map((trip) => (trip.branchName ?? '').trim())
        .where((name) => name.isNotEmpty)
        .toSet()
        .length;
    return StatGrid(
      children: [
        StatTile(
          label: 'Active trips',
          value: '${trips.length}',
          color: AppColors.accentBlue,
          icon: Icons.route_outlined,
          caption: 'Currently tracking',
        ),
        StatTile(
          label: 'Fresh GPS',
          value: '$fresh',
          color: AppColors.success,
          icon: Icons.gps_fixed_rounded,
          caption: 'Updated under 2 min',
        ),
        StatTile(
          label: 'Needs attention',
          value: '${stale + noFix}',
          color: stale + noFix > 0 ? AppColors.warning : AppColors.success,
          icon: Icons.gps_off_rounded,
          caption: integrityReview > 0
              ? '$integrityReview location integrity ${integrityReview == 1 ? 'flag' : 'flags'}'
              : noFix > 0
              ? '$noFix without a GPS fix'
              : 'Stale or offline',
        ),
        StatTile(
          label: 'Branches',
          value: '$branches',
          color: AppColors.accentViolet,
          icon: Icons.apartment_outlined,
          caption: _live.branchId == null ? 'Current scope' : 'Filtered scope',
        ),
      ],
    );
  }

  Widget _workspace(List<MovementLiveTrip> trips) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 1024;
        if (!wide) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              KeyedSubtree(
                key: _mapPanelKey,
                child: _mapPanel(
                  trips,
                  mapHeight: constraints.maxWidth < 600 ? 320 : 400,
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              _mobileTrips(trips),
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              flex: 3,
              child: KeyedSubtree(
                key: _mapPanelKey,
                child: _mapPanel(
                  trips,
                  mapHeight: double.infinity,
                  totalHeight: 620,
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(flex: 2, child: _teamPanel(trips, height: 620)),
          ],
        );
      },
    );
  }

  Widget _mapPanel(
    List<MovementLiveTrip> trips, {
    required double mapHeight,
    double? totalHeight,
  }) {
    final live = _live;
    final selected = live.selectedTrip;
    final map = MovementLiveMap(
      trips: trips,
      selectedTrip: selected,
      selectedPoints: live.selectedPoints,
      selectedStatus: live.selectedStatus,
      expectedIntervalS: live.expectedIntervalS,
      historyTruncated: live.historyTruncated,
      following: live.followSelected,
      onTripSelected: (trip) => _selectTrip(trip, revealMap: false),
      onFollowChanged: live.setFollowSelected,
      onShowAll: live.clearSelection,
      height: mapHeight,
      borderRadius: 0,
      interactive: MediaQuery.sizeOf(context).width >= 1024,
      now: () => live.currentTime,
    );
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: FilterToolbar(
            filters: _filters(),
            externalCompactFilterTrigger: true,
            actions: _mapStatusActions(),
          ),
        ),
        if (selected != null) ...[
          Divider(height: 1, color: context.colors.softBorder),
          _selectedTripBar(selected),
        ],
        if (live.routeLoading) const LinearProgressIndicator(minHeight: 2),
        Divider(height: 1, color: context.colors.softBorder),
        if (totalHeight == null) map else Expanded(child: map),
      ],
    );
    return MovementClayCard(
      accent: AppColors.accentBlue,
      padding: EdgeInsets.zero,
      child: totalHeight == null
          ? content
          : SizedBox(height: totalHeight, child: content),
    );
  }

  List<Widget> _mapStatusActions() {
    final live = _live;
    final boardUpdating = live.initialLoading || live.boardRefreshing;
    final actions = <Widget>[
      AppChip(
        label: live.boardDelayed
            ? 'Board delayed'
            : boardUpdating
            ? 'Board updating'
            : 'Board live',
        variant: live.boardDelayed
            ? AppChipVariant.warning
            : boardUpdating
            ? AppChipVariant.info
            : AppChipVariant.success,
        icon: live.boardDelayed
            ? Icons.sync_problem_outlined
            : boardUpdating
            ? Icons.sync_rounded
            : Icons.wifi_tethering_rounded,
      ),
    ];
    if (live.selectedTrip != null) {
      actions.add(
        AppChip(
          label: 'Expected fixes · ${live.expectedIntervalS}s',
          variant: AppChipVariant.info,
          icon: Icons.timer_outlined,
        ),
      );
      actions.add(_routeStatusChip());
      actions.add(_selectedGpsStatusChip());
      if (live.routeError != null || live.routeDelayed) {
        actions.add(
          AppButton(
            label: 'Retry route',
            icon: Icons.refresh_rounded,
            variant: AppButtonVariant.secondary,
            forceIconOnly: context.isCompact,
            loading: live.routeRefreshing,
            onPressed: live.routeRefreshing ? null : live.refreshSelected,
          ),
        );
      }
    }
    return actions;
  }

  Widget _routeStatusChip() {
    final live = _live;
    if (live.selectedEnded) {
      return const AppChip(
        label: 'Trip ended',
        variant: AppChipVariant.neutral,
        icon: Icons.flag_outlined,
      );
    }
    final collectorState = live.selectedTrip?.collectorState;
    if (collectorState != 'running') {
      return switch (collectorState) {
        'degraded' => const AppChip(
          label: 'Tracking degraded',
          variant: AppChipVariant.warning,
          icon: Icons.sync_problem_outlined,
        ),
        'failed' => const AppChip(
          label: 'Phone action required',
          variant: AppChipVariant.danger,
          icon: Icons.phonelink_erase_rounded,
        ),
        'stopped' => const AppChip(
          label: 'Collector stopped',
          variant: AppChipVariant.neutral,
          icon: Icons.stop_circle_outlined,
        ),
        _ => const AppChip(
          label: 'Starting phone tracking',
          variant: AppChipVariant.warning,
          icon: Icons.sync_rounded,
        ),
      };
    }
    return switch (live.routeSyncState) {
      MovementRouteSyncState.updating => const AppChip(
        label: 'Updating',
        variant: AppChipVariant.info,
        icon: Icons.sync_rounded,
      ),
      MovementRouteSyncState.delayed => const AppChip(
        label: 'Delayed',
        variant: AppChipVariant.warning,
        icon: Icons.sync_problem_outlined,
      ),
      MovementRouteSyncState.live => const AppChip(
        label: 'Live',
        variant: AppChipVariant.success,
        icon: Icons.wifi_tethering_rounded,
      ),
    };
  }

  Widget _selectedGpsStatusChip() {
    if (_live.selectedTrip case final trip? when _needsIntegrityReview(trip)) {
      return const AppChip(
        label: 'Needs review',
        variant: AppChipVariant.warning,
        icon: Icons.fact_check_outlined,
      );
    }
    return switch (_live.selectedGpsState) {
      MovementSelectedGpsState.fresh => const AppChip(
        label: 'Fresh GPS',
        variant: AppChipVariant.success,
        icon: Icons.gps_fixed_rounded,
      ),
      MovementSelectedGpsState.stale => const AppChip(
        label: 'Stale GPS',
        variant: AppChipVariant.warning,
        icon: Icons.gps_not_fixed_rounded,
      ),
      MovementSelectedGpsState.noGps => const AppChip(
        label: 'No GPS fix',
        variant: AppChipVariant.danger,
        icon: Icons.gps_off_rounded,
      ),
    };
  }

  Widget _selectedTripBar(MovementLiveTrip trip) {
    final live = _live;
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              EmployeeCodeChip(trip.employeeCode, dense: true),
              if ((trip.employeeCode ?? '').trim().isNotEmpty)
                const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  trip.employeeName ?? 'Employee',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'View trip details',
                onPressed: () => _openDetails(trip),
                icon: const Icon(Icons.open_in_new_rounded, size: 20),
              ),
              IconButton(
                tooltip: 'Show all employees',
                onPressed: live.clearSelection,
                icon: const Icon(Icons.close_rounded, size: 20),
              ),
            ],
          ),
          if ((trip.branchName ?? '').trim().isNotEmpty)
            Text(
              trip.branchName!.trim(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          if (live.historyTruncated) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              'Older route history is simplified; new GPS points continue to append exactly.',
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                height: 1.3,
              ),
            ),
          ],
          if (live.routeError != null) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              live.routeError!,
              style: TextStyle(
                color: AppColors.error,
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _teamPanel(List<MovementLiveTrip> trips, {required double height}) {
    final colors = context.colors;
    return MovementClayCard(
      accent: AppColors.accentPink,
      padding: EdgeInsets.zero,
      child: SizedBox(
        height: height,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.all(AppSpacing.md),
              child: Text(
                'Team on the move',
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            Divider(height: 1, color: colors.softBorder),
            Expanded(
              child: trips.isEmpty
                  ? const EmptyState(
                      embedded: true,
                      title: 'No active trips',
                      message:
                          'Approved trips appear after employees start tracking.',
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.all(AppSpacing.md),
                      itemCount: trips.length,
                      separatorBuilder: (_, _) =>
                          const SizedBox(height: AppSpacing.sm),
                      itemBuilder: (_, index) =>
                          _tripCard(trips[index], compact: true, flat: true),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _mobileTrips(List<MovementLiveTrip> trips) {
    if (trips.isEmpty) {
      return const MovementClayCard(
        accent: AppColors.accentBlue,
        child: EmptyState(
          embedded: true,
          title: 'No active trips',
          message: 'Approved trips appear after employees start tracking.',
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < trips.length; i++) ...[
          _tripCard(trips[i], compact: true),
          if (i < trips.length - 1) const SizedBox(height: AppSpacing.md),
        ],
      ],
    );
  }

  Widget _tripCard(
    MovementLiveTrip trip, {
    bool compact = false,
    bool flat = false,
  }) {
    final colors = context.colors;
    final selected = _live.selectedRequestId == trip.requestId;
    final last = trip.lastPointAt ?? trip.lastRecordedAt;
    final age = last == null
        ? null
        : _live.currentTime.difference(last.toUtc());
    final freshness = last == null
        ? AppChipVariant.danger
        : _needsIntegrityReview(trip)
        ? AppChipVariant.warning
        : age!.inMinutes < 2
        ? AppChipVariant.success
        : age.inMinutes < 10
        ? AppChipVariant.warning
        : AppChipVariant.danger;
    final freshnessLabel = last == null
        ? 'No GPS fix'
        : _needsIntegrityReview(trip)
        ? 'Needs review'
        : 'Updated ${_ago(last)}';
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            EmployeeCodeChip(trip.employeeCode, dense: compact),
            if ((trip.employeeCode ?? '').trim().isNotEmpty)
              const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Text(
                trip.employeeName ?? 'Employee',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 14.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            IconButton(
              tooltip: 'View trip details',
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              onPressed: () => _openDetails(trip),
              icon: const Icon(Icons.open_in_new_rounded, size: 19),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.xs),
        AppChip(
          label: freshnessLabel,
          variant: freshness,
          icon: _needsIntegrityReview(trip) ? Icons.fact_check_outlined : null,
        ),
        if ((trip.branchName ?? '').trim().isNotEmpty) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(
            trip.branchName!.trim(),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
        if ((trip.purpose ?? '').trim().isNotEmpty) ...[
          const SizedBox(height: AppSpacing.sm),
          Text(
            trip.purpose!.trim(),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              height: 1.3,
            ),
          ),
        ],
        const SizedBox(height: AppSpacing.sm),
        Wrap(
          spacing: AppSpacing.md,
          runSpacing: AppSpacing.sm,
          children: [
            _meta(Icons.route_outlined, _distance(trip.distanceM)),
            if (trip.maxDistanceFromBranchM != null)
              _meta(
                Icons.social_distance_outlined,
                '${_distance(trip.maxDistanceFromBranchM!)} from branch',
              ),
            _meta(Icons.place_outlined, '${trip.pointCount} GPS points'),
          ],
        ),
      ],
    );
    final semanticsLabel =
        '${trip.employeeCode ?? ''} ${trip.employeeName ?? 'Employee'}, '
        '${trip.branchName ?? 'branch unavailable'}, $freshnessLabel';

    if (flat) {
      return Semantics(
        button: true,
        selected: selected,
        label: semanticsLabel,
        hint: 'Show this employee route on the map',
        child: Material(
          color: selected
              ? Color.alphaBlend(
                  AppColors.primary.withValues(alpha: 0.10),
                  colors.surface,
                )
              : Colors.transparent,
          borderRadius: BorderRadius.circular(AppRadius.md),
          child: InkWell(
            onTap: () => _selectTrip(trip, revealMap: false),
            borderRadius: BorderRadius.circular(AppRadius.md),
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.md),
              child: content,
            ),
          ),
        ),
      );
    }
    return Semantics(
      button: true,
      selected: selected,
      label: semanticsLabel,
      hint: 'Show this employee route on the map',
      child: MovementClayCard(
        accent: selected
            ? AppColors.primary
            : last == null || (age?.inMinutes ?? 0) >= 10
            ? AppColors.warning
            : AppColors.accentBlue,
        padding: EdgeInsets.all(compact ? AppSpacing.md : AppSpacing.lg),
        onTap: () => _selectTrip(trip, revealMap: true),
        child: content,
      ),
    );
  }

  Widget _meta(IconData icon, String value) {
    final colors = context.colors;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: colors.textSecondary),
        const SizedBox(width: AppSpacing.xs),
        Text(
          value,
          style: TextStyle(
            color: colors.textSecondary,
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    );
  }

  static String _distance(int metres) =>
      metres >= 1000 ? '${(metres / 1000).toStringAsFixed(1)} km' : '$metres m';

  String _ago(DateTime? value) {
    if (value == null) return 'without a GPS fix';
    final difference = _live.currentTime.difference(value.toUtc());
    if (difference.inSeconds < 45) return 'just now';
    if (difference.inMinutes < 60) return '${difference.inMinutes}m ago';
    if (difference.inHours < 24) return '${difference.inHours}h ago';
    return '${difference.inDays}d ago';
  }

  bool _needsIntegrityReview(MovementLiveTrip trip) =>
      trip.lastIsMock == true ||
      (trip.lastAccuracyM ?? 0) > 150 ||
      (trip.lastIntegrityStatus != null &&
          trip.lastIntegrityStatus != 'trusted' &&
          trip.lastIntegrityStatus != 'no_fix');
}
