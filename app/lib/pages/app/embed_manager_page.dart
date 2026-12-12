import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../services/embed_api.dart';
import '../../widgets/app_copy_field.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/embed_widgets.dart';
import '../../widgets/empty_state.dart';
import 'app_shell.dart';

/// The page's lead block — the "Public embeds" intro card. Carries
/// `context.workforceHeaderPadding`: the contract gutter on both sides, the
/// body's top pad above it and the body's section gap below it. The band test
/// measures the rectangle this key names, not the getter it was built from.
const Key embedManagerHeaderKey = ValueKey<String>('embed-manager-header');

/// Everything under it — the token cards, or the empty state when none exist —
/// at the SAME gutter (`context.workforceBodyPadding`). The lead block already
/// spent the top pad, so this block opens at zero and closes on the bottom pad.
/// Its top edge must meet the lead block's bottom edge exactly: no spacer sits
/// between them, and the test pins that seam.
const Key embedManagerBodyKey = ValueKey<String>('embed-manager-body');

/// Admin manager for public aggregate dashboard embed tokens.
///
/// Page geometry follows the measured body contract (`D-401`): one gutter
/// shared by the lead block and the body, banded by `anvBandFor` on the
/// contract's 320–599 / 600–1023 / 1024+ edges. Figma Insight › Embed
/// dashboards Desktop `526:15848` / DARK `526:15941`.
///
/// This screen used to inherit [AttendanceContent]'s app-wide default inset,
/// which bands on `Responsive`'s 900 edge — so a 700px window took a phone's
/// number and a 1000px window a desktop's, and neither matched the contract's
/// 28. The ancestor inset is handed over with `horizontalPadding: 0` and the
/// two keyed blocks own the gutter instead.
class EmbedManagerPage extends StatefulWidget {
  const EmbedManagerPage({super.key, this.api});

  final EmbedApi? api;

  @override
  State<EmbedManagerPage> createState() => _EmbedManagerPageState();
}

class _EmbedManagerPageState extends State<EmbedManagerPage> {
  EmbedApi get _api => widget.api ?? context.read<EmbedApi>();

  List<EmbedToken> _tokens = const [];
  bool _loading = true;
  String? _error;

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
      final tokens = await _api.list();
      if (!mounted) return;
      setState(() {
        _tokens = tokens;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load embeds. Please try again.';
      });
    }
  }

  String _snippet(EmbedToken token) {
    final origin = kIsWeb ? Uri.base.origin : 'https://crm.anvatrix.org';
    return '<iframe src="$origin/embed/${token.token}" width="100%" height="420" frameborder="0"></iframe>';
  }

  Future<void> _copy(EmbedToken token) async {
    await copyAppValue(
      context,
      label: 'embed snippet',
      value: _snippet(token),
      copiedMessage: 'Embed snippet copied.',
    );
  }

  Future<void> _mint() async {
    final created = await showAppFormDialog<bool>(
      context,
      child: EmbedMintDialog(api: _api),
    );
    if (created == true) _load();
  }

  Future<void> _toggle(EmbedToken token) async {
    try {
      await _api.setActive(token.id, !token.isActive);
      await _load();
    } catch (_) {
      if (mounted) AppSnack.error(context, 'Could not update the embed.');
    }
  }

  Future<void> _delete(EmbedToken token) async {
    try {
      await _api.remove(token.id);
      await _load();
    } catch (_) {
      if (mounted) AppSnack.error(context, 'Could not delete the embed.');
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'crm-reports',
      title: 'Embed dashboards',
      showBack: true,
      backFallback: '/app/reports/crm',
      child: _body(),
    );
  }

  Widget _body() {
    if (_loading) return const BrandLoadingView();
    if (_error != null) {
      return AppErrorState(
        icon: Icons.error_outline_rounded,
        title: 'Could not load',
        message: _error!,
        onRetry: _load,
      );
    }

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      // The page's own vertical pad now lives on the two keyed blocks
      // (`D-401`), so the scroll view adds none of its own.
      padding: EdgeInsets.zero,
      children: [
        // `AttendanceContent` keeps the centred content cap; the gutter is
        // handed over so the lead block and the body share ONE banded inset
        // instead of layering the contract's gutter on top of the legacy one.
        AttendanceContent(
          horizontalPadding: 0,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                key: embedManagerHeaderKey,
                padding: context.workforceHeaderPadding,
                child: EmbedManagerIntro(onCreate: _mint),
              ),
              Padding(
                key: embedManagerBodyKey,
                padding: context.workforceBodyPadding,
                child: _tokenList(),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _tokenList() {
    if (_tokens.isEmpty) {
      return EmptyState(
        title: 'No embeds yet',
        // backend/src/routes/embed.js:19 — ALLOWED = ['funnel']. Source performance
        // is deliberately not mintable: its row labels are free-text.
        message: 'Create a read-only public link for the Funnel dashboard.',
        actionLabel: 'Create embed',
        onAction: _mint,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // The gap sits BEFORE each card but the first, so the block closes on
        // its own bottom pad. A trailing spacer after the last card would add
        // to that pad and nothing measuring the block's declared inset could
        // see it.
        for (var i = 0; i < _tokens.length; i++) ...[
          if (i > 0) const SizedBox(height: AppSpacing.md),
          EmbedTokenCard(
            token: _tokens[i],
            snippet: _snippet(_tokens[i]),
            onCopy: () => _copy(_tokens[i]),
            onToggle: () => _toggle(_tokens[i]),
            onDelete: () => _delete(_tokens[i]),
          ),
        ],
      ],
    );
  }
}
