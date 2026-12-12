import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/hrms_clay.dart';
import '../core/snackbars.dart';
import '../core/theme.dart';
import '../models/call_log_entry.dart';
import '../services/call_log_api.dart';
import 'app_button.dart';
import 'app_side_sheet.dart';
import 'app_text_field.dart';
import 'brand_loading_view.dart';
import 'empty_state.dart';

/// Day 99 — the call notes / coaching-feedback reader. Hosted in a side-sheet from BOTH the
/// agent's Calls tab (read-only — `canAddFeedback: false`) and the manager Coaching queue
/// (`canAddFeedback: true`, which adds the feedback composer). A `manager_feedback` note is
/// rendered distinctly (warning accent + author) from a plain `agent_note` so the agent can
/// tell their manager's coaching apart at a glance. Always fetches live (never a cached count).
/// Pops `true` when feedback was added so the opener can refresh.
class CallNotesSheet extends StatefulWidget {
  const CallNotesSheet({
    super.key,
    required this.api,
    required this.callId,
    this.canAddFeedback = false,
  });

  final CallLogApi api;
  final String callId;
  final bool canAddFeedback;

  @override
  State<CallNotesSheet> createState() => _CallNotesSheetState();
}

class _CallNotesSheetState extends State<CallNotesSheet> {
  static const _months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];

  bool _loading = true;
  String? _error;
  List<CallNote> _notes = const [];

  final _composer = TextEditingController();
  bool _sending = false;
  bool _addedFeedback = false; // pop value → opener refreshes its count/queue

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _composer.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final notes = await widget.api.fetchNotes(widget.callId);
      if (!mounted) return;
      setState(() {
        _notes = notes;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load notes. Please try again.';
      });
    }
  }

  Future<void> _send() async {
    final body = _composer.text.trim();
    if (body.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      // A FRESH idempotency key per save tap: a transport retry dedupes, a deliberate re-save
      // after a failure is a new attempt (mirrors the agent note dialog).
      final key =
          'fb-${widget.callId}-${DateTime.now().microsecondsSinceEpoch}';
      await widget.api.addCoachingFeedback(
        widget.callId,
        body,
        idempotencyKey: key,
      );
      if (!mounted) return;
      _addedFeedback = true;
      _composer.clear();
      setState(() => _sending = false);
      AppSnack.success(context, 'Feedback shared with the agent.');
      await _load();
    } catch (_) {
      if (!mounted) return;
      setState(() => _sending = false);
      AppSnack.error(context, 'Could not share feedback.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return AppSideSheetScaffold(
      title: 'Call notes',
      onClose: () => Navigator.of(context).pop(_addedFeedback),
      body: _list(colors),
      bottomNavigationBar: widget.canAddFeedback ? _composerBar(colors) : null,
    );
  }

  Widget _list(AppPalette colors) {
    if (_loading) return const BrandLoadingView();
    if (_error != null) {
      return EmptyState(
        icon: Icons.error_outline_rounded,
        title: 'Couldn’t load notes',
        message: _error!,
        actionLabel: 'Retry',
        onAction: _load,
      );
    }
    if (_notes.isEmpty) {
      return EmptyState(
        title: 'No notes yet',
        message: widget.canAddFeedback
            ? 'Add the first coaching note for this call below.'
            : 'Notes your manager leaves on this call will appear here.',
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.all(AppSpacing.xl),
      itemCount: _notes.length,
      separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.md),
      itemBuilder: (context, i) => _noteTile(_notes[i], colors),
    );
  }

  Widget _noteTile(CallNote n, AppPalette colors) {
    final isManager = n.noteType == 'manager_feedback';
    final accent = isManager ? AppColors.warning : colors.softBorder;
    return HrmsClaySurface(
      padding: const EdgeInsets.all(AppSpacing.lg),
      radius: AppRadius.md,
      compact: true,
      accent: isManager ? AppColors.warning : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 4,
                height: 16,
                decoration: BoxDecoration(
                  color: accent,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              if (isManager) ...[
                Icon(
                  Icons.rate_review_rounded,
                  size: 14,
                  color: AppColors.warning,
                ),
                const SizedBox(width: 4),
                Text(
                  'Manager feedback',
                  style: TextStyle(
                    color: AppColors.warning,
                    fontWeight: FontWeight.w800,
                    fontSize: 12,
                  ),
                ),
              ] else
                Text(
                  'Note',
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontWeight: FontWeight.w700,
                    fontSize: 12,
                  ),
                ),
              const Spacer(),
              Text(
                _fmt(n.createdAt),
                style: TextStyle(color: colors.textSecondary, fontSize: 11.5),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            n.body,
            style: TextStyle(color: colors.textPrimary, height: 1.35),
          ),
          if (n.authorName != null && n.authorName!.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              '— ${n.authorName}',
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12,
                fontWeight: isManager ? FontWeight.w700 : FontWeight.w400,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _composerBar(AppPalette colors) {
    return HrmsClayControlBar(
      padding: const EdgeInsets.all(AppSpacing.lg),
      safeBottom: true,
      fallbackBorderColor: colors.softBorder,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: AppTextField(
              controller: _composer,
              label: 'Coaching feedback',
              hint: 'Share a tip to help on this call…',
              maxLines: 3,
              alignLabelWithHint: true,
              inputFormatters: [LengthLimitingTextInputFormatter(2000)],
              onChanged: (_) => setState(() {}),
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          AppButton(
            label: 'Send',
            icon: Icons.send_rounded,
            loading: _sending,
            onPressed: _composer.text.trim().isEmpty ? null : _send,
          ),
        ],
      ),
    );
  }

  String _fmt(DateTime d) {
    final l = d.toLocal();
    final h = l.hour % 12 == 0 ? 12 : l.hour % 12;
    final ampm = l.hour < 12 ? 'AM' : 'PM';
    final mm = l.minute.toString().padLeft(2, '0');
    return '${l.day} ${_months[l.month - 1]}, $h:$mm $ampm';
  }
}
