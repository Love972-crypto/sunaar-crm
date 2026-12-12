import 'dart:async';

import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/date_format.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/comm_message.dart';
import '../../models/customer.dart';
import '../../models/whatsapp_template.dart';
import '../../services/customer_api.dart';
import '../../models/ai_agent.dart';
import '../../services/ai_agent_api.dart';
import '../../services/whatsapp_template_api.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/app_text_field.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/page_header.dart';
import '../../widgets/whatsapp_template_fill_sheet.dart';
import '../../widgets/whatsapp_window_chip.dart';
import 'app_shell.dart';

/// The WhatsApp conversation thread for one customer (§7.6 Day 76) — a dedicated full-screen page
/// (NOT a detail-page tab: a chat needs its own Scaffold for a bottom, keyboard-aware composer).
/// Reached via `context.push('/app/leads/:id/conversation')` from the detail header.
///
/// Composer is gated by the LIVE 24h window: free-form text while open; an approved-template picker
/// once closed. Templates with {{n}} fields open a fill dialog (pre-filled from the customer's
/// bound fields). Sends are send-then-append (no optimistic race); blocked/failed sends surface a
/// persistent banner and NEVER clear the draft.
/// The page body's own box, so a test can read the band gutter it was
/// given rather than its position on screen (`D-395`).
const Key conversationThreadKey = ValueKey<String>('conversation-thread');

class ConversationPage extends StatefulWidget {
  const ConversationPage({
    super.key,
    required this.id,
    this.name = '',
    this.initialWindow,
  });

  final String id;
  final String name;
  final WhatsappWindow? initialWindow;

  @override
  State<ConversationPage> createState() => _ConversationPageState();
}

class _ConversationPageState extends State<ConversationPage> {
  final _scroll = ScrollController();
  final _composer = TextEditingController();

  List<CommMessage> _messages = const []; // newest first
  bool _loading = true;
  String? _error;
  bool _didLoad = false;

  bool _hasMore = false;
  bool _loadingMore = false;
  WhatsappWindow? _window;

  bool _sending = false;
  String? _banner; // persistent send-blocked/failed message above the composer
  String?
  _pendingIdemKey; // reused across retries of the SAME send; cleared on a confirmed send
  bool _wasOpen =
      false; // last-seen window-open state, so the ticker can detect an open→closed lapse

  Timer? _ticker; // 30s — flips the composer mode when the window lapses
  Timer? _liveSync; // background refresh for inbound replies + delivery ticks
  bool _refreshing = false;
  bool _showScrollToLatest = false;
  // 22-Aug-2026 — AI agent state for this thread (null until loaded / when no agent is bound).
  AiConversationState? _aiState;
  bool _aiBusy = false;
  bool _scrollingToLatest = false;

  // Approved templates for the closed-window picker (loaded lazily). `_templates == null` = not
  // loaded yet; an empty list = loaded but none available. Variable templates ({{n}}) are now
  // included — their values are filled in a dialog at send time (Slice A2).
  List<WhatsAppTemplate>? _templates;
  bool _templatesLoading = false;
  String? _templatesError;
  bool _templatesForbidden = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onThreadScroll);
    _window = widget.initialWindow;
    _wasOpen = whatsappWindowOpen(_window);
    // Re-render every 30s so the composer flips to template-only the moment the window lapses. On an
    // open→closed lapse, explain the switch + keep the draft (it survives in the controller, but the
    // free-form field is gone), so the agent isn't left staring at a silently-changed composer.
    _ticker = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!mounted) return;
      final open = whatsappWindowOpen(_window);
      if (_wasOpen && !open) {
        _banner = _composer.text.trim().isNotEmpty
            ? 'The free-reply window just closed. Your draft is kept — resend it as an approved template.'
            : 'The free-reply window just closed — choose an approved template to continue.';
        _ensureTemplates();
      }
      _wasOpen = open;
      setState(() {});
    });
    _liveSync = Timer.periodic(
      const Duration(seconds: 12),
      (_) => _refresh(merge: true),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_didLoad) {
      _didLoad = true;
      _load();
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _liveSync?.cancel();
    _scroll.dispose();
    _composer.dispose();
    super.dispose();
  }

  CustomerApi get _api => context.read<CustomerApi>();

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final page = await _api.fetchMessages(widget.id);
      if (!mounted) return;
      setState(() {
        _messages = page.messages;
        _hasMore = page.hasMore;
        _window = page.window ?? _window;
        _wasOpen = whatsappWindowOpen(_window);
        _showScrollToLatest = false;
        _loading = false;
      });
      _jumpToLatest();
      unawaited(_loadAiState());
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = switch (e.response?.statusCode) {
          400 =>
            'This conversation link is invalid. Open the lead again and retry.',
          403 || 404 => "You don't have access to this conversation.",
          429 => 'Too many refreshes right now. Wait a moment and retry.',
          503 =>
            'WhatsApp messaging is not ready for this workspace. Ask an admin to finish setup.',
          _ =>
            'Could not load the conversation. Check your connection and retry.',
        };
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Something went wrong loading the conversation.';
      });
    }
  }

  /// Refetch the newest page + the live window. Manual refresh replaces the page; live sync merges
  /// so loading older history is not undone by the background poll.
  Future<void> _refresh({bool merge = false}) async {
    if (_refreshing || _loading || _loadingMore || _sending) return;
    _refreshing = true;
    try {
      final page = await _api.fetchMessages(widget.id);
      if (!mounted) return;
      setState(() {
        _messages = merge ? _mergeNewest(page.messages) : page.messages;
        _hasMore = page.hasMore;
        _window = page.window ?? _window;
        _wasOpen = whatsappWindowOpen(_window);
        _error = null;
      });
    } on DioException {
      // Keep the current thread on a refresh failure (a transient blip shouldn't blank the screen).
    } finally {
      _refreshing = false;
    }
  }

  String _messageKey(CommMessage m) {
    final ext = m.externalId;
    return ext != null && ext.trim().isNotEmpty ? 'ext:$ext' : 'id:${m.id}';
  }

  List<CommMessage> _mergeNewest(List<CommMessage> newest) {
    if (_messages.isEmpty) return newest;
    final seen = newest.map(_messageKey).toSet();
    return [
      ...newest,
      for (final old in _messages)
        if (!seen.contains(_messageKey(old))) old,
    ];
  }

  Future<void> _loadEarlier() async {
    if (_loadingMore || _messages.isEmpty) return;
    setState(() => _loadingMore = true);
    final oldest =
        _messages.last; // newest-first list → last is the oldest loaded
    try {
      final page = await _api.fetchMessages(
        widget.id,
        before: oldest.createdAt.toUtc().toIso8601String(),
        beforeId: oldest.id,
      );
      if (!mounted) return;
      setState(() {
        // Append older rows to the END (the reverse list anchors at the bottom, so the user's
        // scroll position is preserved automatically — no manual offset restore).
        _messages = [..._messages, ...page.messages];
        _hasMore = page.hasMore;
        _loadingMore = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingMore = false);
    }
  }

  void _onThreadScroll() {
    if (_scrollingToLatest || !_scroll.hasClients) return;
    final show = _scroll.offset > 120;
    if (show == _showScrollToLatest || !mounted) return;
    setState(() => _showScrollToLatest = show);
  }

  void _jumpToLatest() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.jumpTo(0); // reverse list → offset 0 is the newest
      }
    });
  }

  Future<void> _scrollToLatest() async {
    if (!_scroll.hasClients) return;
    _scrollingToLatest = true;
    if (_showScrollToLatest && mounted) {
      setState(() => _showScrollToLatest = false);
    }
    try {
      await _scroll.animateTo(
        0,
        duration: AppDuration.sheet,
        curve: AppCurve.standard,
      );
    } finally {
      _scrollingToLatest = false;
      _onThreadScroll();
    }
  }

  String _genIdemKey() =>
      'conv-${widget.id}-${DateTime.now().microsecondsSinceEpoch}';

  Future<void> _sendText() async {
    final text = _composer.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() {
      _sending = true;
      _banner = null;
    });
    final key = _pendingIdemKey ??= _genIdemKey();
    try {
      final msg = await _api.sendText(
        widget.id,
        text: text,
        idempotencyKey: key,
      );
      if (!mounted) return;
      setState(() {
        _messages = [
          msg,
          ..._messages,
        ]; // append the SERVER row once (no optimistic prepend)
        _composer.clear();
        _sending = false;
        _pendingIdemKey =
            null; // a confirmed send → the next message gets a fresh key
      });
      _jumpToLatest();
    } on WhatsAppSendException catch (e) {
      if (!mounted) return;
      // The window can lapse between render and send — switch to the picker, keep the draft.
      if (e.kind == 'blocked' && e.reason == 'whatsapp_window_expired') {
        setState(() {
          _sending = false;
          _window = const WhatsappWindow(open: false); // force template mode
          _wasOpen = false;
          _banner =
              'The free-reply window just closed — choose an approved template to continue.';
        });
        _ensureTemplates();
        return;
      }
      setState(() {
        _sending = false;
        _banner = _humanReason(
          e,
        ); // NEVER clear the typed text on a blocked/failed send
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        _banner = "Couldn't send — check your connection and tap Send again.";
      });
    }
  }

  Future<void> _sendTemplate(
    WhatsAppTemplate t, {
    WaTemplateSendInput? input,
  }) async {
    if (_sending) return;
    setState(() {
      _sending = true;
      _banner = null;
    });
    final key = _pendingIdemKey ??= _genIdemKey();
    // MARKETING templates are promo; UTILITY/AUTHENTICATION are transactional (drives the gate's
    // consent category) — derived from the template, never asked of the agent.
    final messageType = t.category == 'MARKETING' ? 'promo' : 'transactional';
    try {
      final msg = await _api.sendTemplate(
        widget.id,
        templateName: t.name,
        language: t.language,
        messageType: messageType,
        params: input?.positionalParams(t),
        namedParams: input?.namedParams(t),
        headerParam: input?.headerValue,
        headerMediaUrl: input?.headerMediaUrl,
        headerLocation: input?.location,
        buttonParams: input?.buttonParams(t),
        idempotencyKey: key,
      );
      if (!mounted) return;
      // The send route returns no body text → show the template body with the values just sent
      // substituted, so the bubble reads like the real message.
      final shownBody = input == null
          ? t.body
          : waFillTemplate(t.body, input.previewValues(t));
      setState(() {
        _messages = [
          CommMessage(
            id: msg.externalId ?? msg.id,
            direction: CommDirection.outbound,
            status: msg.status,
            createdAt: msg.createdAt,
            content: shownBody,
            externalId: msg.externalId,
          ),
          ..._messages,
        ];
        _sending = false;
        _pendingIdemKey = null;
      });
      _jumpToLatest();
    } on WhatsAppSendException catch (e) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        _banner = _humanReason(e);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        _banner = "Couldn't send — check your connection and tap Send again.";
      });
    }
  }

  // ---- Template fill (Slice A2; 22-Aug-2026 named variables / media / location / buttons) ----

  /// Pick → fill → send. A template that needs nothing sends immediately; otherwise the shared
  /// fill sheet opens with every bound variable pre-filled from the contact, the media header,
  /// the location pin and the button inputs — with a live preview — before sending.
  Future<void> _openTemplateFill(WhatsAppTemplate t) async {
    if (!t.needsSendInput) {
      await _sendTemplate(t);
      return;
    }
    final keys = [
      if (t.headerFillKey != null) t.headerFillKey!,
      ...t.bodyVariables,
    ];
    // Best-effort: resolve bound fields from the customer's data to pre-fill the inputs.
    final prefill = <String, String>{};
    try {
      final c = (await _api.getDetail(widget.id)).customer;
      for (final k in keys) {
        final binding = t.variableMap?[k];
        final v = binding == null ? null : _resolveBinding(binding, c);
        if (v != null && v.trim().isNotEmpty) prefill[k] = v.trim();
      }
    } catch (_) {
      /* fall back to manual entry */
    }
    if (!mounted) return;
    final input = await showWhatsAppTemplateFillSheet(
      context,
      template: t,
      prefill: prefill,
    );
    if (input != null) await _sendTemplate(t, input: input);
  }

  /// Resolve a template binding to the customer's value. '__manual__'/unknown → null (agent types).
  String? _resolveBinding(String binding, Customer c) {
    if (binding == '__manual__') return null;
    if (binding.startsWith('cf:')) {
      return _fmtValue(c.customFields[binding.substring(3)]);
    }
    final names = _splitName(c.name);
    switch (binding) {
      case 'name':
        return c.name;
      case 'first_name':
        return names.first;
      case 'last_name':
        return names.last;
      case 'phone':
        return c.phone;
      case 'email':
        return c.email;
      case 'city':
        return c.city;
      case 'dob':
        return _fmtDate(c.dob);
      case 'doa':
        return _fmtDate(c.doa);
      case 'gender':
        return c.gender;
      case 'marital_status':
        return c.maritalStatus;
      case 'lifecycle_stage':
        return c.lifecycleStage;
      case 'temperature':
        return c.temperature;
    }
    return null;
  }

  ({String first, String last}) _splitName(String name) {
    final parts = name
        .trim()
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .toList();
    return (
      first: parts.isEmpty ? '' : parts.first,
      last: parts.length <= 1 ? '' : parts.skip(1).join(' '),
    );
  }

  String? _fmtDate(DateTime? d) {
    final s = formatDate(d);
    return s.isEmpty ? null : s;
  }

  String? _fmtValue(dynamic v) {
    if (v == null) return null;
    if (v is bool) return v ? 'Yes' : 'No';
    if (v is List) return v.join(', ');
    return v.toString();
  }

  // Maps a compliance-gate / template reason code to a human sentence. Returns null for an
  // unknown/absent reason so each caller picks its own fallback. SHARED by the live-send banner
  // (_humanReason) and the persisted blocked-bubble tooltip (_statusTick) so the two never drift.
  static String? _blockReasonText(String? reason) {
    switch (reason) {
      case 'do_not_contact':
        return 'This contact is on the do-not-contact list.';
      case 'no_phone':
        return 'This contact has no phone number on file.';
      case 'opted_out':
        return "This contact hasn't opted in to WhatsApp messages.";
      case 'consent_expired':
        return "This contact's consent has expired — re-confirm before messaging.";
      case 'quiet_hours':
        return "It's quiet hours for this contact — try again later.";
      case 'frequency_cap':
        return 'Daily message limit reached for this contact.';
      case 'whatsapp_window_expired':
        return 'The free-reply window closed — send an approved template instead.';
      case 'template_not_approved':
        return "That template isn't approved yet — pick another.";
      case 'template_not_found':
        return 'That template no longer exists — pick another.';
      case 'template_params_mismatch':
        return 'Some template values are missing — fill every field and try again.';
      case 'header_location_required':
        return 'This template needs a location pin — add it and try again.';
      case 'invalid_media_url':
        return 'That media file could not be used — upload it again.';
      case 'template_value_invalid':
        return 'One of the template values is invalid — check the lengths and try again.';
      case 'invalid_body':
        return 'One of the values is invalid or too long — shorten it and try again.';
    }
    return null;
  }

  String _humanReason(WhatsAppSendException e) {
    if (e.kind == 'not_configured') {
      return "WhatsApp isn't set up for your workspace yet — ask an admin to connect it.";
    }
    if (e.kind == 'not_found') {
      return "You don't have access to this conversation.";
    }
    if (e.kind == 'rate_limited') {
      return 'Too many messages just now — wait a moment and try again.';
    }
    // 502 / unknown: a failed row was logged server-side, so it's safe to say it did NOT go out.
    return _blockReasonText(e.reason) ??
        "Couldn't send — the message was NOT delivered. Try again.";
  }

  Future<void> _ensureTemplates() async {
    if (!mounted || _templates != null || _templatesLoading) return;
    setState(() {
      _templatesLoading = true;
      _templatesError = null;
      _templatesForbidden = false;
    });
    try {
      final all = await context
          .read<WhatsAppTemplateApi>()
          .listApprovedForSending();
      final approved = all
          .where((t) => t.status == WaTemplateStatus.approved)
          .toList();
      if (!mounted) return;
      setState(() {
        _templates =
            approved; // variable templates included — filled at send (Slice A2)
        _templatesLoading = false;
      });
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _templates = const [];
        _templatesLoading = false;
        _templatesForbidden = e.response?.statusCode == 403;
        _templatesError = _templatesForbidden
            ? 'Approved templates are not available to your role yet. Ask an admin to send or enable the template.'
            : 'Could not load approved templates. Check your connection and retry.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _templates = const [];
        _templatesLoading = false;
        _templatesError = 'Could not load approved templates. Please retry.';
      });
    }
  }

  void _retryTemplates() {
    setState(() {
      _templates = null;
      _templatesError = null;
      _templatesForbidden = false;
    });
    _ensureTemplates();
  }

  Future<void> _manualRefresh() async {
    await _refresh();
    if (!mounted || whatsappWindowOpen(_window)) return;
    setState(() {
      _templates = null;
      _templatesError = null;
      _templatesForbidden = false;
    });
    await _ensureTemplates();
  }

  // ── build ───────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final open = whatsappWindowOpen(_window);
    final threadReady = !_loading && _error == null;
    return AppShell(
      activeNav: 'leads',
      // Chat is only ever opened from a widget (inbox row / lead profile) —
      // Back pops to that exact origin; a cold deep link falls back to the
      // lead's own profile (§4.7).
      showBack: true,
      backFallback: '/app/leads/${widget.id}',
      child: SafeArea(
        top: false,
        child: Column(
          children: [
            _pageHeader(),
            Divider(height: 1, color: context.colors.softBorder),
            Expanded(child: _body()),
            if (threadReady && _banner != null) _bannerBar(_banner!),
            if (threadReady) _composerArea(open),
          ],
        ),
      ),
    );
  }

  /// Best-effort: the AI-agent state for this thread. Absent provider (tests/embeds) or any
  /// failure simply hides the control — the conversation never depends on it.
  Future<void> _loadAiState() async {
    final api = context.read<AiAgentApi?>();
    if (api == null) return;
    try {
      final st = await api.conversationForCustomer(widget.id);
      if (!mounted) return;
      setState(() => _aiState = st);
    } catch (_) {
      /* control stays hidden */
    }
  }

  Future<void> _toggleAi() async {
    final api = context.read<AiAgentApi?>();
    final st = _aiState;
    if (api == null || st == null || _aiBusy) return;
    final pausing = st.aiActive;
    setState(() => _aiBusy = true);
    try {
      await api.setCustomerConversationState(
        widget.id,
        state: pausing ? 'human' : 'ai',
      );
      if (!mounted) return;
      AppSnack.success(
        context,
        pausing
            ? 'AI paused for this customer — you are replying now.'
            : 'AI agent resumed for this customer.',
      );
      await _loadAiState();
    } catch (_) {
      if (mounted) AppSnack.error(context, 'Could not change the AI state.');
    } finally {
      if (mounted) setState(() => _aiBusy = false);
    }
  }

  Widget _aiToggle(bool compact) {
    final active = _aiState?.aiActive == true;
    return AppButton(
      key: const ValueKey('conversation-ai-toggle'),
      label: active ? 'Pause AI' : 'Resume AI',
      icon: active
          ? Icons.pause_circle_outline_rounded
          : Icons.smart_toy_outlined,
      variant: active ? AppButtonVariant.secondary : AppButtonVariant.primary,
      forceIconOnly: compact,
      loading: _aiBusy,
      onPressed: _aiBusy ? null : _toggleAi,
    );
  }

  Widget _pageHeader() {
    final compact = context.isCompact;
    final showWindow = !_loading && _error == null && _window != null;
    final title = widget.name.trim().isEmpty
        ? 'WhatsApp conversation'
        : 'WhatsApp · ${widget.name.trim()}';
    final refresh = AppButton(
      key: const ValueKey('conversation-refresh'),
      label: 'Refresh conversation',
      icon: Icons.refresh_rounded,
      variant: AppButtonVariant.secondary,
      forceIconOnly: compact,
      onPressed: _loading ? null : (_error != null ? _load : _manualRefresh),
    );

    return Padding(
      // `56:200` pads 28, `66:1274` pads 20 and `63:681` pads 16 — this
      // screen's own gutter, not the app-wide one (`D-395`).
      padding: EdgeInsets.symmetric(horizontal: _gutterX, vertical: _padY / 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          PageHeaderRow(
            title: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: context.colors.textPrimary,
                fontSize: context.pageTitleSize,
                fontWeight: FontWeight.w800,
              ),
            ),
            actions: [
              if (showWindow && !compact) WhatsappWindowChip(window: _window!),
              if (_aiState?.hasAgent == true) _aiToggle(compact),
              refresh,
            ],
          ),
          if (showWindow && compact) ...[
            const SizedBox(height: AppSpacing.sm),
            WhatsappWindowChip(window: _window!),
          ],
        ],
      ),
    );
  }

  String get _band => anvBandFor(MediaQuery.sizeOf(context).width).name;

  /// The Work zone's house gutter — 28 / 20 / 16 (`D-395`).
  double get _gutterX => switch (_band) {
    'mobile' => AnvComponentGeometry.workPadXMobile,
    'tablet' => AnvComponentGeometry.workPadXTablet,
    _ => AnvComponentGeometry.workPadXDesktop,
  };

  /// `600:19734` / `600:19802` / `600:19806` pad 24 on desktop; the tablet
  /// and mobile twins pad 16.
  double get _sectionPad => _band == 'desktop'
      ? AnvComponentGeometry.workSectionPadDesktop
      : AnvComponentGeometry.workSectionPadTablet;

  double get _padY => _band == 'mobile'
      ? AnvComponentGeometry.workPadYMobile
      : AnvComponentGeometry.workPadYDesktop;

  Widget _body() {
    if (_loading) {
      return const BrandLoadingView(message: 'Loading conversation');
    }
    if (_error != null) {
      return AppErrorState(
        title: 'Could not load conversation',
        message: _error!,
        icon: Icons.wifi_off_rounded,
        onRetry: _load,
      );
    }
    if (_messages.isEmpty) {
      return RefreshIndicator(
        onRefresh: () => _refresh(),
        child: ListView(
          // A ListView (not a bare EmptyState) so pull-to-refresh works on the empty state too.
          physics: const AlwaysScrollableScrollPhysics(),
          children: const [
            SizedBox(height: 80),
            EmptyState(
              title: 'No messages yet',
              message: 'Send a WhatsApp message to start the conversation.',
            ),
          ],
        ),
      );
    }
    return Stack(
      children: [
        RefreshIndicator(
          onRefresh: () => _refresh(),
          child: ListView.builder(
            key: conversationThreadKey,
            controller: _scroll,
            reverse: true, // newest at the bottom; offset 0 = newest
            // `600:19752` pads 28/20/28/16, `66:1292` pads 20/20/20/16 and
            // `63:683` pads 16/14/16/10 — a different top and bottom, which a
            // symmetric 12 could not express.
            padding: EdgeInsets.fromLTRB(
              _gutterX,
              _band == 'mobile'
                  ? AnvComponentGeometry.workThreadPadTopMobile
                  : AnvComponentGeometry.workThreadPadTop,
              _gutterX,
              _band == 'mobile'
                  ? AnvComponentGeometry.workThreadPadBottomMobile
                  : AnvComponentGeometry.workThreadPadBottom,
            ),
            itemCount: _messages.length + (_hasMore ? 1 : 0),
            itemBuilder: (context, i) {
              if (i == _messages.length) {
                return _loadEarlierTile(); // top of the reversed list
              }
              return _bubble(_messages[i]);
            },
          ),
        ),
        if (_showScrollToLatest)
          Positioned(
            right: AppSpacing.lg,
            bottom: AppSpacing.md,
            child: AppButton(
              key: const ValueKey('conversation-scroll-latest'),
              label: 'Latest messages',
              icon: Icons.keyboard_arrow_down_rounded,
              variant: AppButtonVariant.secondary,
              forceIconOnly: context.isCompact,
              onPressed: _scrollToLatest,
            ),
          ),
      ],
    );
  }

  Widget _loadEarlierTile() {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.md),
      child: Center(
        child: _loadingMore
            ? const Padding(
                padding: EdgeInsets.all(AppSpacing.sm),
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            : TextButton.icon(
                onPressed: _loadEarlier,
                icon: const Icon(Icons.history_rounded, size: 16),
                label: const Text('Load earlier messages'),
              ),
      ),
    );
  }

  Widget _bubble(CommMessage m) {
    final colors = context.colors;
    final outbound = m.isOutbound;
    final media = m.mediaLabel;
    final body = (m.content != null && m.content!.trim().isNotEmpty)
        ? m.content!.trim()
        : null;
    return Align(
      alignment: outbound ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.sizeOf(context).width * 0.78,
        ),
        margin: const EdgeInsets.only(bottom: AppSpacing.sm),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: outbound
              ? AppColors.primary.withValues(alpha: 0.10)
              : colors.surface,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(
            color: outbound
                ? AppColors.primary.withValues(alpha: 0.18)
                : colors.softBorder,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (media != null)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    _mediaIcon(m.msgType),
                    size: 15,
                    color: colors.textSecondary,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    media,
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontStyle: FontStyle.italic,
                      fontSize: 13.5,
                    ),
                  ),
                ],
              )
            else
              Text(
                body ?? '',
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 14.5,
                  height: 1.35,
                ),
              ),
            const SizedBox(height: 3),
            // The bubble's metadata line — timestamp, the AI badge and the
            // delivery tick. A `Wrap`, NOT a `Row`: the bubble is capped at 78%
            // of the viewport, and on a phone (and on any width once the reader
            // scales text up) time + "AI · FAQ" + "Not delivered" is wider than
            // that cap. As a Row it overflowed by up to 218px — the three
            // groups now run onto a second line instead, so nothing is clipped
            // or lost (SC 1.4.10 / 1.4.4). Each group is its own child so a
            // badge never splits between its icon and its label.
            Wrap(
              spacing: 5,
              runSpacing: 2,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  _hm(m.createdAt),
                  style: TextStyle(color: colors.textSecondary, fontSize: 10.5),
                ),
                if (outbound && m.isAiReply)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.smart_toy_outlined,
                        size: 12,
                        color: colors.textSecondary,
                      ),
                      const SizedBox(width: 2),
                      Text(
                        m.isFaqReply ? 'AI · FAQ' : 'AI',
                        style: TextStyle(
                          color: colors.textSecondary,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                if (outbound) _statusTick(m),
              ],
            ),
          ],
        ),
      ),
    );
  }

  IconData _mediaIcon(String? t) => switch (t) {
    'image' => Icons.photo_outlined,
    'document' => Icons.description_outlined,
    'audio' || 'voice' => Icons.mic_none_rounded,
    'video' => Icons.videocam_outlined,
    'location' => Icons.place_outlined,
    _ => Icons.attachment_rounded,
  };

  // Defensive: EVERY comm_status maps to a non-crashing widget (an unknown/future value → nothing).
  Widget _statusTick(CommMessage m) {
    switch (m.status) {
      case CommStatus.queued:
        return Tooltip(
          message: 'Queued',
          child: Icon(
            Icons.access_time_rounded,
            size: 12,
            color: context.colors.textSecondary,
          ),
        );
      case CommStatus.sent:
        return Tooltip(
          message: 'Sent',
          child: Icon(
            Icons.done_rounded,
            size: 13,
            color: context.colors.textSecondary,
          ),
        );
      case CommStatus.delivered:
        return Tooltip(
          message: 'Delivered',
          child: Icon(
            Icons.done_all_rounded,
            size: 13,
            color: context.colors.textSecondary,
          ),
        );
      case CommStatus.read:
        return const Tooltip(
          message: 'Read',
          child: Icon(
            Icons.done_all_rounded,
            size: 13,
            color: AppColors.primary,
          ),
        );
      case CommStatus.failed:
        // Only offer retry when the free-form composer is actually visible (window open). When closed,
        // the field is gone, so writing into _composer would be an invisible no-op — the agent uses the
        // template picker instead. (A failed row most often surfaces in a closed window.)
        final canRetry =
            whatsappWindowOpen(_window) &&
            m.content != null &&
            m.content!.trim().isNotEmpty;
        return _FailedTick(
          onRetry: canRetry
              ? () {
                  _composer.text = m.content!.trim();
                  setState(() => _banner = null);
                }
              : null,
        );
      case CommStatus.blocked:
        // Show the SPECIFIC reason (matches the live-send banner); fall back to the generic line
        // for an unknown/absent reason (e.g. a row logged before block_reason was surfaced).
        return Tooltip(
          message:
              _blockReasonText(m.blockReason) ?? 'Blocked by compliance policy',
          child: const Icon(
            Icons.lock_outline_rounded,
            size: 12,
            color: AppColors.tertiaryInk,
          ),
        );
      case CommStatus.received:
      case CommStatus.unknown:
        return const SizedBox.shrink(); // defensive — never crash on an unexpected outbound status
    }
  }

  // Day-78: the exact _humanReason texts for consent blockers. When the banner shows one of these,
  // the agent is at the dead-end the consent page fixes → surface a "Manage consent" deep-link.
  static const _consentBannerTexts = {
    'This contact is on the do-not-contact list.',
    "This contact hasn't opted in to WhatsApp messages.",
    "This contact's consent has expired — re-confirm before messaging.",
  };

  Widget _bannerBar(String text) {
    final colors = context.colors;
    final ink = colors.isDark
        ? Color.lerp(AppColors.error, Colors.white, 0.55)!
        : AppColors.errorInk;
    final isConsent = _consentBannerTexts.contains(text);
    return Container(
      width: double.infinity,
      color: AppColors.error.withValues(alpha: colors.isDark ? 0.20 : 0.10),
      padding: const EdgeInsets.fromLTRB(AppSpacing.lg, 10, AppSpacing.sm, 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(Icons.error_outline_rounded, size: 18, color: ink),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  text,
                  style: TextStyle(
                    color: ink,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Dismiss',
                icon: const Icon(Icons.close_rounded, size: 16),
                onPressed: () => setState(() => _banner = null),
              ),
            ],
          ),
          // The blocked-send dead-end → one tap to the consent page for this customer.
          if (isConsent)
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.only(left: 26, bottom: 2),
                child: AppButton(
                  label: 'Manage consent',
                  icon: Icons.privacy_tip_outlined,
                  variant: AppButtonVariant.tertiary,
                  keepLabelOnMobile: true,
                  onPressed: () => context.push(
                    '/app/leads/${widget.id}/consent?name=${Uri.encodeComponent(widget.name)}',
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _composerArea(bool windowOpen) {
    final colors = context.colors;
    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(top: BorderSide(color: colors.softBorder)),
      ),
      // `600:19806` pads 24, `66:1312` pads 16, and `63:700` pads 16 with an
      // extra **24** at the bottom for the phone's home indicator.
      padding: EdgeInsets.fromLTRB(
        _gutterX,
        _sectionPad,
        _gutterX,
        _band == 'mobile'
            ? AnvComponentGeometry.workComposerPadBottomMobile
            : _sectionPad,
      ),
      child: windowOpen ? _freeFormComposer() : _templateComposer(),
    );
  }

  Widget _freeFormComposer() {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: AppTextField(
            controller: _composer,
            label: 'Message',
            hint: 'Type a reply…',
            maxLines: 4,
            alignLabelWithHint: true,
            textInputAction: TextInputAction.newline,
            inputFormatters: [LengthLimitingTextInputFormatter(1024)],
            enabled: !_sending,
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        SizedBox(
          width: 88,
          child: AppButton(
            label: 'Send',
            icon: Icons.send_rounded,
            loading: _sending,
            keepLabelOnMobile: true,
            onPressed: _sending ? null : _sendText,
          ),
        ),
      ],
    );
  }

  Widget _templateComposer() {
    // Window closed → templates only. Load lazily on first render of this mode.
    if (_templates == null && !_templatesLoading) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _ensureTemplates();
      });
    }
    if (_templatesLoading) {
      return const SizedBox(
        height: 44,
        child: Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (_templatesError != null) {
      return _templateNotice(
        message: _templatesError!,
        action: _templatesForbidden
            ? null
            : AppButton(
                label: 'Retry templates',
                icon: Icons.refresh_rounded,
                variant: AppButtonVariant.tertiary,
                keepLabelOnMobile: true,
                onPressed: _retryTemplates,
              ),
      );
    }
    final usable = _templates ?? const [];
    if (usable.isEmpty) {
      return _templateNotice(
        message:
            'The free-reply window is closed. No approved templates are available yet.',
        action: AppButton(
          label: 'Templates',
          variant: AppButtonVariant.tertiary,
          keepLabelOnMobile: true,
          onPressed: () => context.push('/app/settings/whatsapp-templates'),
        ),
      );
    }
    return _templateNotice(
      message: 'Window closed — reply with an approved template.',
      action: AppButton(
        label: 'Choose template',
        icon: Icons.bookmark_added_outlined,
        loading: _sending,
        keepLabelOnMobile: true,
        onPressed: _sending ? null : _openTemplatePicker,
      ),
    );
  }

  Widget _templateNotice({required String message, Widget? action}) {
    final messageRow = Row(
      children: [
        const Icon(
          Icons.history_toggle_off_rounded,
          size: 18,
          color: AppColors.tertiaryInk,
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Text(
            message,
            style: TextStyle(
              color: context.colors.textSecondary,
              fontSize: 12.5,
              height: 1.3,
            ),
          ),
        ),
      ],
    );
    if (action == null) return messageRow;
    if (context.isCompact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          messageRow,
          const SizedBox(height: AppSpacing.sm),
          Align(alignment: Alignment.centerRight, child: action),
        ],
      );
    }
    return Row(
      children: [
        Expanded(child: messageRow),
        const SizedBox(width: AppSpacing.md),
        action,
      ],
    );
  }

  Future<void> _openTemplatePicker() async {
    final usable = _templates ?? const [];
    if (usable.isEmpty) return;
    final picked = await showAppFormDialog<WhatsAppTemplate>(
      context,
      child: Builder(
        builder: (dialogContext) => SingleChildScrollView(
          padding: const EdgeInsets.all(AppSpacing.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(Icons.article_outlined, color: AppColors.whatsapp),
                  const SizedBox(width: AppSpacing.sm),
                  const Expanded(
                    child: Text(
                      'Choose an approved template',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(dialogContext).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              for (var index = 0; index < usable.length; index++) ...[
                Material(
                  type: MaterialType.transparency,
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      usable[index].name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    subtitle: Text(
                      usable[index].body,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: Text(
                      usable[index].language.toUpperCase(),
                      style: TextStyle(
                        color: dialogContext.colors.textSecondary,
                        fontSize: 11,
                      ),
                    ),
                    onTap: () => Navigator.of(dialogContext).pop(usable[index]),
                  ),
                ),
                if (index != usable.length - 1)
                  Divider(color: dialogContext.colors.softBorder, height: 1),
              ],
            ],
          ),
        ),
      ),
    );
    if (picked != null) await _openTemplateFill(picked);
  }

  // Canonical hh:mm AM/PM bubble timestamp via the shared helper.
  String _hm(DateTime d) => formatTime(d);
}

/// "Not delivered" tick — tappable to re-load the failed text into the composer (a light retry).
class _FailedTick extends StatelessWidget {
  const _FailedTick({this.onRetry});
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final ink = context.colors.isDark
        ? Color.lerp(AppColors.error, Colors.white, 0.55)!
        : AppColors.errorInk;
    final child = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.error_outline_rounded, size: 12, color: ink),
        const SizedBox(width: 3),
        Text(
          'Not delivered',
          style: TextStyle(
            color: ink,
            fontSize: 10.5,
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    );
    if (onRetry == null) return Tooltip(message: 'Not delivered', child: child);
    return InkWell(onTap: onRetry, child: child);
  }
}
