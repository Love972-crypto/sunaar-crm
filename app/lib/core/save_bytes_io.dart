import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

/// Mobile/desktop implementation of [saveBytes] (see `save_bytes.dart`).
///
/// Writes the bytes to app storage. On Android this is the app-private external
/// files dir (mirrors the old `file_saver` 0.4.x behaviour, which wrote to
/// `getExternalFilesDir(null)`); elsewhere it falls back to the application
/// documents dir. [mime] is unused off-web and kept only for a uniform API.
Future<void> saveBytes({
  required String name,
  required Uint8List bytes,
  required String ext,
  required String mime,
}) async {
  Directory? dir;
  if (Platform.isAndroid) {
    dir = await getExternalStorageDirectory();
  }
  dir ??= await getApplicationDocumentsDirectory();
  final file = File('${dir.path}${Platform.pathSeparator}$name.$ext');
  await file.writeAsBytes(bytes, flush: true);
}
