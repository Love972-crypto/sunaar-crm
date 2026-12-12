import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/facebook_connect_api.dart';
import 'package:anvatrix_crm/services/google_sheets_connect_api.dart';
import 'package:anvatrix_crm/services/lead_forms_api.dart';
import 'package:anvatrix_crm/services/lead_webhooks_api.dart';
import 'package:anvatrix_crm/services/whatsapp_connect_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/integration_status_controller.dart';

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeWhatsAppApi extends WhatsAppConnectApi {
  _FakeWhatsAppApi() : super(_DummyClient());

  @override
  Future<WaConnection> get() async => const WaConnection(
    connected: false,
    phoneNumberId: null,
    wabaId: null,
    accessTokenSet: false,
    webhookConfigured: false,
    webhookVerifyTokenSet: false,
    appSecretSet: false,
    webhookUrl: null,
    notMigrated: false,
    embeddedSignupConfigured: false,
    embeddedSignupAppId: null,
    embeddedSignupConfigId: null,
    graphApiVersion: 'v26.0',
  );
}

class _FakeFacebookApi extends FacebookConnectApi {
  _FakeFacebookApi(this.load, {this.loadInstagram}) : super(_DummyClient());

  final Future<FbConnection> Function() load;
  final Future<FbConnection> Function()? loadInstagram;

  @override
  Future<FbConnection> get() => load();

  @override
  Future<FbConnection> getInstagram() => (loadInstagram ?? load).call();
}

class _FakeGoogleSheetsApi extends GoogleSheetsConnectApi {
  _FakeGoogleSheetsApi() : super(_DummyClient());

  @override
  Future<GsConnection> get() async => const GsConnection(
    connected: false,
    status: null,
    accountEmail: null,
    googleConfigured: true,
    notMigrated: false,
    pollIntervalSeconds: 300,
  );
}

class _FakeLeadFormsApi extends LeadFormsApi {
  _FakeLeadFormsApi() : super(_DummyClient());

  @override
  Future<List<LeadForm>> list() async => const [];
}

class _FakeLeadWebhooksApi extends LeadWebhooksApi {
  _FakeLeadWebhooksApi() : super(_DummyClient());

  @override
  Future<
    ({List<LeadWebhook> webhooks, bool notMigrated, bool encryptionConfigured})
  >
  list() async => (
    webhooks: const <LeadWebhook>[],
    notMigrated: false,
    encryptionConfigured: true,
  );
}

IntegrationStatusController _controller(FacebookConnectApi facebookApi) =>
    IntegrationStatusController(
      whatsAppApi: _FakeWhatsAppApi(),
      facebookApi: facebookApi,
      googleSheetsApi: _FakeGoogleSheetsApi(),
      leadFormsApi: _FakeLeadFormsApi(),
      leadWebhooksApi: _FakeLeadWebhooksApi(),
    );

const _connectedNeedsReview = FbConnection(
  connected: true,
  status: 'active',
  pageId: 'page-1',
  pageTokenSet: true,
  webhookUrl: 'https://crmapi.test/v1/webhooks/meta',
  metaAppConfigured: true,
  encryptionReady: true,
  notMigrated: false,
  productionReady: false,
  instagram: FbInstagramConnection(
    connected: true,
    username: 'brand',
    productionReady: false,
  ),
);

const _legacyReadyWithoutBusinessLogin = FbConnection(
  connected: true,
  status: 'active',
  pageId: 'page-legacy',
  pageTokenSet: true,
  webhookUrl: 'https://crmapi.test/v1/webhooks/meta',
  metaAppConfigured: true,
  encryptionReady: true,
  notMigrated: false,
  productionReady: true,
  instagram: FbInstagramConnection(
    connected: true,
    username: 'legacy_brand',
    productionReady: true,
  ),
);

const _instagramReadyFacebookBlocked = FbConnection(
  connected: true,
  status: 'active',
  pageId: 'page-facebook-review',
  pageTokenSet: true,
  webhookUrl: 'https://crmapi.test/v1/webhooks/meta',
  metaAppConfigured: true,
  encryptionReady: true,
  notMigrated: false,
  businessLoginConfigured: false,
  productionReady: false,
  instagramBusinessLoginConfigured: true,
  instagram: FbInstagramConnection(
    connected: true,
    username: 'independent_brand',
    businessLoginConfigured: true,
    productionReady: true,
  ),
);

const _facebookReady = FbConnection(
  connected: true,
  status: 'active',
  pageId: 'page-facebook-only',
  pageTokenSet: true,
  webhookUrl: 'https://crmapi.test/v1/webhooks/meta',
  metaAppConfigured: true,
  encryptionReady: true,
  notMigrated: false,
  businessLoginConfigured: true,
  productionReady: true,
);

const _instagramReady = FbConnection(
  connected: false,
  status: null,
  pageId: null,
  pageTokenSet: false,
  webhookUrl: 'https://crmapi.test/v1/webhooks/meta',
  metaAppConfigured: true,
  encryptionReady: true,
  notMigrated: false,
  instagramBusinessLoginConfigured: true,
  instagram: FbInstagramConnection(
    connected: true,
    status: 'active',
    username: 'instagram_only',
    businessLoginConfigured: true,
    productionReady: true,
  ),
);

const _directInstagramReadyWithoutPageLogin = FbConnection(
  connected: false,
  status: null,
  pageId: null,
  pageTokenSet: false,
  webhookUrl: 'https://crmapi.test/v1/webhooks/meta',
  metaAppConfigured: true,
  encryptionReady: true,
  notMigrated: false,
  instagramBusinessLoginConfigured: true,
  instagram: FbInstagramConnection(
    connected: true,
    status: 'active',
    username: 'direct_only',
    connectionMethod: InstagramConnectionMethod.instagramBusiness,
    requiresFacebookPage: false,
    businessLoginConfigured: true,
    instagramBusinessLoginConfigured: true,
    facebookPageLoginConfigured: false,
    productionReady: true,
  ),
);

const _disconnected = FbConnection(
  connected: false,
  status: null,
  pageId: null,
  pageTokenSet: false,
  webhookUrl: 'https://crmapi.test/v1/webhooks/meta',
  metaAppConfigured: true,
  encryptionReady: true,
  notMigrated: false,
);

const _tokenExpired = FbConnection(
  connected: false,
  status: 'token_expired',
  pageId: 'page-1',
  pageTokenSet: true,
  webhookUrl: 'https://crmapi.test/v1/webhooks/meta',
  metaAppConfigured: true,
  encryptionReady: true,
  notMigrated: false,
  productionReady: false,
);

const _encryptionBlocked = FbConnection(
  connected: false,
  status: null,
  pageId: null,
  pageTokenSet: false,
  webhookUrl: 'https://crmapi.test/v1/webhooks/meta',
  metaAppConfigured: true,
  encryptionReady: false,
  notMigrated: false,
);

void main() {
  test(
    'successful disconnect wins over an older in-flight status response',
    () async {
      final facebook = Completer<FbConnection>();
      final instagram = Completer<FbConnection>();
      final status = _controller(
        _FakeFacebookApi(
          () => facebook.future,
          loadInstagram: () => instagram.future,
        ),
      );
      addTearDown(status.dispose);

      final refresh = status.refresh();
      status.markMetaDisconnected(MetaConnectionTarget.facebook);
      facebook.complete(_facebookReady);
      instagram.complete(_instagramReady);
      await refresh;

      expect(status.facebookStatusKnown, isTrue);
      expect(status.facebookConnected, isFalse);
      expect(status.facebookNeedsAction, isFalse);
      expect(status.instagramConnected, isTrue);
    },
  );

  test('FbConnection encryption readiness fails closed when omitted', () {
    final omitted = FbConnection.fromResponse({
      'facebook': <String, dynamic>{},
    });
    final configured = FbConnection.fromResponse({
      'facebook': <String, dynamic>{'encryption_ready': true},
    });

    expect(omitted.encryptionReady, false);
    expect(configured.encryptionReady, true);
  });

  test('deployment-blocked Meta setup is action-needed, not disconnected', () {
    final status = IntegrationStatusController.test(
      facebookSetupBlocked: true,
      instagramSetupBlocked: true,
    );
    addTearDown(status.dispose);

    expect(status.facebookStatusKnown, true);
    expect(status.facebookConnected, false);
    expect(status.facebookNeedsAction, true);
    expect(status.instagramStatusKnown, true);
    expect(status.instagramConnected, false);
    expect(status.instagramNeedsAction, true);
  });

  test('expired Meta access is action-needed, not disconnected', () async {
    final status = _controller(_FakeFacebookApi(() async => _tokenExpired));
    addTearDown(status.dispose);

    await status.refresh();

    expect(status.facebookStatusKnown, true);
    expect(status.facebookConnected, false);
    expect(status.facebookNeedsAction, true);
    expect(status.instagramNeedsAction, true);
  });

  test('missing credential encryption is action-needed', () async {
    final status = _controller(
      _FakeFacebookApi(() async => _encryptionBlocked),
    );
    addTearDown(status.dispose);

    await status.refresh();

    expect(status.facebookStatusKnown, true);
    expect(status.facebookConnected, false);
    expect(status.facebookNeedsAction, true);
    expect(status.instagramNeedsAction, true);
  });

  test(
    'legacy production flag without Business Login is action-needed',
    () async {
      final status = _controller(
        _FakeFacebookApi(() async => _legacyReadyWithoutBusinessLogin),
      );
      addTearDown(status.dispose);

      await status.refresh();

      expect(status.facebookConnected, true);
      expect(status.facebookNeedsAction, true);
      expect(status.instagramConnected, true);
      expect(status.instagramNeedsAction, true);
    },
  );

  test('Instagram readiness does not inherit Facebook blockers', () async {
    final status = _controller(
      _FakeFacebookApi(() async => _instagramReadyFacebookBlocked),
    );
    addTearDown(status.dispose);

    await status.refresh();

    expect(status.facebookConnected, true);
    expect(status.facebookNeedsAction, true);
    expect(status.instagramConnected, true);
    expect(status.instagramNeedsAction, false);
  });

  test('direct Instagram readiness ignores the inactive Page login', () async {
    final status = _controller(
      _FakeFacebookApi(
        () async => _facebookReady,
        loadInstagram: () async => _directInstagramReadyWithoutPageLogin,
      ),
    );
    addTearDown(status.dispose);

    await status.refresh();

    expect(status.instagramStatusKnown, true);
    expect(status.instagramConnected, true);
    expect(status.instagramNeedsAction, false);
  });

  test('Facebook status failure does not erase Instagram status', () async {
    final status = _controller(
      _FakeFacebookApi(
        () async => throw StateError('Facebook status unavailable'),
        loadInstagram: () async => _instagramReady,
      ),
    );
    addTearDown(status.dispose);

    await status.refresh();

    expect(status.facebookStatusKnown, false);
    expect(status.facebookConnected, false);
    expect(status.facebookNeedsAction, false);
    expect(status.instagramStatusKnown, true);
    expect(status.instagramConnected, true);
    expect(status.instagramNeedsAction, false);
  });

  test('Instagram status failure does not erase Facebook status', () async {
    final status = _controller(
      _FakeFacebookApi(
        () async => _facebookReady,
        loadInstagram: () async =>
            throw StateError('Instagram status unavailable'),
      ),
    );
    addTearDown(status.dispose);

    await status.refresh();

    expect(status.facebookStatusKnown, true);
    expect(status.facebookConnected, true);
    expect(status.facebookNeedsAction, false);
    expect(status.instagramStatusKnown, false);
    expect(status.instagramConnected, false);
    expect(status.instagramNeedsAction, false);
  });

  test('disconnected Instagram does not inherit Facebook readiness', () {
    final status = IntegrationStatusController.test(
      facebookConnected: true,
      instagramConnected: false,
    );
    addTearDown(status.dispose);

    expect(status.facebookNeedsAction, false);
    expect(status.instagramNeedsAction, false);
  });

  test(
    'transient Meta refresh keeps the last connection snapshot unavailable',
    () async {
      var fail = false;
      var response = _connectedNeedsReview;
      final status = _controller(
        _FakeFacebookApi(() async {
          if (fail) throw StateError('temporary Meta outage');
          return response;
        }),
      );
      addTearDown(status.dispose);

      await status.refresh();
      expect(status.facebookStatusKnown, true);
      expect(status.facebookConnected, true);
      expect(status.facebookNeedsAction, true);
      expect(status.instagramStatusKnown, true);
      expect(status.instagramConnected, true);
      expect(status.instagramNeedsAction, true);

      fail = true;
      await status.refresh();

      expect(status.loaded, true);
      expect(status.loading, false);
      expect(status.facebookStatusKnown, false);
      expect(status.facebookConnected, true);
      expect(status.instagramStatusKnown, false);
      expect(status.instagramConnected, true);

      fail = false;
      response = _disconnected;
      await status.refresh();

      expect(status.facebookStatusKnown, true);
      expect(status.facebookConnected, false);
      expect(status.instagramStatusKnown, true);
      expect(status.instagramConnected, false);
    },
  );

  test('failed first Meta load stays unknown and disconnected', () async {
    final status = _controller(
      _FakeFacebookApi(() async => throw StateError('Meta unavailable')),
    );
    addTearDown(status.dispose);

    await status.refresh();

    expect(status.loaded, true);
    expect(status.loading, false);
    expect(status.facebookStatusKnown, false);
    expect(status.facebookConnected, false);
    expect(status.facebookNeedsAction, false);
    expect(status.instagramStatusKnown, false);
    expect(status.instagramConnected, false);
    expect(status.instagramNeedsAction, false);
  });
}
