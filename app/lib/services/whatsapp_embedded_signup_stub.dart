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
}) async => null;

Future<void> preloadWhatsAppEmbeddedSignupImpl({
  required String appId,
  required String graphApiVersion,
}) async {}

bool cancelWhatsAppEmbeddedSignupImpl() => false;
