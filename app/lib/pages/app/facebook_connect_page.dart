import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/oauth_url_cleanup_policy.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../services/facebook_connect_api.dart';
import '../../state/integration_status_controller.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_confirm.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/meta_connection_widgets.dart';
import '../../widgets/page_header.dart';
import 'app_shell.dart';

/// The page header block — the widget that carries
/// `context.workforceHeaderPadding`, the shared body contract's header inset.
const Key facebookConnectHeaderKey = Key('facebook-connect-header');

/// Everything under that header, at the same horizontal gutter.
const Key facebookConnectBodyKey = Key('facebook-connect-body');

/// Client-facing Meta onboarding. Facebook and Instagram render as separate
/// products and use separate OAuth targets; neither flow saves or disconnects
/// the other channel. Manual token paste is never exposed to tenants.
class FacebookConnectPage extends StatefulWidget {
  const FacebookConnectPage({
    super.key,
    this.oauthResultId,
    this.oauthError,
    this.target = MetaConnectionTarget.facebook,
  });

  final String? oauthResultId;
  final String? oauthError;
  final MetaConnectionTarget target;

  @override
  State<FacebookConnectPage> createState() => _FacebookConnectPageState();
}

class _FacebookConnectPageState extends State<FacebookConnectPage> {
  bool _loading = true;
  bool _refreshing = false;
  bool _oauthStarting = false;
  bool _oauthCompleting = false;
  bool _disconnecting = false;
  bool _retryingFailed = false;
  bool _noPagesFound = false;
  bool _oauthReturnHandled = false;
  bool _oauthRetryPending = false;
  FbConnection? _conn;
  Object? _error;
  String? _oauthResultId;
  String? _selectedOauthPageId;
  InstagramConnectionMethod? _oauthLoginMethod;
  List<FbPageChoice> _oauthPages = const [];

  bool get _isInstagram => widget.target == MetaConnectionTarget.instagram;
  String get _channel => _isInstagram ? 'Instagram' : 'Facebook';
  String get _route => _isInstagram
      ? '/app/social/instagram-connect'
      : '/app/social/facebook-connect';
  bool get _channelConnected => _isInstagram
      ? _conn?.instagram?.connected == true
      : _conn?.connected == true;
  bool get _channelAccessExpired => _isInstagram
      ? _conn?.instagram?.status?.trim().toLowerCase() == 'token_expired'
      : _conn?.status?.trim().toLowerCase() == 'token_expired';
  bool get _businessLoginConfigured => _isInstagram
      ? _conn?.instagram?.anyLoginMethodConfigured == true ||
            _conn?.instagramBusinessLoginConfigured == true
      : _conn?.businessLoginConfigured == true;
  InstagramConnectionMethod? get _activeInstagramLoginMethod =>
      _conn?.instagram?.effectiveConnectionMethod;
  bool _instagramLoginMethodConfigured(InstagramConnectionMethod method) =>
      _conn?.instagram?.isLoginMethodConfigured(method) == true ||
      (method == InstagramConnectionMethod.facebookPage &&
          _conn?.instagram == null &&
          _conn?.instagramBusinessLoginConfigured == true);
  bool get _publicClientReady => _isInstagram
      ? _conn?.instagram?.publicClientReady == true
      : _conn?.publicClientReady == true;
  MetaIngestHealth get _channelIngestHealth => _isInstagram
      ? _conn?.instagram?.ingestHealth ?? const MetaIngestHealth.unavailable()
      : _conn?.ingestHealth ?? const MetaIngestHealth.unavailable();

  @override
  void initState() {
    super.initState();
    _fetch(initial: true);
  }

  @override
  void didUpdateWidget(covariant FacebookConnectPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final callbackChanged =
        oldWidget.target != widget.target ||
        oldWidget.oauthResultId != widget.oauthResultId ||
        oldWidget.oauthError != widget.oauthError;
    final hasCallback =
        widget.oauthResultId?.isNotEmpty == true ||
        widget.oauthError?.isNotEmpty == true;
    if (!callbackChanged || !hasCallback) return;

    // Verified app links can update the query on this already-mounted route.
    // Re-arm completion for that new handoff, then wait until this rebuild is
    // finished before any completion state or route cleanup is applied.
    _oauthReturnHandled = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_handleOauthReturn());
    });
  }

  Future<void> _fetch({bool initial = false}) async {
    if (initial) {
      setState(() {
        _loading = true;
        _error = null;
      });
    } else {
      if (_refreshing) return;
      setState(() => _refreshing = true);
    }
    try {
      final wasConnectedBeforeFetch = _channelConnected;
      final previousIdentity = _channelStableIdentity(_conn);
      final api = context.read<FacebookConnectApi>();
      final conn = _isInstagram ? await api.getInstagram() : await api.get();
      if (!mounted) return;
      final pendingResultId = _oauthRetryPending ? _oauthResultId : null;
      final alreadyConnected = _isInstagram
          ? conn.instagram?.connected == true
          : conn.connected;
      final currentIdentity = _channelStableIdentity(conn);
      final pendingResultConfirmed =
          pendingResultId != null &&
          alreadyConnected &&
          currentIdentity.isNotEmpty &&
          (!wasConnectedBeforeFetch ||
              (previousIdentity.isNotEmpty &&
                  previousIdentity != currentIdentity));
      setState(() {
        _conn = conn;
        _loading = false;
        _refreshing = false;
        _error = null;
      });
      if (pendingResultConfirmed) {
        setState(() {
          _oauthRetryPending = false;
          _oauthResultId = null;
          _oauthPages = const [];
          _selectedOauthPageId = null;
          _oauthLoginMethod = null;
        });
        _showConnectionOutcome();
        context.read<IntegrationStatusController?>()?.refresh(silent: true);
        if (mounted) context.go(_route);
        return;
      }
      if (pendingResultId != null) {
        final finished = await _completeOauth(
          resultId: pendingResultId,
          pageId: _selectedOauthPageId,
        );
        if (finished && mounted) {
          context.go(_route);
        }
        return;
      }
      await _handleOauthReturn();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _refreshing = false;
        if (_conn == null) _error = e;
      });
      if (_conn != null) {
        AppSnack.error(context, 'Could not refresh the Meta connection.');
      }
      // A valid OAuth handoff must not be stranded merely because the initial
      // status read failed. The completion endpoint is independently
      // authenticated and idempotent, so attempt it even without a baseline;
      // ambiguous recovery below will not infer success from an unknown state.
      if (initial) await _handleOauthReturn();
    }
  }

  Future<void> _startOauth({
    InstagramConnectionMethod? instagramLoginMethod,
  }) async {
    if (_oauthStarting || _oauthCompleting) return;
    final selectedInstagramMethod = _isInstagram
        ? instagramLoginMethod ??
              _activeInstagramLoginMethod ??
              InstagramConnectionMethod.facebookPage
        : null;
    if (_isInstagram &&
        !_instagramLoginMethodConfigured(selectedInstagramMethod!)) {
      AppSnack.error(
        context,
        'This Instagram login method is not configured yet.',
      );
      return;
    }
    setState(() {
      _oauthStarting = true;
      _noPagesFound = false;
      _oauthPages = const [];
      _oauthResultId = null;
      _oauthRetryPending = false;
      _oauthLoginMethod = selectedInstagramMethod;
    });
    try {
      final api = context.read<FacebookConnectApi>();
      final start = _isInstagram
          ? await api.startInstagramOAuth(loginMethod: selectedInstagramMethod!)
          : await api.startOAuth();
      final opened = await launchUrl(
        Uri.parse(start.authUrl),
        mode: LaunchMode.externalApplication,
        webOnlyWindowName: '_self',
      );
      if (!opened) throw StateError('could_not_open_browser');
      if (!mounted) return;
      setState(() => _oauthStarting = false);
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _oauthStarting = false);
      AppSnack.error(context, _errMsg(e));
    } catch (_) {
      if (!mounted) return;
      setState(() => _oauthStarting = false);
      AppSnack.error(context, 'Could not open $_channel login.');
    }
  }

  Future<void> _handleOauthReturn() async {
    if (_oauthReturnHandled) return;
    final error = widget.oauthError;
    final resultId = widget.oauthResultId;
    if (error != null && error.isNotEmpty) {
      _oauthReturnHandled = true;
      AppSnack.error(context, _oauthCallbackErrorMessage(error));
      if (mounted) context.go(_route);
      return;
    }
    if (resultId == null || resultId.isEmpty) return;
    if (!isValidMetaOauthResultId(resultId, instagram: _isInstagram)) {
      _oauthReturnHandled = true;
      AppSnack.error(
        context,
        'The $_channel login result was invalid. Start the connection again.',
      );
      if (mounted) context.go(_route);
      return;
    }
    _oauthReturnHandled = true;
    final finished = await _completeOauth(resultId: resultId);
    if (finished && mounted) context.go(_route);
  }

  Future<bool> _completeOauth({
    required String resultId,
    String? pageId,
  }) async {
    if (_oauthCompleting) return false;
    setState(() {
      _oauthCompleting = true;
      _error = null;
      _oauthResultId = resultId;
      _oauthRetryPending = false;
    });
    final api = context.read<FacebookConnectApi>();
    Object? failure;
    for (var attempt = 0; attempt < 2; attempt += 1) {
      try {
        final result = _isInstagram
            ? await api.completeInstagramOAuth(
                resultId: resultId,
                pageId: pageId,
              )
            : await api.completeOAuth(resultId: resultId, pageId: pageId);
        return _acceptOauthCompletion(resultId, result);
      } on DioException catch (error) {
        failure = error;
        if (attempt == 0 && _isAmbiguousCompletionFailure(error)) {
          if (await _reconcileCompletedConnection()) return true;
          // The server binds this result to the same durable connection upsert.
          // One exact retry can therefore recover a lost response without
          // replaying provider or database mutations.
          if (!mounted) return false;
          continue;
        }
        break;
      } catch (error) {
        failure = error;
        if (attempt == 0) {
          if (await _reconcileCompletedConnection()) return true;
          if (!mounted) return false;
          continue;
        }
        break;
      }
    }

    if (!mounted) return false;
    if (failure is DioException) {
      final code = _errorCode(failure);
      final retryable = _isRetryableOauthCompletionError(code);
      final noPagesFound = const {
        'no_pages',
        'no_instagram_accounts',
      }.contains(code);
      setState(() {
        _oauthCompleting = false;
        _noPagesFound = noPagesFound;
        _oauthRetryPending = retryable;
        _oauthResultId = retryable ? resultId : null;
        if (_conn == null && _oauthPages.isEmpty && !noPagesFound) {
          _error = failure;
        }
        if (!retryable) {
          _oauthPages = const [];
          _selectedOauthPageId = null;
        }
      });
      if (!_noPagesFound) AppSnack.error(context, _errMsg(failure));
      if (!retryable && mounted) context.go(_route);
      return false;
    }
    setState(() {
      _oauthCompleting = false;
      _oauthRetryPending = true;
      _oauthResultId = resultId;
      if (_conn == null && _oauthPages.isEmpty) _error = failure;
    });
    AppSnack.error(context, 'Could not finish $_channel login.');
    return false;
  }

  bool _acceptOauthCompletion(String resultId, FbOAuthComplete result) {
    if (!mounted) return false;
    if (result.needsPageSelection) {
      setState(() {
        _oauthResultId = resultId;
        _oauthPages = result.pages;
        _oauthLoginMethod = InstagramConnectionMethod.facebookPage;
        _selectedOauthPageId = result.pages.isEmpty
            ? null
            : result.pages.first.id;
        _oauthCompleting = false;
        _oauthRetryPending = false;
      });
      return false;
    }
    final connection = result.connection;
    if (connection == null) {
      throw StateError('oauth_completion_missing_connection');
    }
    final connected = _isInstagram
        ? connection.instagram?.connected == true
        : connection.connected;
    setState(() {
      _conn = connection;
      _oauthResultId = null;
      _oauthPages = const [];
      _selectedOauthPageId = null;
      _oauthLoginMethod = null;
      _oauthCompleting = false;
      _oauthRetryPending = false;
      _noPagesFound = false;
    });
    if (!connected) {
      AppSnack.warning(
        context,
        '$_channel login finished, but the current $_channel connection is not active. Reconnect permissions to continue.',
        title: '$_channel needs attention',
      );
      context.read<IntegrationStatusController?>()?.refresh(silent: true);
      return true;
    }
    _showConnectionOutcome();
    context.read<IntegrationStatusController?>()?.refresh(silent: true);
    return true;
  }

  bool _isAmbiguousCompletionFailure(DioException error) {
    final status = error.response?.statusCode;
    if (status == null) return true;
    if (status < 500) return false;
    return !const {
      'meta_app_not_configured',
      'meta_business_login_not_configured',
      'instagram_business_login_not_configured',
      'meta_business_login_configs_not_distinct',
      'encryption_not_configured',
      'not_migrated',
      'oauth_store_not_migrated',
      'meta_workers_disabled',
    }.contains(_errorCode(error));
  }

  /// OAuth completion can save the encrypted connection before a later
  /// cleanup/read loses the response. Re-read the selected channel once so a
  /// durable success is never shown to the admin as a false final error.
  Future<bool> _reconcileCompletedConnection() async {
    if (!mounted) return false;
    // Without a successful pre-completion status read, an already-connected
    // account is indistinguishable from a newly saved one. Do not turn that
    // unknown state into a false success; let the exact idempotent retry decide.
    if (_conn == null) return false;
    final wasConnected = _channelConnected;
    final previousIdentity = _channelStableIdentity(_conn);
    try {
      final api = context.read<FacebookConnectApi>();
      final connection = _isInstagram
          ? await api.getInstagram()
          : await api.get();
      if (!mounted) return false;
      final connected = _isInstagram
          ? connection.instagram?.connected == true
          : connection.connected;
      if (!connected) return false;
      final currentIdentity = _channelStableIdentity(connection);
      if (currentIdentity.isEmpty) return false;
      // Mutable readiness fields may change in the background while an
      // unrelated completion response fails. For an already-connected channel,
      // only a different non-empty provider identity proves this OAuth attempt
      // saved. Same-account reconnects remain retryable unless the completion
      // response itself succeeds.
      if (wasConnected &&
          (previousIdentity.isEmpty || previousIdentity == currentIdentity)) {
        return false;
      }
      setState(() {
        _conn = connection;
        _oauthResultId = null;
        _oauthPages = const [];
        _selectedOauthPageId = null;
        _oauthLoginMethod = null;
        _oauthCompleting = false;
        _oauthRetryPending = false;
        _noPagesFound = false;
      });
      _showConnectionOutcome();
      context.read<IntegrationStatusController?>()?.refresh(silent: true);
      return true;
    } catch (_) {
      return false;
    }
  }

  String _channelStableIdentity(FbConnection? connection) =>
      (_isInstagram ? connection?.instagram?.businessId : connection?.pageId)
          ?.trim() ??
      '';

  String _oauthCallbackErrorMessage(String code) => switch (code) {
    'oauth_denied' =>
      'Meta did not authorize the $_channel connection. Please try again.',
    'oauth_state_expired' =>
      'The $_channel login expired. Start the connection again.',
    'missing_code' =>
      'Meta did not return authorization. Start the $_channel connection again.',
    'oauth_callback_failed' =>
      'Meta could not finish the $_channel login. Please try again.',
    _ => '$_channel login failed. Please try again.',
  };

  void _showConnectionOutcome() {
    if (_publicClientReady) {
      AppSnack.success(
        context,
        '$_channel permissions, webhooks, App Review, and Live mode are ready.',
        title: '$_channel connected',
      );
      return;
    }
    AppSnack.warning(
      context,
      '$_channel is connected. Public traffic stays blocked until every readiness item is confirmed.',
      title: 'Action needed',
    );
  }

  Future<void> _createFacebookPage() async {
    final opened = await launchUrl(
      Uri.parse('https://www.facebook.com/pages/create/'),
      mode: LaunchMode.externalApplication,
      webOnlyWindowName: '_blank',
    );
    if (!mounted) return;
    if (!opened) {
      AppSnack.error(context, 'Could not open Facebook Page creation.');
      return;
    }
    AppSnack.info(
      context,
      'Create the Page in Facebook, then return here and connect again.',
      title: 'Facebook Page creation opened',
    );
  }

  Future<void> _openLeadAdsTestTool() async {
    final opened = await launchUrl(
      Uri.parse('https://developers.facebook.com/tools/lead-ads-testing/'),
      mode: LaunchMode.externalApplication,
      webOnlyWindowName: '_blank',
    );
    if (mounted && !opened) {
      AppSnack.error(context, 'Could not open Meta Lead Ads Testing Tool.');
      return;
    }
    if (mounted) {
      AppSnack.info(
        context,
        'In Meta, choose this Page and a published form, create the test lead, then return to Leads in Anvatrix.',
        title: 'Meta testing tool opened',
      );
    }
  }

  Future<void> _disconnect() async {
    if (_disconnecting) return;
    final result = await showAppConfirm(
      context,
      title: 'Disconnect $_channel?',
      message:
          'New $_channel activity will stop entering the CRM. The other Meta channel will remain connected.',
      confirmLabel: 'Disconnect',
      cancelLabel: 'Keep connected',
      danger: true,
      icon: Icons.link_off_rounded,
    );
    if (!result.confirmed || !mounted) return;
    setState(() => _disconnecting = true);
    try {
      final api = context.read<FacebookConnectApi>();
      final conn = _isInstagram
          ? await api.disconnectInstagram()
          : await api.disconnect();
      if (!mounted) return;
      setState(() {
        _conn = conn;
        _oauthResultId = null;
        _selectedOauthPageId = null;
        _oauthPages = const [];
        _oauthLoginMethod = null;
        _noPagesFound = false;
        _oauthRetryPending = false;
        _disconnecting = false;
      });
      AppSnack.success(context, '$_channel disconnected.');
      final integrationStatus = context.read<IntegrationStatusController?>();
      integrationStatus?.markMetaDisconnected(widget.target);
      integrationStatus?.refresh(silent: true);
    } catch (_) {
      if (!mounted) return;
      setState(() => _disconnecting = false);
      AppSnack.error(context, 'Could not disconnect $_channel.');
    }
  }

  Future<void> _retryFailedDeliveries() async {
    if (_retryingFailed) return;
    setState(() => _retryingFailed = true);
    try {
      final api = context.read<FacebookConnectApi>();
      final count = _isInstagram
          ? await api.retryFailedInstagramDeliveries()
          : await api.retryFailedDeliveries();
      if (!mounted) return;
      AppSnack.success(
        context,
        count == 0
            ? 'No current-connection deliveries needed a manual retry.'
            : '$count failed ${count == 1 ? 'delivery is' : 'deliveries are'} queued again.',
        title: count == 0 ? 'Queue already current' : 'Retry scheduled',
      );
      await _fetch();
    } on DioException catch (error) {
      if (!mounted) return;
      AppSnack.error(context, _errMsg(error));
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not retry failed Meta deliveries.');
    } finally {
      if (mounted) setState(() => _retryingFailed = false);
    }
  }

  String? _errorCode(DioException error) {
    final data = error.response?.data;
    return data is Map ? data['error']?.toString() : null;
  }

  bool _isRetryableOauthCompletionError(String? code) => !const {
    'invalid_body',
    'no_pages',
    'no_instagram_accounts',
    'invalid_oauth_target',
    'oauth_result_expired',
    'oauth_result_forbidden',
    'page_claimed',
    'instagram_account_claimed',
    'page_not_found',
    'page_token_missing',
    'instagram_token_missing',
  }.contains(code);

  String _errMsg(DioException error) {
    if (error.response?.statusCode == 403) {
      return 'Only an admin can change the $_channel connection.';
    }
    return switch (_errorCode(error)) {
      'meta_app_not_configured' =>
        '$_channel Login is not configured on the Anvatrix server.',
      'meta_business_login_not_configured' =>
        _isInstagram &&
                _oauthLoginMethod == InstagramConnectionMethod.instagramBusiness
            ? 'Instagram Business Login is not configured. Ask the Anvatrix owner to configure the direct production login.'
            : _isInstagram
            ? 'The Facebook-linked Instagram login is not configured. Ask the Anvatrix owner to configure that production login.'
            : 'Facebook Login for Business is not configured. Ask the Anvatrix owner to configure the reviewed production login.',
      'instagram_business_login_not_configured' =>
        'Instagram Business Login is not configured. Ask the Anvatrix owner to configure the direct production login.',
      'meta_business_login_configs_not_distinct' =>
        'Facebook and Instagram must use different reviewed Login for Business configurations. Ask the Anvatrix owner to correct the server configuration.',
      'encryption_not_configured' =>
        'Secure credential storage is not configured. Contact Anvatrix support.',
      'not_migrated' || 'oauth_store_not_migrated' =>
        'The $_channel connection update is not deployed on the server.',
      'meta_workers_disabled' =>
        'Automatic Meta processing is disabled. Ask the Anvatrix owner to enable every required background worker before client traffic is enabled.',
      'page_claimed' =>
        'This Facebook Page is already connected to another Anvatrix account.',
      'instagram_account_claimed' =>
        'This Instagram account is already connected to another Anvatrix account.',
      'oauth_result_expired' =>
        'The $_channel login expired. Start the connection again.',
      'oauth_result_in_progress' =>
        '$_channel login is already being completed. Wait a moment, then refresh this page.',
      'invalid_oauth_target' =>
        'This login belongs to the other Meta channel. Start again from the $_channel page.',
      'no_instagram_accounts' =>
        _oauthLoginMethod == InstagramConnectionMethod.facebookPage
            ? 'No linked Instagram Professional account was found. Link one to a Facebook Page you manage, then connect again.'
            : _oauthLoginMethod == InstagramConnectionMethod.instagramBusiness
            ? 'No eligible Instagram Professional account was found. Confirm the account type and try again.'
            : 'No eligible Instagram account was found. Choose a connection method and try again.',
      'page_not_found' =>
        'The selected Page is no longer available. Connect again.',
      'page_token_missing' =>
        'Meta did not grant Page access. Confirm that you have Full control of the linked Page.',
      'instagram_token_missing' =>
        'Meta did not grant Instagram access. Confirm the Professional account authorization and connect again.',
      _ => 'Could not save the $_channel connection.',
    };
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: _isInstagram ? 'instagram-connect' : 'facebook-connect',
      child: _loading
          ? const Center(
              child: BrandLoadingView(message: 'Loading connection...'),
            )
          : _error != null
          ? AppErrorState(
              title: '$_channel connection unavailable',
              message: 'The connection status could not be loaded.',
              onRetry: () => _fetch(initial: true),
            )
          : LayoutBuilder(
              builder: (context, constraints) {
                final compact = context.isCompact;
                // The bottom-nav clearance is CHROME, not a gutter. The bar is
                // present whenever `useMobileNav` is true (<=900), and 900 is
                // not one of the body contract's band edges (600 / 1024) — so a
                // 700px window keeps the clearance while taking the wide
                // gutter, and the two decisions are computed separately.
                final navClearance = context.useMobileNav ? 88.0 : 16.0;
                return RefreshIndicator(
                  onRefresh: () => _fetch(),
                  child: SingleChildScrollView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Connections > Connect Facebook — Desktop `524:4474` /
                        // DARK `524:4658`. The header's bottom inset IS the
                        // body's section gap, so no spacer follows it.
                        Padding(
                          key: facebookConnectHeaderKey,
                          padding: context.workforceHeaderPadding,
                          child: _header(compact),
                        ),
                        Padding(
                          key: facebookConnectBodyKey,
                          padding:
                              context.workforceBodyPadding +
                              EdgeInsets.only(bottom: navClearance),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              MetaConnectionIdentity(
                                connection: _conn ?? _disconnectedFallback,
                                target: widget.target,
                              ),
                              const SizedBox(height: AppSpacing.lg),
                              if (_oauthCompleting)
                                const Padding(
                                  padding: EdgeInsets.symmetric(
                                    vertical: AppSpacing.xl,
                                  ),
                                  child: BrandLoadingView(
                                    message: 'Finishing Meta connection...',
                                  ),
                                )
                              else if (_oauthPages.isNotEmpty)
                                _pagePicker()
                              else if (_conn?.notMigrated == true ||
                                  _conn?.metaAppConfigured == false ||
                                  _conn?.encryptionReady == false)
                                _setupBlockedBody(_conn!)
                              else if (_channelAccessExpired)
                                _accessExpiredBody()
                              else if (_conn != null &&
                                  !_channelConnected &&
                                  !_businessLoginConfigured)
                                _setupBlockedBody(_conn!)
                              else if (_channelConnected)
                                _connectedBody(constraints.maxWidth)
                              else
                                _onboardingBody(),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
    );
  }

  FbConnection get _disconnectedFallback => const FbConnection(
    connected: false,
    status: null,
    pageId: null,
    pageTokenSet: false,
    webhookUrl: null,
    metaAppConfigured: false,
    notMigrated: false,
  );

  Widget _header(bool compact) => PageHeaderRow(
    title: Text(
      _channel,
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
        variant: AppButtonVariant.tertiary,
        forceIconOnly: compact,
        onPressed: () =>
            showMetaConnectionGuide(context, target: widget.target),
      ),
      AppButton(
        label: 'Refresh',
        icon: Icons.refresh_rounded,
        variant: AppButtonVariant.secondary,
        forceIconOnly: compact,
        loading: _refreshing,
        onPressed: _refreshing ? null : _fetch,
      ),
    ],
  );

  Widget _onboardingBody() {
    if (_noPagesFound) return _noPagePanel();
    if (_isInstagram) {
      return InstagramConnectionMethodChooser(
        instagramBusinessConfigured: _instagramLoginMethodConfigured(
          InstagramConnectionMethod.instagramBusiness,
        ),
        facebookPageConfigured: _instagramLoginMethodConfigured(
          InstagramConnectionMethod.facebookPage,
        ),
        startingMethod: _oauthStarting ? _oauthLoginMethod : null,
        onStart: (method) => _startOauth(instagramLoginMethod: method),
      );
    }
    return MetaActionPanel(
      icon: Icons.facebook_rounded,
      title: 'Connect $_channel securely',
      message:
          'Approve Facebook access, then select the Page you manage. Only Facebook credentials and webhook subscriptions are saved.',
      primary: AppButton(
        label: _oauthStarting ? 'Opening $_channel...' : 'Connect $_channel',
        icon: Icons.facebook_rounded,
        fullWidth: true,
        keepLabelOnMobile: true,
        loading: _oauthStarting,
        onPressed: () => _startOauth(),
      ),
      secondary: AppButton(
        label: 'Create a Facebook Page',
        icon: Icons.add_business_rounded,
        variant: AppButtonVariant.secondary,
        fullWidth: true,
        keepLabelOnMobile: true,
        onPressed: _createFacebookPage,
      ),
    );
  }

  Widget _setupBlockedBody(FbConnection connection) {
    final migrations = connection.missingMigrations;
    final migrationNames = migrations.isEmpty
        ? 'migrate-channel-connections.sql, migrate-facebook-oauth-sessions.sql, migrate-ai-inbound-jobs.sql, migrate-social-inbox.sql, and migrate-meta-webhook-spool.sql'
        : migrations.join(', ');
    return MetaActionPanel(
      icon: Icons.admin_panel_settings_rounded,
      title: connection.notMigrated
          ? 'Meta setup needs database migrations'
          : !connection.metaAppConfigured
          ? 'Meta platform setup is incomplete'
          : !connection.encryptionReady
          ? 'Secure credential storage setup is incomplete'
          : !_businessLoginConfigured
          ? _isInstagram
                ? 'Instagram login methods are not configured'
                : 'Facebook Login for Business is not configured'
          : 'Meta platform setup is incomplete',
      message: connection.notMigrated
          ? 'An owner must apply $migrationNames in dependency order, run the RLS migration, and pass the strict migration check before clients can connect.'
          : !connection.metaAppConfigured
          ? 'An owner must configure the Meta App ID, App Secret and webhook verify token before clients can connect.'
          : !connection.encryptionReady
          ? 'Ask the Anvatrix owner to configure secure server-side credential storage, then refresh this page.'
          : _isInstagram
          ? 'Ask the Anvatrix owner to configure Instagram Business Login, the Facebook-linked Instagram flow, or both, then refresh this page.'
          : 'Ask the Anvatrix owner to configure the reviewed Facebook Login for Business configuration, then refresh this page.',
      primary: AppButton(
        label: 'Connect unavailable',
        icon: Icons.lock_clock_rounded,
        fullWidth: true,
        keepLabelOnMobile: true,
        onPressed: null,
      ),
    );
  }

  Widget _noPagePanel() {
    if (!_isInstagram) {
      return MetaActionPanel(
        icon: Icons.add_business_rounded,
        title: 'No manageable Facebook Page was found',
        message:
            'Create a Page in Facebook or ask the Page owner to grant your account Full control. Then return and connect again.',
        primary: AppButton(
          label: 'Create a Facebook Page',
          icon: Icons.open_in_new_rounded,
          fullWidth: true,
          keepLabelOnMobile: true,
          onPressed: _createFacebookPage,
        ),
        secondary: AppButton(
          label: 'Connect again',
          icon: Icons.facebook_rounded,
          variant: AppButtonVariant.secondary,
          fullWidth: true,
          keepLabelOnMobile: true,
          onPressed: () => _startOauth(),
        ),
      );
    }

    final method = _oauthLoginMethod;
    final direct = method == InstagramConnectionMethod.instagramBusiness;
    final linked = method == InstagramConnectionMethod.facebookPage;
    return MetaActionPanel(
      icon: direct ? Icons.camera_alt_rounded : Icons.account_tree_rounded,
      title: direct
          ? 'No eligible Instagram Professional account was found'
          : linked
          ? 'No linked Instagram Professional account was found'
          : 'No eligible Instagram account was found',
      message: direct
          ? 'Confirm that the Instagram account is Professional and that your login can authorize it, then try again.'
          : linked
          ? 'Link an Instagram Professional account to a Facebook Page you manage, then connect through Facebook again.'
          : 'Return to the connection choices and confirm the requirements for the method you want to use.',
      primary: AppButton(
        label: method == null ? 'Choose connection method' : 'Connect again',
        icon: method == null ? Icons.swap_horiz_rounded : Icons.refresh_rounded,
        fullWidth: true,
        keepLabelOnMobile: true,
        onPressed: () {
          if (method == null) {
            setState(() => _noPagesFound = false);
          } else {
            _startOauth(instagramLoginMethod: method);
          }
        },
      ),
      secondary: method == null
          ? null
          : AppButton(
              label: 'Choose another method',
              icon: Icons.swap_horiz_rounded,
              variant: AppButtonVariant.secondary,
              fullWidth: true,
              keepLabelOnMobile: true,
              onPressed: () => setState(() {
                _noPagesFound = false;
                _oauthLoginMethod = null;
              }),
            ),
    );
  }

  Widget _accessExpiredBody() => MetaActionPanel(
    icon: Icons.lock_reset_rounded,
    title: '$_channel access expired',
    message:
        'Reconnect $_channel permissions to restore new $_channel activity.',
    primary: AppButton(
      label: 'Reconnect permissions',
      icon: Icons.sync_lock_rounded,
      fullWidth: true,
      keepLabelOnMobile: true,
      loading: _oauthStarting,
      onPressed: () =>
          _startOauth(instagramLoginMethod: _activeInstagramLoginMethod),
    ),
  );

  Widget _pagePicker() {
    final selected = _selectedOauthPageId ?? _oauthPages.first.id;
    final choice = _oauthPages.firstWhere(
      (page) => page.id == selected,
      orElse: () => _oauthPages.first,
    );
    return MetaActionPanel(
      icon: Icons.flag_rounded,
      title: _isInstagram
          ? 'Select an Instagram account'
          : 'Select a Facebook Page',
      message: _isInstagram
          ? 'Choose the linked Instagram Professional account that should send activity to this CRM account.'
          : 'Choose the Page that should send Facebook activity to this CRM account.',
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppSearchableSelect<String>(
            value: selected,
            label: _isInstagram ? 'Instagram account' : 'Facebook Page',
            icon: _isInstagram
                ? Icons.camera_alt_rounded
                : Icons.facebook_rounded,
            items: [
              for (final page in _oauthPages)
                AppSearchableItem<String>(
                  page.id,
                  _isInstagram
                      ? '${page.instagram?.username?.isNotEmpty == true ? '@${page.instagram!.username}' : 'Instagram Professional account'} — ${page.name}'
                      : page.name.isEmpty
                      ? 'Unnamed Facebook Page'
                      : page.name,
                  searchText: '${page.name} ${page.instagram?.username ?? ''}',
                  icon: _isInstagram
                      ? Icons.camera_alt_rounded
                      : Icons.facebook_rounded,
                ),
            ],
            onChanged: (value) => setState(() {
              _selectedOauthPageId = value;
            }),
          ),
          if (_isInstagram &&
              choice.instagram?.username?.isNotEmpty == true) ...[
            const SizedBox(height: AppSpacing.sm),
            Text(
              'Professional account: @${choice.instagram!.username}',
              style: TextStyle(
                color: context.colors.textSecondary,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ],
      ),
      primary: AppButton(
        label: _isInstagram
            ? 'Connect selected Instagram'
            : 'Connect selected Page',
        icon: Icons.link_rounded,
        fullWidth: true,
        keepLabelOnMobile: true,
        onPressed: () async {
          final resultId = _oauthResultId;
          if (resultId == null) return;
          final finished = await _completeOauth(
            resultId: resultId,
            pageId: _selectedOauthPageId,
          );
          if (finished && mounted) {
            context.go(_route);
          }
        },
      ),
    );
  }

  Widget _connectedBody(double width) {
    final connection = _conn!;
    final wide = width >= 980;
    final readiness = MetaReadinessList(
      connection: connection,
      target: widget.target,
    );
    final actions = _connectionActions();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        MetaCapabilityGrid(connection: connection, target: widget.target),
        const SizedBox(height: AppSpacing.lg),
        if (wide)
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: readiness),
                const SizedBox(width: AppSpacing.lg),
                Expanded(child: actions),
              ],
            ),
          )
        else ...[
          readiness,
          const SizedBox(height: AppSpacing.lg),
          actions,
        ],
        if (!_publicClientReady) ...[
          const SizedBox(height: AppSpacing.lg),
          _readinessWarning(connection),
        ],
      ],
    );
  }

  Widget _connectionActions() {
    final retryable = _channelIngestHealth.retryable;
    return MetaActionPanel(
      icon: Icons.admin_panel_settings_rounded,
      title: 'Manage connection',
      message: _isInstagram
          ? _activeInstagramLoginMethod ==
                    InstagramConnectionMethod.instagramBusiness
                ? 'Reconnect after an Instagram role, permission, or password change.'
                : 'Reconnect after an Instagram role, permission, password, or linked Page change.'
          : 'Reconnect after a Facebook Page role, permission, or password change.',
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppButton(
            label: _isInstagram ? 'Open Instagram inbox' : 'Create a test lead',
            icon: _isInstagram ? Icons.forum_outlined : Icons.science_outlined,
            variant: AppButtonVariant.secondary,
            fullWidth: true,
            keepLabelOnMobile: true,
            onPressed: _isInstagram
                ? () => context.go('/app/social/inbox?platform=instagram')
                : _openLeadAdsTestTool,
          ),
          if (retryable > 0) ...[
            const SizedBox(height: AppSpacing.sm),
            AppButton(
              label: _retryingFailed
                  ? 'Scheduling retry...'
                  : 'Retry failed deliveries ($retryable)',
              icon: Icons.replay_rounded,
              variant: AppButtonVariant.secondary,
              fullWidth: true,
              keepLabelOnMobile: true,
              loading: _retryingFailed,
              onPressed: _retryingFailed ? null : _retryFailedDeliveries,
            ),
          ],
        ],
      ),
      primary: AppButton(
        label: 'Reconnect permissions',
        icon: Icons.sync_lock_rounded,
        fullWidth: true,
        keepLabelOnMobile: true,
        loading: _oauthStarting,
        onPressed: () =>
            _startOauth(instagramLoginMethod: _activeInstagramLoginMethod),
      ),
      secondary: AppButton(
        label: _disconnecting ? 'Disconnecting...' : 'Disconnect',
        icon: Icons.link_off_rounded,
        variant: AppButtonVariant.tertiary,
        fullWidth: true,
        keepLabelOnMobile: true,
        loading: _disconnecting,
        onPressed: _disconnect,
      ),
    );
  }

  Widget _readinessWarning(FbConnection connection) {
    final blockers = _readinessBlockers(connection);
    final message = blockers.length == 1
        ? blockers.single
        : blockers.map((item) => '• $item').join('\n');
    return MetaActionPanel(
      icon: Icons.warning_amber_rounded,
      title: 'Meta action required',
      message: message,
      primary: AppButton(
        label: _channelIngestHealth.retryable > 0
            ? 'Retry failed deliveries'
            : 'Review permissions',
        icon: _channelIngestHealth.retryable > 0
            ? Icons.replay_rounded
            : Icons.facebook_rounded,
        fullWidth: true,
        keepLabelOnMobile: true,
        loading: _channelIngestHealth.retryable > 0 && _retryingFailed,
        onPressed: _channelIngestHealth.retryable > 0
            ? _retryFailedDeliveries
            : () => _startOauth(
                instagramLoginMethod: _activeInstagramLoginMethod,
              ),
      ),
    );
  }

  List<String> _readinessBlockers(FbConnection connection) {
    if (_isInstagram) return _instagramReadinessBlockers(connection);
    final blockers = <String>[];
    if (!connection.encryptionReady) {
      blockers.add(
        'Secure server-side credential storage is not configured. Ask the Anvatrix owner to configure it before client traffic is enabled.',
      );
    }
    if (!connection.deploymentReady) {
      blockers.add(
        'The Meta connection, OAuth hand-off, lead-ingest queue, Social Inbox, or encrypted webhook-overflow migration is not deployed. Ask the owner to apply all five migrations with RLS in the owner runbook order, then pass the strict migration check.',
      );
    }
    if (!connection.workersReady) {
      blockers.add(
        'Automatic Meta processing is disabled. Ask the Anvatrix owner to enable every required background worker before client traffic is enabled.',
      );
    }
    if (!connection.businessLoginConfigured) {
      blockers.add(
        'Facebook Login for Business is not configured. Ask the Anvatrix owner to set the reviewed production login configuration before client onboarding.',
      );
    }
    if (connection.lastError?.trim().isNotEmpty == true &&
        connection.subscriptionHealth?.retrying != true &&
        connection.subscriptionHealth?.status != 'blocked_token') {
      blockers.add(
        'Facebook connection verification needs attention. Reconnect permissions; contact Anvatrix support if it remains blocked.',
      );
    }
    _addSubscriptionBlocker(
      blockers,
      channel: 'Facebook',
      state: connection.subscriptionHealth,
    );
    if (_channelIngestHealth.needsAction) {
      final affected =
          _channelIngestHealth.total.blocked +
          _channelIngestHealth.total.failed;
      blockers.add(
        '$affected Lead Ads or Social Inbox ${affected == 1 ? 'delivery needs' : 'deliveries need'} attention. Retry the safe current-connection items; reconnect if access is blocked.',
      );
    }
    _addIdentifierBlocker(
      blockers,
      values: connection.missingPermissions,
      prefix: 'Facebook permissions still missing',
    );
    _addIdentifierBlocker(
      blockers,
      values: connection.missingPageTasks,
      prefix: 'Facebook Page tasks still missing',
    );
    _addIdentifierBlocker(
      blockers,
      values: connection.missingSubscribedFields,
      prefix: 'Facebook webhook fields still missing',
    );

    if (!connection.publicTrafficApproved) {
      blockers.add(
        'Meta App Review, Advanced Access, and Live mode require owner confirmation before public client traffic is enabled.',
      );
    }
    if (blockers.isEmpty) {
      blockers.add('Meta approval or connection readiness is incomplete.');
    }
    return blockers;
  }

  List<String> _instagramReadinessBlockers(FbConnection connection) {
    final blockers = <String>[];
    final instagram = connection.instagram;
    if (!connection.encryptionReady) {
      blockers.add(
        'Secure server-side credential storage is not configured. Ask the Anvatrix owner to configure it before client traffic is enabled.',
      );
    }
    if (!connection.deploymentReady) {
      blockers.add(
        'The Instagram connection, OAuth hand-off, Social Inbox, or encrypted webhook-overflow migration is not deployed. Ask the owner to apply the Meta migrations with RLS, then pass the strict migration check.',
      );
    }
    if (instagram == null || !instagram.connected) {
      blockers.add('Reconnect the Instagram Professional account.');
    } else {
      final loginMethod = instagram.effectiveConnectionMethod;
      if (loginMethod == null ||
          !instagram.isLoginMethodConfigured(loginMethod)) {
        blockers.add(
          loginMethod == InstagramConnectionMethod.instagramBusiness
              ? 'Instagram Business Login is not configured. Ask the Anvatrix owner to configure the direct production login.'
              : 'The Facebook-linked Instagram login is not configured. Ask the Anvatrix owner to configure that production login.',
        );
      }
      if (!instagram.workersReady) {
        blockers.add(
          'Automatic Instagram processing is disabled. Ask the Anvatrix owner to enable the required background workers.',
        );
      }
      if (instagram.lastError?.trim().isNotEmpty == true &&
          instagram.subscriptionHealth?.retrying != true &&
          instagram.subscriptionHealth?.status != 'blocked_token') {
        blockers.add(
          'Instagram connection verification needs attention. Reconnect permissions; contact Anvatrix support if it remains blocked.',
        );
      }
      _addSubscriptionBlocker(
        blockers,
        channel: 'Instagram',
        state: instagram.subscriptionHealth,
      );
      _addIdentifierBlocker(
        blockers,
        values: instagram.missingPermissions,
        prefix: 'Instagram permissions still missing',
      );
      if (instagram.requiresFacebookPage ||
          loginMethod == InstagramConnectionMethod.facebookPage) {
        _addIdentifierBlocker(
          blockers,
          values: instagram.missingPagePermissions,
          prefix: 'Instagram Page permissions still missing',
        );
        _addIdentifierBlocker(
          blockers,
          values: instagram.missingPageTasks,
          prefix: 'Instagram Page tasks still missing',
        );
      }
      _addIdentifierBlocker(
        blockers,
        values: instagram.missingSubscribedFields,
        prefix: 'Instagram webhook fields still missing',
      );
    }
    if (_channelIngestHealth.needsAction) {
      blockers.add(
        'One or more Social Inbox deliveries need attention. Retry the safe current-connection items; reconnect if access remains blocked.',
      );
    }
    if (!connection.publicTrafficApproved) {
      blockers.add(
        'Meta App Review, Advanced Access, and Live mode require owner confirmation before public Instagram traffic is enabled.',
      );
    }
    if (blockers.isEmpty) {
      blockers.add('Instagram approval or connection readiness is incomplete.');
    }
    return blockers;
  }

  void _addSubscriptionBlocker(
    List<String> blockers, {
    required String channel,
    required MetaSubscriptionHealth? state,
  }) {
    if (state == null || state.healthy || state.checking) return;
    if (state.status == 'blocked_token' ||
        state.blockerCode == 'token_expired') {
      blockers.add('$channel access expired. Reconnect permissions.');
      return;
    }
    if (state.blockerCode == 'permission_missing') {
      blockers.add(
        '$channel webhook repair needs permission. It will keep retrying automatically; reconnect permissions if it remains blocked.',
      );
      return;
    }
    blockers.add(
      '$channel webhook verification is retrying automatically. Reconnect only if it remains blocked.',
    );
  }

  void _addIdentifierBlocker(
    List<String> blockers, {
    required Iterable<String> values,
    required String prefix,
  }) {
    final safeValues = values
        .map((value) => value.trim())
        .where(
          (value) =>
              value.isNotEmpty && RegExp(r'^[A-Za-z0-9_.:-]+$').hasMatch(value),
        )
        .toSet()
        .toList(growable: false);
    if (safeValues.isNotEmpty) {
      blockers.add('$prefix: ${safeValues.join(', ')}.');
    } else if (values.any((value) => value.trim().isNotEmpty)) {
      blockers.add('$prefix.');
    }
  }
}
