import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/pages/app/onboarding_tour_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/onboarding_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_button.dart';

// Day 40 — OnboardingTourPage render + behaviour smoke. Each step is reached via
// debugInitialStep (skips the on-mount gate fetch). dpr=1.0 + timed pump (never
// pumpAndSettle: BrandLoader repeats forever + flutter_animate entrance).

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeOnboardingApi extends OnboardingApi {
  _FakeOnboardingApi({this.completed = false}) : super(_DummyClient());
  final bool completed;
  String? lastMark;

  @override
  Future<OnboardingProgress> getProgress() async =>
      OnboardingProgress(tourCompleted: completed);

  @override
  Future<OnboardingProgress> markStep(String step) async {
    lastMark = step;
    return OnboardingProgress(tourCompleted: step == 'tour_completed');
  }
}

// Plain harness for render-only step checks (no GoRouter needed — handlers that
// navigate only fire on tap, which these tests don't do).
Widget _wrap({int? initialStep, OnboardingApi? api, AppState? appState}) {
  final state = appState ?? AppState();
  final client = ApiClient(state);
  return MultiProvider(
    providers: [
      Provider<OnboardingApi>.value(value: api ?? _FakeOnboardingApi()),
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(NotificationApi(client), state),
      ),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      home: OnboardingTourPage(debugInitialStep: initialStep),
    ),
  );
}

// Routed harness: real GoRouter so go('/app') + push deep-links resolve to sentinels.
Widget _wrapRouted({int? initialStep, OnboardingApi? api, AppState? appState}) {
  final state = appState ?? AppState();
  final client = ApiClient(state);
  final router = GoRouter(
    initialLocation: '/app/onboarding',
    routes: [
      GoRoute(
        path: '/app/onboarding',
        builder: (_, _) => OnboardingTourPage(debugInitialStep: initialStep),
      ),
      GoRoute(
        path: '/app',
        builder: (_, _) => const Scaffold(body: Text('APP HOME')),
      ),
      GoRoute(
        path: '/app/users/new',
        builder: (_, _) => const Scaffold(body: Text('USERS NEW')),
      ),
      GoRoute(
        path: '/app/leads/new',
        builder: (_, _) => const Scaffold(body: Text('LEAD NEW')),
      ),
      GoRoute(
        path: '/app/import',
        builder: (_, _) => const Scaffold(body: Text('IMPORT')),
      ),
      GoRoute(
        path: '/app/settings',
        builder: (_, _) => const Scaffold(body: Text('SETTINGS')),
      ),
      GoRoute(
        path: '/app/attendance',
        builder: (_, _) => const Scaffold(body: Text('ATTENDANCE')),
      ),
    ],
  );
  return MultiProvider(
    providers: [
      Provider<OnboardingApi>.value(value: api ?? _FakeOnboardingApi()),
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(NotificationApi(client), state),
      ),
    ],
    child: MaterialApp.router(theme: buildAppTheme(), routerConfig: router),
  );
}

void _useSize(WidgetTester tester, double w, double h) {
  tester.view.physicalSize = Size(w, h);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(
    const Duration(milliseconds: 500),
  ); // entrance, no pumpAndSettle
}

void main() {
  testWidgets('Step 0 (Welcome) renders at 360px without overflow', (
    tester,
  ) async {
    _useSize(tester, 360, 780);
    await tester.pumpWidget(_wrap(initialStep: 0));
    await _settle(tester);

    expect(find.textContaining('Welcome to Anvatrix'), findsOneWidget);
    expect(find.textContaining('No sample leads'), findsOneWidget);
    expect(find.widgetWithText(AppButton, 'Next'), findsOneWidget);
    expect(find.textContaining('Step 1 of 4'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Step 1 (Team) offers a deep-link invite CTA', (tester) async {
    _useSize(tester, 360, 780);
    await tester.pumpWidget(_wrap(initialStep: 1));
    await _settle(tester);

    expect(find.text('Invite your team'), findsOneWidget);
    expect(find.widgetWithText(AppButton, 'Invite a teammate'), findsOneWidget);
    expect(find.widgetWithText(AppButton, 'Next'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Step 2 (Leads) offers manual-add + import CTAs', (tester) async {
    _useSize(tester, 360, 780);
    await tester.pumpWidget(_wrap(initialStep: 2));
    await _settle(tester);

    expect(find.text('Add your first leads'), findsOneWidget);
    expect(find.widgetWithText(AppButton, 'Add a lead'), findsOneWidget);
    expect(find.widgetWithText(AppButton, 'Import from Excel'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Step 3 (All set) is NOT a dead-end: actionable CTAs + the primary finishes the tour',
    (tester) async {
      _useSize(tester, 360, 780);
      await tester.pumpWidget(_wrap(initialStep: 3));
      await _settle(tester);

      // Repurposed from the dead "WhatsApp coming soon" placeholder into a real wrap-up.
      expect(find.textContaining('You\'re all set'), findsOneWidget);
      expect(find.widgetWithText(AppButton, 'Add your logo'), findsOneWidget);
      // The tour's audience is the OWNER (super_admin); the CTA points at Org overview.
      expect(
        find.widgetWithText(AppButton, 'See today logins'),
        findsOneWidget,
      );
      // WhatsApp survives ONLY as a single muted caption — flagged, never over-promised.
      expect(
        find.textContaining('WhatsApp messaging is on the way'),
        findsOneWidget,
      );
      expect(
        find.text('WhatsApp'),
        findsNothing,
        reason: 'the step-4 label is now "All set", not "WhatsApp"',
      );

      final cta = find.widgetWithText(AppButton, 'Go to my CRM');
      expect(cta, findsOneWidget);
      expect(
        tester.widget<AppButton>(cta).onPressed,
        isNotNull,
        reason:
            'the final step must finish the tour, never a disabled dead-end',
      );
      expect(find.textContaining('Step 4 of 4'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Step 3 "Go to my CRM" marks tour_completed and navigates to /app',
    (tester) async {
      _useSize(tester, 390, 844);
      final api = _FakeOnboardingApi();
      await tester.pumpWidget(_wrapRouted(initialStep: 3, api: api));
      await _settle(tester);

      await tester.tap(find.widgetWithText(AppButton, 'Go to my CRM'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('APP HOME'), findsOneWidget);
      expect(api.lastMark, 'tour_completed');
    },
  );

  testWidgets('Skip tour action leaves to /app and marks tour_completed', (
    tester,
  ) async {
    _useSize(tester, 390, 844);
    final api = _FakeOnboardingApi();
    await tester.pumpWidget(_wrapRouted(initialStep: 0, api: api));
    await _settle(tester);

    await tester.tap(find.byTooltip('Skip tour'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('APP HOME'), findsOneWidget);
    expect(api.lastMark, 'tour_completed');
  });

  testWidgets(
    'an already-completed tour self-redirects to /app (never re-shown)',
    (tester) async {
      _useSize(tester, 390, 844);
      // No debugInitialStep → the on-mount gate runs; getProgress reports completed.
      await tester.pumpWidget(
        _wrapRouted(api: _FakeOnboardingApi(completed: true)),
      );
      await tester.pump(); // postframe → _loadGate starts
      await tester.pump(); // getProgress microtask resolves → router.go('/app')
      await tester.pump(
        const Duration(milliseconds: 700),
      ); // let the route transition fully finish
      expect(
        find.text('APP HOME'),
        findsOneWidget,
        reason: 'a returning user is bounced past the tour',
      );
      expect(
        find.text('Get started'),
        findsNothing,
        reason: 'the tour route is fully gone after the redirect',
      );
    },
  );

  // (a) Day 66 — mobile no-overflow guard for the mid-flow steps (Back + Next both
  // present means the bottom bar laid out without clipping on a 360px phone).
  testWidgets(
    'Steps 1 and 2 render at 360px with no overflow and both Back/Next visible',
    (tester) async {
      _useSize(tester, 360, 780);

      for (final step in [1, 2]) {
        await tester.pumpWidget(_wrap(initialStep: step));
        await _settle(tester);
        expect(
          tester.takeException(),
          isNull,
          reason: 'step $step must not overflow at 360px',
        );
        expect(
          find.widgetWithText(AppButton, 'Back'),
          findsOneWidget,
          reason: 'step $step shows Back',
        );
        expect(
          find.widgetWithText(AppButton, 'Next'),
          findsOneWidget,
          reason: 'step $step shows Next',
        );
      }
    },
  );

  // (b) Day 66 — a deep-link CTA must use push (not go), so popping the sub-route
  // returns the human to the SAME step they left. On step 2, tap "Add a lead"
  // (-> push /app/leads/new), then pop, and assert the tour is still on step 2.
  testWidgets(
    'a step-2 deep-link pushes a sub-route and popping returns to step 2',
    (tester) async {
      _useSize(tester, 390, 844);
      await tester.pumpWidget(_wrapRouted(initialStep: 2));
      await _settle(tester);

      final cta = find.widgetWithText(AppButton, 'Add a lead');
      expect(cta, findsOneWidget);
      expect(
        tester.widget<AppButton>(cta).onPressed,
        isNotNull,
        reason: 'the deep-link CTA must be tappable',
      );

      await tester.tap(cta);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      // Pushed the sub-route on TOP (not replaced) — the tour is still mounted beneath.
      expect(find.text('LEAD NEW'), findsOneWidget);

      // Pop the sub-route the way a hardware/app back would.
      final router = GoRouter.of(tester.element(find.text('LEAD NEW')));
      router.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // Back on the tour, EXACTLY where we left it — step 2, not reset to step 0.
      expect(
        find.text('Add your first leads'),
        findsOneWidget,
        reason: 'returning from a pushed deep-link lands on the same step',
      );
      expect(find.textContaining('Step 3 of 4'), findsOneWidget);
    },
  );
}
