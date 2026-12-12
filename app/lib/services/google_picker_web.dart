import 'dart:js_interop';
import 'dart:js_interop_unsafe';

// Bridges to window.anvatrixPickSheet (web/google_picker.js): GIS mints a drive.file token, then
// Google's Picker lets the user choose a spreadsheet. The result is { id, name, url } or null on cancel.
@JS('anvatrixPickSheet')
external JSPromise<JSAny?> _anvatrixPickSheet(JSObject opts);

extension type _Picked(JSObject _) implements JSObject {
  external String? get id;
  external String? get name;
  external String? get url;
}

Future<({String id, String name, String url})?> pickGoogleSheetImpl({
  required String clientId,
  required String apiKey,
}) async {
  final opts = JSObject();
  opts['clientId'] = clientId.toJS;
  opts['apiKey'] = apiKey.toJS;
  final res = await _anvatrixPickSheet(opts).toDart;
  if (res == null) return null;
  final p = _Picked(res as JSObject);
  final id = p.id ?? '';
  if (id.isEmpty) return null;
  final name = p.name;
  final url = p.url;
  return (
    id: id,
    name: (name == null || name.isEmpty) ? id : name,
    url: (url == null || url.isEmpty) ? 'https://docs.google.com/spreadsheets/d/$id/edit' : url,
  );
}
