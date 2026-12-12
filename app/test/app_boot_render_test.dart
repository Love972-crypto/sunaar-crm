import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visibility_detector/visibility_detector.dart';

import 'package:anvatrix_crm/main.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

/// Boot-path regression guard (Day 17 FCM wiring). Pumps the REAL [AnvatrixApp]
/// so the new provider graph (incl. FcmService) and the Builder-based deep-link
/// wiring are exercised at RUNTIME — `flutter analyze`/`build` pass even when the
/// boot path throws (e.g. a missing provider, a bad context.read). A fresh,
/// unauthenticated AppState means the warm-start FCM registration is NOT invoked,
/// so this never touches Firebase / the network.
void main() {
  testWidgets(
    'AnvatrixApp boots with the FCM provider wiring and renders without crashing',
    (tester) async {
      // The landing page uses visibility_detector, which schedules a 500ms timer;
      // make its callbacks fire synchronously so no timer is left pending at teardown
      // (a test-harness artifact, not an app behaviour).
      VisibilityDetectorController.instance.updateInterval = Duration.zero;
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        AnvatrixApp(
          appState: AppState(),
          themeController: ThemeController.initial(),
        ),
      );
      await tester.pump(); // first frame (providers built, _wireFcm runs)
      await tester.pump(const Duration(milliseconds: 300));

      // The decisive assertion: nothing threw while building the provider graph,
      // resolving FcmService, and subscribing the deep-link stream.
      expect(tester.takeException(), isNull);
      expect(find.byType(MaterialApp), findsOneWidget);
    },
  );
}
