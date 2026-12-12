import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/hrms_clay.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../services/automation_api.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_confirm.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/app_text_field.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/form_section.dart';
import 'app_shell.dart';

// ============================================================================
// Day 126 — Workflow Automation visual rule editor (admin-tier). A STRUCTURED LINEAR
// builder (Trigger → Conditions → Actions), NOT a free-form node canvas: it is
// overflow-safe, mobile-friendly, and uses the shared design-system widgets. Talks to
// the Sprint-25 engine via AutomationApi (/v1/automations). PATCH is changed-fields-only.
// ============================================================================

/// Test handle for the Automations list's page-level block — the node that
/// carries `context.workforceHeaderPadding` (`D-401`). Automations
/// `98:195` desktop / `101:1285` tablet / `102:1886` mobile (DARK `103:2305` /
/// `103:3325`) inset every block inside `Content` by 28 / 28 / 16 across and
/// open at 24 / 24 / 16 down, with a 16 / 12 gap to the block below.
///
/// This route owns NO in-body header: its title, Back and the "Activity" /
/// "Start from a template" actions are drawn by [AppShell]'s shared body
/// context bar, and "New automation" is the FAB. The rule list is therefore the
/// page's only page-level block, so the contract's opening inset lands on it.
/// Keyed so the banded gutter can be asserted without matching on
/// layout-internal widget types.
const Key workflowBuilderHeaderKey = ValueKey<String>(
  'workflow-builder-header',
);

/// The rules LIST page. Loading / empty / error states; per-rule enable toggle (pessimistic)
/// + delete; tap a rule to edit; FAB to create.
class WorkflowBuilderPage extends StatefulWidget {
  const WorkflowBuilderPage({super.key});
  @override
  State<WorkflowBuilderPage> createState() => _WorkflowBuilderPageState();
}

class _WorkflowBuilderPageState extends State<WorkflowBuilderPage> {
  bool _loading = true;
  String? _error;
  List<Automation> _rules = const [];

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  Future<void> _fetch() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final rules = await context.read<AutomationApi>().list();
      if (!mounted) return;
      setState(() {
        _rules = rules;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Could not load automations. Check your connection and retry.';
        _loading = false;
      });
    }
  }

  Future<void> _create() async {
    final saved = await context.push<bool>('/app/settings/automations/new');
    if (saved == true && mounted) _fetch();
  }

  // Day 127 — open a starter template as a pre-filled CREATE draft (the seed travels via `extra`).
  Future<void> _useTemplate(AutomationTemplate t) async {
    final saved = await context.push<bool>(
      '/app/settings/automations/new',
      extra: t,
    );
    if (saved == true && mounted) _fetch();
  }

  Future<void> _openTemplatePicker() async {
    final templates = automationTemplates();
    final picked = await showAppFormDialog<AutomationTemplate>(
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
                  const Icon(Icons.bolt_outlined, color: AppColors.primary),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(
                      'Start from a template',
                      style: TextStyle(
                        color: dialogContext.colors.textPrimary,
                        fontWeight: FontWeight.w800,
                        fontSize: 16,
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
              const SizedBox(height: AppSpacing.xs),
              Text(
                'Each opens a pre-filled draft you review and save. New rules start disabled.',
                style: TextStyle(
                  fontSize: 12,
                  color: dialogContext.colors.textSecondary,
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              for (var index = 0; index < templates.length; index++) ...[
                Material(
                  type: MaterialType.transparency,
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(
                      Icons.bolt_outlined,
                      color: AppColors.primary,
                    ),
                    title: Text(
                      templates[index].title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    subtitle: Text(
                      templates[index].description,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: dialogContext.colors.textSecondary,
                      ),
                    ),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () =>
                        Navigator.of(dialogContext).pop(templates[index]),
                  ),
                ),
                if (index != templates.length - 1)
                  Divider(color: dialogContext.colors.softBorder, height: 1),
              ],
            ],
          ),
        ),
      ),
    );
    if (picked != null && mounted) await _useTemplate(picked);
  }

  Future<void> _edit(Automation rule) async {
    final saved = await context.push<bool>(
      '/app/settings/automations/${rule.id}/edit',
      extra: rule,
    );
    if (saved == true && mounted) _fetch();
  }

  Future<void> _toggle(Automation rule, bool value) async {
    // Pessimistic: the Switch is rebuilt from server truth only. On the 409 ceiling, keep it off.
    try {
      await context.read<AutomationApi>().setEnabled(rule.id, value);
      if (mounted) _fetch();
    } catch (e) {
      if (!mounted) return;
      final msg = _errorMessage(e, fallback: 'Could not update the rule.');
      AppSnack.error(context, msg);
      _fetch(); // reconverge to server truth
    }
  }

  Future<void> _delete(Automation rule) async {
    final api = context
        .read<AutomationApi>(); // capture before the async dialog gap
    final confirmation = await showAppConfirm(
      context,
      title: 'Delete automation?',
      message: '"${rule.name}" will stop running. This cannot be undone.',
      confirmLabel: 'Delete',
      danger: true,
      icon: Icons.delete_outline_rounded,
    );
    if (!confirmation.confirmed) return;
    try {
      await api.remove(rule.id);
    } catch (_) {
      // 404 = already gone; either way reconverge.
    }
    if (mounted) _fetch();
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'crm-settings',
      pageVisualId: 'crm-automations',
      title: 'Automations',
      showBack: true,
      backFallback: '/app/crm-settings',
      actions: (_loading || _error != null)
          ? null
          : [
              IconButton(
                tooltip: 'Activity',
                icon: const Icon(Icons.history_rounded),
                onPressed: () => context.push('/app/settings/automations/runs'),
              ),
              IconButton(
                tooltip: 'Start from a template',
                icon: const Icon(Icons.dashboard_customize_outlined),
                onPressed: _openTemplatePicker,
              ),
            ],
      floatingActionButton: (_loading || _error != null)
          ? null
          : FloatingActionButton.extended(
              onPressed: _create,
              backgroundColor: AppColors.primary,
              foregroundColor: Colors.white,
              icon: const Icon(Icons.add),
              label: const Text(
                'New automation',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
      child: _body(),
    );
  }

  Widget _body() {
    if (_loading) return const BrandLoadingView();
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.cloud_off_rounded,
                size: 48,
                color: context.colors.textSecondary,
              ),
              const SizedBox(height: 12),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: TextStyle(color: context.colors.textSecondary),
              ),
              const SizedBox(height: 16),
              AppButton(
                label: 'Retry',
                icon: Icons.refresh_rounded,
                keepLabelOnMobile: true,
                onPressed: _fetch,
              ),
            ],
          ),
        ),
      );
    }
    if (_rules.isEmpty) {
      return EmptyState(
        title: 'No automations yet',
        message:
            'Create a rule to auto-assign leads, send WhatsApp greetings, schedule follow-ups, and more.',
        actionLabel: 'Create automation',
        onAction: _create,
        secondaryActionLabel: 'Start from a template',
        onSecondaryAction: _openTemplatePicker,
      );
    }
    return RefreshIndicator(
      onRefresh: _fetch,
      child: LayoutBuilder(
        builder: (context, constraints) {
          // The two-column decision still reads the FULL content box, exactly
          // as before the gutter moved — the inset below must not shift it.
          final columns = constraints.maxWidth >= 1200 ? 2 : 1;
          final rowCount = (_rules.length + columns - 1) ~/ columns;
          return Padding(
            key: workflowBuilderHeaderKey,
            // The page-level gutter (`D-401`), banded by `anvBandFor` on the
            // contract's 600 / 1024 edges: 28 / 28 / 16 across, 24 / 24 / 16
            // down, 16 / 12 below. What this replaces — a const
            // `fromLTRB(16, 16, 16, 96)` — was a phone's inset at every width,
            // so a 700px tablet and a 1000px half-screen desktop both drew the
            // 320px number.
            padding: context.workforceHeaderPadding,
            child: ListView.builder(
              // FAB clearance only: component geometry, not the page gutter.
              // 80 here + the block's own 16 / 12 below keeps the old 96.
              padding: const EdgeInsets.only(bottom: 80),
              itemCount: rowCount,
              itemBuilder: (ctx, row) {
                final first = row * columns;
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var column = 0; column < columns; column++) ...[
                      if (column > 0) const SizedBox(width: AppSpacing.md),
                      Expanded(
                        child: first + column < _rules.length
                            ? _RuleCard(
                                rule: _rules[first + column],
                                onTap: () => _edit(_rules[first + column]),
                                onToggle: (value) =>
                                    _toggle(_rules[first + column], value),
                                onDelete: () => _delete(_rules[first + column]),
                              )
                            : const SizedBox.shrink(),
                      ),
                    ],
                  ],
                );
              },
            ),
          );
        },
      ),
    );
  }
}

class _RuleCard extends StatelessWidget {
  const _RuleCard({
    required this.rule,
    required this.onTap,
    required this.onToggle,
    required this.onDelete,
  });
  final Automation rule;
  final ValueChanged<bool> onToggle;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final trigger = kEventTypes[rule.eventType] ?? rule.eventType;
    final n = rule.actions.length;
    return HrmsClaySurface(
      margin: const EdgeInsets.only(bottom: 12),
      radius: AppRadius.md,
      compact: true,
      clip: Clip.antiAlias,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.md),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        rule.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'When: $trigger',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.colors.textSecondary,
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              '$n action${n == 1 ? '' : 's'} · priority ${rule.priority}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: context.colors.textSecondary,
                                fontSize: 12,
                              ),
                            ),
                          ),
                          if (rule.hasUnknownAction) ...[
                            const SizedBox(width: 6),
                            const Icon(
                              Icons.info_outline_rounded,
                              size: 14,
                              color: AppColors.warning,
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
                Switch(
                  value: rule.enabled,
                  activeThumbColor: AppColors.primary,
                  onChanged: onToggle,
                ),
                IconButton(
                  tooltip: 'Delete',
                  icon: Icon(
                    Icons.delete_outline_rounded,
                    color: context.colors.textSecondary,
                  ),
                  onPressed: onDelete,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ── A condition row (field / operator / value), owning its value controller. ──
class _CondRow {
  _CondRow({this.field = 'lifecycle_stage', this.op = '==', String value = ''})
    : valueCtrl = TextEditingController(text: value);
  String field;
  String op;
  final TextEditingController valueCtrl;
  void dispose() => valueCtrl.dispose();
}

// ── An action being edited: a type + per-field controllers, assembled to params on save. ──
class _ActionEdit {
  _ActionEdit(this.type, [Map<String, dynamic>? params]) {
    final p = params ?? const {};
    text['title'] = TextEditingController(text: (p['title'] ?? '').toString());
    text['type'] = TextEditingController(text: (p['type'] ?? '').toString());
    text['due_in_minutes'] = TextEditingController(
      text: p['due_in_minutes']?.toString() ?? '',
    );
    text['assigned_to_user_id'] = TextEditingController(
      text: (p['assigned_to_user_id'] ?? '').toString(),
    );
    text['tag'] = TextEditingController(text: (p['tag'] ?? '').toString());
    text['note'] = TextEditingController(text: (p['note'] ?? '').toString());
    text['template_name'] = TextEditingController(
      text: (p['template_name'] ?? '').toString(),
    );
    text['language'] = TextEditingController(
      text: (p['language'] ?? 'en').toString(),
    );
    text['city'] = TextEditingController(text: (p['city'] ?? '').toString());
    text['url'] = TextEditingController(text: (p['url'] ?? '').toString());
    text['tparams'] = TextEditingController(
      text: (p['params'] is List) ? (p['params'] as List).join(', ') : '',
    );
    lifecycleStage = (p['lifecycle_stage'] ?? 'opportunity').toString();
    messageType = (p['message_type'] ?? 'txn').toString();
    method = (p['method'] ?? 'POST').toString();
    onlyIfUnassigned = p['only_if_unassigned'] != false;
    rawParams = Map<String, dynamic>.from(p); // preserved for unknown types
  }
  final UniqueKey key = UniqueKey();
  String type;
  final Map<String, TextEditingController> text = {};
  String lifecycleStage = 'opportunity';
  String messageType = 'txn';
  String method = 'POST';
  bool onlyIfUnassigned = true;
  late Map<String, dynamic> rawParams;

  void dispose() {
    for (final c in text.values) {
      c.dispose();
    }
  }

  bool get isKnown => kActionTypes.containsKey(type);

  /// Assemble the params map for this action type (omitting empties so the .strict() schema passes).
  Map<String, dynamic> buildParams() {
    String t(String k) => text[k]!.text.trim();
    switch (type) {
      case 'assign_lead':
        return {
          'only_if_unassigned': onlyIfUnassigned,
          if (t('city').isNotEmpty) 'city': t('city'),
        };
      case 'create_task':
        return {
          'title': t('title'),
          if (t('type').isNotEmpty) 'type': t('type'),
          if (int.tryParse(t('due_in_minutes')) != null)
            'due_in_minutes': int.parse(t('due_in_minutes')),
          if (t('assigned_to_user_id').isNotEmpty)
            'assigned_to_user_id': t('assigned_to_user_id'),
        };
      case 'tag_add':
        return {'tag': t('tag')};
      case 'move_stage':
        return {'lifecycle_stage': lifecycleStage};
      case 'escalate':
        return {if (t('note').isNotEmpty) 'note': t('note')};
      case 'send_template':
        final params = t(
          'tparams',
        ).split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
        return {
          'template_name': t('template_name'),
          'language': t('language'),
          'message_type': messageType,
          if (params.isNotEmpty) 'params': params,
        };
      case 'webhook_call':
        return {'url': t('url'), 'method': method};
      default:
        return rawParams; // unknown type → round-trip verbatim
    }
  }
}

/// The create/edit builder form.
class AutomationFormPage extends StatefulWidget {
  const AutomationFormPage({
    super.key,
    this.initial,
    this.automationId,
    this.seed,
  });
  final Automation? initial;
  final String?
  automationId; // for deep-link/refresh when `initial` (extra) was lost
  final AutomationTemplate?
  seed; // Day 127 — pre-fill from a starter template, in CREATE mode
  @override
  State<AutomationFormPage> createState() => _AutomationFormPageState();
}

class _AutomationFormPageState extends State<AutomationFormPage> {
  final _nameCtrl = TextEditingController();
  final _idleCtrl = TextEditingController();
  final _priorityCtrl = TextEditingController(text: '100');
  String _eventType = 'customer.created';
  String _condGroup = 'and';
  final List<_CondRow> _conds = [];
  Map<String, dynamic>?
  _condRawFallback; // set when the loaded conditions can't be structured
  final List<_ActionEdit> _actions = [];
  bool _enabled = true;
  bool _saving = false;
  String? _formError;
  bool _hydrating = false;
  Automation? _editing; // the rule being edited (null = create)

  @override
  void initState() {
    super.initState();
    if (widget.initial != null) {
      _prefill(widget.initial!);
    } else if (widget.seed != null) {
      _seedFill(
        widget.seed!,
      ); // template prefill — stays CREATE (never sets _editing)
    } else if (widget.automationId != null) {
      _hydrateFromList(widget.automationId!);
    }
  }

  // Day 127 — pre-fill from a starter TEMPLATE. CRITICAL: never sets _editing, so _save() stays on
  // the create (POST) branch. Seeded rules start DISABLED so a careless save is never live-and-broken.
  void _seedFill(AutomationTemplate t) {
    assert(_editing == null, 'a template seed must NOT enter edit mode');
    _nameCtrl.text = t.suggestedName;
    _eventType = t.eventType;
    _enabled = false;
    if (t.idleMinutes != null) _idleCtrl.text = t.idleMinutes.toString();
    for (final a in t.actions) {
      _actions.add(_ActionEdit(a.type, a.params));
    }
  }

  // Deep-link / hard-refresh recovery: no GET /:id exists, so hydrate from the list.
  Future<void> _hydrateFromList(String id) async {
    setState(() => _hydrating = true);
    try {
      final rules = await context.read<AutomationApi>().list();
      final found = rules.where((r) => r.id == id).toList();
      if (!mounted) return;
      if (found.isEmpty) {
        context.go(
          '/app/settings/automations',
        ); // gone → back to list, never a blank form
        return;
      }
      _prefill(found.first);
      setState(() => _hydrating = false);
    } catch (e) {
      if (mounted) context.go('/app/settings/automations');
    }
  }

  void _prefill(Automation r) {
    _editing = r;
    _nameCtrl.text = r.name;
    _priorityCtrl.text = r.priority.toString();
    _eventType = r.eventType.isEmpty ? 'customer.created' : r.eventType;
    _enabled = r.enabled;
    if (r.idleMinutes != null) _idleCtrl.text = r.idleMinutes.toString();
    _loadConditions(r.conditions);
    for (final a in r.actions) {
      _actions.add(_ActionEdit(a.type, a.params));
    }
  }

  // Round-trip conditions: structure a single flat and/or of {op:[{var},value]} leaves; ANY other
  // shape (nested, !, missing, bare-but-unknown) → read-only rawFallback emitted verbatim on save.
  void _loadConditions(Map<String, dynamic>? raw) {
    if (raw == null || raw.isEmpty) return;
    final leaf = _tryLeaf(raw);
    if (leaf != null) {
      _condGroup = 'and';
      _conds.add(leaf);
      return;
    }
    for (final g in ['and', 'or']) {
      if (raw.length == 1 && raw[g] is List) {
        final rows = <_CondRow>[];
        for (final item in (raw[g] as List)) {
          final l = item is Map ? _tryLeaf(item.cast<String, dynamic>()) : null;
          if (l == null) {
            _condRawFallback = raw;
            _conds.clear();
            return;
          } // a non-leaf → fallback
          rows.add(l);
        }
        _condGroup = g;
        _conds.addAll(rows);
        return;
      }
    }
    _condRawFallback = raw; // unrepresentable shape → keep verbatim, read-only
  }

  _CondRow? _tryLeaf(Map<String, dynamic> node) {
    if (node.length != 1) return null;
    final op = node.keys.first;
    if (!kConditionOps.containsKey(op)) return null;
    final args = node[op];
    if (args is! List || args.length != 2 || args[0] is! Map) return null;
    final v = (args[0] as Map)['var'];
    if (v == null) return null;
    final val = args[1];
    if (op == 'in') {
      // `in` values are edited as a comma-joined string and split back on save — lossy if any element
      // itself contains a comma (e.g. "New York, NY"). Only structure a comma-free list; otherwise return
      // null so _loadConditions keeps the rule read-only/verbatim — NEVER silently broaden a narrow rule.
      if (val is! List || val.any((e) => e.toString().contains(','))) {
        return null;
      }
      return _CondRow(field: v.toString(), op: op, value: val.join(', '));
    }
    return _CondRow(
      field: v.toString(),
      op: op,
      value: val is List ? val.join(', ') : val.toString(),
    );
  }

  Map<String, dynamic>? _buildConditions() {
    if (_condRawFallback != null) return _condRawFallback; // emit verbatim
    final leaves = <Map<String, dynamic>>[];
    for (final c in _conds) {
      final raw = c.valueCtrl.text.trim();
      if (c.field.isEmpty || raw.isEmpty) continue;
      dynamic value;
      if (c.op == 'in') {
        value = raw
            .split(',')
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .toList();
      } else if (['>', '>=', '<', '<='].contains(c.op) &&
          num.tryParse(raw) != null) {
        value = num.parse(raw);
      } else {
        value = raw;
      }
      leaves.add({
        c.op: [
          {'var': c.field},
          value,
        ],
      });
    }
    if (leaves.isEmpty) return null; // no conditions → matches all
    if (leaves.length == 1) return leaves.first;
    return {_condGroup: leaves};
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _idleCtrl.dispose();
    _priorityCtrl.dispose();
    for (final c in _conds) {
      c.dispose();
    }
    for (final a in _actions) {
      a.dispose();
    }
    super.dispose();
  }

  String? _validate() {
    if (_nameCtrl.text.trim().isEmpty) return 'Give the automation a name.';
    if (_nameCtrl.text.trim().length > 120) {
      return 'Name must be 120 characters or fewer.';
    }
    if (_eventType == 'customer.idle') {
      final m = int.tryParse(_idleCtrl.text.trim());
      if (m == null || m < 1 || m > 525600) {
        return 'Idle minutes must be between 1 and 525600.';
      }
    }
    final p = int.tryParse(_priorityCtrl.text.trim());
    if (p == null || p < 0 || p > 100000) {
      return 'Priority must be a number between 0 and 100000.';
    }
    if (_actions.isEmpty) return 'Add at least one action.';
    final isAttendance = _eventType.startsWith('attendance.');
    for (final a in _actions) {
      if (!a.isKnown) {
        return 'Remove the unsupported action "${a.type}" (edit it in a newer app version).';
      }
      if (isAttendance && a.type != 'webhook_call') {
        return 'Attendance triggers only support the "Call a webhook" action.';
      }
      final err = _validateAction(a);
      if (err != null) return err;
    }
    return null;
  }

  String? _validateAction(_ActionEdit a) {
    String t(String k) => a.text[k]!.text.trim();
    switch (a.type) {
      case 'create_task':
        if (t('title').isEmpty) return 'A "Create task" action needs a title.';
        break;
      case 'tag_add':
        if (t('tag').isEmpty) return 'A "Add tag" action needs a tag.';
        if (t('tag').length > 50) {
          return 'A tag must be 50 characters or fewer.';
        }
        break;
      case 'send_template':
        if (t('template_name').isEmpty) {
          return 'A "Send template" action needs a template name.';
        }
        if (t('language').isEmpty) {
          return 'A "Send template" action needs a language (e.g. en).';
        }
        break;
      case 'webhook_call':
        final u = Uri.tryParse(t('url'));
        if (u == null || u.scheme != 'https') {
          return 'A webhook URL must start with https://';
        }
        break;
    }
    return null;
  }

  Future<void> _save() async {
    final err = _validate();
    if (err != null) {
      setState(() => _formError = err);
      return;
    }
    setState(() {
      _saving = true;
      _formError = null;
    });
    final api = context.read<AutomationApi>();
    final eventType = _eventType;
    final conditions = _buildConditions();
    final idle = eventType == 'customer.idle'
        ? int.tryParse(_idleCtrl.text.trim())
        : null;
    final actions = _actions
        .map((a) => AutomationAction(type: a.type, params: a.buildParams()))
        .toList();
    final priority = int.parse(_priorityCtrl.text.trim());
    final name = _nameCtrl.text.trim();
    try {
      if (_editing == null) {
        await api.create(
          name: name,
          eventType: eventType,
          conditions: conditions,
          idleMinutes: idle,
          actions: actions,
          priority: priority,
          enabled: _enabled,
        );
      } else {
        // Changed-fields-only PATCH. When trigger/conditions OR actions change, send the FULL
        // trigger (conditions verbatim) + FULL actions. NEVER dedupe_key.
        final changes = <String, dynamic>{};
        final e = _editing!;
        if (name != e.name) changes['name'] = name;
        if (_enabled != e.enabled) changes['enabled'] = _enabled;
        if (priority != e.priority) changes['priority'] = priority;
        final triggerChanged =
            eventType != e.eventType ||
            idle != e.idleMinutes ||
            !_jsonEq(conditions, e.conditions);
        if (triggerChanged) {
          changes['trigger'] = AutomationApi.triggerMap(
            eventType,
            conditions,
            idle,
          );
        }
        if (!_actionsEq(actions, e.actions)) {
          changes['actions'] = actions.map((a) => a.toJson()).toList();
        }
        if (changes.isEmpty) {
          if (mounted) context.pop(true);
          return;
        }
        await api.patch(e.id, changes);
      }
      if (mounted) context.pop(true);
    } catch (ex) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _formError = _errorMessage(
          ex,
          fallback: 'Could not save the automation.',
        );
      });
    }
  }

  bool _jsonEq(Object? a, Object? b) => jsonEncode(a) == jsonEncode(b);
  bool _actionsEq(List<AutomationAction> a, List<AutomationAction> b) =>
      jsonEncode(a.map((x) => x.toJson()).toList()) ==
      jsonEncode(b.map((x) => x.toJson()).toList());

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'crm-settings',
      pageVisualId: 'crm-automations',
      title: _editing == null ? 'New automation' : 'Edit automation',
      showBack: true,
      backFallback: '/app/settings/automations',
      child: _hydrating
          ? const BrandLoadingView()
          : Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 120),
                  children: [
                    if (_formError != null) _errorBanner(_formError!),
                    FormSection(
                      title: 'Basics',
                      icon: Icons.tune_rounded,
                      children: [
                        AppTextField(
                          controller: _nameCtrl,
                          label: 'Name',
                          icon: Icons.label_outline_rounded,
                          hint: 'e.g. Auto-greet new WhatsApp lead',
                        ),
                        const SizedBox(height: 12),
                        AppTextField(
                          controller: _priorityCtrl,
                          label: 'Priority (lower runs first)',
                          icon: Icons.low_priority_rounded,
                          keyboardType: TextInputType.number,
                        ),
                        const SizedBox(height: 12),
                        _switchRow(
                          'Enabled',
                          'Disabled rules are saved but never run.',
                          _enabled,
                          (v) => setState(() => _enabled = v),
                        ),
                      ],
                    ),
                    _triggerSection(),
                    _conditionsSection(),
                    _actionsSection(),
                    const SizedBox(height: 16),
                    AppButton(
                      label: _editing == null
                          ? 'Create automation'
                          : 'Save changes',
                      icon: Icons.check_rounded,
                      fullWidth: true,
                      loading: _saving,
                      onPressed: _saving ? () {} : _save,
                    ),
                  ],
                ),
              ),
            ),
    );
  }

  Widget _triggerSection() {
    return FormSection(
      title: 'Trigger',
      icon: Icons.flash_on_rounded,
      subtitle: 'When should this run?',
      children: [
        AppSearchableSelect<String>(
          value: _eventType,
          label: 'Event',
          icon: Icons.bolt_rounded,
          items: kEventTypes.entries
              .map((e) => AppSearchableItem(e.key, e.value))
              .toList(),
          onChanged: (v) {
            if (v == null) return;
            setState(() {
              _eventType = v;
              if (v != 'customer.idle') _idleCtrl.clear();
              // Re-point any condition row whose field isn't valid for the NEW event to the first
              // valid field, so the saved JSONLogic always matches what the editor shows (a stale
              // off-list field would otherwise silently save a rule that matches nothing).
              final fields = conditionFieldsFor(v);
              if (fields.isNotEmpty) {
                for (final c in _conds) {
                  if (!fields.contains(c.field)) c.field = fields.first;
                }
              }
            });
          },
        ),
        if (_eventType == 'customer.idle') ...[
          const SizedBox(height: 12),
          AppTextField(
            controller: _idleCtrl,
            label: 'Idle for (minutes)',
            icon: Icons.timelapse_rounded,
            keyboardType: TextInputType.number,
            hint: 'e.g. 1440 = 24h',
          ),
        ],
      ],
    );
  }

  Widget _conditionsSection() {
    return FormSection(
      title: 'Conditions (optional)',
      icon: Icons.filter_alt_outlined,
      subtitle: 'Only run when…',
      children: [
        if (_condRawFallback != null)
          _advancedConditions()
        else ...[
          if (_conds.length > 1) _groupToggle(),
          ..._conds.asMap().entries.map((e) => _condRowWidget(e.key, e.value)),
          const SizedBox(height: 8),
          TextButton.icon(
            onPressed: () => setState(
              () => _conds.add(
                _CondRow(
                  field: conditionFieldsFor(_eventType).isNotEmpty
                      ? conditionFieldsFor(_eventType).first
                      : 'source',
                ),
              ),
            ),
            icon: const Icon(Icons.add_rounded, size: 18),
            label: const Text('Add condition'),
          ),
        ],
      ],
    );
  }

  Widget _groupToggle() {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text('Match', style: TextStyle(color: context.colors.textSecondary)),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'and', label: Text('ALL')),
              ButtonSegment(value: 'or', label: Text('ANY')),
            ],
            selected: {_condGroup},
            onSelectionChanged: (s) => setState(() => _condGroup = s.first),
          ),
          Text(
            'of the conditions',
            style: TextStyle(color: context.colors.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _advancedConditions() {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: context.colors.surfaceMuted,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.code_rounded,
                size: 16,
                color: context.colors.textSecondary,
              ),
              const SizedBox(width: 6),
              const Text(
                'Advanced conditions (read-only)',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            "This rule uses an advanced condition the visual editor can't show. It is kept exactly as-is on save; edit it via the API if needed.",
            style: TextStyle(color: context.colors.textSecondary, fontSize: 12),
          ),
          const SizedBox(height: 8),
          SelectableText(
            _prettyRaw(),
            style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
          ),
        ],
      ),
    );
  }

  String _prettyRaw() => _condRawFallback == null
      ? ''
      : const JsonEncoder.withIndent('  ').convert(_condRawFallback);

  Widget _condRowWidget(int i, _CondRow row) {
    final fields = conditionFieldsFor(_eventType);
    final fieldVal = fields.contains(row.field)
        ? row.field
        : (fields.isNotEmpty ? fields.first : row.field);
    // Stacked (field + delete on top, operator + value below) so it never overflows on a phone.
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: context.colors.surfaceMuted,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: AppSearchableSelect<String>(
                  value: fieldVal,
                  label: 'Field',
                  showLabel: false,
                  items: fields.map((f) => AppSearchableItem(f, f)).toList(),
                  onChanged: (v) => setState(() => row.field = v ?? row.field),
                ),
              ),
              IconButton(
                icon: Icon(
                  Icons.close_rounded,
                  size: 18,
                  color: context.colors.textSecondary,
                ),
                onPressed: () => setState(() {
                  row.dispose();
                  _conds.removeAt(i);
                }),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                flex: 2,
                child: AppSearchableSelect<String>(
                  value: row.op,
                  label: 'Op',
                  showLabel: false,
                  items: kConditionOps.entries
                      .map((e) => AppSearchableItem(e.key, e.value))
                      .toList(),
                  onChanged: (v) => setState(() => row.op = v ?? row.op),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 3,
                child: AppTextField(controller: row.valueCtrl, label: 'Value'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _actionsSection() {
    return FormSection(
      title: 'Actions',
      icon: Icons.play_circle_outline_rounded,
      subtitle: 'Then do…',
      children: [
        if (_actions.any((a) => a.type == 'send_template'))
          _sendTemplateNotice(),
        ReorderableListView(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          buildDefaultDragHandles: false,
          onReorderItem: (oldI, newI) => setState(() {
            _actions.insert(newI, _actions.removeAt(oldI));
          }),
          children: [
            for (int i = 0; i < _actions.length; i++)
              Padding(
                key: _actions[i].key,
                padding: const EdgeInsets.only(bottom: 12),
                child: _actionCard(i, _actions[i]),
              ),
          ],
        ),
        const SizedBox(height: 4),
        TextButton.icon(
          onPressed: () =>
              setState(() => _actions.add(_ActionEdit('create_task'))),
          icon: const Icon(Icons.add_rounded, size: 18),
          label: const Text('Add action'),
        ),
      ],
    );
  }

  Widget _actionCard(int i, _ActionEdit a) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(color: context.colors.border),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              ReorderableDragStartListener(
                index: i,
                child: Icon(
                  Icons.drag_indicator_rounded,
                  color: context.colors.textSecondary,
                ),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: a.isKnown
                    ? AppSearchableSelect<String>(
                        value: a.type,
                        label: 'Action',
                        showLabel: false,
                        items: kActionTypes.entries
                            .map((e) => AppSearchableItem(e.key, e.value))
                            .toList(),
                        onChanged: (v) => setState(() => a.type = v ?? a.type),
                      )
                    : Text(
                        'Unsupported action: ${a.type}',
                        style: const TextStyle(
                          color: AppColors.warning,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
              ),
              IconButton(
                icon: Icon(
                  Icons.close_rounded,
                  size: 18,
                  color: context.colors.textSecondary,
                ),
                onPressed: () => setState(() {
                  a.dispose();
                  _actions.removeAt(i);
                }),
              ),
            ],
          ),
          if (a.isKnown) ...[const SizedBox(height: 8), ..._actionParams(a)],
        ],
      ),
    );
  }

  List<Widget> _actionParams(_ActionEdit a) {
    Widget tf(String key, String label, {TextInputType? kb, String? hint}) =>
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: AppTextField(
            controller: a.text[key]!,
            label: label,
            keyboardType: kb,
            hint: hint,
          ),
        );
    switch (a.type) {
      case 'assign_lead':
        return [
          _switchRow(
            'Only if unassigned',
            null,
            a.onlyIfUnassigned,
            (v) => setState(() => a.onlyIfUnassigned = v),
          ),
          tf('city', 'City override (optional)'),
        ];
      case 'create_task':
        return [
          tf('title', 'Task title'),
          tf(
            'due_in_minutes',
            'Due in (minutes, optional)',
            kb: TextInputType.number,
          ),
          tf('assigned_to_user_id', 'Assign to user id (optional)'),
        ];
      case 'tag_add':
        return [tf('tag', 'Tag')];
      case 'move_stage':
        return [
          _enumSelect(
            'Move to stage',
            a.lifecycleStage,
            kLifecycleStages,
            (v) => setState(() => a.lifecycleStage = v),
          ),
        ];
      case 'escalate':
        return [tf('note', 'Note (optional)')];
      case 'send_template':
        return [
          tf('template_name', 'Template name'),
          tf('language', 'Language (e.g. en)'),
          _enumSelect('Message type', a.messageType, const [
            'txn',
            'promo',
          ], (v) => setState(() => a.messageType = v)),
          tf('tparams', 'Template params (comma-separated, optional)'),
        ];
      case 'webhook_call':
        return [
          tf('url', 'Webhook URL (https://…)', kb: TextInputType.url),
          _enumSelect('Method', a.method, const [
            'POST',
            'GET',
          ], (v) => setState(() => a.method = v)),
        ];
      default:
        return const [];
    }
  }

  Widget _enumSelect(
    String label,
    String value,
    List<String> opts,
    ValueChanged<String> onChanged,
  ) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: AppSearchableSelect<String>(
        value: value,
        label: label,
        items: opts.map((o) => AppSearchableItem(o, o)).toList(),
        onChanged: (v) {
          if (v != null) onChanged(v);
        },
      ),
    );
  }

  // A label + Switch row (used instead of SwitchListTile, which asserts "may be invisible" inside
  // FormSection's decorated container).
  Widget _switchRow(
    String title,
    String? subtitle,
    bool value,
    ValueChanged<bool> onChanged,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: const TextStyle(fontWeight: FontWeight.w500),
                ),
                if (subtitle != null)
                  Text(
                    subtitle,
                    style: TextStyle(
                      color: context.colors.textSecondary,
                      fontSize: 12,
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

  // Runtime-block warning for send_template — canSendWhatsApp can silently skip the send.
  Widget _sendTemplateNotice() => Container(
    margin: const EdgeInsets.only(bottom: 10),
    padding: const EdgeInsets.all(10),
    decoration: BoxDecoration(
      color: AppColors.warning.withValues(alpha: 0.10),
      borderRadius: BorderRadius.circular(10),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(
          Icons.info_outline_rounded,
          size: 16,
          color: AppColors.warning,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            'WhatsApp sends can be silently skipped at run time — missing customer consent, '
            'do-not-contact, quiet hours, or an unapproved template. Use an APPROVED template '
            '(Settings → WhatsApp Templates).',
            style: TextStyle(fontSize: 12, color: context.colors.textSecondary),
          ),
        ),
      ],
    ),
  );

  Widget _errorBanner(String msg) => Container(
    margin: const EdgeInsets.only(bottom: 12),
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: AppColors.error.withValues(alpha: 0.08),
      borderRadius: BorderRadius.circular(10),
    ),
    child: Row(
      children: [
        const Icon(
          Icons.error_outline_rounded,
          color: AppColors.error,
          size: 18,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(msg, style: const TextStyle(color: AppColors.error)),
        ),
      ],
    ),
  );
}

// Map a Dio error body to a friendly message (the API returns {error, details?}).
String _errorMessage(Object e, {required String fallback}) {
  String? code;
  if (e is DioException) code = e.response?.data?['error']?.toString();
  code ??= e.toString();
  if (code.contains('enabled_rule_limit_reached')) {
    return 'Enabled rule limit reached for this plan.';
  }
  if (code.contains('duplicate_dedupe_key')) {
    return 'A rule with this deduplication key already exists.';
  }
  if (code.contains('idle_minutes_required')) {
    return 'Idle triggers need an "idle for (minutes)" value.';
  }
  if (code.contains('incompatible_with_attendance')) {
    return 'Attendance triggers only support the webhook action.';
  }
  if (code.contains('webhook_') && code.contains('private')) {
    return 'That webhook URL points to a private address.';
  }
  if (code.contains('invalid_body')) {
    return 'Invalid rule configuration. Check all fields.';
  }
  return fallback;
}
