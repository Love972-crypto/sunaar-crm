import 'package:flutter/material.dart';

import '../core/snackbars.dart';
import '../core/theme.dart';
import '../services/calling_api.dart';
import 'app_search_field.dart';
import 'app_side_sheet.dart';
import 'brand_loading_view.dart';

// ============================================================================
// "Who calls what" (23-Dec-2026, owner request) — owner / admin.
//
// Every staff member with three ticks: Thank you · Birthday / anniversary · Kitty instalment.
// A tick saves at once. The server then shares that calling list equally among the people
// ticked for it: a new holder is topped up from the calls nobody has, and when a tick is taken
// away that person's waiting calls go to the others.
// ============================================================================

/// Opens the roster. Returns true when anything was changed.
Future<bool> showCallingDutiesSheet(
  BuildContext context, {
  required CallingApi api,
}) async {
  final changed = await showAppSideSheet<bool>(
    context,
    child: _CallingDutiesSheet(api: api),
  );
  return changed == true;
}

class _CallingDutiesSheet extends StatefulWidget {
  const _CallingDutiesSheet({required this.api});

  final CallingApi api;

  @override
  State<_CallingDutiesSheet> createState() => _CallingDutiesSheetState();
}

class _CallingDutiesSheetState extends State<_CallingDutiesSheet> {
  List<CallingDutyUser>? _people;
  final Map<String, Set<String>> _duties = {};
  final Set<String> _saving = {};
  final _search = TextEditingController();
  bool _changed = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final people = await widget.api.duties();
      if (!mounted) return;
      setState(() {
        _people = people;
        _duties
          ..clear()
          ..addEntries([for (final u in people) MapEntry(u.id, {...u.duties})]);
        _error = null;
      });
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not load the staff list.');
    }
  }

  Future<void> _toggle(CallingDutyUser u, String duty, bool on) async {
    if (_saving.contains(u.id)) return;
    final before = {...?_duties[u.id]};
    final next = {...before};
    on ? next.add(duty) : next.remove(duty);
    setState(() {
      _duties[u.id] = next;
      _saving.add(u.id);
    });
    try {
      await widget.api.setDuties(u.id, next.toList()..sort());
      if (!mounted) return;
      setState(() {
        _saving.remove(u.id);
        _changed = true;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _duties[u.id] = before;
        _saving.remove(u.id);
      });
      AppSnack.error(context, 'Could not save. Please try again.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final people = _people;
    final q = _search.text.trim().toLowerCase();
    final shown = <CallingDutyUser>[
      for (final u in people ?? const <CallingDutyUser>[])
        if (q.isEmpty ||
            u.name.toLowerCase().contains(q) ||
            (u.designation ?? '').toLowerCase().contains(q) ||
            (u.empCode ?? '').toLowerCase().contains(q))
          u,
    ];
    // People who already call come first, then by name.
    shown.sort((a, b) {
      final ah = (_duties[a.id]?.isNotEmpty ?? false) ? 0 : 1;
      final bh = (_duties[b.id]?.isNotEmpty ?? false) ? 0 : 1;
      return ah != bh ? ah - bh : a.name.compareTo(b.name);
    });
    return AppSideSheetScaffold(
      title: 'Who calls what',
      onClose: () => Navigator.of(context).pop(_changed),
      body: people == null
          ? (_error != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(AppSpacing.lg),
                      child: Text(
                        _error!,
                        style: TextStyle(color: colors.textSecondary),
                      ),
                    ),
                  )
                : const BrandLoadingView())
          : ListView(
              padding: const EdgeInsets.all(AppSpacing.lg),
              children: [
                Text(
                  'Tick the calling each person does. The list is shared equally among the '
                  'people ticked for it. A tick saves at once.',
                  style: TextStyle(color: colors.textSecondary, fontSize: 13),
                ),
                const SizedBox(height: AppSpacing.md),
                AppSearchField(
                  key: const ValueKey('calling-duties-search'),
                  controller: _search,
                  hintText: 'Name, code or designation',
                  onChanged: (_) => setState(() {}),
                ),
                const SizedBox(height: AppSpacing.md),
                if (shown.isEmpty)
                  Text(
                    'Nobody found.',
                    style: TextStyle(color: colors.textSecondary),
                  ),
                for (final u in shown) _person(u),
              ],
            ),
    );
  }

  Widget _person(CallingDutyUser u) {
    final colors = context.colors;
    final mine = _duties[u.id] ?? const <String>{};
    final busy = _saving.contains(u.id);
    return Padding(
      key: ValueKey('calling-duties-${u.id}'),
      padding: const EdgeInsets.only(bottom: AppSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            [
              u.name,
              if ((u.empCode ?? '').isNotEmpty) u.empCode!,
            ].join(' · '),
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 14.5,
              fontWeight: FontWeight.w800,
            ),
          ),
          Text(
            [
              if ((u.designation ?? '').isNotEmpty) u.designation!,
              if (u.pending > 0) '${u.pending} calls waiting',
            ].join(' · '),
            style: TextStyle(color: colors.textTertiary, fontSize: 12),
          ),
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              for (final d in kCallingDuties)
                FilterChip(
                  key: ValueKey('calling-duty-${u.id}-${d.key}'),
                  label: Text(d.label),
                  selected: mine.contains(d.key),
                  onSelected: busy ? null : (on) => _toggle(u, d.key, on),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
