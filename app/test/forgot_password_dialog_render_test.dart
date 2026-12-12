import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/pages/auth/forgot_password_dialog.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/auth_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';

// Render coverage for the password-reset dialog (wired Day 70 — the "Forgot
// password?" link was a dead no-op before). Mirrors the signup-wizard test's
// fake-AuthApi pattern so no real network is touched.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeAuthApi extends AuthApi {
  _FakeAuthApi() : super(_DummyClient());
  String? sentTo;
  int calls = 0;
  @override
  Future<void> forgotPassword({required String email}) async {
    calls++;
    sentTo = email;
  }
}

Widget _wrap(AuthApi api, {String initialEmail = ''}) => MaterialApp(
  theme: buildAppTheme(),
  home: Scaffold(
    body: ForgotPasswordDialog(authApi: api, initialEmail: initialEmail),
  ),
);

void main() {
  testWidgets('renders the form: heading, email field, Send + Cancel', (
    tester,
  ) async {
    await tester.pumpWidget(_wrap(_FakeAuthApi()));
    await tester.pump();

    expect(find.text('Reset your password'), findsOneWidget);
    expect(find.text('Email'), findsOneWidget); // AuthField label
    expect(find.text('Send reset link'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);
    // Not yet in the confirmation state.
    expect(find.text('Check your email'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('pre-fills the email passed in (from the login form)', (
    tester,
  ) async {
    await tester.pumpWidget(
      _wrap(_FakeAuthApi(), initialEmail: 'asha@acme.test'),
    );
    await tester.pump();
    expect(find.text('asha@acme.test'), findsOneWidget);
  });

  testWidgets('Send reset link → POSTs the email + shows the confirmation', (
    tester,
  ) async {
    final fake = _FakeAuthApi();
    await tester.pumpWidget(_wrap(fake, initialEmail: 'asha@acme.test'));
    await tester.pump();

    await tester.tap(find.text('Send reset link'));
    await tester.pump(); // _submitting = true
    await tester.pump(); // forgotPassword() future resolves
    await tester.pump(); // _sent = true rebuild

    expect(fake.calls, 1);
    expect(fake.sentTo, 'asha@acme.test');
    expect(find.text('Check your email'), findsOneWidget);
    expect(find.text('Done'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
