import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/date_format.dart';
import '../../core/hrms_clay.dart';
import '../../core/inr_format.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/nav_source.dart';
import '../../core/theme.dart';
import '../../models/leave_balance.dart';
import '../../models/leave_request.dart';
import '../../models/managed_user.dart';
import '../../models/compensation_version.dart';
import '../../services/attendance_api.dart';
import '../../services/document_api.dart';
import '../../services/leave_api.dart';
import '../../services/compensation_api.dart';
import '../../services/user_api.dart';
import '../../state/app_state.dart';
import '../../state/loading_controller.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_copy_field.dart';
import '../../widgets/leave_balance_chip.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/app_text_field.dart';
import '../../widgets/attendance_history_view.dart';
import '../../widgets/brand_date_range_picker.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/document_upload_field.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/crm_performance_view.dart';
import '../../widgets/employee_assets_panel.dart';
import '../../widgets/form_section.dart';
import 'app_shell.dart';
import 'sheets.dart';
import 'user_role_ui.dart';

/// Employee 360 — the tabbed employee record (HRMS Phase 1, §5.2 / Day 5-7).
///
/// Keeps the management actions, pop-`true`-on-change live-reflect, and invalid-id
/// guard while composing one responsive identity command surface above the role-gated
/// tabs. The full route keeps AppShell's frozen logo chrome; the side-sheet retains its
/// close/title/actions and shows only Overview + Job + a "View full profile" jump.
/// Data: `GET /v1/users/:id`.
/// The record body's three padded slots, keyed so a test can read the actual
/// `EdgeInsets` the contract produced rather than re-deriving it (`D-399`).
const Key employee360HeaderPadKey = ValueKey<String>('employee360-header-pad');
const Key employee360TabsPadKey = ValueKey<String>('employee360-tabs-pad');
const Key employee360SheetPadKey = ValueKey<String>('employee360-sheet-pad');

class UserDetailPage extends StatefulWidget {
  const UserDetailPage({
    super.key,
    required this.id,
    this.inSheet = false,
    this.initialTab,
    this.onChanged,
  });
  final String id;

  /// True when hosted in a side-sheet (close-X instead of back; 2-tab variant).
  final bool inSheet;

  /// The `?tab=` deep-link target (a tab key, e.g. 'compensation'); null → Overview.
  final String? initialTab;

  /// Fired the instant an in-sheet edit / deactivate / resend succeeds, so the opener
  /// (the user list) refreshes immediately — robust to closing via scrim / ESC / back.
  final VoidCallback? onChanged;

  @override
  State<UserDetailPage> createState() => _UserDetailPageState();
}

/// One Employee-360 tab: its stable [key] (used for the `?tab=` deep link), its label,
/// and a [canSee] predicate against the caller's write capability.
class _TabSpec {
  const _TabSpec(this.key, this.label, this.canSee);
  final String key;
  final String label;

  /// `canWrite` (super_admin/admin) → whether this tab is visible. Tabs visible to a
  /// manager/self return true regardless.
  final bool Function(bool canWrite) canSee;
}

class _UserDetailPageState extends State<UserDetailPage> {
  static const double _fullRouteMaxWidth = 1180;

  ManagedUser? _user;
  bool _loading = true;
  String? _error;
  bool _changed = false;

  // Strict UUID (mirrors the backend) so a malformed 36-char id short-circuits to the
  // friendly "invalid link" state without a wasted backend round-trip.
  static final RegExp _uuidRe = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
    caseSensitive: false,
  );

  // The full tab catalogue (admin order). Compensation + Documents-write + the
  // Statutory/Bank sections of Details are admin-gated; Documents-view + Attendance +
  // Leave stay visible to manager/self (§7). isScrollable handles >5 on mobile.
  static final List<_TabSpec> _allTabs = [
    _TabSpec('overview', 'Overview', (_) => true),
    // 21-Dec-2026 (owner request): a CRM user's performance dashboard, right on their profile.
    // Owner/admin only (the server refuses anyone else), and only for people who work leads.
    _TabSpec('crm', 'CRM', (canWrite) => canWrite),
    _TabSpec('job', 'Job', (_) => true),
    _TabSpec('compensation', 'Compensation', (canWrite) => canWrite),
    _TabSpec('documents', 'Documents', (_) => true),
    _TabSpec('attendance', 'Attendance', (_) => true),
    _TabSpec('leave', 'Leave', (_) => true),
    _TabSpec('assets', 'Assets', (_) => true),
    _TabSpec('details', 'Details', (_) => true),
  ];

  // The HR-module tabs — hidden for the owner while `AppState.ownerHrHidden`.
  static const Set<String> _hrTabKeys = {'compensation', 'attendance', 'leave'};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _fetch());
  }

  Future<void> _fetch() async {
    if (!_uuidRe.hasMatch(widget.id)) {
      setState(() {
        _loading = false;
        _error = 'This user link looks invalid.';
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final u = await context.read<UserApi>().get(widget.id);
      if (!mounted) return;
      setState(() {
        _user = u;
        _loading = false;
      });
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _errMsg(e);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load this user. Please try again.';
      });
    }
  }

  String _errMsg(DioException e) {
    final code = e.response?.data is Map
        ? e.response!.data['error']?.toString()
        : null;
    if (e.response?.statusCode == 404 || code == 'not_found') {
      return 'This user no longer exists.';
    }
    if (e.response?.statusCode == 403 || code == 'forbidden') {
      return 'You don\'t have access to user management.';
    }
    if (e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout) {
      return 'Could not reach the backend. Is the server running?';
    }
    return 'Could not load this user. Please try again.';
  }

  Future<void> _edit() async {
    final u = _user;
    if (u == null) return;
    final changed = await openEditUserSheet(context, u);
    if (changed == true && mounted) {
      _changed = true;
      widget.onChanged?.call();
      _fetch();
    }
  }

  Future<void> _setActive(bool active) async {
    final u = _user;
    if (u == null) return;
    if (!active) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => HrmsClayAlertDialog(
          backgroundColor: context.colors.surface,
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.lg),
          ),
          title: const Text('Deactivate user?'),
          content: Text(
            'They\'ll be blocked from signing in and their current session ends within '
            'a few minutes. You can re-activate them anytime. Nothing is deleted.',
            style: TextStyle(color: context.colors.textSecondary, height: 1.4),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppColors.error),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Deactivate'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }

    final api = context.read<UserApi>();
    UserStatusUpdateResult? statusResult;
    try {
      statusResult = await context.runLoading(
        () => api.setActive(u, active: active),
      );
    } on DioException catch (e) {
      if (!mounted) return;
      final code = e.response?.data is Map
          ? e.response!.data['error']?.toString()
          : null;
      AppSnack.error(context, _actionError(code, active));
      return;
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not update the user.');
      return;
    }
    if (!mounted) return;
    _changed = true;
    widget.onChanged?.call();
    AppSnack.success(
      context,
      active ? 'User re-activated.' : 'User deactivated.',
      title: 'Done',
    );
    final warning = statusResult?.assetWarning;
    if (!active && warning != null && warning.count > 0) {
      AppSnack.warning(
        context,
        '${warning.count} return-required asset${warning.count == 1 ? '' : 's'} '
        'remain outstanding. Review Employee 360 → Assets before FnF.',
        title: 'Asset clearance pending',
      );
    }
    _fetch();
  }

  String _actionError(String? code, bool active) {
    switch (code) {
      case 'cannot_deactivate_self':
        return 'You can\'t deactivate your own account.';
      case 'forbidden_target':
        return 'You can\'t modify a super admin.';
      case 'forbidden':
        return 'You don\'t have permission to manage users.';
    }
    return active
        ? 'Could not re-activate the user.'
        : 'Could not deactivate the user.';
  }

  Future<void> _resendInvite() async {
    final u = _user;
    if (u == null) return;
    final api = context.read<UserApi>();
    InviteResult res;
    try {
      res = await context.runLoading(() => api.resendInvite(u.id));
    } on DioException catch (e) {
      if (!mounted) return;
      final code = e.response?.data is Map
          ? e.response!.data['error']?.toString()
          : null;
      AppSnack.error(
        context,
        code == 'already_verified'
            ? 'This user has already set their password.'
            : 'Could not resend the invite.',
      );
      if (code == 'already_verified') {
        _changed = true;
        widget.onChanged
            ?.call(); // also clear the stale 'Pending' badge in the list
        _fetch();
      }
      return;
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not resend the invite.');
      return;
    }
    if (!mounted) return;
    if (res.emailed) {
      AppSnack.success(
        context,
        'We re-sent the set-password email.',
        title: 'Invite sent',
      );
    } else if (res.verificationLink != null) {
      await _showLinkDialog(res.verificationLink!);
    }
  }

  Future<void> _showLinkDialog(String link) {
    return showDialog<void>(
      context: context,
      builder: (ctx) => HrmsClayAlertDialog(
        backgroundColor: context.colors.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.lg),
        ),
        title: const Text('Set-password link'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Email isn\'t configured — share this link with the user. It expires in '
              '24 hours.',
              style: TextStyle(
                color: context.colors.textSecondary,
                height: 1.4,
                fontSize: 13,
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            Container(
              padding: const EdgeInsets.all(AppSpacing.sm),
              decoration: context.isHrmsClay
                  ? context.hrmsClay.recessedDecoration(radius: AppRadius.sm)
                  : BoxDecoration(
                      color: context.colors.surfaceMuted,
                      borderRadius: BorderRadius.circular(AppRadius.sm),
                      border: Border.all(color: context.colors.border),
                    ),
              child: Row(
                children: [
                  Expanded(
                    child: SelectableText(
                      link,
                      maxLines: 3,
                      style: TextStyle(
                        color: context.colors.textPrimary,
                        fontSize: 12.5,
                      ),
                    ),
                  ),
                  AppCopyIconButton(
                    label: 'invite link',
                    value: link,
                    copiedMessage: 'Link copied.',
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.primary),
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  /// Re-read after an inline edit landed (Compensation / Details PATCH, a document
  /// change), so every tab + the header chip reflect the new state. Also marks the page
  /// changed so the opener list refreshes.
  Future<void> _reflectChange() async {
    _changed = true;
    widget.onChanged?.call();
    await _fetch();
  }

  @override
  Widget build(BuildContext context) {
    final u = _user;
    final me = context.watch<AppState>().currentUser;
    final amSuper = me?.role == 'super_admin';
    final canWrite = const {'super_admin', 'admin'}.contains(me?.role);
    // Can't manage a super_admin unless you are one (the backend forbidden_targets it).
    final canManage =
        canWrite && u != null && (u.role != 'super_admin' || amSuper);
    final isSelf = u != null && u.id == me?.id;

    // In a side-sheet this page renders inside the narrow drawer, so it keeps its
    // own compact Scaffold + close-X chrome. As a full route it gets the shared
    // AppShell (sidebar + topbar + standard backdrop).
    if (widget.inSheet) {
      final sheetActions = <Widget>[
        if (canManage) ...[
          IconButton(
            tooltip: 'Edit',
            icon: const Icon(Icons.edit_outlined),
            onPressed: _edit,
          ),
          ..._moreMenu(context, u, isSelf),
        ],
      ];
      return AppSideSheetScaffold(
        title: u?.name ?? 'User',
        onClose: () {
          final nav = Navigator.of(context);
          if (nav.canPop()) {
            nav.pop(_changed);
          } else {
            context.go('/app/users');
          }
        },
        actions: sheetActions,
        body: _buildBody(context, canWrite, canManage, const []),
      );
    }

    return AppShell(
      activeNav: 'users',
      // Employee 360 only opens from a widget (Users rows, reports-to link,
      // "My profile", compensation links) — Back pops to that exact origin; a
      // cold deep link falls back to the Users registry for manager-tier and
      // the role home for a self-profile viewer (§4.7).
      showBack: true,
      backFallback: const {'super_admin', 'admin', 'manager'}.contains(me?.role)
          ? '/app/users'
          : null,
      child: Builder(
        builder: (context) {
          final headerActions = <Widget>[
            if (canManage) ...[
              AppButton(
                key: const ValueKey('employee-edit-action'),
                label: 'Edit',
                icon: Icons.edit_outlined,
                variant: AppButtonVariant.secondary,
                forceIconOnly: context.isCompact,
                onPressed: _edit,
              ),
              ..._moreMenu(context, u, isSelf, inBodyHeader: true),
            ],
          ];
          return _buildBody(context, canWrite, canManage, headerActions);
        },
      ),
    );
  }

  Widget _buildBody(
    BuildContext context,
    bool canWrite,
    bool canManage,
    List<Widget> headerActions,
  ) => _loading
      ? const BrandLoadingView()
      : _error != null
      ? _errorState(_error!)
      : _content(context, _user!, canWrite, canManage, headerActions);

  // Build the "More" overflow menu only when it has entries — an always-rendered
  // PopupMenuButton with an empty itemBuilder is a dead 3-dot button (a silent no-op on
  // this Flutter version, an assert on others). Reachable when an admin views their own
  // verified+active profile (no resend / no self-deactivate / no reactivate).
  List<Widget> _moreMenu(
    BuildContext context,
    ManagedUser u,
    bool isSelf, {
    bool inBodyHeader = false,
  }) {
    final menuPrimaryInk = context.isHrmsClay
        ? context.hrmsClay.semanticInk(
            AppColors.primary,
            background: context.colors.surface,
          )
        : AppColors.primary;
    final entries = <PopupMenuEntry<String>>[
      if (!u.isEmailVerified)
        PopupMenuItem<String>(
          value: 'resend',
          child: Row(
            children: [
              Icon(Icons.mail_outline, size: 18, color: menuPrimaryInk),
              const SizedBox(width: AppSpacing.sm),
              const Text('Resend invite'),
            ],
          ),
        ),
      if (u.isActive && !isSelf)
        const PopupMenuItem<String>(
          value: 'deactivate',
          child: Row(
            children: [
              Icon(Icons.block_outlined, size: 18, color: AppColors.error),
              SizedBox(width: AppSpacing.sm),
              Text('Deactivate', style: TextStyle(color: AppColors.errorInk)),
            ],
          ),
        ),
      if (!u.isActive)
        const PopupMenuItem<String>(
          value: 'reactivate',
          child: Row(
            children: [
              Icon(
                Icons.check_circle_outline,
                size: 18,
                color: AppColors.success,
              ),
              SizedBox(width: AppSpacing.sm),
              Text('Re-activate'),
            ],
          ),
        ),
    ];
    if (entries.isEmpty) return const [];
    void onSelected(String value) {
      if (value == 'deactivate') _setActive(false);
      if (value == 'reactivate') _setActive(true);
      if (value == 'resend') _resendInvite();
    }

    if (inBodyHeader) {
      return [
        PopupMenuButton<String>(
          key: const ValueKey('employee-more-action'),
          tooltip: 'More',
          position: PopupMenuPosition.under,
          onSelected: onSelected,
          itemBuilder: (_) => entries,
          child: IgnorePointer(
            child: AppButton(
              label: 'More',
              icon: Icons.more_horiz_rounded,
              variant: AppButtonVariant.secondary,
              forceIconOnly: context.isCompact,
              onPressed: () {},
            ),
          ),
        ),
      ];
    }
    return [
      PopupMenuButton<String>(
        tooltip: 'More',
        position: PopupMenuPosition.under,
        onSelected: onSelected,
        itemBuilder: (_) => entries,
      ),
    ];
  }

  // ── body / tab shell ──────────────────────────────────────────────────────────────

  Widget _content(
    BuildContext context,
    ManagedUser u,
    bool canWrite,
    bool canManage,
    List<Widget> headerActions,
  ) {
    // In-sheet: the heavy tabs (Compensation/Documents/Attendance/Leave) are route-only,
    // so a ~400px drawer shows only the read-only roll-up (Overview + Job) + a jump to
    // the full route. The single scroll keeps `onChanged` live-reflect intact.
    if (widget.inSheet) {
      return RefreshIndicator(
        onRefresh: _fetch,
        child: ListView(
          key: employee360SheetPadKey,
          // The DRAWER is its own frame pair — `3912:11192` / `3915:9442` —
          // and both pad 16 at the top, 20 at the sides and 20 at the bottom
          // (`D-399`). It is deliberately not banded: the two sheet frames
          // carry identical numbers.
          padding: const EdgeInsets.fromLTRB(
            AnvComponentGeometry.employee360SheetPadX,
            AnvComponentGeometry.employee360SheetPadTop,
            AnvComponentGeometry.employee360SheetPadX,
            AnvComponentGeometry.employee360SheetPadBottom,
          ),
          children: [
            _headerCard(u),
            if (!u.isEmailVerified) ...[
              const SizedBox(height: AppSpacing.lg),
              _pendingCard(context, u, canManage),
            ],
            const SizedBox(height: AppSpacing.lg),
            _overviewTab(context, u),
            const SizedBox(height: AppSpacing.lg),
            _jobTab(context, u),
            const SizedBox(height: AppSpacing.lg),
            AppButton(
              label: 'View full profile',
              icon: Icons.open_in_full_rounded,
              variant: AppButtonVariant.secondary,
              fullWidth: true,
              keepLabelOnMobile: true,
              onPressed: () {
                final nav = Navigator.of(context);
                if (nav.canPop()) nav.pop(_changed);
                context.push('/app/users/${u.id}');
              },
            ),
          ],
        ),
      );
    }

    // Owner chose to hide the HR section → the HR tabs leave the employee
    // profile too (for the owner only; admins/managers keep them).
    final hrHidden = context.watch<AppState>().ownerHrHidden;
    final tabs = _allTabs
        .where((t) => t.canSee(canWrite))
        .where((t) => !hrHidden || !_hrTabKeys.contains(t.key))
        .where((t) => t.key != 'crm' || u.isCrmUser)
        .toList();
    final initialIndex = _initialIndexFor(tabs);
    // `23:347` (Desktop `23:256`) and `28:753` (Mobile `28:727`) — the record
    // body's own gutter, banded by `anvBandFor` (`D-399`).
    final pageGutter = context.employee360GutterX;

    return DefaultTabController(
      length: tabs.length,
      initialIndex: initialIndex,
      child: _TabSync(
        tabKeys: [for (final t in tabs) t.key],
        onChanged: _syncTabToUrl,
        child: Column(
          children: [
            Padding(
              key: employee360HeaderPadKey,
              padding: EdgeInsets.fromLTRB(
                pageGutter,
                context.employee360PadTop,
                pageGutter,
                context.employee360Gap,
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: _fullRouteMaxWidth,
                  ),
                  child: _headerCard(u, actions: headerActions),
                ),
              ),
            ),
            Padding(
              key: employee360TabsPadKey,
              padding: EdgeInsets.fromLTRB(
                pageGutter,
                0,
                pageGutter,
                context.employee360Gap,
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: _fullRouteMaxWidth,
                  ),
                  child: _tabControl(context, tabs),
                ),
              ),
            ),
            Expanded(
              child: TabBarView(
                children: [
                  for (final t in tabs) _tabBody(context, t.key, u, canWrite),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _tabControl(BuildContext context, List<_TabSpec> tabs) {
    final colors = context.colors;
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final selectedFill = clayEnabled ? clay.porcelain : colors.surface;
    final selectedInk = clayEnabled
        ? clay.semanticInk(AppColors.primary, background: selectedFill)
        : AppColors.primary;

    return Container(
      key: const ValueKey('employee-tab-control'),
      clipBehavior: Clip.antiAlias,
      decoration: clayEnabled
          ? clay.recessedDecoration(radius: AppRadius.lg)
          : BoxDecoration(
              color: colors.surfaceMuted,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(color: colors.border),
            ),
      child: TabBar(
        isScrollable: true,
        tabAlignment: TabAlignment.start,
        labelColor: selectedInk,
        unselectedLabelColor: colors.textSecondary,
        dividerColor: Colors.transparent,
        indicatorSize: TabBarIndicatorSize.tab,
        indicatorPadding: const EdgeInsets.all(AppSpacing.xs),
        indicator: BoxDecoration(
          color: selectedFill,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: clayEnabled ? clay.border : colors.border),
        ),
        splashBorderRadius: BorderRadius.circular(AppRadius.md),
        tabs: [for (final tab in tabs) Tab(text: tab.label)],
      ),
    );
  }

  int _initialIndexFor(List<_TabSpec> tabs) {
    // Source of truth is the live `?tab=` (so a deep-link / refresh / share lands right
    // without a router change); the constructor [initialTab] is the explicit fallback
    // (tests / future callers that pass it directly).
    final want =
        GoRouterState.of(context).uri.queryParameters['tab'] ??
        widget.initialTab;
    if (want == null) return 0;
    final i = tabs.indexWhere((t) => t.key == want);
    return i < 0 ? 0 : i;
  }

  // Reflect the active tab into `?tab=` so a refresh / share lands on the same tab. Uses
  // `replace` (not push) so the browser back button still leaves the profile in one step.
  void _syncTabToUrl(String tabKey) {
    if (!mounted) return;
    final uri = GoRouterState.of(context).uri;
    final next = uri.replace(
      queryParameters: {...uri.queryParameters, 'tab': tabKey},
    );
    context.replace(next.toString());
  }

  Widget _tabBody(
    BuildContext context,
    String key,
    ManagedUser u,
    bool canWrite,
  ) {
    switch (key) {
      case 'overview':
        return _scrollTab([
          _overviewTab(context, u),
        ], maxWidth: _fullRouteMaxWidth);
      case 'crm':
        return Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _fullRouteMaxWidth),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: context.employee360GutterX,
                vertical: AppSpacing.lg,
              ),
              child: CrmPerformanceView(userId: u.id, showPerson: false),
            ),
          ),
        );
      case 'job':
        return _scrollTab([_jobTab(context, u)]);
      case 'compensation':
        return _CompensationTab(user: u, onChanged: _reflectChange);
      case 'documents':
        return _DocumentsTab(
          user: u,
          canWrite: canWrite,
          onChanged: _reflectChange,
        );
      case 'attendance':
        return _AttendanceTab(user: u);
      case 'leave':
        return _LeaveTab(user: u);
      case 'assets':
        return EmployeeAssetsPanel(
          employeeId: u.id,
          employeeName: u.name,
          readOnly: !canWrite,
        );
      case 'details':
        return _DetailsTab(
          user: u,
          canWrite: canWrite,
          onChanged: _reflectChange,
        );
    }
    return const SizedBox.shrink();
  }

  // A centred, scrollable column shell shared by the lightweight (read-only) tabs.
  Widget _scrollTab(List<Widget> children, {double maxWidth = 760}) {
    return RefreshIndicator(
      onRefresh: _fetch,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.all(
          context.isCompact ? AppSpacing.lg : AppSpacing.xl,
        ),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxWidth),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── header ──────────────────────────────────────────────────────────────────────

  Widget _headerCard(ManagedUser u, {List<Widget> actions = const []}) {
    final identity = _profileIdentity(u);
    final compactActions = context.isCompact && actions.isNotEmpty;

    return HrmsClaySurface(
      key: const ValueKey('employee-identity-header'),
      padding: EdgeInsets.all(
        context.isCompact ? AppSpacing.lg : AppSpacing.xl,
      ),
      accent: AppColors.primary,
      compact: widget.inSheet,
      child: compactActions
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                identity,
                const SizedBox(height: AppSpacing.md),
                Align(
                  alignment: Alignment.centerRight,
                  child: Wrap(
                    spacing: AppSpacing.sm,
                    runSpacing: AppSpacing.sm,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: actions,
                  ),
                ),
              ],
            )
          : Row(
              children: [
                Expanded(child: identity),
                if (actions.isNotEmpty) ...[
                  const SizedBox(width: AppSpacing.lg),
                  Wrap(
                    spacing: AppSpacing.sm,
                    runSpacing: AppSpacing.sm,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: actions,
                  ),
                ],
              ],
            ),
    );
  }

  Widget _profileIdentity(ManagedUser u) {
    final employeeCode = u.empCode?.trim() ?? '';
    return Row(
      children: [
        Container(
          width: 56,
          height: 56,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: u.isActive
                ? const LinearGradient(
                    colors: [AppColors.primary, AppColors.secondary],
                  )
                : null,
            color: u.isActive ? null : context.colors.surfaceMuted,
            border: u.isActive
                ? null
                : Border.all(color: context.colors.border),
          ),
          child: Text(
            initialsOf(u.name),
            style: TextStyle(
              color: u.isActive ? Colors.white : context.colors.textSecondary,
              fontWeight: FontWeight.w800,
              fontSize: context.sectionTitleSize,
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.lg),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                u.name.isEmpty ? 'Unnamed' : u.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: context.colors.textPrimary,
                  fontWeight: FontWeight.w800,
                  fontSize: context.pageTitleSize,
                ),
              ),
              if ((u.designationName ?? '').isNotEmpty ||
                  (u.branchName ?? '').isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  [
                    u.designationName,
                    u.branchName,
                  ].where((s) => (s ?? '').isNotEmpty).join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: context.colors.textSecondary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              const SizedBox(height: AppSpacing.sm),
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.xs,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (employeeCode.isNotEmpty)
                    AppChip(
                      label: employeeCode,
                      variant: AppChipVariant.info,
                      icon: Icons.badge_outlined,
                    ),
                  RoleChip(role: u.role),
                  _statusChip(u.isActive),
                  if (!u.isEmailVerified) _pendingChip(),
                  // Documents completeness chip — amber/green, fed by the Documents tab's
                  // summary; hidden until it resolves so it never flashes a wrong colour.
                  if (!widget.inSheet) _CompletenessChip(userId: u.id),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _pendingCard(BuildContext context, ManagedUser u, bool canManage) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: context.isHrmsClay
          ? context.hrmsClay.raisedDecoration(
              accent: kPendingColor,
              compact: true,
            )
          : BoxDecoration(
              color: kPendingColor.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(color: kPendingColor.withValues(alpha: 0.35)),
            ),
      child: Row(
        children: [
          const Icon(
            Icons.hourglass_top_rounded,
            color: kPendingColor,
            size: 20,
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Text(
              'Invite pending — this user hasn\'t set their password yet.',
              style: TextStyle(
                color: context.colors.textPrimary,
                fontSize: 13,
                height: 1.35,
              ),
            ),
          ),
          if (canManage) ...[
            const SizedBox(width: AppSpacing.sm),
            AppButton(
              label: 'Resend',
              icon: Icons.mail_outline,
              variant: AppButtonVariant.secondary,
              onPressed: _resendInvite,
            ),
          ],
        ],
      ),
    );
  }

  // ── Overview tab (read-only roll-up) ────────────────────────────────────────────

  Widget _overviewTab(BuildContext context, ManagedUser u) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!widget.inSheet && !u.isEmailVerified) ...[
          _pendingCard(context, u, false),
          const SizedBox(height: AppSpacing.lg),
        ],
        LayoutBuilder(
          builder: (context, constraints) {
            final identity = _infoCard(
              context,
              'Identity & contact',
              Icons.badge_outlined,
              [
                _infoRow(Icons.mail_outline, 'Email', u.email ?? '—'),
                _infoRow(Icons.phone_outlined, 'Mobile', u.mobile ?? '—'),
                _infoRow(
                  Icons.verified_user_outlined,
                  'Email status',
                  u.isEmailVerified
                      ? 'Verified'
                      : 'Pending — invite not accepted yet',
                ),
                _infoRow(
                  Icons.login_outlined,
                  'Last login',
                  _fmtDateTime(u.lastLoginAt),
                ),
                _infoRow(Icons.event_outlined, 'Added', _fmtDate(u.createdAt)),
              ],
            );
            final employment = _infoCard(
              context,
              'Employment & access',
              Icons.work_outline_rounded,
              [
                _infoRow(
                  Icons.apartment_outlined,
                  'Branch',
                  u.branchName ?? '—',
                ),
                _infoRow(
                  Icons.badge_outlined,
                  'Designation',
                  u.designationName ?? '—',
                ),
                _infoRow(
                  Icons.supervisor_account_outlined,
                  'Reports to',
                  u.reportingToName ?? '—',
                ),
                _infoRow(
                  Icons.event_available_outlined,
                  'Joined',
                  _fmtDate(u.dateOfJoining),
                ),
                _infoRow(
                  Icons.headset_mic_outlined,
                  'CRM access',
                  u.isCrmUser ? 'Yes — works leads & customers' : 'No',
                ),
              ],
            );

            if (constraints.maxWidth < 900) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  identity,
                  const SizedBox(height: AppSpacing.lg),
                  employment,
                ],
              );
            }
            return IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: identity),
                  const SizedBox(width: AppSpacing.lg),
                  Expanded(child: employment),
                ],
              ),
            );
          },
        ),
      ],
    );
  }

  // ── Job tab ───────────────────────────────────────────────────────────────────────

  Widget _jobTab(BuildContext context, ManagedUser u) {
    return _infoCard(context, 'Job', Icons.work_outline_rounded, [
      _infoRow(Icons.apartment_outlined, 'Branch', u.branchName ?? '—'),
      _infoRow(
        Icons.account_tree_outlined,
        'Department',
        u.departmentName ?? '—',
      ),
      _infoRow(Icons.badge_outlined, 'Designation', u.designationName ?? '—'),
      _infoRow(Icons.schedule_outlined, 'Shift', u.shiftName ?? '—'),
      _infoRow(
        Icons.supervisor_account_outlined,
        'Reports to',
        u.reportingToName ?? '—',
      ),
      _infoRow(
        Icons.event_available_outlined,
        'Date of joining',
        _fmtDate(u.dateOfJoining),
      ),
      if (u.empCode != null && u.empCode!.isNotEmpty)
        _infoRow(Icons.numbers_outlined, 'Employee code', u.empCode!),
    ]);
  }

  Widget _infoCard(
    BuildContext context,
    String title,
    IconData icon,
    List<Widget> rows,
  ) {
    final clayEnabled = context.isHrmsClay;
    final claySurface = context.hrmsClay.semanticSurface(AppColors.primary);
    return Container(
      padding: EdgeInsets.all(
        context.isCompact ? AppSpacing.lg : AppSpacing.xl,
      ),
      decoration: clayEnabled
          ? context.hrmsClay.raisedDecoration(accent: AppColors.primary)
          : BoxDecoration(
              color: context.colors.surface,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(color: context.colors.border),
              boxShadow: context.colors.isDark ? null : AppShadow.sm,
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                icon,
                size: 18,
                color: clayEnabled
                    ? context.hrmsClay.semanticInk(
                        AppColors.primary,
                        background: claySurface,
                      )
                    : AppColors.primary,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    color: context.colors.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          ...rows,
        ],
      ),
    );
  }

  // The canonical status pills (AppChip owns the AA-safe ink + dark-mode treatment).
  Widget _statusChip(bool active) => AppChip(
    label: active ? 'Active' : 'Inactive',
    variant: active ? AppChipVariant.success : AppChipVariant.neutral,
    icon: active ? Icons.check_circle_outline : Icons.block_outlined,
  );

  Widget _pendingChip() => const AppChip(
    label: 'Pending',
    variant: AppChipVariant.warning,
    icon: Icons.hourglass_top_rounded,
  );

  Widget _infoRow(IconData icon, String label, String value) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.md),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: colors.fieldIconIdle),
          const SizedBox(width: AppSpacing.sm),
          SizedBox(
            width: 110,
            child: Text(
              label,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 13.5,
                fontWeight: FontWeight.w500,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _errorState(String message) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(AppSpacing.xxl),
      children: [
        const SizedBox(height: 40),
        const Icon(Icons.cloud_off_rounded, size: 56, color: AppColors.error),
        const SizedBox(height: AppSpacing.lg),
        Text(
          message,
          textAlign: TextAlign.center,
          style: TextStyle(color: context.colors.textPrimary, height: 1.4),
        ),
        const SizedBox(height: AppSpacing.xl),
        Center(
          child: AppButton(
            label: 'Retry',
            icon: Icons.refresh_rounded,
            onPressed: _fetch,
            keepLabelOnMobile: true,
          ),
        ),
      ],
    );
  }

  static String _fmtDate(DateTime? d) {
    if (d == null) return '—';
    return formatDate(d);
  }

  static String _fmtDateTime(DateTime? d) {
    if (d == null) return 'Never';
    return formatDateTime(d);
  }
}

// ════════════════════════════════════════════════════════════════════════════════════
// Tab-change → `?tab=` sync. A tiny listener wrapper so the page can react to the
// DefaultTabController's index without each tab owning routing logic.
// ════════════════════════════════════════════════════════════════════════════════════

class _TabSync extends StatefulWidget {
  const _TabSync({
    required this.tabKeys,
    required this.onChanged,
    required this.child,
  });
  final List<String> tabKeys;
  final ValueChanged<String> onChanged;
  final Widget child;

  @override
  State<_TabSync> createState() => _TabSyncState();
}

class _TabSyncState extends State<_TabSync> {
  TabController? _controller;
  int _last = -1;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final c = DefaultTabController.of(context);
    if (c != _controller) {
      _controller?.removeListener(_onTab);
      _controller = c..addListener(_onTab);
      _last = c.index;
    }
  }

  void _onTab() {
    final c = _controller;
    if (c == null || c.indexIsChanging) return;
    if (c.index == _last) return;
    _last = c.index;
    if (c.index >= 0 && c.index < widget.tabKeys.length) {
      widget.onChanged(widget.tabKeys[c.index]);
    }
  }

  @override
  void dispose() {
    _controller?.removeListener(_onTab);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

// ════════════════════════════════════════════════════════════════════════════════════
// Shared tab scaffolding
// ════════════════════════════════════════════════════════════════════════════════════

/// A centred, scrollable column used by the heavy tabs (so they share the Overview/Job
/// max-width + padding without re-deriving it). [onRefresh] wires pull-to-refresh.
class _TabScaffold extends StatelessWidget {
  const _TabScaffold({required this.children, this.onRefresh});
  final List<Widget> children;
  final Future<void> Function()? onRefresh;

  @override
  Widget build(BuildContext context) {
    final list = ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.all(
        context.isCompact ? AppSpacing.lg : AppSpacing.xl,
      ),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        ),
      ],
    );
    if (onRefresh == null) return list;
    return RefreshIndicator(onRefresh: onRefresh!, child: list);
  }
}

/// A branded error+Retry block for a lazily-loaded tab (distinct from the page-level
/// invalid-id state — this is "this tab couldn't load", with a tab-scoped retry).
class _TabError extends StatelessWidget {
  const _TabError({required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(AppSpacing.xxl),
      children: [
        const SizedBox(height: 40),
        const Icon(Icons.cloud_off_rounded, size: 56, color: AppColors.error),
        const SizedBox(height: AppSpacing.lg),
        Text(
          message,
          textAlign: TextAlign.center,
          style: TextStyle(color: context.colors.textPrimary, height: 1.4),
        ),
        const SizedBox(height: AppSpacing.xl),
        Center(
          child: AppButton(
            label: 'Retry',
            icon: Icons.refresh_rounded,
            onPressed: onRetry,
            keepLabelOnMobile: true,
          ),
        ),
      ],
    );
  }
}

/// Maps a Dio failure to a friendly, tab-appropriate line. `not_migrated` / 404 are the
/// expected pre-launch / out-of-branch cases the tabs must handle gracefully.
String _tabDioMsg(DioException e, {required String noun}) {
  final code = e.response?.data is Map
      ? (e.response!.data as Map)['error']?.toString()
      : null;
  if (code == 'not_migrated') {
    return '$noun isn\'t available yet — the HR tables haven\'t been set up.';
  }
  if (e.response?.statusCode == 404 || code == 'not_found') {
    return 'No $noun to show for this employee.';
  }
  if (e.response?.statusCode == 403 || code == 'forbidden') {
    return 'You don\'t have access to this employee\'s $noun.';
  }
  if (e.type == DioExceptionType.connectionError ||
      e.type == DioExceptionType.connectionTimeout) {
    return 'Could not reach the server. Check your connection and retry.';
  }
  return 'Could not load $noun. Please try again.';
}

// ════════════════════════════════════════════════════════════════════════════════════
// Compensation tab (admin) — the effective-dated monthly/daily pay editor + version
// history; shows the resolved Payroll Group with a link to Payroll Groups. Day 6.
// ════════════════════════════════════════════════════════════════════════════════════

class _CompensationTab extends StatefulWidget {
  const _CompensationTab({required this.user, required this.onChanged});

  final ManagedUser user;
  final Future<void> Function() onChanged;

  @override
  State<_CompensationTab> createState() => _CompensationTabState();
}

class _CompensationTabState extends State<_CompensationTab> {
  final TextEditingController _rate = TextEditingController();
  final TextEditingController _reason = TextEditingController();
  final TextEditingController _effectiveFrom = TextEditingController();

  CompensationHistory? _history;
  bool _loading = true;
  bool _saving = false;
  String? _error;
  String _payBasis = 'monthly';
  DateTime _effectiveDate = DateTime.now();

  @override
  void initState() {
    super.initState();
    _effectiveFrom.text = formatDate(_effectiveDate);
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _rate.dispose();
    _reason.dispose();
    _effectiveFrom.dispose();
    super.dispose();
  }

  static String _iso(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}-'
      '${value.month.toString().padLeft(2, '0')}-'
      '${value.day.toString().padLeft(2, '0')}';

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final history = await context.read<CompensationApi>().list(
        widget.user.id,
      );
      if (!mounted) return;
      setState(() {
        _history = history;
        _loading = false;
        final current = history.current;
        if (current != null) {
          _payBasis = current.payBasis;
          _rate.text = _plainNumber(current.rateAmount);
        } else {
          final legacy = double.tryParse(widget.user.monthlySalary ?? '');
          if (legacy != null) _rate.text = _plainNumber(legacy);
        }
      });
    } on DioException catch (e) {
      if (!mounted) return;
      final data = e.response?.data;
      final code = data is Map ? data['error']?.toString() : null;
      setState(() {
        _loading = false;
        _error = code == 'compensation_not_migrated'
            ? 'The compensation migration is pending. Existing salary remains unchanged until the owner runs it.'
            : e.type == DioExceptionType.connectionError
            ? 'Could not reach the server. Check your connection and retry.'
            : 'Could not load compensation. Please try again.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load compensation. Please try again.';
      });
    }
  }

  static String _plainNumber(num value) {
    final d = value.toDouble();
    return d == d.roundToDouble() ? d.toInt().toString() : d.toString();
  }

  Future<void> _pickEffectiveDate() async {
    final picked = await showBrandDatePicker(
      context,
      initial: _effectiveDate,
      title: 'Compensation effective from',
    );
    if (picked == null || !mounted) return;
    setState(() {
      _effectiveDate = picked;
      _effectiveFrom.text = formatDate(picked);
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    final rate = double.tryParse(_rate.text.trim());
    final reason = _reason.text.trim();
    if (rate == null || rate <= 0) {
      AppSnack.warning(context, 'Enter a pay rate greater than zero.');
      return;
    }
    if (reason.length < 3) {
      AppSnack.warning(context, 'Add a short reason for this pay version.');
      return;
    }
    setState(() => _saving = true);
    try {
      await context.read<CompensationApi>().create(
        widget.user.id,
        effectiveFrom: _iso(_effectiveDate),
        payBasis: _payBasis,
        rateAmount: rate,
        reason: reason,
      );
      if (!mounted) return;
      AppSnack.success(
        context,
        'New compensation version saved.',
        title: 'Compensation updated',
      );
      _reason.clear();
      setState(() => _saving = false);
      await _load();
      await widget.onChanged();
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      final data = e.response?.data;
      final code = data is Map ? data['error']?.toString() : null;
      AppSnack.error(context, switch (code) {
        'effective_date_conflict' =>
          'A compensation version already starts on this date.',
        'compensation_overlap' =>
          'This effective date overlaps an existing pay version.',
        'invalid_group' ||
        'invalid_payroll_group' => 'Choose an active payroll group.',
        'compensation_not_migrated' =>
          'The owner must run the compensation migration first.',
        _ => 'Could not save compensation. Please try again.',
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      AppSnack.error(context, 'Could not save compensation. Please try again.');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const BrandLoadingView();
    if (_error != null) {
      return _TabScaffold(
        onRefresh: _load,
        children: [
          EmptyState(
            icon: Icons.payments_outlined,
            title: 'Compensation unavailable',
            message: _error!,
            actionLabel: 'Retry',
            onAction: _load,
          ),
        ],
      );
    }
    return _TabScaffold(
      onRefresh: _load,
      children: [
        _currentSection(),
        const SizedBox(height: AppSpacing.lg),
        _newVersionSection(),
        const SizedBox(height: AppSpacing.lg),
        _historySection(),
      ],
    );
  }

  Widget _currentSection() {
    final current = _history?.current;
    return FormSection(
      title: 'Current compensation',
      subtitle: 'This effective record is the salary source payroll uses.',
      icon: Icons.payments_outlined,
      children: [
        if (current == null)
          _notice(
            widget.user.monthlySalary == null
                ? 'No compensation is set. Create the first effective version below.'
                : 'A legacy monthly salary exists, but no canonical compensation version is active yet. Save it below after the migration is ready.',
          )
        else ...[
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              AppChip(
                label: current.payBasis == 'daily'
                    ? 'Daily rate'
                    : 'Monthly salary',
                icon: current.payBasis == 'daily'
                    ? Icons.today_outlined
                    : Icons.calendar_month_outlined,
                variant: AppChipVariant.info,
              ),
              AppChip(
                label: 'Effective ${formatDate(current.effectiveFrom)}',
                icon: Icons.event_available_outlined,
                variant: AppChipVariant.neutral,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          _summaryRow(
            current.payBasis == 'daily' ? 'Rate per day' : 'Monthly gross',
            '₹${inr(current.rateAmount)}',
          ),
          _summaryRow('Version', current.version.toString()),
          _summaryRow('Reason', current.reason.isEmpty ? '—' : current.reason),
        ],
        const Divider(height: AppSpacing.xl),
        _summaryRow('Payroll group', _resolvedGroupName()),
        _summaryRow(
          'Group source',
          _groupSourceLabel(
            _history?.payrollGroupResolutionSource ?? 'unresolved',
          ),
        ),
        Align(
          alignment: Alignment.centerRight,
          child: AppButton(
            label: 'Open payroll groups',
            icon: Icons.open_in_new_rounded,
            variant: AppButtonVariant.secondary,
            keepLabelOnMobile: true,
            onPressed: () =>
                context.push(withNavSource('/app/payroll-groups', 'users')),
          ),
        ),
      ],
    );
  }

  Widget _newVersionSection() {
    return FormSection(
      title: _history?.current == null
          ? 'Set compensation'
          : 'Create a new effective version',
      subtitle:
          'Past payroll stays frozen; this version applies from the selected date.',
      icon: Icons.edit_calendar_outlined,
      children: [
        AppSearchableSelect<String>(
          value: _payBasis,
          label: 'Pay basis',
          icon: Icons.schedule_outlined,
          items: const [
            AppSearchableItem('monthly', 'Monthly salary'),
            AppSearchableItem('daily', 'Daily rate'),
          ],
          onChanged: (value) => setState(() => _payBasis = value ?? 'monthly'),
        ),
        const SizedBox(height: AppSpacing.md),
        AppTextField(
          controller: _rate,
          label: _payBasis == 'daily'
              ? 'Rate per day (₹)'
              : 'Monthly gross salary (₹)',
          icon: Icons.currency_rupee_rounded,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        AppTextField(
          controller: _effectiveFrom,
          label: 'Effective from',
          icon: Icons.event_available_outlined,
          readOnly: true,
          onTap: _pickEffectiveDate,
        ),
        const SizedBox(height: AppSpacing.md),
        AppTextField(
          controller: _reason,
          label: 'Reason *',
          hint: 'e.g. Annual revision, joining salary, daily-rate change',
          icon: Icons.notes_outlined,
          maxLines: 2,
        ),
        const SizedBox(height: AppSpacing.lg),
        Align(
          alignment: Alignment.centerRight,
          child: AppButton(
            label: 'Save pay version',
            icon: Icons.check_rounded,
            loading: _saving,
            keepLabelOnMobile: true,
            onPressed: _saving ? null : _save,
          ),
        ),
      ],
    );
  }

  Widget _historySection() {
    final versions = _history?.versions ?? const <CompensationVersion>[];
    return FormSection(
      title: 'Version history',
      subtitle: 'Read-only audit of effective employee pay.',
      icon: Icons.history_rounded,
      children: [
        if (versions.isEmpty)
          Text(
            'No saved compensation versions yet.',
            style: TextStyle(color: context.colors.textSecondary),
          )
        else
          for (final version in versions) ...[
            _versionRow(version),
            if (version != versions.last) const Divider(height: AppSpacing.lg),
          ],
      ],
    );
  }

  Widget _versionRow(CompensationVersion version) {
    final status = version.isCurrent
        ? 'Current'
        : version.isUpcoming
        ? 'Upcoming'
        : 'Historical';
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Version ${version.version} · ${version.payBasis == 'daily' ? '₹${inr(version.rateAmount)}/day' : '₹${inr(version.rateAmount)}/month'}',
                style: TextStyle(
                  color: context.colors.textPrimary,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                formatDateRange(version.effectiveFrom, version.effectiveTo),
                style: TextStyle(
                  color: context.colors.textSecondary,
                  fontSize: 12.5,
                ),
              ),
              if (version.reason.isNotEmpty)
                Text(
                  version.reason,
                  style: TextStyle(
                    color: context.colors.textSecondary,
                    fontSize: 12.5,
                  ),
                ),
            ],
          ),
        ),
        AppChip(
          label: status,
          variant: version.isCurrent
              ? AppChipVariant.success
              : version.isUpcoming
              ? AppChipVariant.info
              : AppChipVariant.neutral,
          dense: true,
        ),
      ],
    );
  }

  String _resolvedGroupName() {
    final group = _history?.resolvedPayrollGroup;
    if (group == null) {
      return 'Not assigned — employee is excluded from payroll';
    }
    return group.isActive ? group.name : '${group.name} (inactive)';
  }

  String _groupSourceLabel(String source) => switch (source) {
    'employee_assignment' => 'Employee assignment',
    'branch_assignment' => 'Branch assignment',
    _ => 'Unresolved',
  };

  Widget _summaryRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 132,
            child: Text(
              label,
              style: TextStyle(
                color: context.colors.textSecondary,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                color: context.colors.textPrimary,
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _notice(String text) {
    return HrmsClaySurface(
      padding: const EdgeInsets.all(AppSpacing.md),
      accent: AppColors.warning,
      compact: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.info_outline_rounded,
            color: AppColors.warning,
            size: 18,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                color: context.colors.textPrimary,
                fontSize: 12.5,
                height: 1.35,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ════════════════════════════════════════════════════════════════════════════════════
// Details tab — Statutory (admin) + Bank (admin) + Personal inline editors → PATCH. Day 6.
// ════════════════════════════════════════════════════════════════════════════════════

class _DetailsTab extends StatefulWidget {
  const _DetailsTab({
    required this.user,
    required this.canWrite,
    required this.onChanged,
  });
  final ManagedUser user;
  final bool canWrite;
  final Future<void> Function() onChanged;

  @override
  State<_DetailsTab> createState() => _DetailsTabState();
}

class _DetailsTabState extends State<_DetailsTab> {
  // Statutory
  final _pfAccount = TextEditingController();
  final _uan = TextEditingController();
  final _esicIp = TextEditingController();
  final _pan = TextEditingController();
  late bool _pfApplicable;
  late bool _esiApplicable;
  // Bank
  final _bankAccount = TextEditingController();
  final _bankIfsc = TextEditingController();
  final _bankName = TextEditingController();
  final _bankHolder = TextEditingController();
  // Personal
  DateTime? _dob;
  final _dobText = TextEditingController();
  String _gender = '';
  final _address = TextEditingController();
  final _emgName = TextEditingController();
  final _emgPhone = TextEditingController();

  bool _savingStatutory = false;
  bool _savingBank = false;
  bool _savingPersonal = false;

  @override
  void initState() {
    super.initState();
    _seedFromUser(widget.user);
  }

  @override
  void didUpdateWidget(covariant _DetailsTab old) {
    super.didUpdateWidget(old);
    // Re-seed ONLY when a refetch actually swapped in a new user object (identity check) —
    // never on an unrelated rebuild (e.g. an AppState change), so an in-progress edit in one
    // section isn't clobbered while another is being saved.
    if (!identical(old.user, widget.user) && !_anySaving) {
      _seedFromUser(widget.user);
    }
  }

  bool get _anySaving => _savingStatutory || _savingBank || _savingPersonal;

  void _seedFromUser(ManagedUser u) {
    _pfAccount.text = (u.pfAccountNo ?? '').trim();
    _uan.text = (u.uanNo ?? '').trim();
    _esicIp.text = (u.esicIpNo ?? '').trim();
    _pan.text = (u.panNo ?? '').trim();
    _pfApplicable = u.pfApplicable ?? true;
    _esiApplicable = u.esiApplicable ?? true;
    _bankAccount.text = (u.bankAccountNo ?? '').trim();
    _bankIfsc.text = (u.bankIfsc ?? '').trim();
    _bankName.text = (u.bankName ?? '').trim();
    _bankHolder.text = (u.bankHolderName ?? '').trim();
    _dob = u.dob;
    _dobText.text = _dob == null ? '' : formatDate(_dob!);
    _gender = (u.gender ?? '').trim();
    _address.text = (u.address ?? '').trim();
    _emgName.text = (u.emergencyContactName ?? '').trim();
    _emgPhone.text = (u.emergencyContactPhone ?? '').trim();
  }

  @override
  void dispose() {
    for (final c in [
      _pfAccount,
      _uan,
      _esicIp,
      _pan,
      _bankAccount,
      _bankIfsc,
      _bankName,
      _bankHolder,
      _dobText,
      _address,
      _emgName,
      _emgPhone,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  String? _orNull(String s) => s.trim().isEmpty ? null : s.trim();

  String? _ymd(DateTime? d) => d == null
      ? null
      : '${d.year.toString().padLeft(4, '0')}-'
            '${d.month.toString().padLeft(2, '0')}-'
            '${d.day.toString().padLeft(2, '0')}';

  Future<void> _save(
    String section,
    void Function(bool) setBusy,
    Future<ManagedUser?> Function(UserApi api) call,
  ) async {
    if (_anySaving) return;
    setState(() => setBusy(true));
    try {
      final updated = await call(context.read<UserApi>());
      if (!mounted) return;
      if (updated == null) {
        AppSnack.info(context, 'No changes to save.');
      } else {
        AppSnack.success(context, '$section saved.');
        await widget.onChanged();
      }
    } on DioException catch (e) {
      if (!mounted) return;
      final code = e.response?.data is Map
          ? (e.response!.data as Map)['error']?.toString()
          : null;
      AppSnack.error(
        context,
        code == 'invalid_body'
            ? 'Please check the values and try again.'
            : 'Could not save $section. Please try again.',
      );
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not save $section. Please try again.');
    } finally {
      if (mounted) setState(() => setBusy(false));
    }
  }

  Future<void> _saveStatutory() => _save(
    'Statutory details',
    (b) => _savingStatutory = b,
    (api) => api.update(
      widget.user.id,
      original: widget.user,
      pfAccountNo: _orNull(_pfAccount.text),
      uanNo: _orNull(_uan.text),
      esicIpNo: _orNull(_esicIp.text),
      panNo: _orNull(_pan.text),
      pfApplicable: _pfApplicable,
      esiApplicable: _esiApplicable,
    ),
  );

  Future<void> _saveBank() => _save(
    'Bank details',
    (b) => _savingBank = b,
    (api) => api.update(
      widget.user.id,
      original: widget.user,
      bankAccountNo: _orNull(_bankAccount.text),
      bankIfsc: _orNull(_bankIfsc.text),
      bankName: _orNull(_bankName.text),
      bankHolderName: _orNull(_bankHolder.text),
    ),
  );

  Future<void> _savePersonal() => _save(
    'Personal details',
    (b) => _savingPersonal = b,
    (api) => api.update(
      widget.user.id,
      original: widget.user,
      dob: _ymd(_dob),
      gender: _gender.isEmpty ? null : _gender,
      address: _orNull(_address.text),
      emergencyContactName: _orNull(_emgName.text),
      emergencyContactPhone: _orNull(_emgPhone.text),
    ),
  );

  @override
  Widget build(BuildContext context) {
    return _TabScaffold(
      children: [
        if (widget.canWrite) ...[
          _statutorySection(),
          const SizedBox(height: AppSpacing.lg),
          _bankSection(),
          const SizedBox(height: AppSpacing.lg),
        ] else ...[
          _readOnlyNotice(),
          const SizedBox(height: AppSpacing.lg),
        ],
        if (widget.canWrite) _personalSection() else _personalReadOnly(),
      ],
    );
  }

  Widget _readOnlyNotice() => Container(
    padding: const EdgeInsets.all(AppSpacing.md),
    decoration: context.isHrmsClay
        ? context.hrmsClay.recessedDecoration()
        : BoxDecoration(
            color: context.colors.surfaceMuted,
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(color: context.colors.softBorder),
          ),
    child: Row(
      children: [
        Icon(
          Icons.lock_outline_rounded,
          size: 17,
          color: context.colors.textSecondary,
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Text(
            'Statutory and bank details are managed by an admin.',
            style: TextStyle(
              color: context.colors.textSecondary,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    ),
  );

  Widget _statutorySection() {
    return FormSection(
      title: 'Statutory',
      subtitle: 'PF / ESIC enrolment IDs and applicability.',
      icon: Icons.account_balance_outlined,
      children: [
        AppTextField(
          controller: _pfAccount,
          label: 'PF account no.',
          icon: Icons.confirmation_number_outlined,
        ),
        const SizedBox(height: AppSpacing.md),
        AppTextField(
          controller: _uan,
          label: 'UAN',
          icon: Icons.badge_outlined,
          keyboardType: TextInputType.number,
        ),
        const SizedBox(height: AppSpacing.md),
        AppTextField(
          controller: _esicIp,
          label: 'ESIC IP no.',
          icon: Icons.local_hospital_outlined,
          keyboardType: TextInputType.number,
        ),
        const SizedBox(height: AppSpacing.md),
        AppTextField(
          controller: _pan,
          label: 'PAN',
          icon: Icons.credit_card_outlined,
          textCapitalization: TextCapitalization.characters,
        ),
        const SizedBox(height: AppSpacing.sm),
        _toggleRow(
          'PF applicable',
          'Provident Fund applies to this employee.',
          _pfApplicable,
          (v) => setState(() => _pfApplicable = v),
        ),
        _toggleRow(
          'ESI applicable',
          'Employee State Insurance applies to this employee.',
          _esiApplicable,
          (v) => setState(() => _esiApplicable = v),
        ),
        const SizedBox(height: AppSpacing.md),
        _saveButton('Save statutory', _savingStatutory, _saveStatutory),
      ],
    );
  }

  Widget _bankSection() {
    return FormSection(
      title: 'Bank',
      subtitle: 'Salary payout account.',
      icon: Icons.account_balance_wallet_outlined,
      children: [
        AppTextField(
          controller: _bankAccount,
          label: 'Account no.',
          icon: Icons.numbers_outlined,
          keyboardType: TextInputType.number,
        ),
        const SizedBox(height: AppSpacing.md),
        AppTextField(
          controller: _bankIfsc,
          label: 'IFSC',
          icon: Icons.tag_outlined,
          textCapitalization: TextCapitalization.characters,
        ),
        const SizedBox(height: AppSpacing.md),
        AppTextField(
          controller: _bankName,
          label: 'Bank name',
          icon: Icons.account_balance_outlined,
        ),
        const SizedBox(height: AppSpacing.md),
        AppTextField(
          controller: _bankHolder,
          label: 'Account holder name',
          icon: Icons.person_outline_rounded,
          textCapitalization: TextCapitalization.words,
        ),
        const SizedBox(height: AppSpacing.md),
        _saveButton('Save bank', _savingBank, _saveBank),
      ],
    );
  }

  Widget _personalSection() {
    return FormSection(
      title: 'Personal',
      subtitle: 'Date of birth, gender, address and emergency contact.',
      icon: Icons.person_outline_rounded,
      children: [
        _dobTile(),
        const SizedBox(height: AppSpacing.md),
        AppSearchableSelect<String>(
          value: _gender,
          label: 'Gender',
          icon: Icons.wc_outlined,
          items: const [
            AppSearchableItem('', 'Not set'),
            AppSearchableItem('male', 'Male'),
            AppSearchableItem('female', 'Female'),
            AppSearchableItem('other', 'Other'),
          ],
          onChanged: (v) => setState(() => _gender = v ?? ''),
        ),
        const SizedBox(height: AppSpacing.md),
        AppTextField(
          controller: _address,
          label: 'Address',
          icon: Icons.home_outlined,
          maxLines: 3,
          alignLabelWithHint: true,
        ),
        const SizedBox(height: AppSpacing.md),
        AppTextField(
          controller: _emgName,
          label: 'Emergency contact name',
          icon: Icons.contact_emergency_outlined,
          textCapitalization: TextCapitalization.words,
        ),
        const SizedBox(height: AppSpacing.md),
        AppTextField(
          controller: _emgPhone,
          label: 'Emergency contact phone',
          icon: Icons.phone_outlined,
          keyboardType: TextInputType.phone,
        ),
        const SizedBox(height: AppSpacing.md),
        _saveButton('Save personal', _savingPersonal, _savePersonal),
      ],
    );
  }

  // Read-only Personal view for non-admins (canWrite == false). The PATCH /v1/users/:id
  // behind "Save personal" is admin-only, so a manager who legitimately reaches the
  // Details tab sees values without any write affordance (no editors, no Save button) — same
  // tier as Statutory/Bank ("No dead actions").
  Widget _personalReadOnly() {
    String genderLabel() {
      switch (_gender) {
        case 'male':
          return 'Male';
        case 'female':
          return 'Female';
        case 'other':
          return 'Other';
        default:
          return '—';
      }
    }

    final dob = _dob == null ? '—' : formatDate(_dob);

    return FormSection(
      title: 'Personal',
      subtitle: 'Date of birth, gender, address and emergency contact.',
      icon: Icons.person_outline_rounded,
      children: [
        _roInfoRow(Icons.cake_outlined, 'Date of birth', dob),
        _roInfoRow(Icons.wc_outlined, 'Gender', genderLabel()),
        _roInfoRow(Icons.home_outlined, 'Address', _orDash(_address.text)),
        _roInfoRow(
          Icons.contact_emergency_outlined,
          'Emergency name',
          _orDash(_emgName.text),
        ),
        _roInfoRow(
          Icons.phone_outlined,
          'Emergency phone',
          _orDash(_emgPhone.text),
        ),
      ],
    );
  }

  String _orDash(String v) => v.trim().isEmpty ? '—' : v.trim();

  Widget _roInfoRow(IconData icon, String label, String value) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.md),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: colors.fieldIconIdle),
          const SizedBox(width: AppSpacing.sm),
          SizedBox(
            width: 120,
            child: Text(
              label,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 13.5,
                fontWeight: FontWeight.w500,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _dobTile() {
    return AppTextField(
      controller: _dobText,
      label: 'Date of birth',
      hint: 'Not set',
      icon: Icons.cake_outlined,
      readOnly: true,
      onTap: () async {
        final now = DateTime.now();
        final picked = await showBrandDatePicker(
          context,
          initial: _dob ?? DateTime(now.year - 25, now.month, now.day),
          firstDate: DateTime(1940),
          lastDate: now,
          title: 'Date of birth',
        );
        if (picked != null) {
          setState(() {
            _dob = picked;
            _dobText.text = formatDate(picked);
          });
        }
      },
    );
  }

  Widget _toggleRow(
    String title,
    String subtitle,
    bool value,
    ValueChanged<bool> onChanged,
  ) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.sm),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  subtitle,
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontSize: 12,
                    height: 1.3,
                  ),
                ),
              ],
            ),
          ),
          Switch(
            value: value,
            activeThumbColor: AppColors.primary,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }

  Widget _saveButton(String label, bool busy, VoidCallback onPressed) {
    return Align(
      alignment: Alignment.centerRight,
      child: AppButton(
        label: label,
        icon: Icons.check_rounded,
        loading: busy,
        keepLabelOnMobile: true,
        onPressed: busy ? null : onPressed,
      ),
    );
  }
}

// ════════════════════════════════════════════════════════════════════════════════════
// Documents tab — catalog grouped by category, per type upload (admin) / download (all)
// / delete (admin), fed by DocumentApi. The header completeness chip reads the same feed.
// Day 7.
// ════════════════════════════════════════════════════════════════════════════════════

class _DocumentsTab extends StatefulWidget {
  const _DocumentsTab({
    required this.user,
    required this.canWrite,
    required this.onChanged,
  });
  final ManagedUser user;
  final bool canWrite;
  final Future<void> Function() onChanged;

  @override
  State<_DocumentsTab> createState() => _DocumentsTabState();
}

class _DocumentsTabState extends State<_DocumentsTab> {
  List<DocumentType>? _types;
  DocumentList? _docs;
  bool _loading = true;
  String? _error;
  String? _busyDeleteId;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final api = context.read<DocumentApi>();
      final Future<List<DocumentType>> typesF = api.listDocumentTypes(
        widget.user.id,
      );
      final Future<DocumentList> docsF = api.listDocuments(widget.user.id);
      final types = await typesF;
      final docs = await docsF;
      if (!mounted) return;
      setState(() {
        _types = types;
        _docs = docs;
        _loading = false;
      });
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _tabDioMsg(e, noun: 'documents');
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load documents. Please try again.';
      });
    }
  }

  // Re-list after a successful upload/delete + bubble up so the header chip refreshes.
  Future<void> _refreshAfterChange() async {
    await _load();
    await widget.onChanged();
  }

  Future<void> _openDownload(EmployeeDocument d) async {
    final url = d.downloadUrl;
    if (url == null) {
      AppSnack.warning(
        context,
        'This document can\'t be opened — storage isn\'t set up.',
      );
      return;
    }
    try {
      final ok = await launchUrl(
        Uri.parse(url),
        mode: LaunchMode.externalApplication,
      );
      if (!ok && mounted) {
        AppSnack.error(context, 'Could not open the document.');
      }
    } catch (_) {
      if (mounted) AppSnack.error(context, 'Could not open the document.');
    }
  }

  Future<void> _deleteDoc(EmployeeDocument d) async {
    if (_busyDeleteId != null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => HrmsClayAlertDialog(
        backgroundColor: context.colors.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.lg),
        ),
        title: const Text('Delete document?'),
        content: Text(
          'This removes "${d.fileName}". This can\'t be undone.',
          style: TextStyle(color: context.colors.textSecondary, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.error),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busyDeleteId = d.id);
    try {
      await context.read<DocumentApi>().deleteDocument(widget.user.id, d.id);
      if (!mounted) return;
      AppSnack.success(context, 'Document deleted.');
      await _refreshAfterChange();
    } on DioException catch (_) {
      if (!mounted) return;
      AppSnack.error(
        context,
        'Could not delete the document. Please try again.',
      );
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(
        context,
        'Could not delete the document. Please try again.',
      );
    } finally {
      if (mounted) setState(() => _busyDeleteId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const BrandLoadingView();
    if (_error != null) return _TabError(message: _error!, onRetry: _load);

    final types = _types ?? const [];
    final docs = _docs?.documents ?? const [];
    if (types.isEmpty && docs.isEmpty) {
      return _TabScaffold(
        onRefresh: _load,
        children: const [
          SizedBox(height: AppSpacing.xxl),
          EmptyState(
            icon: Icons.folder_open_outlined,
            title: 'No document types',
            message:
                'Once your admin configures the document catalog, upload slots will appear here.',
          ),
        ],
      );
    }

    // Group types by category, preserving the server's sort order within each group.
    final byCategory = <String, List<DocumentType>>{};
    for (final t in types) {
      byCategory.putIfAbsent(t.category, () => []).add(t);
    }
    // Index uploaded docs by their type so each slot shows its file.
    final docsByType = <String, List<EmployeeDocument>>{};
    for (final d in docs) {
      docsByType.putIfAbsent(d.docTypeId, () => []).add(d);
    }

    return _TabScaffold(
      onRefresh: _load,
      children: [
        _completenessBanner(),
        const SizedBox(height: AppSpacing.lg),
        for (final entry in byCategory.entries) ...[
          _categorySection(entry.key, entry.value, docsByType),
          const SizedBox(height: AppSpacing.lg),
        ],
      ],
    );
  }

  Widget _completenessBanner() {
    final c = _docs?.completeness;
    if (c == null) return const SizedBox.shrink();
    final colors = context.colors;
    final complete = c.isComplete;
    final color = complete ? AppColors.success : AppColors.warning;
    final missing = [...c.missingMandatory, ...c.missingConditional];
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: context.isHrmsClay
          ? context.hrmsClay.raisedDecoration(
              accent: color,
              compact: true,
              radius: AppRadius.md,
            )
          : BoxDecoration(
              color: color.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: color.withValues(alpha: 0.3)),
            ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            complete ? Icons.verified_rounded : Icons.warning_amber_rounded,
            size: 18,
            color: color,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  complete ? 'Documents complete' : 'Documents incomplete',
                  style: TextStyle(
                    color: color,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                if (!complete) ...[
                  const SizedBox(height: 2),
                  Text(
                    'Still needed: ${missing.join(', ')}',
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      height: 1.3,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _categorySection(
    String category,
    List<DocumentType> types,
    Map<String, List<EmployeeDocument>> docsByType,
  ) {
    return FormSection(
      title: category.isEmpty ? 'Other' : category,
      icon: _categoryIcon(category),
      children: [
        for (var i = 0; i < types.length; i++) ...[
          if (i > 0)
            Divider(height: AppSpacing.xl, color: context.colors.softBorder),
          _typeRow(types[i], docsByType[types[i].id] ?? const []),
        ],
      ],
    );
  }

  IconData _categoryIcon(String category) {
    switch (category) {
      case 'Identity / KYC':
        return Icons.fingerprint_rounded;
      case 'Employment':
        return Icons.work_outline_rounded;
      case 'Education':
        return Icons.school_outlined;
      case 'Bank':
        return Icons.account_balance_outlined;
      case 'Statutory / Tax':
        return Icons.receipt_long_outlined;
      default:
        return Icons.folder_outlined;
    }
  }

  Widget _typeRow(DocumentType t, List<EmployeeDocument> uploaded) {
    final colors = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                t.name,
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (t.isMandatory) _miniTag('Required', AppChipVariant.danger),
            if (!t.isMandatory && t.conditionalRule != null)
              _miniTag('Conditional', AppChipVariant.warning),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        // Uploaded files (if any).
        for (final d in uploaded) ...[
          _uploadedRow(d),
          const SizedBox(height: AppSpacing.sm),
        ],
        // Upload affordance (admin write); bm/self are view-only.
        if (widget.canWrite)
          DocumentUploadField(
            userId: widget.user.id,
            docTypeId: t.id,
            label: uploaded.isEmpty ? 'Upload' : 'Add another',
            onUploaded: _refreshAfterChange,
          )
        else if (uploaded.isEmpty)
          Text(
            'Not uploaded yet.',
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
      ],
    );
  }

  Widget _uploadedRow(EmployeeDocument d) {
    final colors = context.colors;
    final busy = _busyDeleteId == d.id;
    final documentInk = context.isHrmsClay
        ? context.hrmsClay.semanticInk(
            AppColors.primary,
            background: context.hrmsClay.recessed,
          )
        : AppColors.primary;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: context.isHrmsClay
          ? context.hrmsClay.recessedDecoration()
          : BoxDecoration(
              color: colors.surfaceMuted,
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: colors.softBorder),
            ),
      child: Row(
        children: [
          Icon(Icons.description_outlined, size: 18, color: documentInk),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              d.fileName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          IconButton(
            tooltip: 'Download',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.download_rounded, size: 18),
            color: documentInk,
            onPressed: () => _openDownload(d),
          ),
          if (widget.canWrite)
            busy
                ? const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 10),
                    child: SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2.2),
                    ),
                  )
                : IconButton(
                    tooltip: 'Delete',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.delete_outline_rounded, size: 18),
                    color: AppColors.error,
                    onPressed: () => _deleteDoc(d),
                  ),
        ],
      ),
    );
  }

  // The canonical dense chip for these table-cell tags (§1.2 chip system).
  Widget _miniTag(String label, AppChipVariant variant) => Padding(
    padding: const EdgeInsets.only(left: AppSpacing.sm),
    child: AppChip(label: label, variant: variant, dense: true),
  );
}

// ════════════════════════════════════════════════════════════════════════════════════
// Attendance tab — the refactored attendance_history_view scoped to the target employee,
// self-actions hidden (admin/bm read-only drill-in). Day 7.
// ════════════════════════════════════════════════════════════════════════════════════

class _AttendanceTab extends StatelessWidget {
  const _AttendanceTab({required this.user});
  final ManagedUser user;

  @override
  Widget build(BuildContext context) {
    final api = context.read<AttendanceApi>();
    // The widget owns its own month picker + BrandLoadingView/empty/error; we inject the
    // target-scoped fetcher and hide the caller's self-service affordances.
    return AttendanceHistoryView(
      key: ValueKey('att-${user.id}'),
      userId: user.id,
      fetchMonth: (m) => api.fetchUserMonth(user.id, m),
      showSelfActions: false,
      padding: EdgeInsets.all(
        context.isCompact ? AppSpacing.lg : AppSpacing.xl,
      ),
    );
  }
}

// ════════════════════════════════════════════════════════════════════════════════════
// Leave tab — the target employee's requests + balances via the Day-3 endpoints, rendered
// with the same card/badge visuals as the self leave pages. Day 7.
// ════════════════════════════════════════════════════════════════════════════════════

class _LeaveTab extends StatefulWidget {
  const _LeaveTab({required this.user});
  final ManagedUser user;

  @override
  State<_LeaveTab> createState() => _LeaveTabState();
}

class _LeaveTabState extends State<_LeaveTab> {
  List<LeaveRequest>? _requests;
  List<LeaveBalance>? _balances;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final api = context.read<LeaveApi>();
      final Future<List<LeaveRequest>> reqF = api.requestsForUser(
        widget.user.id,
      );
      final Future<List<LeaveBalance>> balF = api.balanceForUser(
        widget.user.id,
      );
      final reqs = await reqF;
      final bals = await balF;
      if (!mounted) return;
      setState(() {
        _requests = reqs;
        _balances = bals;
        _loading = false;
      });
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _tabDioMsg(e, noun: 'leave');
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load leave. Please try again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const BrandLoadingView();
    if (_error != null) return _TabError(message: _error!, onRetry: _load);

    final requests = _requests ?? const [];
    final balances = _balances ?? const [];
    if (requests.isEmpty && balances.isEmpty) {
      return _TabScaffold(
        onRefresh: _load,
        children: const [
          SizedBox(height: AppSpacing.xxl),
          EmptyState(
            title: 'No leave yet',
            message: 'This employee has no leave history or balances to show.',
          ),
        ],
      );
    }

    return _TabScaffold(
      onRefresh: _load,
      children: [
        if (balances.isNotEmpty) ...[
          _balancesCard(balances),
          const SizedBox(height: AppSpacing.lg),
        ],
        _sectionLabel('Leave history'),
        const SizedBox(height: AppSpacing.sm),
        if (requests.isEmpty)
          _inlineNotice(
            Icons.info_outline_rounded,
            context.colors.textSecondary,
            'No leave requests on record.',
          )
        else
          for (final r in requests) ...[
            _requestCard(r),
            const SizedBox(height: AppSpacing.md),
          ],
      ],
    );
  }

  Widget _sectionLabel(String text) => Text(
    text,
    style: TextStyle(
      color: context.colors.textSecondary,
      fontSize: 12,
      fontWeight: FontWeight.w800,
      letterSpacing: 0.3,
    ),
  );

  Widget _balancesCard(List<LeaveBalance> balances) {
    final colors = context.colors;
    final claySurface = context.hrmsClay.semanticSurface(AppColors.primary);
    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: context.isHrmsClay
          ? context.hrmsClay.raisedDecoration(accent: AppColors.primary)
          : BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(color: colors.border),
              boxShadow: colors.isDark ? null : AppShadow.sm,
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.account_balance_wallet_outlined,
                size: 18,
                color: context.isHrmsClay
                    ? context.hrmsClay.semanticInk(
                        AppColors.primary,
                        background: claySurface,
                      )
                    : AppColors.primary,
              ),
              const SizedBox(width: AppSpacing.sm),
              Text(
                'Leave balances',
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [for (final b in balances) LeaveBalanceChip(balance: b)],
          ),
        ],
      ),
    );
  }

  Widget _requestCard(LeaveRequest r) {
    final colors = context.colors;
    final (Color color, String label, AppChipVariant variant) = _statusStyle(
      r.status,
      colors,
    );
    final note = r.rejectedReason;
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: context.isHrmsClay
          ? context.hrmsClay.raisedDecoration(accent: color)
          : BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(color: colors.softBorder),
              boxShadow: colors.isDark ? null : AppShadow.sm,
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 4,
            child: DecoratedBox(decoration: BoxDecoration(color: color)),
          ),
          Padding(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        r.leaveTypeName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    AppChip(label: label, variant: variant),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),
                _leaveRow('Dates', _dateLine(r)),
                _leaveRow('Duration', _days(r.totalDays)),
                if ((r.reason ?? '').trim().isNotEmpty)
                  _leaveRow('Reason', r.reason!.trim()),
                if (note != null && note.trim().isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.sm),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(AppSpacing.sm),
                    decoration: context.isHrmsClay
                        ? BoxDecoration(
                            color: context.hrmsClay.semanticSurface(
                              AppColors.error,
                            ),
                            borderRadius: BorderRadius.circular(AppRadius.sm),
                            border: Border.all(
                              color: context.hrmsClay.semanticBorder(
                                AppColors.error,
                              ),
                            ),
                          )
                        : BoxDecoration(
                            color: AppColors.error.withValues(alpha: 0.07),
                            borderRadius: BorderRadius.circular(AppRadius.sm),
                            border: Border.all(
                              color: AppColors.error.withValues(alpha: 0.18),
                            ),
                          ),
                    child: Text(
                      'Admin note: ${note.trim()}',
                      style: const TextStyle(
                        color: AppColors.error,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        height: 1.3,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _leaveRow(String label, String value) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 92,
            child: Text(
              label,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 13,
                fontWeight: FontWeight.w600,
                height: 1.3,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _inlineNotice(IconData icon, Color color, String text) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(AppSpacing.md),
    decoration: context.isHrmsClay
        ? BoxDecoration(
            color: context.hrmsClay.semanticSurface(color),
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(color: context.hrmsClay.semanticBorder(color)),
          )
        : BoxDecoration(
            color: color.withValues(alpha: 0.07),
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(color: color.withValues(alpha: 0.18)),
          ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 17, color: color),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              color: context.colors.textPrimary,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              height: 1.35,
            ),
          ),
        ),
      ],
    ),
  );

  // ── leave formatting (mirrors leave_history_page.dart) ──────────────────────────
  // colour drives the card's top accent stripe; the variant drives the shared AppChip.
  static (Color, String, AppChipVariant) _statusStyle(
    String status,
    AppPalette colors,
  ) {
    switch (status) {
      case 'pending':
        return (AppColors.warning, 'Pending review', AppChipVariant.warning);
      case 'approved':
        return (AppColors.success, 'Approved', AppChipVariant.success);
      case 'rejected':
        return (AppColors.error, 'Rejected', AppChipVariant.danger);
      case 'cancelled':
        return (colors.textSecondary, 'Cancelled', AppChipVariant.neutral);
      case 'withdrawn':
        return (colors.textSecondary, 'Withdrawn', AppChipVariant.neutral);
      default:
        return (colors.textSecondary, 'Processing…', AppChipVariant.neutral);
    }
  }

  static String _days(double n) {
    final s = n == n.roundToDouble()
        ? n.toStringAsFixed(0)
        : n.toStringAsFixed(1);
    return '$s ${n == 1 ? 'day' : 'days'}';
  }

  String _dateLine(LeaveRequest r) {
    if (r.isHalfDay) {
      final s = (r.halfDaySession ?? '').toUpperCase();
      final suffix = (s == 'AM' || s == 'PM')
          ? ' · half day $s'
          : ' · half day';
      return '${formatDate(r.fromDate)}$suffix';
    }
    if (r.fromDate == r.toDate) return formatDate(r.fromDate);
    return '${formatDate(r.fromDate)}  →  ${formatDate(r.toDate)}';
  }
}

// ════════════════════════════════════════════════════════════════════════════════════
// Header completeness chip — a lightweight, best-effort fetch of the documents
// completeness summary so the header shows amber/green without coupling to the tab. Fails
// silent (renders nothing) so a pre-migration / out-of-scope read never breaks the header.
// ════════════════════════════════════════════════════════════════════════════════════

class _CompletenessChip extends StatefulWidget {
  const _CompletenessChip({required this.userId});
  final String userId;

  @override
  State<_CompletenessChip> createState() => _CompletenessChipState();
}

class _CompletenessChipState extends State<_CompletenessChip> {
  DocumentCompleteness? _completeness;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    try {
      final docs = await context.read<DocumentApi>().listDocuments(
        widget.userId,
      );
      if (!mounted) return;
      setState(() => _completeness = docs.completeness);
    } catch (_) {
      if (!mounted) return;
      setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = _completeness;
    if (_failed || c == null) return const SizedBox.shrink();
    final complete = c.isComplete;
    // The canonical status pill — icon + variant so it never reads by colour alone.
    return AppChip(
      label: complete ? 'Docs complete' : 'Docs incomplete',
      variant: complete ? AppChipVariant.success : AppChipVariant.warning,
      icon: complete ? Icons.verified_rounded : Icons.warning_amber_rounded,
    );
  }
}
