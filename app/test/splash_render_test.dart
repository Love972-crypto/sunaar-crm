import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/pages/splash_page.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/widgets/brand_loader.dart';

Widget _harness(AppState appState, {required List<GoRoute> extra}) {
  final router = GoRouter(
    initialLocation: '/splash',
    routes: [
      GoRoute(path: '/splash', builder: (_, _) => const SplashPage()),
      ...extra,
    ],
  );
  return ChangeNotifierProvider<AppState>.value(
    value: appState,
    child: MaterialApp.router(theme: buildAppTheme(), routerConfig: router),
  );
}

void main() {
  testWidgets(
    'Splash shows the branded colour-wipe mark, then routes to login when signed out (native)',
    (tester) async {
      await tester.pumpWidget(
        _harness(
          AppState(), // unauthenticated → native (kIsWeb == false in a VM test) → '/login'
          extra: [
            GoRoute(
              path: '/',
              builder: (_, _) => const Scaffold(body: Text('LANDING_STUB')),
            ),
            GoRoute(
              path: '/login',
              builder: (_, _) => const Scaffold(body: Text('LOGIN_STUB')),
            ),
            GoRoute(
              path: '/app',
              builder: (_, _) => const Scaffold(body: Text('APP_STUB')),
            ),
          ],
        ),
      );

      // First frame: the animated brand mark is on screen (not blank). The splash is now
      // logo-ONLY — no wordmark text (Vipin's request).
      await tester.pump();
      expect(
        find.byType(BrandLoader),
        findsOneWidget,
        reason: 'splash logo missing',
      );

      // After the hold it routes to landing. Pump generously (fixed durations — the
      // looping loader never "settles", so pumpAndSettle would hang) to fire the
      // hold timer AND fully complete the page transition, so the splash unmounts
      // and no looping-loader timer pends at test end.
      await tester.pump(
        const Duration(milliseconds: 1500),
      ); // fire the 1400ms hold
      await tester.pump(); // process the navigation
      await tester.pump(
        const Duration(seconds: 1),
      ); // complete the page transition
      // Native (non-web) signed-out users go straight to login, not the landing page.
      expect(
        find.text('LOGIN_STUB'),
        findsOneWidget,
        reason: 'native splash should route to login',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('golden: splash @ mobile', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(() {
      tester.view.resetDevicePixelRatio();
      tester.view.resetPhysicalSize();
    });

    await tester.pumpWidget(
      _harness(
        AppState(),
        extra: [
          GoRoute(path: '/login', builder: (_, _) => const Scaffold()),
          GoRoute(path: '/', builder: (_, _) => const Scaffold()),
        ],
      ),
    );

    // Mid-animation: the colour wipe partway across the logo-only mark. The test clock is
    // deterministic, so this frame is stable across runs.
    await tester.pump(const Duration(milliseconds: 650));
    await expectLater(
      find.byType(SplashPage),
      matchesGoldenFile('goldens/splash_mobile.png'),
    );

    // Drain the hold timer so the splash unmounts → no looping-loader timer pends.
    await tester.pump(const Duration(milliseconds: 1000));
    await tester.pump();
  });
}
