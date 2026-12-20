import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/snackbars.dart';
import '../core/theme.dart';
import '../services/customer_api.dart';
import 'app_button.dart';
import 'app_error_state.dart';
import 'app_searchable_multi_select.dart';
import 'app_searchable_select.dart';
import 'app_side_sheet.dart';
import 'brand_loading_view.dart';
import 'form_section.dart';

// ============================================================================
// Assign leads (20-Dec-2026, owner request) — "give THESE leads to THESE people".
//
// The Distribute sheet answers "one person is holding everything": it moves a whole book and levels
// the team. This sheet is the other half — the owner has already decided WHICH leads (ticked in the
// Lead Inbox, one open lead, or the leads an import just brought in) and now names WHO gets them:
// any active CRM user, one or several. Several people share the batch equally.
//
// Unlike Distribute, nobody is left out of the list — a manager, an accountant or the owner whose
// "Receives new leads" is off can still be handed leads on purpose; they are only labelled, because
// auto-assignment skipping them is not the same as the owner being forbidden to choose them.
// ============================================================================

/// Opens the sheet for [customerIds], or for the still-unowned leads of [importRunId].
/// [leadCount] is only for the wording when the leads are described rather than named.
/// Returns true when at least one lead changed hands.
Future<bool> showLeadAssignSheet(
  BuildContext context, {
  List<String> customerIds = const [],
  String? importRunId,
  int? leadCount,
  String? currentAgentId,
}) async {
  assert(customerIds.isNotEmpty || importRunId != null);
  final done = await showAppSideSheet<bool>(
    context,
    child: _LeadAssignSheet(
      customerIds: customerIds,
      importRunId: importRunId,
      leadCount: leadCount ?? customerIds.length,
      currentAgentId: currentAgentId,
    ),
  );
  return done == true;
}

/// The one line every picker shows for a person: what they hold now, and why auto-assignment
/// would not have chosen them (if it would not).
String leadAssigneeLabel(LeadAssignmentAgent a) {
  final notes = <String>[
    '${a.leads} now',
    if (a.onDuty) 'on duty',
    if (a.role == 'super_admin') 'owner',
    if (!a.receivesLeads) 'auto-assign off',
  ];
  return '${a.name} — ${notes.join(' · ')}';
}

class _LeadAssignSheet extends StatefulWidget {
  const _LeadAssignSheet({
    required this.customerIds,
    required this.importRunId,
    required this.leadCount,
    required this.currentAgentId,
  });

  final List<String> customerIds;
  final String? importRunId;
  final int leadCount;
  final String? currentAgentId;

  @override
  State<_LeadAssignSheet> createState() => _LeadAssignSheetState();
}

class _LeadAssignSheetState extends State<_LeadAssignSheet> {
  static const _batch = 500; // the server's per-call ceiling

  LeadAssignmentSummary? _summary;
  bool _loading = true;
  bool _working = false;
  String? _error;
  final Set<String> _targets = {};

  bool get _single => widget.leadCount == 1 && widget.importRunId == null;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final summary = await context.read<CustomerApi>().assignmentSummary();
      if (!mounted) return;
      setState(() {
        _summary = summary;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load your team.';
      });
    }
  }

  /// Everyone with a CRM login, in a calm order: by name, not by load, so the same person is
  /// always in the same place.
  List<LeadAssignmentAgent> get _people {
    final list = [...?_summary?.agents]
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return list;
  }

  Future<void> _assign() async {
    if (_working || _targets.isEmpty) return;
    setState(() => _working = true);
    final api = context.read<CustomerApi>();
    // Keep the order the people are listed in, so "who gets the odd one" is predictable.
    final agentIds = [
      for (final a in _people)
        if (_targets.contains(a.id)) a.id,
    ];
    var assigned = 0;
    final perAgent = <String, int>{};
    void add(LeadDistributionResult r) {
      assigned += r.assigned;
      r.perAgent.forEach(
        (name, n) => perAgent[name] = (perAgent[name] ?? 0) + n,
      );
    }

    try {
      if (widget.importRunId != null) {
        // Described, not named: take the run's unowned leads a batch at a time until none is left.
        for (var round = 0; round < 40; round++) {
          final r = await api.distributeLeads(
            agentIds: agentIds,
            importRunId: widget.importRunId,
            splitEvenly: true,
            limit: _batch,
          );
          add(r);
          if (r.assigned < _batch) break;
        }
      } else {
        for (var i = 0; i < widget.customerIds.length; i += _batch) {
          final end = i + _batch > widget.customerIds.length
              ? widget.customerIds.length
              : i + _batch;
          add(
            await api.distributeLeads(
              agentIds: agentIds,
              customerIds: widget.customerIds.sublist(i, end),
              splitEvenly: true,
              limit: _batch,
            ),
          );
        }
      }
      if (!mounted) return;
      if (assigned == 0) {
        AppSnack.warning(
          context,
          _single
              ? 'This lead is already with that person.'
              : 'Nothing to move — those leads are already with the people you chose.',
        );
        setState(() => _working = false);
        return;
      }
      final detail = perAgent.entries
          .map((e) => '${e.key} ${e.value}')
          .join(' · ');
      AppSnack.success(
        context,
        '$assigned ${assigned == 1 ? 'lead' : 'leads'} assigned — $detail',
      );
      Navigator.of(context).pop(true);
    } catch (_) {
      if (!mounted) return;
      setState(() => _working = false);
      // Some batches may already have moved; the opener refreshes either way.
      AppSnack.error(
        context,
        assigned > 0
            ? 'Only $assigned leads could be assigned. Please try the rest again.'
            : 'Could not assign the leads.',
      );
      if (assigned > 0) Navigator.of(context).pop(true);
    }
  }

  String get _summaryLine {
    final n = widget.leadCount;
    final leads = n == 1 ? '1 lead' : '$n leads';
    if (_targets.isEmpty) {
      return 'Choose who should receive ${n == 1 ? 'it' : 'them'}';
    }
    if (_targets.length == 1) {
      final who = _people
          .where((a) => a.id == _targets.first)
          .map((a) => a.name);
      return '$leads → ${who.isEmpty ? '1 person' : who.first}';
    }
    final each = (n / _targets.length).ceil();
    return '$leads → ${_targets.length} people, shared equally (about $each each)';
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final summary = _summary;
    final people = _people;
    return AppSideSheetScaffold(
      title: _single ? 'Reassign lead' : 'Assign leads',
      onClose: () => Navigator.of(context).pop(false),
      bottomNavigationBar: summary == null
          ? null
          : Padding(
              padding: const EdgeInsets.all(AppSpacing.lg),
              child: AppButton(
                key: const ValueKey('lead-assign-run'),
                label: _working ? 'Assigning...' : 'Assign',
                icon: Icons.how_to_reg_outlined,
                fullWidth: true,
                keepLabelOnMobile: true,
                loading: _working,
                onPressed: _targets.isEmpty || _working ? null : _assign,
              ),
            ),
      body: _loading
          ? const BrandLoadingView(message: 'Loading your team')
          : _error != null
          ? AppErrorState(
              title: 'Could not load your team',
              message: _error!,
              onRetry: _load,
            )
          : ListView(
              padding: const EdgeInsets.all(AppSpacing.lg),
              children: [
                FormSection(
                  title: 'Give to',
                  icon: Icons.groups_2_outlined,
                  subtitle: _single
                      ? 'Any team member with a CRM login.'
                      : 'Any team member with a CRM login. Choose several to share the leads equally between them.',
                  embedded: true,
                  children: [
                    if (_single)
                      AppSearchableSelect<String>(
                        key: const ValueKey('lead-assign-target'),
                        value: _targets.isEmpty ? '' : _targets.first,
                        label: 'Team member',
                        icon: Icons.badge_outlined,
                        items: [
                          if (_targets.isEmpty)
                            const AppSearchableItem('', 'Choose a person'),
                          for (final a in people)
                            if (a.id != widget.currentAgentId)
                              AppSearchableItem(a.id, leadAssigneeLabel(a)),
                        ],
                        onChanged: (value) => setState(() {
                          _targets.clear();
                          if (value != null && value.isNotEmpty) {
                            _targets.add(value);
                          }
                        }),
                      )
                    else
                      AppSearchableMultiSelect<String>(
                        key: const ValueKey('lead-assign-targets'),
                        values: _targets,
                        label: 'Team members',
                        allLabel: 'Nobody chosen',
                        showSelectAll: true,
                        icon: Icons.badge_outlined,
                        items: [
                          for (final a in people)
                            AppSearchableItem(a.id, leadAssigneeLabel(a)),
                        ],
                        onChanged: (values) => setState(() {
                          _targets
                            ..clear()
                            ..addAll(values);
                        }),
                      ),
                  ],
                ),
                const SizedBox(height: AppSpacing.lg),
                Container(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  decoration: BoxDecoration(
                    color: colors.surfaceElevated,
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    border: Border.all(color: colors.softBorder),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _summaryLine,
                        key: const ValueKey('lead-assign-summary'),
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        'Everyone who receives leads is notified. Nothing is deleted — only '
                        'the owner of the lead changes.',
                        style: TextStyle(
                          color: colors.textSecondary,
                          fontSize: 12,
                          height: 1.35,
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
