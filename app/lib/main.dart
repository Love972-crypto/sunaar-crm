import 'dart:async';

import 'package:anvatrix_bg_bridge/anvatrix_bg_bridge.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:responsive_framework/responsive_framework.dart';
import 'package:sentry/sentry.dart';

import 'core/cookie_prefs_service.dart';
import 'core/env.dart';
import 'core/oauth_url_cleanup.dart';
import 'core/router.dart';
import 'core/snackbars.dart';
import 'core/theme.dart';
import 'firebase_options.dart';
import 'services/api_client.dart';
import 'services/offline_queue.dart';
import 'state/connectivity_controller.dart';
import 'services/realtime_service.dart';
import 'services/attendance_api.dart';
import 'services/config_api.dart';
import 'services/attendance_permissions_api.dart';
import 'services/leave_api.dart';
import 'services/movement_api.dart';
import 'services/movement_lifecycle_coordinator.dart';
import 'services/movement_tracker.dart';
import 'services/leave_type_api.dart';
import 'services/holiday_api.dart';
import 'services/location_service.dart';
import 'services/auth_api.dart';
import 'services/onboarding_api.dart';
import 'services/billing_api.dart';
import 'services/branch_api.dart';
import 'services/call_log_api.dart';
import 'services/call_log_bridge.dart';
import 'services/call_sync_api.dart';
import 'services/office_sim_pref.dart';
import 'services/sync_health_api.dart';
import 'services/email_suppression_api.dart';
import 'services/call_sync_scheduler.dart';
import 'services/customer_api.dart';
import 'services/custom_field_api.dart';
import 'services/document_api.dart';
import 'services/tenant_documents_api.dart';
import 'services/whatsapp_connect_api.dart';
import 'services/facebook_connect_api.dart';
import 'services/social_inbox_api.dart';
import 'services/google_sheets_connect_api.dart';
import 'services/lead_forms_api.dart';
import 'services/lead_webhooks_api.dart';
import 'services/automation_api.dart';
import 'services/ai_agent_api.dart';
import 'services/automation_runs_api.dart';
import 'services/webhook_api.dart';
import 'services/audit_log_api.dart';
import 'services/parental_consent_api.dart';
import 'services/incentive_api.dart';
import 'services/crm_performance_api.dart';
import 'services/erp_api.dart';
import 'services/calling_api.dart';
import 'services/source_performance_api.dart';
import 'services/funnel_api.dart';
import 'services/agent_productivity_api.dart';
import 'services/sla_breach_api.dart';
import 'services/report_schedule_api.dart';
import 'services/saved_report_api.dart';
import 'services/security_api.dart';
import 'services/embed_api.dart';
import 'services/sso_api.dart';
import 'widgets/session_idle_guard.dart';
import 'services/whatsapp_broadcast_api.dart';
import 'services/whatsapp_template_api.dart';
import 'services/department_api.dart';
import 'services/designation_api.dart';
import 'services/compensation_api.dart';
import 'services/payroll_group_api.dart';
import 'services/payroll_run_api.dart';
import 'services/payslip_api.dart';
import 'services/fnf_api.dart';
import 'services/asset_api.dart';
import 'services/loans_api.dart';
import 'services/dpdp_api.dart';
import 'services/shift_api.dart';
import 'services/geocoding_api.dart';
import 'services/dashboard_api.dart';
import 'services/reports_api.dart';
import 'services/import_api.dart';
import 'services/fcm_service.dart';
import 'services/notification_api.dart';
import 'services/settings_api.dart';
import 'services/task_api.dart';
import 'services/tenant_brand_api.dart';
import 'services/upload_api.dart';
import 'services/user_api.dart';
import 'state/app_state.dart';
import 'state/integration_status_controller.dart';
import 'state/loading_controller.dart';
import 'state/notifications_controller.dart';
import 'state/tenant_brand_controller.dart';
import 'state/theme_controller.dart';
import 'widgets/cookie_banner.dart';
import 'widgets/loading_overlay.dart';

/// Top-level FCM background handler (runs in its OWN isolate). Deliberately does ONE
/// thing: a silent `call_sync_nudge` data message enqueues the native expedited sync
/// via the bg-bridge path plugin (the only channel that exists in this isolate).
/// Everything else stays a no-op: tap → deep-link is handled in the main isolate
/// (onMessageOpenedApp / getInitialMessage), and the durable record is the server-side
/// notifications row. Must be a top-level function annotated `@pragma('vm:entry-point')`.
@pragma('vm:entry-point')
Future<void> _fcmBackgroundHandler(RemoteMessage message) async {
  if (message.data['type'] == 'call_sync_nudge') {
    // Best-effort by contract: AnvatrixBgBridge never throws and self-gates off Android.
    await AnvatrixBgBridge.enqueueCallSync();
  }
}

/// App entry point (apptask Day-11). Loads runtime config from the bundled
/// `.env`, initialises Firebase (guarded), restores any saved session, THEN boots
/// the widget tree — so the first auth-redirect already knows whether the user is
/// signed in.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  cleanFacebookOauthUrl();

  await Env.load();

  // Firebase / FCM (Day 17). Guarded so a missing/incomplete config or an
  // unsupported platform NEVER blocks boot — the app just runs without push.
  try {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
    FirebaseMessaging.onBackgroundMessage(_fcmBackgroundHandler);
  } catch (_) {
    // Not configured (or unsupported platform) → app still boots; FCM no-ops.
  }

  final appState = AppState();
  await appState.init();
  // Load the saved cookie-banner choice before first paint (web-only banner).
  await CookiePrefsService.instance.init();

  // Restore the saved light/dark choice before first paint (defaults to light).
  final themeController = await ThemeController.load();

  // Crash/error reporting (Day 70). Sentry is OPT-IN per build: it only spins up
  // when a `--dart-define=SENTRY_DSN=...` is supplied (Env.sentryDsn). With no
  // DSN — every dev run and the whole test harness — we boot exactly as before,
  // Sentry never initialises, and the global error hooks below are never armed.
  void bootApp() =>
      runApp(AnvatrixApp(appState: appState, themeController: themeController));

  const dsn = Env.sentryDsn;
  if (dsn.isEmpty) {
    bootApp();
    return;
  }

  await Sentry.init(
    (options) {
      options.dsn = dsn;
      options.tracesSampleRate = 0.1;
      options.environment = kReleaseMode ? 'prod' : 'dev';
    },
    appRunner: () {
      // Only ACTIVE once Sentry is initialised — otherwise these would call into
      // an un-initialised Sentry. Chain (not replace) the framework's default
      // error presentation so red-screens / console logs still happen in debug.
      FlutterError.onError = (details) {
        Sentry.captureException(details.exception, stackTrace: details.stack);
        FlutterError.presentError(details);
      };
      // Uncaught async / platform errors that never reach a Flutter zone.
      PlatformDispatcher.instance.onError = (error, stack) {
        Sentry.captureException(error, stackTrace: stack);
        return true;
      };
      bootApp();
    },
  );
}

/// Root widget. Wires up the shared singletons via `provider`:
///   • [AppState]  — session + selection state (ChangeNotifier)
///   • [ApiClient] — the dio client with auth + 401→refresh interceptor
///   • [AuthApi]   — typed wrapper over the auth endpoints
///   • [FcmService]— push registration + notification-tap deep links (Day 17)
/// and builds the [GoRouter] against that same [AppState] so its redirect guard
/// reacts to login / logout.
class AnvatrixApp extends StatefulWidget {
  const AnvatrixApp({
    super.key,
    required this.appState,
    required this.themeController,
  });

  final AppState appState;
  final ThemeController themeController;

  @override
  State<AnvatrixApp> createState() => _AnvatrixAppState();
}

class _AnvatrixAppState extends State<AnvatrixApp> {
  late final GoRouter _router = createAppRouter(widget.appState);
  StreamSubscription<String>? _linkSub;
  StreamSubscription<String?>? _foreSub;
  FcmService? _fcmService;
  bool _fcmWired = false;
  bool _callSyncWired = false;
  bool _movementLifecycleWired = false;

  @override
  void dispose() {
    _linkSub?.cancel();
    _foreSub?.cancel();
    widget.appState.removeListener(_syncRealtime);
    widget.appState.removeListener(_syncFcmRegistration);
    RealtimeService.instance.stop();
    super.dispose();
  }

  /// Subscribe notification-tap deep links → router, ONCE, from a context BELOW
  /// the providers (so FcmService is resolvable). Also fires a warm-start
  /// registration for a restored session (which never hits the login path).
  void _wireFcm(BuildContext ctx) {
    if (_fcmWired) return;
    _fcmWired = true;
    final fcm = ctx.read<FcmService>();
    _fcmService = fcm;
    _linkSub = fcm.onDeepLink.listen(_routeOrStash);
    // Cold-start deep link (app terminated → notification tap): retrieve the launch
    // notification's route ONCE, before login. If already signed in (warm-start),
    // route straight there; if not, quarantine it so LoginPage can clear it before
    // applying the mandatory role home. No-op on web / when there's no
    // launch notification. registerAfterLogin's own getInitialMessage is guarded, so
    // this can't double-route.
    unawaited(_replayInitialDeepLink(fcm));
    // Day 59: a push arriving while the app is OPEN → bump the bell badge + show a toast
    // (firebase_messaging posts no OS tray notification in the foreground).
    final notifs = ctx.read<NotificationsController>();
    _foreSub = fcm.onForegroundMessage.listen((title) {
      notifs.refreshUnread();
      if (ctx.mounted) {
        AppSnack.info(
          ctx,
          title ?? 'Tap the bell to view it.',
          title: 'New notification',
        );
      }
    });
    // Re-arm push registration whenever the session is cleared (logout OR a failed
    // refresh), so the next login re-registers this device under the new bearer.
    widget.appState.onSessionCleared = fcm.resetForLogout;
    // Register on every auth true edge, not only LoginPage. This covers restored
    // sessions, self-serve signup auto-login, and any future auth flow.
    widget.appState.addListener(_syncFcmRegistration);
    _syncFcmRegistration();
    // Real-time SSE stream — follows the session. start()/stop() are idempotent and the token is
    // read fresh on each (re)connect, so one auth listener covers login, logout, and token refresh.
    widget.appState.addListener(_syncRealtime);
    _syncRealtime();
  }

  /// Route a notification-derived deep link only for an authenticated session.
  /// At the login wall, quarantine it until LoginPage clears it and opens the
  /// predictable Punch In / Organisation first screen.
  void _routeOrStash(String route) {
    if (route.isEmpty) return;
    if (widget.appState.isAuthenticated) {
      _router.go(route);
    } else {
      widget.appState.stashDeepLink(route);
    }
  }

  /// One-shot, at startup: route the launch notification for a restored session,
  /// or quarantine it while logged out.
  Future<void> _replayInitialDeepLink(FcmService fcm) async {
    final route = await fcm.initialDeepLink();
    if (route == null || !mounted) return;
    _routeOrStash(route);
  }

  /// Keep the app-wide realtime stream in lockstep with the session.
  void _syncRealtime() {
    if (widget.appState.isAuthenticated) {
      RealtimeService.instance.start(
        baseUrl: Env.apiBaseUrl,
        tokenProvider: () => widget.appState.accessToken,
      );
    } else {
      RealtimeService.instance.stop();
    }
  }

  /// Keep push registration in lockstep with auth. FcmService is idempotent, so
  /// repeated auth notifications are cheap while missed login paths are covered.
  void _syncFcmRegistration() {
    final fcm = _fcmService;
    if (fcm == null || !widget.appState.isAuthenticated) return;
    unawaited(fcm.registerAfterLogin());
  }

  /// Day-84 resume-sync: attach the foreground call-sync scheduler ONCE, from a context BELOW
  /// the providers (so it's resolvable). Idempotent + Android-only (the scheduler self-gates).
  void _wireCallSync(BuildContext ctx) {
    if (_callSyncWired) return;
    _callSyncWired = true;
    ctx.read<CallSyncScheduler>().attach();
  }

  void _wireMovementLifecycle(BuildContext ctx) {
    if (_movementLifecycleWired) return;
    _movementLifecycleWired = true;
    ctx.read<MovementLifecycleCoordinator>().attach();
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<AppState>.value(value: widget.appState),
        ChangeNotifierProvider<ThemeController>.value(
          value: widget.themeController,
        ),
        // App-wide blocking loader (branded overlay). `context.runLoading(...)`
        // wraps any user-awaited action; the overlay shows automatically.
        ChangeNotifierProvider<LoadingController>(
          create: (_) => LoadingController(),
        ),
        // D192 — offline write queue + connectivity. The queue is a plain service;
        // ApiClient enqueues offline-failed queueable mutations into it, and the
        // ConnectivityController drains it (replays via the authed dio) on reconnect.
        Provider<OfflineQueue>(create: (_) => OfflineQueue()),
        Provider<ApiClient>(
          create: (ctx) => ApiClient(
            ctx.read<AppState>(),
            offlineQueue: ctx.read<OfflineQueue>(),
          ),
        ),
        ChangeNotifierProvider<ConnectivityController>(
          create: (ctx) {
            final api = ctx.read<ApiClient>();
            final ctrl = ConnectivityController(
              queue: ctx.read<OfflineQueue>(),
              dio: api.dio,
            );
            api.onQueued = ctrl
                .onEnqueued; // bump the "N pending" chip when a write queues
            ctrl.start();
            return ctrl;
          },
          lazy: false, // start listening for connectivity immediately at boot
        ),
        Provider<AuthApi>(create: (ctx) => AuthApi(ctx.read<ApiClient>())),
        Provider<OnboardingApi>(
          create: (ctx) => OnboardingApi(ctx.read<ApiClient>()),
        ),
        Provider<CustomerApi>(
          create: (ctx) => CustomerApi(ctx.read<ApiClient>()),
        ),
        Provider<DocumentApi>(
          create: (ctx) => DocumentApi(ctx.read<ApiClient>()),
        ),
        Provider<TenantDocumentsApi>(
          create: (ctx) => TenantDocumentsApi(ctx.read<ApiClient>()),
        ),
        Provider<CallLogApi>(
          create: (ctx) => CallLogApi(ctx.read<ApiClient>()),
        ),
        Provider<CustomFieldApi>(
          create: (ctx) => CustomFieldApi(ctx.read<ApiClient>()),
        ),
        Provider<WhatsAppTemplateApi>(
          create: (ctx) => WhatsAppTemplateApi(ctx.read<ApiClient>()),
        ),
        Provider<WhatsAppConnectApi>(
          create: (ctx) => WhatsAppConnectApi(ctx.read<ApiClient>()),
        ),
        Provider<FacebookConnectApi>(
          create: (ctx) => FacebookConnectApi(ctx.read<ApiClient>()),
        ),
        Provider<SocialInboxApi>(
          create: (ctx) => SocialInboxApi(ctx.read<ApiClient>()),
        ),
        Provider<GoogleSheetsConnectApi>(
          create: (ctx) => GoogleSheetsConnectApi(ctx.read<ApiClient>()),
        ),
        Provider<LeadFormsApi>(
          create: (ctx) => LeadFormsApi(ctx.read<ApiClient>()),
        ),
        Provider<LeadWebhooksApi>(
          create: (ctx) => LeadWebhooksApi(ctx.read<ApiClient>()),
        ),
        ChangeNotifierProvider<IntegrationStatusController>(
          create: (ctx) => IntegrationStatusController(
            whatsAppApi: ctx.read<WhatsAppConnectApi>(),
            facebookApi: ctx.read<FacebookConnectApi>(),
            googleSheetsApi: ctx.read<GoogleSheetsConnectApi>(),
            leadFormsApi: ctx.read<LeadFormsApi>(),
            leadWebhooksApi: ctx.read<LeadWebhooksApi>(),
          ),
        ),
        Provider<AutomationApi>(
          create: (ctx) => AutomationApi(ctx.read<ApiClient>()),
        ), // Day 126
        Provider<AiAgentApi>(
          create: (ctx) => AiAgentApi(ctx.read<ApiClient>()),
        ), // 22-Aug-2026 — AI agents
        Provider<AutomationRunsApi>(
          create: (ctx) => AutomationRunsApi(ctx.read<ApiClient>()),
        ), // Day 129
        Provider<WebhookApi>(
          create: (ctx) => WebhookApi(ctx.read<ApiClient>()),
        ), // Day 131 — outbound webhooks
        Provider<AuditLogApi>(
          create: (ctx) => AuditLogApi(ctx.read<ApiClient>()),
        ), // Day 139 — audit log
        Provider<ParentalConsentApi>(
          create: (ctx) => ParentalConsentApi(ctx.read<ApiClient>()),
        ), // Day 143 — children's consent
        Provider<SourcePerformanceApi>(
          create: (ctx) => SourcePerformanceApi(ctx.read<ApiClient>()),
        ),
        Provider<IncentiveApi>(
          create: (ctx) => IncentiveApi(ctx.read<ApiClient>()),
        ), // 20-Dec-2026 — CRM incentive
        Provider<CrmPerformanceApi>(
          create: (ctx) => CrmPerformanceApi(ctx.read<ApiClient>()),
        ), // 21-Dec-2026 — leaderboard, daily report, per-CRM dashboard
        Provider<ErpApi>(
          create: (ctx) => ErpApi(ctx.read<ApiClient>()),
        ), // 23-Dec-2026 — showroom bills (the billing link)
        Provider<CallingApi>(
          create: (ctx) => CallingApi(ctx.read<ApiClient>()),
        ), // 23-Dec-2026 — CRM-Lite calling
        Provider<FunnelApi>(
          create: (ctx) => FunnelApi(ctx.read<ApiClient>()),
        ), // Day 171 — funnel report
        Provider<AgentProductivityApi>(
          create: (ctx) => AgentProductivityApi(ctx.read<ApiClient>()),
        ), // Day 172 — agent productivity report
        Provider<SlaBreachApi>(
          create: (ctx) => SlaBreachApi(ctx.read<ApiClient>()),
        ), // Day 174 — SLA breach report
        Provider<ReportScheduleApi>(
          create: (ctx) => ReportScheduleApi(ctx.read<ApiClient>()),
        ), // Day 177 — scheduled report email
        Provider<SavedReportApi>(
          create: (ctx) => SavedReportApi(ctx.read<ApiClient>()),
        ), // Day 176 — custom saved reports
        Provider<SecurityApi>(
          create: (ctx) => SecurityApi(ctx.read<ApiClient>()),
        ), // Day 183/184 — IP allowlist + session timeout
        Provider<EmbedApi>(
          create: (ctx) => EmbedApi(ctx.read<ApiClient>()),
        ), // Day 179 — embed dashboards
        Provider<SsoApi>(
          create: (ctx) => SsoApi(ctx.read<ApiClient>()),
        ), // Day 181 — SAML SSO
        Provider<WhatsAppBroadcastApi>(
          create: (ctx) => WhatsAppBroadcastApi(ctx.read<ApiClient>()),
        ),
        Provider<TaskApi>(create: (ctx) => TaskApi(ctx.read<ApiClient>())),
        Provider<CallSyncApi>(
          create: (ctx) => CallSyncApi(ctx.read<ApiClient>(), () {
            final user = ctx.read<AppState>().currentUser;
            if (user == null) return 'anonymous';
            return '${user.tenantId}:${user.id}';
          }, () => ctx.read<AppState>().accessToken),
        ),
        // Office-SIM-only call tracking: per-user-scoped local store of the agent's
        // chosen office SIM (authoritative; the backend keeps only a label + status).
        Provider<OfficeSimPref>(
          create: (ctx) => OfficeSimPref(() {
            final user = ctx.read<AppState>().currentUser;
            if (user == null) return 'anonymous';
            return '${user.tenantId}:${user.id}';
          }),
        ),
        Provider<ImportApi>(create: (ctx) => ImportApi(ctx.read<ApiClient>())),
        Provider<DashboardApi>(
          create: (ctx) => DashboardApi(ctx.read<ApiClient>()),
        ),
        Provider<ReportsApi>(
          create: (ctx) => ReportsApi(ctx.read<ApiClient>()),
        ), // HRMS Phase-4 Day-6 — HR reports

        Provider<BranchApi>(create: (ctx) => BranchApi(ctx.read<ApiClient>())),
        Provider<SyncHealthApi>(
          create: (ctx) => SyncHealthApi(ctx.read<ApiClient>()),
        ),
        Provider<EmailSuppressionApi>(
          create: (ctx) => EmailSuppressionApi(ctx.read<ApiClient>()),
        ),
        Provider<HolidayApi>(
          create: (ctx) => HolidayApi(ctx.read<ApiClient>()),
        ),
        Provider<DepartmentApi>(
          create: (ctx) => DepartmentApi(ctx.read<ApiClient>()),
        ),
        Provider<DesignationApi>(
          create: (ctx) => DesignationApi(ctx.read<ApiClient>()),
        ),
        Provider<CompensationApi>(
          create: (ctx) => CompensationApi(ctx.read<ApiClient>()),
        ), // Canonical effective-dated employee pay
        Provider<PayrollGroupApi>(
          create: (ctx) => PayrollGroupApi(ctx.read<ApiClient>()),
        ), // Phase 3 — payroll groups
        Provider<PayrollRunApi>(
          create: (ctx) => PayrollRunApi(ctx.read<ApiClient>()),
        ), // Phase 3 — payroll runs
        Provider<PayslipApi>(
          create: (ctx) => PayslipApi(ctx.read<ApiClient>()),
        ), // Phase 3 — payslips
        Provider<FnfApi>(
          create: (ctx) => FnfApi(ctx.read<ApiClient>()),
        ), // Phase 4 Day 8 — Full-&-Final settlements
        Provider<AssetApi>(
          create: (ctx) => AssetApi(ctx.read<ApiClient>()),
        ), // Company-defined inventory, custody and employee assets
        Provider<LoansApi>(
          create: (ctx) => LoansApi(ctx.read<ApiClient>()),
        ), // Phase 4 Day 7 — employee loans/advances
        Provider<ArrearsApi>(
          create: (ctx) => ArrearsApi(ctx.read<ApiClient>()),
        ), // Phase 4 Day 7 — employee arrears
        Provider<DpdpApi>(
          create: (ctx) => DpdpApi(ctx.read<ApiClient>()),
        ), // Day 141/146 — DPDP DSR + export
        Provider<ShiftApi>(create: (ctx) => ShiftApi(ctx.read<ApiClient>())),
        Provider<UserApi>(create: (ctx) => UserApi(ctx.read<ApiClient>())),
        Provider<AttendanceApi>(
          create: (ctx) => AttendanceApi(ctx.read<ApiClient>()),
        ),
        Provider<AttendancePermissionsApi>(
          create: (ctx) => AttendancePermissionsApi(ctx.read<ApiClient>()),
        ), // Phase 4 Day 1 — attendance permissions
        Provider<ConfigApi>(
          create: (ctx) => ConfigApi(ctx.read<ApiClient>()),
        ), // Phase 4 Day 2 — HR Policy config
        Provider<LeaveApi>(create: (ctx) => LeaveApi(ctx.read<ApiClient>())),
        Provider<MovementApi>(
          create: (ctx) => MovementApi(
            ctx.read<ApiClient>(),
            deviceInstallIdProvider: ctx.read<CallSyncApi>().deviceInstallId,
            deviceEnrollmentProvider: ctx
                .read<CallSyncApi>()
                .ensureMovementDeviceEnrollment,
            deviceEnrollmentInvalidator: ctx
                .read<CallSyncApi>()
                .invalidateMovementDeviceEnrollment,
            sessionScopeProvider: () {
              final appState = ctx.read<AppState>();
              final user = appState.currentUser;
              if (!appState.isAuthenticated || user == null) return null;
              return '${user.tenantId}:${user.id}';
            },
            pendingMovementStopLookupProvider:
                MovementTracker.pendingStopLookup,
          ),
        ),
        ChangeNotifierProvider<MovementLifecycleCoordinator>(
          create: (ctx) => MovementLifecycleCoordinator(
            ctx.read<MovementApi>(),
            ctx.read<AppState>(),
          ),
        ),
        Provider<LeaveTypeApi>(
          create: (ctx) => LeaveTypeApi(ctx.read<ApiClient>()),
        ), // Leave Policy — tenant leave-type CRUD (HR Config → Leave Types)
        Provider<LocationService>(create: (_) => const LocationService()),
        Provider<CallLogBridge>(create: (_) => const CallLogBridge()),
        Provider<GeocodingApi>(
          create: (ctx) => GeocodingApi(ctx.read<ApiClient>()),
        ),
        Provider<SettingsApi>(
          create: (ctx) => SettingsApi(ctx.read<ApiClient>()),
        ),
        Provider<TenantBrandApi>(
          create: (ctx) => TenantBrandApi(ctx.read<ApiClient>()),
        ), // Day 186 — white-label brand/domain
        // Per-tenant white-label (Day 186): fetches the brand color + logo after
        // auth so the MaterialApp re-themes + the topbar shows the tenant logo.
        // Self-manages via an AppState auth listener (like NotificationsController).
        ChangeNotifierProvider<TenantBrandController>(
          create: (ctx) => TenantBrandController(
            ctx.read<TenantBrandApi>(),
            ctx.read<AppState>(),
          ),
        ),
        Provider<UploadApi>(create: (ctx) => UploadApi(ctx.read<ApiClient>())),
        Provider<BillingApi>(
          create: (ctx) => BillingApi(ctx.read<ApiClient>()),
        ),
        Provider<NotificationApi>(
          create: (ctx) => NotificationApi(ctx.read<ApiClient>()),
        ),
        // Live unread-count + panel state. Self-manages start/stop via an AppState
        // auth listener in its ctor (no _wireFcm edit; doesn't touch onSessionCleared).
        ChangeNotifierProvider<NotificationsController>(
          create: (ctx) => NotificationsController(
            ctx.read<NotificationApi>(),
            ctx.read<AppState>(),
          ),
        ),
        Provider<FcmService>(
          create: (ctx) => FcmService(ctx.read<ApiClient>()),
          dispose: (_, service) => service.dispose(),
        ),
        // Day-84 resume-sync: auto-syncs the call log on app foreground (Android-only,
        // best-effort). Wired via _wireCallSync below; disposed = lifecycle observer removed.
        Provider<CallSyncScheduler>(
          create: (ctx) => CallSyncScheduler(
            ctx.read<CallSyncApi>(),
            ctx.read<CallLogBridge>(),
            ctx.read<AppState>(),
            ctx.read<SettingsApi>(),
            ctx.read<OfficeSimPref>(),
          ),
          dispose: (_, scheduler) => scheduler.dispose(),
        ),
      ],
      child: Builder(
        builder: (ctx) {
          _wireFcm(ctx);
          _wireCallSync(ctx);
          _wireMovementLifecycle(ctx);
          // White-label (Day 186): a tenant's brand color re-tints the seed +
          // scheme at load. Null (default / un-branded / logged-out) keeps the
          // Anvatrix indigo, so the app is identical to before when unset.
          final brandPrimary = ctx.watch<TenantBrandController>().brandPrimary;
          return MaterialApp.router(
            title: 'Anvatrix AI CRM',
            // ALL snackbars route through this one root messenger → always on the top
            // layer, above drawers / side-sheets / dialogs (see core/snackbars.dart).
            scaffoldMessengerKey: rootMessengerKey,
            debugShowCheckedModeBanner: false,
            theme: buildLightTheme(brandPrimary: brandPrimary),
            darkTheme: buildDarkTheme(brandPrimary: brandPrimary),
            themeMode: ctx.watch<ThemeController>().mode,
            routerConfig: _router,
            // Branded loading overlay above every route / dialog / sheet, plus the
            // web-only strictly-necessary cookie notice (a no-op on native / once
            // dismissed) layered above the route tree.
            builder: (context, child) {
              // Global RESPONSIVE TEXT: scale every text down a touch on phones
              // (so 24px headers etc. don't read oversized on a 360px screen) and
              // keep desktop at 1.0. Composed with the user's accessibility
              // text-scale so we never override their preference, only nudge the
              // baseline by screen width. Clamped so it can never get extreme.
              final mq = MediaQuery.of(context);
              final widthScale = (mq.size.width / 400).clamp(0.88, 1.0);
              final userScale = mq.textScaler.scale(
                1.0,
              ); // 1.0 unless they bumped it
              final scaled = (widthScale * userScale).clamp(0.82, 1.6);
              return MediaQuery(
                data: mq.copyWith(textScaler: TextScaler.linear(scaled)),
                child: ResponsiveBreakpoints.builder(
                  breakpoints: const [
                    Breakpoint(start: 0, end: 480, name: MOBILE),
                    Breakpoint(start: 481, end: 900, name: TABLET),
                    Breakpoint(start: 901, end: 1440, name: DESKTOP),
                    Breakpoint(start: 1441, end: double.infinity, name: '4K'),
                  ],
                  child: LoadingOverlay(
                    child: Stack(
                      children: [
                        // Day 184 — idle-logout watcher wraps the route tree (disarmed unless the tenant
                        // set a session timeout). Catches pointer activity without consuming it.
                        SessionIdleGuard(
                          child: child ?? const SizedBox.shrink(),
                        ),
                        const CookieBanner(),
                      ],
                    ),
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}
