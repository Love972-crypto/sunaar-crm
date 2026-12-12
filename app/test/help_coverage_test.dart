import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visibility_detector/visibility_detector.dart';

import 'package:anvatrix_crm/core/help_articles.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/widgets/help_drawer.dart';

// D207 — self-updating help coverage. Instead of a hand-maintained list (which the
// Day-43 version silently under-counted ~3×), this reads the ACTUAL nav ids out of
// app_shell.dart's `_routeFor` map at test time. A new page added to nav therefore
// FAILS this test until it gets an article, an alias, or an explicit fallback entry —
// the drawer can never quietly regress to a generic page again.

Set<String> _navIdsFromSource() {
  final f = File('lib/pages/app/app_shell.dart');
  expect(
    f.existsSync(),
    isTrue,
    reason: 'app_shell.dart must exist at lib/pages/app/',
  );
  final src = f.readAsStringSync();
  // Grab the `_routeFor = <String, String>{ ... }` block and pull each 'key':.
  final block = RegExp(
    r"_routeFor\s*=\s*<String,\s*String>\{(.*?)\n\s*\};",
    dotAll: true,
  ).firstMatch(src);
  expect(
    block,
    isNotNull,
    reason: 'could not locate the _routeFor map in app_shell.dart',
  );
  final ids = <String>{};
  for (final m in RegExp("'([a-z0-9-]+)'\\s*:").allMatches(block!.group(1)!)) {
    ids.add(m.group(1)!);
  }
  expect(
    ids.length,
    greaterThan(30),
    reason: 'sanity: expected many nav ids, got ${ids.length}',
  );
  return ids;
}

void main() {
  test(
    'every app_shell nav id resolves to a dedicated article, an alias, or an explicit fallback',
    () {
      final navIds = _navIdsFromSource();
      final missing = <String>[];
      for (final id in navIds) {
        final hasArticle = helpArticles.containsKey(id);
        final hasAlias = helpAliases.containsKey(id);
        final isFallback = kGeneralFallbackNavIds.contains(id);
        if (!hasArticle && !hasAlias && !isFallback) missing.add(id);
      }
      expect(
        missing,
        isEmpty,
        reason:
            'These nav ids have NO help coverage. Add an article, a helpAliases entry, '
            'or (if a generic page is genuinely fine) list them in kGeneralFallbackNavIds:\n'
            '${missing.join(', ')}',
      );
    },
  );

  test('every alias points at a real article key', () {
    for (final entry in helpAliases.entries) {
      expect(
        helpArticles.containsKey(entry.value),
        isTrue,
        reason:
            "alias '${entry.key}' -> '${entry.value}' but no such article exists",
      );
    }
  });

  test('helpArticleFor never returns empty and resolves aliases', () {
    expect(helpArticleFor(null), isNotEmpty);
    expect(helpArticleFor('totally-unknown-key'), helpArticleFor('general'));
    // an alias resolves to its target article, not the generic fallback
    expect(helpArticleFor('leave-balances'), helpArticles['leave']);
  });

  testWidgets('HelpDrawer renders readable in BOTH light and dark themes', (
    t,
  ) async {
    // markdown_widget renders through visibility_detector, whose 500ms debounce timer
    // would otherwise outlive the widget tree at teardown. Zero it for the test.
    VisibilityDetectorController.instance.updateInterval = Duration.zero;
    t.view.physicalSize = const Size(500, 900);
    t.view.devicePixelRatio = 1.0;
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    for (final dark in [false, true]) {
      await t.pumpWidget(
        MaterialApp(
          theme: dark ? buildDarkTheme() : buildLightTheme(),
          home: const HelpDrawer(articleKey: 'payroll'),
        ),
      );
      // markdown_widget builds its tree via a post-frame microtask + a short timer;
      // settle it (bounded) so no Timer outlives the widget tree at teardown.
      await t.pumpAndSettle(const Duration(milliseconds: 50));
      expect(
        find.byType(HelpDrawer),
        findsOneWidget,
        reason: dark ? 'dark' : 'light',
      );
      // the article heading is rendered (markdown parsed, no crash in either theme)
      expect(
        find.textContaining('Payroll'),
        findsWidgets,
        reason: dark ? 'dark' : 'light',
      );
    }
  });
}
