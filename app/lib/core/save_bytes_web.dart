import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

/// Web implementation of [saveBytes] (see `save_bytes.dart`).
///
/// Triggers a browser download of the bytes via a Blob + a temporary anchor —
/// exactly what the old `file_saver` web path did, but Dart-only (no plugin).
Future<void> saveBytes({
  required String name,
  required Uint8List bytes,
  required String ext,
  required String mime,
}) async {
  final blob = web.Blob(
    <JSAny>[bytes.toJS].toJS,
    web.BlobPropertyBag(type: mime),
  );
  final url = web.URL.createObjectURL(blob);
  final anchor = web.HTMLAnchorElement()
    ..href = url
    ..download = '$name.$ext'
    ..style.display = 'none';
  web.document.body?.appendChild(anchor);
  anchor.click();
  anchor.remove();
  web.URL.revokeObjectURL(url);
}
