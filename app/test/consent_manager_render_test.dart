import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/pages/app/consent_manager_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/customer_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/parental_consent_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

import 'support/g7_harness.dart';

/// Render guard for the Day-78 ConsentManagerPage: it paints all 7 channels + the do-not-contact
/// block with no layout crash, honestly disables channels the customer can't be reached on, and a
/// one-tap WITHDRAW (turning a marketing toggle off) calls the consent API. Render-verified, not
/// just analyzed (layout overflows are runtime-only).
class _FakeConsentApi extends CustomerApi {
  _FakeConsentApi(super.client, {required this.consent});

  CustomerConsent consent;
  int patchCalls = 0;
  String? lastChannel;
  bool? lastGranted;

  @override
  Future<CustomerConsent> fetchConsent(String id) async => consent;

  @override
  Future<void> patchConsent(
    String id, {
    required String channel,
    required bool granted,
    String? source,
    String? idempotencyKey,
  }) async {
    patchCalls += 1;
    lastChannel = channel;
    lastGranted = granted;
    // Reflect the change so the page's follow-up fetchConsent() sees the NEW state — otherwise the
    // page would re-sync to stale data and the switch would snap back, hiding a real UI regression.
    if (channel == 'do_not_contact') {
      consent = CustomerConsent(
        channels: consent.channels,
        doNotContact: !granted,
        hasPhone: consent.hasPhone,
        hasEmail: consent.hasEmail,
        audit: consent.audit,
      );
    } else {
      final ch = Map<String, bool>.from(consent.channels)..[channel] = granted;
      consent = CustomerConsent(
        channels: ch,
        doNotContact: consent.doNotContact,
        hasPhone: consent.hasPhone,
        hasEmail: consent.hasEmail,
        audit: consent.audit,
      );
    }
  }
}

// Day 143 — the page also fetches parental status. Default: not required (non-edu-tech), so the
// parental section never shows and the existing channel assertions are unaffected.
class _FakeParentalConsentApi extends ParentalConsentApi {
  _FakeParentalConsentApi(super.client, {this.required = false});
  final bool required;
  @override
  Future<ParentalConsentStatus> status(String customerId) async =>
      ParentalConsentStatus(required: required, verified: false);
}

CustomerConsent _consent({
  bool waPromo = true,
  bool dnc = false,
  bool hasPhone = true,
  bool hasEmail = true,
}) {
  return CustomerConsent(
    channels: {
      'whatsapp_promo': waPromo,
      'whatsapp_txn': true,
      'sms_promo': false,
      'sms_txn': true,
      'email_promo': false,
      'email_txn': true,
      'call': true,
    },
    doNotContact: dnc,
    hasPhone: hasPhone,
    hasEmail: hasEmail,
    audit: {
      'whatsapp_promo': ConsentAudit(
        action: waPromo ? 'granted' : 'withdrawn',
        source: 'ui',
        at: DateTime.now().subtract(const Duration(days: 2)),
      ),
    },
  );
}

void main() {
  // `textScale` is the ONLY addition to the existing helper: a MediaQuery placed
  // directly above the page (below MaterialApp, so it wins over the view's own
  // MediaQuery) carrying a TextScaler. Default 1.0 keeps every pre-existing test
  // byte-for-byte identical in behaviour.
  Widget wrap(
    CustomerApi api, {
    ParentalConsentApi? parentalApi,
    double textScale = 1.0,
  }) {
    final state = AppState();
    final notifApi = NotificationApi(ApiClient(state));
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<AppState>.value(value: state),
        Provider<CustomerApi>.value(value: api),
        Provider<ParentalConsentApi>.value(
          value: parentalApi ?? _FakeParentalConsentApi(ApiClient(state)),
        ),
        Provider<NotificationApi>.value(value: notifApi),
        ChangeNotifierProvider<NotificationsController>(
          create: (_) => NotificationsController(notifApi, state),
        ),
        ChangeNotifierProvider<ThemeController>(
          create: (_) => ThemeController.initial(),
        ),
      ],
      child: MaterialApp(
        theme: buildAppTheme(),
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: const ConsentManagerPage(id: 'c1', name: 'Anita'),
          ),
        ),
      ),
    );
  }

  testWidgets('renders all 7 channels + do-not-contact with no crash', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetDevicePixelRatio);
    // Tall surface so the lazy ListView builds every section (incl. the bottom do-not-contact card).
    await tester.binding.setSurfaceSize(const Size(400, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final api = _FakeConsentApi(ApiClient(AppState()), consent: _consent());
    await tester.pumpWidget(wrap(api));
    await tester.pump(); // resolve fetchConsent
    await tester.pump(const Duration(milliseconds: 50));

    expect(tester.takeException(), isNull);
    expect(find.text('WhatsApp'), findsWidgets);
    expect(find.text('SMS'), findsWidgets);
    expect(find.text('Email'), findsWidgets);
    expect(find.text('Calls'), findsWidgets);
    expect(find.text('Do not contact'), findsWidgets);
    // Channel toggles render (exact count is brittle under a lazy ListView; the section-title
    // asserts above already prove every section built).
    expect(find.byType(Switch), findsWidgets);
  });

  testWidgets('edu-tech lead surfaces the parental-consent section (DPDP §9)', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.binding.setSurfaceSize(const Size(400, 2000));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final api = _FakeConsentApi(ApiClient(AppState()), consent: _consent());
    await tester.pumpWidget(
      wrap(
        api,
        parentalApi: _FakeParentalConsentApi(
          ApiClient(AppState()),
          required: true,
        ),
      ),
    );
    await tester.pump(); // resolve fetchConsent + parental status
    await tester.pump(const Duration(milliseconds: 50));

    expect(tester.takeException(), isNull);
    expect(find.text('Parental consent'), findsWidgets);
    expect(find.text('Verify parental consent'), findsOneWidget);
    expect(
      find.textContaining('Outbound messaging is blocked'),
      findsOneWidget,
    );
  });

  testWidgets(
    'phone-less customer disables WhatsApp/SMS/Call + shows a note (no blank)',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.binding.setSurfaceSize(const Size(400, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final api = _FakeConsentApi(
        ApiClient(AppState()),
        consent: _consent(hasPhone: false),
      );
      await tester.pumpWidget(wrap(api));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(tester.takeException(), isNull);
      expect(
        find.text('Add a phone number to manage WhatsApp consent.'),
        findsOneWidget,
      );
      expect(find.text('Not applicable'), findsWidgets);
    },
  );

  testWidgets(
    'one-tap withdraw (marketing off) calls the consent API and does not crash',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.binding.setSurfaceSize(const Size(400, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final api = _FakeConsentApi(
        ApiClient(AppState()),
        consent: _consent(waPromo: true),
      );
      await tester.pumpWidget(wrap(api));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // The first switch is WhatsApp marketing (currently ON). Tapping it = withdraw — allowed for
      // any role, no confirm dialog (only transactional-OFF / block-ON confirm).
      await tester.tap(find.byType(Switch).first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(tester.takeException(), isNull);
      expect(api.patchCalls, 1);
      expect(api.lastChannel, 'whatsapp_promo');
      expect(api.lastGranted, false);
      // The persisted state moved → after the follow-up re-fetch the switch must reflect OFF
      // (proves the optimistic flip + re-sync land on the withdrawn state, not a snap-back).
      expect(tester.widget<Switch>(find.byType(Switch).first).value, isFalse);
    },
  );

  // ── the body gutter, one per band (`D-395`) ────────────────────────────────
  for (final band in const <({double width, double gutter, String name})>[
    (width: 1280, gutter: 28, name: 'desktop'),
    (width: 834, gutter: 20, name: 'tablet'),
    (width: 390, gutter: 16, name: 'mobile'),
  ]) {
    testWidgets('the consent body takes the ${band.gutter} gutter on '
        '${band.name}', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(band.width, 1000);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        wrap(_FakeConsentApi(ApiClient(AppState()), consent: _consent())),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));

      // `532:3473` pads 28/24, `4072:11657` pads 20/24 and `4072:9820` pads
      // 16/14/16/10 — where this was a flat 16 on every edge and every band.
      final ListView body = tester.widget<ListView>(find.byKey(consentBodyKey));
      final EdgeInsets pad = body.padding! as EdgeInsets;
      expect(pad.left, band.gutter);
      expect(pad.top, band.name == 'mobile' ? 14 : 24);
      expect(pad.bottom, band.name == 'mobile' ? 10 : 24);
      expect(tester.takeException(), isNull);
    });
  }

  // ── G7 reflow — every supported width (`test/support/g7_harness.dart`) ──────
  //
  // SCOPE, stated so the gap is visible rather than silent: this runs text
  // scales 1.0 and 1.3 ONLY. `G7.textScales` also carries **2.0**, which WCAG
  // SC 1.4.4 asks for, and it is DELIBERATELY OUT OF SCOPE for this pass. A
  // pass here is therefore NOT evidence that the consent screen survives 200%
  // text — nobody has checked that yet.
  //
  // Why the loop is written out instead of calling `g7Reflow`: that helper
  // iterates `G7.textScales` (all three, 2.0 included) and cannot be narrowed
  // from the call site. `G7.widths` and `G7Report` are reused verbatim, so the
  // band edges and the report-everything-at-once behaviour are the harness's.
  //
  // Two states, because they are two different layouts and a pass on one says
  // nothing about the other: the plain screen, and the widest-content state —
  // parental consent required (an icon + Expanded copy Row, plus a full-width
  // button) on a customer with no phone and no email, which is what puts the
  // longest strings ("Add a phone number to manage WhatsApp consent.") into the
  // narrowest boxes. Still NOT covered at any width: an in-flight save (the
  // spinner swaps for the Switch) and the error/loading views.
  for (final variant in const <({String name, bool parental, bool reachable})>[
    (name: 'default', parental: false, reachable: true),
    (name: 'parental required + unreachable', parental: true, reachable: false),
  ]) {
    testWidgets('G7 reflow (${variant.name}): every supported width at textScale '
        '1.0 and 1.3', (tester) async {
      // 2.0 deliberately omitted — see the SCOPE note above.
      const List<double> scales = <double>[1.0, 1.3];
      final report = G7Report();

      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final double width in G7.widths) {
        for (final double scale in scales) {
          // A RenderFlex reports its overflow exactly ONCE per render-object
          // lifetime (`_overflowReportNeeded` in debug_overflow_indicator.dart
          // is only reset on reassemble). Re-pumping the same widget types
          // would reuse the same render objects, so an overflow at 320px would
          // silence the identical overflow at 375px and the run would
          // under-report. Unmounting to a bare SizedBox between iterations
          // forces a genuinely fresh tree, so each width/scale is judged on its
          // own. Verified by breaking the page on purpose: 22/22 checks fired.
          await tester.pumpWidget(const SizedBox.shrink());

          tester.view.physicalSize = Size(width, scale >= 1.3 ? 3600 : 2400);
          tester.view.devicePixelRatio = 1;

          await tester.pumpWidget(
            wrap(
              _FakeConsentApi(
                ApiClient(AppState()),
                consent: _consent(
                  hasPhone: variant.reachable,
                  hasEmail: variant.reachable,
                ),
              ),
              parentalApi: _FakeParentalConsentApi(
                ApiClient(AppState()),
                required: variant.parental,
              ),
              textScale: scale,
            ),
          );
          // An overflow is reported from PAINT, so the whole page has to be on
          // screen: the surface above is tall enough for every section of the
          // lazy ListView to build *and* paint. Frames: resolve fetchConsent +
          // the parental status future, then let any entrance animation settle
          // (a still-running timer would fail the binding at teardown).
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 120));
          await tester.pump(const Duration(milliseconds: 400));

          final Object? boom = tester.takeException();
          report.check(
            boom == null,
            'consent/${variant.name}: overflow at ${width.toInt()}px, '
            'textScale $scale — $boom',
          );

          // Coverage guard, not decoration. Overflow is reported from PAINT, so
          // a page whose lower half never reached the screen would pass this
          // test without ever having been checked. Assert the LAST thing the
          // page builds actually landed inside the viewport; if the content
          // ever grows past the surface above, this fails loudly instead of
          // quietly narrowing what the reflow check covered. Verified by
          // shrinking the surface on purpose: 22/22 checks fired.
          final Finder tail = find.textContaining('Opt-outs apply immediately');
          final bool tailPainted =
              tail.evaluate().isNotEmpty &&
              tester.getRect(tail).bottom <= tester.view.physicalSize.height;
          report.check(
            tailPainted,
            'consent/${variant.name}: at ${width.toInt()}px, textScale $scale '
            'the page bottom never reached the screen — the reflow check above '
            'only saw part of the page',
          );
        }
      }

      expect(report.passed, isTrue, reason: report.toString());
    });
  }
}
