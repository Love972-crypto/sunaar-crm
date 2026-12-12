import 'google_picker_stub.dart'
    if (dart.library.js_interop) 'google_picker_web.dart'
    as impl;

/// A spreadsheet the user chose via Google's own Picker. We never list their Drive — Google does,
/// and hands back only the chosen file (granted via the NON-restricted `drive.file` scope → no CASA).
class PickedSheet {
  const PickedSheet({required this.id, required this.name, required this.url});
  final String id;
  final String name;
  final String url;
}

/// Opens Google's file Picker so the user chooses ONE spreadsheet (WEB ONLY — the Picker is a browser
/// JS widget; on mobile/desktop this returns null and the page falls back to paste-a-link).
///
/// Returns the chosen sheet, or null on cancel / non-web. Throws on a token/Picker failure (the caller
/// maps it to a friendly message). [clientId] = the OAuth Web client id; [apiKey] = the Picker browser key.
Future<PickedSheet?> pickGoogleSheet({
  required String clientId,
  required String apiKey,
}) async {
  final r = await impl.pickGoogleSheetImpl(clientId: clientId, apiKey: apiKey);
  if (r == null) return null;
  return PickedSheet(id: r.id, name: r.name, url: r.url);
}
