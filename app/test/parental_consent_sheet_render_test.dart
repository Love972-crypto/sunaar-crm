import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/parental_consent_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/widgets/app_button.dart';
import 'package:anvatrix_crm/widgets/parental_consent_sheet.dart';

import 'support/app_text_field_finders.dart';

// Day 143 — render guard for the guardian email-OTP sheet (DPDP §9): the two-phase flow
// (enter guardian → send → enter code → verify) builds at 360px with no overflow, and the
// "Send code" tap transitions to the code-entry phase.

class _FakeParentalConsentApi extends ParentalConsentApi {
  _FakeParentalConsentApi(super.client);
  int sendCalls = 0;
  @override
  Future<void> sendCode(
    String customerId, {
    required String guardianName,
    required String guardianEmail,
  }) async {
    sendCalls += 1;
  }

  @override
  Future<ParentalConsentStatus> verify(String customerId, String code) async =>
      const ParentalConsentStatus(required: true, verified: true);
}

Widget _wrap(ParentalConsentApi api) {
  return MultiProvider(
    providers: [Provider<ParentalConsentApi>.value(value: api)],
    child: MaterialApp(
      theme: buildAppTheme(),
      home: const Scaffold(body: ParentalConsentSheet(customerId: 'c1')),
    ),
  );
}

void _size(WidgetTester t, double w, double h) {
  t.view.physicalSize = Size(w, h);
  t.view.devicePixelRatio = 1.0;
  addTearDown(() {
    t.view.resetPhysicalSize();
    t.view.resetDevicePixelRatio();
  });
}

void main() {
  testWidgets('renders guardian fields + Send code at 360px', (tester) async {
    _size(tester, 360, 800);
    await tester.pumpWidget(
      _wrap(_FakeParentalConsentApi(ApiClient(AppState()))),
    );
    await tester.pump();

    expect(find.text('Verify parental consent'), findsOneWidget);
    expect(findAppTextField('Guardian name'), findsOneWidget);
    expect(findAppTextField('Guardian email'), findsOneWidget);
    expect(find.widgetWithText(AppButton, 'Send code'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Send code transitions to the code-entry phase', (tester) async {
    _size(tester, 390, 844);
    final api = _FakeParentalConsentApi(ApiClient(AppState()));
    await tester.pumpWidget(_wrap(api));
    await tester.pump();

    await tester.enterText(findAppTextField('Guardian name'), 'Sunita Sharma');
    await tester.enterText(
      findAppTextField('Guardian email'),
      'sunita@example.com',
    );
    await tester.tap(find.widgetWithText(AppButton, 'Send code'));
    await tester.pump(); // sendCode resolves
    await tester.pump(const Duration(milliseconds: 50));

    expect(api.sendCalls, 1);
    expect(findAppTextField('Verification code'), findsOneWidget);
    expect(find.widgetWithText(AppButton, 'Verify'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Send code is blocked by validation on an empty guardian email', (
    tester,
  ) async {
    _size(tester, 390, 844);
    final api = _FakeParentalConsentApi(ApiClient(AppState()));
    await tester.pumpWidget(_wrap(api));
    await tester.pump();

    await tester.tap(find.widgetWithText(AppButton, 'Send code'));
    await tester.pump();

    expect(api.sendCalls, 0, reason: 'validation blocks the send');
    expect(find.text('Guardian name is required'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
