import 'dart:async';

import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/deep_link.dart';
import '../../models/notification_item.dart';
import '../../state/notifications_controller.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';

/// The notification center body, hosted in a right side-sheet (showAppSideSheet).
/// Lists the signed-in user's notifications; tap a row → mark-read + deep-link to
/// the lead/task; "Mark all read" in the header. Loading / empty / error states
/// are all visible (no blank screen — standing UI rule).
class NotificationsPanel extends StatefulWidget {
  const NotificationsPanel({super.key});

  @override
  State<NotificationsPanel> createState() => _NotificationsPanelState();
}

class _NotificationsPanelState extends State<NotificationsPanel> {
  bool _didLoad = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didLoad) return;
    _didLoad = true;
    // Fetch the list when the panel opens — DEFERRED to after this frame. load()
    // calls notifyListeners() synchronously, which would dirty the (ancestor) root
    // NotificationsController provider DURING the panel's first build → a
    // "setState() called during build" assertion. Capture the controller before
    // the async gap (no context use after the frame). (Matches tasks_page /
    // login_page's addPostFrameCallback pattern.)
    final c = context.read<NotificationsController>();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) c.load();
    });
  }

  Future<void> _onTapRow(NotificationItem n) async {
    final controller = context.read<NotificationsController>();
    final route = routeForDeepLink(n.deepLink); // shared helper (null → no nav)
    if (n.isUnread) {
      unawaited(controller.markReadOptimistic(n.id)); // badge drops now
    }
    // Close the sheet route FIRST (it's a root-navigator route; go-first would
    // leave it lingering over the destination), then navigate.
    Navigator.of(context).pop();
    if (route != null && context.mounted) context.go(route);
  }

  @override
  Widget build(BuildContext context) {
    // The panel is a subtree of the legacy shell, so AnvTheme scopes the
    // contract to it and nothing around it moves.
    return AnvTheme(child: Builder(builder: _panel));
  }

  Widget _panel(BuildContext context) {
    return AppSideSheetScaffold(
      title: 'Notifications',
      onClose: () => Navigator.of(context).maybePop(),
      actions: [
        Consumer<NotificationsController>(
          builder: (context, c, _) => c.hasUnread
              ? AppButton(
                  label: 'Mark all read',
                  variant: AppButtonVariant.tertiary,
                  onPressed: c.markAllReadOptimistic,
                )
              : const SizedBox.shrink(),
        ),
        const SizedBox(width: AnvSpace.s100),
      ],
      // AppSideSheetScaffold's AppBar owns the top inset. Keep side and bottom
      // insets for full-width mobile sheets without doubling the top padding.
      body: SafeArea(
        top: false,
        child: Consumer<NotificationsController>(
          builder: (context, c, _) {
            if (c.loading && c.items.isEmpty) {
              return const BrandLoadingView();
            }
            if (c.error != null && c.items.isEmpty) {
              return AppErrorState(message: c.error!, onRetry: c.load);
            }
            if (c.items.isEmpty) {
              return RefreshIndicator(
                onRefresh: c.load,
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  children: const [
                    SizedBox(height: 80),
                    EmptyState(
                      title: 'No notifications yet',
                      message:
                          'SLA alerts, task reminders, and correction updates show up here.',
                    ),
                  ],
                ),
              );
            }
            return RefreshIndicator(
              onRefresh: c.load,
              child: ListView.separated(
                padding: const EdgeInsets.all(AnvSpace.s200),
                itemCount: c.items.length,
                separatorBuilder: (_, _) =>
                    const SizedBox(height: AnvSpace.s150),
                itemBuilder: (_, i) => _NotificationCard(
                  item: c.items[i],
                  onTap: () => _onTapRow(c.items[i]),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

// ── one row ──────────────────────────────────────────────────────────────────

/// What an event MEANS, separately from whether it has been read.
///
/// `_iconFor` used to hand back an `AppColors` constant directly. It now returns
/// a tone, and the row resolves it against the contract — so the mapping below
/// is unchanged while the palette moves with everything else.
enum _Tone { success, error, warning, neutral }

Color _toneColour(_Tone t, AnvColors c) => switch (t) {
  _Tone.success => c.statusSuccessFg,
  _Tone.error => c.statusDangerFg,
  _Tone.warning => c.statusWarningFg,
  _Tone.neutral => c.actionPrimaryBg,
};

class _NotificationCard extends StatelessWidget {
  const _NotificationCard({required this.item, required this.onTap});
  final NotificationItem item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    final (IconData icon, _Tone tone) = _iconFor(item.eventType, item.payload);
    final Color ink = _toneColour(tone, c);

    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(AnvRadius.r12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AnvRadius.r12),
        child: Container(
          padding: const EdgeInsets.all(AnvSpace.s200),
          decoration: BoxDecoration(
            // Unread is carried by the row fill AND by the dot below, so it is
            // never colour alone.
            color: item.isRead ? c.bgSurface : c.bgSelected,
            borderRadius: BorderRadius.circular(AnvRadius.r12),
            border: Border.all(color: c.borderSubtle),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              // Tone lives here, and it is never colour alone either: the GLYPH
              // differs per outcome (check_circle / cancel / verified / block).
              Container(
                width: 36,
                height: 36,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: ink.withValues(alpha: 0.12),
                ),
                child: Icon(icon, size: 18, color: ink),
              ),
              const SizedBox(width: AnvSpace.s150),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: Text(
                            item.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AnvType.labelMd.copyWith(
                              color: c.textPrimary,
                            ),
                          ),
                        ),
                        if (item.isUnread) ...<Widget>[
                          const SizedBox(width: AnvSpace.s100),
                          Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: c.actionPrimaryBg,
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (item.body != null && item.body!.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          item.body!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: AnvType.bodySm.copyWith(
                            color: c.textSecondary,
                          ),
                        ),
                      ),
                    const SizedBox(height: AnvSpace.s50),
                    Text(
                      _relativeTime(item.createdAt),
                      style: AnvType.caption.copyWith(color: c.textTertiary),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

(IconData, _Tone) _iconFor(
  String type, [
  Map<String, dynamic>? payload,
]) => switch (type) {
  'customer.sla_breach' => (Icons.flag_rounded, _Tone.error),
  'task.due_now' => (Icons.notifications_active_rounded, _Tone.error),
  'task.due_1h' => (Icons.access_time_rounded, _Tone.warning),
  // The morning "Today's follow-ups" list (20-Dec-2026).
  'followup.reminder' => (Icons.event_note_rounded, _Tone.warning),
  'attendance.punch_in_reminder' => (Icons.login_rounded, _Tone.warning),
  'attendance.punch_out_reminder' => (Icons.logout_rounded, _Tone.warning),
  'attendance.correction_requested' => (
    Icons.edit_calendar_rounded,
    _Tone.warning,
  ),
  // One event covers both outcomes — disambiguate by payload.final_status so an
  // approval reads green and a rejection reads red at a glance.
  'attendance.correction_decided' => switch (payload?['final_status']
      ?.toString()) {
    'applied' => (Icons.check_circle_rounded, _Tone.success),
    'branch_rejected' ||
    'company_rejected' => (Icons.cancel_rounded, _Tone.error),
    _ => (Icons.fact_check_rounded, _Tone.neutral),
  },
  'leave.leave_requested' => (Icons.event_available_rounded, _Tone.warning),
  // Leave's final_status has FOUR terminal values — approved reads green, the rest red.
  'leave.leave_decided' => switch (payload?['final_status']?.toString()) {
    'approved' => (Icons.check_circle_rounded, _Tone.success),
    'rejected' ||
    'cancelled' ||
    'withdrawn' => (Icons.cancel_rounded, _Tone.error),
    _ => (Icons.event_note_rounded, _Tone.neutral),
  },
  // Day 99 — manager coaching feedback on a flagged call.
  'call.coaching_feedback' => (Icons.rate_review_rounded, _Tone.neutral),
  // Day 107 — a new lead assigned to you (taps to /app/leads/<id> via the `lead` host).
  'lead.assigned' => (Icons.person_add_rounded, _Tone.neutral),
  // GPStacking Phase 1 — out-of-branch movement. One decided event covers all outcomes —
  // disambiguate by payload.final_status so an approval reads green, a rejection red.
  'movement.movement_requested' => (
    Icons.directions_walk_rounded,
    _Tone.warning,
  ),
  'movement.movement_decided' => switch (payload?['final_status']?.toString()) {
    'approved' => (Icons.check_circle_rounded, _Tone.success),
    'rejected' || 'cancelled' => (Icons.cancel_rounded, _Tone.error),
    _ => (Icons.directions_walk_rounded, _Tone.neutral),
  },
  // GPStacking Phase 4 — watcher alerts; the payload.kind reads offline red, resumed green.
  'movement.tracking_alert' => switch (payload?['kind']?.toString()) {
    'gps_offline' => (Icons.location_off_rounded, _Tone.error),
    'resumed' => (Icons.my_location_rounded, _Tone.success),
    'auto_completed' => (Icons.flag_circle_rounded, _Tone.warning),
    _ => (Icons.gps_not_fixed_rounded, _Tone.warning),
  },
  'asset.issued' => (Icons.assignment_turned_in_outlined, _Tone.neutral),
  'asset.request_created' => (Icons.inventory_outlined, _Tone.warning),
  'asset.request_decided' => switch (payload?['status']?.toString()) {
    'approved' ||
    'fulfilled' => (Icons.check_circle_outline_rounded, _Tone.success),
    'rejected' || 'cancelled' => (Icons.cancel_outlined, _Tone.error),
    _ => (Icons.inventory_outlined, _Tone.neutral),
  },
  'asset.recovery_proposed' => (Icons.receipt_long_outlined, _Tone.warning),
  'asset.recovery_decided' => switch (payload?['status']?.toString()) {
    'approved' || 'settled' => (Icons.verified_outlined, _Tone.success),
    'waived' || 'cancelled' => (Icons.block_outlined, _Tone.error),
    _ => (Icons.receipt_long_outlined, _Tone.neutral),
  },
  _ => (Icons.notifications_rounded, _Tone.neutral),
};

/// Hand-rolled relative time (no `intl` dependency in the project).
String _relativeTime(DateTime? t) {
  if (t == null) return '';
  final d = DateTime.now().difference(t.toLocal());
  if (d.isNegative) return 'just now';
  if (d.inSeconds < 45) return 'just now';
  if (d.inMinutes < 60) return '${d.inMinutes}m ago';
  if (d.inHours < 24) return '${d.inHours}h ago';
  if (d.inDays < 7) return '${d.inDays}d ago';
  final w = d.inDays ~/ 7;
  return w < 5 ? '${w}w ago' : '${d.inDays ~/ 30}mo ago';
}
