import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/hrms_clay.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../services/security_api.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_copy_field.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_text_field.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/form_section.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/page_header.dart';
import 'app_shell.dart';

/// The page header block that carries the page-level body gutter
/// (`context.workforceHeaderPadding`). Tests read the inset through this key.
const Key securitySettingsHeaderKey = ValueKey<String>('security-header');

/// Everything under that header — the IP allowlist card, the session-timeout
/// card and the save action — at the SAME gutter
/// (`context.workforceBodyPadding`). The header already spent the body's top
/// pad and the section gap below itself, so this block opens flush.
const Key securitySettingsBodyKey = ValueKey<String>('security-body');

/// The gap BETWEEN the body's stacked sections — the allowlist card, the timeout
/// card and the save action. It is `context.workforceGap` (16 wide / 12 mobile),
/// which is the `Content` node's own `itemSpacing` in the frame.
///
/// Keyed because a verifier pointed out, correctly, that converting this value
/// changed what renders on a phone (16 -> 12) while no test pinned it: the
/// change was wider than the assertions. It is asserted now rather than reverted,
/// because the contract is what the frame draws.
Key securitySettingsSectionGapKey(int index) =>
    ValueKey<String>('security-section-gap-$index');

/// Security settings (Day 183/184) — per-tenant IP allowlist + session timeout (admin). The allowlist
/// gates every authenticated request; the timeout drives the (sliding/idle) session length.
///
/// Page gutter: the shared W4/W5 body contract (`D-401`) —
/// `context.workforceHeaderPadding` on the header block and
/// `context.workforceBodyPadding` on the scrolling body, so the page title and
/// the cards below it sit on ONE inset: 28 across / 24 down at gap 16 from
/// 600px up, 16 across / 16 down at gap 12 on a phone. Figma Security &
/// governance Desktop `3906:12274` / DARK `103:2392`, Tablet `101:1448`,
/// Mobile `102:1973` / DARK `103:3381`.
///
/// Banded by `anvBandFor` (edges 600 / 1024), NOT by `Responsive`. The header
/// used to take the app-wide header inset and the body a two-way compact
/// switch, both of which turn over at 900: a 700px tablet window got the
/// phone's 16 where the frames ask 28, and a 1000px half-screen desktop window
/// got 24 — also short of 28. Only the 599 → 600 edge moves the number now.
class SecuritySettingsPage extends StatefulWidget {
  const SecuritySettingsPage({super.key, this.api});

  final SecurityApi? api;

  @override
  State<SecuritySettingsPage> createState() => _SecuritySettingsPageState();
}

class _SecuritySettingsPageState extends State<SecuritySettingsPage> {
  SecurityApi get _api => widget.api ?? context.read<SecurityApi>();

  final List<String> _entries = [];
  int? _timeout; // null = no timeout
  String? _currentIp;
  final _addCtl = TextEditingController();
  bool _loading = true;
  bool _saving = false;
  String? _error;

  static const _timeoutOptions = <int?>[null, 15, 30, 60, 120, 240, 480];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _addCtl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final c = await _api.getConfig();
      if (!mounted) return;
      setState(() {
        _entries
          ..clear()
          ..addAll(c.ipAllowlist);
        _timeout = c.sessionTimeoutMinutes;
        _currentIp = c.currentIp;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load security settings. Please try again.';
      });
    }
  }

  void _addEntry() {
    final v = _addCtl.text.trim();
    if (v.isEmpty) return;
    if (!_entries.contains(v)) {
      setState(() => _entries.add(v));
    }
    _addCtl.clear();
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      final c = await _api.updateConfig(
        ipAllowlist: _entries,
        sessionTimeoutMinutes: _timeout,
      );
      if (!mounted) return;
      setState(() {
        _entries
          ..clear()
          ..addAll(c.ipAllowlist);
        _timeout = c.sessionTimeoutMinutes;
        _saving = false;
      });
      AppSnack.success(context, 'Security settings saved.', title: 'Saved');
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      final data = e.response?.data;
      final code = data is Map ? data['error']?.toString() : null;
      if (code == 'would_lock_out_self') {
        // Prefer the LIVE ip from the 400 body — the admin's IP may have changed since page load.
        final liveIp = data is Map ? data['current_ip']?.toString() : null;
        if (liveIp != null) setState(() => _currentIp = liveIp);
        AppSnack.error(
          context,
          'Your current IP (${liveIp ?? _currentIp ?? 'unknown'}) isn’t covered by the allowlist — add it first, or you’d lock yourself out.',
        );
      } else if (code == 'invalid_ip') {
        final bad = data is Map ? data['detail']?.toString() : null;
        AppSnack.error(
          context,
          'Not a valid IP or CIDR${bad == null ? '' : ': $bad'}.',
        );
      } else {
        AppSnack.error(context, 'Could not save security settings.');
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      AppSnack.error(context, 'Could not save security settings.');
    }
  }

  String _timeoutLabel(int? m) {
    if (m == null) return 'No timeout (default 30-day session)';
    // Non-whole-hour values (an API-saved 90) stay in minutes — never a
    // truncated "1 hours".
    if (m < 60 || m % 60 != 0) return '$m minutes';
    final h = m ~/ 60;
    return h == 1 ? '1 hour' : '$h hours';
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'security',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            key: securitySettingsHeaderKey,
            padding: context.workforceHeaderPadding,
            child: PageHeaderRow(title: _titleBlock()),
          ),
          Expanded(child: _body()),
        ],
      ),
    );
  }

  Widget _titleBlock() => Text(
    'Security',
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: TextStyle(
      fontSize: context.pageTitleSize,
      fontWeight: FontWeight.w800,
      color: context.colors.textPrimary,
    ),
  );

  Widget _body() {
    if (_loading) return const BrandLoadingView();
    if (_error != null) {
      return EmptyState(
        icon: Icons.error_outline_rounded,
        title: 'Couldn’t load',
        message: _error!,
        actionLabel: 'Retry',
        onAction: _load,
      );
    }
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          // The page gutter moved onto the keyed block below so the inset stays
          // inside the scrollable (an over-scroll still paints to the edge) and
          // one widget owns it. The insets sit inside the 760 max-width cap,
          // exactly where the scroll view's own padding used to.
          padding: EdgeInsets.zero,
          children: [
            Padding(
              key: securitySettingsBodyKey,
              padding: context.workforceBodyPadding,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _ipCard(),
                  SizedBox(
                    key: securitySettingsSectionGapKey(0),
                    height: context.workforceGap,
                  ),
                  _timeoutCard(),
                  SizedBox(
                    key: securitySettingsSectionGapKey(1),
                    height: context.workforceGap,
                  ),
                  AppButton(
                    label: _saving ? 'Saving…' : 'Save security settings',
                    icon: Icons.save_outlined,
                    loading: _saving,
                    fullWidth: true,
                    onPressed: _save,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _ipCard() {
    final colors = context.colors;
    final warningSurface = context.isHrmsClay
        ? context.hrmsClay.semanticSurface(AppColors.warning, strong: true)
        : Color.alphaBlend(
            AppColors.warning.withValues(alpha: 0.08),
            colors.surface,
          );
    final warningInk = context.hrmsClay.semanticInk(
      AppColors.warning,
      background: warningSurface,
      minimumContrast: 3,
    );
    final restricted = _entries.isNotEmpty;
    return FormSection(
      icon: Icons.lan_outlined,
      title: 'IP allowlist',
      // "access", not "sign in" — the allowlist gates EVERY authenticated
      // request (ipGate/tenantContext/refresh), not just the login step.
      subtitle: 'Which networks may access this workspace.',
      trailing: restricted
          ? AppChip(
              label: _entries.length == 1
                  ? '1 entry'
                  : '${_entries.length} entries',
              variant: AppChipVariant.info,
              icon: Icons.lock_outline_rounded,
            )
          : const AppChip(
              label: 'Open access',
              variant: AppChipVariant.neutral,
              icon: Icons.public_rounded,
            ),
      children: [
        if (_currentIp != null)
          AppCopyField(label: 'Your current IP', value: _currentIp!),
        if (restricted) ...[
          const SizedBox(height: AppSpacing.xs),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              for (final e in _entries)
                AppChip(
                  label: e,
                  icon: Icons.lan_outlined,
                  onDeleted: () => setState(() => _entries.remove(e)),
                  deleteTooltip: 'Remove $e',
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
        ],
        LayoutBuilder(
          builder: (context, constraints) {
            final field = AppTextField(
              key: const Key('ip_allowlist_add'),
              controller: _addCtl,
              label: 'IP address or CIDR',
              // §8.2a — the range-over-single-IP guidance lives in the hint,
              // not a persistent paragraph.
              hint: 'e.g. 203.0.113.0/24 — prefer a range over one IP',
              onSubmitted: (_) => _addEntry(),
            );
            final add = AppButton(
              label: 'Add',
              icon: Icons.add_rounded,
              variant: AppButtonVariant.secondary,
              fullWidth: constraints.maxWidth < 480,
              onPressed: _addEntry,
            );
            if (constraints.maxWidth < 480) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  field,
                  const SizedBox(height: AppSpacing.sm),
                  add,
                ],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(child: field),
                const SizedBox(width: AppSpacing.sm),
                add,
              ],
            );
          },
        ),
        if (restricted) ...[
          const SizedBox(height: AppSpacing.sm),
          Container(
            padding: const EdgeInsets.all(AppSpacing.sm),
            decoration: BoxDecoration(
              color: warningSurface,
              borderRadius: BorderRadius.circular(AppRadius.sm),
              border: Border.all(
                color: context.isHrmsClay
                    ? context.hrmsClay.semanticBorder(AppColors.warning)
                    : AppColors.warning.withValues(alpha: 0.20),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.warning_amber_rounded, size: 16, color: warningInk),
                const SizedBox(width: AppSpacing.xs),
                Expanded(
                  child: Text(
                    'Make sure your own IP is covered, or you’ll be locked out after saving.',
                    style: TextStyle(
                      // textPrimary, not textSecondary: on the dark-clay
                      // warning tint, secondary ink sits below the 4.5:1
                      // text floor for this critical lockout copy.
                      color: colors.textPrimary,
                      fontSize: 12,
                      height: 1.35,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _timeoutCard() {
    // Tolerate a saved value not in our preset list (set via API / a future option) so the
    // trigger still shows the real saved value instead of a blank selection.
    final opts = <int?>[..._timeoutOptions];
    if (_timeout != null && !opts.contains(_timeout)) opts.add(_timeout);
    return FormSection(
      icon: Icons.lock_clock_rounded,
      title: 'Session timeout',
      // SessionIdleGuard signs out idle sessions even while the app is open in
      // the foreground — the copy must not promise an open screen is safe.
      subtitle: 'Signs you out after this long without activity.',
      children: [
        AppSearchableSelect<int?>(
          key: const Key('session_timeout_select'),
          value: _timeout,
          label: 'Session timeout',
          showLabel: false,
          icon: Icons.timer_outlined,
          searchHint: 'Search timeout...',
          items: [
            for (final m in opts) AppSearchableItem<int?>(m, _timeoutLabel(m)),
          ],
          onChanged: (v) => setState(() => _timeout = v),
        ),
      ],
    );
  }
}
