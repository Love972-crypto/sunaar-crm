import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../services/customer_api.dart';
import '../../services/parental_consent_api.dart';
import '../../state/app_state.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_confirm.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/form_section.dart';
import '../../widgets/parental_consent_sheet.dart';
import 'app_shell.dart';

/// Per-customer consent manager (Day 78 T1 · §10.3 DPDP). Shows the 7 consent channels +
/// do-not-contact, each with its last-changed timestamp + source ("Opted out via WhatsApp ·
/// 2d ago"). Withdrawal is one-tap for everyone; GRANTING (and removing a block) is admin-only
/// (the backend 403s otherwise — D4). Transactional channels + the global block warn before they
/// turn OFF (they carry OTPs / order updates). Reached from the lead detail AppBar and the
/// conversation blocked-send banner. All writes go through the single PATCH /:id/consent path.
/// The page body's own box, so a test can read the band gutter it was
/// given rather than its position on screen (`D-395`).
const Key consentBodyKey = ValueKey<String>('consentbody-body');

class ConsentManagerPage extends StatefulWidget {
  const ConsentManagerPage({super.key, required this.id, this.name = ''});

  final String id;
  final String name;

  @override
  State<ConsentManagerPage> createState() => _ConsentManagerPageState();
}

class _ConsentManagerPageState extends State<ConsentManagerPage> {
  // The 7 channels + 'do_not_contact'. For the channels, the switch value = consented (granted).
  // For 'do_not_contact', the switch value = BLOCKED (the column itself), which maps to granted=false.
  static const _channels = [
    'whatsapp_promo',
    'whatsapp_txn',
    'sms_promo',
    'sms_txn',
    'email_promo',
    'email_txn',
    'call',
  ];

  CustomerConsent? _c;
  ParentalConsentStatus?
  _parental; // Day 143 — DPDP §9 (only surfaced for edu-tech leads)
  final Map<String, bool> _vals = {}; // live switch state (optimistic)
  final Set<String> _busy = {}; // fields mid-save → inline spinner + disabled
  bool _loading = true;
  String? _error;
  bool _didInit = false;
  bool _isAdmin = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_didInit) {
      _didInit = true;
      final role = context.read<AppState>().currentUser?.role ?? '';
      _isAdmin = role == 'admin' || role == 'super_admin';
      _load();
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final customerApi = context.read<CustomerApi>();
      // Read the optional parental API up front (before any await, so no BuildContext-across-async-gap)
      // but guard it: even a MISSING provider must never break the (core) consent screen.
      ParentalConsentApi? parentalApi;
      try {
        parentalApi = context.read<ParentalConsentApi>();
      } catch (_) {
        parentalApi = null;
      }
      final c = await customerApi.fetchConsent(widget.id);
      // Best-effort: parental status is only meaningful for edu-tech leads, and 503s on an
      // un-migrated backend — a failure just hides the optional parental section.
      ParentalConsentStatus? parental;
      if (parentalApi != null) {
        try {
          parental = await parentalApi.status(widget.id);
        } catch (_) {
          parental = null;
        }
      }
      if (!mounted) return;
      setState(() {
        _c = c;
        _parental = parental;
        _syncVals(c);
        _loading = false;
      });
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.response?.statusCode == 404
            ? 'This lead was not found.'
            : 'Could not load consent. Please try again.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load consent. Please try again.';
      });
    }
  }

  void _syncVals(CustomerConsent c) {
    for (final ch in _channels) {
      _vals[ch] = c.channels[ch] ?? false;
    }
    _vals['do_not_contact'] = c.doNotContact;
  }

  // uiValue: for a channel, true = consented; for do_not_contact, true = BLOCKED.
  Future<void> _toggle(String field, bool uiValue) async {
    final isDnc = field == 'do_not_contact';
    final granted = isDnc
        ? !uiValue
        : uiValue; // the API's permissive direction

    // D4: granting consent / removing a block (the permissive direction) is admin-only.
    if (granted && !_isAdmin) {
      AppSnack.error(
        context,
        isDnc
            ? 'Only an admin can remove a contact block.'
            : 'Only an admin can grant consent.',
      );
      return;
    }

    // Destructive confirms: a transactional channel turning OFF, or the global block turning ON.
    final isTxn = field.endsWith('_txn');
    if (isTxn && !uiValue) {
      final ok = await _confirm(
        title: 'Turn off transactional messages?',
        body:
            'This customer will stop receiving OTPs, order updates and delivery alerts on this '
            'channel. Marketing consent is controlled separately.',
        confirmLabel: 'Turn off',
      );
      if (!ok) return;
    } else if (isDnc && uiValue) {
      final ok = await _confirm(
        title: 'Block all contact?',
        body:
            'This customer will be excluded from every channel — WhatsApp, SMS, email and calls.',
        confirmLabel: 'Block',
      );
      if (!ok) return;
    }
    if (!mounted) return;

    final prev = _vals[field] ?? false;
    setState(() {
      _vals[field] = uiValue; // optimistic
      _busy.add(field);
    });
    final api = context.read<CustomerApi>();
    try {
      await api.patchConsent(
        widget.id,
        channel: field,
        granted: granted,
        source: 'ui',
      );
      final fresh = await api.fetchConsent(
        widget.id,
      ); // refresh the audit timestamp + source
      if (!mounted) return;
      setState(() {
        _c = fresh;
        _syncVals(fresh);
        _busy.remove(field);
      });
      AppSnack.success(context, 'Consent updated.');
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _vals[field] = prev; // revert — the persisted state never moved
        _busy.remove(field);
      });
      final data = e.response?.data;
      final code = data is Map ? data['error']?.toString() : null;
      AppSnack.error(
        context,
        code == 'consent_grant_requires_admin'
            ? 'Only an admin can grant consent.'
            : 'Could not update consent. Try again.',
      );
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _vals[field] = prev;
        _busy.remove(field);
      });
      AppSnack.error(context, 'Could not update consent. Try again.');
    }
  }

  Future<bool> _confirm({
    required String title,
    required String body,
    required String confirmLabel,
  }) async {
    final result = await showAppConfirm(
      context,
      title: title,
      message: body,
      confirmLabel: confirmLabel,
      danger: true,
    );
    return result.confirmed;
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'leads',
      title: 'Consent',
      showBack: true,
      child: _loading
          ? const BrandLoadingView()
          : _error != null
          ? _errorView(_error!)
          : _content(),
    );
  }

  Widget _errorView(String message) {
    return AppErrorState(
      title: 'Could not load',
      message: message,
      onRetry: _load,
    );
  }

  String get _band => anvBandFor(MediaQuery.sizeOf(context).width).name;

  /// The Work zone's house gutter — 28 / 20 / 16. Lead inbox, Customer 360,
  /// Sales overview, Pipeline and all four of this decision's surfaces carry
  /// it; only the Team registries (24 at tablet) and Employees (20 at desktop)
  /// genuinely differ (`D-395`).
  double get _gutterX => switch (_band) {
    'mobile' => AnvComponentGeometry.workPadXMobile,
    'tablet' => AnvComponentGeometry.workPadXTablet,
    _ => AnvComponentGeometry.workPadXDesktop,
  };

  double get _padY => _band == 'mobile'
      ? AnvComponentGeometry.workPadYMobile
      : AnvComponentGeometry.workPadYDesktop;

  Widget _content() {
    final c = _c!;
    final colors = context.colors;
    return ListView(
      key: consentBodyKey,
      // `532:3473` pads 28/24, `4072:11657` pads 20/24 and `4072:9820` pads
      // 16/14/16/10 — where this was a flat 16 on every edge and every band.
      padding: EdgeInsets.fromLTRB(
        _gutterX,
        _padY,
        _gutterX,
        _band == 'mobile'
            ? AnvComponentGeometry.workConsentPadBottomMobile
            : _padY,
      ),
      children: [
        if (!_isAdmin)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.md),
            child: Text(
              'You can record opt-outs. Granting or restoring consent needs an admin.',
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12.5,
                height: 1.3,
              ),
            ),
          ),
        if (_parental?.required == true) ...[
          _parentalSection(),
          const SizedBox(height: AppSpacing.lg),
        ],
        FormSection(
          title: 'WhatsApp',
          icon: Icons.chat_bubble_outline_rounded,
          subtitle: c.hasPhone
              ? null
              : 'Add a phone number to manage WhatsApp consent.',
          children: [
            _row('whatsapp_promo', 'Marketing messages', disabled: !c.hasPhone),
            _row(
              'whatsapp_txn',
              'Transactional (OTPs, order updates)',
              disabled: !c.hasPhone,
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.lg),
        FormSection(
          title: 'SMS',
          icon: Icons.sms_outlined,
          subtitle: c.hasPhone
              ? null
              : 'Add a phone number to manage SMS consent.',
          children: [
            _row('sms_promo', 'Marketing messages', disabled: !c.hasPhone),
            _row(
              'sms_txn',
              'Transactional (OTPs, order updates)',
              disabled: !c.hasPhone,
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.lg),
        FormSection(
          title: 'Email',
          icon: Icons.mail_outline_rounded,
          subtitle: c.hasEmail ? null : 'Add an email to manage email consent.',
          children: [
            _row('email_promo', 'Marketing messages', disabled: !c.hasEmail),
            _row(
              'email_txn',
              'Transactional (receipts, updates)',
              disabled: !c.hasEmail,
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.lg),
        FormSection(
          title: 'Calls',
          icon: Icons.call_outlined,
          children: [_row('call', 'Phone calls', disabled: !c.hasPhone)],
        ),
        const SizedBox(height: AppSpacing.lg),
        FormSection(
          title: 'Do not contact',
          icon: Icons.block_rounded,
          subtitle: 'A global block across every channel.',
          children: [_dncRow()],
        ),
        const SizedBox(height: AppSpacing.xl),
        Text(
          'Estimated — consent is reconciled with the messaging provider. Opt-outs apply immediately.',
          style: TextStyle(
            color: colors.textSecondary,
            fontSize: 11.5,
            height: 1.3,
          ),
        ),
      ],
    );
  }

  // Day 143 (DPDP §9) — parental consent for an edu-tech lead. Surfaced only when required.
  Widget _parentalSection() {
    final colors = context.colors;
    final p = _parental!;
    final accent = p.verified ? AppColors.success : AppColors.warning;
    return FormSection(
      title: 'Parental consent',
      icon: Icons.family_restroom_outlined,
      subtitle:
          'Required for edu-tech leads (DPDP §9) — a guardian verifies by email.',
      children: [
        Container(
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(color: accent.withValues(alpha: 0.20)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                p.verified
                    ? Icons.verified_user_outlined
                    : Icons.warning_amber_rounded,
                color: accent,
                size: 20,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      p.verified ? 'Consent verified' : 'Consent outstanding',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: colors.textPrimary,
                        fontSize: 13.5,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      p.verified
                          ? 'Verified by ${p.guardianEmail ?? 'the guardian'}. This lead can be processed.'
                          : 'Outbound messaging is blocked until a parent or guardian verifies consent.',
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 12.5,
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        AppButton(
          label: p.verified ? 'Re-verify guardian' : 'Verify parental consent',
          icon: Icons.mark_email_read_outlined,
          variant: p.verified
              ? AppButtonVariant.tertiary
              : AppButtonVariant.primary,
          fullWidth: true,
          onPressed: () async {
            final ok = await ParentalConsentSheet.show(
              context,
              customerId: widget.id,
              guardianName: p.guardianName,
              guardianEmail: p.guardianEmail,
            );
            if (ok && mounted) await _load();
          },
        ),
      ],
    );
  }

  Widget _row(String field, String label, {bool disabled = false}) {
    final colors = context.colors;
    final on = _vals[field] ?? false;
    final busy = _busy.contains(field);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    color: disabled ? colors.textSecondary : colors.textPrimary,
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  disabled ? 'Not applicable' : _channelSubtitle(field, on),
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontSize: 12,
                    height: 1.3,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          _trailing(field, on, disabled, busy),
        ],
      ),
    );
  }

  Widget _dncRow() {
    final colors = context.colors;
    final blocked = _vals['do_not_contact'] ?? false;
    final busy = _busy.contains('do_not_contact');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Block all contact',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  blocked ? 'Blocked on every channel' : 'Contactable',
                  style: TextStyle(
                    color: blocked ? AppColors.error : colors.textSecondary,
                    fontSize: 12,
                    height: 1.3,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          _trailing('do_not_contact', blocked, false, busy),
        ],
      ),
    );
  }

  Widget _trailing(String field, bool on, bool disabled, bool busy) {
    if (busy) {
      return const SizedBox(
        width: 40,
        height: 24,
        child: Center(
          child: SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2.2),
          ),
        ),
      );
    }
    return Switch(
      value: on,
      activeThumbColor: field == 'do_not_contact'
          ? AppColors.error
          : AppColors.primary,
      onChanged: disabled ? null : (v) => _toggle(field, v),
    );
  }

  // "Opted out via WhatsApp · 2d ago" / "Opted in manually · 14 Jun" / "No consent recorded yet".
  String _channelSubtitle(String field, bool on) {
    final a = _c?.audit[field];
    if (a == null || a.action == null) {
      return on ? 'Opted in' : 'No consent recorded yet';
    }
    // Use the LIVE switch state for the verb, not the (possibly stale) last audit action — during
    // an in-flight optimistic toggle `on` is already the new value while `_c` still holds the old
    // audit. The source + timestamp stay from the last recorded change.
    final action = on ? 'Opted in' : 'Opted out';
    final src = _sourceLabel(a.source);
    final when = a.at == null ? '' : ' · ${_ago(a.at!)}';
    return src.isEmpty ? '$action$when' : '$action $src$when';
  }

  String _sourceLabel(String? source) {
    switch (source) {
      case 'whatsapp_stop':
        return 'via WhatsApp';
      case 'bulk_import':
        return 'via import';
      case 'ui':
        return 'manually';
      case 'system':
        return 'automatically';
      default:
        return '';
    }
  }

  static const _months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];

  String _ago(DateTime at) {
    final now = DateTime.now();
    final diff = now.difference(at);
    if (diff.inSeconds < 60) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays < 7) return '${diff.inDays}d ago';
    return '${at.day} ${_months[at.month - 1]}';
  }
}
