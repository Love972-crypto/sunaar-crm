// Non-web fallback — the Google Picker is a browser-only JS widget. On mobile/desktop the Connect
// page hides the "Choose from Google" button and uses paste-a-link instead, so this just returns null.
Future<({String id, String name, String url})?> pickGoogleSheetImpl({
  required String clientId,
  required String apiKey,
}) async =>
    null;
