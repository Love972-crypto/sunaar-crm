import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/hrms_clay.dart';
import '../../core/nav_source.dart';
import '../../core/responsive.dart';
import '../../core/router.dart' show crmSurfaceRedirect;
import '../../core/theme.dart';
import '../../state/app_state.dart';
import '../../state/integration_status_controller.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_inline_notice.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/filter_toolbar.dart';
import '../../widgets/integration_card.dart';
import '../../widgets/page_header.dart';
import 'app_shell.dart';

/// The page header block that carries the page-level body gutter
/// (`context.workforceHeaderPadding`). Tests read the inset through this key.
const Key integrationsHeaderKey = ValueKey<String>('integrations-header');

/// Everything under that header — the search toolbar, the access notice and the
/// connector grid — at the SAME gutter (`context.workforceBodyPadding`). The
/// header already spent the body's top pad and the section gap below itself, so
/// this block opens flush.
const Key integrationsBodyKey = ValueKey<String>('integrations-body');

/// The connector hub on `/app/integrations`.
///
/// Page gutter: the shared W4/W5 body contract (`D-401`) —
/// `context.workforceHeaderPadding` for the header block and
/// `context.workforceBodyPadding` for everything under it. Figma Connections
/// Desktop `97:140` / DARK `103:2108`, Tablet `101:924`, Mobile `102:1673` /
/// DARK `103:3183` (LOADING `574:5266`): 28/24 across and down on desktop and
/// tablet at gap 16, 16/16 at gap 12 on a phone.
///
/// Banded by `anvBandFor` (edges 600 / 1024), NOT by `Responsive`. The page used
/// to take its gutter from `context.responsive(mobile: 16, tablet: 24,
/// desktop: 24)`, whose bands are 480 / 900 / 1440, so a 700px tablet and a
/// 1000px half-screen desktop window both got 24 where the frames ask 28, and a
/// 599px window got the tablet's 24 where the phone frame asks 16.
class IntegrationsPage extends StatefulWidget {
  const IntegrationsPage({super.key});

  @override
  State<IntegrationsPage> createState() => _IntegrationsPageState();
}

class _IntegrationsPageState extends State<IntegrationsPage> {
  final _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _refreshStatus());
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _refreshStatus() async {
    await context.read<IntegrationStatusController?>()?.refresh();
  }

  @override
  Widget build(BuildContext context) {
    final status = context.watch<IntegrationStatusController?>();
    final refreshing = status?.loading ?? false;
    final loaded = status?.loaded == true;
    // This hub lists CRM connectors (WhatsApp, Facebook, Instagram, Sheets,
    // Website) beside generic developer/data ones, so it stays reachable for an
    // HR-only admin instead of being gated wholesale (D-008). It hides the cards
    // that WOULD bounce, asking the route guard itself rather than keeping a second
    // list — so the hub and the guard can never drift apart.
    final user = context.watch<AppState>().currentUser;
    final isCrmUser = user?.isCrmUser ?? false;
    final role = user?.role ?? '';
    final cards = _cards(status)
        .where((card) => card.matches(_query))
        .where(
          (card) =>
              card.route == null ||
              crmSurfaceRedirect(
                    path: card.route!,
                    isCrmUser: isCrmUser,
                    role: role,
                  ) ==
                  null,
        )
        .toList(growable: false);

    return AppShell(
      activeNav: 'integrations',
      child: LayoutBuilder(
        builder: (context, constraints) {
          // The page-level gutter the header and the body share (`D-401`).
          final horizontalPadding = context.workforceGutterX;
          final contentWidth = constraints.maxWidth - (horizontalPadding * 2);
          final cols = contentWidth >= 1180
              ? 4
              : contentWidth >= 860
              ? 3
              : contentWidth >= 600
              ? 2
              : 1;
          final textScaleGrowth =
              (MediaQuery.textScalerOf(context).scale(1) - 1)
                  .clamp(0, 0.8)
                  .toDouble();
          final cardExtent = 276.0 + (textScaleGrowth * 120);
          final loadingHeight = constraints.maxHeight.isFinite
              ? (constraints.maxHeight - 190).clamp(260.0, 700.0).toDouble()
              : 360.0;

          return RefreshIndicator(
            onRefresh: _refreshStatus,
            child: SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    key: integrationsHeaderKey,
                    // `D-401` — the shared body: Connections `97:140` /
                    // `101:924` pad 28 across and 24 down at gap 16; the phone
                    // frame `102:1673` pads 16 at gap 12. The header spends the
                    // body's top pad and the section gap below itself.
                    padding: context.workforceHeaderPadding,
                    child: PageHeaderRow(
                      title: Text(
                        'Integration',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.colors.textPrimary,
                          fontSize: context.pageTitleSize,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      actions: [
                        AppButton(
                          label: 'Refresh',
                          icon: Icons.refresh_rounded,
                          variant: AppButtonVariant.secondary,
                          forceIconOnly: context.isCompact,
                          loading: refreshing,
                          onPressed: refreshing ? null : _refreshStatus,
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    key: integrationsBodyKey,
                    padding: context.workforceBodyPadding,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        HrmsClaySurface(
                          padding: const EdgeInsets.all(AppSpacing.md),
                          compact: context.isCompact,
                          child: FilterToolbar(
                            searchController: _searchCtrl,
                            searchHint: 'Search integrations...',
                            onSearchChanged: (value) => setState(
                              () => _query = value.trim().toLowerCase(),
                            ),
                          ),
                        ),
                        SizedBox(height: context.workforceGap),
                        // Approved W5 banner. Gated on the SAME predicate the
                        // card filter uses (`crmSurfaceRedirect` above), so it
                        // never shows to a CRM user or the owner, for whom
                        // nothing is hidden and the copy would be false. It also
                        // explains the otherwise misleading "No integration
                        // found" empty state when a gated user's search matches
                        // only hidden cards.
                        if (!isCrmUser && role != 'super_admin') ...[
                          const AppInlineNotice(
                            title:
                                'Your account has no CRM access, so CRM connectors are '
                                'hidden here.',
                            message:
                                'They are not hidden as a permission message — an admin can '
                                'grant access with the "CRM user" switch on your profile. A '
                                'destination the router refuses is removed; the greyed-out '
                                'cards here are connectors that do not exist yet.',
                          ),
                          SizedBox(height: context.workforceGap),
                        ],
                        if (!loaded)
                          SizedBox(
                            height: loadingHeight,
                            child: const BrandLoadingView(
                              message: 'Checking integration status',
                            ),
                          )
                        else if (cards.isEmpty)
                          const EmptyState(
                            title: 'No integration found',
                            message:
                                'Try WhatsApp, Facebook, Sheets, Webhook, or Data.',
                          )
                        else
                          GridView(
                            shrinkWrap: true,
                            physics: const NeverScrollableScrollPhysics(),
                            gridDelegate:
                                SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: cols,
                                  crossAxisSpacing: AppSpacing.lg,
                                  mainAxisSpacing: AppSpacing.lg,
                                  mainAxisExtent: cardExtent,
                                ),
                            children: [for (final card in cards) _card(card)],
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  List<_IntegrationCardData> _cards(IntegrationStatusController? status) => [
    _IntegrationCardData(
      title: 'WhatsApp',
      category: 'Messaging',
      description:
          'Receive and reply to WhatsApp Business messages from your shared inbox.',
      icon: const FaIcon(FontAwesomeIcons.whatsapp),
      iconColor: AppColors.whatsapp,
      connected: status?.whatsAppConnected == true,
      route: '/app/settings/whatsapp-connect',
    ),
    _IntegrationCardData(
      title: 'Facebook',
      category: 'Lead Ads',
      description:
          'Capture Lead Ads and handle Page messages, comments, replies, and reactions.',
      icon: const FaIcon(FontAwesomeIcons.facebookF),
      iconColor: AppColors.facebook,
      connected: status?.facebookConnected == true,
      needsAction: status?.facebookNeedsAction == true,
      statusUnavailable:
          status?.loaded == true && status?.facebookStatusKnown != true,
      route: '/app/social/facebook-connect',
    ),
    _IntegrationCardData(
      title: 'Instagram',
      category: 'Social',
      description:
          'Connect directly without a Facebook Page for DMs and comments, or keep the existing Page-linked setup.',
      icon: const FaIcon(FontAwesomeIcons.instagram),
      iconColor: AppColors.instagram,
      connected: status?.instagramConnected == true,
      needsAction: status?.instagramNeedsAction == true,
      statusUnavailable:
          status?.loaded == true && status?.instagramStatusKnown != true,
      route: '/app/social/instagram-connect',
    ),
    _IntegrationCardData(
      title: 'Google Sheets',
      category: 'Data',
      description:
          'Sync new sheet rows into Leads automatically — with optional CRM status push-back.',
      icon: SvgPicture.asset(
        'assets/branding/google_sheets.svg',
        width: 24,
        height: 24,
      ),
      iconColor: AppColors.googleSheets,
      connected: status?.googleSheetsConnected == true,
      route: '/app/social/google-sheets-connect',
    ),
    _IntegrationCardData(
      title: 'Website',
      category: 'Web',
      description:
          'Embed a lead-capture form on your site — submissions land in the Leads inbox.',
      icon: const Icon(Icons.language_rounded),
      iconColor: AppColors.accentViolet,
      connected: status?.websiteConnected == true,
      route: '/app/website-forms',
    ),
    _IntegrationCardData(
      title: 'Webhook',
      category: 'Developer',
      description:
          'Receive leads in or send CRM events out — both webhook directions in one place.',
      icon: const Icon(Icons.hub_outlined),
      iconColor: AppColors.accentViolet,
      connected: status?.webhookConnected == true,
      route: '/app/webhooks',
    ),
    const _IntegrationCardData(
      title: 'MySQL',
      category: 'Data',
      description: 'MySQL data synchronization is not available yet.',
      icon: _TextLogo('MySQL'),
      iconColor: AppColors.mysql,
      unavailable: true,
    ),
    const _IntegrationCardData(
      title: 'PostgreSQL',
      category: 'Data',
      description: 'PostgreSQL data synchronization is not available yet.',
      icon: FaIcon(FontAwesomeIcons.postgresql),
      iconColor: AppColors.postgresql,
      unavailable: true,
    ),
  ];

  Widget _card(_IntegrationCardData card) {
    final statusLabel = card.statusUnavailable
        ? 'Status unavailable'
        : card.unavailable
        ? 'Unavailable'
        : card.needsAction
        ? 'Action needed'
        : card.connected
        ? 'Connected'
        : null;
    final statusTone = card.statusUnavailable || card.needsAction
        ? IntegrationStatusTone.warning
        : card.connected
        ? IntegrationStatusTone.positive
        : IntegrationStatusTone.neutral;
    final disabled = card.unavailable || card.route == null;
    final actionReady =
        card.connected &&
        !card.needsAction &&
        !card.statusUnavailable &&
        !disabled;

    return IntegrationCard(
      title: card.title,
      category: card.category,
      description: card.description,
      icon: card.icon,
      iconColor: card.iconColor,
      statusLabel: statusLabel,
      statusTone: statusTone,
      connected: actionReady,
      disabled: disabled,
      actionLabel: card.unavailable
          ? 'Unavailable'
          : card.statusUnavailable
          ? 'Open setup'
          : card.needsAction
          ? 'Review'
          : card.connected
          ? 'Connected'
          : 'Connect',
      // Hub card → push with a validated source so the connect page renders
      // the shared in-body back icon and Back returns to this exact hub (§4.7).
      onPressed: disabled
          ? null
          : () => context.push(withNavSource(card.route!, 'integrations')),
    );
  }
}

class _IntegrationCardData {
  const _IntegrationCardData({
    required this.title,
    required this.category,
    required this.description,
    required this.icon,
    required this.iconColor,
    this.connected = false,
    this.needsAction = false,
    this.statusUnavailable = false,
    this.unavailable = false,
    this.route,
  });

  final String title;
  final String category;
  final String description;
  final Widget icon;
  final Color iconColor;
  final bool connected;
  final bool needsAction;
  final bool statusUnavailable;
  final bool unavailable;
  final String? route;

  bool matches(String query) {
    if (query.isEmpty) return true;
    return '$title $category $description'.toLowerCase().contains(query);
  }
}

class _TextLogo extends StatelessWidget {
  const _TextLogo(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final color = IconTheme.of(context).color ?? AppColors.mysql;
    return SizedBox(
      width: 32,
      height: 18,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.center,
        child: Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.visible,
          style: TextStyle(
            color: color,
            fontSize: 13,
            fontWeight: FontWeight.w900,
            letterSpacing: 0,
            height: 1,
          ),
        ),
      ),
    );
  }
}
