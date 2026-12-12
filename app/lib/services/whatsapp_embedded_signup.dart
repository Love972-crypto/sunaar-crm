import 'whatsapp_embedded_signup_stub.dart'
    if (dart.library.js_interop) 'whatsapp_embedded_signup_web.dart'
    as impl;

class WhatsAppEmbeddedSignupResult {
  const WhatsAppEmbeddedSignupResult({
    required this.code,
    required this.wabaId,
    required this.phoneNumberId,
    this.businessId,
    this.redirectUri,
  });

  final String code;
  final String wabaId;
  final String phoneNumberId;
  final String? businessId;
  final String? redirectUri;
}

Future<WhatsAppEmbeddedSignupResult?> launchWhatsAppEmbeddedSignup({
  required String appId,
  required String configId,
  required String graphApiVersion,
}) async {
  final res = await impl.launchWhatsAppEmbeddedSignupImpl(
    appId: appId,
    configId: configId,
    graphApiVersion: graphApiVersion,
  );
  if (res == null) return null;
  return WhatsAppEmbeddedSignupResult(
    code: res.code,
    wabaId: res.wabaId,
    phoneNumberId: res.phoneNumberId,
    businessId: res.businessId,
    redirectUri: res.redirectUri,
  );
}

Future<void> preloadWhatsAppEmbeddedSignup({
  required String appId,
  required String graphApiVersion,
}) => impl.preloadWhatsAppEmbeddedSignupImpl(
  appId: appId,
  graphApiVersion: graphApiVersion,
);

/// Cancels the currently open browser attempt and releases its listeners/timers.
/// Returns false when there is no active web attempt (or on non-web platforms).
bool cancelWhatsAppEmbeddedSignup() => impl.cancelWhatsAppEmbeddedSignupImpl();
