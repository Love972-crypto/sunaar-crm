// ignore_for_file: prefer_initializing_formals

import 'package:flutter/foundation.dart';

import '../services/facebook_connect_api.dart';
import '../services/google_sheets_connect_api.dart';
import '../services/lead_forms_api.dart';
import '../services/lead_webhooks_api.dart';
import '../services/whatsapp_connect_api.dart';

class IntegrationStatusController extends ChangeNotifier {
  IntegrationStatusController({
    required WhatsAppConnectApi whatsAppApi,
    required FacebookConnectApi facebookApi,
    required GoogleSheetsConnectApi googleSheetsApi,
    required LeadFormsApi leadFormsApi,
    required LeadWebhooksApi leadWebhooksApi,
  }) : _whatsAppApi = whatsAppApi,
       _facebookApi = facebookApi,
       _googleSheetsApi = googleSheetsApi,
       _leadFormsApi = leadFormsApi,
       _leadWebhooksApi = leadWebhooksApi;

  IntegrationStatusController.test({
    bool whatsAppConnected = false,
    bool facebookConnected = false,
    bool facebookSetupBlocked = false,
    bool facebookTokenExpired = false,
    bool instagramConnected = false,
    bool instagramSetupBlocked = false,
    bool googleSheetsConnected = false,
    bool websiteConnected = false,
    bool webhookConnected = false,
  }) : _whatsAppApi = null,
       _facebookApi = null,
       _googleSheetsApi = null,
       _leadFormsApi = null,
       _leadWebhooksApi = null,
       _whatsAppConnected = whatsAppConnected,
       _facebookConnected = facebookConnected,
       _facebookProductionReady = facebookConnected,
       _facebookSetupBlocked = facebookSetupBlocked,
       _facebookTokenExpired = facebookTokenExpired,
       _facebookStatusKnown = true,
       _instagramConnected = instagramConnected,
       _instagramProductionReady = instagramConnected,
       _instagramSetupBlocked = instagramSetupBlocked,
       _instagramStatusKnown = true,
       _googleSheetsConnected = googleSheetsConnected,
       _websiteConnected = websiteConnected,
       _webhookConnected = webhookConnected,
       _loaded = true;

  final WhatsAppConnectApi? _whatsAppApi;
  final FacebookConnectApi? _facebookApi;
  final GoogleSheetsConnectApi? _googleSheetsApi;
  final LeadFormsApi? _leadFormsApi;
  final LeadWebhooksApi? _leadWebhooksApi;

  bool _loading = false;
  bool _loaded = false;
  bool _whatsAppConnected = false;
  bool _facebookConnected = false;
  bool _facebookProductionReady = false;
  bool _facebookSetupBlocked = false;
  bool _facebookTokenExpired = false;
  bool _facebookStatusKnown = false;
  bool _instagramConnected = false;
  bool _instagramProductionReady = false;
  bool _instagramSetupBlocked = false;
  bool _instagramStatusKnown = false;
  bool _googleSheetsConnected = false;
  bool _websiteConnected = false;
  bool _webhookConnected = false;
  int _facebookStateRevision = 0;
  int _instagramStateRevision = 0;

  bool get loading => _loading;
  bool get loaded => _loaded;
  bool get whatsAppConnected => _whatsAppConnected;
  bool get facebookConnected => _facebookConnected;
  bool get facebookStatusKnown => _facebookStatusKnown;
  bool get facebookNeedsAction =>
      _facebookStatusKnown &&
      (_facebookSetupBlocked ||
          _facebookTokenExpired ||
          (_facebookConnected && !_facebookProductionReady));
  bool get instagramConnected => _instagramConnected;
  bool get instagramStatusKnown => _instagramStatusKnown;
  bool get instagramNeedsAction =>
      _instagramStatusKnown &&
      (_instagramSetupBlocked ||
          (_instagramConnected && !_instagramProductionReady));
  bool get googleSheetsConnected => _googleSheetsConnected;
  bool get websiteConnected => _websiteConnected;
  bool get webhookConnected => _webhookConnected;

  /// Applies a successful server-side disconnect immediately. This prevents a
  /// stale in-flight readiness refresh from briefly restoring the retired
  /// connector in navigation while the follow-up status read is still running.
  void markMetaDisconnected(MetaConnectionTarget target) {
    if (target == MetaConnectionTarget.instagram) {
      _instagramStateRevision += 1;
      _instagramConnected = false;
      _instagramProductionReady = false;
      _instagramSetupBlocked = false;
      _instagramStatusKnown = true;
    } else {
      _facebookStateRevision += 1;
      _facebookConnected = false;
      _facebookProductionReady = false;
      _facebookSetupBlocked = false;
      _facebookTokenExpired = false;
      _facebookStatusKnown = true;
    }
    notifyListeners();
  }

  Future<T?> _tryLoad<T>(Future<T> Function() load) async {
    try {
      return await load();
    } catch (_) {
      return null;
    }
  }

  Future<void> refresh({bool silent = false}) async {
    if (_loading) return;
    final whatsAppApi = _whatsAppApi;
    final facebookApi = _facebookApi;
    final googleSheetsApi = _googleSheetsApi;
    final leadFormsApi = _leadFormsApi;
    final leadWebhooksApi = _leadWebhooksApi;
    if (whatsAppApi == null ||
        facebookApi == null ||
        googleSheetsApi == null ||
        leadFormsApi == null ||
        leadWebhooksApi == null) {
      _loaded = true;
      return;
    }

    _loading = true;
    final facebookStateRevision = _facebookStateRevision;
    final instagramStateRevision = _instagramStateRevision;
    if (!silent) notifyListeners();

    final whatsAppFuture = _tryLoad(whatsAppApi.get);
    final facebookFuture = _tryLoad(facebookApi.get);
    final instagramFuture = _tryLoad(facebookApi.getInstagram);
    final sheetsFuture = _tryLoad(googleSheetsApi.get);
    final formsFuture = _tryLoad(leadFormsApi.list);
    final webhooksFuture = _tryLoad(leadWebhooksApi.list);

    final whatsApp = await whatsAppFuture;
    final facebook = await facebookFuture;
    final instagram = await instagramFuture;
    final sheets = await sheetsFuture;
    final forms = await formsFuture;
    final webhooks = await webhooksFuture;

    _whatsAppConnected = whatsApp?.connected == true;
    if (facebookStateRevision != _facebookStateRevision) {
      // A successful disconnect is newer than these network responses. Keep
      // the authoritative local disconnect state; a later refresh will read
      // the sanitized server snapshot.
    } else if (facebook == null) {
      // A transient readiness failure must not make an already-connected Meta
      // account disappear from navigation. Keep the last authoritative
      // connection/readiness snapshot, but mark it unavailable so the hub
      // offers the setup recovery path instead of presenting stale data as
      // current. On first load the cached booleans are still their safe false
      // defaults, so an unknown response can never invent a connection.
      _facebookStatusKnown = false;
    } else {
      _facebookConnected = facebook.connected;
      _facebookProductionReady = facebook.publicClientReady;
      _facebookSetupBlocked =
          facebook.notMigrated ||
          !facebook.metaAppConfigured ||
          !facebook.encryptionReady;
      _facebookTokenExpired =
          facebook.status?.trim().toLowerCase() == 'token_expired';
      _facebookStatusKnown = true;
    }
    if (instagramStateRevision != _instagramStateRevision) {
      // See the Facebook branch above; both requests belong to one snapshot.
    } else if (instagram == null) {
      // Instagram status is fetched independently, so a Facebook outage never
      // erases its last authoritative state (and vice versa).
      _instagramStatusKnown = false;
    } else {
      final instagramConnection = instagram.instagram;
      _instagramConnected = instagramConnection?.connected == true;
      _instagramProductionReady =
          instagramConnection?.publicClientReady == true;
      _instagramSetupBlocked =
          instagram.notMigrated ||
          !instagram.metaAppConfigured ||
          !instagram.encryptionReady ||
          instagramConnection?.anyLoginMethodConfigured != true ||
          (instagramConnection?.connected == true &&
              instagramConnection?.activeLoginMethodConfigured != true) ||
          instagramConnection?.status?.trim().toLowerCase() == 'token_expired';
      _instagramStatusKnown = true;
    }
    _googleSheetsConnected = sheets?.connected == true;
    _websiteConnected = (forms ?? const []).any((form) => form.isActive);
    _webhookConnected = (webhooks?.webhooks ?? const []).any(
      (hook) => hook.isActive,
    );
    _loaded = true;
    _loading = false;
    notifyListeners();
  }
}
