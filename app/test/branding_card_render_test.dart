import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/tenant_brand_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/widgets/app_button.dart';
import 'package:anvatrix_crm/widgets/app_chip.dart';
import 'package:anvatrix_crm/widgets/branding_card.dart';

// UI-redesign smoke for the Day-186 white-label Branding card
// (component-first): the entitled state shows the color picker + logo uploader +
// custom-domain wizard; the NON-entitled state shows the Enterprise upgrade chip
// + nudge and disabled Save. Renders on desktop AND at 390px mobile with no
// overflow. Timed pumps — the card carries a brief CircularProgressIndicator.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeBrandApi extends TenantBrandApi {
  _FakeBrandApi({
    this.entitled = true,
    this.customDomain,
    this.domainStatus,
    this.dns,
  }) : super(_DummyClient());

  final bool entitled;
  final String? customDomain;
  final String? domainStatus;
  final BrandDnsChallenge? dns;

  WhiteLabelConfig _cfg() => WhiteLabelConfig(
    brandColor: null,
    logoUrl: null,
    customDomain: customDomain,
    domainStatus: domainStatus,
    domainVerifyToken: dns?.value,
    plan: entitled ? 'enterprise' : 'free',
    entitled: entitled,
    dnsChallenge: dns,
  );

  @override
  Future<WhiteLabelConfig> getConfig() async => _cfg();

  @override
  Future<WhiteLabelConfig> setBrandColor(String? brandColor) async => _cfg();

  @override
  Future<WhiteLabelConfig> setDomain(String customDomain) async => _cfg();

  @override
  Future<WhiteLabelConfig> verifyDomain() async => _cfg();

  @override
  Future<WhiteLabelConfig> removeDomain() async => _cfg();
}

Widget _wrap(_FakeBrandApi api) {
  return MultiProvider(
    providers: [Provider<TenantBrandApi>.value(value: api)],
    child: MaterialApp(
      theme: buildAppTheme(),
      home: Scaffold(
        body: SingleChildScrollView(child: BrandingCard(api: api)),
      ),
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

Future<void> _settle(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 60));
  await t.pump(const Duration(milliseconds: 60));
}

void main() {
  testWidgets(
    'entitled: color picker + logo + add-domain render, no upgrade chip',
    (t) async {
      _size(t, 1200, 1600);
      await t.pumpWidget(_wrap(_FakeBrandApi(entitled: true)));
      await _settle(t);

      expect(find.text('Branding'), findsOneWidget);
      expect(find.text('Brand color'), findsOneWidget);
      expect(find.text('Logo'), findsOneWidget);
      expect(find.text('Custom domain'), findsOneWidget);
      // Entitled → the Save color button is present (and enabled).
      expect(find.widgetWithText(AppButton, 'Save color'), findsOneWidget);
      expect(find.widgetWithText(AppButton, 'Add domain'), findsOneWidget);
      // No Enterprise upgrade chip when entitled.
      expect(find.widgetWithText(AppChip, 'Enterprise'), findsNothing);
      expect(t.takeException(), isNull, reason: 'entitled branding card threw');
    },
  );

  testWidgets(
    'NOT entitled: shows the Enterprise chip + upgrade nudge, disabled Save',
    (t) async {
      _size(t, 1200, 1600);
      await t.pumpWidget(_wrap(_FakeBrandApi(entitled: false)));
      await _settle(t);

      expect(find.text('Branding'), findsOneWidget);
      // The Enterprise upgrade affordance (header chip + inline banner copy).
      expect(find.widgetWithText(AppChip, 'Enterprise'), findsOneWidget);
      expect(find.textContaining('Enterprise feature'), findsOneWidget);
      // Save color renders but is disabled (no dead action — the tap is a no-op).
      final saveBtn = t.widget<AppButton>(
        find.widgetWithText(AppButton, 'Save color'),
      );
      expect(
        saveBtn.onPressed,
        isNull,
        reason: 'Save color must be disabled when not entitled',
      );
      expect(
        t.takeException(),
        isNull,
        reason: 'non-entitled branding card threw',
      );
    },
  );

  testWidgets(
    'a verified domain with a DNS challenge shows the copyable record + Verify',
    (t) async {
      _size(t, 1200, 1600);
      await t.pumpWidget(
        _wrap(
          _FakeBrandApi(
            entitled: true,
            customDomain: 'crm.acme.com',
            domainStatus: 'pending',
            dns: const BrandDnsChallenge(
              host: '_anvatrix.crm.acme.com',
              type: 'TXT',
              value: 'anvatrix-verify=abc123',
            ),
          ),
        ),
      );
      await _settle(t);

      expect(find.text('Your domain'), findsOneWidget); // AppCopyField label
      expect(find.text('Host / Name'), findsOneWidget);
      expect(find.text('Value'), findsOneWidget);
      expect(find.widgetWithText(AppButton, 'Verify DNS'), findsOneWidget);
      // The pending-DNS status chip.
      expect(find.widgetWithText(AppChip, 'Pending DNS'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('mobile 390: renders with no overflow', (t) async {
    _size(t, 390, 1800);
    await t.pumpWidget(_wrap(_FakeBrandApi(entitled: true)));
    await _settle(t);
    expect(find.text('Branding'), findsOneWidget);
    expect(
      t.takeException(),
      isNull,
      reason: 'mobile branding card overflowed/threw',
    );
  });
}
