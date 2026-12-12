import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/date_format.dart';
import '../../core/hrms_clay.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/movement_request.dart';
import '../../services/movement_api.dart';
import '../../services/movement_tracker.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_inline_notice.dart';
import '../../widgets/app_confirm.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/movement_request_dialog.dart';
import '../../widgets/movement_ui.dart';
import '../../widgets/paged_list_view.dart';
import 'app_shell.dart';

/// Test handle for the scrolling page header — the node that carries
/// `context.workforceHeaderPadding` (`D-401`, My trips `90:570` / DARK
/// `93:1901`, both at 390). Keyed so the banded page gutter can be read without
/// matching on layout-internal widget types.
const Key myMovementHeaderKey = ValueKey<String>('my-movement-header');

/// Employee self-service home for field trips. The workflow is deliberately
/// explicit: Request → Approval → Track on Android → Complete.
class MyMovementPage extends StatefulWidget {
  const MyMovementPage({super.key});

  @override
  State<MyMovementPage> createState() => _MyMovementPageState();
}

class _MyMovementPageState extends State<MyMovementPage> {
  final PagedListController _listController = PagedListController();

  bool _didInit = false;
  String? _busyId;
  String _status = 'all';
  int _total = 0;

  bool? _consented;
  bool _consentAvailable = true;
  bool _consentLoading = true;
  bool _consentBusy = false;
  bool _consentCheckFailed = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didInit) return;
    _didInit = true;
    _fetchConsent();
  }

  @override
  void dispose() {
    _listController.dispose();
    super.dispose();
  }

  Future<void> _fetchConsent() async {
    if (mounted) {
      setState(() {
        _consentLoading = true;
        _consentCheckFailed = false;
      });
    }
    try {
      final result = await context.read<MovementApi>().getConsent();
      if (!mounted) return;
      setState(() {
        _consented = result.consented;
        _consentAvailable = result.available;
        _consentLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _consentLoading = false;
        _consentCheckFailed = true;
      });
    }
  }

  Future<PagedResult<MovementRequest>> _fetchPage(int page, int limit) {
    return context.read<MovementApi>().myRequestsPage(
      page: page,
      limit: limit,
      status: _status == 'all' ? null : _status,
    );
  }

  Future<void> _newRequest() async {
    final result = await showAppFormDialog<MovementSubmitResult>(
      context,
      child: const MovementRequestDialog(),
    );
    if (!mounted || result == null) return;
    _listController.refresh();
    AppSnack.success(context, 'Trip request sent for approval');
  }

  Future<void> _cancel(MovementRequest request) async {
    if (_busyId != null) return;
    final confirmed = await showAppConfirm(
      context,
      title: 'Cancel this trip request?',
      message:
          'The pending request will be removed from your manager\'s approval queue.',
      confirmLabel: 'Cancel request',
      danger: true,
    );
    if (!confirmed.confirmed || !mounted) return;
    setState(() => _busyId = request.id);
    try {
      await context.read<MovementApi>().cancel(request.id);
      if (!mounted) return;
      AppSnack.success(context, 'Trip request cancelled');
      _listController.refresh();
    } on DioException catch (error) {
      if (!mounted) return;
      if (error.response?.statusCode == 409) {
        AppSnack.info(context, 'This request changed just now. Refreshing.');
        _listController.refresh();
      } else {
        AppSnack.error(context, 'Could not cancel the request. Try again.');
      }
    } catch (_) {
      if (mounted) {
        AppSnack.error(context, 'Could not cancel the request. Try again.');
      }
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _setConsent(bool give) async {
    if (_consentBusy || !_consentAvailable) return;
    final result = await showAppConfirm(
      context,
      title: give ? 'Consent to trip tracking' : 'Revoke tracking consent?',
      message: give
          ? 'During an approved active trip, Anvatrix records your GPS trail. Collection continues while the Android app is backgrounded, with a visible foreground notification, until you complete the trip. Your branch managers and you can view it; raw points follow your employer\'s retention policy. You can revoke consent anytime.'
          : 'This revokes the active trip token. The Android collector stops immediately or on its next upload, and managers can no longer receive new points.',
      confirmLabel: give ? 'I consent' : 'Revoke consent',
      danger: !give,
    );
    if (!result.confirmed || !mounted) return;
    setState(() => _consentBusy = true);
    try {
      final api = context.read<MovementApi>();
      if (give) {
        await api.setConsent(true);
      } else {
        final stoppedSessionId = await api.revokeConsent();
        if (stoppedSessionId != null && stoppedSessionId.isNotEmpty) {
          await MovementTracker.stop(sessionId: stoppedSessionId);
        }
      }
      if (!mounted) return;
      AppSnack.success(
        context,
        give ? 'Tracking consent recorded' : 'Tracking consent revoked',
      );
      await _fetchConsent();
      _listController.refresh();
    } catch (_) {
      if (mounted) {
        AppSnack.error(context, 'Could not update consent. Try again.');
      }
    } finally {
      if (mounted) setState(() => _consentBusy = false);
    }
  }

  List<FilterSpec> _filters() => [
    FilterSpec(
      label: 'Approval status',
      allLabel: 'All approval statuses',
      icon: Icons.filter_list_rounded,
      value: _status == 'all' ? null : _status,
      options: const [
        AppSearchableItem<String?>('pending', 'Pending approval'),
        AppSearchableItem<String?>('approved', 'Approved'),
        AppSearchableItem<String?>('rejected', 'Rejected'),
        AppSearchableItem<String?>('cancelled', 'Cancelled'),
      ],
      onChanged: (value) => setState(() => _status = value ?? 'all'),
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final compactFilters = context.useCompactDataFilters;
    final twoUp = context.screenWidth >= 1280;
    return AppShell(
      activeNav: 'movement-my',
      child: Builder(
        builder: (context) => Stack(
          children: [
            Column(
              children: [
                Expanded(
                  child: PagedListView<MovementRequest>(
                    controller: _listController,
                    refreshKey: _status,
                    fetch: _fetchPage,
                    pageSize: 50,
                    // The page gutter is handed to the header and to each card,
                    // NOT to the list: the header owns the full
                    // `workforceHeaderPadding` (gutter + top pad + section gap)
                    // and would otherwise be inset twice (`D-401`). What is left
                    // here is bottom scroll clearance under the last card —
                    // chrome geometry the body contract does not govern, so it
                    // keeps its 32 and stays unbanded.
                    padding: const EdgeInsets.fromLTRB(0, 0, 0, AppSpacing.xxl),
                    header: _header(compactFilters),
                    onTotalChanged: (total) {
                      if (mounted && total != _total) {
                        setState(() => _total = total);
                      }
                    },
                    emptyBuilder: (_) => _empty(),
                    columnCount: twoUp ? 2 : 1,
                    itemBuilder: (context, request, index) =>
                        _row(context, request, index: index, twoUp: twoUp),
                  ),
                ),
                _requestBar(context),
              ],
            ),
            if (compactFilters)
              Positioned(
                right: AppSpacing.lg,
                bottom: 88,
                child: FilterFab(
                  heroTag: 'my-trip-filter',
                  filters: _filters(),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _header(bool compactFilters) {
    return Padding(
      key: myMovementHeaderKey,
      // W4 workforce body (`D-401`): the gutter on both sides, the body's top
      // pad above the header, the body's section gap below it.
      //
      // This is a phone-only screen — its only frames are My trips `90:570` and
      // DARK `93:1901`, both at 390 — so the MOBILE row (16 / 16 / 12) is the
      // frame-backed one. The Today family's body was measured independently
      // and came out identical to the workforce family's mobile row, so one
      // getter set serves both. Above 600 these getters give the wave's
      // 28 / 24 / 16: convention-backed rather than frame-backed, and right,
      // because the route DOES render in a desktop window inside the nav shell
      // and a 16px gutter there would sit wrong beside every adopted sibling.
      padding: context.workforceHeaderPadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MovementPageHeader(
            title: 'My trips',
            icon: Icons.directions_walk_rounded,
            countLabel: '$_total',
          ),
          const SizedBox(height: AppSpacing.md),
          const MovementWorkspaceNav(active: 'movement-my'),
          const SizedBox(height: AppSpacing.md),
          const MovementWorkflowStrip(currentStep: 0),
          const SizedBox(height: AppSpacing.md),
          // Approved W4 banner, only when there is a trip for it to qualify —
          // the sentence is about a RUNNING trip, so on an empty list it is
          // both meaningless and (at 390) tall enough to overflow the empty
          // state. The employee is alerted if the phone stops sending
          // (movementWatcherSweeper.js:236, after ~10 min); the manager is not
          // notified, but the live board shows the trip as stale.
          if (_total > 0) ...[
            const AppInlineNotice(
              title:
                  'While this trip is running your phone is uploading your location.',
              message:
                  'If it stops sending, you are alerted — your manager is not '
                  'notified, but the live board shows the trip as stale.',
              dense: true,
            ),
            const SizedBox(height: AppSpacing.md),
          ],
          _consentPanel(),
          if (!compactFilters) ...[
            const SizedBox(height: AppSpacing.md),
            FilterBar(filters: _filters()),
          ],
          // No trailing spacer: the header padding's bottom IS the body's
          // section gap (16 / 12).
        ],
      ),
    );
  }

  Widget _consentPanel() {
    if (_consentLoading) {
      return const MovementNextAction(
        title: 'Checking tracking readiness',
        message:
            'Confirming consent and privacy readiness before a trip can start.',
        icon: Icons.privacy_tip_outlined,
        accent: AppColors.accentBlue,
      );
    }
    if (_consentCheckFailed) {
      return MovementNextAction(
        title: 'Could not verify tracking consent',
        message:
            'Trip requests still work, but tracking cannot start until this check succeeds.',
        icon: Icons.cloud_off_outlined,
        accent: AppColors.error,
        action: AppButton(
          label: 'Retry',
          icon: Icons.refresh_rounded,
          variant: AppButtonVariant.secondary,
          forceIconOnly: context.isCompact,
          onPressed: _fetchConsent,
        ),
      );
    }
    if (!_consentAvailable) {
      return const MovementNextAction(
        title: 'Tracking setup is incomplete',
        message:
            'Your admin must finish the DPDP consent migration before any GPS session can start. No location will be collected until then.',
        icon: Icons.admin_panel_settings_outlined,
        accent: AppColors.error,
      );
    }
    final on = _consented == true;
    return MovementNextAction(
      title: on
          ? 'Tracking consent is active'
          : 'Consent is required before Start',
      message: on
          ? 'GPS is shared only during an approved trip that you start on the Android app.'
          : 'You may request a trip now. Before Start, review and accept the tracking disclosure.',
      icon: on ? Icons.verified_user_outlined : Icons.privacy_tip_outlined,
      accent: on ? AppColors.success : AppColors.warning,
      action: AppButton(
        label: on ? 'Revoke' : 'Review consent',
        icon: on ? Icons.block_outlined : Icons.verified_user_outlined,
        variant: on ? AppButtonVariant.tertiary : AppButtonVariant.secondary,
        forceIconOnly: context.isCompact,
        loading: _consentBusy,
        onPressed: _consentBusy ? null : () => _setConsent(!on),
      ),
    );
  }

  Widget _empty() {
    final filtered = _status != 'all';
    return Padding(
      // The list no longer carries the gutter, so the empty state takes it
      // here — otherwise it would run edge to edge on a phone.
      padding: EdgeInsets.symmetric(horizontal: context.workforceGutterX),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: EmptyState(
            title: filtered ? 'No trips with this status' : 'No trips yet',
            message: filtered
                ? 'Use the × inside the status filter to see all trips.'
                : 'Request a field trip when work takes you outside your branch.',
          ),
        ),
      ),
    );
  }

  /// One trip card at the page gutter. The gutter lives here and on the header
  /// rather than on the ListView's own padding, because the header owns the
  /// FULL `workforceHeaderPadding` (gutter + top pad + section gap) and would
  /// otherwise be inset twice.
  ///
  /// On the two-column band (≥1280) only the OUTER edge of a pair takes the
  /// gutter, so the space between the two cards stays `crossAxisSpacing` rather
  /// than becoming gutter + spacing + gutter.
  Widget _row(
    BuildContext context,
    MovementRequest request, {
    required int index,
    required bool twoUp,
  }) {
    final gutter = context.workforceGutterX;
    return Padding(
      padding: twoUp
          ? (index.isEven
                ? EdgeInsets.only(left: gutter)
                : EdgeInsets.only(right: gutter))
          : EdgeInsets.symmetric(horizontal: gutter),
      child: _tripCard(request),
    );
  }

  Widget _tripCard(MovementRequest request) {
    final colors = context.colors;
    final compact = context.isCompact;
    final effectiveStatus = request.completionReviewRequired
        ? 'review_required'
        : request.sessionStatus ?? request.status;
    final visual = MovementStatusVisual.of(effectiveStatus, colors);
    final busy = _busyId == request.id;
    return MovementClayCard(
      accent: visual.color,
      onTap: () => context.push('/app/movement/${request.id}'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 38,
                height: 38,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: visual.color.withValues(
                    alpha: colors.isDark ? 0.20 : 0.10,
                  ),
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                child: Icon(visual.icon, color: visual.color, size: 20),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Text(
                  request.purpose,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    height: 1.25,
                  ),
                ),
              ),
              if (!compact) ...[
                const SizedBox(width: AppSpacing.sm),
                AppChip(label: visual.label, variant: visual.variant),
              ],
            ],
          ),
          if (compact) ...[
            const SizedBox(height: AppSpacing.sm),
            Align(
              alignment: Alignment.centerLeft,
              child: AppChip(label: visual.label, variant: visual.variant),
            ),
          ],
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: AppSpacing.md,
            runSpacing: AppSpacing.sm,
            children: [
              if ((request.plannedDestination ?? '').trim().isNotEmpty)
                _meta(Icons.place_outlined, request.plannedDestination!.trim()),
              if (request.plannedStartAt != null)
                _meta(
                  Icons.schedule_outlined,
                  formatDateTime(request.plannedStartAt!),
                ),
              if (request.plannedEndAt != null)
                _meta(
                  Icons.keyboard_return_rounded,
                  formatDateTime(request.plannedEndAt!),
                ),
              if (request.createdAt != null)
                _meta(
                  Icons.history_rounded,
                  'Requested ${formatDateTime(request.createdAt!)}',
                ),
            ],
          ),
          if ((request.decisionNote ?? '').trim().isNotEmpty) ...[
            const SizedBox(height: AppSpacing.md),
            Container(
              padding: const EdgeInsets.all(AppSpacing.md),
              decoration: BoxDecoration(
                color:
                    (request.status == 'rejected'
                            ? AppColors.error
                            : AppColors.accentBlue)
                        .withValues(alpha: colors.isDark ? 0.16 : 0.08),
                borderRadius: BorderRadius.circular(AppRadius.md),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    request.status == 'rejected'
                        ? Icons.info_outline_rounded
                        : Icons.chat_bubble_outline_rounded,
                    size: 18,
                    color: request.status == 'rejected'
                        ? AppColors.error
                        : AppColors.accentBlue,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          request.status == 'rejected'
                              ? 'Manager feedback'
                              : 'Approver note',
                          style: TextStyle(
                            color: colors.textPrimary,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          request.decisionNote!.trim(),
                          style: TextStyle(
                            color: colors.textSecondary,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            height: 1.35,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: AppSpacing.md),
          Row(
            children: [
              Expanded(
                child: Text(
                  _nextStepCopy(request),
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    height: 1.3,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              if (busy)
                const SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2.3),
                )
              else if (request.isPending)
                AppButton(
                  label: 'Cancel request',
                  icon: Icons.close_rounded,
                  variant: AppButtonVariant.tertiary,
                  forceIconOnly: context.isCompact,
                  onPressed: () => _cancel(request),
                )
              else
                IconButton(
                  tooltip: request.sessionStatus == 'active'
                      ? 'Open active trip'
                      : request.isApproved && request.sessionStatus == null
                      ? 'Open trip and start on phone'
                      : 'Open trip details',
                  onPressed: () => context.push('/app/movement/${request.id}'),
                  icon: const Icon(Icons.arrow_forward_rounded),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _meta(IconData icon, String label) {
    final colors = context.colors;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 310),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: colors.textSecondary),
          const SizedBox(width: AppSpacing.xs),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _nextStepCopy(MovementRequest request) {
    if (request.completionReviewRequired) {
      return 'Tracking has stopped. Your manager still needs to review this completed trip.';
    }
    switch (request.sessionStatus) {
      case 'active':
        return 'In progress: keep the Android tracking notification visible, then complete the trip when you return.';
      case 'completed':
        return 'Trip completed. Open it to review the route and timeline.';
      case 'auto_completed':
        return 'Trip ended automatically. Open it to see the reason and recorded route.';
      case 'force_stopped':
        return 'A manager stopped this trip. Open it to review the timeline.';
    }
    switch (request.status) {
      case 'pending':
        return 'Next: wait for your manager to approve.';
      case 'approved':
        return 'Next: open this trip on Android after you punch in, then tap Start trip on phone.';
      case 'rejected':
        return 'Review the reason, then create a new request if the plan changes.';
      case 'cancelled':
        return 'This request is closed. Create a new one when needed.';
      default:
        return 'Open the trip to see its latest state.';
    }
  }

  Widget _requestBar(BuildContext context) {
    final colors = context.colors;
    return DecoratedBox(
      decoration: context.isHrmsClay
          ? movementClayDecoration(context, radius: 0)
          : BoxDecoration(
              color: colors.surface,
              border: Border(top: BorderSide(color: colors.softBorder)),
            ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 980),
              child: AppButton(
                label: 'Request a field trip',
                icon: Icons.add_location_alt_outlined,
                fullWidth: true,
                keepLabelOnMobile: true,
                onPressed: _newRequest,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
