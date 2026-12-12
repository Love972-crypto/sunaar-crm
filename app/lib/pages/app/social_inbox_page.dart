import 'dart:async';

import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/auto_refresh.dart';
import '../../core/hrms_clay.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/ai_agent.dart';
import '../../services/ai_agent_api.dart';
import '../../services/social_inbox_api.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/filter_toolbar.dart';
import '../../widgets/paged_list_view.dart';
import '../../widgets/page_header.dart';
import '../../widgets/social_customer_link_sheet.dart';
import '../../widgets/social_inbox_widgets.dart';
import 'app_shell.dart';

/// The page body's own box, so a test can read the band gutter it was
/// given rather than its position on screen (`D-395`).
const Key socialInboxBodyKey = ValueKey<String>('social-inbox-body');

class SocialInboxPage extends StatefulWidget {
  const SocialInboxPage({super.key, this.initialPlatform});

  final String? initialPlatform;

  @override
  State<SocialInboxPage> createState() => _SocialInboxPageState();
}

class _SocialInboxPageState extends State<SocialInboxPage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  final _search = TextEditingController();
  final _list = PagedListController();
  Timer? _searchDebounce;
  String? _platform;
  String? _kind;
  String? _unread;
  // Keyset anchor: id of the LAST currently-loaded thread (kept in sync via
  // onItemsChanged), so follow-up pages stay stable while live activity
  // reorders the inbox.
  String? _cursorTail;

  @override
  String? get realtimeResource => 'social_inbox';

  @override
  void initState() {
    super.initState();
    _platform = widget.initialPlatform;
    startAutoRefresh();
  }

  @override
  void dispose() {
    stopAutoRefresh();
    _searchDebounce?.cancel();
    _search.dispose();
    _list.dispose();
    super.dispose();
  }

  @override
  Future<void> onAutoRefresh() async => _list.refreshSilently();

  List<FilterSpec> get _filters => [
    FilterSpec(
      label: 'Channel',
      allLabel: 'All channels',
      value: _platform,
      icon: Icons.hub_rounded,
      options: const [
        AppSearchableItem('facebook', 'Facebook', icon: Icons.facebook_rounded),
        AppSearchableItem(
          'instagram',
          'Instagram',
          leading: FaIcon(FontAwesomeIcons.instagram),
        ),
      ],
      onChanged: (value) => setState(() => _platform = value),
    ),
    FilterSpec(
      label: 'Activity',
      allLabel: 'All activity',
      value: _kind,
      icon: Icons.forum_rounded,
      options: const [
        AppSearchableItem('dm', 'Messages', icon: Icons.forum_rounded),
        AppSearchableItem(
          'comment',
          'Comments',
          icon: Icons.mode_comment_rounded,
        ),
        AppSearchableItem(
          'mention',
          'Mentions',
          icon: Icons.alternate_email_rounded,
        ),
        AppSearchableItem(
          'story_reply',
          'Story replies',
          icon: Icons.auto_stories_rounded,
        ),
        AppSearchableItem(
          'reaction',
          'Reactions',
          icon: Icons.thumb_up_alt_outlined,
        ),
        AppSearchableItem(
          'postback',
          'Button replies',
          icon: Icons.touch_app_outlined,
        ),
        AppSearchableItem('media', 'Media', icon: Icons.perm_media_outlined),
      ],
      onChanged: (value) => setState(() => _kind = value),
    ),
    FilterSpec(
      label: 'Read status',
      allLabel: 'All statuses',
      value: _unread,
      icon: Icons.mark_email_unread_rounded,
      options: const [
        AppSearchableItem(
          'true',
          'Unread',
          icon: Icons.mark_email_unread_rounded,
        ),
        AppSearchableItem('false', 'Read', icon: Icons.drafts_rounded),
      ],
      onChanged: (value) => setState(() => _unread = value),
    ),
  ];

  String get _refreshKey => '${_search.text}|$_platform|$_kind|$_unread';

  bool get _hasActiveFilters =>
      _search.text.trim().isNotEmpty ||
      _platform != null ||
      _kind != null ||
      _unread != null;

  void _showAllActivity() {
    _searchDebounce?.cancel();
    setState(() {
      _search.clear();
      _platform = null;
      _kind = null;
      _unread = null;
    });
  }

  Future<PagedResult<SocialThread>> _fetch(int page, int limit) async {
    final result = await context.read<SocialInboxApi>().list(
      page: page,
      limit: limit,
      cursor: page > 1 ? _cursorTail : null,
      platform: _platform,
      kind: _kind,
      unread: _unread == null ? null : _unread == 'true',
      query: _search.text,
    );
    return PagedResult(result.threads, result.total);
  }

  String get _band => anvBandFor(MediaQuery.sizeOf(context).width).name;

  /// Only the TABLET split is inset; desktop and mobile are edge to edge.
  double get _splitGutter =>
      _band == 'tablet' ? AnvComponentGeometry.workInboxSplitGutterTablet : 0;

  double get _padY => _band == 'mobile'
      ? AnvComponentGeometry.workPadYMobile
      : AnvComponentGeometry.workPadYDesktop;

  Widget _buildListError(
    BuildContext context,
    Object error,
    VoidCallback retry,
  ) {
    String? code;
    int? status;
    if (error is DioException) {
      status = error.response?.statusCode;
      final data = error.response?.data;
      if (data is Map) code = data['error']?.toString();
    }
    final (title, message) = switch (code) {
      'social_inbox_not_migrated' => (
        'Social Inbox setup required',
        'The Social Inbox database migration is not deployed. Ask an admin to finish the server setup.',
      ),
      'crm_access_required' => (
        'CRM access required',
        'Your account is not enabled for CRM conversations. Ask an admin to enable CRM access.',
      ),
      _ when status == 401 => (
        'Session expired',
        'Sign in again, then retry the Social Inbox.',
      ),
      _ when status == 403 => (
        'Social Inbox access denied',
        'Your account does not have permission to open CRM conversations.',
      ),
      _ => (
        'Social activity unavailable',
        'The latest Facebook and Instagram activity could not be loaded.',
      ),
    };
    return AppErrorState(
      title: title,
      message: message,
      onRetry: retry,
      scrollable: false,
    );
  }

  void _onSearch(String _) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 300), () {
      if (mounted) setState(() {});
    });
  }

  Future<void> _openThread(
    SocialThread thread, {
    bool focusComposer = false,
  }) async {
    final result = await showAppSideSheet<_SocialThreadSheetResult>(
      context,
      child: SocialThreadSheet(thread: thread, focusComposer: focusComposer),
    );
    if (!mounted) return;
    if (result == _SocialThreadSheetResult.linkCustomer) {
      await _linkCustomer(thread);
      return;
    }
    if (result == _SocialThreadSheetResult.threadGone) {
      // The sheet already closed; announce from the list so the snackbar never
      // overlays a dismissed drawer, then refresh so the stale card disappears.
      AppSnack.error(
        context,
        'This conversation is no longer available — it was removed when the Meta connection changed. The inbox has been refreshed.',
      );
    }
    _list.refresh();
  }

  Future<void> _linkCustomer(SocialThread thread) async {
    if (thread.customerId != null) return;
    final result = await showAppSideSheet<SocialCustomerLinkResult>(
      context,
      child: SocialCustomerLinkSheet(thread: thread),
    );
    if (!mounted) return;
    if (result != null) {
      AppSnack.success(context, 'Linked to ${result.customerName}.');
    }
    _list.refresh();
  }

  @override
  Widget build(BuildContext context) {
    final compact = context.isCompact;
    return AppShell(
      activeNav: 'social-inbox',
      floatingActionButton: context.useCompactDataFilters
          ? FilterFab(filters: _filters, heroTag: 'social-inbox-filters')
          : null,
      child: PagedListView<SocialThread>(
        key: socialInboxBodyKey,
        controller: _list,
        refreshKey: _refreshKey,
        fetch: _fetch,
        itemKey: (thread) => thread.id,
        onItemsChanged: (items) =>
            _cursorTail = items.isEmpty ? null : items.last.id,
        // THE LIST IS FULL BLEED. `58:452` (desktop split) and `600:19315`
        // (mobile list) both pad **0** horizontally; only the tablet split
        // `66:1442` insets by the gutter. `D-395` gave all three bands the
        // house 28/20/16, which contradicted the contract's own note and left
        // `workInboxSplitGutterTablet` — the constant written to stop exactly
        // that — read by nothing. Corrected by the ship-readiness audit
        // (`D-397`); the gutter moved onto the header block, which is where
        // `300:13471` draws it.
        //
        // The vertical pads stay: both compact bands reserve room below for a
        // Filters FAB (`67:1874` and `66:1407` each draw one), and without it
        // the last thread sits under the button.
        //
        // `D-395` cited `58:330` / `66:1431` / `600:19301` as this screen's
        // body nodes and padded the list by what they pad. They are the **Top
        // bar**. Three independent skeptics later repeated the mistake because
        // the comment told them to — a wrong frame id in a comment is a
        // premise, not a typo.
        padding: EdgeInsets.fromLTRB(
          _splitGutter,
          _padY,
          _splitGutter,
          compact ? 104 : _padY,
        ),
        preserveHeaderInInitialStates: true,
        errorBuilder: _buildListError,
        // `300:13471` pads 20 horizontally at gap 12 — the page header's own
        // inset, which is what the list gave up.
        header: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AnvComponentGeometry.workInboxHeaderPadX,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PageHeaderRow(
                title: Text(
                  'Social Inbox',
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
                    label: 'Refresh',
                    icon: Icons.refresh_rounded,
                    variant: AppButtonVariant.secondary,
                    forceIconOnly: compact,
                    onPressed: _list.refresh,
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.lg),
              HrmsClaySurface(
                padding: const EdgeInsets.all(AppSpacing.md),
                compact: compact,
                child: FilterToolbar(
                  searchController: _search,
                  searchHint: 'Search name, username, or message',
                  onSearchChanged: _onSearch,
                  filters: _filters,
                  externalCompactFilterTrigger: true,
                ),
              ),
              const SizedBox(height: AppSpacing.lg),
            ],
          ),
        ),
        itemBuilder: (context, thread, index) => SocialThreadCard(
          thread: thread,
          onTap: () => _openThread(thread),
          onReply: thread.replySupported
              ? () => _openThread(thread, focusComposer: true)
              : null,
          onOpenLead: thread.customerId == null
              ? null
              : () => context.push('/app/leads/${thread.customerId}'),
          onLinkLead: thread.customerId == null
              ? () => _linkCustomer(thread)
              : null,
          onReact: thread.reactionSupported ? () => _openThread(thread) : null,
          reactionTooltip: thread.platform == 'instagram'
              ? 'Choose message to react'
              : 'Choose comment to like',
        ),
        emptyBuilder: (context) => EmptyState(
          title: _hasActiveFilters
              ? 'No matching social activity'
              : 'No social activity yet',
          message: _hasActiveFilters
              ? 'No activity matches the current search and filters.'
              : 'New Facebook and Instagram messages, comments, mentions, reactions, and story replies appear here. If activity is expected, ask an admin to check the Meta connection.',
          actionLabel: _hasActiveFilters ? 'Show all activity' : null,
          onAction: _hasActiveFilters ? _showAllActivity : null,
        ),
      ),
    );
  }
}

enum _SocialThreadSheetResult { closed, linkCustomer, navigated, threadGone }

class SocialThreadSheet extends StatefulWidget {
  const SocialThreadSheet({
    super.key,
    required this.thread,
    this.focusComposer = false,
  });

  final SocialThread thread;
  final bool focusComposer;

  @override
  State<SocialThreadSheet> createState() => _SocialThreadSheetState();
}

class _SocialThreadSheetState extends State<SocialThreadSheet> {
  final _composer = TextEditingController();
  final _scroll = ScrollController();
  Timer? _pollTimer;
  bool _loading = true;
  bool _sending = false;
  bool _liking = false;
  bool _loadingEarlier = false;
  String? _error;
  String? _nextBefore;
  String? _pendingReplyKey;
  String? _pendingReplyText;
  String? _pendingReplyTargetId;
  String? _pendingReactionKey;
  String? _pendingReactionTargetId;
  String? _selectedReplyTargetId;
  String? _selectedReactionTargetId;
  List<SocialMessage> _messages = const [];
  // 22-Aug-2026 — AI agent state for this thread (hidden when no agent answers this account).
  AiConversationState? _aiState;
  bool _aiBusy = false;
  late bool _replyAllowed;
  late bool _reactionAllowed;
  String? _replyBlocker;

  @override
  void initState() {
    super.initState();
    _replyAllowed = widget.thread.replySupported;
    _reactionAllowed = widget.thread.reactionSupported;
    _replyBlocker = widget.thread.replyBlocker;
    _load();
    _loadAiState();
    _pollTimer = Timer.periodic(
      const Duration(seconds: 10),
      (_) => _pollLatest(),
    );
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _composer.dispose();
    _scroll.dispose();
    super.dispose();
  }

  bool get _isMessagingSurface =>
      widget.thread.messagingSurface == true ||
      const {'dm', 'story_reply'}.contains(widget.thread.channelKind);

  bool _replyTargetEligible(SocialMessage message) {
    if (!message.eligibleInboundTarget) return false;
    final type = message.messageType.trim().toLowerCase();
    if (_isMessagingSurface) {
      return const {
        'text',
        'media',
        'postback',
        'story_reply',
        'mention',
      }.contains(type);
    }
    if (widget.thread.platform == 'instagram') return type == 'comment';
    return const {'comment', 'mention'}.contains(type);
  }

  bool _reactionTargetEligible(SocialMessage message) {
    if (!message.eligibleInboundTarget) return false;
    final type = message.messageType.trim().toLowerCase();
    if (widget.thread.platform == 'facebook') {
      return const {'comment', 'mention'}.contains(type);
    }
    return _isMessagingSurface &&
        const {
          'text',
          'media',
          'postback',
          'story_reply',
          'mention',
        }.contains(type);
  }

  SocialMessage? _latestEligibleTarget(
    Iterable<SocialMessage> messages,
    bool Function(SocialMessage message) eligible,
  ) {
    SocialMessage? latest;
    for (final message in messages) {
      if (!eligible(message)) continue;
      if (latest == null ||
          message.occurredAt.isAfter(latest.occurredAt) ||
          message.occurredAt.isAtSameMomentAs(latest.occurredAt)) {
        latest = message;
      }
    }
    return latest;
  }

  SocialMessage? _messageById(String? id) {
    if (id == null) return null;
    for (final message in _messages) {
      if (message.id == id) return message;
    }
    return null;
  }

  void _reconcileSelectedTargets() {
    final replyFallback = _latestEligibleTarget(
      _messages,
      _replyTargetEligible,
    )?.id;
    final reactionFallback = _latestEligibleTarget(
      _messages,
      _reactionTargetEligible,
    )?.id;
    final selectedReply = _messageById(_selectedReplyTargetId);
    final selectedReaction = _messageById(_selectedReactionTargetId);
    final replyStillEligible =
        selectedReply != null && _replyTargetEligible(selectedReply);
    final reactionStillEligible =
        selectedReaction != null && _reactionTargetEligible(selectedReaction);

    if (!replyStillEligible && _selectedReplyTargetId != replyFallback) {
      _selectedReplyTargetId = replyFallback;
      _pendingReplyKey = null;
      _pendingReplyText = null;
      _pendingReplyTargetId = null;
    } else if (!replyStillEligible) {
      _selectedReplyTargetId = replyFallback;
    }
    if (!reactionStillEligible &&
        _selectedReactionTargetId != reactionFallback) {
      _selectedReactionTargetId = reactionFallback;
      _pendingReactionKey = null;
      _pendingReactionTargetId = null;
    } else if (!reactionStillEligible) {
      _selectedReactionTargetId = reactionFallback;
    }
  }

  Future<void> _markReadThrough(
    SocialMessagePage snapshot, {
    bool reconcileOnStale = true,
  }) async {
    final throughMessageId = snapshot.readThroughMessageId?.trim();
    final readVersion = snapshot.readVersion;
    if (throughMessageId == null ||
        throughMessageId.isEmpty ||
        readVersion == null ||
        !snapshot.messages.any((message) => message.id == throughMessageId)) {
      return;
    }
    final api = context.read<SocialInboxApi>();
    try {
      await api.markRead(
        widget.thread.id,
        throughMessageId: throughMessageId,
        readVersion: readVersion,
      );
    } on DioException catch (error) {
      final data = error.response?.data;
      final code = data is Map ? data['error']?.toString() : null;
      if (!reconcileOnStale || code != 'read_snapshot_stale') return;
      try {
        final fresh = await api.messages(widget.thread.id);
        if (!mounted) return;
        final byId = <String, SocialMessage>{
          for (final item in _messages) item.id: item,
        };
        for (final item in fresh.messages) {
          byId[item.id] = item;
        }
        final merged = byId.values.toList()
          ..sort((a, b) => a.occurredAt.compareTo(b.occurredAt));
        setState(() {
          _messages = merged;
          _applyCapabilities(fresh);
          _reconcileSelectedTargets();
        });
        await _markReadThrough(fresh, reconcileOnStale: false);
      } catch (_) {
        // A stale read snapshot is reconciled once. Polling supplies the next
        // bounded retry if that fresh read also fails.
      }
    } catch (_) {
      // Mark-read is a soft, idempotent acknowledgement. Conversation content
      // stays visible and a later snapshot will retry with an explicit bound.
    }
  }

  void _selectReplyTarget(SocialMessage message) {
    if (!_replyTargetEligible(message) ||
        _selectedReplyTargetId == message.id) {
      return;
    }
    setState(() {
      _selectedReplyTargetId = message.id;
      _pendingReplyKey = null;
      _pendingReplyText = null;
      _pendingReplyTargetId = null;
    });
  }

  void _selectReactionTarget(SocialMessage message) {
    if (!_reactionTargetEligible(message) ||
        _selectedReactionTargetId == message.id) {
      return;
    }
    setState(() {
      _selectedReactionTargetId = message.id;
      _pendingReactionKey = null;
      _pendingReactionTargetId = null;
    });
  }

  Future<void> _pollLatest() async {
    if (_loading || _sending || !mounted) return;
    try {
      final page = await context.read<SocialInboxApi>().messages(
        widget.thread.id,
      );
      if (!mounted) return;
      final byId = <String, SocialMessage>{
        for (final item in _messages) item.id: item,
      };
      for (final item in page.messages) {
        byId[item.id] = item;
      }
      final merged = byId.values.toList()
        ..sort((a, b) => a.occurredAt.compareTo(b.occurredAt));
      setState(() {
        _messages = merged;
        _applyCapabilities(page);
        _reconcileSelectedTargets();
      });
      unawaited(_markReadThrough(page));
    } catch (_) {
      // Polling is best-effort; the visible conversation remains usable.
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final api = context.read<SocialInboxApi>();
      final page = await api.messages(widget.thread.id);
      if (!mounted) return;
      setState(() {
        _messages = page.messages;
        _nextBefore = page.nextBefore;
        _applyCapabilities(page);
        _reconcileSelectedTargets();
        _loading = false;
      });
      // Reading the already-fetched thread must not depend on a soft unread-count update.
      unawaited(_markReadThrough(page));
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToEnd());
    } on DioException catch (error) {
      if (!mounted) return;
      if (error.response?.statusCode == 404 ||
          _failureInfo(error).code == 'thread_not_found') {
        // The thread was purged server-side (Meta deauthorization data
        // deletion) while its card was still on screen. Close honestly and
        // let the inbox list refresh instead of rendering a dead retry state.
        _popThreadGone();
        return;
      }
      setState(() {
        _loading = false;
        _error = 'The conversation could not be loaded.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'The conversation could not be loaded.';
      });
    }
  }

  Future<void> _loadEarlier() async {
    final before = _nextBefore;
    if (before == null || _loadingEarlier) return;
    setState(() => _loadingEarlier = true);
    try {
      final page = await context.read<SocialInboxApi>().messages(
        widget.thread.id,
        before: before,
      );
      if (!mounted) return;
      final byId = <String, SocialMessage>{
        for (final item in page.messages) item.id: item,
      };
      for (final item in _messages) {
        byId[item.id] = item;
      }
      final merged = byId.values.toList()
        ..sort((a, b) => a.occurredAt.compareTo(b.occurredAt));
      setState(() {
        _messages = merged;
        _nextBefore = page.nextBefore;
        _applyCapabilities(page);
        _reconcileSelectedTargets();
        _loadingEarlier = false;
      });
      unawaited(_markReadThrough(page));
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingEarlier = false);
      AppSnack.error(context, 'Could not load earlier messages.');
    }
  }

  void _scrollToEnd() {
    if (!_scroll.hasClients) return;
    _scroll.animateTo(
      _scroll.position.maxScrollExtent,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  String _operationKey(String kind) =>
      'social-$kind-${widget.thread.id}-${DateTime.now().microsecondsSinceEpoch}';

  bool _isDefiniteFailure(String? code) => const {
    'social_token_expired',
    'social_connection_not_ready',
    'connection_not_ready',
    'permission_not_ready',
    'social_provider_rejected',
    'social_provider_rate_limited',
    'social_permission_missing',
    'social_message_access_disabled',
    'thread_not_found',
    'reply_target_missing',
    'reply_target_required',
    'reply_not_supported',
    'messaging_window_closed',
    'reaction_not_supported',
    'reaction_target_missing',
    'reaction_target_required',
    'idempotency_key_reused_with_different_body',
  }.contains(code);

  // A failure can land during the sheet's exit animation, or after a
  // concurrent action (close, link-lead, a paired send+like failure) already
  // popped it. Popping then would pop the route BELOW the sheet — the inbox
  // page itself, or a link sheet pushed on top — so only pop while current.
  void _popThreadGone() {
    final route = ModalRoute.of(context);
    if (route == null || !route.isCurrent) return;
    Navigator.of(context).pop(_SocialThreadSheetResult.threadGone);
  }

  // Backend send failures carry `{ error, details?: { provider_message, ... } }`.
  // `social_connection_changed_retry` is intentionally NOT a definite failure:
  // its ledger claim stays reclaimable under the same idempotency key, so the
  // pending key must survive for the safe retry.
  ({String? code, String? providerMessage}) _failureInfo(DioException error) {
    final data = error.response?.data;
    if (data is! Map) return (code: null, providerMessage: null);
    final details = data['details'];
    final providerMessage = details is Map
        ? details['provider_message']?.toString().trim()
        : null;
    return (
      code: data['error']?.toString(),
      providerMessage: providerMessage == null || providerMessage.isEmpty
          ? null
          : providerMessage,
    );
  }

  void _applyCapabilities(SocialMessagePage page) {
    _replyAllowed = page.canReply ?? _replyAllowed;
    _reactionAllowed = page.canReact ?? _reactionAllowed;
    if (page.canReply != null) _replyBlocker = page.replyBlocker;
  }

  SocialMessage? get _selectedReplyTarget =>
      _messageById(_selectedReplyTargetId);

  bool get _canReply {
    final target = _selectedReplyTarget;
    return _replyAllowed && target != null && _replyTargetEligible(target);
  }

  bool get _canReact {
    final target = _messageById(_selectedReactionTargetId);
    return _reactionAllowed &&
        target != null &&
        _reactionTargetEligible(target);
  }

  String _targetSummary(SocialMessage message) {
    final value = message.body?.trim().isNotEmpty == true
        ? message.body!.trim()
        : message.media.isNotEmpty || message.messageType == 'media'
        ? 'Media message'
        : 'Inbound ${message.messageType.replaceAll('_', ' ')}';
    if (value.length <= 64) return value;
    return '${value.substring(0, 61)}...';
  }

  Future<void> _send() async {
    final text = _composer.text.trim();
    final targetMessageId = _selectedReplyTargetId;
    if (text.isEmpty || targetMessageId == null || _sending || !_canReply) {
      return;
    }
    if (_pendingReplyText != text || _pendingReplyTargetId != targetMessageId) {
      _pendingReplyText = text;
      _pendingReplyTargetId = targetMessageId;
      _pendingReplyKey = _operationKey('reply');
    }
    final idempotencyKey = _pendingReplyKey ??= _operationKey('reply');
    setState(() => _sending = true);
    try {
      final syncPending = await context.read<SocialInboxApi>().reply(
        widget.thread.id,
        text,
        idempotencyKey: idempotencyKey,
        targetMessageId: targetMessageId,
      );
      if (!mounted) return;
      _composer.clear();
      setState(() {
        _sending = false;
        _pendingReplyKey = null;
        _pendingReplyText = null;
        _pendingReplyTargetId = null;
      });
      // Preserve the visible conversation while reconciling the durable
      // outbound message; a successful reply must never blank loaded history.
      await _pollLatest();
      if (!mounted) return;
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToEnd());
      AppSnack.success(
        context,
        syncPending
            ? 'Reply sent. It will appear after inbox sync finishes.'
            : 'Reply sent.',
      );
    } on DioException catch (error) {
      if (!mounted) return;
      final failure = _failureInfo(error);
      final code = failure.code;
      setState(() {
        _sending = false;
        if (_isDefiniteFailure(code)) {
          _pendingReplyKey = null;
          _pendingReplyText = null;
          _pendingReplyTargetId = null;
        }
      });
      if (code == 'thread_not_found') {
        _popThreadGone();
        return;
      }
      AppSnack.error(context, switch (code) {
        'request_in_progress' =>
          'This reply is still being sent. Wait a moment, then retry.',
        'social_send_outcome_uncertain' =>
          'Meta may have received this reply. Check the conversation before sending it again.',
        'social_token_expired' =>
          'Meta access expired. Ask an admin to reconnect Facebook.',
        'social_connection_changed_retry' =>
          'The Meta connection changed while this reply was sending. Tap send again to retry safely.',
        'reply_target_missing' =>
          'This comment no longer has a valid reply target.',
        'reply_target_required' =>
          'Select the exact inbound message or comment, then retry the reply.',
        'reply_not_supported' =>
          'Meta does not support replies to this activity.',
        'messaging_window_closed' =>
          'The 24-hour Meta messaging window has closed. Wait for a new inbound message before replying.',
        'social_connection_not_ready' =>
          'The social connection is not ready. Ask an admin to reconnect.',
        'connection_not_ready' =>
          'The social connection is not ready. Ask an admin to reconnect.',
        'permission_not_ready' =>
          'Meta has not granted the permission required for this reply. Ask an admin to reconnect permissions.',
        'social_provider_rate_limited' =>
          'Meta is rate limiting this account right now. Wait a minute, then retry the reply.',
        'social_permission_missing' =>
          'Meta rejected this reply because a required permission is missing. Ask an admin to reconnect the account.',
        'social_message_access_disabled' =>
          'Message access is turned off for this Instagram account. In the Instagram app, enable "Allow access to messages" under Connected tools, then retry.',
        'idempotency_key_reused_with_different_body' =>
          'This reply was already submitted with different text. Review the conversation before sending again.',
        'social_provider_rejected' when failure.providerMessage != null =>
          'Meta rejected the reply: ${failure.providerMessage}',
        _ when code == null =>
          'The connection ended before delivery was confirmed. Meta may have received this reply; check the conversation, then retry safely.',
        _ =>
          'Meta could not send the reply. Check the messaging window and permissions.',
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _sending = false);
      AppSnack.error(
        context,
        'Delivery could not be confirmed. Meta may have received this reply; check the conversation, then retry safely.',
      );
    }
  }

  Future<void> _like() async {
    final targetMessageId = _selectedReactionTargetId;
    if (targetMessageId == null || _liking || !_canReact) return;
    if (_pendingReactionTargetId != targetMessageId) {
      _pendingReactionTargetId = targetMessageId;
      _pendingReactionKey = _operationKey('reaction');
    }
    final idempotencyKey = _pendingReactionKey ??= _operationKey('reaction');
    setState(() => _liking = true);
    try {
      await context.read<SocialInboxApi>().like(
        widget.thread.id,
        idempotencyKey: idempotencyKey,
        targetMessageId: targetMessageId,
      );
      if (!mounted) return;
      setState(() {
        _liking = false;
        _pendingReactionKey = null;
        _pendingReactionTargetId = null;
      });
      AppSnack.success(
        context,
        widget.thread.platform == 'instagram'
            ? 'Message reaction sent.'
            : 'Comment liked.',
      );
    } on DioException catch (error) {
      if (!mounted) return;
      final failure = _failureInfo(error);
      final code = failure.code;
      setState(() {
        _liking = false;
        if (_isDefiniteFailure(code)) {
          _pendingReactionKey = null;
          _pendingReactionTargetId = null;
        }
      });
      if (code == 'thread_not_found') {
        _popThreadGone();
        return;
      }
      AppSnack.error(context, switch (code) {
        'request_in_progress' =>
          'This reaction is still being sent. Wait a moment, then retry.',
        'social_send_outcome_uncertain' =>
          'Meta may have received this reaction. Check the conversation before trying again.',
        'social_token_expired' =>
          'Meta access expired. Ask an admin to reconnect Facebook.',
        'social_connection_changed_retry' =>
          'The Meta connection changed while this reaction was sending. Tap react again to retry safely.',
        'reaction_not_supported' =>
          'Meta does not support reactions for this activity.',
        'reaction_target_missing' || 'reaction_target_required' =>
          'Select an eligible inbound message or comment, then retry the reaction.',
        'messaging_window_closed' =>
          'The 24-hour Meta messaging window has closed for this conversation.',
        'social_connection_not_ready' || 'connection_not_ready' =>
          'The social connection is not ready. Ask an admin to reconnect.',
        'permission_not_ready' =>
          'Meta has not granted the permission required for this reaction. Ask an admin to reconnect permissions.',
        'social_provider_rate_limited' =>
          'Meta is rate limiting this account right now. Wait a minute, then retry the reaction.',
        'social_permission_missing' =>
          'Meta rejected this reaction because a required permission is missing. Ask an admin to reconnect the account.',
        'social_message_access_disabled' =>
          'Message access is turned off for this Instagram account. In the Instagram app, enable "Allow access to messages" under Connected tools, then retry.',
        'social_provider_rejected' when failure.providerMessage != null =>
          'Meta rejected the reaction: ${failure.providerMessage}',
        _ when code == null =>
          'The connection ended before delivery was confirmed. Meta may have received this reaction; check the conversation, then retry safely.',
        _ => 'Could not send the reaction.',
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _liking = false);
      AppSnack.error(
        context,
        'Delivery could not be confirmed. Meta may have received this reaction; check the conversation, then retry safely.',
      );
    }
  }

  Future<void> _loadAiState() async {
    final api = context.read<AiAgentApi?>();
    if (api == null) return;
    try {
      final st = await api.conversationForThread(widget.thread.id);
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
      await api.setThreadConversationState(
        widget.thread.id,
        state: pausing ? 'human' : 'ai',
      );
      if (!mounted) return;
      AppSnack.success(
        context,
        pausing
            ? 'AI paused for this thread — you are replying now.'
            : 'AI agent resumed for this thread.',
      );
      await _loadAiState();
    } catch (_) {
      if (mounted) AppSnack.error(context, 'Could not change the AI state.');
    } finally {
      if (mounted) setState(() => _aiBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final canReact = _canReact;
    final reactionLabel = widget.thread.platform == 'instagram'
        ? 'React to selected message'
        : 'Like selected comment';
    return AppSideSheetScaffold(
      resizeToAvoidBottomInset: false,
      title: widget.thread.identityLabel,
      onClose: () => Navigator.of(context).pop(_SocialThreadSheetResult.closed),
      actions: [
        if (_aiState?.hasAgent == true)
          IconButton(
            key: const ValueKey('social-thread-ai-toggle'),
            tooltip: _aiState!.aiActive ? 'Pause AI' : 'Resume AI',
            onPressed: _aiBusy ? null : _toggleAi,
            icon: Icon(
              _aiState!.aiActive
                  ? Icons.pause_circle_outline_rounded
                  : Icons.smart_toy_outlined,
            ),
          ),
        if (widget.thread.customerId != null)
          IconButton(
            tooltip: 'Open CRM lead',
            onPressed: () {
              final router = GoRouter.of(context);
              Navigator.of(context).pop(_SocialThreadSheetResult.navigated);
              router.push('/app/leads/${widget.thread.customerId}');
            },
            icon: const Icon(Icons.person_search_rounded),
          ),
        if (widget.thread.customerId == null)
          IconButton(
            tooltip: 'Link existing CRM lead',
            onPressed: () => Navigator.of(
              context,
            ).pop(_SocialThreadSheetResult.linkCustomer),
            icon: const Icon(Icons.person_add_alt_1_rounded),
          ),
        if (canReact)
          IconButton(
            tooltip: reactionLabel,
            onPressed: _liking ? null : _like,
            icon: _liking
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.thumb_up_alt_outlined),
          ),
      ],
      body: _body(),
      bottomNavigationBar: _replyAllowed ? _composerBar() : _replyBlockedBar(),
    );
  }

  Widget _body() {
    if (_loading) {
      return const BrandLoadingView(message: 'Loading conversation...');
    }
    if (_error != null) {
      return AppErrorState(
        title: 'Conversation unavailable',
        message: _error!,
        onRetry: _load,
      );
    }
    if (_messages.isEmpty) {
      return const EmptyState(
        title: 'No messages in this thread',
        message: 'New activity will appear here automatically.',
      );
    }
    // Interleave a day separator whenever the calendar day changes so long
    // histories stay scannable; entries are either a DateTime (separator) or
    // a SocialMessage (bubble).
    final entries = <Object>[];
    DateTime? separatorDay;
    for (final message in _messages) {
      final localDay = message.occurredAt.toLocal();
      if (separatorDay == null ||
          !DateUtils.isSameDay(separatorDay, localDay)) {
        separatorDay = localDay;
        entries.add(localDay);
      }
      entries.add(message);
    }
    return ListView.builder(
      controller: _scroll,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.all(AppSpacing.md),
      itemCount: entries.length + (_nextBefore == null ? 0 : 1),
      itemBuilder: (context, index) {
        if (_nextBefore != null && index == 0) {
          return Center(
            child: TextButton.icon(
              onPressed: _loadingEarlier ? null : _loadEarlier,
              icon: _loadingEarlier
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.history_rounded, size: 18),
              label: const Text('Load earlier'),
            ),
          );
        }
        final entry = entries[index - (_nextBefore == null ? 0 : 1)];
        if (entry is DateTime) return SocialDaySeparator(date: entry);
        final message = entry as SocialMessage;
        final replyEligible = _replyTargetEligible(message);
        final reactionEligible = _reactionTargetEligible(message);
        return SocialMessageBubble(
          key: ValueKey('social-message-${message.id}'),
          message: message,
          onSelectReplyTarget: _replyAllowed && replyEligible
              ? () => _selectReplyTarget(message)
              : null,
          replyTargetSelected: _selectedReplyTargetId == message.id,
          replyTargetTooltip: 'Use as reply target',
          onSelectReactionTarget: _reactionAllowed && reactionEligible
              ? () => _selectReactionTarget(message)
              : null,
          reactionTargetSelected: _selectedReactionTargetId == message.id,
          reactionTargetTooltip: widget.thread.platform == 'instagram'
              ? 'Use as reaction target'
              : 'Use as like target',
        );
      },
    );
  }

  String get _replyBlockedMessage => switch (_replyBlocker) {
    'connection_not_ready' || 'social_connection_not_ready' =>
      'Reply is unavailable because this Meta account is disconnected. Ask an admin to reconnect it in Integration.',
    'social_token_expired' =>
      'Meta access has expired. Ask an admin to reconnect this account in Integration.',
    'permission_not_ready' =>
      'Meta has not granted the permission required for this reply. Ask an admin to reconnect permissions in Integration.',
    'reply_not_supported' =>
      'Meta does not support replies to this activity. Open a message or comment conversation to reply.',
    'messaging_window_closed' =>
      'The 24-hour Meta messaging window has closed. A new inbound message will reopen replies.',
    _ =>
      'Reply availability could not be verified. Refresh the inbox, then ask an admin to check the Meta connection if it remains blocked.',
  };

  Widget _replyBlockedBar() => HrmsClayControlBar(
    safeBottom: true,
    padding: const EdgeInsets.all(AppSpacing.md),
    child: Row(
      children: [
        Icon(Icons.info_outline_rounded, color: context.colors.textSecondary),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Text(
            _replyBlockedMessage,
            style: TextStyle(
              color: context.colors.textSecondary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    ),
  );

  Widget _replyTargetStatus() {
    final target = _selectedReplyTarget;
    final hasTarget = target != null && _replyTargetEligible(target);
    final visibleLabel = hasTarget
        ? 'Replying to: ${_targetSummary(target)}'
        : _loading
        ? 'Finding the latest inbound message...'
        : 'No eligible inbound message is available to reply to.';
    // Shared pill (AppChip) instead of a bare icon+text row; the visible
    // 'Replying to:' prefix and the live-region screen-reader label formats
    // are locked and must stay byte-identical.
    return Semantics(
      container: true,
      liveRegion: true,
      label: hasTarget
          ? 'Reply target selected: ${_targetSummary(target)}'
          : visibleLabel,
      child: ExcludeSemantics(
        child: Row(
          children: [
            Flexible(
              child: AppChip(
                label: visibleLabel,
                variant: hasTarget
                    ? AppChipVariant.info
                    : AppChipVariant.neutral,
                icon: hasTarget
                    ? Icons.reply_rounded
                    : Icons.info_outline_rounded,
              ),
            ),
          ],
        ),
      ),
    );
  }

  double get _keyboardInset {
    final mediaInset = MediaQuery.viewInsetsOf(context).bottom;
    final view = View.of(context);
    final rawViewInset = view.viewInsets.bottom / view.devicePixelRatio;
    return mediaInset > rawViewInset ? mediaInset : rawViewInset;
  }

  Widget _composerBar() => HrmsClayControlBar(
    safeBottom: true,
    padding: EdgeInsets.fromLTRB(
      AppSpacing.md,
      AppSpacing.sm,
      AppSpacing.md,
      _keyboardInset + (_keyboardInset > 0 ? AppSpacing.sm : AppSpacing.md),
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _replyTargetStatus(),
        const SizedBox(height: AppSpacing.sm),
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: SocialComposerField(
                controller: _composer,
                hint: 'Write a reply',
                autofocus: widget.focusComposer,
                onSubmitted: (_) => _send(),
                enabled: _canReply && !_loading && _error == null && !_sending,
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            SocialSendButton(
              sending: _sending,
              onPressed: !_canReply || _loading || _error != null || _sending
                  ? null
                  : _send,
            ),
          ],
        ),
      ],
    ),
  );
}
