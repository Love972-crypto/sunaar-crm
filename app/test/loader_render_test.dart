import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/widgets/brand_loader.dart';
import 'package:anvatrix_crm/widgets/loading_overlay.dart';

/// The branded loading system (Vipin's pick: color-wipe icon + center overlay):
/// it must render cleanly, and stay SMOOTH at normal speed — a fast action never
/// flashes the loader (200ms gate), a slow one shows it then hides after min-show.
void main() {
  Widget host(LoadingController c) => MaterialApp(
    home: ChangeNotifierProvider<LoadingController>.value(
      value: c,
      child: const LoadingOverlay(child: Scaffold(body: SizedBox.expand())),
    ),
  );

  testWidgets('BrandLoader renders the icon without crashing', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: Center(child: BrandLoader(size: 48))),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100)); // a bit of the wipe
    expect(find.byType(BrandLoader), findsOneWidget);
    expect(find.byType(SvgPicture), findsWidgets); // grey base + colour layers
    expect(tester.takeException(), isNull);
  });

  testWidgets('a FAST action (<120ms) never flashes the loader', (
    tester,
  ) async {
    final c = LoadingController();
    addTearDown(c.dispose);
    await tester.pumpWidget(host(c));

    final done = Completer<void>();
    unawaited(c.run(() => done.future));
    await tester.pump(
      const Duration(milliseconds: 70),
    ); // before the 120ms gate
    expect(c.visible, isFalse);
    expect(find.byType(BrandLoader), findsNothing);

    done.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(c.visible, isFalse, reason: 'a quick op must not flash the overlay');
  });

  testWidgets('a SLOW action shows the loader, then hides after min-show', (
    tester,
  ) async {
    final c = LoadingController();
    addTearDown(c.dispose);
    await tester.pumpWidget(host(c));

    final done = Completer<void>();
    unawaited(c.run(() => done.future));
    await tester.pump(const Duration(milliseconds: 260)); // past the 200ms gate
    expect(c.visible, isTrue);
    expect(find.byType(BrandLoader), findsOneWidget);

    done.complete();
    await tester.pump(); // resume the action
    await tester.pump(const Duration(milliseconds: 420)); // past the min-show
    expect(c.visible, isFalse);
    expect(find.byType(BrandLoader), findsNothing);
  });

  // Proves the EXACT main.dart wiring: LoadingController provided ABOVE MaterialApp,
  // the overlay mounted via MaterialApp.builder, and the action fired from a ROUTE
  // (page) context — i.e. exactly how a real screen triggers it.
  testWidgets('wired like main.dart: a route action shows the overlay', (
    tester,
  ) async {
    final c = LoadingController();
    addTearDown(c.dispose);
    final done = Completer<void>();

    await tester.pumpWidget(
      ChangeNotifierProvider<LoadingController>.value(
        value: c,
        child: MaterialApp(
          builder: (context, child) =>
              LoadingOverlay(child: child ?? const SizedBox.shrink()),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () => ctx.runLoading(() => done.future),
                  child: const Text('go'),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('go'));
    await tester.pump(const Duration(milliseconds: 200)); // past the 120ms gate
    expect(c.visible, isTrue);
    expect(find.byType(BrandLoader), findsOneWidget);

    done.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 420));
    expect(c.visible, isFalse);
  });
}
