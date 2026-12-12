import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const hrmsVisualCaptureKey = ValueKey<String>('hrms-visual-capture');

bool _interLoaded = false;

/// Loads the exact bundled app font so golden screenshots exercise production
/// text metrics instead of the test binding's Ahem fallback.
Future<void> loadHrmsVisualFonts() async {
  if (_interLoaded) return;
  final inter = FontLoader('Inter')
    ..addFont(rootBundle.load('assets/fonts/Inter-Regular.ttf'))
    ..addFont(rootBundle.load('assets/fonts/Inter-Medium.ttf'))
    ..addFont(rootBundle.load('assets/fonts/Inter-SemiBold.ttf'))
    ..addFont(rootBundle.load('assets/fonts/Inter-Bold.ttf'))
    ..addFont(rootBundle.load('assets/fonts/Inter-ExtraBold.ttf'));
  // Widget tests otherwise paint Material glyphs as tofu squares even though
  // `uses-material-design` bundles this font for the real app. A visual golden
  // with missing icons is not production-faithful evidence.
  final materialIcons = FontLoader('MaterialIcons')
    ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
  await Future.wait([inter.load(), materialIcons.load()]);
  _interLoaded = true;
}

/// Applies a one-device-pixel-per-logical-pixel viewport and enables real blur
/// shadows. Flutter widget tests disable shadow blur by default, which would
/// flatten the paired highlights/contact shadows that define the Clay system.
void _useHrmsVisualViewport(WidgetTester tester, Size size) {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = size;
  debugDisableShadows = false;
  addTearDown(() {
    tester.view
      ..resetPhysicalSize()
      ..resetDevicePixelRatio();
  });
}

/// Runs the complete capture interaction with production shadow blur enabled,
/// then restores Flutter's painting debug state before the test binding checks
/// its invariants. `addTearDown` runs too late for that invariant.
Future<void> runHrmsVisualTest(
  WidgetTester tester,
  Size size,
  Future<void> Function() body,
) async {
  _useHrmsVisualViewport(tester, size);
  try {
    await body();
  } finally {
    debugDisableShadows = true;
  }
}

Widget hrmsVisualBoundary(Widget child) =>
    RepaintBoundary(key: hrmsVisualCaptureKey, child: child);

Finder get hrmsVisualFinder => find.byKey(hrmsVisualCaptureKey);
