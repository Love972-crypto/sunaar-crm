import 'package:flutter/material.dart';
import 'package:markdown_widget/markdown_widget.dart';

import '../core/help_articles.dart';
import '../core/theme.dart';
import 'app_side_sheet.dart';

/// The contextual help panel — hosted in a right side-sheet (`showAppSideSheet`). Renders the
/// markdown article for the current page (`articleKey`, an `AppShell` nav id); a key with no
/// dedicated article falls back to the `general` article, so the drawer is NEVER blank.
///
/// Day-43 V1: content is a compile-time map (`help_articles.dart`) — there is no fetch, so no
/// loading/empty/error state to handle. Uses the shared Clay side-sheet scaffold.
class HelpDrawer extends StatelessWidget {
  const HelpDrawer({super.key, required this.articleKey});

  /// The current page's nav id (e.g. 'leads', 'pipeline'); resolved via [helpArticleFor].
  final String articleKey;

  @override
  Widget build(BuildContext context) {
    return AppSideSheetScaffold(
      title: 'Help',
      onClose: () => Navigator.of(context).maybePop(),
      body: SafeArea(
        top: false,
        child: MarkdownWidget(
          data: helpArticleFor(articleKey),
          padding: const EdgeInsets.all(AppSpacing.xl),
          // D207 bug-fix: with NO config MarkdownWidget always used its LIGHT
          // defaults — near-invisible text on the dark canvas. Pick the config by
          // the ACTIVE theme and ink the body text with our tokens.
          config:
              (context.colors.isDark
                      ? MarkdownConfig.darkConfig
                      : MarkdownConfig.defaultConfig)
                  .copy(
                    configs: [
                      PConfig(
                        textStyle: TextStyle(
                          fontSize: 14,
                          height: 1.55,
                          color: context.colors.textPrimary,
                        ),
                      ),
                    ],
                  ),
        ),
      ),
    );
  }
}
