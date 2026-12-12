import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/signup_wizard_data.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/signup_wizard_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/auth_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/widgets/app_button.dart';

import 'support/app_text_field_finders.dart';

// Day 36 — signup wizard render smoke: Step 1 (Company) builds + validates at small
// widths with no overflow. (OTP dialog + later steps are run-verified in the app.)

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeAuthApi extends AuthApi {
  _FakeAuthApi() : super(_DummyClient());
  @override
  Future<void> otpSend({required String email, String? name}) async {}
  @override
  Future<bool> otpVerify({required String email, required String code}) async =>
      true;
}

Widget _wrap({int? initialStep, SignupWizardData? data}) => MultiProvider(
  providers: [Provider<AuthApi>.value(value: _FakeAuthApi())],
  child: MaterialApp(
    theme: buildAppTheme(),
    home: SignupWizardPage(
      debugInitialStep: initialStep,
      debugInitialData: data,
    ),
  ),
);

// Drives provision(): returns a canned session, or throws [error] (success/error paths).
class _ProvFakeAuthApi extends AuthApi {
  _ProvFakeAuthApi({this.error}) : super(_DummyClient());
  final Object? error;
  @override
  Future<void> otpSend({required String email, String? name}) async {}
  @override
  Future<bool> otpVerify({required String email, required String code}) async =>
      true;
  @override
  Future<AuthSession> provision({
    required String company,
    required String name,
    required String mobile,
    required String email,
    required String password,
    required String industryKey,
    required String planKey,
    String? city,
    String? stateCode,
    String? gstin,
    String? employeeBand,
    required String grievanceOfficerName,
    required String grievanceOfficerEmail,
    required bool termsAccepted,
    required bool dataAuthorityConfirmed,
    bool marketingOptin = false,
  }) async {
    if (error != null) throw error!;
    return const AuthSession(
      user: AppUser(
        id: 'u1',
        tenantId: 't1',
        role: 'super_admin',
        name: 'Asha Rao',
        email: 'asha@acme.test',
      ),
      accessToken: 'access-tok',
      refreshToken: 'refresh-tok',
    );
  }
}

// Routed harness: a real GoRouter (so router.go('/app') resolves to a sentinel screen)
// + AppState (so context.read<AppState>() works) + the provision-capable fake.
Widget _wrapRouted({
  required int initialStep,
  SignupWizardData? data,
  AppState? appState,
  AuthApi? authApi,
}) {
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => SignupWizardPage(
          debugInitialStep: initialStep,
          debugInitialData: data,
        ),
      ),
      GoRoute(
        path: '/app',
        builder: (_, _) => const Scaffold(body: Text('APP HOME')),
      ),
      // Day 40 — provision now lands on the onboarding tour, not /app directly.
      GoRoute(
        path: '/app/onboarding',
        builder: (_, _) => const Scaffold(body: Text('ONBOARDING TOUR')),
      ),
    ],
  );
  return MultiProvider(
    providers: [
      Provider<AuthApi>.value(value: authApi ?? _ProvFakeAuthApi()),
      ChangeNotifierProvider<AppState>.value(value: appState ?? AppState()),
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

// The wizard moved from `AppButton` to Material buttons when it was adopted
// (`D-036`). These match any button carrying the label, so they describe the
// BEHAVIOUR rather than which widget generation renders it.
//
// `find.byType(ButtonStyleButton)` does NOT work: byType compares the runtime
// type EXACTLY, so an abstract base never matches a FilledButton. It has to be
// a predicate.
Finder _button(String label) => find.ancestor(
  of: find.text(label),
  matching: find.byWidgetPredicate((Widget w) => w is ButtonStyleButton),
);
void main() {
  testWidgets('Company step renders at 360px without overflow', (tester) async {
    _useSize(tester, 360, 780);
    await tester.pumpWidget(_wrap());
    await tester.pump();
    await tester.pump(
      const Duration(milliseconds: 500),
    ); // settle entrance (no pumpAndSettle: overlay/anim)

    expect(find.text('Tell us about your company'), findsOneWidget);
    expect(findAppTextField('Company name *'), findsOneWidget);
    expect(findAppTextField('GSTIN (optional)'), findsOneWidget);
    expect(_button('Continue'), findsOneWidget);
    // Step indicator caption.
    expect(find.textContaining('Step 1 of 5'), findsOneWidget);
  });

  testWidgets('Continue blocks with a validation error on an empty company', (
    tester,
  ) async {
    _useSize(tester, 390, 844);
    await tester.pumpWidget(_wrap());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    final btn = _button('Continue');
    await tester.ensureVisible(btn);
    await tester.tap(btn);
    await tester.pump();

    expect(find.text('Company name is required'), findsOneWidget);
  });

  // ── Day 39 — Steps 2-4 (jumped via debugInitialStep so we skip Steps 0-1 + OTP) ──

  testWidgets(
    'Step 2 (Industry): Real Estate + Loan DSA + Jewellery + Edu-tech all active',
    (tester) async {
      _useSize(tester, 390, 844);
      await tester.pumpWidget(_wrap(initialStep: 2));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.text('Choose your industry'), findsOneWidget);
      expect(find.text('Real Estate'), findsOneWidget);
      expect(find.text('Loan DSA'), findsOneWidget);
      expect(find.text('Edu-tech'), findsOneWidget);
      expect(
        find.text('Jewellery'),
        findsOneWidget,
      ); // Jewellery — self-serve enabled 2026-06-11 (live, selectable)
      expect(
        find.text('Coming soon'),
        findsNothing,
      ); // all 4 industries live (edutech enabled 2026-06-16 per owner decision)
      expect(find.textContaining('Step 3 of 5'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Step 2 blocks Continue until an industry is picked, then clears the error',
    (tester) async {
      _useSize(tester, 390, 844);
      await tester.pumpWidget(_wrap(initialStep: 2));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      await tester.tap(_button('Continue'));
      await tester.pump();
      expect(find.text('Select an industry to continue'), findsOneWidget);

      await tester.tap(find.text('Real Estate'));
      await tester.pump();
      expect(
        find.text('Select an industry to continue'),
        findsNothing,
        reason: 'picking an industry clears the inline error',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Step 3 (Plan): renders Free + Starter with the 7-day trial copy',
    (tester) async {
      _useSize(tester, 390, 844);
      await tester.pumpWidget(_wrap(initialStep: 3));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.text('Pick a plan'), findsOneWidget);
      expect(find.text('Free'), findsOneWidget);
      expect(find.text('Starter'), findsOneWidget);
      expect(find.textContaining('7-day free trial'), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Step 4 (Finish): "Create workspace" is disabled until consent is ticked',
    (tester) async {
      _useSize(tester, 390, 900);
      final data = SignupWizardData()
        ..companyName = 'Acme Realty'
        ..city = 'Pune'
        ..stateCode = '27'
        ..adminName = 'Asha Rao'
        ..adminEmail = 'asha@acme.test'
        ..industryKey = 'real_estate'
        ..planKey = 'free';
      await tester.pumpWidget(_wrap(initialStep: 4, data: data));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.text('Review & create'), findsOneWidget);
      expect(find.textContaining('Acme Realty'), findsOneWidget);
      expect(find.textContaining('asha@acme.test'), findsOneWidget);
      expect(
        find.textContaining('Asha Rao'),
        findsOneWidget,
      ); // owner name in summary
      expect(
        find.textContaining('Real Estate'),
        findsOneWidget,
      ); // _industryLabel('real_estate')

      final create = _button('Create workspace');
      expect(create, findsOneWidget);
      expect(
        (tester.widget(create) as ButtonStyleButton).onPressed,
        isNull,
        reason:
            'Create workspace must stay disabled until Terms/Privacy is agreed',
      );

      // DPDP §10.3: BOTH mandatory gates are required — neither alone enables it.
      await tester.ensureVisible(find.byKey(const Key('consent_terms')));
      await tester.tap(find.byKey(const Key('consent_terms')));
      await tester.pump();
      expect(
        (tester.widget(create) as ButtonStyleButton).onPressed,
        isNull,
        reason:
            'Terms alone is not enough — the data-authority gate is unticked',
      );
      await tester.ensureVisible(find.byKey(const Key('consent_authority')));
      await tester.tap(find.byKey(const Key('consent_authority')));
      await tester.pump();
      expect(
        (tester.widget(create) as ButtonStyleButton).onPressed,
        isNotNull,
        reason: 'both mandatory gates ticked → Create workspace enables',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Step 2: Edu-tech is now selectable (enabled 2026-06-16) → clears the required gate',
    (tester) async {
      _useSize(tester, 390, 844);
      await tester.pumpWidget(_wrap(initialStep: 2));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      await tester.tap(_button('Continue'));
      await tester.pump();
      expect(
        find.text('Select an industry to continue'),
        findsOneWidget,
        reason: 'no industry picked yet → required-gate fires',
      );

      // Edu-tech is live now — tapping it selects the industry and clears the error.
      await tester.tap(find.text('Edu-tech'));
      await tester.pump();
      expect(
        find.text('Select an industry to continue'),
        findsNothing,
        reason: 'picking Edu-tech clears the inline error → it is selectable',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Step 3: tapping Starter wires planKey → the Step-4 summary shows the trial',
    (tester) async {
      _useSize(tester, 390, 900);
      final data = SignupWizardData()
        ..companyName = 'Acme Realty'
        ..adminName = 'Asha Rao'
        ..adminEmail = 'asha@acme.test'
        ..industryKey = 'real_estate';
      await tester.pumpWidget(_wrap(initialStep: 3, data: data));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      await tester.tap(find.text('Starter'));
      await tester.pump();
      await tester.tap(_button('Continue'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.text('Review & create'), findsOneWidget);
      expect(
        find.textContaining('Starter — 7-day free trial'),
        findsOneWidget,
        reason: 'planKey=starter flowed into _planLabel → the tap wiring works',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Step 4: consent → Create workspace provisions + navigates to the onboarding tour',
    (tester) async {
      _useSize(tester, 390, 900);
      final appState = AppState();
      final data = SignupWizardData()
        ..companyName = 'Acme Realty'
        ..adminName = 'Asha Rao'
        ..adminMobile = '9876543210'
        ..adminEmail = 'asha@acme.test'
        ..password = 'secret12'
        ..city = 'Pune'
        ..stateCode = '27'
        ..industryKey = 'real_estate'
        ..planKey = 'free'
        ..grievanceOfficerName = 'Priya Sharma'
        ..grievanceOfficerEmail = 'grievance@acme.test';
      await tester.pumpWidget(
        _wrapRouted(initialStep: 4, data: data, appState: appState),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      await tester.ensureVisible(find.byKey(const Key('consent_terms')));
      await tester.tap(find.byKey(const Key('consent_terms')));
      await tester.pump();
      await tester.ensureVisible(find.byKey(const Key('consent_authority')));
      await tester.tap(find.byKey(const Key('consent_authority')));
      await tester.pump();
      await tester.tap(_button('Create workspace'));
      await tester.pump(); // _provisioning → branded loader
      await tester.pump(
        const Duration(milliseconds: 400),
      ); // provision resolves → setSession → go('/app/onboarding')
      await tester.pump();

      expect(
        find.text('ONBOARDING TOUR'),
        findsOneWidget,
        reason:
            'navigated to the first-run onboarding tour after provision (Day 40)',
      );
      expect(
        appState.isAuthenticated,
        isTrue,
        reason: 'setSession ran with the new session',
      );
    },
  );

  testWidgets(
    'Step 4: a network failure shows an inline error banner + stays on Finish',
    (tester) async {
      _useSize(tester, 390, 900);
      final err = DioException(
        requestOptions: RequestOptions(path: '/auth/provision'),
        type: DioExceptionType.connectionError,
      );
      final data = SignupWizardData()
        ..companyName = 'Acme Realty'
        ..adminName = 'Asha Rao'
        ..adminMobile = '9876543210'
        ..adminEmail = 'asha@acme.test'
        ..password = 'secret12'
        ..industryKey = 'real_estate'
        ..planKey = 'free'
        ..grievanceOfficerName = 'Priya Sharma'
        ..grievanceOfficerEmail = 'grievance@acme.test';
      await tester.pumpWidget(
        _wrapRouted(
          initialStep: 4,
          data: data,
          authApi: _ProvFakeAuthApi(error: err),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      await tester.ensureVisible(find.byKey(const Key('consent_terms')));
      await tester.tap(find.byKey(const Key('consent_terms')));
      await tester.pump();
      await tester.ensureVisible(find.byKey(const Key('consent_authority')));
      await tester.tap(find.byKey(const Key('consent_authority')));
      await tester.pump();
      await tester.tap(_button('Create workspace'));
      await tester.pump();
      await tester.pump(
        const Duration(milliseconds: 400),
      ); // provision throws → _onProvisionError
      await tester.pump();

      expect(
        find.text('Review & create'),
        findsOneWidget,
        reason: 'stays on the Finish step',
      );
      expect(
        find.textContaining('Could not reach the server'),
        findsOneWidget,
        reason: 'a connection error surfaces as an inline banner (not a crash)',
      );
      expect(tester.takeException(), isNull);
    },
  );
}
