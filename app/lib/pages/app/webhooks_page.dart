import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/responsive.dart';
import '../../core/router.dart' show crmSurfaceRedirect;
import '../../core/theme.dart';
import '../../state/app_state.dart';
import 'app_shell.dart';
import 'lead_webhooks_page.dart';
import 'webhook_subscriptions_page.dart';

/// The hub's page header — the direction copy plus the [ Incoming | Outgoing ]
/// toggle. It is the ONLY page-level inset this hub owns: everything under it is
/// an embedded direction page that already carries the shared body contract
/// itself. Keyed so a band test can measure what the header actually renders at,
/// not merely which getter produced the number.
const Key webhooksHubHeaderKey = ValueKey<String>('webhooks-hub-header');

/// The [ Incoming | Outgoing ] control itself. Keyed so the spacer that holds it
/// off the direction copy above is measurable — a gap nothing asserts is a gap a
/// later edit can delete with the whole suite still green.
const Key webhooksHubToggleKey = ValueKey<String>('webhooks-hub-toggle');

/// Unified Webhooks hub — ONE place for both directions, picked with a toggle:
///  • Incoming — receive leads from any tool (Zapier, forms, ads) via a webhook URL.
///  • Outgoing — POST signed CRM events to your own endpoints.
///
/// Reached from the Integration hub's "Webhook" card and the Webhook nav tile.
/// Each direction reuses its standalone page in `embedded` mode, so all of the
/// create / list / rotate logic stays in one place per direction — this hub only
/// owns the shell + the direction toggle.
class WebhooksPage extends StatefulWidget {
  const WebhooksPage({super.key, this.initialOutgoing = false});

  /// Open straight to the Outgoing tab (deep-link `?tab=outgoing`).
  final bool initialOutgoing;

  @override
  State<WebhooksPage> createState() => _WebhooksPageState();
}

class _WebhooksPageState extends State<WebhooksPage> {
  late int _tab = widget.initialOutgoing ? 1 : 0;

  @override
  Widget build(BuildContext context) {
    // Incoming webhooks receive LEADS, so they sit inside the CRM boundary
    // (D-008). Outbound events span asset, attendance, user, task and customer
    // domains, so they do not. An HR-only admin therefore gets the Outgoing half
    // of this hub only — and no toggle, because one option is not a choice.
    final user = context.watch<AppState>().currentUser;
    final showsIncoming =
        crmSurfaceRedirect(
          path: '/app/lead-webhooks',
          isCrmUser: user?.isCrmUser ?? false,
          role: user?.role ?? '',
        ) ==
        null;
    final tab = showsIncoming ? _tab : 1;

    return AppShell(
      activeNav: 'connected-webhooks',
      title: 'Webhooks',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // The shared W4/W5 body contract, banded by `anvBandFor` at the
          // contract's 600 and 1024 edges: 28 / 28 / 16 across, 24 / 24 / 16
          // down, and a 16 / 12 section gap closing the header. What it replaces
          // was a two-way pick off the spacing scale switched on the mobile-nav
          // breakpoint, whose edge is 900 — so a 700px window took a phone's
          // inset and a 1000px window a desktop's, on a boundary the contract
          // does not have. (The superseded expression is deliberately not quoted:
          // a source-text guard grepping for a forbidden token matches the
          // comment explaining its absence as happily as real code.)
          //
          // Figma Connections › Webhooks — Desktop `524:15712` / DARK
          // `524:15831`. There is no tablet or mobile frame for this screen, so
          // the phone row (16 / 16 / 12) is the house convention every other
          // adopted body already uses rather than a frame measurement — and the
          // route genuinely renders on a phone inside the nav shell, so the
          // mobile widths are asserted, not skipped.
          //
          // Only the header carries an inset here. The IndexedStack below hosts
          // `LeadWebhooksPage` / `WebhookSubscriptionsPage` in embedded mode and
          // each of those already spends the contract's body gutter itself, so a
          // second inset at this level would double it.
          Padding(
            key: webhooksHubHeaderKey,
            padding: context.workforceHeaderPadding,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  showsIncoming
                      ? 'Incoming webhooks receive leads from external tools. '
                            'Outbound webhooks send signed events to your own servers.'
                      : 'Outbound webhooks send signed events — attendance, assets, '
                            'people and tasks — to your own servers.',
                  style: TextStyle(
                    color: context.colors.textSecondary,
                    fontSize: 13,
                    height: 1.45,
                  ),
                ),
                if (showsIncoming) ...[
                  const SizedBox(height: AppSpacing.md),
                  _DirectionToggle(
                    key: webhooksHubToggleKey,
                    index: tab,
                    onChanged: (i) => setState(() => _tab = i),
                  ),
                ],
              ],
            ),
          ),
          Expanded(
            child: IndexedStack(
              index: tab,
              sizing: StackFit.expand,
              children: const [
                LeadWebhooksPage(embedded: true),
                WebhookSubscriptionsPage(embedded: true),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Segmented [ Incoming | Outgoing ] picker. This is a view switcher (not a data
/// filter), so it stays a compact two-segment control rather than a select.
class _DirectionToggle extends StatelessWidget {
  const _DirectionToggle({
    super.key,
    required this.index,
    required this.onChanged,
  });

  final int index;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: colors.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: colors.border),
      ),
      child: Row(
        children: [
          _segment(context, 0, Icons.south_west_rounded, 'Incoming'),
          _segment(context, 1, Icons.north_east_rounded, 'Outgoing'),
        ],
      ),
    );
  }

  Widget _segment(BuildContext context, int i, IconData icon, String label) {
    final colors = context.colors;
    final active = index == i;
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => onChanged(i),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: active ? AppColors.primary : Colors.transparent,
            borderRadius: BorderRadius.circular(AppRadius.sm),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 18,
                color: active ? Colors.white : colors.textSecondary,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                    color: active ? Colors.white : colors.textPrimary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
