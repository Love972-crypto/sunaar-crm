import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/hrms_clay.dart';
import '../../core/inr_format.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/ai_skip_reasons.dart';
import '../../core/theme.dart';
import '../../core/date_format.dart';
import '../../models/ai_agent.dart';
import '../../models/whatsapp_template.dart';
import '../../services/ai_agent_api.dart';
import '../../services/whatsapp_template_api.dart';
import '../../core/save_bytes.dart';
import '../../widgets/ai_knowledge_panel.dart';
import '../../widgets/ai_provider_visuals.dart';
import '../../widgets/app_inline_actions.dart';
import '../../widgets/app_action_row.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_confirm.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/app_text_field.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/form_section.dart';
import '../../widgets/settings_list.dart';
import '../../widgets/social_inbox_widgets.dart';
import '../../widgets/stat_grid.dart';
import 'app_shell.dart';

/// The page-level header inset. Carries `context.workforceHeaderPadding` — the
/// shared W4/W5 body contract (`D-401`): the gutter the KPI strip shares with
/// the workspace below it, plus the body's top pad above and the section gap
/// below. Tests read the inset through this key.
const Key aiAgentsHeaderKey = ValueKey<String>('ai-agents-header');

/// Everything under that header — the agents section and the knowledge panel,
/// side by side from 1024 and stacked below it — at the SAME gutter
/// (`context.workforceBodyPadding`). The header already spent the top pad, so
/// this opens at 0 and closes with the contract's bottom pad plus the extended
/// FAB's clearance so "New AI agent" never covers the last row.
const Key aiAgentsBodyKey = ValueKey<String>('ai-agents-body');

/// The server-has-no-encryption-key banner, when it is shown. Its only inset is
/// the gap to the KPI strip under it, which is `context.workforceGap` — the same
/// section gap the header block spends below itself.
const Key aiAgentsNoticeKey = ValueKey<String>('ai-agents-notice');

/// AI Agents (22-Aug-2026) — CRM Settings → AI agents. Admin builds chatbots that answer
/// WhatsApp / Facebook / Instagram customers with the tenant's OWN LLM key (OpenAI, Claude,
/// Gemini, OpenRouter, Groq, xAI or a self-hosted Ollama / OpenAI-compatible server).
/// Bounded registry (a workspace has a handful of agents) → cards + side-sheet editor + a real
/// playground that calls the backend (no canned replies).
///
/// Body geometry (`D-401`): [aiAgentsHeaderKey] carries
/// [ResponsiveContext.workforceHeaderPadding] and [aiAgentsBodyKey] carries
/// [ResponsiveContext.workforceBodyPadding], so the KPI strip and the workspace
/// under it start at the same x on every band. The side sheets keep their own
/// internal insets — only the page gutter is the contract's.
class AiAgentsPage extends StatefulWidget {
  const AiAgentsPage({super.key});

  @override
  State<AiAgentsPage> createState() => _AiAgentsPageState();
}

class _AiAgentsPageState extends State<AiAgentsPage> {
  List<AiAgent> _agents = const [];
  AiProviderCatalog? _catalog;
  bool _loading = true;
  String? _error;
  int?
  _knowledgeCount; // reported by the knowledge panel once its list is loaded
  // The panel keeps its State (docs, an in-flight upload batch) across the Row ↔ Column switch.
  final _knowledgeKey = GlobalKey<State<AiKnowledgePanel>>();
  int _reloadToken = 0; // bumped on every page refresh → the panel reloads too

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  Future<void> _fetch() async {
    setState(() {
      _loading =
          _catalog ==
          null; // first load only — a refresh keeps the loaded page on screen
      _error = null;
      _reloadToken += 1;
    });
    try {
      final api = context.read<AiAgentApi>();
      final results = await Future.wait([api.list(), api.providers()]);
      if (!mounted) return;
      setState(() {
        _agents = results[0] as List<AiAgent>;
        _catalog = results[1] as AiProviderCatalog;
        _loading = false;
      });
    } on AiAgentsNotMigrated {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error =
            'AI agents are not enabled on this server yet (migration pending).';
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
        _error = 'Could not load AI agents.';
      });
    }
  }

  static String _errMsg(DioException e) {
    final data = e.response?.data;
    final code = data is Map ? data['error']?.toString() : null;
    if (e.response?.statusCode == 403 || code == 'forbidden') {
      return 'Only an admin can manage AI agents.';
    }
    if (code == 'plan_upgrade_required') {
      return 'AI agents are not included in your plan.';
    }
    if (code == 'not_migrated') {
      return 'AI agents are not enabled on this server yet (a pending update).';
    }
    if (code == 'ai_agents_disabled') {
      return 'AI agents are switched off on this server.';
    }
    if (e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.receiveTimeout) {
      return 'Could not reach the server. Check your connection and retry.';
    }
    return 'Could not load AI agents.';
  }

  Future<void> _openEditor([AiAgent? existing]) async {
    final catalog = _catalog;
    if (catalog == null) return;
    final saved = await showAppSideSheet<bool>(
      context,
      child: _AgentEditorSheet(
        api: context.read<AiAgentApi>(),
        catalog: catalog,
        existing: existing,
      ),
    );
    // The sheet pops true when ANY save happened (Save, or the pre-save of Test connection) — even
    // when the admin then closes it with the X / scrim.
    if (saved == true && mounted) await _fetch();
  }

  Future<void> _openActivity() async {
    await showAppSideSheet<void>(
      context,
      child: _ActivitySheet(api: context.read<AiAgentApi>()),
    );
  }

  Future<void> _openPlayground(AiAgent agent) async {
    await showAppSideSheet<void>(
      context,
      child: _PlaygroundSheet(api: context.read<AiAgentApi>(), agent: agent),
    );
  }

  Future<void> _delete(AiAgent agent) async {
    final result = await showAppConfirm(
      context,
      title: 'Delete “${agent.name}”?',
      message:
          'The agent stops replying immediately. Conversations and usage history are kept.',
      confirmLabel: 'Delete',
      danger: true,
    );
    if (!result.confirmed || !mounted) return;
    try {
      await context.read<AiAgentApi>().delete(agent.id);
      if (!mounted) return;
      AppSnack.success(context, 'AI agent deleted.');
      await _fetch();
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not delete the agent.');
    }
  }

  Future<void> _toggleEnabled(AiAgent agent, bool enabled) async {
    try {
      await context.read<AiAgentApi>().update(agent.id, {'enabled': enabled});
      if (!mounted) return;
      AppSnack.success(
        context,
        enabled ? '${agent.name} is live.' : '${agent.name} is paused.',
      );
      await _fetch();
    } on DioException catch (e) {
      if (!mounted) return;
      AppSnack.error(context, _saveError(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'crm-settings',
      pageVisualId: 'crm-ai-agents',
      title: 'AI Agents',
      showBack: true,
      backFallback: '/app/crm-settings',
      floatingActionButton: (_loading || _error != null || _catalog == null)
          ? null
          : FloatingActionButton.extended(
              key: const ValueKey('ai-agents-new'),
              onPressed: () => _openEditor(),
              backgroundColor: AppColors.primary,
              icon: const Icon(Icons.add, color: Colors.white),
              label: const Text(
                'New AI agent',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
      child: _body(),
    );
  }

  Widget _body() {
    if (_loading) return const BrandLoadingView(message: 'Loading AI agents');
    if (_error != null) {
      return AppErrorState(
        title: 'Could not load AI agents',
        message: _error!,
        onRetry: _fetch,
      );
    }
    // The page gutter is the shared W4/W5 body contract, banded by `anvBandFor`
    // at 600 and 1024: 28 / 28 / 16 across, 24 / 24 / 16 down, section gap
    // 16 / 16 / 12. What it replaces was a two-way switch on `Responsive`,
    // whose edge is 900 — so a 700px window took a phone's inset and a 1000px
    // window a desktop's, and both were wrong against the contract's 600 and
    // 1024 edges. (The superseded expression is deliberately not quoted here: a
    // source-text guard grepping for a forbidden token matches the comment
    // explaining its absence as happily as real code.)
    //
    // Figma CRM configuration › AI agents — Desktop `521:4310` / DARK
    // `521:4444`. There is no tablet or mobile frame for this screen, so the
    // mobile row (16 / 16 / 12) is the house convention every other adopted
    // body already uses rather than a frame-backed number — and the route does
    // render on a phone inside the nav shell, so the phone widths are asserted,
    // not skipped.
    final body = context.workforceBodyPadding;
    final catalog = _catalog;
    final knowledge = AiKnowledgePanel(
      key: _knowledgeKey,
      api: context.read<AiAgentApi>(),
      reloadToken: _reloadToken,
      onDocumentsChanged: (docs) {
        if (!mounted || _knowledgeCount == docs.length) return;
        setState(() => _knowledgeCount = docs.length);
      },
    );
    return RefreshIndicator(
      onRefresh: _fetch,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          Padding(
            key: aiAgentsHeaderKey,
            padding: context.workforceHeaderPadding,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (catalog != null && !catalog.encryptionReady)
                  Padding(
                    key: aiAgentsNoticeKey,
                    padding: EdgeInsets.only(bottom: context.workforceGap),
                    child: _notice(
                      icon: Icons.lock_outline_rounded,
                      color: AppColors.warning,
                      text:
                          'Encryption is not configured on the server, so provider keys cannot be saved yet.',
                    ),
                  ),
                _kpiStrip(),
              ],
            ),
          ),
          Padding(
            key: aiAgentsBodyKey,
            padding: EdgeInsets.fromLTRB(
              body.left,
              body.top,
              body.right,
              body.bottom + _fabClearance,
            ),
            // Workspace: agents left, knowledge right from the 1024 screen breakpoint (the same
            // threshold every table/card page uses); stacked below.
            child: context.useDataTable
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(flex: 3, child: _agentsSection()),
                      const SizedBox(width: AppSpacing.lg),
                      Expanded(flex: 2, child: knowledge),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _agentsSection(),
                      const SizedBox(height: AppSpacing.lg),
                      knowledge,
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  /// Scroll room under the last row so the extended "New AI agent" FAB never
  /// sits on top of it. The contract's own bottom pad supplies the rest.
  static const double _fabClearance = 96;

  Widget _kpiStrip() {
    final live = _agents.where((a) => a.isLive).length;
    var replies = 0;
    var free = 0;
    var spent = 0.0;
    for (final a in _agents) {
      replies += a.usageMonth.replies;
      free += a.usageMonth.freeReplies;
      spent += a.usageMonth.costInr;
    }
    return StatGrid(
      key: const ValueKey('ai-agents-kpis'),
      tabletCols: 2, // 2×2 on tablet, never 3 + 1
      children: [
        StatTile(
          label: 'Live agents',
          value: '$live / ${_agents.length}',
          color: AppColors.primary,
          icon: Icons.smart_toy_outlined,
        ),
        StatTile(
          label: 'Replies this month',
          value: '$replies',
          color: AppColors.success,
          icon: Icons.forum_outlined,
          caption: free > 0 ? '$free free (from FAQ)' : null,
        ),
        StatTile(
          label: 'Spent this month',
          value: formatCompactMoney(spent),
          color: AppColors.tertiary,
          icon: Icons.receipt_long_outlined,
        ),
        StatTile(
          label: 'Knowledge sources',
          value: _knowledgeCount == null ? '—' : '$_knowledgeCount',
          color: AppColors.secondary,
          icon: Icons.menu_book_outlined,
        ),
      ],
    );
  }

  /// One raised section for the agents (flat rows inside — never a raised card in a raised card).
  Widget _agentsSection() {
    final colors = context.colors;
    return Container(
      key: const ValueKey('ai-agents-section'),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: colors.softBorder),
        boxShadow: colors.isDark ? null : AppShadow.sm,
      ),
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.smart_toy_outlined,
                color: AppColors.secondary,
                size: 20,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  'AI agents',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: context.sectionTitleSize,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              if (_agents.isNotEmpty)
                AppChip(
                  label:
                      '${_agents.length} agent${_agents.length == 1 ? '' : 's'}',
                  icon: Icons.hub_outlined,
                  dense: true,
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          AppInlineActions(
            items: [
              AppInlineAction(
                key: const ValueKey('ai-agents-activity'),
                label: 'Activity',
                icon: Icons.receipt_long_outlined,
                onPressed: _agents.isEmpty ? null : _openActivity,
              ),
              AppInlineAction(
                key: const ValueKey('ai-agents-new-inline'),
                label: 'New agent',
                icon: Icons.add_rounded,
                primary: true,
                onPressed: _catalog == null ? null : () => _openEditor(),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          if (_agents.isEmpty)
            EmptyState(
              embedded: true,
              title: 'No AI agents yet',
              message:
                  'Create an agent with your own OpenAI, Claude, Gemini, Groq, OpenRouter, xAI or Ollama key and let it answer customers on WhatsApp, Facebook and Instagram.',
              actionLabel: 'Create your first agent',
              onAction: () => _openEditor(),
            )
          else
            for (final agent in _agents)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                child: _agentCard(agent),
              ),
        ],
      ),
    );
  }

  Widget _notice({
    required IconData icon,
    required Color color,
    required String text,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: color),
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

  Widget _agentCard(AiAgent agent) {
    final colors = context.colors;
    final provider = _catalog?.providers
        .where((p) => p.id == agent.provider)
        .map((p) => p.label)
        .firstOrNull;
    // Audit 26-Aug-2026 (P0-4). Most specific blocker first, so the chip names the ONE thing to fix.
    // 'Not verified' is the state that used to render as Live: switched on and bound to a channel,
    // but nobody has ever proved this key/endpoint/model can reach the provider - and the backend
    // clears that proof whenever the key or endpoint changes.
    final (statusLabel, statusVariant, statusIcon) = agent.hasError
        ? (
            'Needs attention',
            AppChipVariant.danger,
            Icons.error_outline_rounded,
          )
        : !agent.enabled
        ? ('Paused', AppChipVariant.neutral, Icons.pause_circle_outline_rounded)
        : !agent.hasEnabledChannel
        ? ('No channel', AppChipVariant.warning, Icons.link_off_rounded)
        : !agent.isVerified
        ? ('Not verified', AppChipVariant.warning, Icons.shield_outlined)
        : ('Live', AppChipVariant.success, Icons.check_circle_outline_rounded);
    final usage = agent.usageMonth;
    return Container(
      key: ValueKey('ai-agent-card-${agent.id}'),
      decoration: BoxDecoration(
        color: colors.surfaceElevated,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: colors.softBorder),
      ),
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AiProviderBadge(provider: agent.provider, size: 40),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      agent.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 15.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${provider ?? agent.provider} · ${agent.model}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              AppChip(
                label: statusLabel,
                variant: statusVariant,
                icon: statusIcon,
                dense: true,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: AppSpacing.xs,
            runSpacing: AppSpacing.xs,
            children: [
              for (final c in agent.channels)
                AppChip(
                  label: c.label,
                  icon: switch (c.channel) {
                    'whatsapp' => Icons.chat_bubble_outline_rounded,
                    'instagram' => Icons.camera_alt_outlined,
                    _ => Icons.forum_outlined,
                  },
                  variant: AppChipVariant.info,
                  dense: true,
                ),
              if (agent.channels.isEmpty)
                const AppChip(
                  label: 'No channel bound',
                  icon: Icons.link_off_rounded,
                  dense: true,
                ),
              AppChip(
                label:
                    '${usage.replies} repl${usage.replies == 1 ? 'y' : 'ies'} · ₹${usage.costInr.toStringAsFixed(2)} this month',
                icon: Icons.receipt_long_outlined,
                dense: true,
              ),
            ],
          ),
          if (agent.hasError) ...[
            const SizedBox(height: AppSpacing.sm),
            Text(
              agent.lastError!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: AppColors.errorInk,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          const SizedBox(height: AppSpacing.sm),
          SettingsListSwitchRow(
            value: agent.enabled,
            icon: Icons.power_settings_new_rounded,
            title: agent.enabled ? 'Replying' : 'Paused',
            subtitle: agent.enabled
                ? 'Answers new customer messages'
                : 'Stored, not answering',
            enabled: true,
            onChanged: (v) => _toggleEnabled(agent, v),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              IconButton(
                key: ValueKey('ai-agent-test-${agent.id}'),
                tooltip: 'Test in playground',
                icon: Icon(
                  Icons.forum_outlined,
                  color: AppColors.primary,
                  size: 20,
                ),
                onPressed: () => _openPlayground(agent),
              ),
              IconButton(
                key: ValueKey('ai-agent-edit-${agent.id}'),
                tooltip: 'Edit',
                icon: Icon(
                  Icons.edit_outlined,
                  color: colors.textSecondary,
                  size: 20,
                ),
                onPressed: () => _openEditor(agent),
              ),
              IconButton(
                tooltip: 'Delete',
                icon: const Icon(
                  Icons.delete_outline,
                  color: AppColors.error,
                  size: 20,
                ),
                onPressed: () => _delete(agent),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

String _saveError(
  DioException e, {
  String fallback = 'Could not save the agent.',
}) {
  final data = e.response?.data;
  final code = data is Map ? data['error']?.toString() : null;
  final detail = data is Map ? data['detail']?.toString() : null;
  return switch (code) {
    'too_many_requests' => 'Too many requests — wait a minute and try again.',
    'not_migrated' =>
      'AI agents are not enabled on this server yet (migration pending).',
    'migration_required' =>
      'Collected details and WhatsApp templates need a server update — ask your admin to run the pending migration, then save again.',
    'ai_agents_disabled' => 'AI agents are switched off on this server.',
    'not_found' => 'That agent no longer exists — refresh the list.',
    'agent_not_found' => 'That agent no longer exists — refresh the list.',
    'provider_mismatch' || 'base_url_mismatch' =>
      'Paste the API key again to use it with a different provider or server.',
    'no_phone' => 'This customer has no phone number.',
    'internal_error' => 'Something went wrong on the server. Please try again.',
    'channel_already_bound' =>
      'Another agent already answers that channel. Pause it first or remove its channel.',
    'encryption_not_configured' =>
      'Encryption is not configured on the server — keys cannot be saved yet.',
    'llm_base_url_required' => 'Enter the server URL for this provider.',
    'llm_url_must_be_https' =>
      'The server URL must be https:// and reachable from the internet (use a tunnel for a local machine).',
    'llm_private_address_blocked' || 'llm_resolves_to_private_address' =>
      'Private network addresses are not allowed. Expose the server through a public https URL.',
    'llm_url_credentials_not_allowed' =>
      'Do not put a username or password in the URL — use the API key field.',
    'llm_invalid_url' => 'That server URL is not valid.',
    'plan_upgrade_required' => 'AI agents are not included in your plan.',
    'invalid_body' => 'Please check the highlighted fields.',
    'llm_error' =>
      detail != null && detail.isNotEmpty
          ? 'The provider rejected the request: $detail'
          : 'The provider rejected the request.',
    'budget_exceeded' => 'This agent has reached its budget cap for now.',
    _ => fallback,
  };
}

// ─────────────────────────────────────────────────────────────────────────────
// Editor
// ─────────────────────────────────────────────────────────────────────────────

class _AgentEditorSheet extends StatefulWidget {
  const _AgentEditorSheet({
    required this.api,
    required this.catalog,
    this.existing,
  });

  final AiAgentApi api;
  final AiProviderCatalog catalog;
  final AiAgent? existing;

  @override
  State<_AgentEditorSheet> createState() => _AgentEditorSheetState();
}

class _AgentEditorSheetState extends State<_AgentEditorSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _business;
  late final TextEditingController _baseUrl;
  final _apiKey = TextEditingController();
  late final TextEditingController _instructions;
  late final TextEditingController _disclosure;
  late final TextEditingController _handoffKeywords;
  late final TextEditingController _handoffMessage;
  late final TextEditingController _temperature;
  late final TextEditingController _maxTokens;
  late final TextEditingController _contextMessages;
  late final TextEditingController _dailyCap;
  late final TextEditingController _monthlyCap;
  late final TextEditingController _costCap;
  late final TextEditingController _repliesPerDay;
  late final TextEditingController _cooldown;
  late final TextEditingController _humanPause;

  late String _provider;
  late String _model;
  late String _tone;
  late String _language;
  late bool _enabled;
  late bool _disclosureEnabled;
  late bool _handoffEnabled;
  late bool _faqDirectAnswer;
  late List<AiCaptureField> _capture;
  late List<AiTemplateAction> _templateActions;
  List<WhatsAppTemplate> _approvedTemplates = const [];
  bool _templatesLoading = false;
  bool _templatesLoaded = false;
  // One controller per template action, kept across rebuilds so the caret never jumps mid-sentence.
  final Map<String, TextEditingController> _whenCtl = {};
  bool _showAdvanced = false;
  late Set<String> _channels;

  List<AiModelOption> _models = const [];
  bool _modelsLoading = false;
  String? _modelsError;
  bool _saving = false;
  bool _validating = false;
  AiValidation? _validation;
  String? _savedId;
  bool _dirtySaved = false; // a server-side save happened in this sheet
  Timer?
  _autoLoad; // key / server URL typed → models refresh without a button press
  static const _customModelId = '__custom__';
  // What the SERVER holds for this agent right now (updated on every successful save) — guards and
  // auto-loads compare against this, never against the widget's original `existing`.
  String? _savedProvider;
  String _savedBaseUrl = '';
  String _savedModel = '';
  bool _savedKeySet = false;
  int _modelsSeq =
      0; // ignores a models response that belongs to an earlier provider / URL

  static const _languages = [
    AppSearchableItem('auto', 'Match the customer (auto)'),
    AppSearchableItem('en', 'English'),
    AppSearchableItem('hi', 'Hindi'),
    AppSearchableItem('hinglish', 'Hinglish'),
    AppSearchableItem('gu', 'Gujarati'),
    AppSearchableItem('mr', 'Marathi'),
    AppSearchableItem('ta', 'Tamil'),
    AppSearchableItem('te', 'Telugu'),
    AppSearchableItem('bn', 'Bengali'),
  ];

  static const _toneLabels = {
    'friendly': 'Friendly',
    'professional': 'Professional',
    'concise': 'Short and direct',
    'warm': 'Warm and empathetic',
    'playful': 'Playful',
  };

  AiProviderInfo get _providerInfo => widget.catalog.providers.firstWhere(
    (p) => p.id == _provider,
    orElse: () => widget.catalog.providers.first,
  );

  @override
  void initState() {
    super.initState();
    final a = widget.existing;
    _savedId = a?.id;
    _savedProvider = a?.provider;
    _savedBaseUrl = (a?.baseUrl ?? '').trim();
    _savedModel = a?.model ?? '';
    _savedKeySet = a?.apiKeySet == true;
    _name = TextEditingController(text: a?.name ?? '');
    _business = TextEditingController(text: a?.businessName ?? '');
    _baseUrl = TextEditingController(text: a?.baseUrl ?? '');
    _instructions = TextEditingController(text: a?.instructions ?? '');
    _disclosure = TextEditingController(text: a?.disclosureText ?? '');
    _handoffKeywords = TextEditingController(
      text: (a?.handoffKeywords ?? const []).join(', '),
    );
    _handoffMessage = TextEditingController(text: a?.handoffMessage ?? '');
    _temperature = TextEditingController(
      text: (a?.temperature ?? 0.4).toStringAsFixed(1),
    );
    _maxTokens = TextEditingController(text: '${a?.maxOutputTokens ?? 400}');
    _contextMessages = TextEditingController(
      text: '${a?.maxContextMessages ?? 20}',
    );
    _dailyCap = TextEditingController(text: a?.dailyTokenCap?.toString() ?? '');
    _monthlyCap = TextEditingController(
      text: a?.monthlyTokenCap?.toString() ?? '',
    );
    _costCap = TextEditingController(
      text: a?.monthlyCostCapInr?.toStringAsFixed(0) ?? '',
    );
    _repliesPerDay = TextEditingController(
      text: '${a?.maxRepliesPerDay ?? 40}',
    );
    _cooldown = TextEditingController(text: '${a?.replyCooldownSeconds ?? 2}');
    _humanPause = TextEditingController(text: '${a?.humanPauseMinutes ?? 120}');
    _provider = a?.provider ?? 'openai';
    _model = a?.model ?? '';
    _tone = a?.tone ?? 'friendly';
    _language = a?.language ?? 'auto';
    _enabled = a?.enabled ?? false;
    _disclosureEnabled = a?.disclosureEnabled ?? true;
    _handoffEnabled = a?.handoffEnabled ?? true;
    _faqDirectAnswer = a?.faqDirectAnswer ?? true;
    _capture = [...(a?.captureFields ?? const <AiCaptureField>[])];
    _templateActions = [...(a?.templateActions ?? const <AiTemplateAction>[])];
    _channels = {
      for (final c in a?.channels ?? const <AiAgentChannel>[])
        if (c.enabled) c.channel,
    };
    if (a == null) _channels = {'whatsapp'};
    if (a != null && (a.apiKeySet || a.isCustomEndpoint)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _loadModels());
    }
  }

  @override
  void dispose() {
    _autoLoad?.cancel();
    for (final c in [
      _name,
      _business,
      _baseUrl,
      _apiKey,
      _instructions,
      _disclosure,
      _handoffKeywords,
      _handoffMessage,
      _temperature,
      _maxTokens,
      _contextMessages,
      _dailyCap,
      _monthlyCap,
      _costCap,
      _repliesPerDay,
      _cooldown,
      _humanPause,
      ..._whenCtl.values,
    ]) {
      c.dispose();
    }
    _whenCtl.clear();
    super.dispose();
  }

  static String _stripSlash(String s) =>
      s.trim().replaceAll(RegExp(r'/+$'), '');

  /// The saved key still applies: same provider and (for self-hosted) the same server URL.
  bool get _sameEndpointAsSaved =>
      _savedId != null &&
      _savedProvider == _provider &&
      (!_providerInfo.custom ||
          _stripSlash(_baseUrl.text) == _stripSlash(_savedBaseUrl));

  bool get _hasKeySource =>
      _apiKey.text.trim().isNotEmpty ||
      (_savedKeySet && _sameEndpointAsSaved) ||
      _providerInfo.custom;

  Future<void> _loadModels() async {
    if (_modelsLoading) return;
    if (_providerInfo.custom && _baseUrl.text.trim().isEmpty) {
      setState(() => _modelsError = 'Enter the server URL first.');
      return;
    }
    if (!_hasKeySource) {
      setState(() => _modelsError = 'Paste the API key first.');
      return;
    }
    setState(() {
      _modelsLoading = true;
      _modelsError = null;
    });
    final seq = ++_modelsSeq;
    final reqProvider = _provider;
    final reqUrl = _stripSlash(_baseUrl.text);
    bool stale() =>
        !mounted ||
        seq != _modelsSeq ||
        reqProvider != _provider ||
        reqUrl != _stripSlash(_baseUrl.text);
    try {
      final models = await widget.api.models(
        provider: _provider,
        apiKey: _apiKey.text.trim().isEmpty ? null : _apiKey.text.trim(),
        baseUrl: _providerInfo.custom ? _baseUrl.text.trim() : null,
        // The stored key is only usable against the endpoint it was saved for.
        agentId: _apiKey.text.trim().isEmpty && _sameEndpointAsSaved
            ? _savedId
            : null,
      );
      if (stale()) return;
      setState(() {
        _models = models.where((m) => !m.embedding).toList();
        _modelsLoading = false;
        if (_model.isEmpty && _models.isNotEmpty) {
          _model = _cheapest()?.id ?? _models.first.id;
        }
      });
    } on DioException catch (e) {
      if (stale()) return;
      setState(() {
        _modelsLoading = false;
        _modelsError = _saveError(e, fallback: 'Could not load models.');
      });
    } catch (_) {
      if (stale()) return;
      setState(() {
        _modelsLoading = false;
        _modelsError = 'Could not load models.';
      });
    }
  }

  AiModelOption? _cheapest() {
    final priced = _models.where((m) => m.hasPrice).toList()
      ..sort((a, b) => a.typicalReplyUsd!.compareTo(b.typicalReplyUsd!));
    return priced.firstOrNull;
  }

  /// What the Model dropdown offers: the live list from the key when loaded, else the seeded
  /// catalogue for the provider (self-hosted providers have none until their server answers).
  List<AiModelOption> get _modelChoices =>
      _models.isNotEmpty ? _models : _providerInfo.models;

  /// A pasted key (or a server URL) refreshes the model list by itself after a short pause.
  void _scheduleAutoLoad() {
    _autoLoad?.cancel();
    final key = _apiKey.text.trim();
    final url = _baseUrl.text.trim();
    final ready = _providerInfo.custom
        ? (Uri.tryParse(url)?.host.isNotEmpty ?? false)
        : key.length >= 16;
    if (!ready) return;
    _autoLoad = Timer(const Duration(milliseconds: 900), () {
      if (mounted && !_modelsLoading) _loadModels();
    });
  }

  Future<void> _promptCustomModel() async {
    final id = await showAppFormDialog<String>(
      context,
      child: _CustomModelDialog(initial: _model),
    );
    if (!mounted || id == null || id.trim().isEmpty) return;
    setState(() => _model = id.trim());
  }

  String _modelLabel(AiModelOption m) {
    if (!m.hasPrice) return m.id;
    return '${m.id} · \$${m.inputUsdPer1m!.toStringAsFixed(2)} in / \$${m.outputUsdPer1m!.toStringAsFixed(2)} out per 1M';
  }

  String? _estimateLine() {
    final m = _modelChoices.where((x) => x.id == _model).firstOrNull;
    if (m == null || !m.hasPrice) {
      if (_providerInfo.custom) return 'Self-hosted — no per-token cost.';
      return null;
    }
    final inr = m.typicalReplyUsd! * widget.catalog.usdInrRate;
    final per1000 = inr * 1000;
    return '≈ ₹${per1000.toStringAsFixed(0)} per 1,000 customer replies (typical reply: 600 in / 150 out tokens)';
  }

  Map<String, dynamic> _body() {
    int? optInt(TextEditingController c) {
      final t = c.text.trim();
      return t.isEmpty ? null : int.tryParse(t);
    }

    double? optDouble(TextEditingController c) {
      final t = c.text.trim();
      return t.isEmpty ? null : double.tryParse(t);
    }

    final keywords = _handoffKeywords.text
        .split(',')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    return {
      'name': _name.text.trim(),
      'business_name': _business.text.trim().isEmpty
          ? null
          : _business.text.trim(),
      'enabled': _enabled,
      'provider': _provider,
      'model': _model.trim(),
      'base_url': _providerInfo.custom ? _baseUrl.text.trim() : null,
      if (_apiKey.text.trim().isNotEmpty) 'api_key': _apiKey.text.trim(),
      'instructions': _instructions.text.trim(),
      'tone': _tone,
      'language': _language,
      'disclosure_enabled': _disclosureEnabled,
      'disclosure_text': _disclosure.text.trim().isEmpty
          ? null
          : _disclosure.text.trim(),
      'handoff_enabled': _handoffEnabled,
      'handoff_keywords': keywords,
      'handoff_message': _handoffMessage.text.trim().isEmpty
          ? null
          : _handoffMessage.text.trim(),
      'temperature': optDouble(_temperature) ?? 0.4,
      'max_output_tokens': optInt(_maxTokens) ?? 400,
      'max_context_messages': optInt(_contextMessages) ?? 20,
      'daily_token_cap': optInt(_dailyCap),
      'monthly_token_cap': optInt(_monthlyCap),
      'monthly_cost_cap_inr': optDouble(_costCap),
      'max_replies_per_day': optInt(_repliesPerDay) ?? 40,
      'reply_cooldown_seconds': optInt(_cooldown) ?? 2,
      'human_pause_minutes': optInt(_humanPause) ?? 120,
      'faq_direct_answer': _faqDirectAnswer,
      'capture_fields': [for (final f in _capture) f.toJson()],
      'template_actions': [for (final t in _templateActions) t.toJson()],
      'channels': [
        for (final c in _channels) {'channel': c},
      ],
    };
  }

  /// Returns true only when the server accepted the body.
  Future<bool> _save({bool close = true}) async {
    if (_saving) return false;
    if (!(_formKey.currentState?.validate() ?? false)) {
      AppSnack.warning(context, 'Please check the highlighted fields.');
      return false;
    }
    if (_model.trim().isEmpty) {
      AppSnack.warning(context, 'Choose a model.');
      return false;
    }
    // A key belongs to one provider + server: the server clears a stored key on a provider /
    // server-URL switch, so the guard compares against what the SERVER holds now (the sheet's own
    // earlier save counts — Test connection's pre-save must not lock the sheet).
    final keyOnServer = _savedKeySet && _sameEndpointAsSaved;
    if (!keyOnServer && !_providerInfo.custom && _apiKey.text.trim().isEmpty) {
      AppSnack.warning(context, 'Paste the provider API key.');
      return false;
    }
    setState(() => _saving = true);
    try {
      final body = _body();
      final agent = _savedId == null
          ? await widget.api.create(body)
          : await widget.api.update(_savedId!, body);
      if (!mounted) return false;
      _savedId = agent.id;
      _dirtySaved = true;
      _savedKeySet = body.containsKey('api_key') || keyOnServer;
      _savedProvider = _provider;
      _savedBaseUrl = _providerInfo.custom ? _baseUrl.text.trim() : '';
      _savedModel = _model.trim();
      _autoLoad
          ?.cancel(); // the key left the field; the stored one is used from now on
      _apiKey.clear();
      setState(() => _saving = false);
      AppSnack.success(context, 'AI agent saved.');
      if (close) {
        Navigator.of(context).pop(true);
      }
      return true;
    } on DioException catch (e) {
      if (!mounted) return false;
      setState(() => _saving = false);
      AppSnack.error(context, _saveError(e));
      return false;
    } catch (_) {
      if (!mounted) return false;
      setState(() => _saving = false);
      AppSnack.error(context, 'Could not save the agent.');
      return false;
    }
  }

  Future<void> _validate() async {
    if (_validating) return;
    // Test connection checks what is ON the server: save first when there is anything new
    // (a fresh key, a new agent, or any edit) and never test an old key after a failed save.
    final needsSave =
        _savedId == null ||
        _apiKey.text.trim().isNotEmpty ||
        _savedProvider != _provider ||
        _savedModel != _model.trim() ||
        (_providerInfo.custom &&
            _stripSlash(_savedBaseUrl) != _stripSlash(_baseUrl.text));
    if (needsSave) {
      final ok = await _save(close: false);
      if (!ok || _savedId == null) return;
    }
    setState(() => _validating = true);
    try {
      final v = await widget.api.validate(_savedId!);
      if (!mounted) return;
      setState(() {
        _validating = false;
        _validation = v;
        if (v.models.isNotEmpty) {
          _models = v.models.where((m) => !m.embedding).toList();
        }
      });
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _validating = false;
        _validation = AiValidation(
          ok: false,
          detail: _saveError(e, fallback: 'Could not test the connection.'),
        );
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _validating = false;
        _validation = const AiValidation(
          ok: false,
          detail: 'Could not reach the provider.',
        );
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final info = _providerInfo;
    return AppSideSheetScaffold(
      title: widget.existing == null ? 'Create AI agent' : 'Edit AI agent',
      onClose: () => Navigator.of(context).maybePop(_dirtySaved),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: AppButton(
            key: const ValueKey('ai-agent-save'),
            label: _saving ? 'Saving…' : 'Save agent',
            icon: Icons.save_outlined,
            fullWidth: true,
            loading: _saving,
            onPressed: _saving ? null : () => _save(),
          ),
        ),
      ),
      body: Form(
        key: _formKey,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FormSection(
                title: 'Identity',
                icon: Icons.badge_outlined,
                embedded: true,
                children: [
                  AppTextField(
                    key: const ValueKey('ai-agent-name'),
                    controller: _name,
                    label: 'Agent name *',
                    hint: 'Anvatrix assistant',
                    inputFormatters: [LengthLimitingTextInputFormatter(80)],
                    validator: (v) =>
                        (v ?? '').trim().isEmpty ? 'Name is required.' : null,
                  ),
                  const SizedBox(height: AppSpacing.md),
                  AppTextField(
                    controller: _business,
                    label: 'Business name the agent speaks for',
                    hint: 'Anvatrix',
                    inputFormatters: [LengthLimitingTextInputFormatter(120)],
                  ),
                  const SizedBox(height: AppSpacing.md),
                  SettingsListSwitchRow(
                    value: _enabled,
                    icon: Icons.power_settings_new_rounded,
                    title: 'Replying',
                    subtitle: _enabled
                        ? 'Answers new messages on the channels below'
                        : 'Saved but not answering yet',
                    enabled: true,
                    onChanged: (v) => setState(() => _enabled = v),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.lg),
              FormSection(
                title: 'Channels',
                icon: Icons.hub_outlined,
                embedded: true,
                children: [
                  for (final ch in widget.catalog.channels)
                    SettingsListSwitchRow(
                      value: _channels.contains(ch),
                      icon: switch (ch) {
                        'whatsapp' => Icons.chat_bubble_outline_rounded,
                        'instagram' => Icons.camera_alt_outlined,
                        _ => Icons.forum_outlined,
                      },
                      title: switch (ch) {
                        'whatsapp' => 'WhatsApp',
                        'instagram' => 'Instagram DM',
                        _ => 'Facebook Messenger',
                      },
                      subtitle: ch == 'whatsapp'
                          ? 'Replies inside the 24-hour service window'
                          : 'Replies inside Meta\'s 24-hour messaging window',
                      enabled: true,
                      onChanged: (v) => setState(() {
                        if (v) {
                          _channels.add(ch);
                        } else {
                          _channels.remove(ch);
                        }
                      }),
                    ),
                ],
              ),
              const SizedBox(height: AppSpacing.lg),
              FormSection(
                title: 'Model',
                icon: Icons.memory_outlined,
                embedded: true,
                children: [
                  AppSearchableSelect<String>(
                    key: const ValueKey('ai-agent-provider'),
                    value: _provider,
                    label: 'Provider',
                    icon: aiProviderVisual(_provider).icon,
                    items: [
                      for (final p in widget.catalog.providers)
                        AppSearchableItem(
                          p.id,
                          p.label,
                          leading: AiProviderBadge(provider: p.id, size: 22),
                        ),
                    ],
                    onChanged: (v) => setState(() {
                      _provider = v ?? 'openai';
                      _model = '';
                      _models = const [];
                      _modelsError = null;
                      _modelsLoading = false;
                      _modelsSeq += 1; // any in-flight listing is now stale
                      _validation = null;
                      _autoLoad?.cancel();
                    }),
                  ),
                  if (info.custom) ...[
                    const SizedBox(height: AppSpacing.md),
                    AppTextField(
                      key: const ValueKey('ai-agent-base-url'),
                      controller: _baseUrl,
                      label: 'Server URL',
                      hint: _provider == 'ollama'
                          ? 'https://ollama.your-domain.com (public https; tunnel for a local box)'
                          : 'https://llm.your-domain.com/v1',
                      icon: Icons.link_rounded,
                      keyboardType: TextInputType.url,
                      onChanged: (_) => _scheduleAutoLoad(),
                      validator: (v) {
                        final t = (v ?? '').trim();
                        if (t.isEmpty) return 'Server URL is required.';
                        final u = Uri.tryParse(t);
                        if (u == null || u.host.isEmpty) {
                          return 'Enter a full URL.';
                        }
                        return null;
                      },
                    ),
                  ],
                  const SizedBox(height: AppSpacing.md),
                  AppTextField(
                    key: const ValueKey('ai-agent-api-key'),
                    controller: _apiKey,
                    label: info.custom
                        ? 'Access token (optional)'
                        : widget.existing?.apiKeySet == true &&
                              widget.existing?.provider == _provider
                        ? 'API key (saved — paste a new one to replace)'
                        : 'API key *',
                    hint: info.keyHint,
                    icon: Icons.key_outlined,
                    obscureText: true,
                    inputFormatters: [LengthLimitingTextInputFormatter(512)],
                    onChanged: (_) {
                      setState(() => _validation = null);
                      _scheduleAutoLoad();
                    },
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  AppActionRow(
                    items: [
                      AppActionItem(
                        key: const ValueKey('ai-agent-load-models'),
                        label: 'Refresh models',
                        icon: Icons.refresh_rounded,
                        loading: _modelsLoading,
                        onPressed: _modelsLoading || _saving
                            ? null
                            : _loadModels,
                      ),
                      AppActionItem(
                        key: const ValueKey('ai-agent-validate'),
                        label: 'Test connection',
                        icon: Icons.verified_outlined,
                        variant: AppButtonVariant.tertiary,
                        loading: _validating,
                        onPressed: _validating || _saving ? null : _validate,
                      ),
                    ],
                  ),
                  if (_modelsError != null) ...[
                    const SizedBox(height: AppSpacing.sm),
                    Text(
                      _modelsError!,
                      style: const TextStyle(
                        color: AppColors.errorInk,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                  if (_validation != null) ...[
                    const SizedBox(height: AppSpacing.sm),
                    Row(
                      children: [
                        Icon(
                          _validation!.ok
                              ? Icons.check_circle_rounded
                              : Icons.error_outline_rounded,
                          size: 18,
                          color: _validation!.ok
                              ? AppColors.success
                              : AppColors.error,
                        ),
                        const SizedBox(width: AppSpacing.xs),
                        Expanded(
                          child: Text(
                            _validation!.ok
                                ? (_validation!.modelKnown
                                      ? 'Connected. ${_validation!.detail ?? ''}'
                                      : 'Connected, but this model is not on the key\'s list.')
                                : (_validation!.detail ?? 'Connection failed.'),
                            style: TextStyle(
                              color: colors.textPrimary,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                  if (info.presets.isNotEmpty) ...[
                    const SizedBox(height: AppSpacing.md),
                    Text(
                      'Suggested',
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.4,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Wrap(
                      spacing: AppSpacing.xs,
                      runSpacing: AppSpacing.xs,
                      children: [
                        for (final p in info.presets)
                          InkWell(
                            key: ValueKey('ai-agent-preset-${p.tier}'),
                            borderRadius: BorderRadius.circular(AppRadius.pill),
                            onTap: () => setState(() => _model = p.model),
                            child: AppChip(
                              label:
                                  '${p.tier[0].toUpperCase()}${p.tier.substring(1)} · ${p.model}',
                              variant: _model == p.model
                                  ? AppChipVariant.success
                                  : AppChipVariant.info,
                              icon: switch (p.tier) {
                                'best' => Icons.workspace_premium_outlined,
                                'cheapest' => Icons.savings_outlined,
                                _ => Icons.balance_outlined,
                              },
                              dense: true,
                            ),
                          ),
                      ],
                    ),
                  ],
                  const SizedBox(height: AppSpacing.md),
                  AppSearchableSelect<String>(
                    key: const ValueKey('ai-agent-model-select'),
                    value: _model,
                    label: _models.isNotEmpty
                        ? 'Model * (from your key)'
                        : info.custom
                        ? 'Model * (loads from your server)'
                        : 'Model *',
                    icon: aiProviderVisual(_provider).icon,
                    searchHint: 'Search models…',
                    items: [
                      if (_model.isNotEmpty &&
                          !_modelChoices.any((m) => m.id == _model))
                        AppSearchableItem(
                          _model,
                          '$_model (custom)',
                          leading: AiProviderBadge(
                            provider: _provider,
                            size: 22,
                          ),
                        ),
                      for (final m in _modelChoices)
                        AppSearchableItem(
                          m.id,
                          _modelLabel(m),
                          leading: AiProviderBadge(
                            provider: _provider,
                            size: 22,
                          ),
                        ),
                      const AppSearchableItem(
                        _customModelId,
                        'Type a model id…',
                      ),
                    ],
                    onChanged: (v) {
                      if (v == _customModelId) {
                        _promptCustomModel();
                        return;
                      }
                      setState(() => _model = v ?? _model);
                    },
                  ),
                  if (_estimateLine() != null) ...[
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      _estimateLine()!,
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 12,
                        height: 1.35,
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: AppSpacing.lg),
              FormSection(
                title: 'Behaviour',
                icon: Icons.psychology_outlined,
                embedded: true,
                children: [
                  AppTextField(
                    key: const ValueKey('ai-agent-instructions'),
                    controller: _instructions,
                    label: 'Instructions for the agent',
                    hint:
                        'What you sell, timings, prices you allow it to quote, what it must never promise…',
                    maxLines: 8,
                    alignLabelWithHint: true,
                    inputFormatters: [LengthLimitingTextInputFormatter(12000)],
                  ),
                  const SizedBox(height: AppSpacing.md),
                  AppSearchableSelect<String>(
                    value: _tone,
                    label: 'Tone',
                    icon: Icons.record_voice_over_outlined,
                    items: [
                      for (final t in widget.catalog.tones)
                        AppSearchableItem(t, _toneLabels[t] ?? t),
                    ],
                    onChanged: (v) => setState(() => _tone = v ?? 'friendly'),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  AppSearchableSelect<String>(
                    value: _language,
                    label: 'Reply language',
                    icon: Icons.translate_rounded,
                    items: _languages,
                    onChanged: (v) => setState(() => _language = v ?? 'auto'),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  SettingsListSwitchRow(
                    key: const ValueKey('ai-agent-faq-direct'),
                    value: _faqDirectAnswer,
                    icon: Icons.savings_outlined,
                    title: 'Answer FAQs without the model',
                    subtitle: _faqDirectAnswer
                        ? 'A question that matches your FAQ is answered in your own words — free'
                        : 'Every question is sent to the model',
                    enabled: true,
                    onChanged: (v) => setState(() => _faqDirectAnswer = v),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  SettingsListSwitchRow(
                    value: _disclosureEnabled,
                    icon: Icons.campaign_outlined,
                    title: 'Say it is an AI assistant',
                    subtitle: 'Once per conversation, before the first reply',
                    enabled: true,
                    onChanged: (v) => setState(() => _disclosureEnabled = v),
                  ),
                  if (_disclosureEnabled) ...[
                    const SizedBox(height: AppSpacing.sm),
                    AppTextField(
                      controller: _disclosure,
                      label: 'Disclosure line',
                      hint:
                          "You're chatting with the Anvatrix AI assistant. Reply HUMAN anytime to talk to a person.",
                      maxLines: 2,
                      inputFormatters: [LengthLimitingTextInputFormatter(400)],
                    ),
                  ],
                  const SizedBox(height: AppSpacing.md),
                  SettingsListSwitchRow(
                    value: _handoffEnabled,
                    icon: Icons.support_agent_outlined,
                    title: 'Hand over to a person',
                    subtitle: 'On these words, or when the agent cannot help',
                    enabled: true,
                    onChanged: (v) => setState(() => _handoffEnabled = v),
                  ),
                  if (_handoffEnabled) ...[
                    const SizedBox(height: AppSpacing.sm),
                    AppTextField(
                      controller: _handoffKeywords,
                      label: 'Handover words (comma separated)',
                      hint: 'human, agent, call me, insaan, baat karni',
                      maxLines: 2,
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    AppTextField(
                      controller: _handoffMessage,
                      label: 'Handover message',
                      hint:
                          'Sure — connecting you with our team. Someone will reply here shortly.',
                      maxLines: 2,
                      inputFormatters: [LengthLimitingTextInputFormatter(600)],
                    ),
                  ],
                ],
              ),
              const SizedBox(height: AppSpacing.lg),
              FormSection(
                title: 'Spending and limits',
                icon: Icons.speed_outlined,
                embedded: true,
                children: [
                  _twoUp(
                    AppTextField(
                      controller: _costCap,
                      label: 'Monthly cost cap ₹ (blank = none)',
                      hint: '2000',
                      keyboardType: TextInputType.number,
                      validator: (v) => _rangeError(
                        v,
                        1,
                        10000000,
                        optional: true,
                        decimal: true,
                      ),
                    ),
                    AppTextField(
                      controller: _repliesPerDay,
                      label: 'Max replies per customer per day',
                      hint: '40',
                      keyboardType: TextInputType.number,
                      validator: (v) => _rangeError(v, 1, 1000),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  _twoUp(
                    AppTextField(
                      controller: _temperature,
                      label: 'Creativity (0–2)',
                      hint: '0.4',
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      validator: (v) => _rangeError(v, 0, 2, decimal: true),
                    ),
                    AppTextField(
                      controller: _maxTokens,
                      label: 'Max reply tokens',
                      hint: '400',
                      keyboardType: TextInputType.number,
                      validator: (v) => _rangeError(v, 32, 8192),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.lg),
              FormSection(
                title: 'Collect details',
                icon: Icons.fact_check_outlined,
                subtitle:
                    'When the customer says one of these, the agent writes it onto their record — blank fields only, never over your own entry.',
                embedded: true,
                children: [_captureEditor()],
              ),
              if (_channels.contains('whatsapp')) ...[
                const SizedBox(height: AppSpacing.lg),
                FormSection(
                  title: 'WhatsApp templates the agent may send',
                  icon: Icons.description_outlined,
                  subtitle:
                      'Only approved templates, only when every variable can be filled, and only when the same consent rules a person follows allow it.',
                  embedded: true,
                  children: [_templateEditor()],
                ),
              ],
              const SizedBox(height: AppSpacing.lg),
              AppInlineActions(
                items: [
                  AppInlineAction(
                    key: const ValueKey('ai-agent-advanced-toggle'),
                    label: _showAdvanced
                        ? 'Hide advanced settings'
                        : 'Advanced settings',
                    icon: _showAdvanced
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    onPressed: () =>
                        setState(() => _showAdvanced = !_showAdvanced),
                  ),
                ],
              ),
              if (_showAdvanced) ...[
                const SizedBox(height: AppSpacing.lg),
                FormSection(
                  title: 'Advanced',
                  icon: Icons.tune_rounded,
                  embedded: true,
                  children: [
                    _twoUp(
                      AppTextField(
                        controller: _contextMessages,
                        label: 'Messages remembered',
                        hint: '20',
                        keyboardType: TextInputType.number,
                        validator: (v) => _rangeError(v, 2, 100),
                      ),
                      AppTextField(
                        controller: _cooldown,
                        label: 'Seconds between replies',
                        hint: '2',
                        keyboardType: TextInputType.number,
                        validator: (v) => _rangeError(v, 0, 3600),
                      ),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    _twoUp(
                      AppTextField(
                        controller: _dailyCap,
                        label: 'Daily token cap (blank = none)',
                        hint: '200000',
                        keyboardType: TextInputType.number,
                        validator: (v) =>
                            _rangeError(v, 1, 1000000000, optional: true),
                      ),
                      AppTextField(
                        controller: _monthlyCap,
                        label: 'Monthly token cap (blank = none)',
                        hint: '5000000',
                        keyboardType: TextInputType.number,
                        validator: (v) =>
                            _rangeError(v, 1, 1000000000, optional: true),
                      ),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    AppTextField(
                      controller: _humanPause,
                      label:
                          'Minutes the agent stays quiet after a person replies',
                      hint: '120',
                      keyboardType: TextInputType.number,
                      validator: (v) => _rangeError(v, 0, 10080),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  // ---- collect details -------------------------------------------------------------------------
  static const _standardCaptures = <(String, String, String)>[
    ('name', 'Name', 'customer.name'),
    ('phone', 'Phone number', 'customer.phone'),
    ('city', 'City', 'customer.city'),
    ('state', 'State', 'customer.state'),
    ('email', 'Email', 'customer.email'),
    ('pincode', 'Pincode', 'customer.pincode'),
    ('requirement', 'Requirement (note)', 'customer.notes'),
  ];

  void _toggleCapture(String key, String label, String target) {
    setState(() {
      final at = _capture.indexWhere((f) => f.key == key);
      if (at >= 0) {
        _capture.removeAt(at);
      } else if (_capture.length < 12) {
        _capture.add(AiCaptureField(key: key, label: label, target: target));
      }
    });
  }

  Future<void> _addCustomCapture() async {
    final label = await showAppFormDialog<String>(
      context,
      child: const _SingleValueDialog(
        title: 'Collect something else',
        label: 'What should the agent ask for?',
        hint: 'Budget',
        actionLabel: 'Add',
      ),
    );
    if (!mounted || label == null || label.trim().isEmpty) return;
    var key = label
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    // The server accepts 40 characters for the key (and for the 'custom.<key>' target).
    if (key.length > 40) {
      key = key.substring(0, 40).replaceAll(RegExp(r'_+$'), '');
    }
    if (key.isEmpty || !RegExp(r'^[a-z]').hasMatch(key)) {
      // A label written in Hindi / Gujarati / Tamil leaves no ASCII behind. The key is internal —
      // generate a stable one and keep the admin's own words as the label the agent reads.
      var n = _capture.length + 1;
      while (_capture.any((f) => f.key == 'field_$n')) {
        n += 1;
      }
      key = 'field_$n';
    }
    if (_capture.any((f) => f.key == key)) return;
    // "Email" typed here means the real Email field — turn its chip on instead of inventing a
    // custom field that never shows on the customer record.
    for (final s in _standardCaptures) {
      if (s.$1 == key) {
        _toggleCapture(s.$1, s.$2, s.$3);
        return;
      }
    }
    setState(
      () => _capture.add(
        AiCaptureField(key: key, label: label.trim(), target: 'custom.$key'),
      ),
    );
  }

  Widget _captureEditor() {
    final colors = context.colors;
    final custom = _capture.where(
      (f) => !_standardCaptures.any((s) => s.$1 == f.key),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: AppSpacing.xs,
          runSpacing: AppSpacing.xs,
          children: [
            for (final (key, label, target) in _standardCaptures)
              InkWell(
                key: ValueKey('ai-agent-capture-$key'),
                borderRadius: BorderRadius.circular(AppRadius.pill),
                onTap: () => _toggleCapture(key, label, target),
                child: AppChip(
                  label: label,
                  dense: true,
                  icon: _capture.any((f) => f.key == key)
                      ? Icons.check_circle_rounded
                      : Icons.add_rounded,
                  variant: _capture.any((f) => f.key == key)
                      ? AppChipVariant.success
                      : AppChipVariant.neutral,
                ),
              ),
            for (final f in custom)
              AppChip(
                label: f.label,
                dense: true,
                variant: AppChipVariant.info,
                icon: Icons.tune_rounded,
                onDeleted: () =>
                    setState(() => _capture.removeWhere((x) => x.key == f.key)),
                deleteTooltip: 'Remove',
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.xs),
        AppInlineActions(
          items: [
            AppInlineAction(
              key: const ValueKey('ai-agent-capture-custom'),
              label: 'Collect something else',
              icon: Icons.add_rounded,
              onPressed: _capture.length >= 12 ? null : _addCustomCapture,
            ),
          ],
        ),
        if (_capture.isNotEmpty)
          Text(
            'Captured values also appear in Activity and its CSV export.',
            style: TextStyle(color: colors.textSecondary, fontSize: 12),
          ),
      ],
    );
  }

  // ---- WhatsApp templates ----------------------------------------------------------------------
  Future<void> _loadTemplates() async {
    if (_templatesLoading || _templatesLoaded) return;
    setState(() => _templatesLoading = true);
    try {
      final list = await context
          .read<WhatsAppTemplateApi>()
          .listApprovedForSending();
      if (!mounted) return;
      setState(() {
        _approvedTemplates = list;
        _templatesLoading = false;
        _templatesLoaded = true;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _templatesLoading = false);
      if (mounted) {
        AppSnack.error(context, 'Could not load approved templates.');
      }
    }
  }

  TextEditingController _whenController(AiTemplateAction action) {
    final id = '${action.name}|${action.language}';
    final existing = _whenCtl[id];
    if (existing != null) return existing;
    return _whenCtl[id] = TextEditingController(text: action.when);
  }

  void _removeTemplateAction(AiTemplateAction action) {
    final id = '${action.name}|${action.language}';
    setState(() {
      _templateActions.removeWhere(
        (a) => a.name == action.name && a.language == action.language,
      );
    });
    _whenCtl.remove(id)?.dispose();
  }

  Widget _templateEditor() {
    final colors = context.colors;
    // The agent names a template by NAME alone, so one name may only be configured once.
    final available = _approvedTemplates
        .where((t) => !_templateActions.any((a) => a.name == t.name))
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final action in [..._templateActions])
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: Container(
              padding: const EdgeInsets.all(AppSpacing.md),
              decoration: BoxDecoration(
                color: colors.surfaceElevated,
                borderRadius: BorderRadius.circular(AppRadius.md),
                border: Border.all(color: colors.softBorder),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${action.name} · ${action.language}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.textPrimary,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Remove',
                        icon: const Icon(
                          Icons.delete_outline,
                          color: AppColors.error,
                          size: 19,
                        ),
                        onPressed: () => _removeTemplateAction(action),
                      ),
                    ],
                  ),
                  AppTextField(
                    key: ValueKey('ai-agent-template-when-${action.name}'),
                    controller: _whenController(action),
                    label: 'Send it when…',
                    hint: 'the customer asks for the price list',
                    inputFormatters: [LengthLimitingTextInputFormatter(160)],
                    onChanged: (v) {
                      final at = _templateActions.indexWhere(
                        (a) =>
                            a.name == action.name &&
                            a.language == action.language,
                      );
                      if (at >= 0) {
                        _templateActions[at] = AiTemplateAction(
                          name: action.name,
                          language: action.language,
                          when: v.trim(),
                        );
                      }
                    },
                  ),
                ],
              ),
            ),
          ),
        if (!_templatesLoaded)
          AppInlineActions(
            items: [
              AppInlineAction(
                key: const ValueKey('ai-agent-template-load'),
                label: 'Choose an approved template',
                icon: Icons.description_outlined,
                loading: _templatesLoading,
                onPressed: _templatesLoading ? null : _loadTemplates,
              ),
            ],
          )
        else if (_approvedTemplates.isEmpty)
          Text(
            'No approved WhatsApp templates yet. Get one approved under WhatsApp → Templates, then add it here.',
            key: const ValueKey('ai-agent-template-none'),
            style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
          )
        else
          AppSearchableSelect<String>(
            key: const ValueKey('ai-agent-template-add'),
            value: '',
            label: 'Add a template',
            icon: Icons.description_outlined,
            items: [
              const AppSearchableItem('', 'Choose a template…'),
              for (final t in available)
                AppSearchableItem(
                  '${t.name}|${t.language}',
                  '${t.name} · ${t.language} · ${t.category.toLowerCase()}',
                ),
            ],
            onChanged: (v) {
              if (v == null || v.isEmpty || _templateActions.length >= 10) {
                return;
              }
              final parts = v.split('|');
              setState(
                () => _templateActions.add(
                  AiTemplateAction(
                    name: parts.first,
                    language: parts.length > 1 ? parts[1] : 'en',
                  ),
                ),
              );
            },
          ),
      ],
    );
  }

  Widget _twoUp(Widget a, Widget b) => LayoutBuilder(
    builder: (context, cc) {
      if (cc.maxWidth < 420) {
        return Column(
          children: [
            a,
            const SizedBox(height: AppSpacing.md),
            b,
          ],
        );
      }
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: a),
          const SizedBox(width: AppSpacing.md),
          Expanded(child: b),
        ],
      );
    },
  );

  static String? _rangeError(
    String? v,
    num min,
    num max, {
    bool optional = false,
    bool decimal = false,
  }) {
    final t = (v ?? '').trim();
    if (t.isEmpty) return optional ? null : 'Required.';
    final n = decimal ? double.tryParse(t) : int.tryParse(t);
    if (n == null) return decimal ? 'Enter a number.' : 'Enter a whole number.';
    if (n < min || n > max) return 'Between $min and $max.';
    return null;
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// One-field dialog (a custom detail to collect)
// ─────────────────────────────────────────────────────────────────────────────

class _SingleValueDialog extends StatefulWidget {
  const _SingleValueDialog({
    required this.title,
    required this.label,
    required this.hint,
    required this.actionLabel,
  });

  final String title;
  final String label;
  final String hint;
  final String actionLabel;

  @override
  State<_SingleValueDialog> createState() => _SingleValueDialogState();
}

class _SingleValueDialogState extends State<_SingleValueDialog> {
  final _value = TextEditingController();

  @override
  void dispose() {
    _value.dispose();
    super.dispose();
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
            widget.title,
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: context.sectionTitleSize,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          AppTextField(
            key: const ValueKey('ai-agent-single-value'),
            controller: _value,
            label: widget.label,
            hint: widget.hint,
            autofocus: true,
            inputFormatters: [LengthLimitingTextInputFormatter(60)],
            onSubmitted: (_) => Navigator.of(context).pop(_value.text.trim()),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: AppSpacing.lg),
          Row(
            children: [
              Flexible(
                flex: 2,
                child: AppButton(
                  label: 'Cancel',
                  icon: Icons.close_rounded,
                  variant: AppButtonVariant.secondary,
                  keepLabelOnMobile: true,
                  fitLabel: true,
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                flex: 3,
                child: AppButton(
                  key: const ValueKey('ai-agent-single-value-save'),
                  label: widget.actionLabel,
                  icon: Icons.check_rounded,
                  keepLabelOnMobile: true,
                  fitLabel: true,
                  onPressed: _value.text.trim().isEmpty
                      ? null
                      : () => Navigator.of(context).pop(_value.text.trim()),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Activity — every answered message with what the agent picked out of it
// ─────────────────────────────────────────────────────────────────────────────

/// Why the agent stayed quiet on this message — the line an owner opens Activity to find.
class _NotAnsweredNote extends StatelessWidget {
  const _NotAnsweredNote({required this.reason, this.waiting = false});

  final String? reason;

  /// The agent has NOT given up — it is holding this message until the block lifts.
  final bool waiting;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final why = aiSkipExplanation(reason);
    final accent = waiting
        ? AppColors.primary
        : (why.needsOwner ? AppColors.warning : colors.textSecondary);
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 2),
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(AppRadius.sm),
        border: Border.all(color: accent.withValues(alpha: 0.2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                waiting
                    ? Icons.schedule_rounded
                    : (why.needsOwner
                          ? Icons.report_problem_outlined
                          : Icons.pause_circle_outline_rounded),
                size: 15,
                color: accent,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  waiting
                      ? 'Waiting to answer — ${why.title.toLowerCase()}'
                      : why.title,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                    height: 1.3,
                  ),
                ),
              ),
            ],
          ),
          if (waiting || why.advice != null) ...[
            const SizedBox(height: 3),
            Padding(
              padding: const EdgeInsets.only(left: 21),
              child: Text(
                waiting
                    ? 'The agent is holding this message and will answer on its own once it clears.'
                    : why.advice!,
                style: TextStyle(
                  color: colors.textSecondary,
                  fontSize: 11.5,
                  height: 1.35,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _ActivitySheet extends StatefulWidget {
  const _ActivitySheet({required this.api});

  final AiAgentApi api;

  @override
  State<_ActivitySheet> createState() => _ActivitySheetState();
}

class _ActivitySheetState extends State<_ActivitySheet> {
  List<AiActivityRow> _rows = const [];
  bool _loading = true;
  bool _exporting = false;
  bool _refreshing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  Future<void> _fetch() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    try {
      final rows = await widget.api.activity();
      if (!mounted) return;
      setState(() {
        _rows = rows;
        _loading = false;
        _refreshing = false;
        _error = null;
      });
    } catch (_) {
      if (!mounted) return;
      final hadRows = _rows.isNotEmpty;
      setState(() {
        _loading = false;
        _refreshing = false;
        // §11.5 — a failed refresh must never blank rows that are already on screen.
        if (!hadRows) _error = 'Could not load AI activity.';
      });
      if (hadRows) AppSnack.error(context, 'Could not refresh the activity.');
    }
  }

  Future<void> _export() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      // The server renders the CSV over the SAME filter — never just the rows on screen.
      final bytes = await widget.api.activityCsv();
      await saveBytes(
        name:
            'ai-activity-${DateTime.now().toIso8601String().substring(0, 10)}',
        bytes: bytes,
        ext: 'csv',
        mime: 'text/csv',
      );
      if (!mounted) return;
      AppSnack.success(context, 'Activity exported.');
    } catch (_) {
      if (mounted) AppSnack.error(context, 'Could not export the activity.');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppSideSheetScaffold(
      title: 'AI activity',
      onClose: () => Navigator.of(context).pop(),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.md,
              AppSpacing.lg,
              0,
            ),
            child: AppInlineActions(
              items: [
                AppInlineAction(
                  key: const ValueKey('ai-activity-export'),
                  label: 'Download CSV',
                  icon: Icons.file_download_outlined,
                  loading: _exporting,
                  onPressed: _rows.isEmpty || _exporting ? null : _export,
                ),
                AppInlineAction(
                  key: const ValueKey('ai-activity-refresh'),
                  label: 'Refresh',
                  icon: Icons.refresh_rounded,
                  loading: _refreshing,
                  onPressed: _refreshing ? null : _fetch,
                ),
              ],
            ),
          ),
          Expanded(
            child: _loading
                ? const BrandLoadingView(message: 'Loading activity')
                : _error != null
                ? AppErrorState(
                    title: 'Could not load AI activity',
                    message: _error!,
                    onRetry: _fetch,
                  )
                : _rows.isEmpty
                ? const EmptyState(
                    embedded: true,
                    title: 'No answers yet',
                    message:
                        'Once an agent replies to a customer, every message, its reply and the details it picked out appear here.',
                  )
                : ListView.separated(
                    padding: const EdgeInsets.all(AppSpacing.lg),
                    itemCount: _rows.length,
                    separatorBuilder: (_, _) =>
                        const SizedBox(height: AppSpacing.sm),
                    itemBuilder: (context, i) => _row(_rows[i]),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _row(AiActivityRow r) {
    final colors = context.colors;
    return Container(
      key: ValueKey('ai-activity-${r.id}'),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: colors.surfaceElevated,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: colors.softBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  [
                    r.customerName ?? 'Unknown',
                    if (r.customerPhone != null && r.customerPhone!.isNotEmpty)
                      r.customerPhone!,
                    if (r.customerCity != null && r.customerCity!.isNotEmpty)
                      r.customerCity!,
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              Text(
                formatDateTime(r.createdAt),
                style: TextStyle(color: colors.textSecondary, fontSize: 11.5),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            r.inbound.isEmpty ? '(media)' : r.inbound,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
          ),
          const SizedBox(height: 4),
          if (r.answered)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.subdirectory_arrow_right_rounded,
                  size: 15,
                  color: colors.textSecondary,
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    r.reply,
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 13,
                      height: 1.35,
                    ),
                  ),
                ),
              ],
            )
          else
            _NotAnsweredNote(reason: r.skipReason, waiting: r.waiting),
          const SizedBox(height: AppSpacing.xs),
          Wrap(
            spacing: AppSpacing.xs,
            runSpacing: AppSpacing.xs,
            children: [
              AppChip(
                label: switch (r.channel) {
                  'whatsapp' => 'WhatsApp',
                  'instagram' => 'Instagram',
                  _ => 'Messenger',
                },
                dense: true,
                icon: switch (r.channel) {
                  'whatsapp' => Icons.chat_bubble_outline_rounded,
                  'instagram' => Icons.camera_alt_outlined,
                  _ => Icons.forum_outlined,
                },
              ),
              // Saved = it reached the customer record. Heard = the record already had a value (or
              // the value failed validation), so nothing was overwritten.
              for (final e in r.captured.entries)
                Tooltip(
                  message: r.saved.contains(e.key)
                      ? 'Saved to the customer record'
                      : 'Heard, but not saved to the record',
                  child: AppChip(
                    label: '${e.key}: ${e.value}',
                    dense: true,
                    icon: r.saved.contains(e.key)
                        ? Icons.fact_check_outlined
                        : Icons.hearing_outlined,
                    variant: r.saved.contains(e.key)
                        ? AppChipVariant.info
                        : AppChipVariant.neutral,
                  ),
                ),
              if (r.templateSent != null)
                AppChip(
                  label: 'Template: ${r.templateSent}',
                  dense: true,
                  icon: Icons.description_outlined,
                  variant: AppChipVariant.warning,
                ),
              if (r.templateSkipped != null)
                Tooltip(
                  message: r.templateSkipReason ?? 'held back',
                  child: AppChip(
                    label: 'Template not sent: ${r.templateSkipped}',
                    dense: true,
                    icon: Icons.block_outlined,
                    variant: AppChipVariant.neutral,
                  ),
                ),
              AppChip(
                label: r.free
                    ? 'FAQ · free'
                    : '₹${r.costInr.toStringAsFixed(3)}',
                dense: true,
                icon: r.free
                    ? Icons.savings_outlined
                    : Icons.receipt_long_outlined,
                variant: r.free
                    ? AppChipVariant.success
                    : AppChipVariant.neutral,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Custom model id (for an id the catalogue / listing does not carry yet)
// ─────────────────────────────────────────────────────────────────────────────

class _CustomModelDialog extends StatefulWidget {
  const _CustomModelDialog({required this.initial});

  final String initial;

  @override
  State<_CustomModelDialog> createState() => _CustomModelDialogState();
}

class _CustomModelDialogState extends State<_CustomModelDialog> {
  late final TextEditingController _id = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _id.dispose();
    super.dispose();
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
            'Model id',
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: context.sectionTitleSize,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          AppTextField(
            key: const ValueKey('ai-agent-model-custom-id'),
            controller: _id,
            label: 'Exactly as the provider names it',
            hint: 'llama3.1:8b',
            icon: Icons.auto_awesome_outlined,
            autofocus: true,
            textCapitalization: TextCapitalization.none,
            inputFormatters: [LengthLimitingTextInputFormatter(120)],
            onSubmitted: (_) => Navigator.of(context).pop(_id.text.trim()),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: AppSpacing.lg),
          Row(
            children: [
              Flexible(
                flex: 2,
                child: AppButton(
                  label: 'Cancel',
                  icon: Icons.close_rounded,
                  variant: AppButtonVariant.secondary,
                  keepLabelOnMobile: true,
                  fitLabel: true,
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                flex: 3,
                child: AppButton(
                  key: const ValueKey('ai-agent-model-custom-use'),
                  label: 'Use this model',
                  icon: Icons.check_rounded,
                  keepLabelOnMobile: true,
                  fitLabel: true,
                  onPressed: _id.text.trim().isEmpty
                      ? null
                      : () => Navigator.of(context).pop(_id.text.trim()),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Playground
// ─────────────────────────────────────────────────────────────────────────────

class _PlaygroundTurn {
  _PlaygroundTurn({
    required this.role,
    required this.text,
    this.handoff = false,
    this.costInr,
    this.latencyMs,
    this.error = false,
    this.sources = const [],
    this.free = false,
    this.capture = const {},
    this.templateAction,
  });

  final String role; // user | assistant
  final String text;
  final bool handoff;
  final double? costInr;
  final int? latencyMs;
  final bool error;
  final List<String> sources; // knowledge titles the reply was grounded in
  final bool free; // answered from the FAQ, with no model call
  final Map<String, String>
  capture; // what it would write onto the customer record
  final String?
  templateAction; // the approved template it would send instead of this text
}

class _PlaygroundSheet extends StatefulWidget {
  const _PlaygroundSheet({required this.api, required this.agent});

  final AiAgentApi api;
  final AiAgent agent;

  @override
  State<_PlaygroundSheet> createState() => _PlaygroundSheetState();
}

class _PlaygroundSheetState extends State<_PlaygroundSheet> {
  final _composer = TextEditingController();
  final _turns = <_PlaygroundTurn>[];
  bool _sending = false;
  double _spentInr = 0;

  @override
  void dispose() {
    _composer.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final text = _composer.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() {
      _turns.add(_PlaygroundTurn(role: 'user', text: text));
      _composer.clear();
      _sending = true;
    });
    try {
      final reply = await widget.api.testChat(
        widget.agent.id,
        messages: [
          for (final t in _turns)
            if (!t.error) {'role': t.role, 'content': t.text},
        ],
        customerName: 'Test customer',
      );
      if (!mounted) return;
      setState(() {
        _turns.add(
          _PlaygroundTurn(
            role: 'assistant',
            text: reply.reply.isEmpty
                ? (reply.refusal != null
                      ? '(The model declined to answer.)'
                      : '(Empty reply)')
                : reply.reply,
            handoff: reply.handoff,
            costInr: reply.costInr,
            latencyMs: reply.latencyMs,
            sources: reply.knowledgeUsed,
            free: reply.isFree,
            capture: reply.capture,
            templateAction: reply.templateAction,
          ),
        );
        _spentInr += reply.costInr;
        _sending = false;
      });
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _turns.add(
          _PlaygroundTurn(
            role: 'assistant',
            text: _saveError(e, fallback: 'The request failed.'),
            error: true,
          ),
        );
        _sending = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _turns.add(
          _PlaygroundTurn(
            role: 'assistant',
            text: 'Could not reach the server.',
            error: true,
          ),
        );
        _sending = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return AppSideSheetScaffold(
      title: 'Test “${widget.agent.name}”',
      onClose: () => Navigator.of(context).pop(),
      actions: [
        IconButton(
          tooltip: 'Start over',
          onPressed: _turns.isEmpty ? null : () => setState(_turns.clear),
          icon: const Icon(Icons.restart_alt_rounded),
        ),
      ],
      bottomNavigationBar: HrmsClayControlBar(
        safeBottom: true,
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.md,
          AppSpacing.sm,
          AppSpacing.md,
          AppSpacing.sm,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: SocialComposerField(
                key: const ValueKey('ai-playground-input'),
                controller: _composer,
                hint: 'Type like a customer…',
                enabled: !_sending,
                autofocus: true,
                onSubmitted: (_) => _send(),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            AppButton(
              key: const ValueKey('ai-playground-send'),
              label: 'Send',
              icon: Icons.send_rounded,
              loading: _sending,
              onPressed: _sending ? null : _send,
            ),
          ],
        ),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.md,
              AppSpacing.lg,
              0,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '${widget.agent.provider} · ${widget.agent.model}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                AppChip(
                  label: 'Spent ₹${_spentInr.toStringAsFixed(3)}',
                  icon: Icons.receipt_long_outlined,
                  dense: true,
                ),
              ],
            ),
          ),
          Expanded(
            child: _turns.isEmpty
                ? const EmptyState(
                    embedded: true,
                    title: 'Chat as a customer',
                    message:
                        'Every reply comes from your live agent and its provider — what you see here is what customers get.',
                  )
                : ListView.builder(
                    reverse: true,
                    padding: const EdgeInsets.all(AppSpacing.lg),
                    itemCount: _turns.length,
                    itemBuilder: (context, i) {
                      final t = _turns[_turns.length - 1 - i];
                      return _turnBubble(t);
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _turnBubble(_PlaygroundTurn t) {
    final colors = context.colors;
    final clay = context.hrmsClay;
    final user = t.role == 'user';
    final accent = t.error
        ? AppColors.error
        : user
        ? AppColors.primary
        : null;
    final background = accent == null
        ? clay.porcelain
        : clay.semanticSurface(accent, strong: user);
    final foreground = accent == null
        ? colors.textPrimary
        : clay.semanticInk(accent, background: background);
    return Align(
      alignment: user ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.sizeOf(context).width * 0.78,
        ),
        margin: const EdgeInsets.only(bottom: AppSpacing.sm),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: colors.softBorder),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              t.text,
              style: TextStyle(color: foreground, fontSize: 14.5, height: 1.35),
            ),
            if (!user && !t.error) ...[
              const SizedBox(height: 4),
              Wrap(
                spacing: AppSpacing.xs,
                runSpacing: AppSpacing.xs,
                children: [
                  if (t.handoff)
                    const AppChip(
                      label: 'Would hand over to a person',
                      variant: AppChipVariant.warning,
                      icon: Icons.support_agent_outlined,
                      dense: true,
                    ),
                  if (t.free)
                    const AppChip(
                      label: 'Answered from FAQ · no model cost',
                      icon: Icons.savings_outlined,
                      variant: AppChipVariant.success,
                      dense: true,
                    )
                  else
                    AppChip(
                      label:
                          '${t.latencyMs != null ? '${(t.latencyMs! / 1000).toStringAsFixed(1)}s · ' : ''}₹${(t.costInr ?? 0).toStringAsFixed(3)}',
                      icon: Icons.timer_outlined,
                      dense: true,
                    ),
                  if (t.sources.isNotEmpty)
                    AppChip(
                      label:
                          'From: ${t.sources.take(3).join(', ')}${t.sources.length > 3 ? ' +${t.sources.length - 3}' : ''}',
                      icon: Icons.menu_book_outlined,
                      variant: AppChipVariant.info,
                      dense: true,
                    ),
                  // A real conversation would file these onto the customer record; the playground
                  // only shows what WOULD happen — it never writes to a customer.
                  for (final e in t.capture.entries)
                    Tooltip(
                      message: 'Would be saved to the customer record',
                      child: AppChip(
                        label: '${e.key}: ${e.value}',
                        icon: Icons.fact_check_outlined,
                        variant: AppChipVariant.info,
                        dense: true,
                      ),
                    ),
                  if (t.templateAction != null)
                    AppChip(
                      label: 'Would send template: ${t.templateAction}',
                      icon: Icons.description_outlined,
                      variant: AppChipVariant.warning,
                      dense: true,
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
