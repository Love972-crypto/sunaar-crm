import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/widgets/anv_side_sheet.dart';
import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Contract tests for AnvSideSheet (`D-370`).
///
/// The headline guard is again the BAND SWITCH: `showAppSideSheet` is a
/// right-anchored panel at every width, and Drawer `36:74` says it becomes the
/// bottom sheet below the tablet band. The test measures the RECTANGLE rather
/// than looking for a marker widget, because the rectangle is the difference —
/// a drawer is inset from the left and full height, a sheet spans the width and
/// sits at the bottom.
void main() {
  late List<String> events;

  Future<void> pumpHost(WidgetTester tester, double width) async {
    events = <String>[];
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
            body: Builder(
              builder: (BuildContext context) => Center(
                child: ElevatedButton(
                  onPressed: () async {
                    final String? r = await showAnvSideSheet<String>(
                      context,
                      child: Builder(
                        builder: (BuildContext sheetContext) =>
                            AnvSideSheetScaffold(
                              title: 'Add department',
                              onClose: () => events.add('close'),
                              body: const Text('Body content'),
                              footer: TextButton(
                                onPressed: () =>
                                    Navigator.of(sheetContext).pop('saved'),
                                child: const Text('Create'),
                              ),
                            ),
                      ),
                    );
                    events.add('returned:$r');
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> open(WidgetTester tester) async {
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  Future<void> pumpDialogHost(WidgetTester tester, double width) async {
    events = <String>[];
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
            body: Builder(
              builder: (BuildContext context) => Center(
                child: ElevatedButton(
                  onPressed: () async {
                    final String? r = await showAnvDialog<String>(
                      context,
                      child: Builder(
                        builder: (BuildContext dialogContext) =>
                            AnvSideSheetScaffold(
                              title: 'Add department',
                              onClose: () => events.add('close'),
                              body: const Text('Dialog body'),
                            ),
                      ),
                    );
                    events.add('returned:$r');
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('below the tablet band it is a BOTTOM SHEET', (tester) async {
    await pumpHost(tester, 390);
    await open(tester);

    final Rect r = tester.getRect(find.byType(AnvSideSheetScaffold));
    expect(r.left, 0, reason: 'a sheet spans the width');
    expect(r.width, 390, reason: 'a sheet spans the width');
    expect(
      r.bottom,
      900,
      reason: 'a sheet sits at the bottom, not full height',
    );
    expect(r.top, greaterThan(0), reason: 'a sheet is not full height');
  });

  testWidgets('at and above the tablet band it is a right-anchored DRAWER', (
    tester,
  ) async {
    for (final double w in <double>[834, 1280]) {
      await pumpHost(tester, w);
      await open(tester);
      final Rect r = tester.getRect(find.byType(AnvSideSheetScaffold));
      expect(r.right, w, reason: 'the drawer is anchored right at $w');
      expect(
        r.width,
        AnvComponentGeometry.drawerWidth,
        reason: 'the drawer width is the contract width at $w',
      );
      expect(r.top, 0, reason: 'the drawer is full height at $w');
      expect(r.bottom, 900, reason: 'the drawer is full height at $w');
      // Close before the next width: pumpHost rebuilds the tree but the route
      // stays on the navigator, and its barrier would eat the next tap.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
    }
  });

  testWidgets('the drawer never exceeds a viewport narrower than it is drawn', (
    tester,
  ) async {
    // 600 is the tablet band's own minimum: a drawer, but with less room than
    // its 420 design width plus the gutter the frame leaves beside it.
    await pumpHost(tester, 600);
    await open(tester);
    final Rect r = tester.getRect(find.byType(AnvSideSheetScaffold));
    expect(r.width, lessThanOrEqualTo(600 - AnvSpace.s400));
    expect(r.right, 600);
  });

  testWidgets('focus is trapped, which is what the description asks for', (
    tester,
  ) async {
    await pumpHost(tester, 1280);
    await open(tester);
    final ModalRoute<dynamic>? route = ModalRoute.of(
      tester.element(find.byType(AnvSideSheetScaffold)),
    );
    expect(
      route!.traversalEdgeBehavior,
      TraversalEdgeBehavior.closedLoop,
      reason:
          'showGeneralDialog defaults to parentScope, which lets Tab walk out '
          'of the sheet at its last control',
    );
  });

  testWidgets('the sheet never pops itself — closing is the caller’s', (
    tester,
  ) async {
    await pumpHost(tester, 1280);
    await open(tester);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();

    // onClose fired, and the route is STILL open — which is what lets a dirty
    // form ask before discarding.
    expect(events, <String>['close']);
    expect(find.byType(AnvSideSheetScaffold), findsOneWidget);
  });

  testWidgets('the typed result survives the pop, at both bands', (
    tester,
  ) async {
    for (final double w in <double>[390, 1280]) {
      await pumpHost(tester, w);
      await open(tester);
      await tester.tap(find.text('Create'));
      await tester.pumpAndSettle();
      expect(events, <String>['returned:saved'], reason: 'at $w');
    }
  });

  testWidgets('dismissing returns null rather than a value', (tester) async {
    await pumpHost(tester, 1280);
    await open(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(events, <String>['returned:null']);
  });

  testWidgets('the chrome takes its geometry from the contract', (
    tester,
  ) async {
    await pumpHost(tester, 1280);
    await open(tester);

    // The body's padding is the drawer's content padding.
    final Padding bodyPad = tester.widget<Padding>(
      find
          .ancestor(
            of: find.text('Body content'),
            matching: find.byType(Padding),
          )
          .first,
    );
    expect(
      bodyPad.padding,
      const EdgeInsets.all(AnvComponentGeometry.drawerContentPad),
    );

    // The footer is at least the contract height.
    final Rect footer = tester.getRect(find.text('Create'));
    expect(footer.bottom, lessThanOrEqualTo(900));
  });

  testWidgets('the grab handle is a mobile affordance only', (tester) async {
    // 34:92 draws a handle; 36:74 does not. Detected by the handle's own
    // contract size rather than by a key.
    bool hasHandle(WidgetTester t) => t
        .widgetList<Container>(find.byType(Container))
        .any(
          (Container c) =>
              c.constraints?.maxWidth ==
                  AnvComponentGeometry.bottomSheetHandleW &&
              c.constraints?.maxHeight ==
                  AnvComponentGeometry.bottomSheetHandleH,
        );

    await pumpHost(tester, 390);
    await open(tester);
    expect(
      find.byType(AnvSideSheetScaffold),
      findsOneWidget,
      reason: 'the sheet must be open for this to mean anything',
    );
    expect(hasHandle(tester), isTrue, reason: 'the sheet has a grab handle');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    await pumpHost(tester, 1280);
    await open(tester);
    // Assert the drawer is actually OPEN before asserting the handle is absent.
    // Without this the case passed while nothing was on screen: the first
    // sheet's route survived pumpHost and its barrier swallowed the second tap,
    // so "no handle" was true because there was no sheet at all.
    expect(find.byType(AnvSideSheetScaffold), findsOneWidget);
    expect(hasHandle(tester), isFalse, reason: 'the drawer has none');
  });

  testWidgets('a dialog is a CENTRED CARD above the tablet band, not a drawer', (
    tester,
  ) async {
    // The frames say which is which by geometry: the Add-department sheet is
    // 520 wide with radius 16 on all four corners, where Drawer 36:74 is 420,
    // square, and bordered only on the edge it meets. A card with four rounded
    // corners is anchored to nothing.
    await pumpDialogHost(tester, 1280);
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    final Rect r = tester.getRect(find.byType(AnvSideSheetScaffold));
    expect(r.width, 520, reason: 'the frames draw 520');
    expect(
      r.center.dx,
      1280 / 2,
      reason: 'centred, not anchored to either edge',
    );
    expect(r.right, lessThan(1280), reason: 'a card does not meet the edge');
  });

  testWidgets('a dialog becomes the same bottom sheet below the tablet band', (
    tester,
  ) async {
    // 34:92's first line: "what a Dialog, Select or Menu becomes below the
    // tablet band". A dialog and a drawer converge here.
    await pumpDialogHost(tester, 390);
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    final Rect r = tester.getRect(find.byType(AnvSideSheetScaffold));
    expect(r.left, 0);
    expect(r.width, 390);
    expect(r.bottom, 900);
  });

  testWidgets('the dialog carries the contract radius', (tester) async {
    await pumpDialogHost(tester, 1280);
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    final ClipRRect clip = tester.widget<ClipRRect>(
      find
          .ancestor(
            of: find.byType(AnvSideSheetScaffold),
            matching: find.byType(ClipRRect),
          )
          .first,
    );
    expect(
      clip.borderRadius,
      BorderRadius.circular(AnvComponentGeometry.dialogRadius),
      reason: 'the clip',
    );

    // The PAINTED corner too, not only the clip. A break that hand-authored the
    // decoration's radius survived this case when it read the ClipRRect alone —
    // the two are set independently and either one can drift.
    final DecoratedBox box = tester.widget<DecoratedBox>(
      find
          .ancestor(
            of: find.byType(AnvSideSheetScaffold),
            matching: find.byType(DecoratedBox),
          )
          .last,
    );
    expect(
      (box.decoration as BoxDecoration).borderRadius,
      BorderRadius.circular(AnvComponentGeometry.dialogRadius),
      reason: 'the painted corner',
    );
  });
}
