import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/snackbars.dart';
import '../core/theme.dart';
import '../services/customer_api.dart';
import '../services/settings_api.dart';
import 'app_button.dart';
import 'app_error_state.dart';
import 'app_searchable_multi_select.dart';
import 'app_searchable_select.dart';
import 'app_side_sheet.dart';
import 'brand_loading_view.dart';
import 'form_section.dart';
import 'lead_assign_sheet.dart';

// ============================================================================
// Lead routing rules (20-Dec-2026, owner request) — "website leads go only to this person".
//
// One row per inbound source. Name nobody and that source keeps the normal automatic assignment
// (branch → team → fewest leads today); name one person and every new lead from that source is
// theirs; name several and each new lead goes to whichever of them has had the fewest today.
// Stored as a workspace setting — the server reads it before it assigns any new inbound lead.
// ============================================================================

/// Returns true when the rules were saved.
Future<bool> showLeadRoutingRulesSheet(BuildContext context) async {
  final done = await showAppSideSheet<bool>(
    context,
    child: const _LeadRoutingRulesSheet(),
  );
  return done == true;
}

class _LeadRoutingRulesSheet extends StatefulWidget {
  const _LeadRoutingRulesSheet();

  @override
  State<_LeadRoutingRulesSheet> createState() => _LeadRoutingRulesSheetState();
}

class _LeadRoutingRulesSheetState extends State<_LeadRoutingRulesSheet> {
  List<LeadRoutingSource> _sources = const [];
  List<LeadAssignmentAgent> _people = const [];
  final Map<String, Set<String>> _chosen = {};
  // People a saved rule still names but who can no longer receive leads, per source.
  final Map<String, List<String>> _dropped = {};
  bool _loading = true;
  bool _saving = false;
  bool _dirty = false;
  String? _error;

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
      final settings = context.read<SettingsApi>();
      final customers = context.read<CustomerApi>();
      final rules = await settings.getLeadRouting();
      final book = await customers.assignmentSummary();
      if (!mounted) return;
      final people = [...book.agents]
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      final known = {for (final a in people) a.id};
      setState(() {
        _sources = rules.sources;
        _people = people;
        _chosen.clear();
        _dropped.clear();
        for (final s in rules.sources) {
          final saved = rules.rules[s.key] ?? const <LeadRoutingPerson>[];
          _chosen[s.key] = {
            for (final p in saved)
              if (p.usable && known.contains(p.id)) p.id,
          };
          final gone = [
            for (final p in saved)
              if (!p.usable || !known.contains(p.id)) p.name,
          ];
          if (gone.isNotEmpty) _dropped[s.key] = gone;
        }
        // A rule that names someone who left has to be re-saved to forget them.
        _dirty = _dropped.isNotEmpty;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load the lead routing rules.';
      });
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      // Keep the order the people are listed in — it is the tie-break the server uses.
      final body = <String, List<String>>{
        for (final s in _sources)
          s.key: [
            for (final a in _people)
              if (_chosen[s.key]?.contains(a.id) ?? false) a.id,
          ],
      };
      await context.read<SettingsApi>().saveLeadRouting(body);
      if (!mounted) return;
      AppSnack.success(context, 'Lead routing rules saved.');
      Navigator.of(context).pop(true);
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      AppSnack.error(context, 'Could not save the lead routing rules.');
    }
  }

  String _ruleLine(LeadRoutingSource s) {
    final ids = _chosen[s.key] ?? const <String>{};
    if (ids.isEmpty) return 'Automatic — assigned the normal way.';
    final names = [
      for (final a in _people)
        if (ids.contains(a.id)) a.name,
    ];
    if (names.length == 1) return 'Every new lead goes to ${names.first}.';
    return 'Shared between ${names.join(', ')} — whoever has the fewest today gets the next one.';
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return AppSideSheetScaffold(
      title: 'Lead routing rules',
      onClose: () => Navigator.of(context).pop(false),
      bottomNavigationBar: _loading || _error != null
          ? null
          : Padding(
              padding: const EdgeInsets.all(AppSpacing.lg),
              child: AppButton(
                key: const ValueKey('lead-routing-save'),
                label: _saving ? 'Saving...' : 'Save rules',
                icon: Icons.check_rounded,
                fullWidth: true,
                keepLabelOnMobile: true,
                loading: _saving,
                onPressed: _saving || !_dirty ? null : _save,
              ),
            ),
      body: _loading
          ? const BrandLoadingView(message: 'Loading the rules')
          : _error != null
          ? AppErrorState(
              title: 'Could not load the rules',
              message: _error!,
              onRetry: _load,
            )
          : ListView(
              padding: const EdgeInsets.all(AppSpacing.lg),
              children: [
                Text(
                  'Choose who should receive the new leads from each source. Leave a source '
                  'empty and its leads are assigned automatically, as they are today.',
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontSize: 13,
                    height: 1.4,
                  ),
                ),
                for (final s in _sources) ...[
                  const SizedBox(height: AppSpacing.lg),
                  FormSection(
                    title: s.label,
                    icon: Icons.alt_route_rounded,
                    subtitle: _ruleLine(s),
                    embedded: true,
                    children: [
                      AppSearchableMultiSelect<String>(
                        key: ValueKey('lead-routing-${s.key}'),
                        values: _chosen[s.key] ?? const <String>{},
                        label: 'Send to',
                        allLabel: 'Automatic (no rule)',
                        icon: Icons.badge_outlined,
                        items: [
                          for (final a in _people)
                            AppSearchableItem(a.id, leadAssigneeLabel(a)),
                        ],
                        onChanged: (values) => setState(() {
                          _chosen[s.key] = {...values};
                          _dirty = true;
                        }),
                      ),
                      if (_dropped[s.key] != null) ...[
                        const SizedBox(height: AppSpacing.sm),
                        Text(
                          '${_dropped[s.key]!.join(', ')} can no longer receive leads and '
                          'will be removed from this rule when you save.',
                          style: const TextStyle(
                            color: AppColors.warning,
                            fontSize: 12,
                            height: 1.35,
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
                const SizedBox(height: AppSpacing.lg),
                Text(
                  'A rule only decides who gets NEW leads from now on. Leads that already '
                  'exist stay where they are — move those from the Leads page.',
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontSize: 12,
                    height: 1.35,
                  ),
                ),
              ],
            ),
    );
  }
}
