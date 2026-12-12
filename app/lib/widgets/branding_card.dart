import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/snackbars.dart';
import '../core/theme.dart';
import '../services/settings_api.dart';
import '../services/tenant_brand_api.dart';
import '../state/tenant_brand_controller.dart';
import 'app_button.dart';
import 'app_chip.dart';
import 'app_copy_field.dart';
import 'app_text_field.dart';
import 'image_upload_field.dart';

/// The admin **Branding** card (white-label, Day 186) — the workspace home for a
/// tenant's primary brand color, logo, and custom domain. Lives in the Settings
/// workspace section; the page just composes it.
///
/// Enterprise-plan-gated: when the tenant is not entitled, the controls are
/// disabled and an "Upgrade to Enterprise" affordance is shown (no dead action —
/// §1.1.6). When entitled: a hex color picker (+ preset swatches + live preview),
/// a logo uploader (persisted via the existing `/v1/settings` PATCH), and a
/// concierge custom-domain wizard (enter domain → publish the DNS TXT challenge →
/// Verify → honest status chip; "our team activates your domain").
///
/// Saving a color or logo also pushes the new value into [TenantBrandController]
/// so the app re-themes + the topbar logo updates live, with no manual refresh
/// (§1.4 live auto-reflect).
class BrandingCard extends StatefulWidget {
  const BrandingCard({super.key, this.api});

  /// Injectable for tests; falls back to the provided [TenantBrandApi].
  final TenantBrandApi? api;

  @override
  State<BrandingCard> createState() => _BrandingCardState();
}

class _BrandingCardState extends State<BrandingCard> {
  TenantBrandApi get _api => widget.api ?? context.read<TenantBrandApi>();

  /// A small palette of tasteful preset brand colors (one-tap picks).
  static const List<int> _presets = [
    0xFF3D5AFE, // Anvatrix indigo (default)
    0xFF7C3AED, // violet
    0xFF00B8A9, // teal
    0xFF1B9E5A, // green
    0xFFEE8B60, // orange
    0xFFE11D48, // rose
    0xFF0EA5E9, // sky
    0xFF111827, // ink
  ];

  final _hex = TextEditingController();
  final _domain = TextEditingController();

  WhiteLabelConfig? _cfg;
  bool _loading = true;
  bool _savingColor = false;
  bool _savingDomain = false;
  bool _verifying = false;
  bool _removingDomain = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _hex.dispose();
    _domain.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final cfg = await _api.getConfig();
      if (!mounted) return;
      setState(() {
        _cfg = cfg;
        _hex.text = cfg.brandColor ?? '';
        _domain.text = cfg.customDomain ?? '';
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load branding settings. Please try again.';
      });
    }
  }

  bool get _entitled => _cfg?.entitled ?? false;

  /// The color parsed from the current hex field (for the live preview), or null.
  Color? get _previewColor => _parseHex(_hex.text);

  // ── color ────────────────────────────────────────────────────────────────────
  Future<void> _saveColor(String? hex) async {
    if (!_entitled || _savingColor) return;
    // Normalise: null clears; else require a full #RRGGBB.
    final normalized = hex == null ? null : _normalizeHex(hex);
    if (hex != null && normalized == null) {
      AppSnack.warning(context, 'Enter a valid color like #4B39EF.');
      return;
    }
    setState(() => _savingColor = true);
    try {
      final cfg = await _api.setBrandColor(normalized);
      if (!mounted) return;
      setState(() {
        _cfg = cfg;
        _hex.text = cfg.brandColor ?? '';
        _savingColor = false;
      });
      // Re-theme the whole app live (no refresh) via the shared controller.
      context.read<TenantBrandController?>()?.applyConfig(
        brandColor: cfg.brandColor,
        logoUrl: cfg.logoUrl,
      );
      AppSnack.success(
        context,
        normalized == null
            ? 'Brand color reset to default.'
            : 'Brand color saved.',
        title: 'Saved',
      );
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _savingColor = false);
      _handleWriteError(e, 'brand color');
    } catch (_) {
      if (!mounted) return;
      setState(() => _savingColor = false);
      AppSnack.error(context, 'Could not save the brand color.');
    }
  }

  // ── logo (persisted via the existing /v1/settings PATCH) ──────────────────────
  Future<void> _onLogoChanged(String? url) async {
    // Reuse the workspace logo endpoint (backend already validates the bucket).
    await context.read<SettingsApi>().updateLogo(url);
    if (!mounted) return;
    setState(
      () => _cfg = _cfg == null
          ? _cfg
          : WhiteLabelConfig(
              brandColor: _cfg!.brandColor,
              logoUrl: url,
              customDomain: _cfg!.customDomain,
              domainStatus: _cfg!.domainStatus,
              domainVerifyToken: _cfg!.domainVerifyToken,
              plan: _cfg!.plan,
              entitled: _cfg!.entitled,
              dnsChallenge: _cfg!.dnsChallenge,
            ),
    );
    // Live-update the topbar mark.
    context.read<TenantBrandController?>()?.applyConfig(
      brandColor: _cfg?.brandColor,
      logoUrl: url,
    );
    AppSnack.success(
      context,
      url == null ? 'Logo removed.' : 'Logo updated.',
      title: 'Saved',
    );
  }

  // ── custom domain ─────────────────────────────────────────────────────────────
  Future<void> _submitDomain() async {
    if (!_entitled || _savingDomain) return;
    final domain = _domain.text.trim().toLowerCase();
    if (domain.isEmpty || !_looksLikeDomain(domain)) {
      AppSnack.warning(context, 'Enter a domain like crm.yourcompany.com.');
      return;
    }
    setState(() => _savingDomain = true);
    try {
      final cfg = await _api.setDomain(domain);
      if (!mounted) return;
      setState(() {
        _cfg = cfg;
        _savingDomain = false;
      });
      AppSnack.success(
        context,
        'Domain added. Publish the DNS record below.',
        title: 'Saved',
      );
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _savingDomain = false);
      _handleWriteError(e, 'custom domain');
    } catch (_) {
      if (!mounted) return;
      setState(() => _savingDomain = false);
      AppSnack.error(context, 'Could not add the domain.');
    }
  }

  Future<void> _verifyDomain() async {
    if (_verifying) return;
    setState(() => _verifying = true);
    try {
      final cfg = await _api.verifyDomain();
      if (!mounted) return;
      setState(() {
        _cfg = cfg;
        _verifying = false;
      });
      final status = cfg.domainStatus;
      if (status == 'active') {
        AppSnack.success(context, 'Your domain is live.', title: 'Verified');
      } else if (status == 'pending_activation') {
        AppSnack.success(
          context,
          'DNS verified. Our team will activate your domain shortly.',
          title: 'Verified',
        );
      } else {
        AppSnack.info(
          context,
          "We couldn't find the DNS record yet. It can take a few minutes to propagate.",
          title: 'Not found yet',
        );
      }
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _verifying = false);
      _handleWriteError(e, 'domain');
    } catch (_) {
      if (!mounted) return;
      setState(() => _verifying = false);
      AppSnack.error(context, 'Could not verify the domain.');
    }
  }

  Future<void> _removeDomain() async {
    if (_removingDomain) return;
    setState(() => _removingDomain = true);
    try {
      final cfg = await _api.removeDomain();
      if (!mounted) return;
      setState(() {
        _cfg = cfg;
        _domain.text = '';
        _removingDomain = false;
      });
      AppSnack.success(context, 'Custom domain removed.', title: 'Removed');
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _removingDomain = false);
      _handleWriteError(e, 'domain');
    } catch (_) {
      if (!mounted) return;
      setState(() => _removingDomain = false);
      AppSnack.error(context, 'Could not remove the domain.');
    }
  }

  /// Enterprise gate: a 403 `plan_upgrade_required` gets an honest upgrade nudge;
  /// anything else a generic failure toast.
  void _handleWriteError(DioException e, String what) {
    final code = e.response?.data is Map
        ? (e.response!.data as Map)['error']?.toString()
        : null;
    if (code == 'plan_upgrade_required') {
      // Reflect the loss of entitlement so the UI locks down.
      setState(() => _cfg = _cfg == null ? _cfg : _copyEntitled(_cfg!, false));
      AppSnack.warning(
        context,
        'White-label is an Enterprise feature. Upgrade your plan to use it.',
        title: 'Upgrade needed',
      );
    } else {
      AppSnack.error(context, 'Could not save the $what.');
    }
  }

  @override
  Widget build(BuildContext context) {
    return _CardShell(
      title: 'Branding',
      subtitle: 'Your brand color, logo, and custom domain.',
      icon: Icons.palette_outlined,
      trailing: _entitled
          ? null
          : const AppChip(
              label: 'Enterprise',
              variant: AppChipVariant.info,
              icon: Icons.workspace_premium_outlined,
              dense: true,
            ),
      child: _body(),
    );
  }

  Widget _body() {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: AppSpacing.xl),
        child: Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2.4),
          ),
        ),
      );
    }
    if (_error != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            _error!,
            style: TextStyle(
              color: context.colors.textSecondary,
              fontSize: 13,
              height: 1.4,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          AppButton(
            label: 'Retry',
            icon: Icons.refresh_rounded,
            variant: AppButtonVariant.secondary,
            keepLabelOnMobile: true,
            onPressed: _load,
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!_entitled) _upgradeBanner(),
        if (!_entitled) const SizedBox(height: AppSpacing.lg),
        _colorSection(),
        const SizedBox(height: AppSpacing.xl),
        Divider(height: 1, color: context.colors.softBorder),
        const SizedBox(height: AppSpacing.xl),
        _logoSection(),
        const SizedBox(height: AppSpacing.xl),
        Divider(height: 1, color: context.colors.softBorder),
        const SizedBox(height: AppSpacing.xl),
        _domainSection(),
      ],
    );
  }

  Widget _upgradeBanner() {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: AppColors.primary.withValues(alpha: colors.isDark ? 0.16 : 0.08),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: AppColors.primary.withValues(alpha: 0.24)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.workspace_premium_outlined,
            size: 18,
            color: AppColors.primary,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              'White-label branding is an Enterprise feature. Upgrade your plan to set a brand '
              'color, custom logo, and your own domain.',
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12.5,
                height: 1.45,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── color section ─────────────────────────────────────────────────────────────
  Widget _colorSection() {
    final colors = context.colors;
    final preview = _previewColor ?? AppColors.primary;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionLabel('Brand color', Icons.format_color_fill_outlined),
        const SizedBox(height: AppSpacing.sm),
        Row(
          children: [
            // Live swatch preview.
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: preview,
                borderRadius: BorderRadius.circular(AppRadius.md),
                border: Border.all(color: colors.border),
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: AppTextField(
                controller: _hex,
                enabled: _entitled && !_savingColor,
                label: 'Hex color',
                hint: '#4B39EF',
                icon: Icons.tag_rounded,
                onChanged: (_) => setState(() {}), // live preview
                inputFormatters: [
                  LengthLimitingTextInputFormatter(7),
                  FilteringTextInputFormatter.allow(RegExp(r'[#0-9a-fA-F]')),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        // Preset swatches.
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: [
            for (final c in _presets)
              _SwatchDot(
                color: Color(c),
                selected: (_previewColor?.toARGB32() ?? 0) == c,
                enabled: _entitled && !_savingColor,
                onTap: () => setState(() => _hex.text = _toHex(Color(c))),
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        Row(
          children: [
            Expanded(
              child: AppButton(
                label: _savingColor ? 'Saving…' : 'Save color',
                icon: Icons.save_outlined,
                loading: _savingColor,
                onPressed: _entitled && !_savingColor
                    ? () => _saveColor(_hex.text)
                    : null,
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            AppButton(
              label: 'Reset',
              icon: Icons.restart_alt_rounded,
              variant: AppButtonVariant.secondary,
              onPressed:
                  _entitled && !_savingColor && (_cfg?.brandColor != null)
                  ? () => _saveColor(null)
                  : null,
            ),
          ],
        ),
      ],
    );
  }

  // ── logo section ──────────────────────────────────────────────────────────────
  Widget _logoSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionLabel('Logo', Icons.image_outlined),
        const SizedBox(height: AppSpacing.sm),
        Text(
          'Shown in the top bar in place of the Anvatrix mark.',
          style: TextStyle(
            color: context.colors.textSecondary,
            fontSize: 12.5,
            height: 1.4,
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        ImageUploadField(
          imageUrl: _cfg?.logoUrl,
          purpose: 'logo',
          size: 84,
          enabled: _entitled,
          placeholderIcon: Icons.business_outlined,
          onChanged: _onLogoChanged,
        ),
      ],
    );
  }

  // ── domain section ────────────────────────────────────────────────────────────
  Widget _domainSection() {
    final colors = context.colors;
    final cfg = _cfg;
    final status = cfg?.domainStatus;
    final hasDomain =
        (cfg?.customDomain ?? '').isNotEmpty &&
        status != null &&
        status != 'none';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: _sectionLabel('Custom domain', Icons.language_rounded),
            ),
            if (hasDomain) _domainStatusChip(status),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          hasDomain
              ? 'Serve the app from your own domain. After you verify DNS, our team activates it.'
              : 'Serve the app from your own domain, e.g. crm.yourcompany.com.',
          style: TextStyle(
            color: colors.textSecondary,
            fontSize: 12.5,
            height: 1.4,
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        if (!hasDomain) ...[
          AppTextField(
            controller: _domain,
            enabled: _entitled && !_savingDomain,
            label: 'Domain',
            hint: 'crm.yourcompany.com',
            icon: Icons.link_rounded,
            keyboardType: TextInputType.url,
          ),
          const SizedBox(height: AppSpacing.md),
          AppButton(
            label: _savingDomain ? 'Adding…' : 'Add domain',
            icon: Icons.add_link_rounded,
            fullWidth: true,
            loading: _savingDomain,
            onPressed: _entitled && !_savingDomain ? _submitDomain : null,
          ),
        ] else ...[
          // The domain being verified/active, with its DNS challenge (if pending).
          AppCopyField(label: 'Your domain', value: cfg!.customDomain!),
          if (cfg.dnsChallenge != null && status != 'active') ...[
            const SizedBox(height: AppSpacing.sm),
            Text(
              'Add this DNS record at your domain registrar to prove ownership:',
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12.5,
                height: 1.4,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            AppCopyField(label: 'Host / Name', value: cfg.dnsChallenge!.host),
            AppCopyField(label: 'Type', value: cfg.dnsChallenge!.type),
            AppCopyField(
              label: 'Value',
              value: cfg.dnsChallenge!.value,
              copiedMessage: 'DNS record value copied.',
            ),
          ],
          const SizedBox(height: AppSpacing.md),
          Row(
            children: [
              if (status != 'active')
                Expanded(
                  child: AppButton(
                    label: _verifying ? 'Verifying…' : 'Verify DNS',
                    icon: Icons.verified_outlined,
                    loading: _verifying,
                    onPressed: _verifying ? null : _verifyDomain,
                  ),
                ),
              if (status != 'active') const SizedBox(width: AppSpacing.sm),
              AppButton(
                label: 'Remove',
                icon: Icons.delete_outline_rounded,
                variant: AppButtonVariant.danger,
                loading: _removingDomain,
                onPressed: _removingDomain ? null : _removeDomain,
              ),
            ],
          ),
        ],
      ],
    );
  }

  AppChip _domainStatusChip(String? status) => switch (status) {
    'active' => const AppChip(
      label: 'Active',
      variant: AppChipVariant.success,
      icon: Icons.check_circle_outline_rounded,
      dense: true,
    ),
    'pending_activation' => const AppChip(
      label: 'Activating',
      variant: AppChipVariant.info,
      icon: Icons.autorenew_rounded,
      dense: true,
    ),
    'pending' => const AppChip(
      label: 'Pending DNS',
      variant: AppChipVariant.warning,
      icon: Icons.pending_outlined,
      dense: true,
    ),
    _ => const AppChip(
      label: 'Not set up',
      variant: AppChipVariant.neutral,
      icon: Icons.remove_circle_outline_rounded,
      dense: true,
    ),
  };

  Widget _sectionLabel(String text, IconData icon) {
    return Row(
      children: [
        Icon(icon, size: 16, color: context.colors.fieldIconIdle),
        const SizedBox(width: AppSpacing.sm),
        Flexible(
          child: Text(
            text,
            style: TextStyle(
              color: context.colors.textPrimary,
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    );
  }

  // ── hex helpers ────────────────────────────────────────────────────────────────
  static WhiteLabelConfig _copyEntitled(WhiteLabelConfig c, bool entitled) =>
      WhiteLabelConfig(
        brandColor: c.brandColor,
        logoUrl: c.logoUrl,
        customDomain: c.customDomain,
        domainStatus: c.domainStatus,
        domainVerifyToken: c.domainVerifyToken,
        plan: c.plan,
        entitled: entitled,
        dnsChallenge: c.dnsChallenge,
      );

  /// Parse `#RRGGBB` (tolerant of a missing `#`) → opaque [Color]; else null.
  static Color? _parseHex(String? hex) {
    if (hex == null) return null;
    var h = hex.trim();
    if (h.startsWith('#')) h = h.substring(1);
    if (h.length != 6) return null;
    final v = int.tryParse(h, radix: 16);
    if (v == null) return null;
    return Color(0xFF000000 | v);
  }

  /// Normalise user input to a canonical `#RRGGBB` (uppercase); null if invalid.
  static String? _normalizeHex(String hex) {
    final c = _parseHex(hex);
    if (c == null) return null;
    return _toHex(c);
  }

  static String _toHex(Color c) =>
      '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

  static bool _looksLikeDomain(String s) =>
      RegExp(r'^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}$').hasMatch(s);
}

/// A tappable preset color swatch (a filled dot with a selected ring).
class _SwatchDot extends StatelessWidget {
  const _SwatchDot({
    required this.color,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final Color color;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Semantics(
      button: true,
      selected: selected,
      label: 'Brand color swatch',
      child: Opacity(
        opacity: enabled ? 1 : 0.5,
        child: GestureDetector(
          onTap: enabled ? onTap : null,
          child: Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              border: Border.all(
                color: selected ? colors.textPrimary : colors.border,
                width: selected ? 2.5 : 1,
              ),
            ),
            child: selected
                ? const Icon(Icons.check_rounded, size: 15, color: Colors.white)
                : null,
          ),
        ),
      ),
    );
  }
}

/// A local copy of the Settings card shell (title row + divider + padded body).
/// Kept in-widget so [BrandingCard] can be dropped onto any settings-family page
/// (or a test harness) without importing the page's private helpers.
class _CardShell extends StatelessWidget {
  const _CardShell({
    required this.title,
    required this.icon,
    required this.child,
    this.subtitle,
    this.trailing,
  });

  final String title;
  final IconData icon;
  final Widget child;
  final String? subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: colors.softBorder),
        boxShadow: colors.isDark ? null : AppShadow.sm,
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.xl,
              AppSpacing.xl,
              AppSpacing.xl,
              AppSpacing.lg,
            ),
            child: Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    border: Border.all(
                      color: AppColors.primary.withValues(alpha: 0.12),
                    ),
                  ),
                  child: Icon(icon, size: 20, color: AppColors.primary),
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0,
                        ),
                      ),
                      if (subtitle != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          subtitle!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.textSecondary,
                            fontSize: 12.5,
                            height: 1.3,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (trailing != null) ...[
                  const SizedBox(width: AppSpacing.sm),
                  trailing!,
                ],
              ],
            ),
          ),
          Divider(height: 1, color: colors.softBorder),
          Padding(padding: const EdgeInsets.all(AppSpacing.xl), child: child),
        ],
      ),
    );
  }
}
