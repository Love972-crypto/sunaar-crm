import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/snackbars.dart';
import '../core/theme.dart';
import '../services/customer_api.dart';
import 'app_button.dart';
import 'app_searchable_multi_select.dart';
import 'app_searchable_select.dart';
import 'app_side_sheet.dart';
import 'brand_loading_view.dart';
import 'app_error_state.dart';
import 'form_section.dart';

// ============================================================================
// Distribute leads (23-Aug-2026) — the admin's answer to "one person is holding everything".
//
// Auto-assignment only decides who gets the NEXT lead; a book that already went lopsided (76 of 82
// leads on one person, because nobody else had punched in when they arrived) had no way back short
// of opening each lead. This sheet moves a whole batch in one action: take everything one person
// holds — or the unassigned pile — and spread it so the chosen team ends up level, counting what
// each of them is already carrying.
// ============================================================================

Future<bool> showLeadDistributeSheet(BuildContext context) async {
  final done = await showAppSideSheet<bool>(
    context,
    child: const _LeadDistributeSheet(),
  );
  return done == true;
}

class _LeadDistributeSheet extends StatefulWidget {
  const _LeadDistributeSheet();

  @override
  State<_LeadDistributeSheet> createState() => _LeadDistributeSheetState();
}

class _LeadDistributeSheetState extends State<_LeadDistributeSheet> {
  LeadAssignmentSummary? _summary;
  bool _loading = true;
  bool _working = false;
  String? _error;

  /// The source: a user id, or '' for the unassigned pile.
  String? _source;
  final Set<String> _targets = {};

  /// "Only this many" (20-Dec-2026, owner request): move part of a book — "40 of Riya's leads" —
  /// instead of all of it. Empty = everything (up to the 500-a-time ceiling), as before.
  final _howMany = TextEditingController();

  @override
  void dispose() {
    _howMany.dispose();
    super.dispose();
  }

  /// How many leads this run will move: the typed number, capped by what is there and by 500.
  int get _moving {
    final cap = _available > 500 ? 500 : _available;
    final typed = int.tryParse(_howMany.text.trim());
    if (typed == null || typed <= 0) return cap;
    return typed > cap ? cap : typed;
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final summary = await context.read<CustomerApi>().assignmentSummary();
      if (!mounted) return;
      setState(() {
        _summary = summary;
        _loading = false;
        _error = null;
        // Start on the obvious problem: whoever is carrying the most (among the people listed).
        final holders = _holders(summary);
        final busiest = holders.isNotEmpty ? holders.first : null;
        _source = busiest != null && busiest.leads > 0
            ? busiest.id
            : (summary.unassigned > 0 ? '' : null);
        _targets
          ..clear()
          ..addAll(
            summary.agents
                .where(
                  (a) =>
                      a.id != _source &&
                      a.role != 'super_admin' &&
                      a.receivesLeads,
                )
                .map((a) => a.id),
          );
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load the lead book.';
      });
    }
  }

  /// Whose leads can be moved: anyone holding some whose "Receives new leads" is on. A person
  /// with it off is left out of this sheet entirely (owner ruling, 14-Sep-2026) — their leads are
  /// re-owned one at a time from the lead itself. The server sends the book busiest-first.
  List<LeadAssignmentAgent> _holders(LeadAssignmentSummary summary) =>
      summary.agents.where((a) => a.leads > 0 && a.receivesLeads).toList();

  /// Who may receive leads at all: not the workspace owner, and "Receives new leads" is on.
  /// The same rule the server uses when it hands out a new lead.
  List<LeadAssignmentAgent> get _eligible =>
      (_summary?.agents ?? const <LeadAssignmentAgent>[])
          .where((a) => a.role != 'super_admin' && a.receivesLeads)
          .toList();

  int get _available {
    final summary = _summary;
    if (summary == null || _source == null) return 0;
    if (_source!.isEmpty) return summary.unassigned;
    for (final a in summary.agents) {
      if (a.id == _source) return a.leads;
    }
    return 0;
  }

  Future<void> _distribute() async {
    if (_working || _source == null || _targets.isEmpty) return;
    setState(() => _working = true);
    try {
      final result = await context.read<CustomerApi>().distributeLeads(
        agentIds: _targets.toList(),
        fromAgentId: _source!.isEmpty ? null : _source,
        fromUnassigned: _source!.isEmpty,
        limit: _moving,
      );
      if (!mounted) return;
      if (result.assigned == 0) {
        AppSnack.warning(
          context,
          'Nothing to move — those leads are already with this team.',
        );
        setState(() => _working = false);
        return;
      }
      final detail = result.perAgent.entries
          .map((e) => '${e.key} ${e.value}')
          .join(' · ');
      AppSnack.success(
        context,
        '${result.assigned} leads distributed — $detail',
      );
      Navigator.of(context).pop(true);
    } catch (_) {
      if (!mounted) return;
      setState(() => _working = false);
      AppSnack.error(context, 'Could not distribute the leads.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final summary = _summary;
    final perPerson = _targets.isEmpty ? 0 : (_moving / _targets.length).ceil();

    return AppSideSheetScaffold(
      title: 'Distribute leads',
      onClose: () => Navigator.of(context).pop(false),
      bottomNavigationBar: summary == null
          ? null
          : Padding(
              padding: const EdgeInsets.all(AppSpacing.lg),
              child: AppButton(
                key: const ValueKey('lead-distribute-run'),
                label: _working ? 'Distributing...' : 'Distribute',
                icon: Icons.groups_2_outlined,
                fullWidth: true,
                keepLabelOnMobile: true,
                loading: _working,
                onPressed:
                    _source == null ||
                        _targets.isEmpty ||
                        _available == 0 ||
                        _working
                    ? null
                    : _distribute,
              ),
            ),
      body: _loading
          ? const BrandLoadingView(message: 'Loading the lead book')
          : _error != null
          ? AppErrorState(
              title: 'Could not load the lead book',
              message: _error!,
              onRetry: _load,
            )
          : ListView(
              padding: const EdgeInsets.all(AppSpacing.lg),
              children: [
                FormSection(
                  title: 'Move leads from',
                  icon: Icons.person_outline_rounded,
                  embedded: true,
                  children: [
                    AppSearchableSelect<String>(
                      key: const ValueKey('lead-distribute-source'),
                      value: _source ?? '',
                      label: 'Whose leads',
                      icon: Icons.person_outline_rounded,
                      items: [
                        if (summary!.unassigned > 0)
                          AppSearchableItem(
                            '',
                            'Unassigned leads (${summary.unassigned})',
                          ),
                        for (final a in _holders(summary))
                          AppSearchableItem(a.id, '${a.name} (${a.leads})'),
                      ],
                      onChanged: (value) => setState(() {
                        _source = value;
                        _targets.remove(value);
                      }),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    TextField(
                      key: const ValueKey('lead-distribute-how-many'),
                      controller: _howMany,
                      keyboardType: TextInputType.number,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(3),
                      ],
                      decoration: const InputDecoration(
                        labelText: 'How many (optional)',
                        hintText: 'All of them',
                        helperText:
                            'Leave empty to move all. Oldest leads move first.',
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.lg),
                FormSection(
                  title: 'Share them with',
                  icon: Icons.groups_2_outlined,
                  subtitle:
                      'Each person gets leads until everyone is level — what they already hold is counted.',
                  embedded: true,
                  children: [
                    AppSearchableMultiSelect<String>(
                      key: const ValueKey('lead-distribute-targets'),
                      values: _targets,
                      label: 'Team members',
                      allLabel: 'Nobody chosen',
                      showSelectAll: true,
                      icon: Icons.badge_outlined,
                      items: [
                        // Only people who are allowed to receive leads appear here at all.
                        for (final a in _eligible)
                          if (a.id != _source)
                            AppSearchableItem(
                              a.id,
                              '${a.name} — ${a.leads} now${a.onDuty ? ' · on duty' : ''}',
                            ),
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
                        _available == 0
                            ? 'Nothing to move'
                            : _targets.isEmpty
                            ? 'Choose who should receive them'
                            : '$_moving leads → ${_targets.length} people, about $perPerson each',
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        'Up to 500 leads at a time, oldest first. Everyone who receives leads is '
                        'notified. Nothing is deleted — only the owner changes.',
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
