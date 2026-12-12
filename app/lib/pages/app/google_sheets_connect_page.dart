import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/responsive.dart';
import '../../core/hrms_clay.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../services/google_sheets_connect_api.dart';
import '../../state/integration_status_controller.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_confirm.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_text_field.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/filter_toolbar.dart';
import '../../widgets/form_section.dart';
import '../../widgets/google_sheets_badge.dart';
import '../../widgets/page_header.dart';
import 'app_shell.dart';

const Color _sheetsGreen =
    GoogleSheetsBadge.sheetsGreen; // single source of truth = the badge
const String _gsRoute = '/app/social/google-sheets-connect';

/// The page-level header block — the fixed controls when a Google account is
/// connected (title + status + actions, then "Add a sheet"), and the bare page
/// header when it is not. Carries `context.workforceHeaderPadding`: the shared
/// body gutter on both sides, the body's top pad above it and the body's
/// section gap below it (`D-401`).
///
/// Frames: Connections › Google Sheets — Desktop `524:4842` / DARK `524:5034`.
/// This screen has a desktop frame and its dark twin and NO tablet or mobile
/// frame, so the 600–1023 band follows the desktop number the contract already
/// bands for this wave, and the 320–599 row is the house convention (16) that
/// every adopted screen uses rather than a number invented here — the route
/// does render on a phone inside the nav shell, so the row cannot be dropped.
///
/// Keyed so a widget test reads the inset instead of eyeballing it. Only ONE of
/// the two states is ever mounted, so the key stays unique among siblings.
const Key googleSheetsConnectHeaderKey = ValueKey<String>(
  'google-sheets-connect-header',
);

/// What sits under that header at the SAME gutter — the connected-sheets scroll
/// panel, or the Connect / How-it-works canvas. Carries
/// `context.workforceBodyPadding`; the header already spent the top pad, so
/// this opens at 0 and closes with the body's own bottom pad. Keyed separately
/// so a body that drifts off the header's x fails loudly.
const Key googleSheetsConnectBodyKey = ValueKey<String>(
  'google-sheets-connect-body',
);

// CRM fields a sheet column can map to ('skip' = don't import). Mirrors the import wizard's 15 targets
// so connecting a sheet feels exactly like importing a CSV. Dates parse day-first (DD/MM) for India;
// 'Lead source' is stored as a custom field (a sheet lead's source is always Google Sheets).
const List<(String, String)> kGsFieldOptions = [
  ('skip', "Don't import"),
  ('name', 'Name'),
  ('phone', 'Phone'),
  ('email', 'Email'),
  ('city', 'City'),
  ('state', 'State'),
  ('pincode', 'Pincode'),
  ('country', 'Country'),
  ('source', 'Lead source'),
  ('notes', 'Notes'),
  ('dob', 'Date of birth'),
  ('doa', 'Anniversary'),
  ('gender', 'Gender'),
  ('lifecycle_stage', 'Stage'),
  ('temperature', 'Temperature'),
  ('tags', 'Tags'),
];

// Auto-suggest a CRM field from a header name (mirrors the backend ALIASES). First match wins.
String _gsGuessField(String header) {
  final s = header
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9 ]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  bool has(List<String> kws) => kws.any(s.contains);
  if (has(['email', 'e mail', 'mail'])) return 'email';
  if (has(['phone', 'mobile', 'whatsapp', 'contact', 'number', 'cell'])) {
    return 'phone';
  }
  if (has(['pincode', 'pin code', 'postal', 'zip'])) return 'pincode';
  if (has(['state', 'province'])) return 'state';
  if (has(['country'])) return 'country';
  if (has(['city', 'town'])) return 'city';
  if (has(['source', 'channel'])) return 'source';
  if (has(['note', 'remark', 'comment', 'description', 'message'])) {
    return 'notes';
  }
  if (has(['anniversary', 'doa'])) return 'doa';
  if (has(['dob', 'birth'])) return 'dob';
  if (has(['gender', 'sex'])) return 'gender';
  if (has(['stage', 'lifecycle'])) return 'lifecycle_stage';
  if (has(['temperature', 'temp'])) return 'temperature';
  if (has(['tag'])) return 'tags';
  if (has(['name', 'naam', 'customer', 'client'])) return 'name';
  return 'skip';
}

String _gsAgo(DateTime? t) {
  if (t == null) return 'never';
  final d = DateTime.now().difference(t);
  if (d.inSeconds < 60) return 'just now';
  if (d.inMinutes < 60) return '${d.inMinutes} min ago';
  if (d.inHours < 24) return '${d.inHours} h ago';
  return '${d.inDays} d ago';
}

// Map a Google Sheets API error to a clear, friendly sentence (shared by the page + the editor dialog).
String _gsErrMsg(DioException e) {
  final data = e.response?.data;
  final code = data is Map ? data['error']?.toString() : null;
  final mapped = switch (code) {
    'google_not_configured' =>
      'Google sign-in is not set up on the server yet (a pending update).',
    'redirect_uri_not_configured' =>
      'The Google redirect URL is not configured on the server.',
    'encryption_not_configured' =>
      'The server is not set up to store secrets yet — please contact support.',
    'oauth_store_not_migrated' || 'not_migrated' =>
      'The Google Sheets backend is not enabled on the server yet (a pending update).',
    'oauth_result_expired' =>
      'The Google sign-in window expired — please use Connect Google again.',
    'oauth_result_forbidden' =>
      'That sign-in did not match your account — please try again.',
    'no_refresh_token' =>
      'Google did not grant offline access. Remove Anvatrix under your Google Account → Security, then connect again.',
    'invalid_spreadsheet' =>
      "That doesn't look like a Google Sheets link. Paste the full URL from your browser.",
    'tab_not_found' =>
      'That tab was not found in the sheet — pick one from the list.',
    'need_phone_or_email' => 'Map at least a Phone or an Email column.',
    'sheet_not_accessible' =>
      "This Google account can't open that sheet. Share it with the connected account, or pick another.",
    'token_expired' =>
      'Google access expired — please reconnect your Google account.',
    'not_connected' => 'Connect your Google account first.',
    'insufficient_scope' =>
      'Reconnect your Google account to enable write-back (the current connection is read-only).',
    'sheet_not_writable' =>
      'The connected Google account does not have edit access to this sheet.',
    'quota_exceeded' =>
      'Hit Google’s rate limit — please try again in a minute.',
    'outbound_not_enabled' =>
      'Push-back is not enabled on the server yet (a pending update).',
    'binding_not_found' =>
      'That sheet connection was not found — refresh the page.',
    'no_binding' => 'Connect a sheet first, then turn on push-back.',
    'invalid_body' ||
    'invalid_query' ||
    'invalid_id' => 'Some details look wrong — please check and try again.',
    _ => null,
  };
  if (mapped != null) return mapped;
  // A 403 with no recognized error code is the admin-role guard (it returns a JSON body, so we
  // discriminate on the absence of a known code, not on body shape).
  if (e.response?.statusCode == 403) {
    return 'Only an admin can change the Google Sheets connection.';
  }
  return 'Something went wrong with Google Sheets. Please try again.';
}

/// Connect one or more Google Sheets as lead sources. A TWO-stage flow: Stage A authorize the Google
/// account, Stage B add a sheet (paste a URL or browse → pick a tab → map columns → acknowledge a
/// lawful basis → start syncing). Each connected sheet appears as a card and syncs independently; new
/// rows flow into Leads every few minutes (polling — Google Sheets has no row webhook). Admin only.
class GoogleSheetsConnectPage extends StatefulWidget {
  const GoogleSheetsConnectPage({super.key});

  @override
  State<GoogleSheetsConnectPage> createState() =>
      _GoogleSheetsConnectPageState();
}

class _GoogleSheetsConnectPageState extends State<GoogleSheetsConnectPage> {
  static const int _pageSize =
      50; // connected sheets revealed per infinite-scroll page

  final _urlCtrl = TextEditingController();
  final _sheetSearchCtrl =
      TextEditingController(); // filters the connected-sheets list
  final _listScrollCtrl =
      ScrollController(); // scrolls the connected-sheets panel
  String _sheetQuery = '';
  int _visibleCount =
      _pageSize; // infinite-scroll window over the (filtered) sheet list

  bool _loading = true;
  Object? _error;
  GsConnection? _conn;

  bool _oauthStarting = false;
  bool _oauthCompleting = false;
  bool _disconnecting = false;
  bool _syncingAll = false;
  bool _oauthReturnHandled = false;

  // Add-a-sheet working state. Paste a link → load; the tab-pick → map → start flow happens in a dialog.
  bool _loadingSheet = false;

  @override
  void initState() {
    super.initState();
    _listScrollCtrl.addListener(_onListScroll);
    _fetch();
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _sheetSearchCtrl.dispose();
    _listScrollCtrl.removeListener(_onListScroll);
    _listScrollCtrl.dispose();
    super.dispose();
  }

  Future<void> _fetch() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final conn = await context.read<GoogleSheetsConnectApi>().get();
      if (!mounted) return;
      setState(() {
        _conn = conn;
        _loading = false;
        _visibleCount = _pageSize;
      });
      await _handleOauthReturn();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e;
      });
    }
  }

  // Read the ?gs_oauth / ?gs_oauth_error param the backend callback returns, then context.go to the
  // clean path so the param can't replay on refresh (mirrors the Facebook flow).
  Future<void> _handleOauthReturn() async {
    if (_oauthReturnHandled) return;
    // Hash routing (the web app's default — no usePathUrlStrategy) puts the route + its query in the URL
    // fragment (#/...?gs_oauth=...); path routing puts it in the main query. Read whichever applies so
    // the return is processed regardless of strategy (and back-compat with the old path-style redirect).
    final frag = Uri.base.fragment;
    final qp = frag.contains('?')
        ? Uri.splitQueryString(frag.substring(frag.indexOf('?') + 1))
        : Uri.base.queryParameters;
    final err = qp['gs_oauth_error'];
    final errMessage = qp['gs_oauth_message'];
    final resultId = qp['gs_oauth'];
    if (err != null && err.isNotEmpty) {
      _oauthReturnHandled = true;
      AppSnack.error(
        context,
        (errMessage != null && errMessage.trim().isNotEmpty)
            ? errMessage.trim()
            : 'Google sign-in failed: $err',
      );
      if (mounted) context.go(_gsRoute);
      return;
    }
    if (resultId == null || resultId.isEmpty) return;
    _oauthReturnHandled = true;
    await _completeOauth(resultId);
    if (mounted) context.go(_gsRoute);
  }

  Future<void> _loginWithGoogle({
    bool write = false,
    bool browse = false,
  }) async {
    if (_oauthStarting) return;
    setState(() => _oauthStarting = true);
    try {
      final start = await context.read<GoogleSheetsConnectApi>().startOAuth(
        write: write,
        browse: browse,
      );
      // SAME-TAB on web ('_self') so Google returns into THIS tab — no junk 2nd tab, no stale original
      // tab, and the OAuth handshake session can't expire while juggling tabs. Ignored on mobile.
      final opened = await launchUrl(
        Uri.parse(start.authUrl),
        mode: LaunchMode.externalApplication,
        webOnlyWindowName: '_self',
      );
      if (!opened) throw StateError('could_not_open_browser');
      if (!mounted) return;
      setState(() => _oauthStarting = false);
      AppSnack.info(
        context,
        'The Google sign-in window is open. Allow access to your Sheets, then return to the CRM.',
        title: 'Continue in Google',
      );
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _oauthStarting = false);
      AppSnack.error(context, _gsErrMsg(e));
    } catch (_) {
      if (!mounted) return;
      setState(() => _oauthStarting = false);
      AppSnack.error(context, 'Could not open Google sign-in.');
    }
  }

  Future<void> _completeOauth(String resultId) async {
    if (_oauthCompleting) return;
    setState(() => _oauthCompleting = true);
    try {
      final conn = await context.read<GoogleSheetsConnectApi>().completeOAuth(
        resultId: resultId,
      );
      if (!mounted) return;
      final hasSheet = conn.bindings.isNotEmpty;
      setState(() {
        _conn = conn;
        _oauthCompleting = false;
      });
      AppSnack.success(
        context,
        hasSheet
            ? 'Google account reconnected.'
            : 'Google account connected. Now add a sheet to sync.',
        title: hasSheet ? 'Reconnected' : 'Connected',
      );
      context.read<IntegrationStatusController?>()?.refresh(silent: true);
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _oauthCompleting = false);
      AppSnack.error(context, _gsErrMsg(e));
    } catch (_) {
      if (!mounted) return;
      setState(() => _oauthCompleting = false);
      AppSnack.error(context, 'Could not finish Google sign-in.');
    }
  }

  // Paste a link → load the spreadsheet (tabs) → open the editor dialog in "add" mode.
  Future<void> _loadSheetAndOpenDialog() async {
    final url = _urlCtrl.text.trim();
    if (url.isEmpty) {
      AppSnack.warning(context, 'Paste your Google Sheet link first.');
      return;
    }
    setState(() => _loadingSheet = true);
    try {
      final sheet = await context.read<GoogleSheetsConnectApi>().spreadsheet(
        url,
      );
      if (!mounted) return;
      setState(() => _loadingSheet = false);
      if (sheet.tabs.isEmpty) {
        AppSnack.warning(context, 'That sheet has no tabs to sync.');
        return;
      }
      await _openEditor(addSpreadsheet: sheet, addUrl: url);
      if (!mounted) return;
      _urlCtrl.clear();
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _loadingSheet = false);
      AppSnack.error(context, _gsErrMsg(e));
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingSheet = false);
      AppSnack.error(context, 'Could not open that sheet.');
    }
  }

  Future<void> _openEditor({
    GsBinding? binding,
    GsSpreadsheet? addSpreadsheet,
    String? addUrl,
  }) async {
    final conn = _conn;
    if (conn == null) return;
    await showDialog<void>(
      context: context,
      barrierColor: AppColors.scrim,
      builder: (ctx) => _SheetEditorDialog(
        api: context.read<GoogleSheetsConnectApi>(),
        conn: conn,
        binding: binding,
        addSpreadsheet: addSpreadsheet,
        addUrl: addUrl,
        onChanged: (c) {
          if (mounted) setState(() => _conn = c);
        },
        onReconnectWrite: () => _loginWithGoogle(write: true),
      ),
    );
  }

  Future<void> _syncAll() async {
    if (_syncingAll) return;
    setState(() => _syncingAll = true);
    try {
      final conn = await context.read<GoogleSheetsConnectApi>().syncNow();
      if (!mounted) return;
      setState(() {
        _conn = conn;
        _syncingAll = false;
      });
      var added = 0, read = 0;
      for (final b in conn.bindings) {
        added += b.lastLeadsAdded;
        read += b.lastRowsRead;
      }
      AppSnack.success(
        context,
        'Sync run: $read rows read · $added leads added across ${conn.bindings.length} sheet(s).',
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _syncingAll = false);
      AppSnack.error(
        context,
        e is DioException ? _gsErrMsg(e) : 'Could not run the sync.',
      );
    }
  }

  Future<void> _disconnect() async {
    if (_disconnecting) return;
    final count = _conn?.bindings.length ?? 0;
    final email = _conn?.accountEmail;
    final confirmation = await showAppConfirm(
      context,
      title: 'Disconnect Google account?',
      message: count > 0
          ? 'This disconnects your Google account${email != null && email.isNotEmpty ? ' ($email)' : ''} and stops syncing all $count connected sheet(s). Leads already imported stay in your CRM.'
          : 'This disconnects your Google account${email != null && email.isNotEmpty ? ' ($email)' : ''}. No sheet is syncing yet — you can reconnect any time.',
      confirmLabel: 'Disconnect',
      cancelLabel: 'Keep connected',
      danger: true,
      icon: Icons.link_off_rounded,
    );
    if (!confirmation.confirmed || !mounted) return;
    setState(() => _disconnecting = true);
    try {
      final conn = await context.read<GoogleSheetsConnectApi>().disconnect();
      if (!mounted) return;
      setState(() {
        _conn = conn;
        _disconnecting = false;
        _urlCtrl.clear();
        _sheetSearchCtrl.clear();
        _sheetQuery = '';
      });
      AppSnack.success(context, 'Google Sheets disconnected.');
      context.read<IntegrationStatusController?>()?.refresh(silent: true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _disconnecting = false);
      AppSnack.error(
        context,
        e is DioException ? _gsErrMsg(e) : 'Could not disconnect.',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final conn = _conn;
    final connected = conn?.connected == true;
    // No top-bar title/back/actions — this list page renders its OWN in-body header (back + title +
    // status + actions), so the app's standard branded top bar (logo + account menu) stays intact.
    return AppShell(
      activeNav: 'google-sheets-connect',
      child: _loading
          ? const Center(
              child: BrandLoadingView(
                message: 'Loading your Google Sheets connection...',
              ),
            )
          : _error != null
          ? EmptyState(
              icon: Icons.cloud_off_outlined,
              title: 'Could not load your Google Sheets connection',
              message: 'Please check your connection and try again.',
              actionLabel: 'Retry',
              onAction: _fetch,
            )
          : _body(conn, connected),
    );
  }

  Widget _body(GsConnection? conn, bool connected) {
    // Connected → fixed controls on top + the connected-sheets list in its OWN scroll panel below
    // (the canonical "header + Expanded list" treatment, like Users / Call logs).
    if (connected) return _connectedScaffold(conn!);

    // Not connected → a simple scrollable canvas (Connect panel + How it works),
    // split into the contract's two blocks so the page header and the panels
    // under it start at the same x and the gap between them is the body's own
    // section gap rather than a hand-placed spacer.
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            key: googleSheetsConnectHeaderKey,
            padding: context.workforceHeaderPadding,
            child: _pageHeader(conn, connected),
          ),
          Padding(
            key: googleSheetsConnectBodyKey,
            padding: context.workforceBodyPadding,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (conn?.notMigrated == true) ...[
                  _notice(
                    Icons.warning_amber_rounded,
                    AppColors.warning,
                    'The Google Sheets backend is not enabled on the server yet. Once the update is applied, you can connect a sheet here.',
                  ),
                  const SizedBox(height: AppSpacing.lg),
                ],
                if (conn?.googleConfigured == false) ...[
                  _notice(
                    Icons.info_outline_rounded,
                    AppColors.primary,
                    'Google sign-in is not configured on the server yet (GOOGLE_OAUTH_CLIENT_ID / SECRET / redirect URI). Connect becomes available once that is set.',
                  ),
                  const SizedBox(height: AppSpacing.lg),
                ],
                ..._notConnectedBody(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // Connected layout: header + add-a-sheet + search stay fixed at the top; the connected-sheets list
  // lives in its own bordered, scrollable panel that fills the rest of the canvas — so a short list
  // never sprawls over an empty grid, and a long list scrolls inside the container, not the page.
  Widget _connectedScaffold(GsConnection conn) {
    // Search now lives pinned inside the list panel below, so the fixed controls are just the
    // header + add-a-sheet. They carry the page-level header inset; the list panel below carries
    // the matching body inset, so both start at the same x on every band.
    final controls = Padding(
      key: googleSheetsConnectHeaderKey,
      padding: context.workforceHeaderPadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _pageHeader(conn, true),
          const SizedBox(height: AppSpacing.lg),
          _addSheetSection(conn),
        ],
      ),
    );
    return LayoutBuilder(
      builder: (context, c) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // The top controls never take more than ~60% of the canvas; on a very short (landscape)
          // viewport that can't fit them, they scroll instead of overflowing — the list panel below
          // always keeps room.
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: c.maxHeight * 0.6),
            child: SingleChildScrollView(child: controls),
          ),
          Expanded(child: _sheetsPanel(conn)),
        ],
      ),
    );
  }

  // In-body page header: title + connected status on the left, Sync now / Disconnect on the right.
  // No back button — the navbar (rail on desktop, bottom bar on mobile) handles navigation. The actions
  // stay right-aligned and collapse to icons on compact (≤900, where the nav goes mobile) via
  // forceIconOnly, so they never crowd the title.
  Widget _pageHeader(GsConnection? conn, bool connected) {
    final colors = context.colors;
    final compact = context.isCompact;
    final titleBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                'Connect Google Sheets',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: context.pageTitleSize,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            if (connected) ...[
              const SizedBox(width: AppSpacing.sm),
              _connectedPill(),
            ],
          ],
        ),
        if (connected)
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Text(
              'Connected as ${conn!.accountEmail ?? 'your Google account'}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12.5,
                height: 1.35,
              ),
            ),
          ),
      ],
    );
    final actions = connected
        ? <Widget>[
            AppButton(
              label: _disconnecting ? 'Disconnecting…' : 'Disconnect',
              icon: Icons.link_off_rounded,
              variant: AppButtonVariant.secondary,
              loading: _disconnecting,
              forceIconOnly: compact,
              onPressed: _disconnect,
            ),
            AppButton(
              label: _syncingAll ? 'Syncing…' : 'Sync now',
              icon: Icons.sync_rounded,
              loading: _syncingAll,
              forceIconOnly: compact,
              onPressed: conn!.bindings.isEmpty ? null : _syncAll,
            ),
          ]
        : const <Widget>[];
    // Actions stay right-aligned (PageHeaderRow) — labelled on desktop, collapsed to icons on
    // compact via forceIconOnly — never stacked under the title.
    return PageHeaderRow(title: titleBlock, actions: actions);
  }

  // ── Not connected: a Connect panel + a "How it works" panel that fill the canvas ────────────────
  List<Widget> _notConnectedBody() {
    final connectPanel = _connectPanel();
    final howPanel = _howItWorksPanel();
    if (context.isCompact) {
      return [connectPanel, const SizedBox(height: AppSpacing.lg), howPanel];
    }
    return [
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: connectPanel),
          const SizedBox(width: AppSpacing.lg),
          Expanded(child: howPanel),
        ],
      ),
    ];
  }

  Widget _connectPanel() {
    final reconnect =
        _conn?.status == 'token_expired' || _conn?.status == 'revoked';
    return FormSection(
      title: 'Connect your Google account',
      icon: Icons.link_rounded,
      subtitle: 'Authorize once (read-only), then add sheets to sync.',
      children: [
        _statusBanner(),
        const SizedBox(height: AppSpacing.lg),
        AppButton(
          label: _oauthStarting
              ? 'Opening Google…'
              : (reconnect ? 'Reconnect Google' : 'Connect Google account'),
          iconWidget: const GoogleSheetsBadge(size: 22, iconSize: 13),
          fullWidth: true,
          loading: _oauthStarting || _oauthCompleting,
          keepLabelOnMobile: true,
          onPressed: _conn?.googleConfigured == false
              ? null
              : () => _loginWithGoogle(),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          'Anvatrix reads new rows from the sheets you choose — and, only if you turn on push-back, '
          'writes CRM status into a few added columns. Disconnect any time.',
          style: TextStyle(
            color: context.colors.textSecondary,
            fontSize: 12,
            height: 1.4,
          ),
        ),
      ],
    );
  }

  Widget _howItWorksPanel() => FormSection(
    title: 'How it works',
    icon: Icons.auto_awesome_rounded,
    subtitle: 'Four steps — then new rows arrive in Leads on their own.',
    children: [
      _step(
        1,
        'Connect your Google account',
        'A secure Google sign-in — read-only by default.',
      ),
      _step(
        2,
        'Pick a sheet & the tab',
        'Paste a link or browse, then choose the tab that holds your leads.',
      ),
      _step(
        3,
        'Map the columns',
        'Tell us which column is Name, Phone, Email… exactly like importing a CSV.',
      ),
      _step(
        4,
        'New rows auto-sync',
        'Every few minutes new rows appear in Leads — nothing manual, even at 10,000+ rows.',
        last: true,
      ),
    ],
  );

  Widget _step(int n, String title, String body, {bool last = false}) {
    final colors = context.colors;
    return Padding(
      padding: EdgeInsets.only(bottom: last ? 0 : AppSpacing.md),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 26,
            height: 26,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _sheetsGreen.withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            child: Text(
              '$n',
              style: const TextStyle(
                color: _sheetsGreen,
                fontWeight: FontWeight.w800,
                fontSize: 12.5,
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w700,
                    fontSize: 13.5,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  body,
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontSize: 12.5,
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusBanner() {
    final colors = context.colors;
    final status = _conn?.status;
    final expired = status == 'token_expired' || status == 'revoked';
    final color = expired ? AppColors.error : AppColors.warning;
    final icon = expired
        ? Icons.error_outline_rounded
        : Icons.radio_button_unchecked_rounded;
    final msg = expired
        ? 'Google access expired — leads have stopped syncing. Reconnect your Google account below.'
        : 'Not connected yet. Connect your Google account to sync sheets into Leads.';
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
              msg,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // The (filtered) connected sheets. All bindings are already in memory; the scroll listener just
  // reveals the next [_pageSize] as the user nears the bottom (mirrors the Users list windowing).
  List<GsBinding> _filteredBindings() {
    final conn = _conn;
    if (conn == null) return const [];
    final q = _sheetQuery.trim().toLowerCase();
    if (q.isEmpty) return conn.bindings;
    return conn.bindings
        .where((b) => b.displayTitle.toLowerCase().contains(q))
        .toList();
  }

  void _onListScroll() {
    if (!_listScrollCtrl.hasClients) return;
    final pos = _listScrollCtrl.position;
    final total = _filteredBindings().length;
    if (pos.pixels >= pos.maxScrollExtent - 400 && _visibleCount < total) {
      setState(
        () => _visibleCount = (_visibleCount + _pageSize).clamp(0, total),
      );
    }
  }

  void _onSheetSearchChanged(String v) {
    setState(() {
      _sheetQuery = v;
      _visibleCount =
          _pageSize; // a new query restarts the infinite-scroll window
    });
  }

  // The connected-sheets list in its OWN white, uniform container — the search is pinned at the top
  // and the cards scroll cleanly beneath it (clipped, so they never peek behind the search), revealing
  // 50 more as the bottom is reached.
  Widget _sheetsPanel(GsConnection conn) {
    final colors = context.colors;
    final filtered = _filteredBindings();

    final Widget body;
    if (conn.bindings.isEmpty) {
      body = Center(child: _noSheetsHint());
    } else {
      final visibleCount = _visibleCount.clamp(0, filtered.length);
      final hasMore = visibleCount < filtered.length;
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Pinned search header — never scrolls; the clipped list below keeps cards from peeking behind it.
          Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: FilterToolbar(
              searchController: _sheetSearchCtrl,
              searchHint: 'Search connected sheets',
              onSearchChanged: _onSheetSearchChanged,
            ),
          ),
          Divider(height: 1, thickness: 1, color: colors.softBorder),
          Expanded(
            child: filtered.isEmpty
                ? Center(child: _noSheetMatchHint())
                : Scrollbar(
                    controller: _listScrollCtrl,
                    child: ListView.separated(
                      controller: _listScrollCtrl,
                      padding: const EdgeInsets.all(AppSpacing.md),
                      itemCount: visibleCount + (hasMore ? 1 : 0),
                      separatorBuilder: (_, _) =>
                          const SizedBox(height: AppSpacing.md),
                      itemBuilder: (ctx, i) {
                        if (i >= visibleCount) {
                          return const Padding(
                            padding: EdgeInsets.symmetric(
                              vertical: AppSpacing.lg,
                            ),
                            child: Center(child: BrandLoadingView(size: 28)),
                          );
                        }
                        final b = filtered[i];
                        return _SheetCard(
                          key: ValueKey(b.id),
                          binding: b,
                          onTap: () => _openEditor(binding: b),
                        );
                      },
                    ),
                  ),
          ),
        ],
      );
    }

    return Padding(
      key: googleSheetsConnectBodyKey,
      padding: context.workforceBodyPadding,
      child: Container(
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(color: colors.softBorder),
          boxShadow: colors.isDark ? null : AppShadow.sm,
        ),
        clipBehavior: Clip.antiAlias,
        child: body,
      ),
    );
  }

  Widget _connectedPill() => const AppChip(
    label: 'Connected',
    variant: AppChipVariant.success,
    icon: Icons.check_circle_rounded,
  );

  Widget _addSheetSection(GsConnection conn) {
    final compact = context.isCompact;
    final field = AppTextField(
      controller: _urlCtrl,
      label: 'Paste your Google Sheet link…',
      icon: Icons.link_rounded,
      inputFormatters: [LengthLimitingTextInputFormatter(2000)],
    );
    final loadBtn = AppButton(
      label: _loadingSheet ? 'Opening…' : 'Load sheet',
      icon: Icons.open_in_new_rounded,
      variant: AppButtonVariant.secondary,
      loading: _loadingSheet,
      fullWidth: compact,
      keepLabelOnMobile: true,
      onPressed: _loadSheetAndOpenDialog,
    );
    return FormSection(
      title: conn.bindings.isEmpty ? 'Add a sheet' : 'Add another sheet',
      icon: Icons.add_link_rounded,
      subtitle:
          'Paste a Google Sheet link, then pick the tab and map the columns.',
      children: [
        if (compact) ...[
          field,
          const SizedBox(height: AppSpacing.md),
          loadBtn,
        ] else
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(child: field),
              const SizedBox(width: AppSpacing.sm),
              loadBtn,
            ],
          ),
      ],
    );
  }

  // Plain content — its container is the scroll panel in [_sheetsPanel].
  Widget _noSheetsHint() {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const GoogleSheetsBadge(size: 46, iconSize: 27),
          const SizedBox(height: AppSpacing.md),
          Text(
            'No sheets connected yet',
            style: TextStyle(
              color: colors.textPrimary,
              fontWeight: FontWeight.w700,
              fontSize: 14.5,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Add a sheet above to start syncing new rows into Leads.',
            textAlign: TextAlign.center,
            style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
          ),
        ],
      ),
    );
  }

  // Empty-results state (search matched nothing) — plain content; the panel supplies the container.
  Widget _noSheetMatchHint() {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.search_off_rounded, size: 34, color: colors.textTertiary),
          const SizedBox(height: AppSpacing.sm),
          Text(
            'No sheets match your search',
            style: TextStyle(
              color: colors.textSecondary,
              fontWeight: FontWeight.w600,
              fontSize: 13,
            ),
          ),
        ],
      ),
    );
  }

  // ── Shared notices ──────────────────────────────────────────────────────────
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

// ── One connected-sheet card (hover-lift; tap → editor dialog) ─────────────────
class _SheetCard extends StatefulWidget {
  const _SheetCard({super.key, required this.binding, required this.onTap});

  final GsBinding binding;
  final VoidCallback onTap;

  @override
  State<_SheetCard> createState() => _SheetCardState();
}

class _SheetCardState extends State<_SheetCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final b = widget.binding;
    // No leading icon on these dense title-row pills — the label carries the
    // state and the cluster must stay narrow enough for a 320px title row.
    final (AppChipVariant pillVariant, String pillLabel) = switch (b.status) {
      'active' => (AppChipVariant.success, 'Syncing'),
      'paused' => (AppChipVariant.warning, 'Paused'),
      'error' => (AppChipVariant.danger, 'Error'),
      _ => (AppChipVariant.neutral, b.status),
    };
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: AppDuration.hover,
          curve: AppCurve.standard,
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(AppRadius.lg),
            border: Border.all(
              color: _hover
                  ? _sheetsGreen.withValues(alpha: 0.35)
                  : colors.softBorder,
            ),
            boxShadow: colors.isDark
                ? null
                : (_hover ? AppShadow.cardHover : AppShadow.sm),
          ),
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const GoogleSheetsBadge(size: 42, iconSize: 24),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              b.displayTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: colors.textPrimary,
                                fontWeight: FontWeight.w700,
                                fontSize: 14.5,
                              ),
                            ),
                          ),
                          if (b.isDefault) ...[
                            const SizedBox(width: AppSpacing.sm),
                            const AppChip(
                              label: 'Default',
                              variant: AppChipVariant.info,
                              dense: true,
                            ),
                          ],
                          const SizedBox(width: AppSpacing.sm),
                          AppChip(
                            label: pillLabel,
                            variant: pillVariant,
                            dense: true,
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '${b.sheetTitle} · ${b.lastRowsRead} rows · last synced ${_gsAgo(b.lastSyncedAt)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.textSecondary,
                          fontSize: 12,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      Wrap(
                        spacing: AppSpacing.xs,
                        runSpacing: AppSpacing.xs,
                        children: [
                          AppChip(
                            label: '${b.columnCount} columns mapped',
                            dense: true,
                          ),
                          AppChip(
                            label: b.status == 'paused'
                                ? 'Auto-sync off'
                                : 'Auto-sync on',
                            dense: true,
                          ),
                          const AppChip(label: 'Opt-in required', dense: true),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 20,
                  color: colors.textTertiary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ── Per-sheet editor: add a new sheet OR edit an existing one (compact centered dialog) ─────────────
class _SheetEditorDialog extends StatefulWidget {
  const _SheetEditorDialog({
    required this.api,
    required this.conn,
    required this.onChanged,
    required this.onReconnectWrite,
    this.binding,
    this.addSpreadsheet,
    this.addUrl,
  });

  final GoogleSheetsConnectApi api;
  final GsConnection conn;
  final void Function(GsConnection) onChanged;
  final VoidCallback onReconnectWrite;
  final GsBinding? binding; // null = add mode
  final GsSpreadsheet? addSpreadsheet;
  final String? addUrl;

  @override
  State<_SheetEditorDialog> createState() => _SheetEditorDialogState();
}

class _SheetEditorDialogState extends State<_SheetEditorDialog> {
  final _headerRowCtrl = TextEditingController(text: '1');
  late final bool _addMode;
  GsBinding? _b; // edit mode: the live binding (refreshed after each action)

  List<GsTab> _tabs = const [];
  String? _selectedTab;
  List<String> _headers = const [];
  final Map<String, String> _columnMap = {};
  bool _lawfulAck = false;

  bool _loadingHeaders = false;
  bool _saving = false;
  bool _removing = false;
  bool _syncing = false;
  bool _pausing = false;
  bool _togglingOutbound = false;

  String get _url =>
      _addMode ? (widget.addUrl ?? '') : (_b?.spreadsheetUrl ?? '');

  @override
  void initState() {
    super.initState();
    _addMode = widget.binding == null;
    if (_addMode) {
      _tabs = widget.addSpreadsheet?.tabs ?? const [];
      _selectedTab = _tabs.isNotEmpty ? _tabs.first.title : null;
      if (_selectedTab != null) _loadHeaders(guess: true);
    } else {
      _b = widget.binding;
      _selectedTab = _b!.sheetTitle;
      _headerRowCtrl.text = '${_b!.headerRow}';
      _loadHeaders(guess: false);
    }
  }

  @override
  void dispose() {
    _headerRowCtrl.dispose();
    super.dispose();
  }

  GsBinding? _findBinding(GsConnection c, String id) {
    for (final b in c.bindings) {
      if (b.id == id) return b;
    }
    return null;
  }

  Future<void> _loadHeaders({required bool guess}) async {
    final tab = _selectedTab;
    if (tab == null) return;
    final hr = int.tryParse(_headerRowCtrl.text.trim()) ?? 1;
    setState(() => _loadingHeaders = true);
    try {
      final headers = await widget.api.headers(
        url: _url,
        tab: tab,
        headerRow: hr,
      );
      if (!mounted) return;
      setState(() {
        _headers = headers;
        _columnMap.clear();
        for (final h in headers) {
          final prior = _addMode ? null : _b!.columnMap[h];
          _columnMap[h] = prior ?? (guess ? _gsGuessField(h) : 'skip');
        }
        _loadingHeaders = false;
      });
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _loadingHeaders = false);
      AppSnack.error(context, _gsErrMsg(e));
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingHeaders = false);
      AppSnack.error(context, 'Could not read the sheet columns.');
    }
  }

  Map<String, String> _mappedFields() {
    final m = <String, String>{};
    for (final e in _columnMap.entries) {
      if (e.value != 'skip' && e.value.isNotEmpty) m[e.key] = e.value;
    }
    return m;
  }

  Future<void> _save() async {
    final tab = _selectedTab;
    if (tab == null) {
      AppSnack.warning(context, 'Pick the tab that holds your leads.');
      return;
    }
    final mapped = _mappedFields();
    final fields = mapped.values.toSet();
    if (!fields.contains('phone') && !fields.contains('email')) {
      AppSnack.warning(
        context,
        'Map at least a Phone or an Email column — a lead needs a way to reach them.',
      );
      return;
    }
    if (_addMode && !_lawfulAck) {
      AppSnack.warning(
        context,
        'Please confirm you have a lawful basis to contact these people.',
      );
      return;
    }
    setState(() => _saving = true);
    try {
      final hr = int.tryParse(_headerRowCtrl.text.trim()) ?? 1;
      final conn = await widget.api.saveBinding(
        url: _url,
        sheetTitle: tab,
        columnMap: mapped,
        headerRow: hr,
      );
      if (!mounted) return;
      widget.onChanged(conn);
      // Snack BEFORE pop — AppSnack attaches to the ROOT overlay via this context; after pop the
      // dialog's element is deactivated and the toast is silently dropped.
      AppSnack.success(
        context,
        _addMode
            ? 'Syncing started. New rows from this sheet appear in Leads within a few minutes.'
            : 'Mapping updated.',
        title: _addMode ? 'Sheet connected' : 'Saved',
      );
      Navigator.of(context).pop();
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      AppSnack.error(context, _gsErrMsg(e));
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      AppSnack.error(context, 'Could not save this sheet.');
    }
  }

  Future<void> _syncNow() async {
    final b = _b;
    if (b == null || _syncing) return;
    setState(() => _syncing = true);
    try {
      final conn = await widget.api.syncNowBinding(b.id);
      if (!mounted) return;
      widget.onChanged(conn);
      final nb =
          _findBinding(conn, b.id) ?? b; // b is the captured (non-null) binding
      setState(() {
        _b = nb;
        _syncing = false;
      });
      AppSnack.success(
        context,
        'Sync run: ${nb.lastRowsRead} rows read · ${nb.lastLeadsAdded} added · ${nb.lastRowsSkipped} skipped.',
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _syncing = false);
      AppSnack.error(
        context,
        e is DioException ? _gsErrMsg(e) : 'Could not run the sync.',
      );
    }
  }

  Future<void> _togglePause(bool paused) async {
    final b = _b;
    if (b == null || _pausing) return;
    setState(() => _pausing = true);
    try {
      final conn = await widget.api.setPaused(bindingId: b.id, paused: paused);
      if (!mounted) return;
      widget.onChanged(conn);
      setState(() {
        _b = _findBinding(conn, b.id) ?? _b;
        _pausing = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _pausing = false);
      AppSnack.error(
        context,
        e is DioException ? _gsErrMsg(e) : 'Could not change auto-sync.',
      );
    }
  }

  Future<void> _setOutbound({required bool enabled, bool? includeOwner}) async {
    final b = _b;
    if (b == null || _togglingOutbound) return;
    setState(() => _togglingOutbound = true);
    try {
      final conn = await widget.api.setOutbound(
        bindingId: b.id,
        enabled: enabled,
        includeOwner: includeOwner,
      );
      if (!mounted) return;
      widget.onChanged(conn);
      setState(() {
        _b = _findBinding(conn, b.id) ?? _b;
        _togglingOutbound = false;
      });
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _togglingOutbound = false);
      final code = e.response?.data is Map
          ? (e.response?.data as Map)['error']?.toString()
          : null;
      if (e.response?.statusCode == 409 && code == 'insufficient_scope') {
        AppSnack.info(
          context,
          "Google's next screen asks to let the CRM edit your spreadsheets — that's required to write CRM "
          'status back. Anvatrix only ever touches its own added columns.',
          title: 'Reconnect to enable write-back',
        );
        Navigator.of(
          context,
        ).pop(); // the reconnect navigates away (web _self); reopen the sheet after
        widget.onReconnectWrite();
      } else {
        AppSnack.error(context, _gsErrMsg(e));
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _togglingOutbound = false);
      AppSnack.error(context, 'Could not change push-back.');
    }
  }

  Future<void> _remove() async {
    final b = _b;
    if (b == null || _removing) return;
    final confirmation = await showAppConfirm(
      context,
      title: 'Remove this sheet?',
      message:
          'New rows from "${b.displayTitle}" will stop syncing. Leads already imported stay in your CRM.',
      confirmLabel: 'Remove',
      cancelLabel: 'Keep',
      danger: true,
      icon: Icons.delete_outline_rounded,
    );
    if (!confirmation.confirmed || !mounted) return;
    setState(() => _removing = true);
    try {
      final conn = await widget.api.removeBinding(b.id);
      if (!mounted) return;
      widget.onChanged(conn);
      AppSnack.success(context, 'Sheet removed.'); // before pop (see _save)
      Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() => _removing = false);
      AppSnack.error(
        context,
        e is DioException ? _gsErrMsg(e) : 'Could not remove the sheet.',
      );
    }
  }

  String _tabLabel(GsTab t) {
    final sid = widget.addSpreadsheet?.spreadsheetId;
    final already =
        sid != null &&
        widget.conn.bindings.any(
          (b) => b.spreadsheetId == sid && b.sheetTitle == t.title,
        );
    return already ? '${t.title}  (already connected)' : t.title;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final screenW = MediaQuery.sizeOf(context).width;
    final screenH = MediaQuery.sizeOf(context).height;
    final inset = context.isCompact ? 12.0 : 32.0;
    // A plain Dialog (NOT AlertDialog) — AlertDialog measures its content's intrinsic size, which the
    // LayoutBuilder/searchable-select descendants can't provide. A definite width keeps the stretched
    // column happy; the scroll view caps at 86% height and scrolls when the mapping is long.
    final width = (screenW - inset * 2).clamp(280.0, 560.0);
    return Dialog(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      insetPadding: EdgeInsets.symmetric(horizontal: inset, vertical: 24),
      child: SizedBox(
        width: width,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: screenH * 0.86),
          child: HrmsClaySurface(
            radius: AppRadius.lg,
            clip: Clip.antiAlias,
            child: SingleChildScrollView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _titleBar(colors),
                  Divider(height: 1, color: colors.softBorder),
                  Padding(
                    padding: const EdgeInsets.all(AppSpacing.lg),
                    child: _bodyColumn(colors),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _titleBar(AppPalette colors) => Padding(
    padding: const EdgeInsets.fromLTRB(
      AppSpacing.lg,
      AppSpacing.md,
      AppSpacing.sm,
      AppSpacing.md,
    ),
    child: Row(
      children: [
        const GoogleSheetsBadge(size: 34, iconSize: 20),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _addMode ? 'Connect a sheet' : (_b?.displayTitle ?? 'Sheet'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 15,
                  color: colors.textPrimary,
                ),
              ),
              if (!_addMode && (_b?.spreadsheetUrl ?? '').isNotEmpty)
                Text(
                  _b!.spreadsheetUrl!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: colors.textTertiary),
                ),
            ],
          ),
        ),
        IconButton(
          icon: const Icon(Icons.close_rounded),
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    ),
  );

  Widget _bodyColumn(AppPalette colors) {
    final b = _b;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_addMode && _tabs.isNotEmpty) ...[
          AppSearchableSelect<String>(
            value: _selectedTab ?? _tabs.first.title,
            label: 'Tab',
            icon: Icons.tab_outlined,
            items: [
              for (final t in _tabs)
                AppSearchableItem<String>(
                  t.title,
                  _tabLabel(t),
                  icon: Icons.tab_outlined,
                ),
            ],
            onChanged: (v) async {
              if (v == null) return;
              setState(() => _selectedTab = v);
              await _loadHeaders(guess: true);
            },
          ),
          const SizedBox(height: AppSpacing.md),
        ],
        Row(
          children: [
            Expanded(
              child: Text(
                'Header row',
                style: TextStyle(
                  color: colors.textPrimary,
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
              ),
            ),
            SizedBox(
              width: 96,
              child: AppTextField(
                controller: _headerRowCtrl,
                label: 'Row',
                icon: Icons.table_rows_outlined,
                keyboardType: TextInputType.number,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(2),
                ],
                onSubmitted: (_) => _loadHeaders(guess: _addMode),
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.lg),
        if (_loadingHeaders)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: AppSpacing.xl),
            child: Center(child: BrandLoadingView(message: 'Reading columns…')),
          )
        else if (_headers.isEmpty)
          _hint(
            colors,
            'No columns found in this tab. Check the header row number above.',
          )
        else ...[
          Text(
            'Map your columns',
            style: TextStyle(
              color: colors.textPrimary,
              fontWeight: FontWeight.w800,
              fontSize: 14,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            'Tell us which sheet column holds each lead detail. Map at least a phone or email.',
            style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
          ),
          const SizedBox(height: AppSpacing.md),
          for (final h in _headers) _mapRow(h, colors),
        ],
        if (_addMode && _headers.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.sm),
          _lawfulTile(colors),
        ],
        const SizedBox(height: AppSpacing.lg),
        AppButton(
          label: _saving
              ? (_addMode ? 'Starting…' : 'Saving…')
              : (_addMode ? 'Start syncing' : 'Save changes'),
          icon: _addMode ? Icons.play_arrow_rounded : Icons.check_rounded,
          fullWidth: true,
          loading: _saving,
          keepLabelOnMobile: true,
          onPressed: (_loadingHeaders || _headers.isEmpty) ? null : _save,
        ),
        if (!_addMode && b != null) ...[
          const SizedBox(height: AppSpacing.lg),
          Divider(color: colors.softBorder),
          const SizedBox(height: AppSpacing.md),
          _pauseRow(colors, b),
          const SizedBox(height: AppSpacing.md),
          AppButton(
            label: _syncing ? 'Syncing…' : 'Sync now',
            icon: Icons.sync_rounded,
            variant: AppButtonVariant.secondary,
            fullWidth: true,
            loading: _syncing,
            keepLabelOnMobile: true,
            onPressed: b.status == 'paused' ? null : _syncNow,
          ),
          const SizedBox(height: AppSpacing.lg),
          _outboundSection(colors, b),
          const SizedBox(height: AppSpacing.lg),
          AppButton(
            label: _removing ? 'Removing…' : 'Remove this sheet',
            icon: Icons.delete_outline_rounded,
            variant: AppButtonVariant.danger,
            fullWidth: true,
            loading: _removing,
            keepLabelOnMobile: true,
            onPressed: _remove,
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            'Leads already imported stay in your CRM.',
            textAlign: TextAlign.center,
            style: TextStyle(color: colors.textSecondary, fontSize: 11.5),
          ),
        ],
      ],
    );
  }

  Widget _mapRow(String header, AppPalette colors) {
    final value = _columnMap[header] ?? 'skip';
    // MediaQuery (not LayoutBuilder) — this lives inside a Dialog whose ancestors must not need
    // intrinsic sizing. Stack header-over-dropdown only on a narrow phone.
    final stack = MediaQuery.sizeOf(context).width < 380;
    final label = Text(
      header,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: colors.textPrimary,
        fontWeight: FontWeight.w600,
        fontSize: 13.5,
      ),
    );
    // Searchable per §2.8 ("import mapping dropdowns are searchable") — the 16
    // field targets filter as you type, exactly like the CSV import wizard.
    final dropdown = AppSearchableSelect<String>(
      value: value,
      label: 'CRM field',
      showLabel: false,
      searchHint: 'Search fields...',
      items: [
        for (final f in kGsFieldOptions) AppSearchableItem<String>(f.$1, f.$2),
      ],
      onChanged: (v) => setState(() => _columnMap[header] = v ?? 'skip'),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.md),
      child: stack
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [label, const SizedBox(height: 6), dropdown],
            )
          : Row(
              children: [
                Expanded(child: label),
                const SizedBox(width: AppSpacing.md),
                SizedBox(width: 168, child: dropdown),
              ],
            ),
    );
  }

  Widget _lawfulTile(AppPalette colors) => InkWell(
    onTap: () => setState(() => _lawfulAck = !_lawfulAck),
    borderRadius: BorderRadius.circular(AppRadius.md),
    child: Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(
          color: _lawfulAck
              ? AppColors.primary.withValues(alpha: 0.4)
              : colors.softBorder,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Checkbox(
            value: _lawfulAck,
            onChanged: (v) => setState(() => _lawfulAck = v ?? false),
          ),
          const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: Text(
              'I confirm we have a lawful basis (consent or a legitimate business relationship) to contact the '
              'people in this sheet. Leads sync in WITHOUT WhatsApp marketing consent until they opt in.',
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12.5,
                height: 1.45,
              ),
            ),
          ),
        ],
      ),
    ),
  );

  Widget _pauseRow(AppPalette colors, GsBinding b) {
    final paused = b.status == 'paused';
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Auto-sync',
                style: TextStyle(
                  color: colors.textPrimary,
                  fontWeight: FontWeight.w700,
                  fontSize: 13.5,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                paused
                    ? 'Paused — new rows are not syncing.'
                    : 'On — new rows sync automatically every few minutes.',
                style: TextStyle(color: colors.textSecondary, fontSize: 12),
              ),
            ],
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        _pausing
            ? const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Switch(value: !paused, onChanged: (v) => _togglePause(!v)),
      ],
    );
  }

  // D117 — the CRM→Sheet push-back section (opt-in, default OFF), now per-binding.
  Widget _outboundSection(AppPalette colors, GsBinding b) {
    final available = widget.conn.outboundAvailable;
    final on = b.outboundEnabled;
    final cadence = (widget.conn.pollIntervalSeconds / 60).round();
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(
          color: on ? _sheetsGreen.withValues(alpha: 0.35) : colors.softBorder,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Push CRM status back to your sheet',
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontWeight: FontWeight.w700,
                        fontSize: 13.5,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      available
                          ? (on
                                ? 'On — CRM status is mirrored into reserved columns within ~$cadence min.'
                                : 'Off — the CRM is not writing to your sheet. Turn on to mirror each lead’s status.')
                          : 'Not enabled on the server yet (a pending update).',
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              _togglingOutbound
                  ? const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Switch(
                      value: on,
                      onChanged: available
                          ? (v) => _setOutbound(enabled: v)
                          : null,
                    ),
            ],
          ),
          if (on) ...[
            const SizedBox(height: AppSpacing.sm),
            _inlineNote(
              colors,
              'Anvatrix adds & keeps up to date the CRM Stage / CRM Updated'
              '${b.outboundIncludeOwner ? ' / CRM Owner' : ''} columns. Anything you type there is overwritten '
              'on the next push. Your other columns are never touched.',
            ),
            const SizedBox(height: AppSpacing.sm),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Also write the assigned agent’s name (CRM Owner). Off by default — your sheet may be shared.',
                    style: TextStyle(color: colors.textSecondary, fontSize: 12),
                  ),
                ),
                Switch(
                  value: b.outboundIncludeOwner,
                  onChanged: _togglingOutbound
                      ? null
                      : (v) => _setOutbound(enabled: true, includeOwner: v),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              'Last push: ${_gsAgo(b.lastPushedAt)} · ${b.lastRowsPushed} updated'
              '${b.lastRowsUnmatched > 0 ? ' · ${b.lastRowsUnmatched} unmatched' : ''}',
              style: TextStyle(color: colors.textSecondary, fontSize: 12),
            ),
            if ((b.lastPushError ?? '').isNotEmpty) ...[
              const SizedBox(height: AppSpacing.sm),
              _inlineNote(colors, _pushErrorText(b.lastPushError!), warn: true),
            ],
          ],
        ],
      ),
    );
  }

  String _pushErrorText(String code) => switch (code) {
    'insufficient_scope' =>
      'Write-back is paused — reconnect your Google account to allow editing the sheet.',
    'quota_exceeded' =>
      'Hit Google’s rate limit — push-back will catch up shortly.',
    'sheet_not_writable' =>
      'The connected Google account does not have edit access to this sheet.',
    'token_expired' => 'Google access expired — reconnect your account.',
    _ => 'Last push error: $code',
  };

  Widget _hint(AppPalette colors, String text) => Container(
    padding: const EdgeInsets.symmetric(
      horizontal: AppSpacing.md,
      vertical: AppSpacing.md,
    ),
    decoration: BoxDecoration(
      color: colors.surfaceMuted,
      borderRadius: BorderRadius.circular(AppRadius.md),
    ),
    child: Text(
      text,
      style: TextStyle(
        color: colors.textSecondary,
        fontSize: 12.5,
        height: 1.4,
      ),
    ),
  );

  Widget _inlineNote(AppPalette colors, String text, {bool warn = false}) {
    final color = warn ? AppColors.warning : AppColors.primary;
    return Container(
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
          Icon(
            warn ? Icons.warning_amber_rounded : Icons.info_outline_rounded,
            size: 16,
            color: color,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
