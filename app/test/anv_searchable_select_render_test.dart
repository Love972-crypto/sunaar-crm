import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/widgets/anv_searchable_select.dart';
import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Contract tests for AnvSearchableSelect (`D-369`).
///
/// The headline guard is the BAND SWITCH. `AppSearchableSelect` opens an
/// anchored dropdown at every width; the governed component `34:92` says a
/// Select becomes a bottom sheet below the tablet band, and the owner ruled for
/// the design system when the two disagree (`D-240`). A test that only ever ran
/// at one width would not notice the ruling being lost.
void main() {
  const List<AnvSearchableItem<String?>> branches =
      <AnvSearchableItem<String?>>[
        AnvSearchableItem<String?>(null, 'No manager'),
        AnvSearchableItem<String?>('u1', 'Asha Rao', searchText: 'HR admin'),
        AnvSearchableItem<String?>('u2', 'Bina Shah', searchText: 'Manager'),
        AnvSearchableItem<String?>('u3', 'Chandra Iyer'),
      ];

  Future<void> pump(
    WidgetTester tester, {
    required double width,
    String? value = 'u1',
    List<AnvSearchableItem<String?>> items = branches,
    ValueChanged<String?>? onChanged,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: AnvTheme(
          child: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(24),
              child: AnvSearchableSelect<String?>(
                value: value,
                label: 'Manager',
                items: items,
                onChanged: onChanged ?? (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openIt(WidgetTester tester) async {
    await tester.tap(find.byType(InkWell).first);
    await tester.pumpAndSettle();
  }

  /// The height of the row carrying [label], which is what separates the two
  /// presentations: 36 in the anchored panel, 52 in the sheet.
  double rowHeight(WidgetTester tester, String label) => tester
      .getSize(
        find
            .ancestor(
              of: find.text(label),
              matching: find.byType(ConstrainedBox),
            )
            .first,
      )
      .height;

  testWidgets('the trigger shows the selected label', (tester) async {
    await pump(tester, width: 1280);
    expect(find.text('Manager'), findsOneWidget); // the caption
    expect(find.text('Asha Rao'), findsOneWidget); // the value
  });

  testWidgets('a value that is not in items shows the placeholder, not a crash', (
    tester,
  ) async {
    // Three W2 screens append a synthetic row precisely because a stored id can
    // be missing from the loaded list. The widget must never assert on it.
    await pump(tester, width: 1280, value: 'not-loaded-yet');
    expect(tester.takeException(), isNull);
    expect(find.text('Select Manager'), findsOneWidget);
  });

  testWidgets('below the tablet band it opens a BOTTOM SHEET', (tester) async {
    await pump(tester, width: 390);
    await openIt(tester);

    // The sheet's own furniture, from 34:92 — a grab handle and an explicit
    // close, because "swipe alone is never the only way out".
    expect(find.byTooltip('Close'), findsOneWidget);
    expect(
      rowHeight(tester, 'Chandra Iyer'),
      AnvComponentGeometry.bottomSheetRowHeight,
      reason: 'sheet rows must clear the 44px touch minimum',
    );
    // The sheet is titled with the field name; the anchored panel is not.
    expect(find.text('Manager'), findsWidgets);
  });

  testWidgets('at and above the tablet band it opens an ANCHORED PANEL', (
    tester,
  ) async {
    for (final double w in <double>[834, 1280]) {
      await pump(tester, width: w);
      await openIt(tester);
      expect(find.byTooltip('Close'), findsNothing, reason: 'no sheet at $w');
      expect(
        rowHeight(tester, 'Chandra Iyer'),
        AnvComponentGeometry.selectPanelRowHeight,
        reason: 'panel row height at $w',
      );
      // Close before the next width: an open panel's scrim covers the trigger,
      // so the next tap would land on the scrim instead.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
    }
  });

  testWidgets('each band takes its own option row padding from the contract', (
    tester,
  ) async {
    // A break that hand-authored this padding survived every other case here —
    // nothing was looking at it. 16 in the sheet, 12 in the panel, measured on
    // 34:92 and 34:61 respectively.
    EdgeInsets rowPad(String label) =>
        tester
                .widget<Padding>(
                  find
                      .ancestor(
                        of: find.text(label),
                        matching: find.byType(Padding),
                      )
                      .first,
                )
                .padding
            as EdgeInsets;

    await pump(tester, width: 1280);
    await openIt(tester);
    expect(
      rowPad('Chandra Iyer').left,
      AnvComponentGeometry.selectPanelRowPadX,
      reason: 'panel row padding',
    );
  });

  testWidgets('the sheet takes its own option row padding from the contract', (
    tester,
  ) async {
    // Separate from the panel case on purpose: the sheet is a navigator ROUTE,
    // so pumping a new widget tree does not dismiss it and a second open in the
    // same body taps the sheet instead of the trigger.
    await pump(tester, width: 390);
    await openIt(tester);
    final EdgeInsets pad =
        tester
                .widget<Padding>(
                  find
                      .ancestor(
                        of: find.text('Chandra Iyer'),
                        matching: find.byType(Padding),
                      )
                      .first,
                )
                .padding
            as EdgeInsets;
    expect(pad.left, AnvComponentGeometry.bottomSheetRowPadX);
  });

  testWidgets('search matches the label AND the hidden search text', (
    tester,
  ) async {
    await pump(tester, width: 1280);
    await openIt(tester);

    // Before filtering, the selected option appears TWICE — once on the trigger
    // behind the panel, once as a row. Filtering removes the row and leaves the
    // trigger, so the assertion is a count, not an absence.
    expect(find.text('Asha Rao'), findsNWidgets(2));

    await tester.enterText(find.byType(TextField), 'bina');
    await tester.pumpAndSettle();
    expect(find.text('Bina Shah'), findsOneWidget);
    expect(
      find.text('Asha Rao'),
      findsOneWidget,
      reason: 'the row is filtered out; the trigger still names the value',
    );

    // "HR admin" is searchText on Asha — it matches but is never displayed.
    await tester.enterText(find.byType(TextField), 'hr admin');
    await tester.pumpAndSettle();
    expect(find.text('Asha Rao'), findsNWidgets(2), reason: 'row is back');
    expect(
      find.text('HR admin'),
      findsNothing,
      reason: 'searchText never shows',
    );
  });

  testWidgets('a query that matches nothing says so', (tester) async {
    await pump(tester, width: 1280);
    await openIt(tester);
    await tester.enterText(find.byType(TextField), 'zzzz');
    await tester.pumpAndSettle();
    expect(find.text('No matches'), findsOneWidget);
  });

  testWidgets('picking reports the value, and null is a real choice', (
    tester,
  ) async {
    final List<Object?> got = <Object?>[];
    await pump(tester, width: 1280, onChanged: got.add);
    await openIt(tester);
    await tester.tap(find.text('Chandra Iyer'));
    await tester.pumpAndSettle();
    expect(got, <Object?>['u3']);

    // Six of the thirteen W2 sites carry an explicit null row; picking it must
    // deliver null rather than being swallowed as "dismissed".
    got.clear();
    await pump(tester, width: 1280, onChanged: got.add);
    await openIt(tester);
    await tester.tap(find.text('No manager'));
    await tester.pumpAndSettle();
    expect(got, <Object?>[null]);
  });

  testWidgets('the same is true through the sheet', (tester) async {
    final List<Object?> got = <Object?>[];
    await pump(tester, width: 390, onChanged: got.add);
    await openIt(tester);
    await tester.tap(find.text('No manager'));
    await tester.pumpAndSettle();
    expect(got, <Object?>[null], reason: 'null must survive the navigator pop');
  });

  testWidgets('the trigger takes its geometry from the contract', (
    tester,
  ) async {
    await pump(tester, width: 1280);
    final ConstrainedBox box = tester.widget<ConstrainedBox>(
      find
          .ancestor(
            of: find.text('Asha Rao'),
            matching: find.byType(ConstrainedBox),
          )
          .first,
    );
    expect(box.constraints.minHeight, AnvComponentGeometry.fieldHeight);
  });

  // Found 22-Dec-2026 on Add department at a 1024x768 window: with the field
  // low on the screen the panel flips upward, and it was laid out a whole
  // screen above the field, so nobody could pick a branch.
  testWidgets('a panel that flips UP stays on screen, just above the field', (
    tester,
  ) async {
    const Size screen = Size(1024, 768);
    for (final double top in <double>[100, 430, 520, 640]) {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = screen;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: AnvTheme(
            child: Scaffold(
              body: Padding(
                padding: EdgeInsets.only(top: top, left: 24, right: 24),
                child: AnvSearchableSelect<String?>(
                  value: null,
                  label: 'Manager',
                  items: <AnvSearchableItem<String?>>[
                    for (int i = 0; i < 40; i++)
                      AnvSearchableItem<String?>('u$i', 'Person $i'),
                  ],
                  onChanged: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final Rect trigger = tester.getRect(find.byType(InkWell).first);
      await openIt(tester);

      final Rect first = tester.getRect(find.text('Person 0'));
      final Rect search = tester.getRect(find.byType(TextField).last);
      for (final Rect r in <Rect>[first, search]) {
        expect(
          r.top >= 0 && r.bottom <= screen.height,
          isTrue,
          reason: 'field at y=$top: $r is off the ${screen.height} screen',
        );
      }
      if (top > 400) {
        // Flipped: the whole panel is above the field, not over it.
        expect(search.bottom <= trigger.top, isTrue, reason: 'at y=$top');
        expect(first.bottom <= trigger.top, isTrue, reason: 'at y=$top');
      } else {
        expect(first.top >= trigger.bottom, isTrue, reason: 'at y=$top');
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
    }
  });

  testWidgets('escape closes the panel without choosing', (tester) async {
    final List<Object?> got = <Object?>[];
    await pump(tester, width: 1280, onChanged: got.add);
    await openIt(tester);
    expect(find.text('Chandra Iyer'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Chandra Iyer'), findsNothing);
    expect(got, isEmpty);
  });

  testWidgets('the component ships no copy of its own', (tester) async {
    await pump(tester, width: 1280);
    await openIt(tester);
    // The Select and Bottom sheet frames both specimen "Choose a branch" and a
    // list of cities. None of it may reach a screen.
    for (final String s in <String>[
      'Choose a branch',
      'Bengaluru',
      'Chennai',
      'Hyderabad',
      'Coimbatore',
    ]) {
      expect(find.text(s), findsNothing, reason: 'specimen "$s" leaked');
    }
  });
}
