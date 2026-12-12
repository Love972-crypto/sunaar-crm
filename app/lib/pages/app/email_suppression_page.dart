import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../services/email_suppression_api.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_confirm.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/app_navigation_visual.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import 'app_shell.dart';

/// The page header block that carries the page-level body gutter
/// (`context.workforceHeaderPadding`). Tests read the inset through this key.
const Key emailSuppressionHeaderKey = ValueKey<String>(
  'email-suppression-header',
);

/// Everything under that header — the explainer paragraph and the suppressed-
/// address cards — at the SAME gutter (`context.workforceBodyPadding`). The
/// header already spent the body's top pad and the section gap below itself, so
/// this block opens flush at 0 and spends only the bottom pad.
const Key emailSuppressionBodyKey = ValueKey<String>('email-suppression-body');

/// Day 106 (T5) — admin "Bounced emails" page. Lists THIS tenant's own contact/user addresses that
/// Resend stopped delivering to (a hard bounce → all mail paused; a spam complaint → marketing
/// paused), and lets an admin restore one (e.g. the customer fixed a typo'd / full inbox). The list
/// is scoped server-side to the tenant's OWN contacts, so it never exposes another tenant's addresses.
///
/// Page gutter: the shared W4/W5 body contract (`D-401`) —
/// `context.workforceHeaderPadding` on the header block and
/// `context.workforceBodyPadding` on the scrolling body, so the page title and
/// the cards beneath it sit on ONE inset: 28 across / 24 down at gap 16 from
/// 600px up, 16 across / 16 down at gap 12 on a phone. Figma CRM configuration
/// › Bounced emails Desktop `521:4578` / DARK `521:4712`.
///
/// THERE IS NO TABLET OR MOBILE FRAME for this route — `frame-bands.json` lists
/// only the `d1280` desktop frame and its dark twin. The mobile row of the
/// contract is therefore the house convention, not frame-backed: the route
/// really does render on a phone inside the nav shell, and every other adopted
/// screen spends 16 there, so this one does too rather than inventing a
/// different number.
///
/// Banded by `anvBandFor` (edges 600 and 1024), NOT by `Responsive` (edge 900).
/// The header used to take the app-wide header inset and the body a flat
/// 24-across scroll inset, and the header's switch turns over at 900: a 700px
/// window got a phone's inset and a 1000px window a desktop's, neither matching
/// the contract's 600/1024 edges. Only the 599 → 600 edge moves the number now.
/// (The old expressions are deliberately not quoted here — a source-text guard
/// grepping for a forbidden token matches a comment as happily as code.)
class EmailSuppressionPage extends StatefulWidget {
  const EmailSuppressionPage({super.key, this.api});

  /// Injectable for widget tests; falls back to the provided [EmailSuppressionApi].
  final EmailSuppressionApi? api;

  @override
  State<EmailSuppressionPage> createState() => _EmailSuppressionPageState();
}

class _EmailSuppressionPageState extends State<EmailSuppressionPage> {
  EmailSuppressionApi get _api =>
      widget.api ?? context.read<EmailSuppressionApi>();

  bool _loading = true;
  String? _error;
  List<EmailSuppression> _items = const [];
  final _removing =
      <String>{}; // emails currently being restored (per-row busy state)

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
      final items = await _api.list();
      if (!mounted) return;
      setState(() {
        _items = items;
        _loading = false;
      });
    } on DioException catch (e) {
      if (!mounted) return;
      final code = e.response?.statusCode;
      setState(() {
        _loading = false;
        _error = code == 403
            ? 'You don’t have access to the bounced-emails list.'
            : 'Could not load bounced emails. Check your connection and try again.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error =
            'Could not load bounced emails. Check your connection and try again.';
      });
    }
  }

  Future<void> _restore(EmailSuppression item) async {
    final confirmation = await showAppConfirm(
      context,
      title: 'Resume emails to this address?',
      message:
          'We’ll start sending to ${item.email} again. Only do this if the inbox is working now — '
          'if it still bounces, it will be paused automatically once more.',
      confirmLabel: 'Resume emails',
      icon: Icons.mark_email_read_outlined,
    );
    if (!confirmation.confirmed || !mounted) return;
    setState(() => _removing.add(item.email));
    try {
      await _api.remove(item.email);
      if (!mounted) return;
      setState(() {
        _items = _items.where((e) => e.email != item.email).toList();
        _removing.remove(item.email);
      });
      AppSnack.success(
        context,
        'Restored ${item.email}. Emails to this address will resume.',
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _removing.remove(item.email));
      AppSnack.error(
        context,
        'Could not restore ${item.email}. Please try again.',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'crm-settings',
      pageVisualId: 'crm-bounced-emails',
      showBack: true,
      backFallback: '/app/crm-settings',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(),
          Expanded(child: _body()),
        ],
      ),
    );
  }

  Widget _header() {
    final colors = context.colors;
    return Padding(
      key: emailSuppressionHeaderKey,
      padding: context.workforceHeaderPadding,
      child: Row(
        children: [
          Expanded(
            child: AppPageVisualTitle(
              child: Text(
                'Bounced emails',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: context.pageTitleSize,
                  fontWeight: FontWeight.w800,
                  color: colors.textPrimary,
                ),
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          AppButton(
            label: 'Refresh',
            icon: Icons.refresh_rounded,
            variant: AppButtonVariant.secondary,
            onPressed: _load,
          ),
        ],
      ),
    );
  }

  Widget _body() {
    if (_loading && _items.isEmpty) {
      return const BrandLoadingView(message: 'Loading bounced emails…');
    }
    if (_error != null) {
      return AppErrorState(
        title: 'Could not load',
        message: _error!,
        onRetry: _load,
      );
    }
    if (_items.isEmpty) {
      return const Center(
        child: EmptyState(
          icon: Icons.mark_email_read_outlined,
          title: 'No bounced emails',
          message:
              'None of your contacts’ email addresses have bounced or reported spam. When one does, '
              'it’ll appear here so you can review and restore it.',
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        // The page gutter moved onto the keyed block below so the inset stays
        // inside the scrollable (an over-scroll still paints edge to edge) and
        // ONE widget owns it.
        padding: EdgeInsets.zero,
        children: [
          Padding(
            key: emailSuppressionBodyKey,
            padding: context.workforceBodyPadding,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'These contact addresses stopped receiving email — either every message bounced (a wrong '
                  'or full inbox) or the recipient marked one as spam. Restore an address once it’s working '
                  'again.',
                  style: TextStyle(
                    color: context.colors.textSecondary,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: AppSpacing.lg),
                ...List.generate(_items.length, (i) {
                  final item = _items[i];
                  return Padding(
                    padding: EdgeInsets.only(
                      bottom: i == _items.length - 1 ? 0 : AppSpacing.md,
                    ),
                    child: _SuppressionRow(
                      item: item,
                      busy: _removing.contains(item.email),
                      onRestore: () => _restore(item),
                    ),
                  );
                }),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// One suppressed-address card: the email, a plain-language state chip, why/when, and a Restore action.
class _SuppressionRow extends StatelessWidget {
  const _SuppressionRow({
    required this.item,
    required this.busy,
    required this.onRestore,
  });

  final EmailSuppression item;
  final bool busy;
  final VoidCallback onRestore;

  static String _ago(DateTime? dt) {
    if (dt == null) return '';
    final diff = DateTime.now().difference(dt);
    if (diff.isNegative || diff.inMinutes < 1) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays < 30) return '${diff.inDays}d ago';
    return '${(diff.inDays / 30).floor()}mo ago';
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    // hard_bounce blocks ALL mail (dead address); a complaint blocks marketing ONLY.
    final (Color accent, String chipLabel, String detail) = item.isHardBounce
        ? (
            AppColors.error,
            'All email paused',
            'This address bounced — no email is being sent to it.',
          )
        : (
            AppColors.warning,
            'Marketing paused',
            'Reported as spam — only promotional email is paused; OTP and billing still send.',
          );
    final when = _ago(item.lastEventAt);

    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: colors.border),
        boxShadow: colors.isDark ? null : AppShadow.cardRest,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // OVERFLOW GUARD, not a design choice. The state chip is inflexible and
          // its two labels are long, so on a narrow card the address column is
          // squeezed to nothing and the row paints the overflow stripe: at a
          // 320px window this card is 254px inside its own padding, and the
          // 40px state tile + its gaps + the chip want more than that. Measured
          // on the CARD's own width (not the window) so nothing here depends on
          // chrome, and gated on `Responsive.compact` — the repository constant
          // that already means "below this a block stacks to one column". Above
          // it this rebuilds the frame's row unchanged, so the desktop frame
          // `521:4578` / DARK `521:4712` is untouched; below it the chip takes
          // its own line with its label intact. THERE IS NO MOBILE FRAME for
          // this route, so the stacked form is a guard against a broken render
          // and must be re-decided against a phone frame when one is drawn.
          LayoutBuilder(
            builder: (context, constraints) {
              final stackChip = constraints.maxWidth < Responsive.compact;
              final chip = AppChip(
                label: chipLabel,
                variant: item.isHardBounce
                    ? AppChipVariant.danger
                    : AppChipVariant.warning,
                icon: item.isHardBounce
                    ? Icons.unsubscribe_outlined
                    : Icons.report_gmailerrorred_outlined,
              );
              final identity = Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(AppRadius.md),
                    ),
                    child: Icon(
                      item.isHardBounce
                          ? Icons.unsubscribe_outlined
                          : Icons.report_gmailerrorred_outlined,
                      size: 20,
                      color: accent,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.email,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.textPrimary,
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          when.isEmpty ? detail : '$detail · $when',
                          style: TextStyle(
                            color: colors.textSecondary,
                            fontSize: 12.5,
                            height: 1.35,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (!stackChip) ...[
                    const SizedBox(width: AppSpacing.sm),
                    chip,
                  ],
                ],
              );
              if (!stackChip) return identity;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  identity,
                  const SizedBox(height: AppSpacing.sm),
                  chip,
                ],
              );
            },
          ),
          const SizedBox(height: AppSpacing.md),
          Align(
            alignment: Alignment.centerRight,
            child: AppButton(
              label: busy ? 'Restoring…' : 'Restore',
              icon: Icons.restart_alt_rounded,
              variant: AppButtonVariant.secondary,
              onPressed: busy ? null : onRestore,
              keepLabelOnMobile: true,
            ),
          ),
        ],
      ),
    );
  }
}
