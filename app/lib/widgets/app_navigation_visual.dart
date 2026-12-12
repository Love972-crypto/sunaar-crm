import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';

import '../core/hrms_clay.dart';
import '../core/theme.dart';

/// Canonical icon and hue for one authenticated navigation/page identity.
///
/// Rail, More, page headers, and navigation hubs must resolve visuals from this
/// registry instead of repeating an icon/color pair at each call site.
@immutable
class AppNavVisualSpec {
  const AppNavVisualSpec(this.icon, this.hue, {this.brand});

  final IconData icon;
  final Color hue;
  final String? brand;
}

abstract final class AppNavVisuals {
  static const Map<String, AppNavVisualSpec> all = {
    // Top-level groups.
    'crm': AppNavVisualSpec(Icons.hub_outlined, AppColors.accentBlue),
    'organization': AppNavVisualSpec(
      Icons.corporate_fare_rounded,
      AppColors.accentViolet,
    ),
    'live-tracking': AppNavVisualSpec(
      Icons.radar_rounded,
      AppColors.accentPink,
    ),
    'integration': AppNavVisualSpec(
      Icons.extension_outlined,
      AppColors.secondary,
    ),
    'account': AppNavVisualSpec(Icons.tune_rounded, AppColors.tertiary),

    // CRM.
    'dashboard': AppNavVisualSpec(Icons.dashboard_outlined, AppColors.primary),
    'leads': AppNavVisualSpec(
      Icons.person_search_outlined,
      AppColors.secondary,
    ),
    'pipeline': AppNavVisualSpec(
      Icons.view_kanban_outlined,
      AppColors.accentViolet,
    ),
    'tasks': AppNavVisualSpec(Icons.task_alt_outlined, AppColors.success),
    'calls': AppNavVisualSpec(
      Icons.phone_in_talk_outlined,
      AppColors.accentBlue,
    ),
    'sync-health': AppNavVisualSpec(
      Icons.sync_problem_outlined,
      AppColors.warning,
    ),
    'coaching-queue': AppNavVisualSpec(
      Icons.rate_review_outlined,
      AppColors.accentPink,
    ),
    'call-report': AppNavVisualSpec(
      Icons.assessment_outlined,
      AppColors.tertiary,
    ),
    'source-performance': AppNavVisualSpec(
      Icons.insights_outlined,
      AppColors.accentLime,
    ),
    'crm-reports': AppNavVisualSpec(
      Icons.analytics_outlined,
      AppColors.primary,
    ),
    'social-inbox': AppNavVisualSpec(Icons.forum_rounded, AppColors.primary),
    'crm-settings': AppNavVisualSpec(
      Icons.settings_suggest_outlined,
      AppColors.tertiary,
    ),
    'imports': AppNavVisualSpec(
      Icons.drive_folder_upload_outlined,
      AppColors.tertiary,
    ),
    'import-leads': AppNavVisualSpec(
      Icons.upload_file_outlined,
      AppColors.primary,
    ),
    'import-history': AppNavVisualSpec(
      Icons.manage_history_outlined,
      AppColors.accentBlue,
    ),
    'consent-import': AppNavVisualSpec(
      Icons.verified_user_outlined,
      AppColors.success,
    ),

    // Organization and its branches.
    'org-overview': AppNavVisualSpec(
      Icons.space_dashboard_outlined,
      AppColors.accentViolet,
    ),
    'me': AppNavVisualSpec(Icons.person_outline_rounded, AppColors.primary),
    'team': AppNavVisualSpec(Icons.groups_2_outlined, AppColors.warning),
    'employees': AppNavVisualSpec(Icons.badge_outlined, AppColors.accentBlue),
    'payroll': AppNavVisualSpec(
      Icons.account_balance_wallet_outlined,
      AppColors.success,
    ),
    'hr-config': AppNavVisualSpec(Icons.tune_outlined, AppColors.accentViolet),
    'reports-group': AppNavVisualSpec(
      Icons.summarize_outlined,
      AppColors.accentPink,
    ),
    'attendance': AppNavVisualSpec(
      Icons.punch_clock_outlined,
      AppColors.primary,
    ),
    'leave': AppNavVisualSpec(
      Icons.event_available_outlined,
      AppColors.secondary,
    ),
    'my-payslips': AppNavVisualSpec(
      Icons.receipt_long_outlined,
      AppColors.success,
    ),
    'my-assets': AppNavVisualSpec(Icons.handshake_outlined, AppColors.tertiary),
    'movement-my': AppNavVisualSpec(
      Icons.directions_walk_outlined,
      AppColors.accentBlue,
    ),
    'movement-queue': AppNavVisualSpec(
      Icons.where_to_vote_outlined,
      AppColors.tertiary,
    ),
    'movement-live': AppNavVisualSpec(
      Icons.my_location_rounded,
      AppColors.accentPink,
    ),
    'movement-reports': AppNavVisualSpec(
      Icons.route_outlined,
      AppColors.accentLime,
    ),
    'movement-settings': AppNavVisualSpec(
      Icons.share_location_outlined,
      AppColors.tertiary,
    ),
    'attendance-register': AppNavVisualSpec(
      Icons.grid_on_outlined,
      AppColors.accentBlue,
    ),
    'corrections-queue': AppNavVisualSpec(
      Icons.fact_check_outlined,
      AppColors.tertiary,
    ),
    'leave-queue': AppNavVisualSpec(
      Icons.approval_outlined,
      AppColors.secondary,
    ),
    'leave-balances': AppNavVisualSpec(
      Icons.account_balance_wallet_outlined,
      AppColors.success,
    ),
    'branches': AppNavVisualSpec(
      Icons.apartment_outlined,
      AppColors.accentBlue,
    ),
    'users': AppNavVisualSpec(Icons.person_pin_outlined, AppColors.primary),
    'assets': AppNavVisualSpec(
      Icons.devices_other_outlined,
      AppColors.secondary,
    ),
    'departments': AppNavVisualSpec(
      Icons.account_tree_outlined,
      AppColors.accentViolet,
    ),
    'designations': AppNavVisualSpec(
      Icons.workspace_premium_outlined,
      AppColors.warning,
    ),
    'process-payroll': AppNavVisualSpec(
      Icons.point_of_sale_outlined,
      AppColors.success,
    ),
    'payroll-overview': AppNavVisualSpec(
      Icons.space_dashboard_outlined,
      AppColors.primary,
    ),
    'finalized-payroll': AppNavVisualSpec(
      Icons.inventory_2_outlined,
      AppColors.secondary,
    ),
    'payroll-groups': AppNavVisualSpec(
      Icons.workspaces_outline,
      AppColors.accentBlue,
    ),
    'loan-advance': AppNavVisualSpec(
      Icons.account_balance_outlined,
      AppColors.success,
    ),
    'arrears': AppNavVisualSpec(
      Icons.history_toggle_off_outlined,
      AppColors.warning,
    ),
    'fnf': AppNavVisualSpec(Icons.exit_to_app_outlined, AppColors.error),
    'shifts': AppNavVisualSpec(Icons.schedule_outlined, AppColors.accentBlue),
    'leave-types': AppNavVisualSpec(
      Icons.event_note_outlined,
      AppColors.secondary,
    ),
    'holidays': AppNavVisualSpec(
      Icons.celebration_outlined,
      AppColors.accentPink,
    ),
    'attendance-permissions': AppNavVisualSpec(
      Icons.shield_outlined,
      AppColors.accentViolet,
    ),
    'hr-policy': AppNavVisualSpec(Icons.policy_outlined, AppColors.primary),
    'reports': AppNavVisualSpec(
      Icons.assessment_outlined,
      AppColors.accentPink,
    ),

    // Integration.
    'integrations': AppNavVisualSpec(
      Icons.extension_outlined,
      AppColors.secondary,
    ),
    'connected-whatsapp': AppNavVisualSpec(
      Icons.chat_outlined,
      AppColors.whatsapp,
      brand: 'whatsapp',
    ),
    'whatsapp-connect': AppNavVisualSpec(
      Icons.link_rounded,
      AppColors.whatsapp,
    ),
    'whatsapp-templates': AppNavVisualSpec(
      Icons.description_outlined,
      AppColors.secondary,
    ),
    'whatsapp-broadcasts': AppNavVisualSpec(
      Icons.campaign_outlined,
      AppColors.tertiary,
    ),
    'wa-usage': AppNavVisualSpec(Icons.insights_outlined, AppColors.accentBlue),
    'connected-facebook': AppNavVisualSpec(
      Icons.facebook,
      AppColors.facebook,
      brand: 'facebook',
    ),
    'connected-instagram': AppNavVisualSpec(
      Icons.camera_alt_outlined,
      AppColors.instagram,
      brand: 'instagram',
    ),
    'facebook-connect': AppNavVisualSpec(
      Icons.link_rounded,
      AppColors.facebook,
    ),
    'instagram-connect': AppNavVisualSpec(
      Icons.link_rounded,
      AppColors.instagram,
    ),
    'connected-google-sheets': AppNavVisualSpec(
      Icons.grid_on_rounded,
      AppColors.success,
      brand: 'google-sheets',
    ),
    'google-sheets-connect': AppNavVisualSpec(
      Icons.grid_on_rounded,
      AppColors.success,
      brand: 'google-sheets',
    ),
    'connected-website': AppNavVisualSpec(
      Icons.language_rounded,
      AppColors.accentBlue,
    ),
    'website-forms': AppNavVisualSpec(
      Icons.dynamic_form_outlined,
      AppColors.accentBlue,
    ),
    'connected-webhooks': AppNavVisualSpec(
      Icons.webhook_outlined,
      AppColors.accentViolet,
    ),
    'lead-webhooks': AppNavVisualSpec(
      Icons.webhook_outlined,
      AppColors.accentViolet,
    ),

    // Settings.
    'billing': AppNavVisualSpec(Icons.credit_card_outlined, AppColors.success),
    'usage': AppNavVisualSpec(Icons.data_usage_outlined, AppColors.accentBlue),
    'settings': AppNavVisualSpec(Icons.settings_outlined, AppColors.secondary),
    'security-governance': AppNavVisualSpec(
      Icons.admin_panel_settings_outlined,
      AppColors.accentViolet,
    ),
    'audit-log': AppNavVisualSpec(
      Icons.history_edu_outlined,
      AppColors.primary,
    ),
    'security': AppNavVisualSpec(
      Icons.enhanced_encryption_outlined,
      AppColors.success,
    ),
    'sso': AppNavVisualSpec(Icons.vpn_key_outlined, AppColors.accentBlue),
    'dpdp': AppNavVisualSpec(Icons.privacy_tip_outlined, AppColors.accentPink),
    'data-export': AppNavVisualSpec(Icons.archive_outlined, AppColors.tertiary),

    // CRM Settings child pages. These keep the parent nav selection while
    // sharing one visual with their hub card and destination header.
    'crm-custom-fields': AppNavVisualSpec(
      Icons.dashboard_customize_outlined,
      AppColors.primary,
    ),
    // 22-Aug-2026 — AI agents (BYO-LLM chatbots) under CRM Settings.
    'crm-ai-agents': AppNavVisualSpec(
      Icons.smart_toy_outlined,
      AppColors.secondary,
    ),
    'crm-automations': AppNavVisualSpec(Icons.bolt_outlined, AppColors.warning),
    'crm-bounced-emails': AppNavVisualSpec(
      Icons.mark_email_unread_outlined,
      AppColors.error,
    ),
    'crm-whatsapp-templates': AppNavVisualSpec(
      Icons.description_outlined,
      AppColors.success,
    ),
    'crm-audit-log': AppNavVisualSpec(Icons.history_rounded, AppColors.primary),
    'crm-recording-disclosure': AppNavVisualSpec(
      Icons.record_voice_over_outlined,
      AppColors.warning,
    ),
    'crm-device-sync': AppNavVisualSpec(
      Icons.sim_card_outlined,
      AppColors.secondary,
    ),
  };

  static AppNavVisualSpec? maybeOf(String? id) => id == null ? null : all[id];

  static AppNavVisualSpec resolve(
    String? id, {
    required IconData fallbackIcon,
    required Color fallbackHue,
    String? fallbackBrand,
  }) =>
      maybeOf(id) ??
      AppNavVisualSpec(fallbackIcon, fallbackHue, brand: fallbackBrand);
}

/// Carries both the selected navbar identity and the local page identity.
///
/// A settings child can keep CRM Settings selected while presenting its own
/// card/page icon by supplying a different [pageVisualId].
class AppPageVisualScope extends InheritedWidget {
  const AppPageVisualScope({
    super.key,
    required this.activeNavId,
    required this.pageVisualId,
    required super.child,
  });

  final String activeNavId;
  final String pageVisualId;

  AppNavVisualSpec? get activeNavVisual => AppNavVisuals.maybeOf(activeNavId);
  AppNavVisualSpec? get pageVisual => AppNavVisuals.maybeOf(pageVisualId);

  static AppPageVisualScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppPageVisualScope>();

  @override
  bool updateShouldNotify(covariant AppPageVisualScope oldWidget) =>
      activeNavId != oldWidget.activeNavId ||
      pageVisualId != oldWidget.pageVisualId;
}

Color appNavVisualColor(BuildContext context, AppNavVisualSpec spec) {
  final clay = context.colors.isDark
      ? HrmsClayTokens.dark
      : HrmsClayTokens.light;
  return AppNavColors.iconTint(
    context.colors,
    spec.hue,
    background: clay.porcelain,
  );
}

/// Renders Material and brand glyphs through the same code path as navigation.
class AppNavGlyph extends StatelessWidget {
  const AppNavGlyph({
    super.key,
    required this.spec,
    required this.color,
    this.size = 22,
  });

  final AppNavVisualSpec spec;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    switch (spec.brand) {
      case 'whatsapp':
        return FaIcon(FontAwesomeIcons.whatsapp, size: size - 3, color: color);
      case 'facebook':
        return FaIcon(FontAwesomeIcons.facebook, size: size - 3, color: color);
      case 'instagram':
        return FaIcon(FontAwesomeIcons.instagram, size: size - 3, color: color);
      case 'google-sheets':
        return SvgPicture.asset(
          'assets/branding/google_sheets.svg',
          width: size - 3,
          height: size - 3,
        );
    }
    return Icon(spec.icon, size: size, color: color);
  }
}

/// The shared raised page-identity badge. Its glyph tint is byte-identical to
/// the canonical nav tint; the neutral porcelain fill keeps that tint legible.
class AppNavIconBadge extends StatelessWidget {
  const AppNavIconBadge({
    super.key,
    this.visualId,
    this.fallbackIcon,
    this.fallbackHue,
    this.size = 40,
    this.iconSize = 21,
  });

  final String? visualId;
  final IconData? fallbackIcon;
  final Color? fallbackHue;
  final double size;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final scope = AppPageVisualScope.maybeOf(context);
    final resolvedId = visualId ?? scope?.pageVisualId;
    final spec = AppNavVisuals.resolve(
      resolvedId,
      fallbackIcon: fallbackIcon ?? Icons.circle_outlined,
      fallbackHue: fallbackHue ?? AppColors.primary,
    );
    final color = appNavVisualColor(context, spec);
    final clay = context.colors.isDark
        ? HrmsClayTokens.dark
        : HrmsClayTokens.light;

    return Container(
      key: ValueKey('page-visual-${resolvedId ?? 'fallback'}'),
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: clay.porcelain,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: clay.semanticBorder(spec.hue)),
        boxShadow: clay.accentRaisedShadows(spec.hue, compact: true),
      ),
      child: AppNavGlyph(spec: spec, color: color, size: iconSize),
    );
  }
}

/// Overflow-safe title block used by shared and page-local header rows.
class AppPageVisualTitle extends StatelessWidget {
  const AppPageVisualTitle({
    super.key,
    required this.child,
    this.visualId,
    this.gap = AppSpacing.sm,
  });

  final Widget child;
  final String? visualId;
  final double gap;

  @override
  Widget build(BuildContext context) {
    final scope = AppPageVisualScope.maybeOf(context);
    final resolvedId = visualId ?? scope?.pageVisualId;
    if (AppNavVisuals.maybeOf(resolvedId) == null) return child;
    return Row(
      children: [
        AppNavIconBadge(visualId: resolvedId),
        SizedBox(width: gap),
        Expanded(child: child),
      ],
    );
  }
}
