import 'package:flutter/foundation.dart' show kIsWeb, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/hrms_clay.dart';
import '../../core/home_route.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../services/auth_api.dart';
import '../../services/call_log_bridge.dart';
import '../../services/calling_api.dart';
import '../../services/call_sync_api.dart';
import '../../services/movement_lifecycle_coordinator.dart';
import '../../services/settings_api.dart';
import '../../state/app_state.dart';
import '../../state/integration_status_controller.dart';
import '../../state/notifications_controller.dart';
import '../../state/tenant_brand_controller.dart';
import '../../state/theme_controller.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_confirm.dart';
import '../../widgets/app_navigation_visual.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/brand_logo.dart';
import '../../widgets/connectivity_banner.dart';
import '../../widgets/page_backdrop.dart';
import 'notifications_panel.dart';
import '../../widgets/help_drawer.dart';

TextStyle? _capAuthenticatedStyle(TextStyle? style) {
  final size = style?.fontSize;
  if (style == null || size == null || size <= 16) return style;
  return style.copyWith(fontSize: 16);
}

TextTheme _capAuthenticatedTextTheme(TextTheme source) => source.copyWith(
  displayLarge: _capAuthenticatedStyle(source.displayLarge),
  displayMedium: _capAuthenticatedStyle(source.displayMedium),
  displaySmall: _capAuthenticatedStyle(source.displaySmall),
  headlineLarge: _capAuthenticatedStyle(source.headlineLarge),
  headlineMedium: _capAuthenticatedStyle(source.headlineMedium),
  headlineSmall: _capAuthenticatedStyle(source.headlineSmall),
  titleLarge: _capAuthenticatedStyle(source.titleLarge),
  titleMedium: _capAuthenticatedStyle(source.titleMedium),
  titleSmall: _capAuthenticatedStyle(source.titleSmall),
  bodyLarge: _capAuthenticatedStyle(source.bodyLarge),
  bodyMedium: _capAuthenticatedStyle(source.bodyMedium),
  bodySmall: _capAuthenticatedStyle(source.bodySmall),
  labelLarge: _capAuthenticatedStyle(source.labelLarge),
  labelMedium: _capAuthenticatedStyle(source.labelMedium),
  labelSmall: _capAuthenticatedStyle(source.labelSmall),
);

ThemeData _authenticatedUiTheme(ThemeData source) {
  final clay = source.brightness == Brightness.dark
      ? HrmsClayTokens.dark
      : HrmsClayTokens.light;
  final clayShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(AppRadius.lg),
    side: BorderSide(color: clay.border),
  );
  return source.copyWith(
    textTheme: _capAuthenticatedTextTheme(source.textTheme),
    primaryTextTheme: _capAuthenticatedTextTheme(source.primaryTextTheme),
    cardTheme: source.cardTheme.copyWith(
      color: clay.porcelain,
      surfaceTintColor: Colors.transparent,
      shadowColor: clay.depthShadow,
      elevation: AppSpacing.xs,
      shape: clayShape,
    ),
    dialogTheme: source.dialogTheme.copyWith(
      backgroundColor: clay.porcelain,
      surfaceTintColor: Colors.transparent,
      shadowColor: clay.depthShadow,
      elevation: AppSpacing.sm,
      shape: clayShape,
    ),
    bottomSheetTheme: source.bottomSheetTheme.copyWith(
      backgroundColor: clay.porcelain,
      modalBackgroundColor: clay.porcelain,
      surfaceTintColor: Colors.transparent,
      shadowColor: clay.depthShadow,
      elevation: AppSpacing.sm,
      modalElevation: AppSpacing.sm,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(AppRadius.lg),
        ),
        side: BorderSide(color: clay.border),
      ),
    ),
  );
}

/// The rectangle a page is allowed to occupy inside the shell — everything left
/// of it belongs to the nav rail, and on a phone it is the whole window.
///
/// This exists so a band test can assert what a page's gutter RENDERS AS rather
/// than what its `Padding` widget declares. Reading the property proves the
/// contract getter was called; it cannot see an ancestor adding a second inset.
/// Deleting `horizontalPadding: 0` from a page inside `AttendanceContent` once
/// left its band test passing ten of ten while the page rendered 16 + 16 = 32 on
/// a phone, and adversarial verifiers later found the mirror case — a LEFT-only
/// ancestor inset — invisible to a right-edge check. Comparing a page block
/// against this key catches both sides.
const Key appShellBodyKey = ValueKey<String>('app-shell-body');

/// Branded chrome for the authenticated app: a dual-theme left nav (light
/// surface in light mode, dark in dark mode — same [AppPalette] family as the
/// page content) + a topbar with the account menu. Wrap each app screen's
/// body in [AppShell].
///
/// The desktop nav is a **collapsible rail**: collapsed by default (72px, icons
/// only) and it **expands on mouse hover** (248px, icons + labels), animating
/// smoothly. The active page stays highlighted even while collapsed, and
/// collapsed items carry tooltips so the user is never lost. On narrow screens
/// (≤900px) the nav becomes a bottom bar + "More" sheet (no drawer).
class AppShell extends StatefulWidget {
  const AppShell({
    super.key,
    required this.child,
    this.activeNav = 'leads',
    this.pageVisualId,
    this.title,
    this.showBack = false,
    this.backFallback,
    this.onBack,
    this.actions,
    this.floatingActionButton,
  });

  final Widget child;
  final String activeNav;

  /// Optional local page identity. The navbar remains selected by [activeNav],
  /// while a hub child can reuse its own card icon/color in the page header.
  final String? pageVisualId;

  /// Optional pushed-page title rendered in the body context bar below the
  /// frozen brand top bar.
  final String? title;

  /// Show a back arrow in the top bar that pops the route — for pushed detail/form/chat sub-pages.
  final bool showBack;

  /// Where the back arrow goes when there's nothing to pop (a notification deep-link / cold start /
  /// desktop with no system back). Defaults to '/app'. Deep-linkable pages pass their own section
  /// (e.g. '/app/attendance') — or a role-aware route computed at build time — so the user lands
  /// somewhere sensible instead of always the lead inbox.
  final String? backFallback;

  /// Optional body-context back handler for multi-step flows. The frozen top
  /// bar never consumes this; the below-bar context row does.
  final VoidCallback? onBack;

  /// Page-specific top-bar actions, shown BEFORE the standard theme/help/bell/account actions.
  final List<Widget>? actions;

  /// Optional floating action button (replaces a page's own Scaffold FAB).
  final Widget? floatingActionButton;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  static const double _railCollapsed = 72;
  static const double _railExpanded = 248;

  bool _loggingOut = false;
  bool _navHovered = false;

  // The id of the user whose first-run call-permission ask we've already evaluated THIS process.
  // Claimed synchronously (before any await) so two AppShells mounting in the same frame can't
  // double-prompt; keyed by user id (not a bare bool) so a DIFFERENT user on a shared device — after
  // an explicit logout OR a silent dead-session expiry — is still evaluated without a manual reset.
  // Persistent "already asked THIS user on THIS device" lives in SharedPreferences below.
  static String? _callPermPromptedUserId;

  @override
  void initState() {
    super.initState();
    // Front-load the call-log permission ask to first app entry (for call-tracked AGENTS on
    // Android) so the Call-logs page can assume the happy path instead of nagging on every visit.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _maybePromptCallPermission(),
    );
  }

  /// One-time, per-agent, per-device first-run prompt for Android call-log access. No-ops on
  /// web/iOS, for the owner (never call-tracked) and non-CRM employees, when already granted, or
  /// when already asked once. The Call-logs page's permission card stays as the fallback if denied.
  Future<void> _maybePromptCallPermission() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    if (!mounted) return;
    final user = context.read<AppState>().currentUser;
    if (user == null) {
      return; // session still loading — a later AppShell mount retries
    }
    if (_callPermPromptedUserId == user.id) {
      return; // already evaluated this user this process
    }
    _callPermPromptedUserId =
        user.id; // claim synchronously, before any await (race-safe)
    // The owner (super_admin) is never call-tracked; HR-only employees have no call surface.
    if (user.role == 'super_admin' || !user.isCrmUser) return;
    CallLogBridge bridge;
    try {
      bridge = context.read<CallLogBridge>();
    } catch (_) {
      return; // no provider (e.g. a render test) — nothing to prompt
    }
    final SharedPreferences prefs;
    try {
      prefs = await SharedPreferences.getInstance();
    } catch (_) {
      return; // no prefs platform (e.g. a widget test without a mock) — skip silently
    }
    final key = 'call_perm_prompted_${user.id}';
    if (prefs.getBool(key) ?? false) {
      return; // already asked this user on this device
    }
    CallLogPermissionStatus status;
    try {
      status = await bridge.permissionStatus();
    } catch (_) {
      return; // can't resolve status — leave the flag unset so a future launch can still ask
    }
    // Unsupported device, or already granted → record that there's nothing to ask and move on.
    if (!status.supported || status.canReadCalls) {
      await prefs.setBool(key, true);
      return;
    }
    if (!mounted) return;
    final allow = await _showCallPermissionSheet();
    await prefs.setBool(key, true); // asked once, regardless of the answer
    if (allow == true) {
      try {
        await bridge.requestPermissions();
      } catch (_) {
        /* the OS prompt failed to open — the Call-logs page can retry */
      }
    }
  }

  /// First-run explainer sheet. Returns true when the agent taps "Allow access", null/false on
  /// "Not now" or dismiss. Pure UI — the caller performs the actual OS permission request.
  Future<bool?> _showCallPermissionSheet() {
    return showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: AppColors.scrim,
      builder: (sheetContext) {
        final colors = sheetContext.colors;
        return SafeArea(
          top: false,
          child: Container(
            margin: const EdgeInsets.all(AppSpacing.md),
            padding: const EdgeInsets.all(AppSpacing.xl),
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(color: colors.border),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: AppColors.primary.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(AppRadius.md),
                        border: Border.all(
                          color: AppColors.primary.withValues(alpha: 0.16),
                        ),
                      ),
                      child: const Icon(
                        Icons.phone_in_talk_outlined,
                        color: AppColors.primary,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: Text(
                        'Sync your office calls',
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontSize: sheetContext.sectionTitleSize,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),
                Text(
                  'Anvatrix logs your office-SIM calls to the CRM automatically so follow-ups never '
                  'slip. Allow call-log access once — your personal calls stay private on your phone.',
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontSize: 13.5,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: AppSpacing.lg),
                AppButton(
                  label: 'Allow access',
                  icon: Icons.lock_open_rounded,
                  fullWidth: true,
                  onPressed: () => Navigator.of(sheetContext).pop(true),
                ),
                const SizedBox(height: AppSpacing.sm),
                AppButton(
                  label: 'Not now',
                  variant: AppButtonVariant.tertiary,
                  fullWidth: true,
                  onPressed: () => Navigator.of(sheetContext).pop(false),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _logout() async {
    if (_loggingOut) return;
    final appState = context.read<AppState>();
    final authApi = context.read<AuthApi>();
    final movementLifecycle = context.read<MovementLifecycleCoordinator>();
    final callSyncApi = context.read<CallSyncApi>();
    final refresh = appState.refreshToken;
    setState(() => _loggingOut = true);

    final inspection = await movementLifecycle.inspectExplicitLogout();
    if (!mounted) return;
    if (!inspection.canContinue) {
      setState(() => _loggingOut = false);
      AppSnack.error(
        context,
        inspection.blockedMessage ?? 'Movement tracking could not be verified.',
        title: 'Movement still active',
      );
      return;
    }
    if (inspection.hasActiveMovement) {
      final decision = await showAppConfirm(
        context,
        title: 'End active movement and log out?',
        message:
            'Tracking will stop before logout so it cannot continue under the next account. Points already captured remain eligible for upload.',
        confirmLabel: 'End movement & log out',
        danger: true,
        icon: Icons.location_off_rounded,
      );
      if (!decision.confirmed) {
        if (mounted) setState(() => _loggingOut = false);
        return;
      }
    }
    if (!mounted) return;
    final movementEnd = await movementLifecycle.endExplicitLogout(inspection);
    if (!mounted) return;
    if (!movementEnd.allowed) {
      setState(() => _loggingOut = false);
      AppSnack.error(
        context,
        movementEnd.message ?? 'Movement tracking could not stop safely.',
        title: 'Logout paused',
      );
      return;
    }
    if (!movementEnd.serverRecorded) {
      AppSnack.warning(
        context,
        'Phone tracking was stopped, but the server could not record the end while offline.',
        title: 'Movement stopped locally',
      );
    }

    if (refresh != null && refresh.isNotEmpty) {
      try {
        await callSyncApi.revokeCurrentDevice();
      } catch (_) {
        // `/auth/logout` below revokes every installation on dual-stack
        // servers; local clear remains the offline hard boundary.
      }
      try {
        await authApi.logout(refresh);
      } catch (_) {
        // Best-effort revoke — clear locally regardless.
      }
    }
    if (!mounted) return;
    // clearSafely() fences movement, then onSessionCleared re-arms FCM so the
    // next login re-registers this device under the new bearer (no shared-device leak).
    await appState.clearSafely();
    _ownerMenuSyncedFor =
        null; // the next sign-in re-reads the owner preference
    if (!mounted) return;
    context.go('/login');
  }

  void _comingSoon(String label) =>
      AppSnack.info(context, '$label is coming soon.', title: 'Coming soon');

  void _ensureIntegrationStatus(IntegrationStatusController? controller) {
    if (controller == null || controller.loaded || controller.loading) return;
    final role = context.read<AppState>().currentUser?.role ?? '';
    if (!const {'super_admin', 'admin'}.contains(role)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || controller.loaded || controller.loading) return;
      controller.refresh(silent: true);
    });
  }

  /// The person whose calling duties were already asked for during this app run.
  static String? _callingDutiesAskedFor;

  /// CRM-Lite calling (23-Dec-2026): learn once per sign-in whether this person does thank-you /
  /// birthday / kitty calling, so "Calling" appears in their menu. Owner/admin always have it.
  /// Silent on failure — the menu item simply stays hidden.
  void _ensureCallingDuties(AppState appState) {
    final user = appState.currentUser;
    if (user == null || appState.callingDutiesKnown) return;
    if (const {'super_admin', 'admin'}.contains(user.role)) return;
    if (_callingDutiesAskedFor == user.id) return;
    _callingDutiesAskedFor = user.id;
    CallingApi? api;
    try {
      api = context.read<CallingApi>();
    } catch (_) {
      api = null; // not provided (a widget test) — nothing to ask
    }
    if (api == null) return;
    final asked = api;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        final s = await asked.summary();
        if (appState.currentUser?.id == user.id) {
          appState.setCallingDuties(s.myDuties);
        }
      } catch (_) {
        _callingDutiesAskedFor = null; // ask again on the next page
      }
    });
  }

  /// The owner whose "hide the HR section" preference was already read from
  /// the workspace settings during this app run (one read per sign-in).
  static String? _ownerMenuSyncedFor;

  /// Keeps `AppState.ownerHrHidden` in step with the workspace setting for the
  /// OWNER (no request for any other role). The value is also remembered on the
  /// device, so this only matters on a fresh device or after the switch was
  /// changed elsewhere. A failed read keeps the remembered value.
  void _ensureOwnerMenuPrefs() {
    final appState = context.read<AppState>();
    final user = appState.currentUser;
    if (user == null || user.role != 'super_admin') return;
    if (_ownerMenuSyncedFor == user.id) return;
    _ownerMenuSyncedFor = user.id;
    final SettingsApi api;
    try {
      api = context.read<SettingsApi>();
    } catch (_) {
      return; // no provider (render tests) → keep the remembered value
    }
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        final tenant = await api.getTenant();
        if (appState.currentUser?.id != user.id) return;
        appState.setOwnerHrHidden(tenant.hrHiddenForOwner);
      } catch (_) {
        /* offline / error → remembered value stays; next app run retries */
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    _ensureOwnerMenuPrefs();
    // At/below the tablet breakpoint (≤900) the app uses a bottom navigation
    // bar — the headline mobile ask: a nav BAR, not a slide-in side drawer.
    // Above it, the desktop floating rail stays. There is no Drawer anymore, so
    // the AppBar shows no phantom hamburger on either side.
    final useBottomNav = context.useMobileNav;
    final colors = context.colors;
    final integrationStatus = context.watch<IntegrationStatusController?>();
    _ensureIntegrationStatus(integrationStatus);
    _ensureCallingDuties(context.read<AppState>());
    final topBar = _TopBar(
      onLogout: _loggingOut ? null : _logout,
      activeNav: widget.activeNav,
    );
    return AppPageVisualScope(
      activeNavId: widget.activeNav,
      pageVisualId: widget.pageVisualId ?? widget.activeNav,
      child: Scaffold(
        backgroundColor: colors.canvas,
        appBar: PreferredSize(
          preferredSize: topBar.preferredSize,
          child: HrmsClayScope.disabled(child: topBar),
        ),
        floatingActionButton: widget.floatingActionButton == null
            ? null
            : _withAuthenticatedUi(widget.floatingActionButton!),
        bottomNavigationBar: useBottomNav
            ? HrmsClayScope.disabled(
                child: _MobileBottomNav(
                  active: widget.activeNav,
                  onDisabled: _comingSoon,
                  integrationStatus: integrationStatus,
                ),
              )
            : null,
        body: useBottomNav
            ? KeyedSubtree(
                key: appShellBodyKey,
                child: _withBackdrop(widget.child),
              )
            : _wideBody(integrationStatus),
      ),
    );
  }

  /// Desktop: the page keeps a CONSTANT 72px left gutter; the rail FLOATS above
  /// it as an overlay that grows to 248px on hover — so the content never
  /// reflows (no UI jump). A right-edge shadow makes the expanded panel read as
  /// floating over the page.
  Widget _wideBody(IntegrationStatusController? integrationStatus) {
    return Stack(
      children: [
        // Content, permanently inset by the collapsed rail width.
        Padding(
          padding: const EdgeInsets.only(left: _railCollapsed),
          child: KeyedSubtree(
            key: appShellBodyKey,
            child: _withBackdrop(widget.child),
          ),
        ),
        // Floating rail overlay.
        Positioned(
          top: 0,
          bottom: 0,
          left: 0,
          child: HrmsClayScope.disabled(
            child: MouseRegion(
              onEnter: (_) => setState(() => _navHovered = true),
              onExit: (_) => setState(() => _navHovered = false),
              child: AnimatedContainer(
                duration: AppDuration.menuOpen,
                curve: AppCurve.standard,
                width: _navHovered ? _railExpanded : _railCollapsed,
                decoration: BoxDecoration(
                  boxShadow: _navHovered
                      ? context.hrmsClay.raisedShadows(hovered: true)
                      : const [],
                ),
                child: _NavList(
                  active: widget.activeNav,
                  expanded: _navHovered,
                  isDrawer: false,
                  onDisabled: _comingSoon,
                  integrationStatus: integrationStatus,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _withAuthenticatedUi(Widget child) {
    final inherited = Theme.of(context);
    return Theme(
      data: _authenticatedUiTheme(inherited),
      child: HrmsClayScope(child: child),
    );
  }

  /// Returns the exact hub that opened the current page through a validated
  /// `source` query. A source is honoured ONLY when it names a nav destination
  /// the signed-in user can actually see (the same role/CRM/surface gate the
  /// rail renders with), so an arbitrary deep link must never manufacture a
  /// Back action into a route the user cannot open.
  String? _contextualBackFallback() {
    // The page's own matched route state — STABLE for a pushed page. The
    // routeInformationProvider mirror is NOT: with the default
    // optionURLReflectsImperativeAPIs the framework's post-frame report
    // restores it to the BASE location after a context.push, so any later
    // shell rebuild (rail hover, resize, integration-status refresh, theme
    // toggle) would silently drop `?source=` — and the Back arrow with it.
    Uri? uri;
    try {
      uri = GoRouterState.of(context).uri;
    } catch (_) {
      // Not under a GoRoute (plain-widget test hosts): keep the old mirror
      // read, which is stable for declarative (`go`/deep-link) locations.
      uri = GoRouter.maybeOf(context)?.routeInformationProvider.value.uri;
    }
    if (uri == null) return null;
    final raw = uri.queryParameters['source'];
    if (raw == null || raw.isEmpty) return null;
    final user = context.read<AppState>().currentUser;
    if (user == null) return null;
    // Legacy source aliases — existing deep links keep working.
    final id = switch (raw) {
      'crm' => 'crm-settings',
      'payroll' => 'process-payroll',
      _ => raw,
    };
    final route = _NavList._routeFor[id];
    if (route == null || route == uri.path) return null;
    // Route-open-but-nav-conditional source: WA usage is reachable by every
    // admin from Billing regardless of WhatsApp connection state, while its
    // nav id renders only under a connected WhatsApp group — validate it by
    // the route's own role gate so the 'See plans' Back never silently
    // disappears for the not-connected tenants that action exists for.
    if (id == 'wa-usage') {
      return const {'super_admin', 'admin'}.contains(user.role) ? route : null;
    }
    final groups = _NavList.visibleGroupsFor(
      role: user.role,
      isCrm: user.isCrmUser,
      isAndroidApp: !kIsWeb && defaultTargetPlatform == TargetPlatform.android,
      integrationStatus: context.read<IntegrationStatusController?>(),
      hrHiddenForOwner: context.read<AppState>().ownerHrHidden,
      hasCalling: context.read<AppState>().hasCallingDuty,
    );
    for (final vg in groups) {
      for (final d in vg.items) {
        if (d.id == id && d.enabled && d.children == null) return route;
        for (final c in d.children ?? const <_NavDest>[]) {
          if (c.id == id && c.enabled) return route;
        }
      }
    }
    return null;
  }

  Widget _withBackdrop(Widget child) {
    final contextualBackFallback = _contextualBackFallback();
    final showBack = widget.showBack || contextualBackFallback != null;
    return _withAuthenticatedUi(
      PageBackdrop(
        // D192 — a slim offline/sync strip above every page's content (it shrinks to
        // nothing when online with an empty queue).
        child: Column(
          children: [
            const ConnectivityBanner(),
            if (showBack ||
                widget.title != null ||
                (widget.actions?.isNotEmpty ?? false))
              _AppBodyContextBar(
                title: widget.title,
                showBack: showBack,
                actions: widget.actions ?? const [],
                onBack: () {
                  if (widget.onBack != null) {
                    widget.onBack!();
                    return;
                  }
                  if (context.canPop()) {
                    context.pop();
                    return;
                  }
                  final user = context.read<AppState>().currentUser;
                  context.go(
                    widget.backFallback ??
                        contextualBackFallback ??
                        homeRouteFor(
                          isCrmUser: user?.isCrmUser ?? false,
                          role: user?.role ?? '',
                          hrHidden: context.read<AppState>().ownerHrHidden,
                        ),
                  );
                },
              ),
            Expanded(child: child),
          ],
        ),
      ),
    );
  }
}

/// The brand top bar: gradient "A" tile + wordmark on the left, account menu on
/// the right. Implemented as a PreferredSize so it can carry the brand border.
/// Page/sub-flow identity rendered below the frozen top bar.
///
/// Legacy [AppShell.title], back, and action inputs are rendered here. On a
/// tight phone, actions wrap below the title instead of overflowing.
class _AppBodyContextBar extends StatelessWidget {
  const _AppBodyContextBar({
    required this.title,
    required this.showBack,
    required this.actions,
    required this.onBack,
  });

  final String? title;
  final bool showBack;
  final List<Widget> actions;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final titleRow = Row(
      children: [
        if (showBack) ...[
          IconButton(
            tooltip: 'Back',
            onPressed: onBack,
            icon: const Icon(Icons.arrow_back_rounded),
          ),
          const SizedBox(width: AppSpacing.xs),
        ],
        if (title != null)
          Expanded(
            child: AppPageVisualTitle(
              child: Text(
                title!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: context.colors.textPrimary,
                  fontSize: context.pageTitleSize,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          )
        else
          const Spacer(),
      ],
    );

    return Padding(
      padding: context.pageHeaderPadding,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final actionWrap = Wrap(
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: actions,
          );
          if (actions.isEmpty) return titleRow;
          if (constraints.maxWidth <= Responsive.compact) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                titleRow,
                const SizedBox(height: AppSpacing.sm),
                Align(alignment: Alignment.centerRight, child: actionWrap),
              ],
            );
          }
          return Row(
            children: [
              Expanded(child: titleRow),
              const SizedBox(width: AppSpacing.md),
              Flexible(child: actionWrap),
            ],
          );
        },
      ),
    );
  }
}

class _TopBar extends StatelessWidget implements PreferredSizeWidget {
  const _TopBar({required this.onLogout, required this.activeNav});

  final VoidCallback? onLogout;
  final String activeNav;

  @override
  Size get preferredSize => const Size.fromHeight(60);

  @override
  Widget build(BuildContext context) {
    final user = context.watch<AppState>().currentUser;
    final name = (user?.name.trim().isNotEmpty ?? false)
        ? user!.name
        : 'Account';
    final colors = context.colors;
    final themeCtrl = context.watch<ThemeController>();

    return AppBar(
      backgroundColor: colors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      // Reclaim the default 16px title gap on an ultra-narrow phone (e.g. 320px) so the brand
      // mark + page actions fit without overflowing the top bar; unchanged at 360px and up.
      titleSpacing: MediaQuery.sizeOf(context).width < 360 ? 0 : 16,
      flexibleSpace: Stack(
        children: [
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    colors.surface,
                    AppColors.primary.withValues(alpha: 0.025),
                    AppColors.secondary.withValues(alpha: 0.025),
                  ],
                ),
              ),
            ),
          ),
          const Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: 3,
            child: DecoratedBox(
              decoration: BoxDecoration(gradient: AppGradients.action),
            ),
          ),
        ],
      ),
      shape: Border(bottom: BorderSide(color: colors.softBorder)),
      automaticallyImplyLeading: false,
      leading: null,
      title: const _Logo(),
      actions: [
        // Quick light/dark toggle — persisted via ThemeController. The icon shows
        // the mode you'd switch TO (moon in light, sun in dark).
        IconButton(
          tooltip: themeCtrl.isDark
              ? 'Switch to light mode'
              : 'Switch to dark mode',
          onPressed: () => context.read<ThemeController>().toggle(),
          icon: Icon(
            themeCtrl.isDark
                ? Icons.light_mode_outlined
                : Icons.dark_mode_outlined,
            color: colors.textSecondary,
            size: 22,
          ),
        ),
        // Contextual help — a "?" that opens the help article for the CURRENT page
        // (activeNav), falling back to 'general'. Reuses the right side-sheet.
        IconButton(
          tooltip: 'Help',
          onPressed: () => showAppSideSheet<void>(
            context,
            child: HelpDrawer(articleKey: activeNav),
            forceClay: true,
          ),
          icon: Icon(
            Icons.help_outline_rounded,
            color: colors.textSecondary,
            size: 24,
          ),
        ),
        // Live notification bell — sits left of the account avatar. Only the bell
        // rebuilds on each unread-count poll (not the brand wordmark / avatar).
        Consumer<NotificationsController>(
          builder: (context, notif, _) => _BellButton(
            unread: notif.unreadCount,
            onTap: () async {
              await showAppSideSheet<void>(
                context,
                child: const NotificationsPanel(),
                forceClay: true,
              );
              if (context.mounted) notif.refreshUnread(); // re-sync after close
            },
          ),
        ),
        _AccountMenu(
          name: name,
          email: user?.email,
          avatarUrl: user?.avatarUrl,
          // Manager-tier roles can open the user-detail page; for the owner this is
          // the ONLY entry to their own account (they're not in the Users list).
          onProfile:
              user != null &&
                  const {'super_admin', 'admin', 'manager'}.contains(user.role)
              ? () => context.push('/app/users/${user.id}')
              : null,
          onLogout: onLogout,
        ),
      ],
    );
  }
}

/// Topbar notification bell with an unread badge (count, capped at "9+"). The
/// badge lifts off the AppBar with a white border; tap opens the panel.
class _BellButton extends StatelessWidget {
  const _BellButton({required this.unread, required this.onTap});
  final int unread;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final label = unread > 9 ? '9+' : '$unread';
    return Padding(
      padding: const EdgeInsets.only(right: AppSpacing.xs),
      child: IconButton(
        tooltip: 'Notifications',
        onPressed: onTap,
        icon: Stack(
          clipBehavior: Clip.none,
          children: [
            Icon(
              Icons.notifications_outlined,
              color: context.colors.textSecondary,
              size: 24,
            ),
            if (unread > 0)
              Positioned(
                right: -3,
                top: -3,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  constraints: const BoxConstraints(
                    minWidth: 16,
                    minHeight: 16,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.error,
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                    border: Border.all(
                      color: context.colors.surface,
                      width: 1.5,
                    ),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    label,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 9.5,
                      fontWeight: FontWeight.w700,
                      height: 1,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Logo extends StatelessWidget {
  const _Logo();

  @override
  Widget build(BuildContext context) {
    // On an ultra-narrow phone (<360px, e.g. 320px) the brand mark + page actions
    // (theme · help · bell · account) can't all fit the top bar, overflowing it by a
    // few px. Drop the wordmark there (keep the gradient "A" mark) so it never overflows;
    // the wordmark returns at 360px+ where there's room.
    final showWordmark = MediaQuery.sizeOf(context).width >= 360;
    // White-label (Day 186): swap the Anvatrix mark for the tenant logo IN-APP only
    // (public landing/login/splash keep the marketing mark). The nullable watch
    // returns null when no TenantBrandController is provided (some render tests), so
    // this never throws — it just falls back to the Anvatrix mark.
    final logoUrl = context.watch<TenantBrandController?>()?.logoUrl;
    final hasTenantLogo = logoUrl != null && logoUrl.isNotEmpty;
    // With a tenant logo we drop the "Anvatrix" wordmark — a white-labeled
    // workspace shouldn't read the product name beside its own logo.
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _TopbarMark(logoUrl: hasTenantLogo ? logoUrl : null),
        // Flexible + ellipsis so the wordmark shrinks (never overflows) when the
        // top bar gets tight on a small phone (leading + bell + avatar squeeze it).
        if (showWordmark && !hasTenantLogo) ...[
          const SizedBox(width: AppSpacing.sm),
          Flexible(
            child: Text(
              'Anvatrix',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: context.colors.textPrimary,
                fontWeight: FontWeight.w800,
                fontSize: 18,
                letterSpacing: 0,
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// The 32px topbar brand tile. Default = the Anvatrix [BrandLogo] mark; when the
/// tenant has a white-label logo ([logoUrl]) it renders that instead, with the
/// Anvatrix mark as the loading/error fallback so the tile is never blank or a
/// broken-image glyph (no-blank-screen standing rule).
class _TopbarMark extends StatelessWidget {
  const _TopbarMark({this.logoUrl});

  final String? logoUrl;

  static const double _size = 32;
  static const double _radius = 9;

  @override
  Widget build(BuildContext context) {
    final url = logoUrl;
    if (url == null || url.isEmpty) {
      return const BrandLogo(size: _size, radius: _radius);
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(_radius),
      child: Image.network(
        url,
        width: _size,
        height: _size,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) =>
            const BrandLogo(size: _size, radius: _radius),
        loadingBuilder: (context, child, progress) => progress == null
            ? child
            : const BrandLogo(size: _size, radius: _radius),
      ),
    );
  }
}

/// Topbar account button — the avatar that opens the name/email + Log out menu. The
/// PopupMenuButton paints a RECTANGULAR ink hover around the circular avatar (it read as a
/// stray square shadow on hover); we suppress that with a transparent-overlay Theme and let
/// the avatar show its OWN clean circular hover (a gentle scale + white ring) instead.
class _AccountMenu extends StatelessWidget {
  const _AccountMenu({
    required this.name,
    this.email,
    this.avatarUrl,
    this.onProfile,
    this.onLogout,
  });
  final String name;
  final String? email;
  final String? avatarUrl;
  final VoidCallback? onProfile;
  final VoidCallback? onLogout;

  Future<void> _openMenu(BuildContext context) async {
    final button = context.findRenderObject() as RenderBox;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final position = RelativeRect.fromRect(
      Rect.fromPoints(
        button.localToGlobal(
          button.size.bottomLeft(Offset.zero),
          ancestor: overlay,
        ),
        button.localToGlobal(
          button.size.bottomRight(Offset.zero),
          ancestor: overlay,
        ),
      ),
      Offset.zero & overlay.size,
    );
    final colors = context.colors;
    final selected = await showMenu<String>(
      context: context,
      position: position,
      color: colors.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        side: BorderSide(color: colors.border),
      ),
      items: [
        PopupMenuItem<String>(
          enabled: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                name,
                style: TextStyle(
                  color: colors.textPrimary,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (email != null)
                Text(
                  email!,
                  style: TextStyle(color: colors.textSecondary, fontSize: 12),
                ),
            ],
          ),
        ),
        const PopupMenuDivider(),
        // "My profile" — the owner (super_admin) is deliberately NOT in the Users
        // list (employees only), so this menu is their account entry point.
        if (onProfile != null)
          PopupMenuItem<String>(
            value: 'profile',
            child: Row(
              children: [
                Icon(
                  Icons.person_outline_rounded,
                  size: 18,
                  color: colors.textPrimary,
                ),
                const SizedBox(width: AppSpacing.sm),
                Text('My profile', style: TextStyle(color: colors.textPrimary)),
              ],
            ),
          ),
        const PopupMenuItem<String>(
          value: 'logout',
          child: Row(
            children: [
              Icon(Icons.logout_rounded, size: 18, color: AppColors.error),
              SizedBox(width: AppSpacing.sm),
              Text('Log out', style: TextStyle(color: AppColors.error)),
            ],
          ),
        ),
      ],
    );
    if (selected == 'profile') onProfile?.call();
    if (selected == 'logout') onLogout?.call();
  }

  @override
  Widget build(BuildContext context) {
    // A plain CIRCULAR avatar button — no PopupMenuButton (its internal InkWell
    // painted a rectangular ink/hover that read as a stray square behind the
    // circle). The avatar shows its OWN circular hover (scale + white ring); a
    // tap opens the account menu via showMenu(), positioned under the avatar.
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
      child: Tooltip(
        message: 'Account',
        child: _Avatar(
          name: name,
          avatarUrl: avatarUrl,
          onTap: () => _openMenu(context),
        ),
      ),
    );
  }
}

class _Avatar extends StatefulWidget {
  const _Avatar({required this.name, this.avatarUrl, this.onTap});
  final String name;
  final String? avatarUrl;
  final VoidCallback? onTap;

  @override
  State<_Avatar> createState() => _AvatarState();
}

class _AvatarState extends State<_Avatar> {
  bool _hover = false;
  bool _focus = false;

  bool get _active => _hover || _focus;

  @override
  Widget build(BuildContext context) {
    final hasImg = widget.avatarUrl != null && widget.avatarUrl!.isNotEmpty;
    // Hover = a gentle scale + a crisp white ring drawn AROUND the circle — no external
    // box-shadow, no rectangular ink. A clean, circular affordance.
    return Semantics(
      button: true,
      label: 'Account menu',
      child: FocusableActionDetector(
        mouseCursor: SystemMouseCursors.click,
        onShowHoverHighlight: (v) => setState(() => _hover = v),
        onShowFocusHighlight: (v) => setState(() => _focus = v),
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
        },
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onTap?.call();
              return null;
            },
          ),
        },
        child: GestureDetector(
          onTap: widget.onTap,
          behavior: HitTestBehavior.opaque,
          child: AnimatedScale(
            scale: _active ? 1.08 : 1.0,
            duration: AppDuration.hover,
            curve: AppCurve.standard,
            child: AnimatedContainer(
              duration: AppDuration.hover,
              curve: AppCurve.standard,
              width: 36,
              height: 36,
              alignment: Alignment.center,
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: const LinearGradient(
                  colors: [
                    AppColors.primary,
                    AppColors.accentBlue,
                    AppColors.secondary,
                  ],
                ),
                border: _active
                    ? Border.all(color: Colors.white, width: 2)
                    : null,
              ),
              child: hasImg
                  ? Image.network(
                      widget.avatarUrl!,
                      width: 36,
                      height: 36,
                      fit: BoxFit.cover,
                      gaplessPlayback: true,
                      errorBuilder: (_, _, _) => _initialsText(),
                    )
                  : _initialsText(),
            ),
          ),
        ),
      ),
    );
  }

  Widget _initialsText() => Text(
    _initials(widget.name),
    style: const TextStyle(
      color: Colors.white,
      fontWeight: FontWeight.w700,
      fontSize: 13,
    ),
  );

  static String _initials(String name) {
    final parts = name
        .trim()
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return 'U';
    if (parts.length == 1) return parts.first.substring(0, 1).toUpperCase();
    return (parts.first.substring(0, 1) + parts.last.substring(0, 1))
        .toUpperCase();
  }
}

/// The themed nav list (dual-theme via [AppPalette] + [AppNavColors]).
/// Destinations are organized into five role-aware [_NavGroup]s (Organization /
/// CRM / Live Tracking / Integration / Settings). Mobile reuses the same
/// hierarchy inside More.
///
/// When [expanded] is false (the 72px resting rail) it shows ONE icon per
/// visible group (the group icon, or the item's own icon for a single-item
/// group), each with a tooltip and 1-tap access to that group's primary page.
/// When [expanded] is true (hovered rail / mobile drawer) each multi-item group
/// renders an expandable header + indented item tiles; a single-item group is
/// promoted to a plain top-level tile. The active item's group opens on route
/// entry, remains highlighted, and can still be manually collapsed.
class _NavList extends StatefulWidget {
  const _NavList({
    required this.active,
    required this.expanded,
    required this.isDrawer,
    required this.onDisabled,
    required this.integrationStatus,
  });

  final String active;
  final bool expanded;
  final bool isDrawer;
  final void Function(String label) onDisabled;
  final IntegrationStatusController? integrationStatus;

  // Stable width each nav label is laid out at (so it's never squeezed by the
  // rail's animating width, which overflowed the rigid lock icon on disabled
  // items). = 248 (expanded rail) − 16 (row padding) − 40 (fixed leading:
  // 4 bar-inset + 3 bar + 9 gap + 24 icon box). Each row lays its label at
  // _labelWidth − indent — exactly its visible viewport at full expansion.
  static const double _labelWidth = 192;

  // Section-caption label width: pill content (248 − 16) minus the caption's
  // 18px text inset (= the icon glyph's left edge in item rows).
  static const double _captionLabelWidth = 208;

  // Destinations grouped into collapsible nav groups. Phase-2 §5.1 (LOCKED)
  // dissolved the legacy 'attendance' + 'organization' groups into ONE
  // 'organization' hub (rendered first via [_groupOrder]) with five expandable
  // sub-sections (Me / Team / Employees / Payroll / HR-Config) + an Overview
  // leaf. Every nav icon (group + sub-group + leaf) is DISTINCT.
  static const _groups = <_NavGroup>[
    _NavGroup('crm', 'CRM', Icons.hub_outlined, [
      // CRM-surface tiles are hidden from an HR-only employee (isCrmUser=false).
      _NavDest(
        'dashboard',
        'Dashboard',
        Icons.dashboard_outlined,
        enabled: true,
        isCrmOnly: true,
      ),
      // person_search (deduped from people_alt → no longer clashes with the
      // Attendance/Organization people-style icons).
      _NavDest(
        'leads',
        'Leads',
        Icons.person_search_outlined,
        enabled: true,
        isCrmOnly: true,
      ),
      _NavDest(
        'pipeline',
        'Pipeline',
        Icons.view_kanban_outlined,
        enabled: true,
        isCrmOnly: true,
      ),
      _NavDest(
        'tasks',
        'Tasks',
        Icons.task_alt_outlined,
        enabled: true,
        isCrmOnly: true,
      ),
      // Own-device Call logs (Day 81). The super_admin is the OWNER — never call-tracked (mirrors
      // the attendance "My attendance" tile, 2026-06-11), so this own-device tile is owner-hidden.
      // The manager Sync-health / Coaching tiles below stay visible to the owner (oversight of
      // OTHERS, not self-tracking).
      _NavDest(
        'calls',
        'Call logs',
        Icons.phone_in_talk_outlined,
        enabled: true,
        // Every employee sees their OWN device calls; the super_admin (owner) is never
        // call-tracked, so stays excluded. Android-app only (reads the phone's call log).
        allowedRoles: {'admin', 'manager', 'user'},
        isCrmOnly: true,
        androidOnly: true,
      ),
      // Day 93 — admin "Call sync activity": which agents' phones have/haven't synced recently.
      _NavDest(
        'sync-health',
        'Sync health',
        Icons.sync_problem_outlined,
        enabled: true,
        allowedRoles: {'super_admin', 'admin', 'manager'},
        isCrmOnly: true,
      ),
      // Day 99 — manager Coaching review queue (flagged calls → review → feedback).
      _NavDest(
        'coaching-queue',
        'Coaching',
        Icons.rate_review_outlined,
        enabled: true,
        allowedRoles: {'super_admin', 'admin', 'manager'},
        isCrmOnly: true,
      ),
      // "All calls" oversight report — every synced call across scope for manager-tier
      // (web + mobile). A plain agent ('user') gets it on WEB only (owner rule 22-Jul-2026):
      // the server self-scopes every aggregate/row to their own calls, and on Android the
      // agent already has the richer on-device Call-logs page instead.
      _NavDest(
        'call-report',
        'Call report',
        Icons.assessment_outlined,
        enabled: true,
        allowedRoles: {'super_admin', 'admin', 'manager', if (kIsWeb) 'user'},
        isCrmOnly: true,
      ),
      // Source Performance report (Day 119) — leads → won conversion by lead source. Owner/admin only:
      // a whole-tenant strategic view (a branch-scoped denominator would change what "conversion" means).
      _NavDest(
        'source-performance',
        'Source performance',
        Icons.insights_outlined,
        enabled: true,
        allowedRoles: {'super_admin', 'admin'},
        isCrmOnly: true,
      ),
      // CRM/sales Reports hub (Day 171) — the discoverable landing for Funnel / Source performance /
      // Call report (+ Day 172/174 Agent productivity & SLA breach). Visible to anyone who can open at
      // least one card (everyone except a plain agent); the hub page role-filters the cards.
      _NavDest(
        'crm-reports',
        'Sales Reports',
        Icons.analytics_outlined,
        enabled: true,
        allowedRoles: {'super_admin', 'admin', 'manager'},
        isCrmOnly: true,
      ),
      // Incentives (20-Dec-2026, owner request) — what each CRM user earns on the bills they
      // converted, the owner's rules, and the Conversion report CSV. Owner/admin see the
      // whole workspace; since 21-Dec-2026 a manager / CRM user opens the same page and
      // sees only their own incentive (the server scopes it).
      _NavDest(
        'incentives',
        'Incentives',
        Icons.payments_outlined,
        enabled: true,
        allowedRoles: {'super_admin', 'admin', 'manager', 'user'},
        isCrmOnly: true,
      ),
      // Performance (21-Dec-2026, owner request) — owner/admin: the team's monthly leaderboard
      // and daily report, and each CRM user's dashboard (who is NOT connecting their leads).
      // Everyone else opens the same item and sees only their own dashboard.
      _NavDest(
        'crm-performance',
        'Performance',
        Icons.leaderboard_outlined,
        enabled: true,
        allowedRoles: {'super_admin', 'admin', 'manager', 'user'},
        isCrmOnly: true,
      ),
      // Showroom bills (23-Dec-2026, owner request) — owner/admin: every bill of the showroom
      // billing and whose account it went on, with the reason; put one on / take one off by hand.
      _NavDest(
        'erp-bills',
        'Showroom bills',
        Icons.receipt_long_outlined,
        enabled: true,
        allowedRoles: {'super_admin', 'admin'},
        isCrmOnly: true,
      ),
      // Calling (23-Dec-2026, owner request) — the CRM-Lite desk: thank-you, birthday /
      // anniversary and kitty-instalment calls. Owner/admin always; anybody else only once
      // they are given a calling duty (`callingOnly`).
      _NavDest(
        'calling',
        'Calling',
        Icons.phone_in_talk_outlined,
        enabled: true,
        allowedRoles: {'super_admin', 'admin', 'manager', 'user'},
        callingOnly: true,
      ),
      _NavDest(
        'social-inbox',
        'Social Inbox',
        Icons.forum_rounded,
        enabled: true,
        allowedRoles: {'super_admin', 'admin', 'manager', 'user'},
        isCrmOnly: true,
      ),
      _NavDest(
        'crm-settings',
        'CRM Settings',
        Icons.settings_suggest_outlined,
        enabled: true,
        allowedRoles: {'super_admin', 'admin'},
        isCrmOnly: true,
      ),
      _NavDest(
        'imports',
        'Imports',
        Icons.drive_folder_upload_outlined,
        allowedRoles: {'super_admin', 'admin'},
        isCrmOnly: true,
        children: [
          _NavDest(
            'import-leads',
            'Import leads',
            Icons.upload_file_outlined,
            enabled: true,
            allowedRoles: {'super_admin', 'admin'},
            isCrmOnly: true,
          ),
          _NavDest(
            'import-history',
            'Import history',
            Icons.manage_history_outlined,
            enabled: true,
            allowedRoles: {'super_admin', 'admin'},
            isCrmOnly: true,
          ),
          _NavDest(
            'consent-import',
            'Consent import',
            Icons.verified_user_outlined,
            enabled: true,
            allowedRoles: {'super_admin', 'admin'},
            isCrmOnly: true,
          ),
        ],
      ),
    ]),
    // Integration hub — admin-only card grid for WhatsApp, Facebook, Instagram,
    // Google Sheets, Website, Webhook, MySQL and PostgreSQL setup/status.
    _NavGroup('integration', 'Integration', Icons.extension_outlined, [
      _NavDest(
        'integrations',
        'Integration',
        Icons.extension_outlined,
        enabled: true,
        allowedRoles: {'super_admin', 'admin'},
      ),
    ]),
    // A first-class workflow instead of movement links scattered through
    // Organization. Visibility mirrors the router and backend tiers.
    _NavGroup('live-tracking', 'Live Tracking', Icons.radar_rounded, [
      _NavDest(
        'movement-my',
        'My trips',
        Icons.directions_walk_outlined,
        enabled: true,
        allowedRoles: {'admin', 'manager', 'user'},
      ),
      _NavDest(
        'movement-queue',
        'Approvals',
        Icons.where_to_vote_outlined,
        enabled: true,
        allowedRoles: {'super_admin', 'admin', 'manager'},
      ),
      _NavDest(
        'movement-live',
        'Live map',
        Icons.my_location_rounded,
        enabled: true,
        allowedRoles: {'super_admin', 'admin', 'manager'},
      ),
      _NavDest(
        'movement-reports',
        'Trip reports',
        Icons.route_outlined,
        enabled: true,
        allowedRoles: {'super_admin', 'admin', 'manager'},
      ),
      _NavDest(
        'movement-settings',
        'Tracking settings',
        Icons.share_location_outlined,
        enabled: true,
        allowedRoles: {'super_admin', 'admin'},
      ),
    ]),
    // ── Organisation hub (Phase-2 §5.1, LOCKED) ───────────────────────────────
    // ONE collapsible "Organization" group, promoted ABOVE the CRM group, that
    // dissolves the legacy 'attendance' + 'organization' groups into five
    // expandable sub-sections (Me / Team / Employees / Payroll / HR-Config) plus
    // the HR overview leaf. It reuses the SAME expandable-children machinery the
    // Social Media group uses (a _NavDest with `children` renders as a sub-group
    // header via _subGroupHeader/_buildSubItem, and _ensureActiveOpen expands the
    // active one) — so only the grouping changes, never _rowShell/_buildGroup.
    //
    // Visibility tiers mirror the REAL backend guards (router.dart):
    //   • Me        → every employee (My attendance is owner-hidden, like before)
    //   • Team      → manager-tier (super_admin/admin/manager + approvers)
    //   • Employees → manager-tier read (writes are admin-gated in the pages)
    //   • Payroll   → admin-only (every leaf is super_admin/admin)
    //   • HR-Config → manager-tier
    // Every icon (group + 5 sub-group + leaves) is DISTINCT.
    _NavGroup('organization', 'Organization', Icons.corporate_fare_rounded, [
      // HR overview — visible to ALL org roles incl. an HR-only employee
      // (NOT isCrmOnly). Its own tile → /app/org (the CRM 'dashboard' tile stays
      // isCrmOnly → /app/dashboard, untouched).
      _NavDest(
        'org-overview',
        'Overview',
        Icons.space_dashboard_outlined,
        enabled: true,
        allowedRoles: {'super_admin', 'admin', 'manager'},
        isHrModule: true,
      ),
      // Me — self-service for every employee. The super_admin is the OWNER/MD —
      // they run the portal, they don't punch in/out (2026-06-11), so the punch
      // tile is hidden for that role only.
      _NavDest(
        'me',
        'Me',
        Icons.person_outline_rounded,
        allowedRoles: {'admin', 'manager', 'user'},
        children: [
          _NavDest(
            'attendance',
            'My attendance',
            Icons.punch_clock_outlined,
            enabled: true,
            allowedRoles: {'admin', 'manager', 'user'},
          ),
          _NavDest(
            'leave',
            'Leave',
            Icons.event_available_outlined,
            enabled: true,
            allowedRoles: {'admin', 'manager', 'user'},
          ),
          // Phase-3 Day 11 — My Payslips: self-service for EVERY employee (no role
          // gate; each user reads only their OWN payslips, scoped server-side).
          _NavDest(
            'my-payslips',
            'My Payslips',
            Icons.receipt_long_outlined,
            enabled: true,
            allowedRoles: {'admin', 'manager', 'user'},
          ),
          _NavDest(
            'my-assets',
            'My Assets',
            Icons.handshake_outlined,
            enabled: true,
            allowedRoles: {'admin', 'manager', 'user'},
          ),
        ],
      ),
      // Team — manager-tier team oversight (muster, approval queues).
      _NavDest(
        'team',
        'Team',
        Icons.groups_2_outlined,
        allowedRoles: {'super_admin', 'admin', 'manager'},
        isHrModule: true,
        children: [
          // Phase-2 #1 ask — the all-team muster matrix (Day 3).
          _NavDest(
            'attendance-register',
            'Attendance Register',
            Icons.grid_on_outlined,
            enabled: true,
            allowedRoles: {'super_admin', 'admin', 'manager'},
          ),
          _NavDest(
            'corrections-queue',
            'Corrections',
            Icons.fact_check_outlined,
            enabled: true,
            allowedRoles: {'super_admin', 'admin', 'manager'},
          ),
          // Approval queue — the SUPERSET that matches the leave `decide` tier
          // gated wider than the rest of Team.
          _NavDest(
            'leave-queue',
            'Leave approvals',
            Icons.approval_outlined,
            enabled: true,
            allowedRoles: {'super_admin', 'admin', 'manager'},
          ),
          _NavDest(
            'leave-balances',
            'Leave balances',
            Icons.account_balance_wallet_outlined,
            enabled: true,
            allowedRoles: {'super_admin', 'admin', 'manager'},
          ),
        ],
      ),
      // Employees — the org directory (manager reads; writes admin-gated in pages).
      _NavDest(
        'employees',
        'Employees',
        Icons.badge_outlined,
        allowedRoles: {'super_admin', 'admin', 'manager'},
        children: [
          _NavDest(
            'branches',
            'Branches',
            Icons.apartment_outlined,
            enabled: true,
            allowedRoles: {'super_admin', 'admin', 'manager'},
          ),
          // person_pin (deduped from badge_outlined now used by the Employees sub-group icon).
          _NavDest(
            'users',
            'Users',
            Icons.person_pin_outlined,
            enabled: true,
            allowedRoles: {'super_admin', 'admin', 'manager'},
          ),
          _NavDest(
            'assets',
            'Assets',
            Icons.devices_other_outlined,
            enabled: true,
            allowedRoles: {'super_admin', 'admin', 'manager'},
          ),
          _NavDest(
            'departments',
            'Departments',
            Icons.account_tree_outlined,
            enabled: true,
            allowedRoles: {'super_admin', 'admin', 'manager'},
          ),
          _NavDest(
            'designations',
            'Designations',
            Icons.workspace_premium_outlined,
            enabled: true,
            allowedRoles: {'super_admin', 'admin', 'manager'},
          ),
        ],
      ),
      // Payroll — compensation. Admin-only; every leaf is super_admin/admin.
      _NavDest(
        'payroll',
        'Payroll',
        Icons.account_balance_wallet_outlined,
        allowedRoles: {'super_admin', 'admin'},
        isHrModule: true,
        children: [
          // Payroll Hub Overview (home) — this-month status + quick actions +
          // recent runs, so admins don't hunt the scattered payroll tiles.
          _NavDest(
            'payroll-overview',
            'Overview',
            Icons.space_dashboard_outlined,
            enabled: true,
            allowedRoles: {'super_admin', 'admin'},
          ),
          // Phase-3 Day 11 — Process Payroll (the run register: resolve group+period →
          // draft → review → finalize). Admin-only (a paid run is irreversible).
          _NavDest(
            'process-payroll',
            'Process Payroll',
            Icons.point_of_sale_outlined,
            enabled: true,
            allowedRoles: {'super_admin', 'admin'},
          ),
          // Phase-3 Day 11 — Finalized Payroll history (read-only finalized/paid runs,
          // payslip distribution). Admin-only; distinct icon from Process Payroll.
          _NavDest(
            'finalized-payroll',
            'Finalized Payroll',
            Icons.inventory_2_outlined,
            enabled: true,
            allowedRoles: {'super_admin', 'admin'},
          ),
          // Phase-3 Day 11 — Payroll Groups (per-branch rule sets; bulk-assign is an
          // in-page action here, not its own route — L-NAV-1). Admin-only.
          _NavDest(
            'payroll-groups',
            'Payroll Groups',
            Icons.workspaces_outline,
            enabled: true,
            allowedRoles: {'super_admin', 'admin'},
          ),
          // Phase-4 Build-2 Day 7 — Loan & Advance (recovered in installments through
          // the run; the ledger debits at the irreversible `pay` hop). Admin-only;
          // distinct icon from the other payroll tiles.
          _NavDest(
            'loan-advance',
            'Loan & Advance',
            Icons.account_balance_outlined,
            enabled: true,
            allowedRoles: {'super_admin', 'admin'},
          ),
          // Phase-4 Build-2 Day 7 — Arrears (back-pay the run pays via a typed
          // earnings line). Admin-only; distinct icon.
          _NavDest(
            'arrears',
            'Arrears',
            Icons.history_toggle_off_outlined,
            enabled: true,
            allowedRoles: {'super_admin', 'admin'},
          ),
          // Phase-4 Build-2 Day 8 — Full & Final (exit settlement; its own immutable
          // draft→finalized→paid artifact). Admin-only; distinct exit icon. Also
          // reached per-employee from the Employee 360 / offboarding (?employee=).
          _NavDest(
            'fnf',
            'Full & Final',
            Icons.exit_to_app_outlined,
            enabled: true,
            allowedRoles: {'super_admin', 'admin'},
          ),
        ],
      ),
      // HR-Config — shift + holiday + policy configuration (manager-tier).
      _NavDest(
        'hr-config',
        'HR Config',
        Icons.tune_outlined,
        allowedRoles: {'super_admin', 'admin', 'manager'},
        isHrModule: true,
        children: [
          _NavDest(
            'shifts',
            'Shifts',
            Icons.schedule_outlined,
            enabled: true,
            allowedRoles: {'super_admin', 'admin', 'manager'},
          ),
          // Leave Policy — the tenant's own leave-type catalogue (quota / accrual / paid-unpaid;
          // closes hrms.md G8). Manager READ (page hides writes), admin write.
          _NavDest(
            'leave-types',
            'Leave Types',
            Icons.event_note_outlined,
            enabled: true,
            allowedRoles: {'super_admin', 'admin', 'manager'},
          ),
          _NavDest(
            'holidays',
            'Holidays',
            Icons.celebration_outlined,
            enabled: true,
            allowedRoles: {'super_admin', 'admin', 'manager'},
          ),
          // Phase-4 Day 1 — per-employee attendance permission matrix (mobile/geofence/
          // auto-punch-out + biometric state). Manager-tier (admin all / manager
          // own-branch, backend force-scoped). Distinct shield icon.
          _NavDest(
            'attendance-permissions',
            'Attendance Permissions',
            Icons.shield_outlined,
            enabled: true,
            allowedRoles: {'super_admin', 'admin', 'manager'},
          ),
          // Phase-4 Day 2 — HR Policy (tenant-level toggles: corrections caps, OT, comp-off).
          // Admin-only (a tenant-wide write). Distinct policy icon.
          _NavDest(
            'hr-policy',
            'HR Policy',
            Icons.policy_outlined,
            enabled: true,
            allowedRoles: {'super_admin', 'admin'},
          ),
        ],
      ),
      // Reports — Phase-4 Day 6 reporting hub (muster / daily punch / working hours /
      // leave taken / correction / OT-hours). Manager-tier (admin all / manager
      // own-branch, like the register). Its own sub-group (branch id distinct from the
      // 'reports' leaf id so _routeFor/_ensureActiveOpen never collide); distinct icons.
      _NavDest(
        'reports-group',
        'HR Reports',
        Icons.summarize_outlined,
        allowedRoles: {'super_admin', 'admin', 'manager'},
        isHrModule: true,
        children: [
          _NavDest(
            'reports',
            'HR Reports',
            Icons.assessment_outlined,
            enabled: true,
            allowedRoles: {'super_admin', 'admin', 'manager'},
          ),
        ],
      ),
    ]),
    _NavGroup('account', 'Settings', Icons.tune_rounded, [
      _NavDest(
        'billing',
        'Billing',
        Icons.credit_card_outlined,
        enabled: true,
        allowedRoles: {'super_admin', 'admin'},
      ),
      // Day 202 — live plan-cap consumption (seats/leads/WA/storage). Unconditional
      // (NOT WhatsApp-gated like wa-usage — plan usage exists for every tenant).
      _NavDest(
        'usage',
        'Plan usage',
        Icons.data_usage_outlined,
        enabled: true,
        allowedRoles: {'super_admin', 'admin'},
      ),
      _NavDest('settings', 'Settings', Icons.settings_outlined, enabled: true),
      // Label kept short so the caption NEVER ellipsizes inside the 248px
      // rail overlay ("Security & governance" overflowed the 192px label
      // viewport); the child "Security" leaf also keeps the word unambiguous.
      _NavDest(
        'security-governance',
        'Governance',
        Icons.admin_panel_settings_outlined,
        allowedRoles: {'super_admin', 'admin'},
        children: [
          _NavDest(
            'audit-log',
            'Audit log',
            Icons.history_edu_outlined,
            enabled: true,
            allowedRoles: {'super_admin', 'admin'},
          ),
          _NavDest(
            'security',
            'Security',
            Icons.enhanced_encryption_outlined,
            enabled: true,
            allowedRoles: {'super_admin', 'admin'},
          ),
          _NavDest(
            'sso',
            'Single sign-on',
            Icons.vpn_key_outlined,
            enabled: true,
            allowedRoles: {'super_admin', 'admin'},
          ),
          _NavDest(
            'dpdp',
            'Data subject requests',
            Icons.privacy_tip_outlined,
            enabled: true,
            allowedRoles: {'super_admin', 'admin'},
          ),
          _NavDest(
            'data-export',
            'Data exports',
            Icons.archive_outlined,
            enabled: true,
            allowedRoles: {'super_admin', 'admin'},
          ),
        ],
      ),
    ]),
  ];

  static const _integrationActiveIds = {
    'integrations',
    'whatsapp-connect',
    'whatsapp-broadcasts',
    'wa-usage',
    'facebook-connect',
    'instagram-connect',
    'google-sheets-connect',
    'website-forms',
    'lead-webhooks',
    'connected-webhooks',
  };

  static List<_NavDest> _integrationItems(IntegrationStatusController? status) {
    final items = <_NavDest>[
      const _NavDest(
        'integrations',
        'Integration',
        Icons.extension_outlined,
        enabled: true,
        allowedRoles: {'super_admin', 'admin'},
      ),
    ];
    if (status?.whatsAppConnected == true) {
      items.add(
        const _NavDest(
          'connected-whatsapp',
          'WhatsApp',
          Icons.chat_outlined,
          allowedRoles: {'super_admin', 'admin'},
          brand: 'whatsapp',
          children: [
            _NavDest(
              'whatsapp-connect',
              'Connect WhatsApp',
              Icons.link_rounded,
              enabled: true,
              allowedRoles: {'super_admin', 'admin'},
            ),
            _NavDest(
              'whatsapp-broadcasts',
              'WA campaigns',
              Icons.campaign_outlined,
              enabled: true,
              allowedRoles: {'super_admin', 'admin'},
              isCrmOnly: true,
            ),
            _NavDest(
              'wa-usage',
              'Usage & cost',
              Icons.insights_outlined,
              enabled: true,
              allowedRoles: {'super_admin', 'admin'},
            ),
          ],
        ),
      );
    }
    if (status?.facebookConnected == true) {
      items.add(
        const _NavDest(
          'connected-facebook',
          'Facebook',
          Icons.facebook,
          allowedRoles: {'super_admin', 'admin'},
          brand: 'facebook',
          children: [
            _NavDest(
              'facebook-connect',
              'Connect Facebook',
              Icons.link_rounded,
              enabled: true,
              allowedRoles: {'super_admin', 'admin'},
            ),
          ],
        ),
      );
    }
    if (status?.instagramConnected == true) {
      items.add(
        const _NavDest(
          'connected-instagram',
          'Instagram',
          Icons.camera_alt_outlined,
          allowedRoles: {'super_admin', 'admin'},
          brand: 'instagram',
          children: [
            _NavDest(
              'instagram-connect',
              'Connect Instagram',
              Icons.link_rounded,
              enabled: true,
              allowedRoles: {'super_admin', 'admin'},
            ),
          ],
        ),
      );
    }
    if (status?.googleSheetsConnected == true) {
      items.add(
        const _NavDest(
          'connected-google-sheets',
          'Google Sheets',
          Icons.grid_on_rounded,
          allowedRoles: {'super_admin', 'admin'},
          brand: 'google-sheets',
          children: [
            _NavDest(
              'google-sheets-connect',
              'Google Sheets',
              Icons.grid_on_rounded,
              enabled: true,
              allowedRoles: {'super_admin', 'admin'},
              brand: 'google-sheets',
            ),
          ],
        ),
      );
    }
    if (status?.websiteConnected == true) {
      items.add(
        const _NavDest(
          'connected-website',
          'Website',
          Icons.language_rounded,
          allowedRoles: {'super_admin', 'admin'},
          children: [
            _NavDest(
              'website-forms',
              'Website Forms',
              Icons.dynamic_form_outlined,
              enabled: true,
              allowedRoles: {'super_admin', 'admin'},
            ),
          ],
        ),
      );
    }
    if (status?.webhookConnected == true) {
      items.add(
        const _NavDest(
          'connected-webhooks',
          'Webhooks',
          Icons.webhook_outlined,
          enabled: true,
          allowedRoles: {'super_admin', 'admin'},
        ),
      );
    }
    return items;
  }

  static List<_NavGroup> _groupsFor(IntegrationStatusController? status) {
    return [
      for (final g in _groups)
        if (g.id == 'integration')
          _NavGroup(
            'integration',
            'Integration',
            Icons.extension_outlined,
            _integrationItems(status),
          )
        else
          g,
    ];
  }

  static bool _activeInDest(_NavDest d, String active) =>
      d.id == active || (d.children?.any((c) => c.id == active) ?? false);

  static bool _activeInGroup(_VisibleGroup vg, String active) =>
      vg.items.any((d) => _activeInDest(d, active)) ||
      (vg.group.id == 'integration' && _integrationActiveIds.contains(active));

  // Route each enabled nav id goes to. (Leads is the app root.)
  static const _routeFor = <String, String>{
    'attendance': '/app/attendance',
    // Phase-2 Organisation hub tiles.
    'org-overview': '/app/org',
    'attendance-register': '/app/attendance/register',
    'corrections-queue': '/app/attendance/corrections/queue',
    // Phase-4 (Build-1) — HR-Config + Reports destinations.
    'attendance-permissions': '/app/attendance/permissions',
    'hr-policy': '/app/hr-policy',
    'movement-settings': '/app/movement/settings',
    'leave-types': '/app/leave-types',
    'reports': '/app/reports',
    'leave': '/app/leave/history',
    'leave-queue': '/app/leave/queue',
    'leave-balances': '/app/leave/balance-summary',
    // GPStacking Phase 1 — out-of-branch movement (Me · Team).
    'movement-my': '/app/movement/my',
    'movement-queue': '/app/movement/queue',
    'movement-live': '/app/movement/live',
    'movement-reports': '/app/movement/history',
    'my-payslips': '/app/my-payslips',
    'my-assets': '/app/my-assets',
    // Phase-3 Payroll run tiles (admin-tier).
    'payroll-overview': '/app/payroll?workspace=overview',
    'process-payroll': '/app/payroll',
    'finalized-payroll': '/app/payroll/finalized',
    'payroll-groups': '/app/payroll-groups',
    // Phase-4 Build-2 Payroll → settlements (admin-tier).
    'loan-advance': '/app/loan-advance',
    'arrears': '/app/arrears',
    'fnf': '/app/fnf',
    'dashboard': '/app/dashboard',
    'leads': '/app',
    'pipeline': '/app/pipeline',
    'tasks': '/app/tasks',
    'calls': '/app/calls',
    'sync-health': '/app/calls/sync-health',
    'coaching-queue': '/app/calls/coaching-queue',
    'call-report': '/app/calls/report',
    'source-performance': '/app/reports/source-performance',
    'crm-reports': '/app/reports/crm',
    'incentives': '/app/incentives',
    'crm-performance': '/app/crm-performance',
    'erp-bills': '/app/erp-bills',
    'calling': '/app/calling',
    'crm-settings': '/app/crm-settings',
    'integrations': '/app/integrations',
    'whatsapp-broadcasts': '/app/whatsapp-broadcasts',
    'whatsapp-connect': '/app/settings/whatsapp-connect',
    'whatsapp-templates': '/app/settings/whatsapp-templates',
    'wa-usage': '/app/billing/wa-usage',
    'facebook-connect': '/app/social/facebook-connect',
    'instagram-connect': '/app/social/instagram-connect',
    'social-inbox': '/app/social/inbox',
    'google-sheets-connect': '/app/social/google-sheets-connect',
    'lead-webhooks': '/app/lead-webhooks',
    'connected-webhooks': '/app/webhooks',
    'website-forms': '/app/website-forms',
    'branches': '/app/branches',
    'users': '/app/users',
    'assets': '/app/assets',
    'holidays': '/app/holidays',
    'departments': '/app/departments',
    'designations': '/app/designations',
    'shifts': '/app/shifts',
    'billing': '/app/billing',
    'usage': '/app/billing/usage',
    'settings': '/app/settings',
    'audit-log': '/app/settings/audit-log',
    'security': '/app/settings/security',
    'sso': '/app/settings/sso',
    'dpdp': '/app/settings/dpdp',
    'data-export': '/app/settings/data-export',
    // Imports live under CRM → Imports; all three keep the frozen AppShell.
    'import-leads': '/app/import',
    'import-history': '/app/imports',
    'consent-import': '/app/import/consent',
  };

  // Compatibility fallback for any destination not yet registered in
  // AppNavVisuals. Registered specs are the rendered source of truth.
  static const _iconColorFor = <String, Color>{
    // Group icons (collapsed rail representative).
    'crm': AppColors.accentBlue,
    'organization': AppColors.accentViolet,
    'live-tracking': AppColors.accentPink,
    'integration': AppColors.secondary,
    'account': AppColors.tertiary,
    // CRM.
    'dashboard': AppColors.primary,
    'leads': AppColors.secondary,
    'pipeline': AppColors.accentViolet,
    'tasks': AppColors.success,
    'calls': AppColors.accentBlue,
    'sync-health': AppColors.warning,
    'coaching-queue': AppColors.accentPink,
    'call-report': AppColors.tertiary,
    'source-performance': AppColors.accentLime,
    'crm-reports': AppColors.primary,
    'incentives': AppColors.success,
    'crm-performance': AppColors.accentViolet,
    'erp-bills': AppColors.accentLime,
    'calling': AppColors.success,
    'crm-settings': AppColors.tertiary,
    // Organization — hub + sub-group headers.
    'org-overview': AppColors.accentViolet,
    'me': AppColors.primary,
    'team': AppColors.warning,
    'employees': AppColors.accentBlue,
    'payroll': AppColors.success,
    'hr-config': AppColors.accentViolet,
    'reports-group': AppColors.accentPink,
    // Organization → Me.
    'attendance': AppColors.primary,
    'leave': AppColors.secondary,
    'my-payslips': AppColors.success,
    'my-assets': AppColors.tertiary,
    // Organization → Me/Team: movement (GPStacking Phase 1+3).
    'movement-my': AppColors.accentBlue,
    'movement-queue': AppColors.tertiary,
    'movement-live': AppColors.accentPink,
    'movement-reports': AppColors.accentLime,
    // Organization → Team.
    'attendance-register': AppColors.accentBlue,
    'corrections-queue': AppColors.tertiary,
    'leave-queue': AppColors.secondary,
    'leave-balances': AppColors.success,
    // Organization → Employees.
    'branches': AppColors.accentBlue,
    'users': AppColors.primary,
    'assets': AppColors.secondary,
    'departments': AppColors.accentViolet,
    'designations': AppColors.warning,
    // Organization → Payroll (money→greens/teals, danger→rose).
    'process-payroll': AppColors.success,
    'finalized-payroll': AppColors.secondary,
    'payroll-groups': AppColors.accentBlue,
    'loan-advance': AppColors.success,
    'arrears': AppColors.warning,
    'fnf': AppColors.error,
    // Organization → HR Config.
    'shifts': AppColors.accentBlue,
    'leave-types': AppColors.secondary,
    'holidays': AppColors.accentPink,
    'attendance-permissions': AppColors.accentViolet,
    'hr-policy': AppColors.primary,
    'movement-settings': AppColors.tertiary,
    // Organization → Reports.
    'reports': AppColors.accentPink,
    // Integration — hub + connector sub-groups (brand glyphs keep their own
    // color via AppNavGlyph; these tint Material fallbacks).
    'integrations': AppColors.secondary,
    'connected-whatsapp': AppColors.whatsapp,
    'connected-facebook': AppColors.facebook,
    'connected-instagram': AppColors.instagram,
    'connected-google-sheets': AppColors.success,
    'connected-website': AppColors.accentBlue,
    'connected-webhooks': AppColors.accentViolet,
    'whatsapp-connect': AppColors.whatsapp,
    'whatsapp-templates': AppColors.secondary,
    'whatsapp-broadcasts': AppColors.tertiary,
    'wa-usage': AppColors.accentBlue,
    'facebook-connect': AppColors.facebook,
    'instagram-connect': AppColors.instagram,
    'social-inbox': AppColors.primary,
    'google-sheets-connect': AppColors.success,
    'website-forms': AppColors.accentBlue,
    // Account.
    'billing': AppColors.success,
    'usage': AppColors.accentBlue,
    'settings': AppColors.secondary,
    'security-governance': AppColors.accentViolet,
    'audit-log': AppColors.primary,
    'security': AppColors.success,
    'sso': AppColors.accentBlue,
    'dpdp': AppColors.accentPink,
    'data-export': AppColors.tertiary,
    'imports': AppColors.tertiary,
    'import-leads': AppColors.primary,
    'import-history': AppColors.accentBlue,
    'consent-import': AppColors.success,
  };

  /// The role/surface-filtered groups for the CURRENT user, shared by the
  /// desktop rail, the mobile drawer-sheet and the mobile bottom nav so all
  /// three always show exactly the same destinations. A group with no visible
  /// items is dropped.
  /// Role/surface gate for one destination. For a leaf (or a "soon" branch) it
  /// returns the dest as-is when allowed; for an expandable sub-group it also
  /// filters the children and drops the whole sub-group when none survive.
  static _NavDest? _visibleDest(
    _NavDest d, {
    required String role,
    required bool isCrm,
    required bool isAndroidApp,
    bool hideHr = false,
    bool hasCalling = false,
  }) {
    final allowed =
        (d.allowedRoles == null || d.allowedRoles!.contains(role)) &&
        (!d.callingOnly ||
            hasCalling ||
            role == 'super_admin' ||
            role == 'admin') &&
        (!d.isCrmOnly || isCrm) &&
        (!d.androidOnly || isAndroidApp) &&
        (!d.isHrModule || !hideHr);
    if (!allowed) return null;
    if (d.children == null) return d; // leaf, or a "soon" branch (no children)
    final kids = <_NavDest>[];
    for (final c in d.children!) {
      final v = _visibleDest(
        c,
        role: role,
        isCrm: isCrm,
        isAndroidApp: isAndroidApp,
        hideHr: hideHr,
        hasCalling: hasCalling,
      );
      if (v != null) kids.add(v);
    }
    if (kids.isEmpty) {
      return null; // an expandable with no visible children disappears
    }
    return d._withChildren(kids);
  }

  // Rail/sheet/bottom-nav display order. The Organisation hub renders FIRST
  // (Phase-2 §5.1 LOCK — above CRM) for every role; the remaining groups keep
  // their declared order. Any group id not listed here falls to the end in
  // declared order, so adding a future group can't silently vanish.
  static const List<String> _groupOrder = [
    'organization',
    'crm',
    'live-tracking',
    'integration',
    'account',
  ];

  static List<_VisibleGroup> visibleGroupsFor({
    required String role,
    required bool isCrm,
    required bool isAndroidApp,
    IntegrationStatusController? integrationStatus,
    bool hrHiddenForOwner = false,
    bool hasCalling = false,
  }) {
    // The HR module is hidden for the OWNER only, and only when they opted in.
    final hideHr = hrHiddenForOwner && role == 'super_admin';
    // Order the source groups by [_groupOrder] (Organisation first), appending
    // any unlisted group in declared order — one ordering source for all three
    // nav surfaces (rail, More sheet, bottom nav).
    final sourceGroups = _groupsFor(integrationStatus);
    final ordered = <_NavGroup>[
      for (final id in _groupOrder) ...sourceGroups.where((g) => g.id == id),
      for (final g in sourceGroups)
        if (!_groupOrder.contains(g.id)) g,
    ];
    final result = <_VisibleGroup>[];
    for (final g in ordered) {
      final items = <_NavDest>[];
      for (final d in g.items) {
        final v = _visibleDest(
          d,
          role: role,
          isCrm: isCrm || role == 'super_admin',
          isAndroidApp: isAndroidApp,
          hideHr: hideHr,
          hasCalling: hasCalling,
        );
        if (v != null) items.add(v);
      }
      if (items.isNotEmpty) result.add(_VisibleGroup(g, items));
    }
    return result;
  }

  @override
  State<_NavList> createState() => _NavListState();
}

class _NavListState extends State<_NavList> {
  /// Group ids currently expanded in the rail / More panel. The active owner
  /// opens on initial entry or a real route change, but remains user-collapsible.
  final Set<String> _openGroups = <String>{};

  @override
  void initState() {
    super.initState();
    _ensureActiveOpen();
  }

  @override
  void didUpdateWidget(covariant _NavList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) {
      _ensureActiveOpen();
    }
  }

  /// Open the group owning the active item on initial entry or when a route
  /// change moves `active` into a different group.
  void _ensureActiveOpen() {
    for (final g in _NavList._groupsFor(widget.integrationStatus)) {
      for (final d in g.items) {
        if (d.id == widget.active) {
          _openGroups.add(g.id);
          return;
        }
        // A leaf inside an expandable sub-group (e.g. Social Media → WhatsApp →
        // Connect): open BOTH the group and the sub-group so the active page shows.
        if (d.children != null &&
            d.children!.any((c) => c.id == widget.active)) {
          _openGroups.add(g.id);
          _openGroups.add(d.id);
          return;
        }
      }
      if (g.id == 'integration' &&
          _NavList._integrationActiveIds.contains(widget.active)) {
        _openGroups.add(g.id);
        return;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // Role-gate certain destinations (e.g. Branches = manager-tier only). A null
    // allowedRoles means "everyone". The current role drives which tiles render so
    // an agent never sees (or lands on) an admin-only screen.
    final appState = context.watch<AppState>();
    final user = appState.currentUser;
    final role = user?.role ?? '';
    final isCrm = user?.isCrmUser ?? false;
    final hrHidden = appState.ownerHrHidden;
    // The native Android app (NOT web / iOS) — own-device tiles like Call logs only work here.
    final isAndroidApp =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    // NOTE: _ensureActiveOpen() runs from initState + didUpdateWidget only, NOT
    // here — calling it every build re-opened the active group immediately after
    // a user tapped its caption to collapse it (removed → re-added before the
    // next `open` read), making the caption toggle a silent no-op and rendering
    // the "closed-but-owns-active" brand hint unreachable. A fresh _NavList
    // (each page's rail, and every More sheet) still auto-opens via initState.

    // Build the visible groups (each carrying its role-filtered items). A group
    // with 0 visible items is dropped; the rest drive both rail states.
    final visibleGroups = _NavList.visibleGroupsFor(
      role: role,
      isCrm: isCrm,
      isAndroidApp: isAndroidApp,
      integrationStatus: widget.integrationStatus,
      hrHiddenForOwner: hrHidden,
      hasCalling: appState.hasCallingDuty,
    );
    final palette = context.colors;
    final clayNavigation = widget.expanded || widget.isDrawer;
    final clay = palette.isDark ? HrmsClayTokens.dark : HrmsClayTokens.light;
    return ClipRRect(
      child: Container(
        key: const ValueKey('nav-rail-surface'),
        decoration: BoxDecoration(
          // The frozen 72px rail stays flat. Only the user-opened navigation
          // panel (hover-expanded rail or mobile More) uses opaque porcelain.
          color: clayNavigation
              ? clay.porcelain
              : (palette.isDark ? palette.surfaceElevated : palette.surface),
          // No right border inside the More sheet — it's a full-width sheet,
          // not a rail edge.
          border: widget.isDrawer
              ? null
              : Border(
                  right: BorderSide(
                    color: clayNavigation ? clay.border : palette.border,
                  ),
                ),
        ),
        child: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: AppSpacing.md),
              // SCROLLABLE tile list — the rail can hold more tiles (admins ~13) than a short
              // window's height fits; a plain Column overflowed by a few px. Expanded + scroll
              // lets the tiles scroll when needed, keeping the footer pinned at the bottom.
              Expanded(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final vg in visibleGroups)
                        ..._buildGroup(context, vg),
                    ],
                  ),
                ),
              ),
              // Footer wordmark only when there's room (expanded).
              if (widget.expanded)
                Padding(
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  child: Text(
                    'Anvatrix • v1',
                    style: TextStyle(
                      color: palette.textSecondary,
                      fontSize: 11.5,
                    ),
                  ),
                )
              else
                const SizedBox(height: AppSpacing.lg),
            ],
          ),
        ),
      ),
    );
  }

  /// Renders one visible group into the list. A single-item group is PROMOTED to
  /// a plain top-level tile (no redundant header); a ≥2-item group renders its
  /// header + (when open) its indented item tiles. When collapsed, exactly one
  /// icon represents the whole group.
  List<Widget> _buildGroup(BuildContext context, _VisibleGroup vg) {
    final expanded = widget.expanded;
    final containsActive = _NavList._activeInGroup(vg, widget.active);

    // Promote a single-item group: just its own tile, un-indented, no header.
    if (vg.items.length == 1) {
      final d = vg.items.first;
      if (!expanded) {
        return [
          _collapsedIcon(
            context,
            d.icon,
            d.label,
            colorId: d.id,
            route: _primaryRoute(vg),
            active: containsActive,
          ),
        ];
      }
      // A lone expandable sub-group still renders as a sub-group (header + kids).
      return d.isBranch ? _buildSubItem(context, d) : [_navTile(context, d)];
    }

    // Collapsed rail: ONE icon for the whole group (the group icon).
    if (!expanded) {
      return [
        _collapsedIcon(
          context,
          vg.group.icon,
          vg.group.label,
          colorId: vg.group.id,
          route: _primaryRoute(vg),
          active: containsActive,
        ),
      ];
    }

    // Expanded: a section caption that toggles open/closed + the item tiles.
    final open = _openGroups.contains(vg.group.id);
    return [
      _sectionCaption(context, vg, open: open, containsActive: containsActive),
      AnimatedSize(
        duration: AppDuration.menuOpen,
        curve: AppCurve.standard,
        alignment: Alignment.topCenter,
        child: open
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final d in vg.items) ..._buildSubItem(context, d),
                ],
              )
            : const SizedBox(width: double.infinity),
      ),
    ];
  }

  /// One entry inside an OPEN group: a plain leaf tile, or — for a Social-Media-style
  /// platform (WhatsApp/Facebook/Instagram) — an expandable sub-group header plus, when
  /// open, its deeper-indented child tiles. A "soon" platform shows a badge and a
  /// coming-soon toast on tap (it has no children).
  List<Widget> _buildSubItem(BuildContext context, _NavDest d) {
    if (!d.isBranch) {
      // Column A (indent 0): with section headers demoted to icon-less
      // captions, ALL first-level icon rows — group leaves, promoted tiles,
      // sub-group headers — share one icon column.
      return [_navTile(context, d)];
    }
    final open = _openGroups.contains(d.id);
    final containsActive =
        d.children?.any((c) => c.id == widget.active) ?? false;
    return [
      _subGroupHeader(context, d, open: open, containsActive: containsActive),
      if (d.children != null)
        AnimatedSize(
          duration: AppDuration.menuOpen,
          curve: AppCurve.standard,
          alignment: Alignment.topCenter,
          child: open
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final c in d.children!)
                      // Column B: one level deeper than the sub-group header.
                      // The indent is passed INTO the row (not an outer
                      // Padding) so the fixed leading (40+indent ≤ 56) can't
                      // overflow at the narrow phase of the hover animation.
                      _navTile(context, c, indent: AppSpacing.md),
                  ],
                )
              : const SizedBox(width: double.infinity),
        ),
    ];
  }

  /// Expandable header for a platform sub-group (WhatsApp/Facebook/Instagram) inside the
  /// Social Media group. Toggles its children; a "soon" platform just shows a badge and
  /// fires the coming-soon toast.
  Widget _subGroupHeader(
    BuildContext context,
    _NavDest d, {
    required bool open,
    required bool containsActive,
  }) {
    final palette = context.colors;
    final brand = context.brand.primary;
    // NEVER a pill here — one lit row per state (§1.2). When the sub-group is
    // closed but owns the active page, a brand hint marks "the page lives here".
    final hint = containsActive && !open;
    // Sub-group header carries its own per-item hue (brand glyphs keep their
    // brand color via AppNavGlyph, which takes this tint for FA marks).
    final visual = AppNavVisuals.resolve(
      d.id,
      fallbackIcon: d.icon,
      fallbackHue: _NavList._iconColorFor[d.id] ?? brand,
      fallbackBrand: d.brand,
    );
    final iconColor = appNavVisualColor(context, visual);
    final textColor = hint
        ? AppNavColors.activeInk(palette, brand)
        : palette.textSecondary;
    final hasChildren = d.children != null && d.children!.isNotEmpty;
    final row = _rowShell(
      isActive: false,
      icon: visual.icon,
      iconColor: iconColor,
      iconWidget: AppNavGlyph(spec: visual, color: iconColor),
      onTap: () {
        if (!hasChildren) {
          widget.onDisabled(d.label); // "soon" platform — no pages yet
          return;
        }
        setState(() {
          if (open) {
            _openGroups.remove(d.id);
          } else {
            _openGroups.add(d.id);
          }
        });
      },
      label: Row(
        children: [
          Expanded(
            child: Text(
              d.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              softWrap: false,
              style: TextStyle(
                color: textColor,
                fontWeight: FontWeight.w500,
                fontSize: 13.5,
              ),
            ),
          ),
          if (!hasChildren)
            Padding(
              padding: const EdgeInsets.only(right: AppSpacing.md),
              child: Text(
                'soon',
                style: TextStyle(color: palette.textSecondary, fontSize: 11),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.only(right: AppSpacing.md),
              child: AnimatedRotation(
                turns: open ? 0.5 : 0,
                duration: AppDuration.menuOpen,
                curve: AppCurve.standard,
                child: SizedBox(
                  key: ValueKey('nav-subgroup-chevron-${d.id}'),
                  width: 28,
                  height: 28,
                  child: Icon(
                    Icons.expand_more_rounded,
                    size: 16,
                    color: hint
                        ? AppNavColors.activeIcon(palette, brand)
                        : palette.textSecondary,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
    // An expandable sub-group announces as a toggle (expanded/collapsed); a
    // childless "soon" platform is just a (disabled-ish) button.
    return Semantics(
      button: true,
      expanded: hasChildren ? open : null,
      child: row,
    );
  }

  /// The primary route for a collapsed group icon tap: the active item's route
  /// if it lives in this group, else the FIRST visible item's route. Gives 1-tap
  /// access to each group's main page from the resting rail.
  String? _primaryRoute(_VisibleGroup vg) {
    // 1) Prefer the active leaf if it's in this group (top-level or nested).
    for (final d in vg.items) {
      if (d.id == widget.active && _NavList._routeFor[d.id] != null) {
        return _NavList._routeFor[d.id];
      }
      for (final c in d.children ?? const <_NavDest>[]) {
        if (c.id == widget.active) return _NavList._routeFor[c.id];
      }
    }
    // 2) Else the first navigable leaf (descending into the first sub-group).
    for (final d in vg.items) {
      if (d.children != null && d.children!.isNotEmpty) {
        final r = _NavList._routeFor[d.children!.first.id];
        if (r != null) return r;
      } else if (!d.isBranch) {
        final r = _NavList._routeFor[d.id];
        if (r != null) return r;
      }
    }
    return null;
  }

  void _go(BuildContext context, String? route) {
    if (route == null) return;
    // Close the drawer only on mobile; on desktop the rail isn't a route, so
    // popping here would dismiss an open detail/form page.
    if (widget.isDrawer) Navigator.of(context).maybePop();
    context.go(route);
  }

  /// The stable-width label reveal shared by nav rows and section captions.
  /// On the DRAWER (a static full-width sheet) the label simply fills the row —
  /// the trailing chevron / lock aligns to the sheet's right edge. On the
  /// animating rail the label is laid out at a FIXED [width] inside
  /// ClipRect+OverflowBox so it is never squeezed (a rigid trailing icon would
  /// overflow at intermediate widths) and fades with the expansion.
  Widget _revealLabel({required double width, required Widget child}) {
    if (widget.isDrawer) return child;
    return ClipRect(
      child: OverflowBox(
        alignment: Alignment.centerLeft,
        minWidth: width,
        maxWidth: width,
        child: AnimatedOpacity(
          opacity: widget.expanded ? 1 : 0,
          duration: AppDuration.menuOpen,
          child: child,
        ),
      ),
    );
  }

  /// The shared 48px nav row used by item tiles, sub-group headers and
  /// (icon-only) collapsed icons — ONE styling source for the soft brand active
  /// pill, the 3px accent bar, the fixed icon column and the stable label
  /// reveal ([AppNavColors] carries the dual-theme recipes). [label] is the
  /// revealed body (label + trailing); pass null for collapsed icons.
  Widget _rowShell({
    required bool isActive,
    required IconData icon,
    required Color iconColor,
    required VoidCallback onTap,
    Widget? label,
    Widget?
    iconWidget, // overrides Icon(icon) — e.g. a FaIcon brand glyph for a social sub-group
    double indent = 0,
  }) {
    final palette = context.colors;
    final brand = context.brand.primary;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: 3,
      ),
      child: AnimatedContainer(
        duration: AppDuration.hover,
        curve: AppCurve.standard,
        decoration: BoxDecoration(
          // Soft brand pill — borderless, no glow (§1.2 locked treatment).
          color: isActive
              ? AppNavColors.activeFill(palette, brand)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(AppRadius.md),
          child: InkWell(
            borderRadius: BorderRadius.circular(AppRadius.md),
            hoverColor: AppNavColors.hoverFill(palette),
            onTap: onTap,
            child: SizedBox(
              height: 48,
              child: Row(
                children: [
                  // §1.2 locked indicator grid: [4 inset][3 bar][9 gap][indent]
                  // [24 icon box] = a FIXED 40+indent leading. The bar renders
                  // BEFORE the indent so every active bar — any depth, rail or
                  // More sheet — shares ONE left edge, inset off the pill
                  // radius. The whole leading must stay ≤ 56 (72px collapsed
                  // rail − 2×8 row padding): rows lay out at the COLLAPSED
                  // width during the first hover-expand frames, so a wider
                  // leading overflows mid-animation (an outer indent Padding
                  // once caused exactly that).
                  const SizedBox(width: 4),
                  Container(
                    // Keyed (active only) so tests can assert the §1.2 rule:
                    // active bars share one left edge across nesting depths.
                    key: isActive ? const ValueKey('nav-active-bar') : null,
                    width: 3,
                    height: 20,
                    decoration: BoxDecoration(
                      color: isActive
                          ? AppNavColors.activeIcon(palette, brand)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                    ),
                  ),
                  const SizedBox(width: 9),
                  if (indent > 0) SizedBox(width: indent),
                  // Constant-width icon box, explicitly centered at EVERY depth
                  // (the old depth-dependent slot made icons drift). At depth 0
                  // the icon center = 8+4+3+9+12 = 36 — the exact 72px rail
                  // center — and it is identical collapsed/expanded, so icons
                  // never slide horizontally during the hover animation.
                  SizedBox(
                    width: 24,
                    child: Center(
                      child:
                          iconWidget ?? Icon(icon, size: 22, color: iconColor),
                    ),
                  ),
                  if (label != null)
                    Expanded(
                      // Per-depth stable label width = _labelWidth − indent —
                      // exactly the visible viewport at full expansion, so the
                      // trailing chevron/lock lands inside the pill. The 10px
                      // icon→label gap lives INSIDE the flexible label so it
                      // never counts toward the fixed leading.
                      child: _revealLabel(
                        width: _NavList._labelWidth - indent,
                        child: Padding(
                          padding: const EdgeInsets.only(left: 10),
                          child: label,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// A single navigable destination (used at top level when promoted, and as an
  /// indented child inside an open group).
  Widget _navTile(BuildContext context, _NavDest d, {double indent = 0}) {
    final palette = context.colors;
    final brand = context.brand.primary;
    final isActive = d.id == widget.active;
    final textColor = isActive
        ? AppNavColors.activeInk(palette, brand)
        : (d.enabled ? palette.textSecondary : palette.textTertiary);
    // Per-item colored glyph (kept in active + inactive; the active PILL + 3px
    // bar carry "active", not the icon color). Disabled stays muted.
    final visual = AppNavVisuals.resolve(
      d.id,
      fallbackIcon: d.icon,
      fallbackHue: _NavList._iconColorFor[d.id] ?? brand,
      fallbackBrand: d.brand,
    );
    final iconColor = d.enabled
        ? appNavVisualColor(context, visual)
        : palette.textTertiary;

    final row = _rowShell(
      isActive: isActive,
      icon: visual.icon,
      iconColor: iconColor,
      iconWidget: AppNavGlyph(spec: visual, color: iconColor),
      indent: indent,
      onTap: () {
        if (isActive) {
          if (widget.isDrawer) Navigator.of(context).maybePop();
          return;
        }
        if (!d.enabled) {
          widget.onDisabled(d.label);
          return;
        }
        _go(context, _NavList._routeFor[d.id]);
      },
      label: Row(
        children: [
          Expanded(
            child: Text(
              d.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              softWrap: false,
              style: TextStyle(
                color: textColor,
                fontWeight: isActive ? FontWeight.w600 : FontWeight.w500,
                fontSize: 13.5,
              ),
            ),
          ),
          if (!d.enabled)
            Padding(
              padding: const EdgeInsets.only(right: AppSpacing.md),
              child: Icon(
                Icons.lock_outline,
                size: 13,
                color: palette.textTertiary,
                semanticLabel: 'Locked',
              ),
            ),
        ],
      ),
    );

    // Announce the current page + gated state to assistive tech — the active
    // state is otherwise color-only (WCAG 1.4.1 / 4.1.2). The visible label
    // merges up, so no explicit Semantics label is needed. (Collapsed promoted
    // tiles get this via _collapsedIcon instead.)
    return MergeSemantics(
      child: Semantics(
        button: true,
        selected: isActive,
        enabled: d.enabled,
        child: row,
      ),
    );
  }

  /// The icon-less SECTION CAPTION (Organization / CRM / Integration /
  /// Account) — a quiet 44px row that TOGGLES the group (never navigates) with
  /// a rotating chevron. Captions carry no icon and never light up as a pill
  /// (§1.2: one lit row per state — the active LEAF owns the indicator); when
  /// closed-but-owning-active a brand tint hints "the current page lives here".
  /// Text is left-inset 18px from the pill edge — the icon glyph's left edge —
  /// so captions and item icons share one strong left line down the rail.
  Widget _sectionCaption(
    BuildContext context,
    _VisibleGroup vg, {
    required bool open,
    required bool containsActive,
  }) {
    final palette = context.colors;
    final brand = context.brand.primary;
    final hint = containsActive && !open;
    // Quiet state uses textSecondary (≥4.5:1 on the rail — textTertiary would
    // fail AA for this 11.5px text). The hint label routes through activeInk
    // (the LABEL recipe) and the chevron through activeIcon (the GLYPH recipe).
    final labelInk = hint
        ? AppNavColors.activeInk(palette, brand)
        : palette.textSecondary;
    final chevronInk = hint
        ? AppNavColors.activeIcon(palette, brand)
        : palette.textSecondary;
    final clay = palette.isDark ? HrmsClayTokens.dark : HrmsClayTokens.light;
    return Semantics(
      button: true,
      expanded: open,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.lg,
          vertical: 3,
        ),
        child: Container(
          key: ValueKey('nav-section-caption-${vg.group.id}'),
          decoration: clay.recessedDecoration(
            focused: hint,
            focusColor: brand,
            radius: AppRadius.md,
          ),
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(AppRadius.md),
            child: InkWell(
              borderRadius: BorderRadius.circular(AppRadius.md),
              hoverColor: AppNavColors.hoverFill(palette),
              onTap: () => setState(() {
                if (open) {
                  _openGroups.remove(vg.group.id);
                } else {
                  _openGroups.add(vg.group.id);
                }
              }),
              child: SizedBox(
                height: 44,
                child: Row(
                  children: [
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      // Same stable-width reveal machinery as _rowShell — a rigid
                      // trailing chevron in an animating-width row would overflow
                      // at intermediate widths otherwise.
                      child: _revealLabel(
                        width: _NavList._captionLabelWidth,
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                vg.group.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                softWrap: false,
                                style: TextStyle(
                                  color: labelInk,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 11.5,
                                  letterSpacing: 0.4,
                                ),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.only(right: 5),
                              child: AnimatedRotation(
                                turns: open ? 0.5 : 0, // 180° when open
                                duration: AppDuration.menuOpen,
                                curve: AppCurve.standard,
                                child: SizedBox(
                                  key: ValueKey(
                                    'nav-section-chevron-${vg.group.id}',
                                  ),
                                  width: 28,
                                  height: 28,
                                  child: Icon(
                                    Icons.expand_more_rounded,
                                    size: 16,
                                    color: chevronInk,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The collapsed-rail representative for a group (or a promoted single item):
  /// one tooltipped icon that navigates to the group's primary route.
  Widget _collapsedIcon(
    BuildContext context,
    IconData icon,
    String tooltip, {
    required String colorId,
    required String? route,
    required bool active,
  }) {
    // The collapsed rail row is a bare InkWell (no built-in button semantics), and
    // the icon carries no text — so a Tooltip alone isn't a reliable screen-reader
    // label on every platform. Wrap it in explicit button Semantics so TalkBack /
    // VoiceOver always announce the destination.
    final visual = AppNavVisuals.resolve(
      colorId,
      fallbackIcon: icon,
      fallbackHue: _NavList._iconColorFor[colorId] ?? context.brand.primary,
    );
    final iconColor = appNavVisualColor(context, visual);
    return Semantics(
      button: true,
      label: tooltip,
      selected: active,
      child: Tooltip(
        message: tooltip,
        preferBelow: false,
        child: _rowShell(
          isActive: active,
          icon: visual.icon,
          // Per-item hue — identical to the expanded row's glyph, so the icon
          // never changes color as the rail expands under the cursor.
          iconColor: iconColor,
          iconWidget: AppNavGlyph(spec: visual, color: iconColor),
          onTap: () => _go(context, route),
        ),
      ),
    );
  }
}

/// A collapsible section of the rail (CRM / Attendance / Organization /
/// Account). The [icon] represents the whole group in the collapsed rail and as
/// the expandable header's leading icon.
class _NavGroup {
  const _NavGroup(this.id, this.label, this.icon, this.items);
  final String id;
  final String label;
  final IconData icon;
  final List<_NavDest> items;
}

class _NavDest {
  const _NavDest(
    this.id,
    this.label,
    this.icon, {
    this.enabled = false,
    this.allowedRoles,
    this.isCrmOnly = false,
    this.androidOnly = false,
    this.isHrModule = false,
    this.callingOnly = false,
    this.children,
    this.comingSoon = false,
    this.brand,
  });
  final String id;
  final String label;
  final IconData icon;
  final bool enabled;

  /// Roles allowed to SEE this destination. `null` = everyone. Used to hide
  /// admin-only sections (Branches) from agents (the API also enforces RBAC).
  final Set<String>? allowedRoles;

  /// CRM-surface tiles (Leads/Pipeline/Tasks/Dashboard) — hidden from an HR-only
  /// employee (isCrmUser=false) so their nav isn't cluttered with unusable screens.
  final bool isCrmOnly;

  /// The CRM-Lite calling desk: shown to owner/admin always, to anybody else only while they
  /// hold a calling duty (`AppState.hasCallingDuty`).
  final bool callingOnly;

  /// Android-app-only tiles (e.g. own-device Call logs, which reads the phone's call log via a
  /// MethodChannel) — hidden on web / iOS where the page can't function.
  final bool androidOnly;

  /// HR-module tiles (Organisation overview, Team attendance/leave, Payroll,
  /// HR Config, HR Reports). Hidden from the OWNER only, and only while their
  /// "hide the HR section" preference is on (`AppState.ownerHrHidden`). Set on
  /// the top-level entry: a hidden branch drops its children with it. Keep in
  /// step with `isHrModulePath` in core/router.dart.
  final bool isHrModule;

  /// When non-null, this destination is an EXPANDABLE sub-group (e.g. Social Media →
  /// WhatsApp) rather than a navigable leaf; [children] are its leaf destinations.
  /// Role/surface gating applies to this node AND each child.
  final List<_NavDest>? children;

  /// An expandable platform whose pages aren't built yet (Facebook/Instagram for now):
  /// renders a "soon" badge, no navigation, no children.
  final bool comingSoon;

  /// A Social-Media platform brand ('whatsapp'/'facebook'/'instagram') → rendered as a FaIcon brand
  /// glyph instead of the Material [icon]. Null for every other row.
  final String? brand;

  /// True for a row that EXPANDS rather than navigates (has children, or is a
  /// "soon" placeholder) — so it's never treated as a tappable leaf.
  bool get isBranch => children != null || comingSoon;

  /// A runtime copy carrying role-filtered [children] (built per-build in
  /// [_NavList._visibleDest]); every other field is preserved.
  _NavDest _withChildren(List<_NavDest>? kids) => _NavDest(
    id,
    label,
    icon,
    enabled: enabled,
    allowedRoles: allowedRoles,
    isCrmOnly: isCrmOnly,
    androidOnly: androidOnly,
    isHrModule: isHrModule,
    callingOnly: callingOnly,
    children: kids,
    comingSoon: comingSoon,
    brand: brand,
  );
}

/// A group paired with its role-filtered visible items (computed per-build). Its
/// item list is always non-empty (empty groups are dropped before this).
class _VisibleGroup {
  const _VisibleGroup(this.group, this.items);
  final _NavGroup group;
  final List<_NavDest> items;
}

/// The mobile bottom navigation bar (shown ≤900px in place of the old side
/// drawer). It surfaces up to [_maxPrimary] role-aware primary destinations plus
/// a "More" tab that opens the full grouped menu as a bottom sheet — so a phone
/// user reaches everything the desktop rail offers, in one thumb-friendly bar.
class _MobileBottomNav extends StatelessWidget {
  const _MobileBottomNav({
    required this.active,
    required this.onDisabled,
    required this.integrationStatus,
  });

  final String active;
  final void Function(String label) onDisabled;
  final IntegrationStatusController? integrationStatus;

  /// Which destinations earn a primary bottom-nav slot, in order of preference.
  /// Filtered to what the current user can actually see, then the first
  /// [_maxPrimary] win; everything else falls under "More".
  ///
  /// ROLE-AWARE (Phase-2 §5.1): the bottom nav flattens leaves and does NOT
  /// render groups, so promoting the Organisation hub on the rail isn't enough —
  /// the priority list itself must lead with the right leaves per role. A CRM
  /// non-owner always starts with Attendance/Punch In before any CRM work; an
  /// HR-only employee then receives only their eligible self-service leaves.
  static List<String> _priorityFor({
    required bool isCrm,
    required String role,
    bool hrHidden = false,
  }) {
    // Owner with the HR section hidden: lead with the CRM day-to-day leaves
    // (the HR leaves below would all be filtered out anyway).
    if (role == 'super_admin' && hrHidden) {
      return const [
        'dashboard',
        'leads',
        'pipeline',
        'tasks',
        'crm-reports',
        'incentives',
        'crm-performance',
        'erp-bills',
        'calling',
        'movement-live',
        'users',
        'branches',
        'crm-settings',
        'settings',
      ];
    }
    if (role == 'super_admin') {
      return const [
        'org-overview',
        'attendance-register',
        'movement-live',
        'reports',
        'users',
        'branches',
        'process-payroll',
        'finalized-payroll',
        'crm-reports',
        'crm-settings',
        'settings',
      ];
    }
    // HR-only employee → no CRM leaves are visible anyway (isCrmOnly), so lead
    // with attendance and the eligible self-service leaves. Manager-tier HR
    // accounts still lead with attendance, followed by oversight surfaces.
    if (!isCrm && role == 'user') {
      return const [
        'attendance',
        'movement-my',
        'leave',
        'my-payslips',
        'settings',
      ];
    }
    if (!isCrm && const {'admin', 'manager'}.contains(role)) {
      return const [
        'attendance',
        'org-overview',
        'attendance-register',
        'movement-live',
        'reports',
        'movement-my',
        'leave',
        'my-payslips',
        'corrections-queue',
        'leave-queue',
        'attendance-permissions',
        'hr-policy',
        'process-payroll',
        'loan-advance',
        'arrears',
        'fnf',
        'settings',
      ];
    }
    // CRM-enabled employees still start their day at Punch In; CRM work follows.
    return const [
      'attendance',
      'leads',
      'pipeline',
      'tasks',
      'crm-settings',
      'dashboard',
      'org-overview',
      'attendance-register',
      'leave',
      'my-payslips',
      'corrections-queue',
      'reports',
      'attendance-permissions',
      'hr-policy',
      'process-payroll',
      'payroll-groups',
      'finalized-payroll',
      'loan-advance',
      'arrears',
      'fnf',
      'calls',
      'call-report',
      'source-performance',
      'crm-reports',
      'incentives',
      'crm-performance',
      'erp-bills',
      'calling',
      'sync-health',
      'coaching-queue',
      'users',
      'branches',
      'billing',
      'settings',
    ];
  }

  static const int _maxPrimary = 4;

  /// Short, single-word labels so they fit a bottom-bar slot without wrapping
  /// even on a 320px phone (5 slots → ~64px each). A wrapped label would push
  /// the destination taller than the bar and overflow.
  static String _shortLabel(String label) {
    const map = {
      'Dashboard': 'Home',
      'My attendance': 'Attend',
      'WA campaigns': 'Campaign',
      'Call logs': 'Calls',
      'Call report': 'Calls',
      'Sync health': 'Sync',
      'Coaching': 'Coach',
      // Phase-2 Organisation hub leaves (kept short for a 320px bottom slot).
      'Overview': 'Overview',
      'Attendance Register': 'Muster',
      'Leave approvals': 'Approve',
      'Corrections': 'Fixes',
      // Phase-3 Payroll leaves (kept short for a 320px bottom slot).
      'Process Payroll': 'Payroll',
      'Finalized Payroll': 'Finalized',
      'Payroll Groups': 'Groups',
      'My Payslips': 'Payslips',
      // Phase-4 (Build-1) HR-Config + Reports leaves (kept short for a 320px bottom slot).
      'Attendance Permissions': 'Perms',
      'HR Policy': 'Policy',
      'HR Reports': 'Reports',
      'Sales Reports': 'Sales',
      'Webhooks': 'Hooks',
      // Phase-4 (Build-2) Payroll settlement leaves (kept short for a 320px bottom slot).
      'Loan & Advance': 'Loans',
      'Arrears': 'Arrears',
      'Full & Final': 'FnF',
      'My trips': 'Trips',
      'Live map': 'Live',
      'Trip reports': 'Trips',
      'Tracking settings': 'Tracking',
    };
    return map[label] ?? label;
  }

  Widget _destinationGlyph(BuildContext context, _NavDest destination) {
    final visual = AppNavVisuals.resolve(
      destination.id,
      fallbackIcon: destination.icon,
      fallbackHue:
          _NavList._iconColorFor[destination.id] ?? context.brand.primary,
      fallbackBrand: destination.brand,
    );
    return AppNavGlyph(spec: visual, color: appNavVisualColor(context, visual));
  }

  @override
  Widget build(BuildContext context) {
    final appState = context.watch<AppState>();
    final user = appState.currentUser;
    final role = user?.role ?? '';
    final isCrm = user?.isCrmUser ?? false;
    final hrHidden = appState.ownerHrHidden;
    final isAndroidApp =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

    final groups = _NavList.visibleGroupsFor(
      role: role,
      isCrm: isCrm,
      isAndroidApp: isAndroidApp,
      integrationStatus: integrationStatus,
      hrHiddenForOwner: hrHidden,
      hasCalling: appState.hasCallingDuty,
    );

    // Flatten to the visible NAVIGABLE leaves, de-duped, preserving group order.
    // Expandable sub-groups (Social Media → WhatsApp …) are descended into; the branch
    // rows + "soon" platforms themselves aren't navigable, so they're skipped here.
    final visible = <_NavDest>[];
    final seen = <String>{};
    void collect(_NavDest d) {
      if (d.children != null) {
        for (final c in d.children!) {
          collect(c);
        }
      } else if (!d.comingSoon && seen.add(d.id)) {
        visible.add(d);
      }
    }

    for (final g in groups) {
      for (final d in g.items) {
        collect(d);
      }
    }
    final byId = {for (final d in visible) d.id: d};

    // Primary picks: role-aware priority first, then any visible-but-unlisted
    // destination (keeps the result deterministic and exhaustive).
    final basePriority = _priorityFor(
      isCrm: isCrm || role == 'super_admin',
      role: role,
      hrHidden: hrHidden,
    );
    // Somebody whose job is the calling desk (CRM-Lite) gets Calling right after Punch In.
    final callingFirst =
        appState.hasCallingDuty && role != 'super_admin' && role != 'admin';
    final priority = !callingFirst
        ? basePriority
        : [
            if (basePriority.isNotEmpty) basePriority.first,
            'calling',
            ...basePriority.skip(1),
          ];
    final ordered = <_NavDest>[
      for (final id in priority)
        if (byId.containsKey(id)) byId[id]!,
      for (final d in visible)
        if (!priority.contains(d.id)) d,
    ];
    final primary = ordered.take(_maxPrimary).toList();

    final colors = context.colors;
    // White-label: the tenant brand drives the selected pill/label/icon, routed
    // through the SAME AppNavColors recipes the rail's active pill uses — never
    // raw brand. Raw brand fails WCAG in dark mode even for the DEFAULT tenant
    // (indigo on the dark bar ≈ 3.36:1); activeInk/activeIcon fix that and keep
    // any tenant brand legible (dark label = textPrimary, dark icon lightened).
    final brand = context.brand.primary;
    final moreIndex = primary.length;
    final activeIndex = primary.indexWhere((d) => d.id == active);
    final selectedIndex = activeIndex >= 0 ? activeIndex : moreIndex;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(top: BorderSide(color: colors.border)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: colors.isDark ? 0.30 : 0.06),
            blurRadius: 16,
            offset: const Offset(0, -4),
          ),
        ],
      ),
      child: NavigationBarTheme(
        data: NavigationBarThemeData(
          backgroundColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          indicatorColor: AppNavColors.activeFill(colors, brand),
          indicatorShape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.pill),
          ),
          labelTextStyle: WidgetStateProperty.resolveWith((states) {
            final selected = states.contains(WidgetState.selected);
            return TextStyle(
              fontSize: 11,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected
                  ? AppNavColors.activeInk(colors, brand)
                  : colors.textSecondary,
            );
          }),
          iconTheme: WidgetStateProperty.resolveWith((states) {
            final selected = states.contains(WidgetState.selected);
            return IconThemeData(
              size: 22,
              color: selected
                  ? AppNavColors.activeIcon(colors, brand)
                  : colors.textSecondary,
            );
          }),
        ),
        // Clamp text scaling on the bar so an accessibility large-font setting
        // can't push the icon+label past the bar height (a known NavigationBar
        // overflow on narrow phones).
        child: MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.2,
          child: NavigationBar(
            height: 72,
            elevation: 0,
            backgroundColor: Colors.transparent,
            labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
            selectedIndex: selectedIndex,
            onDestinationSelected: (i) {
              if (i < primary.length) {
                final d = primary[i];
                if (d.id == active) return;
                if (!d.enabled) {
                  onDisabled(d.label);
                  return;
                }
                final route = _NavList._routeFor[d.id];
                if (route != null) context.go(route);
              } else {
                _showMoreSheet(context);
              }
            },
            destinations: [
              for (final d in primary)
                NavigationDestination(
                  icon: _destinationGlyph(context, d),
                  selectedIcon: _destinationGlyph(context, d),
                  label: _shortLabel(d.label),
                  tooltip: d.label,
                ),
              NavigationDestination(
                icon: const Icon(Icons.grid_view_rounded),
                label: 'More',
                tooltip: 'All menu',
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showMoreSheet(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: AppColors.scrim,
      builder: (_) => _MoreNavSheet(
        active: active,
        onDisabled: onDisabled,
        integrationStatus: integrationStatus,
      ),
    );
  }
}

/// The "More" bottom sheet — the full grouped navigation (same [_NavList] the
/// desktop rail uses), so nothing is unreachable from a phone. Tapping a tile
/// closes the sheet (via `isDrawer: true`) and navigates.
class _MoreNavSheet extends StatefulWidget {
  const _MoreNavSheet({
    required this.active,
    required this.onDisabled,
    required this.integrationStatus,
  });

  final String active;
  final void Function(String label) onDisabled;
  final IntegrationStatusController? integrationStatus;

  @override
  State<_MoreNavSheet> createState() => _MoreNavSheetState();
}

class _MoreNavSheetState extends State<_MoreNavSheet> {
  bool _desktopDismissScheduled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (context.useMobileNav || _desktopDismissScheduled) return;

    // A modal bottom-sheet route outlives the bottom-nav widget that opened it.
    // Dismiss this route when a resized window crosses into desktop mode so the
    // desktop rail never appears behind a stale mobile panel and scrim.
    _desktopDismissScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || context.useMobileNav) {
        _desktopDismissScheduled = false;
        return;
      }
      final route = ModalRoute.of(context);
      if (route == null) {
        _desktopDismissScheduled = false;
        return;
      }
      final navigator = Navigator.of(context);
      if (route.isCurrent) {
        navigator.pop();
      } else {
        // Remove this exact sheet even if another modal was pushed above it
        // during the resize frame; never pop or disturb that covering route.
        navigator.removeRoute(route);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final clay = colors.isDark ? HrmsClayTokens.dark : HrmsClayTokens.light;
    const radius = BorderRadius.vertical(top: Radius.circular(AppRadius.lg));
    return HrmsClayScope(
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: context.screenHeight * 0.82),
          child: Container(
            key: const ValueKey('more-nav-clay-surface'),
            decoration: clay.raisedDecoration(radius: AppRadius.lg),
            child: ClipRRect(
              borderRadius: radius,
              child: ColoredBox(
                color: clay.porcelain,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(
                        top: AppSpacing.sm,
                        bottom: AppSpacing.xs,
                      ),
                      child: Container(
                        width: 40,
                        height: 4,
                        decoration: BoxDecoration(
                          // textTertiary (not border) on the light sheet — border on
                          // white is ~1.3:1 and the drag affordance disappears.
                          color: colors.isDark
                              ? Colors.white.withValues(alpha: 0.28)
                              : colors.textTertiary,
                          borderRadius: BorderRadius.circular(AppRadius.pill),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        AppSpacing.lg,
                        AppSpacing.xs,
                        AppSpacing.sm,
                        0,
                      ),
                      child: Row(
                        children: [
                          Text(
                            'Menu',
                            style: TextStyle(
                              color: colors.textPrimary,
                              fontWeight: FontWeight.w800,
                              fontSize: 16,
                            ),
                          ),
                          const Spacer(),
                          IconButton(
                            tooltip: 'Close',
                            onPressed: () => Navigator.of(context).maybePop(),
                            icon: Icon(
                              Icons.close_rounded,
                              color: colors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Flexible(
                      child: _NavList(
                        active: widget.active,
                        expanded: true,
                        isDrawer: true,
                        onDisabled: widget.onDisabled,
                        integrationStatus: widget.integrationStatus,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
