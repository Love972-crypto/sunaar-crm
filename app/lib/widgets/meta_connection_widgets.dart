import 'package:flutter/material.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';

import '../core/hrms_clay.dart';
import '../core/responsive.dart';
import '../core/theme.dart';
import '../services/facebook_connect_api.dart';
import 'app_button.dart';
import 'app_chip.dart';
import 'app_side_sheet.dart';

/// Shared Facebook/Instagram connection identity and readiness surfaces.
///
/// These widgets are intentionally channel-agnostic enough to be reused by the
/// Connect page and the Social Inbox. Paint comes only from the global Clay
/// scope/tokens; no page-local shadow or colour recipes are allowed.
class MetaConnectionIdentity extends StatelessWidget {
  const MetaConnectionIdentity({
    super.key,
    required this.connection,
    this.target = MetaConnectionTarget.facebook,
  });

  final FbConnection connection;
  final MetaConnectionTarget target;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final instagramTarget = target == MetaConnectionTarget.instagram;
    final instagram = connection.instagram;
    final connected = instagramTarget
        ? instagram?.connected == true
        : connection.connected;
    final accessExpired =
        (instagramTarget ? instagram?.status : connection.status)
            ?.trim()
            .toLowerCase() ==
        'token_expired';
    final activeStatus =
        (instagramTarget ? instagram?.status : connection.status)
            ?.trim()
            .toLowerCase() ==
        'active';
    final showStoredIdentity = connected || activeStatus || accessExpired;
    final instagramMethod = instagram?.effectiveConnectionMethod;
    final overallReady = instagramTarget
        ? instagram?.publicClientReady == true
        : connection.publicClientReady;
    final title = instagramTarget
        ? showStoredIdentity && instagram?.username?.trim().isNotEmpty == true
              ? '@${instagram!.username!.trim()}'
              : connected
              ? 'Instagram Professional account'
              : 'Instagram is not connected'
        : showStoredIdentity && connection.pageName?.trim().isNotEmpty == true
        ? connection.pageName!.trim()
        : connected
        ? 'Facebook Page'
        : 'Facebook is not connected';
    final secondary = accessExpired
        ? '${instagramTarget ? 'Instagram' : 'Facebook'} access expired; reconnect required'
        : connected
        ? instagramTarget
              ? instagramMethod == InstagramConnectionMethod.instagramBusiness
                    ? 'Connected with Instagram Business Login'
                    : 'Connected through a managed Facebook Page'
              : 'Managed Facebook Page'
        : instagramTarget
        ? 'Connect a Professional account'
        : 'Connect an account to select a Page';
    final accent = instagramTarget ? AppColors.instagram : AppColors.facebook;

    return HrmsClaySurface(
      padding: EdgeInsets.all(
        context.isCompact ? AppSpacing.md : AppSpacing.lg,
      ),
      tone: connected ? HrmsClayTone.mint : HrmsClayTone.lilac,
      accent: connected ? AppColors.success : accent,
      compact: context.isCompact,
      child: Row(
        children: [
          Container(
            width: context.isCompact ? 42 : 48,
            height: context.isCompact ? 42 : 48,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: context.hrmsClay.semanticSurface(accent, strong: true),
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(
                color: context.hrmsClay.semanticBorder(accent),
              ),
            ),
            child: IconTheme(
              data: IconThemeData(
                color: context.hrmsClay.semanticInk(
                  accent,
                  background: context.hrmsClay.semanticSurface(
                    accent,
                    strong: true,
                  ),
                ),
                size: 24,
              ),
              child: instagramTarget
                  ? const FaIcon(FontAwesomeIcons.instagram)
                  : const Icon(Icons.facebook_rounded),
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: context.sectionTitleSize,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  secondary,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          AppChip(
            label: overallReady
                ? 'Ready'
                : accessExpired
                ? 'Access expired'
                : connected
                ? 'Action needed'
                : 'Not connected',
            variant: overallReady
                ? AppChipVariant.success
                : connected || accessExpired
                ? AppChipVariant.warning
                : AppChipVariant.neutral,
            icon: overallReady
                ? Icons.check_circle_outline_rounded
                : accessExpired
                ? Icons.lock_reset_rounded
                : connected
                ? Icons.warning_amber_rounded
                : Icons.link_off_rounded,
          ),
        ],
      ),
    );
  }
}

/// Shared, mode-aware onboarding choice for Instagram.
///
/// The page-less Instagram Business Login is presented first, while the
/// existing Facebook-Page flow remains independently available. Layout is
/// driven by the allocated page width so split windows switch immediately.
class InstagramConnectionMethodChooser extends StatelessWidget {
  const InstagramConnectionMethodChooser({
    super.key,
    required this.instagramBusinessConfigured,
    required this.facebookPageConfigured,
    required this.onStart,
    this.startingMethod,
  });

  final bool instagramBusinessConfigured;
  final bool facebookPageConfigured;
  final InstagramConnectionMethod? startingMethod;
  final ValueChanged<InstagramConnectionMethod> onStart;

  @override
  Widget build(BuildContext context) {
    final direct = _methodPanel(
      method: InstagramConnectionMethod.instagramBusiness,
      configured: instagramBusinessConfigured,
      icon: Icons.camera_alt_rounded,
      brandIcon: const FaIcon(FontAwesomeIcons.instagram),
      title: 'Instagram Business Login',
      message:
          'Connect an Instagram Professional account directly. A Facebook Page is not required.',
      actionLabel: 'Connect with Instagram',
    );
    final linked = _methodPanel(
      method: InstagramConnectionMethod.facebookPage,
      configured: facebookPageConfigured,
      icon: Icons.link_rounded,
      brandIcon: const FaIcon(FontAwesomeIcons.facebookF),
      title: 'Facebook-linked Instagram',
      message:
          'Keep the existing setup: approve Facebook access, then choose an Instagram Professional account linked to a Page you manage.',
      actionLabel: 'Connect through Facebook',
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= 980) {
          return IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: direct),
                const SizedBox(width: AppSpacing.lg),
                Expanded(child: linked),
              ],
            ),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            direct,
            const SizedBox(height: AppSpacing.lg),
            linked,
          ],
        );
      },
    );
  }

  Widget _methodPanel({
    required InstagramConnectionMethod method,
    required bool configured,
    required IconData icon,
    required Widget brandIcon,
    required String title,
    required String message,
    required String actionLabel,
  }) {
    final starting = startingMethod == method;
    final anotherMethodStarting =
        startingMethod != null && startingMethod != method;
    return KeyedSubtree(
      key: ValueKey('instagram-method-${method.wireValue}'),
      child: MetaActionPanel(
        icon: icon,
        iconWidget: brandIcon,
        title: title,
        message: configured
            ? message
            : '$message Owner setup is required before this method can be used.',
        primary: AppButton(
          label: configured
              ? starting
                    ? 'Opening...'
                    : actionLabel
              : 'Owner setup required',
          icon: configured ? icon : Icons.lock_clock_rounded,
          iconWidget: configured ? brandIcon : null,
          fullWidth: true,
          keepLabelOnMobile: true,
          loading: starting,
          onPressed: !configured || starting || anotherMethodStarting
              ? null
              : () => onStart(method),
        ),
      ),
    );
  }
}

class MetaCapabilityGrid extends StatelessWidget {
  const MetaCapabilityGrid({
    super.key,
    required this.connection,
    this.target = MetaConnectionTarget.facebook,
  });

  final FbConnection connection;
  final MetaConnectionTarget target;

  bool _has(String permission) => connection.permissions.contains(permission);
  bool _subscribed(String field) => connection.subscribedFields.contains(field);
  bool _capability(String name) => connection.capabilities[name] == true;
  bool _task(String task) =>
      connection.pageTasks.contains(task) ||
      connection.pageTasks.contains('PROFILE_PLUS_$task') ||
      connection.pageTasks.contains('MANAGE');

  @override
  Widget build(BuildContext context) {
    final instagram = connection.instagram;
    final instagramTarget = target == MetaConnectionTarget.instagram;
    final instagramMethod = instagram?.effectiveConnectionMethod;
    final directInstagram =
        instagramMethod == InstagramConnectionMethod.instagramBusiness;
    bool igHas(String permission) =>
        instagram?.permissions.contains(permission) == true;
    bool igSubscribed(String field) =>
        instagram?.subscribedFields.contains(field) == true;
    bool igTask(String task) =>
        instagram?.pageTasks.contains(task) == true ||
        instagram?.pageTasks.contains('PROFILE_PLUS_$task') == true ||
        instagram?.pageTasks.contains('MANAGE') == true;
    final directBasicReady =
        directInstagram && igHas('instagram_business_basic');
    final directMessagesReady =
        directBasicReady &&
        igHas('instagram_business_manage_messages') &&
        igSubscribed('messages');
    final directCommentsReady =
        directBasicReady &&
        igHas('instagram_business_manage_comments') &&
        igSubscribed('comments');
    // The Page edge only ever lists Page-valid fields ('messages'); comment,
    // live-comment, mention, and reaction delivery for a Page-linked account
    // is app-level Instagram webhook configuration that no per-page readback
    // can show. Page-linked cards therefore prove scopes + Page activation —
    // mirroring the server reply gates — instead of testing Instagram-object
    // field names that can never appear in the stored list.
    final pageLinkedMessagesReady =
        igHas('instagram_manage_messages') &&
        igSubscribed('messages') &&
        igTask('MESSAGING');
    final pageLinkedCommentsReady =
        igHas('instagram_basic') &&
        igHas('instagram_manage_comments') &&
        igHas('pages_read_engagement') &&
        igHas('pages_show_list') &&
        igSubscribed('messages');
    final facebookItems = <MetaCapabilityData>[
      MetaCapabilityData(
        title: 'Lead Ads',
        icon: const Icon(Icons.person_add_alt_1_rounded),
        ready:
            _capability('leads') &&
            _has('leads_retrieval') &&
            _subscribed('leadgen'),
        detail: 'Lead form submissions',
      ),
      MetaCapabilityData(
        title: 'Messages',
        icon: const Icon(Icons.forum_rounded),
        ready:
            _capability('messages') &&
            _has('pages_messaging') &&
            _subscribed('messages') &&
            _task('MESSAGING'),
        detail: 'Page inbox and replies',
      ),
      MetaCapabilityData(
        title: 'Comments',
        icon: const Icon(Icons.mode_comment_rounded),
        ready:
            _capability('comments') &&
            _has('pages_manage_engagement') &&
            _has('pages_read_user_content') &&
            _subscribed('feed') &&
            _task('MODERATE'),
        detail: 'Comments and replies',
      ),
      MetaCapabilityData(
        title: 'Reactions',
        icon: const Icon(Icons.thumb_up_alt_rounded),
        ready:
            _capability('reactions') &&
            _has('pages_read_engagement') &&
            _subscribed('feed'),
        detail: 'Likes and reactions',
      ),
    ];
    final instagramItems = <MetaCapabilityData>[
      MetaCapabilityData(
        title: 'Direct messages',
        icon: const Icon(Icons.forum_rounded),
        ready: directInstagram ? directMessagesReady : pageLinkedMessagesReady,
        detail: 'Instagram DMs and replies',
      ),
      MetaCapabilityData(
        title: 'Comments',
        icon: const Icon(Icons.mode_comment_rounded),
        ready: directInstagram ? directCommentsReady : pageLinkedCommentsReady,
        detail: directInstagram
            ? 'Instagram post comments'
            : 'Post and live comments',
      ),
      MetaCapabilityData(
        title: 'Mentions',
        icon: const Icon(Icons.alternate_email_rounded),
        ready: directInstagram ? directCommentsReady : pageLinkedCommentsReady,
        detail: directInstagram
            ? 'Mentions delivered with comments'
            : 'Account and story mentions',
      ),
      MetaCapabilityData(
        title: 'Story activity',
        icon: const Icon(Icons.auto_stories_rounded),
        ready: directInstagram ? directMessagesReady : pageLinkedMessagesReady,
        detail: 'Story replies and reactions',
      ),
    ];
    final items = instagramTarget ? instagramItems : facebookItems;

    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth >= 1180
            ? 4
            : constraints.maxWidth >= 720
            ? 3
            : 2;
        const gap = AppSpacing.md;
        final width = (constraints.maxWidth - (columns - 1) * gap) / columns;
        final textScaleExtra =
            (MediaQuery.textScalerOf(context).scale(1) - 1)
                .clamp(0, 0.8)
                .toDouble() *
            70.0;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final item in items)
              SizedBox(
                width: width,
                height: 140.0 + textScaleExtra,
                child: MetaCapabilityCard(data: item),
              ),
          ],
        );
      },
    );
  }
}

@immutable
class MetaCapabilityData {
  const MetaCapabilityData({
    required this.title,
    required this.icon,
    required this.ready,
    required this.detail,
  });

  final String title;
  final Widget icon;
  final bool ready;
  final String detail;
}

class MetaCapabilityCard extends StatelessWidget {
  const MetaCapabilityCard({super.key, required this.data});

  final MetaCapabilityData data;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final accent = data.ready ? AppColors.success : AppColors.warning;
    final iconSurface = context.hrmsClay.semanticSurface(accent, strong: true);
    final status = data.ready ? 'Ready' : 'Action needed';
    return Semantics(
      container: true,
      label: '${data.title}. $status. ${data.detail}',
      excludeSemantics: true,
      child: HrmsClaySurface(
        padding: const EdgeInsets.all(AppSpacing.md),
        accent: accent,
        compact: context.isCompact,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: iconSurface,
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                  ),
                  child: IconTheme(
                    data: IconThemeData(
                      size: 18,
                      color: context.hrmsClay.semanticInk(
                        accent,
                        background: iconSurface,
                      ),
                    ),
                    child: data.icon,
                  ),
                ),
                const Spacer(),
                Icon(
                  data.ready
                      ? Icons.check_circle_rounded
                      : Icons.pending_outlined,
                  semanticLabel: status,
                  size: 18,
                  color: context.hrmsClay.semanticInk(
                    accent,
                    background: context.hrmsClay.semanticSurface(accent),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              data.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textPrimary,
                fontWeight: FontWeight.w800,
                fontSize: 13,
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              data.detail,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 11.5,
                height: 1.25,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class MetaReadinessList extends StatelessWidget {
  const MetaReadinessList({
    super.key,
    required this.connection,
    this.target = MetaConnectionTarget.facebook,
  });

  final FbConnection connection;
  final MetaConnectionTarget target;

  @override
  Widget build(BuildContext context) {
    final instagram = connection.instagram;
    final instagramTarget = target == MetaConnectionTarget.instagram;
    final instagramMethod = instagram?.effectiveConnectionMethod;
    final requiresFacebookPage =
        instagramTarget &&
        (instagram?.requiresFacebookPage == true ||
            instagramMethod == InstagramConnectionMethod.facebookPage);
    final technicalReady = instagramTarget
        ? instagram?.operationsReady == true
        : connection.operationsReady;
    final productionReady = instagramTarget
        ? instagram?.publicClientReady == true
        : connection.publicClientReady;
    final missingPermissions = instagramTarget
        ? instagram?.missingPermissions ?? const <String>[]
        : connection.missingPermissions;
    final missingPageTasks = instagramTarget
        ? instagram?.missingPageTasks ?? const <String>[]
        : connection.missingPageTasks;
    final missingSubscribedFields = instagramTarget
        ? instagram?.missingSubscribedFields ?? const <String>[]
        : connection.missingSubscribedFields;
    final ingestHealth = instagramTarget
        ? instagram?.ingestHealth ?? const MetaIngestHealth.unavailable()
        : connection.ingestHealth;
    final rows = <({String label, bool ready, String detail})>[
      if (!instagramTarget)
        (
          label: 'Facebook account',
          ready: connection.connected,
          detail: connection.connected ? 'Connected' : 'Login required',
        ),
      if (!instagramTarget)
        (
          label: 'Facebook Login for Business',
          ready: connection.businessLoginConfigured,
          detail: connection.businessLoginConfigured
              ? 'Production configuration active'
              : 'Owner setup required',
        ),
      if (instagramTarget)
        (
          label: instagramMethod == InstagramConnectionMethod.instagramBusiness
              ? 'Instagram Business Login'
              : 'Facebook-linked Instagram login',
          ready:
              instagramMethod != null &&
              instagram?.isLoginMethodConfigured(instagramMethod) == true,
          detail:
              instagramMethod != null &&
                  instagram?.isLoginMethodConfigured(instagramMethod) == true
              ? 'Production configuration active'
              : 'Owner setup required',
        ),
      (
        label: 'Secure credential storage',
        ready: connection.encryptionReady,
        detail: connection.encryptionReady
            ? 'Configured'
            : 'Owner setup required',
      ),
      (
        label: 'Required permissions',
        ready:
            missingPermissions.isEmpty &&
            (instagramTarget
                ? instagram?.connected == true
                : connection.connected),
        detail: missingPermissions.isEmpty
            ? 'Granted'
            : '${missingPermissions.length} need approval',
      ),
      if (!instagramTarget || requiresFacebookPage)
        (
          label: instagramTarget
              ? 'Linked Page messaging access'
              : 'Page messaging & moderation access',
          ready:
              missingPageTasks.isEmpty &&
              (instagramTarget
                  ? instagram?.connected == true
                  : connection.connected),
          detail: missingPageTasks.isEmpty
              ? 'Granted'
              : '${missingPageTasks.length} Page tasks missing',
        ),
      (
        label: 'Webhook subscriptions',
        ready:
            missingSubscribedFields.isEmpty &&
            (instagramTarget
                ? instagram?.connected == true
                : connection.connected),
        detail: missingSubscribedFields.isEmpty
            ? 'Subscribed'
            : '${missingSubscribedFields.length} fields missing',
      ),
      if (!instagramTarget && connection.subscriptionHealth != null)
        (
          label: 'Facebook webhook monitoring',
          ready:
              connection.subscriptionHealth!.healthy ||
              connection.subscriptionHealth!.checking,
          detail: _subscriptionHealthDetail(connection.subscriptionHealth!),
        ),
      if (ingestHealth.available)
        (
          label: instagramTarget
              ? 'Instagram inbox processing'
              : 'Facebook lead & inbox processing',
          ready: !ingestHealth.needsAction,
          detail: ingestHealth.needsAction
              ? '${ingestHealth.total.blocked + ingestHealth.total.failed} need attention'
              : ingestHealth.total.pending > 0 ||
                    ingestHealth.total.retrying > 0
              ? '${ingestHealth.total.pending + ingestHealth.total.retrying} processing automatically'
              : 'Queue healthy',
        ),
      (
        label: 'Background processing',
        ready: instagramTarget
            ? instagram?.workersReady == true
            : connection.workersReady,
        detail:
            (instagramTarget
                ? instagram?.workersReady == true
                : connection.workersReady)
            ? 'Automatic workers active'
            : 'Owner setup required',
      ),
      if (instagramTarget)
        (
          label: 'Instagram account',
          ready: instagram?.connected == true,
          detail: instagram?.username?.isNotEmpty == true
              ? '@${instagram!.username}'
              : 'Professional account required',
        ),
      if (instagramTarget &&
          requiresFacebookPage &&
          instagram?.missingPagePermissions.isNotEmpty == true)
        (
          label: 'Linked Page permissions',
          ready: false,
          detail:
              '${instagram!.missingPagePermissions.length} permissions missing',
        ),
      if (instagramTarget && instagram?.subscriptionHealth != null)
        (
          label: 'Instagram webhook monitoring',
          ready:
              instagram!.subscriptionHealth!.healthy ||
              instagram.subscriptionHealth!.checking,
          detail: _subscriptionHealthDetail(instagram.subscriptionHealth!),
        ),
      (
        label: 'Technical connection',
        ready: technicalReady,
        detail: technicalReady ? 'Configured' : 'Connection action required',
      ),
      (
        label: 'Meta App Review & Live mode',
        ready: connection.publicTrafficApproved,
        detail: connection.publicTrafficApproved
            ? 'Owner confirmed'
            : 'Owner confirmation required',
      ),
      (
        label: 'Public client traffic',
        ready: productionReady,
        detail: productionReady ? 'Ready' : 'Blocked until all checks pass',
      ),
    ];

    final colors = context.colors;
    final visibleRows = <Widget>[
      for (final row in rows)
        _MetaReadinessRow(
          label: row.label,
          ready: row.ready,
          detail: row.detail,
        ),
      if (!instagramTarget && connection.historyBackfill != null)
        MetaHistoryImportRow(
          channelLabel: 'Facebook',
          state: connection.historyBackfill!,
        ),
      if (instagramTarget && instagram?.historyBackfill != null)
        MetaHistoryImportRow(
          channelLabel: 'Instagram',
          state: instagram!.historyBackfill!,
        ),
    ];
    return HrmsClaySurface(
      padding: const EdgeInsets.all(AppSpacing.lg),
      tone: HrmsClayTone.porcelain,
      compact: context.isCompact,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Connection readiness',
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: context.sectionTitleSize,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          for (var i = 0; i < visibleRows.length; i++) ...[
            visibleRows[i],
            if (i != visibleRows.length - 1)
              Divider(height: AppSpacing.lg, color: colors.border),
          ],
        ],
      ),
    );
  }

  String _subscriptionHealthDetail(MetaSubscriptionHealth state) {
    if (state.healthy) return 'Verified automatically';
    if (state.checking) return 'Checking provider';
    if (state.status == 'blocked_token' ||
        state.blockerCode == 'token_expired') {
      return 'Reconnect permissions';
    }
    if (state.blockerCode == 'permission_missing') {
      return 'Permission repair needs attention';
    }
    if (state.blockerCode == 'subscriptions_incomplete') {
      return 'Subscription repair retrying';
    }
    return 'Retrying automatically';
  }
}

/// Compact, shared customer-facing history-import row for Facebook/Instagram.
///
/// Only the API's safe summary is interpreted. Raw blocker text is never
/// rendered; known blocker codes map to concise recovery copy.
class MetaHistoryImportRow extends StatelessWidget {
  const MetaHistoryImportRow({
    super.key,
    required this.channelLabel,
    required this.state,
  });

  final String channelLabel;
  final MetaHistoryImportState state;

  @override
  Widget build(BuildContext context) {
    final presentation = _presentation();
    return _MetaReadinessRow(
      label: '$channelLabel conversation history',
      ready: state.status == 'complete',
      detail: presentation.detail,
      icon: presentation.icon,
      accent: presentation.accent,
    );
  }

  ({IconData icon, Color accent, String detail}) _presentation() {
    final queued = state.messagesEnqueued;
    final queuedSuffix = queued > 0
        ? ' · $queued ${queued == 1 ? 'message' : 'messages'} queued'
        : '';

    switch (state.blockerCode) {
      case 'token_expired':
      case 'permission_missing':
        return (
          icon: Icons.lock_reset_rounded,
          accent: AppColors.warning,
          detail: 'Reconnect permissions to continue',
        );
      case 'connection_inactive':
        return (
          icon: Icons.link_off_rounded,
          accent: AppColors.warning,
          detail: 'Reconnect the account to continue',
        );
      case 'provider_transient':
        return (
          icon: Icons.sync_rounded,
          accent: AppColors.primary,
          detail: 'Retrying automatically$queuedSuffix',
        );
      case 'cursor_stalled':
      case 'provider_permanent':
      case 'retry_exhausted':
        return (
          icon: Icons.error_outline_rounded,
          accent: AppColors.error,
          detail: 'Reconnect to retry history import',
        );
    }

    switch (state.status) {
      case 'complete':
        final detail = queued > 0
            ? 'Complete$queuedSuffix'
            : state.messagesSkipped > 0
            ? 'Complete · ${state.messagesSkipped} older ${state.messagesSkipped == 1 ? 'item was' : 'items were'} not imported'
            : 'Complete · No importable earlier messages';
        return (
          icon: Icons.check_circle_rounded,
          accent: AppColors.success,
          detail: detail,
        );
      case 'scheduled':
      case 'running':
        return (
          icon: Icons.sync_rounded,
          accent: AppColors.primary,
          detail: 'Importing in background$queuedSuffix',
        );
      case 'retry':
        return (
          icon: Icons.sync_rounded,
          accent: AppColors.primary,
          detail: 'Retrying automatically$queuedSuffix',
        );
      case 'blocked_token':
      case 'blocked_permission':
        return (
          icon: Icons.lock_reset_rounded,
          accent: AppColors.warning,
          detail: 'Reconnect permissions to continue',
        );
      case 'failed':
        return (
          icon: Icons.error_outline_rounded,
          accent: AppColors.error,
          detail: 'Reconnect to retry history import',
        );
      default:
        return (
          icon: Icons.help_outline_rounded,
          accent: AppColors.warning,
          detail: 'Refresh to check import status',
        );
    }
  }
}

class _MetaReadinessRow extends StatelessWidget {
  const _MetaReadinessRow({
    required this.label,
    required this.ready,
    required this.detail,
    this.icon,
    this.accent,
  });

  final String label;
  final bool ready;
  final String detail;
  final IconData? icon;
  final Color? accent;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Semantics(
      container: true,
      label: '$label. $detail',
      excludeSemantics: true,
      child: Row(
        children: [
          Icon(
            icon ??
                (ready
                    ? Icons.check_circle_rounded
                    : Icons.error_outline_rounded),
            size: 19,
            color: accent ?? (ready ? AppColors.success : AppColors.warning),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Flexible(
            child: Text(
              detail,
              textAlign: TextAlign.right,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Shared primary action surface for Meta onboarding, readiness, and recovery.
///
/// Callers provide the actions/content while this widget owns the common Clay
/// panel, icon plate, typography, and spacing contract.
class MetaActionPanel extends StatelessWidget {
  const MetaActionPanel({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    required this.primary,
    this.secondary,
    this.content,
    this.iconWidget,
  });

  final IconData icon;
  final Widget? iconWidget;
  final String title;
  final String message;
  final Widget primary;
  final Widget? secondary;
  final Widget? content;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      padding: EdgeInsets.all(
        context.isCompact ? AppSpacing.md : AppSpacing.lg,
      ),
      decoration: context.hrmsClay.raisedDecoration(
        tone: HrmsClayTone.porcelain,
        compact: context.isCompact,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: context.hrmsClay.semanticSurface(
                    AppColors.primary,
                    strong: true,
                  ),
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                child: IconTheme(
                  data: IconThemeData(
                    size: 21,
                    color: context.hrmsClay.semanticInk(
                      AppColors.primary,
                      background: context.hrmsClay.semanticSurface(
                        AppColors.primary,
                        strong: true,
                      ),
                    ),
                  ),
                  child: iconWidget ?? Icon(icon),
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: context.sectionTitleSize,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      message,
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 12.5,
                        height: 1.4,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (content != null) ...[
            const SizedBox(height: AppSpacing.lg),
            content!,
          ],
          const SizedBox(height: AppSpacing.lg),
          primary,
          if (secondary != null) ...[
            const SizedBox(height: AppSpacing.sm),
            secondary!,
          ],
        ],
      ),
    );
  }
}

/// Compact in-product guide for the complete Meta connection and test flow.
///
/// It intentionally describes Meta-owned consent/Page/test-lead surfaces
/// honestly and never asks the tenant to paste a token or external identifier.
Future<void> showMetaConnectionGuide(
  BuildContext context, {
  MetaConnectionTarget target = MetaConnectionTarget.facebook,
}) async {
  await showAppFormDialog<void>(
    context,
    child: _MetaConnectionGuide(target: target),
  );
}

class _MetaConnectionGuide extends StatelessWidget {
  const _MetaConnectionGuide({required this.target});

  final MetaConnectionTarget target;

  @override
  Widget build(BuildContext context) {
    final instagram = target == MetaConnectionTarget.instagram;
    final channel = instagram ? 'Instagram' : 'Facebook';
    return Material(
      color: Colors.transparent,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  instagram ? Icons.camera_alt_rounded : Icons.facebook_rounded,
                  color: instagram ? AppColors.instagram : AppColors.facebook,
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    '$channel connection guide',
                    style: TextStyle(
                      color: context.colors.textPrimary,
                      fontSize: context.sectionTitleSize,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Close',
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.lg),
            _MetaGuideStep(
              number: '1',
              title: instagram
                  ? 'Choose how to connect Instagram'
                  : 'Connect and choose the Page',
              body: instagram
                  ? 'Use Instagram Business Login to connect a Professional account without a Facebook Page, or keep the Facebook-linked setup and choose the Professional account attached to a Page you manage. Anvatrix saves only the selected Instagram connection.'
                  : 'Select Connect Facebook, approve the separate Facebook consent, then choose the Page you manage. Anvatrix saves only the Facebook connection.',
            ),
            _MetaGuideStep(
              number: '2',
              title: 'Confirm $channel readiness',
              body: instagram
                  ? 'The selected login method, Instagram permissions, webhook fields, secure storage, and processing must all be ready. Page permissions and tasks apply only to the Facebook-linked method.'
                  : '$channel permissions, Page tasks, webhook fields, secure storage, and processing must all be ready. The other Meta channel is checked on its own page.',
            ),
            _MetaGuideStep(
              number: '3',
              title: instagram
                  ? 'Test Instagram activity'
                  : 'Create a test lead',
              body: instagram
                  ? 'From a different Instagram profile, send a DM, comment, mention, or story reply. Open the Instagram-filtered Social Inbox and verify the activity.'
                  : 'Select Create a test lead to open Meta\'s official testing tool. Choose this Page and a published form; the signed webhook should route the test lead into Leads.',
            ),
            _MetaGuideStep(
              number: '4',
              title: 'Test Social Inbox',
              body:
                  'Send a $channel message or supported public interaction from another profile. Verify it in Social Inbox and use only the reply or reaction action Meta currently allows.',
            ),
            _MetaGuideStep(
              number: '5',
              title: 'Enable real client traffic',
              body:
                  'The owner must deploy the API and web build, verify this channel\'s callback/configuration, and obtain the required Advanced Access, App Review, and Live mode before public traffic is marked ready.',
            ),
            const SizedBox(height: AppSpacing.sm),
            AppButton(
              label: 'Got it',
              fullWidth: true,
              keepLabelOnMobile: true,
              onPressed: () => Navigator.of(context).pop(),
            ),
          ],
        ),
      ),
    );
  }
}

class _MetaGuideStep extends StatelessWidget {
  const _MetaGuideStep({
    required this.number,
    required this.title,
    required this.body,
  });

  final String number;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: AppSpacing.md),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 28,
          height: 28,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: context.hrmsClay.semanticSurface(
              AppColors.facebook,
              strong: true,
            ),
            borderRadius: BorderRadius.circular(AppRadius.pill),
          ),
          child: Text(
            number,
            style: TextStyle(
              color: context.hrmsClay.semanticInk(
                AppColors.facebook,
                background: context.hrmsClay.semanticSurface(
                  AppColors.facebook,
                  strong: true,
                ),
              ),
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.md),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  color: context.colors.textPrimary,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                body,
                style: TextStyle(
                  color: context.colors.textSecondary,
                  fontSize: 12.5,
                  height: 1.4,
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}
