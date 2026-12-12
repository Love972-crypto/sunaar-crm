import 'dart:js_interop';
import 'dart:js_interop_unsafe';

@JS('anvatrixWhatsAppEmbeddedSignup')
external JSPromise<JSAny?> _embeddedSignup(JSObject opts);

@JS('anvatrixWhatsAppEmbeddedSignupPreload')
external JSPromise<JSAny?> _preloadEmbeddedSignup(JSObject opts);

@JS('anvatrixWhatsAppEmbeddedSignupCancel')
external JSBoolean _cancelEmbeddedSignup();

extension type _EmbeddedSignupResult(JSObject _) implements JSObject {
  external String? get code;
  @JS('waba_id')
  external String? get wabaId;
  @JS('phone_number_id')
  external String? get phoneNumberId;
  @JS('redirect_uri')
  external String? get redirectUri;
  @JS('business_id')
  external String? get businessId;
}

Future<void> preloadWhatsAppEmbeddedSignupImpl({
  required String appId,
  required String graphApiVersion,
}) async {
  final opts = JSObject();
  opts['appId'] = appId.toJS;
  opts['graphApiVersion'] = graphApiVersion.toJS;
  await _preloadEmbeddedSignup(opts).toDart;
}

Future<
  ({
    String code,
    String wabaId,
    String phoneNumberId,
    String? businessId,
    String? redirectUri,
  })?
>
launchWhatsAppEmbeddedSignupImpl({
  required String appId,
  required String configId,
  required String graphApiVersion,
}) async {
  final opts = JSObject();
  opts['appId'] = appId.toJS;
  opts['configId'] = configId.toJS;
  opts['graphApiVersion'] = graphApiVersion.toJS;
  final res = await _embeddedSignup(opts).toDart;
  if (res == null) return null;
  final r = _EmbeddedSignupResult(res as JSObject);
  final code = r.code ?? '';
  final wabaId = r.wabaId ?? '';
  final phoneNumberId = r.phoneNumberId ?? '';
  if (code.isEmpty || wabaId.isEmpty || phoneNumberId.isEmpty) {
    throw StateError('embedded_signup_incomplete');
  }
  return (
    code: code,
    wabaId: wabaId,
    phoneNumberId: phoneNumberId,
    businessId: r.businessId,
    redirectUri: r.redirectUri,
  );
}

bool cancelWhatsAppEmbeddedSignupImpl() => _cancelEmbeddedSignup().toDart;
