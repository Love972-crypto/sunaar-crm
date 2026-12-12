import 'package:flutter/material.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';

import '../core/date_format.dart';
import '../core/hrms_clay.dart';
import '../core/responsive.dart';
import '../core/theme.dart';
import '../services/social_inbox_api.dart';
import 'app_chip.dart';

/// Compact Social Inbox thread card: identity and the latest activity in two
/// tight rows, plus a third row only when the thread actually has a linked
/// lead or quick actions. The platform mark is the official brand glyph as a
/// screen-reader-labelled badge on the avatar corner (never a text chip), so
/// the card carries no dead vertical space.
class SocialThreadCard extends StatelessWidget {
  const SocialThreadCard({
    super.key,
    required this.thread,
    required this.onTap,
    this.onReply,
    this.onOpenLead,
    this.onLinkLead,
    this.onReact,
    this.reactionTooltip,
    this.reacting = false,
  });

  final SocialThread thread;
  final VoidCallback onTap;
  final VoidCallback? onReply;
  final VoidCallback? onOpenLead;
  final VoidCallback? onLinkLead;
  final VoidCallback? onReact;
  final String? reactionTooltip;
  final bool reacting;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final unread = thread.unreadCount > 0;
    final username = thread.username?.trim();
    final handle = username?.isNotEmpty == true ? '@$username' : null;
    // The @handle subline renders only when the title is a REAL display name:
    // identityLabel falling back to '@username', or Meta reporting a display
    // name equal to the bare username, must never paint the identity twice —
    // so compare against the bare username as well as the prefixed handle.
    final showHandle =
        handle != null &&
        thread.identityLabel != handle &&
        thread.identityLabel != username;
    final hasActions =
        onOpenLead != null ||
        onLinkLead != null ||
        onReply != null ||
        onReact != null;
    final hasFooter = thread.linkedLeadLabel != null || hasActions;
    return Semantics(
      button: true,
      label: 'Open ${thread.identityLabel} conversation',
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          child: HrmsClaySurface(
            compact: context.isCompact,
            accent: unread ? AppColors.primary : null,
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                _SocialAvatar(thread: thread),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              thread.identityLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: colors.textPrimary,
                                fontSize: 13.5,
                                fontWeight: unread
                                    ? FontWeight.w800
                                    : FontWeight.w700,
                              ),
                            ),
                          ),
                          const SizedBox(width: AppSpacing.sm),
                          Text(
                            _threadTimestamp(thread.lastMessageAt),
                            maxLines: 1,
                            style: TextStyle(
                              color: colors.textSecondary,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (unread) ...[
                            const SizedBox(width: AppSpacing.sm),
                            _UnreadCountPill(count: thread.unreadCount),
                          ],
                          const SizedBox(width: AppSpacing.xs),
                          Icon(
                            Icons.chevron_right_rounded,
                            color: colors.textSecondary,
                            size: 20,
                          ),
                        ],
                      ),
                      if (showHandle) ...[
                        const SizedBox(height: 2),
                        Text(
                          handle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.textSecondary,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                      const SizedBox(height: AppSpacing.xs),
                      Row(
                        children: [
                          AppChip(
                            label: _kindLabel(thread.visibleActivityType),
                            variant: AppChipVariant.neutral,
                            icon: _kindIcon(thread.visibleActivityType),
                            dense: true,
                          ),
                          const SizedBox(width: AppSpacing.xs + 2),
                          Expanded(
                            child: Text(
                              thread.lastMessagePreview?.trim().isNotEmpty ==
                                      true
                                  ? thread.lastMessagePreview!.trim()
                                  : 'No text preview',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: colors.textSecondary,
                                fontSize: 12.5,
                                height: 1.3,
                                fontWeight: unread
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (hasFooter) ...[
                        const SizedBox(height: AppSpacing.xs),
                        Row(
                          children: [
                            // Expanded + Align (not Flexible + Spacer) so the
                            // chip owns ALL leftover width and can ellipsize;
                            // a flex split can starve it below its icon width
                            // and overflow at 320.
                            if (thread.linkedLeadLabel != null)
                              Expanded(
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: AppChip(
                                    label: thread.linkedLeadLabel!,
                                    variant: AppChipVariant.success,
                                    icon: Icons.person_outline_rounded,
                                  ),
                                ),
                              )
                            else
                              const Spacer(),
                            if (onOpenLead != null)
                              _SocialCardAction(
                                tooltip: 'Open CRM lead',
                                icon: Icons.person_search_rounded,
                                onPressed: onOpenLead,
                              ),
                            if (onLinkLead != null)
                              _SocialCardAction(
                                tooltip: 'Link existing CRM lead',
                                icon: Icons.person_add_alt_1_rounded,
                                onPressed: onLinkLead,
                              ),
                            if (onReply != null)
                              _SocialCardAction(
                                tooltip: 'Reply',
                                icon: Icons.reply_rounded,
                                onPressed: onReply,
                              ),
                            if (onReact != null)
                              _SocialCardAction(
                                tooltip: reactionTooltip ?? 'React',
                                icon: Icons.thumb_up_alt_outlined,
                                onPressed: reacting ? null : onReact,
                                busy: reacting,
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Today's activity shows only the time; older activity shows only the date
/// (`dd-MMM-yyyy`) so the card's trailing timestamp stays one short token.
String _threadTimestamp(DateTime lastMessageAt) {
  final local = lastMessageAt.toLocal();
  return DateUtils.isSameDay(local, DateTime.now())
      ? formatTime(local)
      : formatDate(local);
}

/// Quiet 20px icon quick action with a full 44x44 tap target and the exact
/// tooltip/semantics contract of the previous card buttons.
class _SocialCardAction extends StatelessWidget {
  const _SocialCardAction({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.busy = false,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 44, height: 44),
      iconSize: 20,
      color: context.colors.textSecondary,
      icon: busy
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Icon(icon),
    );
  }
}

/// Compact unread-count pill (primary fill) with an explicit `N unread`
/// screen-reader label, replacing the wider text chip.
class _UnreadCountPill extends StatelessWidget {
  const _UnreadCountPill({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: '$count unread',
      child: ExcludeSemantics(
        child: Container(
          constraints: const BoxConstraints(minWidth: 20),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: AppColors.primary,
            borderRadius: BorderRadius.circular(AppRadius.pill),
          ),
          child: Text(
            count > 99 ? '99+' : '$count',
            style: const TextStyle(
              color: AppColors.onPrimary,
              fontSize: 10.5,
              fontWeight: FontWeight.w800,
              height: 1.2,
            ),
          ),
        ),
      ),
    );
  }
}

class _SocialAvatar extends StatelessWidget {
  const _SocialAvatar({required this.thread});

  final SocialThread thread;

  @override
  Widget build(BuildContext context) {
    final image = thread.avatarUrl?.trim();
    final surface = context.hrmsClay.semanticSurface(
      AppColors.primary,
      strong: true,
    );
    final avatar = Container(
      width: 44,
      height: 44,
      clipBehavior: Clip.antiAlias,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(
          color: context.hrmsClay.semanticBorder(AppColors.primary),
        ),
      ),
      child: image?.isNotEmpty == true
          ? Image.network(
              image!,
              width: 44,
              height: 44,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => _initial(context),
            )
          : _initial(context),
    );
    // 48px stage: the 44px avatar keeps its size while the platform badge
    // overlaps its bottom-right corner without any unclipped overflow.
    return SizedBox(
      width: 48,
      height: 48,
      child: Stack(
        children: [
          avatar,
          Positioned(
            right: 0,
            bottom: 0,
            child: _SocialBrandBadge(platform: thread.platform),
          ),
        ],
      ),
    );
  }

  Widget _initial(BuildContext context) => Text(
    thread.identityLabel.characters.first.toUpperCase(),
    style: TextStyle(
      color: context.hrmsClay.semanticInk(
        AppColors.primary,
        background: context.hrmsClay.semanticSurface(
          AppColors.primary,
          strong: true,
        ),
      ),
      fontWeight: FontWeight.w800,
      fontSize: 16,
    ),
  );
}

/// Official platform brand glyph on its centralized brand hue, ringed by the
/// card surface so it reads as a badge. Screen-reader labelled with the
/// platform name so removing the old text chip loses no accessibility.
class _SocialBrandBadge extends StatelessWidget {
  const _SocialBrandBadge({required this.platform});

  final String platform;

  @override
  Widget build(BuildContext context) {
    final instagram = platform == 'instagram';
    final ring = context.isHrmsClay
        ? context.hrmsClay.porcelain
        : context.colors.surface;
    return Semantics(
      label: instagram ? 'Instagram' : 'Facebook',
      child: Container(
        width: 20,
        height: 20,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: instagram ? AppColors.instagram : AppColors.facebook,
          shape: BoxShape.circle,
          border: Border.all(color: ring, width: 2),
        ),
        child: instagram
            ? const FaIcon(
                FontAwesomeIcons.instagram,
                size: 10,
                color: AppColors.onPrimary,
              )
            : const Icon(
                Icons.facebook_rounded,
                size: 12,
                color: AppColors.onPrimary,
              ),
      ),
    );
  }
}

/// Centered muted day pill rendered between conversation messages whenever the
/// calendar day changes (`Today`, `Yesterday`, else `dd-MMM-yyyy`).
class SocialDaySeparator extends StatelessWidget {
  const SocialDaySeparator({super.key, required this.date, this.referenceTime});

  final DateTime date;
  final DateTime? referenceTime;

  static String label(DateTime date, {DateTime? referenceTime}) {
    final local = date.toLocal();
    final now = (referenceTime ?? DateTime.now()).toLocal();
    if (DateUtils.isSameDay(local, now)) return 'Today';
    if (DateUtils.isSameDay(local, DateUtils.addDaysToDate(now, -1))) {
      return 'Yesterday';
    }
    return formatDate(local);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final clay = context.isHrmsClay ? context.hrmsClay : null;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.xs,
          ),
          decoration: BoxDecoration(
            color: clay?.lilac ?? colors.surfaceMuted,
            borderRadius: BorderRadius.circular(AppRadius.pill),
            border: Border.all(color: clay?.border ?? colors.border),
          ),
          child: Text(
            label(date, referenceTime: referenceTime),
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}

class SocialMessageBubble extends StatelessWidget {
  const SocialMessageBubble({
    super.key,
    required this.message,
    this.referenceTime,
    this.onSelectReplyTarget,
    this.replyTargetSelected = false,
    this.replyTargetTooltip,
    this.onSelectReactionTarget,
    this.reactionTargetSelected = false,
    this.reactionTargetTooltip,
  });

  final SocialMessage message;
  final DateTime? referenceTime;
  final VoidCallback? onSelectReplyTarget;
  final bool replyTargetSelected;
  final String? replyTargetTooltip;
  final VoidCallback? onSelectReactionTarget;
  final bool reactionTargetSelected;
  final String? reactionTargetTooltip;

  /// Desktop cap for one bubble; narrower surfaces cap at 78% of the
  /// available conversation width instead.
  static const double _maxBubbleWidth = 560;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final clay = context.hrmsClay;
    final outbound = message.outbound;
    final accent = outbound ? AppColors.primary : null;
    final background = accent == null
        ? clay.porcelain
        : clay.semanticSurface(accent, strong: true);
    final foreground = accent == null
        ? colors.textPrimary
        : clay.semanticInk(accent, background: background);
    final body = message.isDeleted
        ? 'Message deleted'
        : message.body?.trim().isNotEmpty == true
        ? message.body!.trim()
        : message.media.isNotEmpty
        ? _mediaSummary(message.media)
        : message.messageType == 'media'
        ? 'Media attachment unavailable'
        : _kindLabel(message.messageType);
    final direction = outbound ? 'Sent' : 'Received';
    final delivery = outbound ? ', ${message.deliveryStatus}' : '';
    final edited = message.isEdited ? ', edited' : '';
    final timestamp = _messageTimestamp(
      message.occurredAt,
      referenceTime: referenceTime,
    );
    final hasTargetActions =
        onSelectReplyTarget != null || onSelectReactionTarget != null;
    final selectedTarget = replyTargetSelected || reactionTargetSelected;

    final bubble = Container(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        10,
        AppSpacing.md,
        AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: background,
        // Radius 16 with the corner nearest the sender tightened to 6.
        borderRadius: BorderRadius.only(
          topLeft: const Radius.circular(AppRadius.lg),
          topRight: const Radius.circular(AppRadius.lg),
          bottomLeft: Radius.circular(outbound ? AppRadius.lg : 6),
          bottomRight: Radius.circular(outbound ? 6 : AppRadius.lg),
        ),
        border: Border.all(
          color: selectedTarget
              ? AppColors.primary
              : accent == null
              ? clay.border
              : clay.semanticBorder(accent),
        ),
        // The selection ring thickens via a zero-blur spread shadow instead of
        // a wider border so selecting a target never shifts layout (§14.2).
        boxShadow: selectedTarget
            ? const [
                BoxShadow(
                  color: AppColors.primary,
                  blurRadius: 0,
                  spreadRadius: 0.6,
                ),
              ]
            : null,
      ),
      child: ExcludeSemantics(
        child: IntrinsicWidth(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                body,
                style: TextStyle(
                  color: message.isDeleted ? colors.textSecondary : foreground,
                  fontSize: 14.5,
                  height: 1.35,
                  fontStyle: message.isDeleted ? FontStyle.italic : null,
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                '$timestamp${message.isEdited ? ' · Edited' : ''}${outbound ? ' · ${message.deliveryStatus}' : ''}${message.isAiReply ? ' · AI' : ''}',
                textAlign: TextAlign.end,
                style: TextStyle(
                  color: outbound
                      ? foreground.withValues(alpha: 0.75)
                      : colors.textSecondary,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );

    return Semantics(
      container: true,
      label: '$direction message: $body$edited, $timestamp$delivery',
      explicitChildNodes: hasTargetActions,
      child: Padding(
        padding: const EdgeInsets.only(bottom: AppSpacing.sm),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final available = constraints.maxWidth.isFinite
                ? constraints.maxWidth
                : MediaQuery.sizeOf(context).width;
            final cap = (available * 0.78).clamp(0.0, _maxBubbleWidth);
            final constrained = ConstrainedBox(
              constraints: BoxConstraints(maxWidth: cap),
              child: bubble,
            );
            return Align(
              alignment: outbound
                  ? Alignment.centerRight
                  : Alignment.centerLeft,
              child: hasTargetActions
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Flexible(child: constrained),
                        const SizedBox(width: 2),
                        if (onSelectReplyTarget != null)
                          _SocialMessageTargetAction(
                            tooltip:
                                replyTargetTooltip ?? 'Use as reply target',
                            messageBody: body,
                            icon: Icons.reply_rounded,
                            selected: replyTargetSelected,
                            onPressed: onSelectReplyTarget!,
                          ),
                        if (onSelectReactionTarget != null)
                          _SocialMessageTargetAction(
                            tooltip:
                                reactionTargetTooltip ??
                                'Use as reaction target',
                            messageBody: body,
                            icon: Icons.thumb_up_alt_outlined,
                            selected: reactionTargetSelected,
                            onPressed: onSelectReactionTarget!,
                          ),
                      ],
                    )
                  : constrained,
            );
          },
        ),
      ),
    );
  }
}

/// Always-visible reply/react target control at the bubble's outer trailing
/// edge: a quiet 20px glyph resting at 70% muted ink that becomes a 28px
/// primary-filled circle when selected, inside a guaranteed 44x44 tap target.
/// Tooltip and screen-reader label formats are locked by tests.
class _SocialMessageTargetAction extends StatelessWidget {
  const _SocialMessageTargetAction({
    required this.tooltip,
    required this.messageBody,
    required this.icon,
    required this.selected,
    required this.onPressed,
  });

  final String tooltip;
  final String messageBody;
  final IconData icon;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: selected
          ? '$tooltip. Selected. Message: $messageBody'
          : '$tooltip. Message: $messageBody',
      child: ExcludeSemantics(
        child: Tooltip(
          message: selected ? '$tooltip (selected)' : tooltip,
          child: SizedBox(
            width: 44,
            height: 44,
            child: Material(
              type: MaterialType.transparency,
              child: InkResponse(
                onTap: onPressed,
                radius: 22,
                child: Center(
                  child: selected
                      ? Container(
                          width: 28,
                          height: 28,
                          alignment: Alignment.center,
                          decoration: const BoxDecoration(
                            color: AppColors.primary,
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            icon,
                            size: 15,
                            color: AppColors.onPrimary,
                          ),
                        )
                      : Icon(
                          icon,
                          size: 20,
                          color: context.colors.textSecondary.withValues(
                            alpha: 0.7,
                          ),
                        ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Labelless single-perimeter conversation input: rounded 12, one visible
/// border in every state (§8.2a), grows from one to four lines. Guidance
/// lives in the hint; the reply-target pill above the field carries context.
class SocialComposerField extends StatefulWidget {
  const SocialComposerField({
    super.key,
    required this.controller,
    this.hint = 'Write a reply',
    this.enabled = true,
    this.autofocus = false,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final String hint;
  final bool enabled;
  final bool autofocus;
  final ValueChanged<String>? onSubmitted;

  @override
  State<SocialComposerField> createState() => _SocialComposerFieldState();
}

class _SocialComposerFieldState extends State<SocialComposerField> {
  final FocusNode _node = FocusNode();
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _node.addListener(() {
      if (_node.hasFocus != _focused) {
        setState(() => _focused = _node.hasFocus);
      }
    });
  }

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final focusInk = clay.semanticInk(
      AppColors.primary,
      background: clay.recessed,
    );
    return AnimatedContainer(
      duration: AppDuration.fieldFocus,
      curve: AppCurve.standard,
      decoration: clayEnabled
          ? clay.recessedDecoration(focused: _focused, focusColor: focusInk)
          : BoxDecoration(
              color: colors.fieldFill,
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(
                color: _focused ? AppColors.primary : colors.border,
                width: _focused ? 1.5 : 1,
              ),
              boxShadow: _focused ? AppShadow.fieldFocus : null,
            ),
      child: TextField(
        controller: widget.controller,
        focusNode: _node,
        enabled: widget.enabled,
        autofocus: widget.autofocus,
        minLines: 1,
        maxLines: 4,
        textCapitalization: TextCapitalization.sentences,
        onSubmitted: widget.onSubmitted,
        cursorColor: clayEnabled ? focusInk : null,
        style: TextStyle(
          color: colors.textPrimary,
          fontSize: 15,
          fontWeight: FontWeight.w500,
        ),
        decoration: InputDecoration(
          isDense: true,
          hintText: widget.hint,
          hintStyle: TextStyle(color: colors.hintText),
          filled: false,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          disabledBorder: InputBorder.none,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.lg,
            vertical: 13,
          ),
        ),
      ),
    );
  }
}

/// 48px filled circular send action (`Icons.send_rounded` is locked by the
/// screen contract) with the busy spinner and disabled treatment of the
/// previous composer button.
class SocialSendButton extends StatelessWidget {
  const SocialSendButton({
    super.key,
    required this.onPressed,
    this.sending = false,
  });

  final VoidCallback? onPressed;
  final bool sending;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final enabled = onPressed != null && !sending;
    final active = enabled || sending;
    final background = active
        ? AppColors.primary
        : clayEnabled
        ? clay.recessed
        : colors.surfaceMuted;
    final foreground = active ? AppColors.onPrimary : colors.textTertiary;
    return Semantics(
      button: true,
      enabled: enabled,
      liveRegion: sending,
      label: sending ? 'Send, loading' : 'Send',
      child: Tooltip(
        message: 'Send',
        child: Material(
          color: background,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: enabled ? onPressed : null,
            child: SizedBox(
              width: 48,
              height: 48,
              child: Center(
                child: sending
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: foreground,
                        ),
                      )
                    : ExcludeSemantics(
                        child: Icon(
                          Icons.send_rounded,
                          size: 20,
                          color: foreground,
                        ),
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String _messageTimestamp(DateTime occurredAt, {DateTime? referenceTime}) {
  final localOccurredAt = occurredAt.toLocal();
  final localReference = (referenceTime ?? DateTime.now()).toLocal();
  return DateUtils.isSameDay(localOccurredAt, localReference)
      ? formatTime(localOccurredAt)
      : formatDateTime(localOccurredAt);
}

String _mediaSummary(List<Map<String, dynamic>> media) {
  final labels = media
      .map((item) {
        final title = item['title']?.toString().trim();
        if (title?.isNotEmpty == true) return title!;
        return switch (item['type']?.toString().toLowerCase()) {
          'image' => 'Image attachment',
          'video' => 'Video attachment',
          'audio' => 'Audio attachment',
          'file' => 'File attachment',
          'share' => 'Shared post',
          'story_mention' => 'Story mention',
          'ig_reel' || 'reel' => 'Shared reel',
          _ => 'Media attachment',
        };
      })
      .toSet()
      .toList(growable: false);
  if (labels.length == 1) return labels.first;
  return '${labels.join(', ')} · ${media.length} items';
}

String _kindLabel(String value) => switch (value) {
  'dm' => 'Message',
  'comment' => 'Comment',
  'mention' => 'Mention',
  'story_reply' => 'Story reply',
  'reaction' => 'Reaction',
  'postback' => 'Button reply',
  'media' => 'Media',
  _ => 'Activity',
};

IconData _kindIcon(String value) => switch (value) {
  'dm' => Icons.forum_rounded,
  'comment' => Icons.mode_comment_rounded,
  'mention' => Icons.alternate_email_rounded,
  'story_reply' => Icons.auto_stories_rounded,
  'reaction' => Icons.thumb_up_alt_outlined,
  'postback' => Icons.touch_app_outlined,
  'media' => Icons.perm_media_outlined,
  _ => Icons.notifications_active_rounded,
};
