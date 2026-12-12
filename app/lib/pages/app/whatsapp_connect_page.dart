import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:provider/provider.dart';

import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../services/whatsapp_connect_api.dart';
import '../../services/whatsapp_embedded_signup.dart';
import '../../state/integration_status_controller.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_confirm.dart';
import '../../widgets/app_copy_field.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/app_navigation_visual.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/app_text_field.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/form_section.dart';
import '../../widgets/page_header.dart';
import 'app_shell.dart';

typedef WhatsAppSignupLauncher =
    Future<WhatsAppEmbeddedSignupResult?> Function({
      required String appId,
      required String configId,
      required String graphApiVersion,
    });

typedef WhatsAppSignupCanceller = bool Function();

enum _ConnectPhase { idle, waitingForMeta, finalizing }

/// The page header block that carries the page-level body gutter
/// (`context.workforceHeaderPadding`). Tests read the inset through this key.
const Key whatsappConnectHeaderKey = ValueKey<String>(
  'whatsapp-connect-header',
);

/// The header's own content box inside that inset. Keyed so a test can measure
/// the RENDERED gap between the title and the first section, which the header's
/// bottom pad now owns.
const Key whatsappConnectHeaderContentKey = ValueKey<String>(
  'whatsapp-connect-header-content',
);

/// Everything under that header — the three setup sections — at the SAME gutter
/// (`context.workforceBodyPadding`). The header already spent the body's top pad
/// and the section gap below itself, so this block opens flush at 0.
const Key whatsappConnectBodyKey = ValueKey<String>('whatsapp-connect-body');

/// The reading-width cap the two blocks share. It sits INSIDE each keyed block,
/// exactly where the page's own cap used to sit relative to its content, so the
/// keyed gutters still span the window and a rendered-edge assertion can see
/// whether an ancestor is adding a second inset.
const double _contentMaxWidth = 1080;

/// Self-serve WhatsApp Cloud API onboarding via Meta Embedded Signup.
///
/// The client starts from this CRM page, completes Meta's popup, and the backend
/// exchanges the returned code, subscribes the WABA webhook, registers the phone,
/// and stores the tenant token encrypted.
///
/// Page gutter: the shared W4/W5 body contract (`D-401`) —
/// `context.workforceHeaderPadding` on the header block and
/// `context.workforceBodyPadding` on the body, so the page title and the cards
/// beneath it sit on ONE inset: 28 across / 24 down at gap 16 from 600px up, and
/// 16 across / 16 down at gap 12 on a phone. Figma Connections › WhatsApp Cloud
/// API Desktop `524:4106` / DARK `524:4290`.
///
/// THERE IS NO TABLET OR MOBILE FRAME for this route — `frame-bands.json` lists
/// only the `d1280` desktop frame and its dark twin. The mobile row of the
/// contract is therefore the house convention, not a frame measurement: the app
/// really does render this route on a phone inside the nav shell, and every
/// other adopted screen spends 16 there, so this one does too rather than
/// inventing a different number.
///
/// Banded by `anvBandFor` (edges 600 and 1024), NOT by `Responsive` (edge 900)
/// and not by the local 980 the two-column layout switches on. The page used to
/// spend one flat inset on all four edges of its scroll view, chosen by that
/// same 980 comparison against the SHELL'S content width — so a 1024px window
/// (content 952 behind the 72px rail) took the narrow number and a 1000px window
/// took it too. Only the 599 → 600 edge moves the gutter now. The 980 switch
/// still chooses one column versus two, which is a layout decision, not a
/// gutter.
class WhatsAppConnectPage extends StatefulWidget {
  const WhatsAppConnectPage({
    super.key,
    this.signupLauncher,
    this.signupCanceller,
  });

  final WhatsAppSignupLauncher? signupLauncher;
  final WhatsAppSignupCanceller? signupCanceller;

  @override
  State<WhatsAppConnectPage> createState() => _WhatsAppConnectPageState();
}

class _WhatsAppConnectPageState extends State<WhatsAppConnectPage> {
  bool _loading = true;
  _ConnectPhase _connectPhase = _ConnectPhase.idle;
  bool _disconnecting = false;
  int _connectRunId = 0;
  WaConnection? _conn;
  Object? _error;
  String? _connectOutcome;
  bool _connectOutcomeIsError = false;
  // Owner ask 22-Aug-2026 — live Meta facts for the connected number (number status,
  // quality, webhook target). Data-only: a Meta failure renders as a check row, never a spinner.
  WaConnectionHealth? _health;
  bool _healthLoading = false;

  bool get _connecting => _connectPhase != _ConnectPhase.idle;

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  @override
  void dispose() {
    if (_connectPhase == _ConnectPhase.waitingForMeta) {
      (widget.signupCanceller ?? cancelWhatsAppEmbeddedSignup)();
    }
    super.dispose();
  }

  Future<void> _fetch() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final conn = await context.read<WhatsAppConnectApi>().get();
      if (!mounted) return;
      setState(() {
        _conn = conn;
        _loading = false;
      });
      if (conn.connected) unawaited(_refreshHealth());
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e;
      });
    }
  }

  Future<void> _refreshHealth() async {
    if (_healthLoading) return;
    setState(() => _healthLoading = true);
    WaConnectionHealth? health;
    try {
      health = await context.read<WhatsAppConnectApi>().health();
    } catch (e) {
      health = WaConnectionHealth(
        ok: false,
        error: 'health_unavailable',
        detail: _apiErrorDetail(e, 'Could not reach the CRM.'),
      );
    }
    if (!mounted) return;
    setState(() {
      _health = health;
      _healthLoading = false;
    });
  }

  /// Pulls the backend's human `detail` out of a Dio error; falls back to [fallback].
  static String _apiErrorDetail(Object e, String fallback) {
    if (e is DioException) {
      final data = e.response?.data;
      if (data is Map) {
        final detail = data['detail'];
        if (detail is String && detail.trim().isNotEmpty) return detail.trim();
        final error = data['error'];
        if (error == 'invalid_body')
          return 'Check the IDs and token and try again.';
        if (error == 'not_migrated') {
          return 'WhatsApp setup is not enabled on the server yet.';
        }
        if (error == 'encryption_not_configured') {
          return 'Secure credential storage is not configured on the server.';
        }
      }
    }
    return fallback;
  }

  /// Owner ask 22-Aug-2026 — a client that already runs WhatsApp Cloud API on their own Meta
  /// app connects that number here: verify the pasted IDs + token live, then save and let the
  /// backend point the number's webhooks at this CRM with the client's own token.
  Future<void> _connectOwnCloudApi() async {
    if (_connecting) return;
    final conn = _conn;
    if (conn == null) return;
    if (conn.notMigrated) {
      AppSnack.warning(
        context,
        'WhatsApp setup is not enabled on the server yet.',
      );
      return;
    }
    final api = context.read<WhatsAppConnectApi>();
    final result = await showAppFormDialog<WaConnection>(
      context,
      dismissible: false,
      child: _OwnCloudApiDialog(api: api, webhookUrl: conn.webhookUrl),
    );
    if (!mounted || result == null) return;
    setState(() {
      _conn = result;
      _connectOutcome = null;
      _connectOutcomeIsError = false;
    });
    final setup = result.webhookSetup;
    if (setup != null && setup.attempted && !setup.overridden) {
      AppSnack.warning(
        context,
        'Connected. Webhooks still need the CRM URL in your Meta app — see below.',
        title: 'Webhook setup pending',
      );
    } else {
      AppSnack.success(
        context,
        'Your Cloud API number is connected.',
        title: 'Connected',
      );
    }
    context.read<IntegrationStatusController?>()?.refresh();
    unawaited(_refreshHealth());
  }

  Future<void> _enterTwoStepPin() async {
    final api = context.read<WhatsAppConnectApi>();
    final result = await showAppFormDialog<WaConnection>(
      context,
      child: _TwoStepPinDialog(api: api),
    );
    if (!mounted || result == null) return;
    setState(() => _conn = result);
    AppSnack.success(
      context,
      'Phone registration is complete.',
      title: 'Registered',
    );
    context.read<IntegrationStatusController?>()?.refresh();
    unawaited(_refreshHealth());
  }

  bool _canLaunchEmbeddedSignup(WaConnection? conn) {
    return conn?.embeddedSignupConfigured == true && conn?.notMigrated != true;
  }

  String _connectButtonLabel(bool connected) {
    if (_connectPhase == _ConnectPhase.waitingForMeta) {
      return 'Waiting for Meta...';
    }
    if (_connectPhase == _ConnectPhase.finalizing) {
      return 'Finalizing connection...';
    }
    if (connected) return 'Reconnect WhatsApp';
    return 'Connect WhatsApp';
  }

  Future<void> _handleConnectPressed() async {
    await _connectWithEmbeddedSignup();
  }

  String _setupStatusText(WaConnection? conn) {
    final connected = conn?.connected == true;
    final blocked =
        conn?.notMigrated == true || conn?.embeddedSignupConfigured != true;
    if (connected && conn?.pinRequired == true) {
      return 'Connected. Enter the number’s two-step PIN to finish registration.';
    }
    if (connected && conn?.webhookNeedsManualSetup == true) {
      return 'Connected. Point your Meta app’s webhook at the CRM URL below to receive messages.';
    }
    if (connected) return 'WhatsApp credentials are saved for this workspace.';
    if (blocked) {
      return 'Self-serve WhatsApp setup is waiting for server configuration.';
    }
    return 'Ready to connect a WhatsApp Business number.';
  }

  Future<void> _connectWithEmbeddedSignup() async {
    if (_connecting) return;
    final conn = _conn;
    if (conn == null) return;
    if (conn.notMigrated) {
      AppSnack.warning(
        context,
        "WhatsApp setup is not enabled on the server yet.",
      );
      return;
    }
    if (!conn.embeddedSignupConfigured ||
        conn.embeddedSignupAppId == null ||
        conn.embeddedSignupConfigId == null) {
      AppSnack.warning(
        context,
        'WhatsApp self-serve setup is not configured yet.',
      );
      return;
    }

    final runId = ++_connectRunId;
    setState(() {
      _connectPhase = _ConnectPhase.waitingForMeta;
      _connectOutcome =
          'Meta is open in a separate window. Complete the steps there, or cancel this wait.';
      _connectOutcomeIsError = false;
    });
    WhatsAppEmbeddedSignupResult? result;
    try {
      final launcher = widget.signupLauncher ?? launchWhatsAppEmbeddedSignup;
      result = await launcher(
        appId: conn.embeddedSignupAppId!,
        configId: conn.embeddedSignupConfigId!,
        graphApiVersion: conn.graphApiVersion,
      );
    } catch (e) {
      if (!mounted || runId != _connectRunId) return;
      final message = _embeddedSignupErrMsg(e);
      setState(() {
        _connectPhase = _ConnectPhase.idle;
        _connectOutcome = message;
        _connectOutcomeIsError = true;
      });
      AppSnack.error(context, message);
      return;
    }

    if (!mounted || runId != _connectRunId) return;
    if (result == null) {
      setState(() {
        _connectPhase = _ConnectPhase.idle;
        _connectOutcome =
            'Meta setup was cancelled. The CRM did not save connection credentials.';
        _connectOutcomeIsError = false;
      });
      AppSnack.warning(context, 'WhatsApp connection was cancelled.');
      return;
    }

    setState(() {
      _connectPhase = _ConnectPhase.finalizing;
      _connectOutcome =
          'Meta returned the WhatsApp account. The CRM is verifying the webhook and phone registration.';
      _connectOutcomeIsError = false;
    });
    try {
      final saved = await context
          .read<WhatsAppConnectApi>()
          .completeEmbeddedSignup(
            code: result.code,
            phoneNumberId: result.phoneNumberId,
            wabaId: result.wabaId,
            businessId: result.businessId,
            redirectUri: result.redirectUri,
          );
      if (!mounted || runId != _connectRunId) return;
      _applyConnected(saved, reconciled: false);
    } on DioException catch (e) {
      if (!mounted || runId != _connectRunId) return;
      final reconciled = await _reconcileCompletedAttempt(result, runId);
      if (!mounted || runId != _connectRunId) return;
      if (reconciled != null) {
        _applyConnected(reconciled, reconciled: true);
        return;
      }
      final message = _errMsg(e);
      setState(() {
        _connectPhase = _ConnectPhase.idle;
        _connectOutcome = message;
        _connectOutcomeIsError = true;
      });
      AppSnack.error(context, message);
    } catch (e) {
      if (!mounted || runId != _connectRunId) return;
      final message = _embeddedSignupErrMsg(e);
      setState(() {
        _connectPhase = _ConnectPhase.idle;
        _connectOutcome = message;
        _connectOutcomeIsError = true;
      });
      AppSnack.error(context, message);
    }
  }

  Future<WaConnection?> _reconcileCompletedAttempt(
    WhatsAppEmbeddedSignupResult result,
    int runId,
  ) async {
    try {
      final current = await context.read<WhatsAppConnectApi>().get();
      if (!mounted || runId != _connectRunId) return null;
      final sameAssets =
          current.phoneNumberId == result.phoneNumberId &&
          current.wabaId == result.wabaId;
      return current.connected && sameAssets ? current : null;
    } catch (_) {
      return null;
    }
  }

  void _applyConnected(WaConnection saved, {required bool reconciled}) {
    final completion = saved.embeddedSignupCompletion;
    final checksVerified = completion?.allSuccessful == true;
    final outcome = reconciled
        ? 'The confirmation response was delayed, but the CRM verified that these WhatsApp credentials were saved.'
        : checksVerified
        ? 'Connected. Meta confirmed the business subscription, webhook callback, and phone registration.'
        : 'WhatsApp credentials were saved. Live Meta checks were not included in this response.';
    setState(() {
      _conn = saved;
      _connectPhase = _ConnectPhase.idle;
      _connectOutcome = outcome;
      _connectOutcomeIsError = false;
    });
    AppSnack.success(context, outcome, title: 'Connected');
    context.read<IntegrationStatusController?>()?.refresh(silent: true);
  }

  void _cancelConnectWait() {
    if (_connectPhase != _ConnectPhase.waitingForMeta) return;
    final canceller = widget.signupCanceller ?? cancelWhatsAppEmbeddedSignup;
    canceller();
    _connectRunId++;
    setState(() {
      _connectPhase = _ConnectPhase.idle;
      _connectOutcome =
          'Stopped waiting for Meta. The CRM did not save connection credentials.';
      _connectOutcomeIsError = false;
    });
    AppSnack.info(
      context,
      'Meta setup was cancelled. You can connect again when ready.',
    );
  }

  Future<void> _disconnect() async {
    if (_disconnecting) return;
    final confirmation = await showAppConfirm(
      context,
      title: 'Disconnect WhatsApp?',
      message:
          'The CRM will stop sending and receiving WhatsApp messages until it is connected again.',
      confirmLabel: 'Disconnect',
      cancelLabel: 'Keep connected',
      danger: true,
      icon: Icons.link_off_rounded,
    );
    if (!confirmation.confirmed || !mounted) return;

    setState(() => _disconnecting = true);
    try {
      final conn = await context.read<WhatsAppConnectApi>().disconnect();
      if (!mounted) return;
      setState(() {
        _conn = conn;
        _disconnecting = false;
        _connectOutcome = null;
        _connectOutcomeIsError = false;
      });
      AppSnack.success(context, 'WhatsApp disconnected.');
      context.read<IntegrationStatusController?>()?.refresh(silent: true);
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _disconnecting = false);
      AppSnack.error(context, _errMsg(e));
    } catch (_) {
      if (!mounted) return;
      setState(() => _disconnecting = false);
      AppSnack.error(context, 'Could not disconnect WhatsApp.');
    }
  }

  String _errMsg(DioException e) {
    if (e.response?.statusCode == 403) {
      return 'Only an admin can change the WhatsApp connection.';
    }
    final data = e.response?.data;
    final code = data is Map ? data['error']?.toString() : null;
    final detail = data is Map ? data['detail']?.toString() : null;
    final stage = data is Map ? data['stage']?.toString() : null;
    final errorId = data is Map ? data['error_id']?.toString() : null;
    final ref = errorId == null || errorId.isEmpty
        ? ''
        : ' Reference: $errorId.';
    if (e.type == DioExceptionType.receiveTimeout ||
        e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.connectionError) {
      return 'The CRM could not confirm the final Meta setup. No matching saved connection was found; check your network and try again.';
    }
    return switch (code) {
      'embedded_signup_not_configured' =>
        'WhatsApp self-serve setup is not configured on the server.',
      'embedded_signup_setup_failed' =>
        detail == null || detail.isEmpty
            ? 'Meta could not complete the WhatsApp setup${stage == null ? '' : ' at ${stage.replaceAll('_', ' ')}'}.$ref'
            : '$detail$ref',
      'encryption_not_configured' =>
        "The server is not set up to store secrets yet.",
      'not_migrated' => "WhatsApp setup is not enabled on the server yet.",
      _ => 'Could not save the WhatsApp connection.',
    };
  }

  String _embeddedSignupErrMsg(Object e) {
    final raw = e.toString().toLowerCase();
    if (raw.contains('popup_not_opened')) {
      return 'Meta popup did not open. Allow popups for crm.anvatrix.org, confirm crm.anvatrix.org is in Meta allowed domains, then try again.';
    }
    if (raw.contains('facebook_sdk_not_ready')) {
      return 'Facebook login is still preparing. Wait a few seconds, then click Connect WhatsApp again.';
    }
    if (raw.contains('facebook_sdk_load_failed') ||
        raw.contains('facebook_sdk_timeout')) {
      return 'Facebook SDK did not load. Check browser extensions/network, then try again.';
    }
    if (raw.contains('missing_code')) {
      return 'Meta returned the WhatsApp account but not the login approval. Close the Meta window and connect again.';
    }
    if (raw.contains('incomplete')) {
      return 'Meta finished without returning all WhatsApp IDs. Please try the signup again.';
    }
    if (raw.contains('waba_only')) {
      return 'Meta created or selected the business account, but no WhatsApp phone number was returned. Add or select a phone number in Meta, then connect again.';
    }
    if (raw.contains('missing_session_data')) {
      return 'Meta returned the login approval but not the WhatsApp account details. Close the Meta window and connect again.';
    }
    if (raw.contains('missing_phone_number_id')) {
      return 'Meta did not return a WhatsApp phone number. Add or select the number in Meta, then connect again.';
    }
    if (raw.contains('missing_waba_id')) {
      return 'Meta did not return the WhatsApp Business Account. Please connect again.';
    }
    if (raw.contains('timeout')) {
      return 'Meta did not finish the WhatsApp signup in time. Please try again.';
    }
    return 'Could not finish WhatsApp setup.';
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'whatsapp-connect',
      child: LayoutBuilder(
        builder: (context, constraints) {
          // Still the layout switch — one column or two — and deliberately NOT
          // the gutter any more. It measures the shell's content width, which is
          // the window minus the 72px rail on desktop.
          final compact = constraints.maxWidth < 980;
          return SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            // The gutter moved onto the two keyed blocks below, so the inset
            // rides inside the scrollable and ONE widget owns each half of it.
            padding: EdgeInsets.zero,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  key: whatsappConnectHeaderKey,
                  padding: context.workforceHeaderPadding,
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxWidth: _contentMaxWidth,
                      ),
                      // The header used to sit inside the capped stretch Column
                      // below, which handed it the cap's full width. Without
                      // this the bare title Wrap would shrink-wrap and centre.
                      child: SizedBox(
                        key: whatsappConnectHeaderContentKey,
                        width: double.infinity,
                        child: _pageHeader(),
                      ),
                    ),
                  ),
                ),
                // No spacer here: the header's bottom pad is the contract's
                // section gap (16 from 600px up, 12 on a phone), where a flat 24
                // used to sit between the title and the first section.
                Padding(
                  key: whatsappConnectBodyKey,
                  padding: context.workforceBodyPadding,
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxWidth: _contentMaxWidth,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_loading)
                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 80),
                              child: BrandLoadingView(
                                message: 'Loading your WhatsApp connection...',
                              ),
                            )
                          else if (_error != null)
                            _errorBox()
                          else if (compact)
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: _sections(),
                            )
                          else
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      _setupSection(),
                                      const SizedBox(height: AppSpacing.lg),
                                      _connectionSection(),
                                    ],
                                  ),
                                ),
                                // Column-to-column gap inside the body, not a
                                // page gutter — left as it was.
                                const SizedBox(width: AppSpacing.xl),
                                SizedBox(
                                  width: 360,
                                  child: _readinessSection(),
                                ),
                              ],
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _pageHeader() {
    final colors = context.colors;
    final connected = _conn?.connected == true;
    return PageHeaderRow(
      showPageVisual: false,
      title: Wrap(
        spacing: AppSpacing.sm,
        runSpacing: AppSpacing.sm,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          const AppNavIconBadge(size: 34, iconSize: 18),
          Text(
            'Connect WhatsApp',
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: context.pageTitleSize,
              fontWeight: FontWeight.w800,
            ),
          ),
          if (connected)
            const AppChip(label: 'Connected', variant: AppChipVariant.success),
        ],
      ),
    );
  }

  List<Widget> _sections() => [
    _setupSection(),
    const SizedBox(height: AppSpacing.lg),
    _connectionSection(),
    const SizedBox(height: AppSpacing.lg),
    _readinessSection(),
  ];

  Widget _errorBox() => AppErrorState(
    icon: Icons.cloud_off_outlined,
    title: 'Could not load your WhatsApp connection',
    message: 'Please check your connection and try again.',
    onRetry: _fetch,
    scrollable: false,
  );

  Widget _setupSection() {
    final conn = _conn;
    final connected = conn?.connected == true;
    final ready = _canLaunchEmbeddedSignup(conn);
    return FormSection(
      title: 'Self-serve setup',
      subtitle: connected ? 'Connected' : 'Meta Embedded Signup',
      icon: Icons.rocket_launch_outlined,
      children: [
        _statusBanner(),
        const SizedBox(height: AppSpacing.lg),
        AppButton(
          label: _connectButtonLabel(connected),
          iconWidget: const FaIcon(FontAwesomeIcons.whatsapp, size: 18),
          fullWidth: true,
          loading: _connecting,
          onPressed: ready ? _handleConnectPressed : null,
        ),
        if (_connectOutcome != null) ...[
          const SizedBox(height: AppSpacing.md),
          _notice(
            _connectOutcomeIsError
                ? Icons.error_outline_rounded
                : _connectPhase == _ConnectPhase.finalizing
                ? Icons.sync_rounded
                : _connectPhase == _ConnectPhase.waitingForMeta
                ? Icons.open_in_new_rounded
                : Icons.info_outline_rounded,
            _connectOutcomeIsError ? AppColors.error : AppColors.primary,
            _connectOutcome!,
          ),
        ],
        if (_connectPhase == _ConnectPhase.waitingForMeta) ...[
          const SizedBox(height: AppSpacing.md),
          AppButton(
            label: 'Cancel wait',
            icon: Icons.close_rounded,
            variant: AppButtonVariant.secondary,
            fullWidth: true,
            onPressed: _cancelConnectWait,
          ),
        ],
        if (connected && conn?.pinRequired == true) ...[
          const SizedBox(height: AppSpacing.md),
          _notice(
            Icons.pin_outlined,
            AppColors.warning,
            'This number already had two-step verification. Enter its 6-digit PIN so Meta can '
            'register it for the CRM; without it messages cannot be sent.',
          ),
          const SizedBox(height: AppSpacing.sm),
          AppButton(
            key: const ValueKey('whatsapp-register-pin-button'),
            label: 'Enter two-step PIN',
            icon: Icons.pin_outlined,
            fullWidth: true,
            onPressed: _connecting ? null : _enterTwoStepPin,
          ),
        ],
        if (connected && conn?.webhookNeedsManualSetup == true) ...[
          const SizedBox(height: AppSpacing.md),
          _notice(
            Icons.webhook_outlined,
            AppColors.warning,
            'Meta did not accept the automatic webhook setup. In your Meta app → WhatsApp → '
            'Configuration, set the Callback URL to the Webhook URL shown under Connection details '
            'and the Verify token to the one you entered, then subscribe to the “messages” field.',
          ),
        ],
        if (!connected) ...[
          const SizedBox(height: AppSpacing.md),
          _notice(
            Icons.cloud_done_outlined,
            AppColors.primary,
            'Already running WhatsApp Cloud API on your own Meta app? Connect that number with '
            'its Phone number ID, WABA ID, and a permanent System User token — the CRM verifies '
            'it with Meta before saving.',
          ),
          const SizedBox(height: AppSpacing.sm),
          AppButton(
            key: const ValueKey('whatsapp-own-cloud-api-button'),
            label: 'Connect existing Cloud API number',
            icon: Icons.cloud_done_outlined,
            variant: AppButtonVariant.secondary,
            fullWidth: true,
            onPressed: (conn?.notMigrated == true || _connecting)
                ? null
                : _connectOwnCloudApi,
          ),
        ],
        if (connected) ...[
          const SizedBox(height: AppSpacing.md),
          AppButton(
            label: _disconnecting ? 'Disconnecting...' : 'Disconnect',
            icon: Icons.link_off_rounded,
            variant: AppButtonVariant.secondary,
            fullWidth: true,
            loading: _disconnecting,
            onPressed: _connecting ? null : _disconnect,
          ),
        ],
      ],
    );
  }

  Widget _connectionSection() {
    final conn = _conn;
    final hasDetails = conn?.phoneNumberId != null || conn?.wabaId != null;
    return FormSection(
      title: 'Connection details',
      subtitle: 'Stored securely',
      icon: Icons.verified_user_outlined,
      children: [
        if (!hasDetails)
          _notice(
            Icons.info_outline_rounded,
            AppColors.primary,
            'No WhatsApp account is connected yet.',
          )
        else ...[
          if (_health?.verification != null) ...[
            _factRow(
              'Number',
              _health!.verification!.phone.displayPhoneNumber ?? '—',
            ),
            _factRow(
              'Verified name',
              _health!.verification!.phone.verifiedName ?? '—',
            ),
            _factRow(
              'Connection',
              conn?.isOwnCloudApi == true
                  ? 'Own Cloud API app'
                  : 'Meta Embedded Signup',
            ),
            const SizedBox(height: AppSpacing.md),
          ],
          if (conn?.phoneNumberId != null)
            AppCopyField(label: 'Phone number ID', value: conn!.phoneNumberId!),
          if (conn?.phoneNumberId != null && conn?.wabaId != null)
            const SizedBox(height: AppSpacing.md),
          if (conn?.wabaId != null)
            AppCopyField(label: 'WABA ID', value: conn!.wabaId!),
          if (conn?.webhookUrl != null) ...[
            const SizedBox(height: AppSpacing.md),
            AppCopyField(label: 'Webhook URL', value: conn!.webhookUrl!),
          ],
        ],
      ],
    );
  }

  Widget _readinessSection() {
    final conn = _conn;
    final completion = conn?.embeddedSignupCompletion;
    return FormSection(
      title: 'Readiness',
      subtitle: 'Setup checks',
      icon: Icons.fact_check_outlined,
      children: [
        _checkRow(
          'Meta app',
          conn?.embeddedSignupConfigured == true,
          conn?.embeddedSignupConfigured == true
              ? 'Configured'
              : 'Needs server env',
        ),
        _checkRow(
          'Browser signup',
          conn?.embeddedSignupConfigured == true,
          conn?.embeddedSignupConfigured == true ? 'On open' : 'Unavailable',
        ),
        _checkRow(
          'Encrypted storage',
          conn?.notMigrated != true,
          conn?.notMigrated == true ? 'Migration needed' : 'Available',
        ),
        _checkRow(
          'Business token',
          conn?.accessTokenSet == true,
          conn?.accessTokenSet == true ? 'Saved' : 'Pending',
        ),
        _checkRow(
          'Webhook credentials',
          conn?.webhookConfigured == true,
          conn?.webhookConfigured == true ? 'Saved' : 'Pending',
        ),
        if (conn?.connected == true) ...[
          _checkRow(
            'Number registration',
            conn?.pinRequired != true,
            conn?.pinRequired == true ? 'PIN needed' : 'Registered',
          ),
          ..._liveHealthRows(),
        ],
        if (completion != null) ...[
          _checkRow(
            'Message events',
            completion.subscribed,
            completion.subscribed ? 'Confirmed' : 'Not confirmed',
          ),
          _checkRow(
            'Webhook callback',
            completion.webhookOverridden,
            completion.webhookOverridden ? 'Confirmed' : 'Not confirmed',
          ),
          _checkRow(
            'Phone registration',
            completion.registered,
            completion.registered ? 'Confirmed' : 'Not confirmed',
          ),
        ],
      ],
    );
  }

  /// Live Meta facts as readiness rows. Loading shows a neutral "Checking" chip; a Meta
  /// failure shows what failed + a re-check — never a hanging spinner, never a false green.
  List<Widget> _liveHealthRows() {
    final health = _health;
    final colors = context.colors;
    if (_healthLoading && health == null) {
      return [
        _checkRow('Number status', false, 'Checking'),
        _checkRow('Webhook delivery', false, 'Checking'),
      ];
    }
    if (health == null) return const [];
    final verification = health.verification;
    final rows = <Widget>[];
    if (!health.ok || verification == null) {
      rows.add(_checkRow('Meta check', false, 'Unavailable'));
      rows.add(
        _notice(
          Icons.error_outline_rounded,
          AppColors.warning,
          health.detail ?? 'Meta could not be reached for this number.',
        ),
      );
    } else {
      final phone = verification.phone;
      rows.add(
        _checkRow(
          'Number status',
          phone.connected,
          phone.status == null
              ? 'Unknown'
              : phone.connected
              ? 'Connected'
              : phone.status!,
        ),
      );
      final quality = (phone.qualityRating ?? '').toUpperCase();
      rows.add(
        _checkRow(
          'Quality rating',
          quality == 'GREEN',
          quality.isEmpty || quality == 'NA' ? 'Not rated' : quality,
        ),
      );
      rows.add(
        _checkRow(
          'Webhook delivery',
          verification.pointsToCrm,
          verification.pointsToCrm
              ? 'Points to CRM'
              : verification.appSubscribed
              ? 'Other callback'
              : 'Not subscribed',
        ),
      );
    }
    rows.add(
      Padding(
        padding: const EdgeInsets.only(top: AppSpacing.sm),
        child: Align(
          alignment: Alignment.centerLeft,
          child: AppButton(
            key: const ValueKey('whatsapp-health-recheck-button'),
            label: _healthLoading ? 'Checking...' : 'Re-check with Meta',
            icon: Icons.refresh_rounded,
            variant: AppButtonVariant.tertiary,
            keepLabelOnMobile: true,
            loading: _healthLoading,
            onPressed: _healthLoading ? null : _refreshHealth,
          ),
        ),
      ),
    );
    if (health.checkedAt != null) {
      rows.add(
        Padding(
          padding: const EdgeInsets.only(top: AppSpacing.xs),
          child: Text(
            'Checked just now',
            style: TextStyle(color: colors.textTertiary, fontSize: 11.5),
          ),
        ),
      );
    }
    return rows;
  }

  Widget _factRow(String label, String value) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 112,
            child: Text(
              label,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusBanner() {
    final colors = context.colors;
    final conn = _conn;
    final connected = conn?.connected == true;
    final blocked =
        conn?.notMigrated == true || conn?.embeddedSignupConfigured != true;
    final color = connected
        ? AppColors.success
        : blocked
        ? AppColors.warning
        : AppColors.primary;
    final icon = connected
        ? Icons.check_circle_rounded
        : blocked
        ? Icons.warning_amber_rounded
        : Icons.radio_button_unchecked_rounded;
    final text = _setupStatusText(conn);
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.md,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: color.withValues(alpha: 0.20)),
      ),
      child: Row(
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _checkRow(String label, bool ok, String value) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      child: Row(
        children: [
          Icon(
            ok ? Icons.task_alt_rounded : Icons.radio_button_unchecked_rounded,
            size: 18,
            color: ok ? AppColors.success : colors.textSecondary,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          AppChip(
            label: value,
            variant: ok ? AppChipVariant.success : AppChipVariant.warning,
            dense: true,
          ),
        ],
      ),
    );
  }

  Widget _notice(IconData icon, Color color, String text) => Container(
    padding: const EdgeInsets.symmetric(
      horizontal: AppSpacing.md,
      vertical: AppSpacing.sm,
    ),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.06),
      borderRadius: BorderRadius.circular(AppRadius.sm),
      border: Border.all(color: color.withValues(alpha: 0.14)),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 16, color: color),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              color: context.colors.textSecondary,
              fontSize: 12.5,
              height: 1.45,
            ),
          ),
        ),
      ],
    ),
  );
}

enum _OwnCloudStep { form, verifying, verified, connecting }

/// Own-Cloud-API connect dialog (owner ask 22-Aug-2026): paste the four Meta values,
/// verify them live, see exactly which number/name Meta returns, then connect. Compact
/// centred Clay host via [showAppFormDialog]; labels sit above fields; one primary action.
class _OwnCloudApiDialog extends StatefulWidget {
  const _OwnCloudApiDialog({required this.api, required this.webhookUrl});

  final WhatsAppConnectApi api;
  final String? webhookUrl;

  @override
  State<_OwnCloudApiDialog> createState() => _OwnCloudApiDialogState();
}

class _OwnCloudApiDialogState extends State<_OwnCloudApiDialog> {
  final _phoneNumberId = TextEditingController();
  final _wabaId = TextEditingController();
  final _accessToken = TextEditingController();
  final _appSecret = TextEditingController();
  final _verifyToken = TextEditingController(
    text: 'anvatrix-${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}',
  );
  _OwnCloudStep _step = _OwnCloudStep.form;
  WaCloudVerification? _verification;
  String? _error;

  @override
  void initState() {
    super.initState();
    for (final c in [_phoneNumberId, _wabaId, _accessToken]) {
      // Editing a value Meta verified invalidates the previous live verification; the app
      // secret and verify token are not part of /verify, so typing them keeps it.
      c.addListener(() {
        if (_verification != null && mounted) {
          setState(() {
            _verification = null;
            _step = _OwnCloudStep.form;
          });
        }
      });
    }
  }

  @override
  void dispose() {
    _phoneNumberId.dispose();
    _wabaId.dispose();
    _accessToken.dispose();
    _appSecret.dispose();
    _verifyToken.dispose();
    super.dispose();
  }

  bool get _busy =>
      _step == _OwnCloudStep.verifying || _step == _OwnCloudStep.connecting;

  static final _idRe = RegExp(r'^\d{5,25}$');

  String? _validate({bool needSecret = false}) {
    if (!_idRe.hasMatch(_phoneNumberId.text.trim())) {
      return 'Phone number ID must be the numeric ID from Meta (not the phone number).';
    }
    if (!_idRe.hasMatch(_wabaId.text.trim())) {
      return 'WABA ID must be the numeric WhatsApp Business Account ID.';
    }
    if (_accessToken.text.trim().length < 20) {
      return 'Paste the permanent System User access token.';
    }
    if (needSecret && _appSecret.text.trim().length < 16) {
      return 'Paste the App secret from your Meta app’s Basic settings.';
    }
    return null;
  }

  Future<void> _verify() async {
    final problem = _validate();
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _step = _OwnCloudStep.verifying;
      _error = null;
    });
    try {
      final verification = await widget.api.verify(
        phoneNumberId: _phoneNumberId.text,
        wabaId: _wabaId.text,
        accessToken: _accessToken.text,
      );
      if (!mounted) return;
      setState(() {
        _verification = verification;
        _step = _OwnCloudStep.verified;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _step = _OwnCloudStep.form;
        _error = _WhatsAppConnectPageState._apiErrorDetail(
          e,
          'Meta could not verify this number with that token.',
        );
      });
    }
  }

  Future<void> _connect() async {
    final problem = _validate(needSecret: true);
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _step = _OwnCloudStep.connecting;
      _error = null;
    });
    try {
      final conn = await widget.api.connect(
        phoneNumberId: _phoneNumberId.text,
        wabaId: _wabaId.text,
        accessToken: _accessToken.text,
        webhookVerifyToken: _verifyToken.text,
        appSecret: _appSecret.text,
      );
      if (!mounted) return;
      Navigator.of(context).pop(conn);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _step = _OwnCloudStep.verified;
        _error = _WhatsAppConnectPageState._apiErrorDetail(
          e,
          'The CRM could not save this connection.',
        );
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final verification = _verification;
    final verified = verification != null;
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(
                Icons.cloud_done_outlined,
                color: AppColors.primary,
                size: 22,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  'Connect existing Cloud API number',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Close',
                onPressed: _busy ? null : () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          AppTextField(
            key: const ValueKey('whatsapp-own-phone-number-id'),
            controller: _phoneNumberId,
            label: 'Phone number ID',
            hint: 'Meta → WhatsApp → API setup',
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            enabled: !_busy,
          ),
          const SizedBox(height: AppSpacing.md),
          AppTextField(
            key: const ValueKey('whatsapp-own-waba-id'),
            controller: _wabaId,
            label: 'WhatsApp Business Account ID',
            hint: 'WABA ID from the same screen',
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            enabled: !_busy,
          ),
          const SizedBox(height: AppSpacing.md),
          AppTextField(
            key: const ValueKey('whatsapp-own-access-token'),
            controller: _accessToken,
            label: 'Permanent access token',
            hint: 'System User token with whatsapp_business_messaging',
            obscureText: true,
            enabled: !_busy,
          ),
          if (verified) ...[
            const SizedBox(height: AppSpacing.md),
            _verificationCard(verification, colors),
            const SizedBox(height: AppSpacing.md),
            AppTextField(
              key: const ValueKey('whatsapp-own-app-secret'),
              controller: _appSecret,
              label: 'App secret',
              hint: 'Meta app → App settings → Basic',
              obscureText: true,
              enabled: !_busy,
            ),
            const SizedBox(height: AppSpacing.md),
            AppTextField(
              controller: _verifyToken,
              label: 'Webhook verify token',
              hint: 'Used if Meta needs the webhook set by hand',
              enabled: !_busy,
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: AppSpacing.md),
            Container(
              padding: const EdgeInsets.all(AppSpacing.sm),
              decoration: BoxDecoration(
                color: AppColors.error.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(AppRadius.sm),
                border: Border.all(
                  color: AppColors.error.withValues(alpha: 0.24),
                ),
              ),
              child: Text(
                _error!,
                key: const ValueKey('whatsapp-own-error'),
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 12.5,
                  height: 1.4,
                ),
              ),
            ),
          ],
          const SizedBox(height: AppSpacing.lg),
          Row(
            children: [
              Expanded(
                child: AppButton(
                  label: 'Cancel',
                  variant: AppButtonVariant.tertiary,
                  keepLabelOnMobile: true,
                  onPressed: _busy ? null : () => Navigator.of(context).pop(),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: AppButton(
                  key: ValueKey(
                    verified
                        ? 'whatsapp-own-connect-button'
                        : 'whatsapp-own-verify-button',
                  ),
                  label: verified
                      ? (_step == _OwnCloudStep.connecting
                            ? 'Connecting...'
                            : 'Connect number')
                      : (_step == _OwnCloudStep.verifying
                            ? 'Verifying...'
                            : 'Verify with Meta'),
                  icon: verified ? Icons.link_rounded : Icons.verified_outlined,
                  keepLabelOnMobile: true,
                  loading: _busy,
                  onPressed: _busy ? null : (verified ? _connect : _verify),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _verificationCard(WaCloudVerification v, AppPalette colors) {
    final phone = v.phone;
    final rows = <(String, String, bool)>[
      ('Number', phone.displayPhoneNumber ?? '—', true),
      ('Verified name', phone.verifiedName ?? '—', true),
      (
        'Number status',
        phone.status == null
            ? 'Unknown'
            : (phone.connected ? 'Connected' : phone.status!),
        phone.connected,
      ),
      (
        'Belongs to this WABA',
        v.wabaPhoneMatch == null
            ? 'Not checked'
            : (v.wabaPhoneMatch! ? 'Yes' : 'No'),
        v.wabaPhoneMatch != false,
      ),
      (
        'Webhooks',
        v.pointsToCrm
            ? 'Already point to CRM'
            : v.appSubscribed
            ? 'Will be set on connect'
            : 'Will be subscribed on connect',
        true,
      ),
    ];
    return Container(
      key: const ValueKey('whatsapp-own-verification'),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: AppColors.success.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: AppColors.success.withValues(alpha: 0.24)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.verified_rounded,
                color: AppColors.success,
                size: 18,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  'Verified with Meta',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          for (final row in rows)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 140,
                    child: Text(
                      row.$1,
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 12.5,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      row.$2,
                      style: TextStyle(
                        color: row.$3
                            ? colors.textPrimary
                            : AppColors.tertiaryInk,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Two-step PIN dialog for a `pin_required` connection.
class _TwoStepPinDialog extends StatefulWidget {
  const _TwoStepPinDialog({required this.api});

  final WhatsAppConnectApi api;

  @override
  State<_TwoStepPinDialog> createState() => _TwoStepPinDialogState();
}

class _TwoStepPinDialogState extends State<_TwoStepPinDialog> {
  final _pin = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _pin.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final pin = _pin.text.trim();
    if (!RegExp(r'^\d{6}$').hasMatch(pin)) {
      setState(() => _error = 'Enter the 6-digit two-step verification PIN.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final conn = await widget.api.registerPhone(pin: pin);
      if (!mounted) return;
      Navigator.of(context).pop(conn);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = _WhatsAppConnectPageState._apiErrorDetail(
          e,
          'Meta rejected this PIN. Check it in WhatsApp Manager → Phone numbers → Two-step verification.',
        );
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Two-step verification PIN',
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 16,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          AppTextField(
            key: const ValueKey('whatsapp-pin-field'),
            controller: _pin,
            label: '6-digit PIN',
            hint: 'The PIN already set on this number',
            keyboardType: TextInputType.number,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(6),
            ],
            autofocus: true,
            enabled: !_busy,
            errorText: _error,
          ),
          const SizedBox(height: AppSpacing.lg),
          Row(
            children: [
              Expanded(
                child: AppButton(
                  label: 'Cancel',
                  variant: AppButtonVariant.tertiary,
                  keepLabelOnMobile: true,
                  onPressed: _busy ? null : () => Navigator.of(context).pop(),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: AppButton(
                  key: const ValueKey('whatsapp-pin-submit'),
                  label: _busy ? 'Registering...' : 'Register number',
                  icon: Icons.check_rounded,
                  keepLabelOnMobile: true,
                  loading: _busy,
                  onPressed: _busy ? null : _submit,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
