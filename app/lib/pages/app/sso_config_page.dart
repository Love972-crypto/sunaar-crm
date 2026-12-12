import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../services/sso_api.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_copy_field.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_text_field.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/form_section.dart';
import '../../widgets/page_header.dart';
import '../../widgets/settings_list.dart';
import 'app_shell.dart';

/// The page header block that carries the page-level body gutter
/// (`context.workforceHeaderPadding`). Tests read the inset through this key.
const Key ssoConfigHeaderKey = ValueKey<String>('sso-config-header');

/// Everything under that header — the status card, the SP card, the IdP form and
/// the save action — at the SAME gutter (`context.workforceBodyPadding`). The
/// header already spent the body's top pad and the section gap below itself, so
/// this block opens flush.
const Key ssoConfigBodyKey = ValueKey<String>('sso-config-body');

/// The gap BETWEEN the body's stacked sections. It is `context.workforceGap`
/// (16 wide / 12 mobile) — the `Content` node's own `itemSpacing`.
///
/// Keyed and indexed because converting the two gutters also moved this value:
/// it used to be a flat 16 everywhere and now tightens to 12 on a phone. That is
/// a real rendered change, so it is asserted at every width rather than left
/// unpinned. Index 1 exists only while the SP card is mounted; the indices keep
/// the sibling keys unique either way.
Key ssoConfigSectionGapKey(int index) =>
    ValueKey<String>('sso-config-section-gap-$index');

/// Day 181 — admin SAML SSO config (Settings → Security → SSO). Shows the SP URLs to paste into the IdP
/// (Google/Okta/Azure) + the IdP details we need (entity ID, SSO URL, X.509 cert) + JIT options.
///
/// Page gutter: the shared W4/W5 body contract (`D-401`) —
/// `context.workforceHeaderPadding` on the header block and
/// `context.workforceBodyPadding` on the scrolling body, so the page title and
/// the cards below it sit on ONE inset: 28 across / 24 down at gap 16 from 600px
/// up, 16 across / 16 down at gap 12 on a phone. Figma SAML single sign-on
/// Desktop `509:3035` / DARK `509:3246`.
///
/// There is no tablet or mobile frame for this screen. The 600–1023 band takes
/// the desktop number the contract already bands that way, and the phone row is
/// the house convention (16) that every other adopted screen uses — the app does
/// render this route on a phone inside the nav shell, so the band cannot be
/// skipped and the number is not invented here.
///
/// Banded by `anvBandFor` (edges 600 / 1024), NOT by `Responsive` (edge 900).
/// The header used to take the app-wide header inset and the body a two-way
/// compact switch, both of which turn over at 900: a 700px tablet window got a
/// phone's inset where the contract asks 28, and a 1000px half-screen desktop
/// window got 24 — also short of 28. Only the 599 → 600 edge moves the number
/// now.
class SsoConfigPage extends StatefulWidget {
  const SsoConfigPage({super.key, this.api});

  final SsoApi? api;

  @override
  State<SsoConfigPage> createState() => _SsoConfigPageState();
}

class _SsoConfigPageState extends State<SsoConfigPage> {
  SsoApi get _api => widget.api ?? context.read<SsoApi>();

  final _entityId = TextEditingController();
  final _ssoUrl = TextEditingController();
  final _cert = TextEditingController();
  final _domains = TextEditingController(); // comma-separated
  bool _enabled = false;
  bool _jitCreate = true;
  String _defaultRole = 'user';
  List<String> _roles = const ['manager', 'user'];
  SsoSpUrls? _sp;
  bool _loading = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _entityId.dispose();
    _ssoUrl.dispose();
    _cert.dispose();
    _domains.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await _api.getConfig();
      if (!mounted) return;
      setState(() {
        final c = r.config;
        _enabled = c?.enabled ?? false;
        _entityId.text = c?.idpEntityId ?? '';
        _ssoUrl.text = c?.idpSsoUrl ?? '';
        _cert.text = c?.idpX509Cert ?? '';
        _domains.text = (c?.allowedDomains ?? const []).join(', ');
        _jitCreate = c?.jitCreate ?? true;
        _defaultRole = c?.defaultRole ?? 'user';
        if (r.roles.isNotEmpty) {
          _roles = r.roles;
        }
        // Never feed the dropdown a value not in its items (avoids a DropdownButton assert).
        if (!_roles.contains(_defaultRole)) {
          _defaultRole = _roles.isNotEmpty ? _roles.last : 'user';
        }
        _sp = r.sp;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load SSO settings. Please try again.';
      });
    }
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      final domains = _domains.text
          .split(',')
          .map((e) => e.trim().toLowerCase())
          .where((e) => e.isNotEmpty)
          .toList();
      await _api.updateConfig({
        'enabled': _enabled,
        'idp_entity_id': _entityId.text.trim().isEmpty
            ? null
            : _entityId.text.trim(),
        'idp_sso_url': _ssoUrl.text.trim().isEmpty ? null : _ssoUrl.text.trim(),
        'idp_x509_cert': _cert.text.trim().isEmpty ? null : _cert.text.trim(),
        'default_role': _defaultRole,
        'jit_create': _jitCreate,
        'allowed_domains': domains,
      });
      if (!mounted) return;
      setState(() => _saving = false);
      AppSnack.success(context, 'SSO settings saved.', title: 'Saved');
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      final code = e.response?.data is Map
          ? (e.response!.data as Map)['error']?.toString()
          : null;
      if (code == 'incomplete_config') {
        AppSnack.error(
          context,
          'To enable SSO, fill the IdP entity ID, SSO URL, and X.509 certificate first.',
        );
      } else {
        AppSnack.error(context, 'Could not save SSO settings.');
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      AppSnack.error(context, 'Could not save SSO settings.');
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'sso',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            key: ssoConfigHeaderKey,
            padding: context.workforceHeaderPadding,
            child: PageHeaderRow(
              title: _titleBlock(),
              actions: [
                AppButton(
                  label: 'Reload',
                  icon: Icons.refresh_rounded,
                  variant: AppButtonVariant.secondary,
                  forceIconOnly: context.isCompact,
                  // Also parked while a save is in flight — a mid-save reload
                  // would clobber the form with pre-save server state.
                  onPressed: (_loading || _saving) ? null : _load,
                ),
              ],
            ),
          ),
          Expanded(child: _body()),
        ],
      ),
    );
  }

  Widget _titleBlock() => Text(
    'Single sign-on',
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
    // Settings-family layout: a centered ~760px column on wide screens (mirrors
    // /app/settings), full-width on a phone.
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
              key: ssoConfigBodyKey,
              padding: context.workforceBodyPadding,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _statusCard(),
                  SizedBox(
                    key: ssoConfigSectionGapKey(0),
                    height: context.workforceGap,
                  ),
                  if (_sp != null) ...[
                    _spCard(),
                    SizedBox(
                      key: ssoConfigSectionGapKey(1),
                      height: context.workforceGap,
                    ),
                  ],
                  _idpCard(),
                  SizedBox(
                    key: ssoConfigSectionGapKey(2),
                    height: context.workforceGap,
                  ),
                  AppButton(
                    label: _saving ? 'Saving…' : 'Save SSO settings',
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

  /// Connect-page status card: ONE honest glance — is SSO on,
  /// configured-but-off, or not set up yet — before any form fields.
  Widget _statusCard() {
    final configured =
        _entityId.text.trim().isNotEmpty &&
        _ssoUrl.text.trim().isNotEmpty &&
        _cert.text.trim().isNotEmpty;
    final (chipLabel, chipVariant, chipIcon, line) = _enabled && configured
        ? (
            'Enabled',
            AppChipVariant.success,
            Icons.check_circle_rounded,
            // "can sign in" — SAML adds an IdP path; password login for the
            // workspace stays available, so the copy must not imply
            // IdP-exclusive sign-in.
            'Your team can sign in through your identity provider.',
          )
        : configured
        ? (
            'Configured — off',
            AppChipVariant.neutral,
            Icons.pause_circle_outline_rounded,
            'Details saved. Turn on "Enable SSO" below and save to go live.',
          )
        : (
            'Setup needed',
            AppChipVariant.warning,
            Icons.build_circle_outlined,
            'Paste the SP URLs into your IdP, then copy its details back here.',
          );
    return FormSection(
      icon: Icons.key_rounded,
      title: 'SAML single sign-on',
      subtitle: line,
      trailing: AppChip(label: chipLabel, variant: chipVariant, icon: chipIcon),
      children: const [],
    );
  }

  Widget _spCard() {
    return FormSection(
      icon: Icons.upload_rounded,
      title: 'Step 1 — give these to your IdP',
      subtitle:
          'Create a SAML app in Google Workspace, Okta, or Azure and paste these into it.',
      children: [
        AppCopyField(label: 'ACS / Reply URL', value: _sp!.acsUrl),
        AppCopyField(label: 'Entity ID / Audience', value: _sp!.entityId),
        AppCopyField(label: 'Metadata URL', value: _sp!.metadataUrl),
      ],
    );
  }

  Widget _idpCard() {
    return FormSection(
      icon: Icons.edit_note_rounded,
      title: 'Step 2 — your IdP details',
      subtitle: 'Copied back from the SAML app in your IdP.',
      children: [
        SettingsListSwitchRow(
          value: _enabled,
          icon: Icons.lock_person_outlined,
          title: 'Enable SSO',
          subtitle: 'Let this workspace sign in through your IdP.',
          enabled: true,
          onChanged: (v) => setState(() => _enabled = v),
        ),
        const SizedBox(height: AppSpacing.md),
        AppTextField(
          controller: _entityId,
          label: 'IdP Entity ID (Issuer)',
          hint: 'https://accounts.google.com/o/saml2?idpid=…',
          icon: Icons.badge_outlined,
        ),
        const SizedBox(height: AppSpacing.md),
        AppTextField(
          controller: _ssoUrl,
          label: 'IdP SSO URL',
          hint: 'https://…/saml2/idp/sso',
          icon: Icons.link_rounded,
        ),
        const SizedBox(height: AppSpacing.md),
        AppTextField(
          controller: _cert,
          label: 'IdP X.509 certificate (PEM)',
          hint: '-----BEGIN CERTIFICATE-----\n…',
          icon: Icons.verified_user_outlined,
          maxLines: 5,
          alignLabelWithHint: true,
        ),
        const SizedBox(height: AppSpacing.md),
        AppSearchableSelect<String>(
          value: _defaultRole,
          label: 'Default role for new users',
          icon: Icons.person_outline_rounded,
          items: [for (final r in _roles) AppSearchableItem(r, _roleLabel(r))],
          onChanged: (v) => setState(() => _defaultRole = v ?? 'user'),
        ),
        const SizedBox(height: AppSpacing.md),
        SettingsListSwitchRow(
          value: _jitCreate,
          icon: Icons.person_add_alt_outlined,
          title: 'Auto-create users (JIT)',
          // The admin caveat lives HERE, on the control it describes — §8.2a
          // forbids a persistent guidance line under an unrelated field.
          subtitle:
              'Create a new user on first SSO login (never admins/super-admins — grant those manually). Off = only pre-invited users.',
          enabled: true,
          onChanged: (v) => setState(() => _jitCreate = v),
        ),
        const SizedBox(height: AppSpacing.md),
        AppTextField(
          controller: _domains,
          label: 'Allowed email domains (optional)',
          // §8.2a — guidance lives in the hint, never a persistent helper line.
          hint:
              'Comma-separated — only these domains may sign in (e.g. acme.com, acme.in)',
          icon: Icons.alternate_email_rounded,
        ),
      ],
    );
  }

  String _roleLabel(String r) => switch (r) {
    'manager' => 'Manager',
    _ => '${r[0].toUpperCase()}${r.substring(1)}',
  };
}
