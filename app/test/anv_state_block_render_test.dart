import 'package:anvatrix_crm/widgets/anv_state_block.dart';
import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:anvatrix_ds/testing.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Contract tests for the Async state block (`12:51`).
///
/// These assert what the CONTRACT says, not what the widget happens to render:
/// every number compared below is read from `AnvComponentGeometry`, so a
/// hand-authored value in `anv_state_block.dart` fails here, and a change to
/// `tools/foundations.mjs` moves both sides together. That is the point — a test
/// that pinned literals would have to be edited every time the frame is
/// re-measured, and would then be measuring itself.
void main() {
  Future<void> pump(
    WidgetTester tester,
    Widget child, {
    Brightness brightness = Brightness.light,
  }) => tester.pumpWidget(
    AnvPreview(
      brightness: brightness,
      child: Center(child: SingleChildScrollView(child: child)),
    ),
  );

  /// The 48px tinted disc — the nearest Container above the glyph.
  Container disc(WidgetTester tester) => tester.widget<Container>(
    find
        .ancestor(of: find.byType(Icon), matching: find.byType(Container))
        .first,
  );

  /// The block's own padding. It is a Padding inside a DecoratedBox, not a
  /// Container: every stroke in this file's component sets is
  /// `strokeAlign: INSIDE`, and Container's border would add 2px per axis.
  EdgeInsets pad(WidgetTester tester) =>
      tester
              .widget<Padding>(
                find
                    .descendant(
                      of: find.byType(AnvStateBlock),
                      matching: find.byType(Padding),
                    )
                    .first,
              )
              .padding
          as EdgeInsets;

  testWidgets('all eleven states render in both modes without throwing', (
    tester,
  ) async {
    expect(AnvState.values.length, 11);
    for (final Brightness b in Brightness.values) {
      for (final AnvState s in AnvState.values) {
        await pump(
          tester,
          AnvStateBlock(
            state: s,
            title: 'Title for ${s.name}',
            message: 'A second line for ${s.name}.',
            actionLabel: 'Do it',
            onAction: () {},
          ),
          brightness: b,
        );
        expect(
          tester.takeException(),
          isNull,
          reason: '${s.name} threw in ${b.name}',
        );
      }
    }
  });

  testWidgets('skeleton draws the contract number of bars and no text', (
    tester,
  ) async {
    await pump(tester, const AnvStateBlock.skeleton());

    expect(find.byType(Text), findsNothing);
    expect(find.byType(Icon), findsNothing);

    // The outer block plus one Container per bar.
    final Iterable<Container> all = tester.widgetList<Container>(
      find.byType(Container),
    );
    final List<Container> bars = all
        .where(
          (Container c) =>
              c.constraints?.maxHeight ==
              AnvComponentGeometry.stateBlockSkeletonBarHeight,
        )
        .toList();
    expect(bars.length, AnvComponentGeometry.stateBlockSkeletonBars);

    final BoxDecoration d = bars.first.decoration! as BoxDecoration;
    expect(
      d.borderRadius,
      BorderRadius.circular(AnvComponentGeometry.stateBlockSkeletonBarRadius),
    );
  });

  testWidgets('the disc takes its tone from the state, not from the caller', (
    tester,
  ) async {
    final AnvColors c = AnvTokens.forBrightness(Brightness.light).colors;
    final Map<AnvState, Color> expected = <AnvState, Color>{
      AnvState.error: c.statusDangerBg,
      AnvState.offline: c.statusWarningBg,
      AnvState.timeout: c.statusWarningBg,
      AnvState.success: c.statusSuccessBg,
      AnvState.empty: c.bgSunken,
      AnvState.loading: c.bgSunken,
      AnvState.permissionDenied: c.bgSunken,
      AnvState.noResultsAfterFilter: c.bgSunken,
      AnvState.notFound: c.bgSunken,
      AnvState.relatedEmpty: c.bgSunken,
    };

    // Every state except skeleton, which has no disc.
    expect(expected.length, AnvState.values.length - 1);

    for (final MapEntry<AnvState, Color> e in expected.entries) {
      await pump(tester, AnvStateBlock(state: e.key, title: 'T'));
      final BoxDecoration d = disc(tester).decoration! as BoxDecoration;
      expect(d.color, e.value, reason: '${e.key.name} disc');
      expect(
        d.borderRadius,
        BorderRadius.circular(AnvComponentGeometry.stateBlockIconSlotRadius),
        reason: '${e.key.name} disc is not a pill',
      );
    }
  });

  testWidgets('the disc and its glyph are the contract sizes', (tester) async {
    await pump(tester, const AnvStateBlock(state: AnvState.empty, title: 'T'));
    final Size box = tester.getSize(
      find
          .ancestor(of: find.byType(Icon), matching: find.byType(Container))
          .first,
    );
    expect(box.width, AnvComponentGeometry.stateBlockIconSlot);
    expect(box.height, AnvComponentGeometry.stateBlockIconSlot);
    expect(
      tester.widget<Icon>(find.byType(Icon)).size,
      AnvComponentGeometry.stateBlockIcon,
    );
  });

  testWidgets(
    'padding is the contract padding, and compact is a different one',
    (tester) async {
      await pump(
        tester,
        const AnvStateBlock(state: AnvState.empty, title: 'T'),
      );
      expect(
        pad(tester),
        const EdgeInsets.symmetric(
          horizontal: AnvComponentGeometry.stateBlockPadX,
          vertical: AnvComponentGeometry.stateBlockPadY,
        ),
      );

      await pump(
        tester,
        const AnvStateBlock(state: AnvState.empty, title: 'T', compact: true),
      );
      expect(
        pad(tester),
        const EdgeInsets.all(AnvComponentGeometry.stateBlockCompactPad),
      );
    },
  );

  testWidgets('related-empty is the one variant that is dense by default', (
    tester,
  ) async {
    for (final AnvState s in AnvState.values) {
      if (s == AnvState.skeleton) continue;
      await pump(tester, AnvStateBlock(state: s, title: 'T'));
      final bool dense =
          pad(tester) ==
          const EdgeInsets.all(AnvComponentGeometry.stateBlockCompactPad);
      expect(dense, s == AnvState.relatedEmpty, reason: '${s.name} density');
    }
  });

  testWidgets('the message measure is narrower than the column it sits in', (
    tester,
  ) async {
    await pump(
      tester,
      const AnvStateBlock(
        state: AnvState.empty,
        title: 'T',
        message:
            'A message long enough that it would certainly run past the '
            'measure the frames hold it at, if nothing constrained it.',
      ),
    );
    final ConstrainedBox b = tester.widget<ConstrainedBox>(
      find
          .ancestor(
            of: find.textContaining('past the measure'),
            matching: find.byType(ConstrainedBox),
          )
          .first,
    );
    expect(
      b.constraints.maxWidth,
      AnvComponentGeometry.stateBlockMessageMaxWidth,
    );
  });

  testWidgets('the action needs both a label and a callback', (tester) async {
    await pump(
      tester,
      const AnvStateBlock(
        state: AnvState.error,
        title: 'T',
        actionLabel: 'Try again',
      ),
    );
    expect(find.byType(FilledButton), findsNothing);

    await pump(
      tester,
      AnvStateBlock(
        state: AnvState.error,
        title: 'T',
        actionLabel: 'Try again',
        onAction: () {},
      ),
    );
    expect(find.byType(FilledButton), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
  });

  testWidgets('the component ships no copy of its own', (tester) async {
    // The frames carry specimen strings — "Nothing here yet", "There are 63
    // records here…" — and D-236 recorded a screen inheriting one while the
    // route shipped different words. Nothing may default.
    await pump(
      tester,
      const AnvStateBlock(state: AnvState.empty, title: 'No branches yet'),
    );
    expect(find.text('No branches yet'), findsOneWidget);
    expect(find.textContaining('Nothing here yet'), findsNothing);
    expect(find.textContaining('63 records'), findsNothing);
    // With no message given, exactly one string is on screen.
    expect(find.byType(Text), findsOneWidget);
  });

  testWidgets('loading announces itself; skeleton stays silent', (
    tester,
  ) async {
    await pump(
      tester,
      const AnvStateBlock(state: AnvState.loading, title: 'Loading branches'),
    );
    expect(
      tester.getSemantics(find.text('Loading branches')).label,
      contains('Loading branches'),
    );

    await pump(tester, const AnvStateBlock.skeleton());
    expect(find.byType(Text), findsNothing);
  });

  testWidgets('only loading is a live region', (tester) async {
    // The label assertion above passes whether or not liveRegion is set, so it
    // did NOT catch a break that turned the announcement off. This one does:
    // a screen reader is told about a load in progress and is not interrupted
    // by any other state.
    for (final AnvState st in AnvState.values) {
      if (st == AnvState.skeleton) continue;
      await pump(tester, AnvStateBlock(state: st, title: 'T'));
      // Read the declared property on the block's own Semantics rather than the
      // merged SemanticsNode: getSemantics resolves to whichever node the finder
      // lands on, and it reported false even for loading.
      final Semantics sem = tester
          .widgetList<Semantics>(
            find.descendant(
              of: find.byType(AnvStateBlock),
              matching: find.byType(Semantics),
            ),
          )
          .firstWhere((Semantics s) => s.container);
      expect(
        sem.properties.liveRegion,
        st == AnvState.loading,
        reason: '${st.name} liveRegion',
      );
    }
  });
}
