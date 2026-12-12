import 'dart:typed_data';

import 'save_bytes_io.dart'
    if (dart.library.js_interop) 'save_bytes_web.dart' as impl;

/// Saves [bytes] to the device as a file named `<name>.<ext>` for the user.
///
/// This replaces the old `file_saver` plugin, which was removed because it
/// applied the Kotlin Gradle Plugin and tripped Flutter's built-in-Kotlin build
/// warning. The replacement uses only Dart-only / non-KGP packages already in the
/// project (`package:web` on web, `path_provider` on mobile/desktop).
///
/// - Web: triggers a browser download to the default Downloads folder.
/// - Android/desktop: writes the bytes into app storage (Android app-private
///   external dir, matching the old `file_saver` behaviour).
///
/// [mime] is the content type, e.g. `text/csv` or `application/pdf`.
Future<void> saveBytes({
  required String name,
  required Uint8List bytes,
  required String ext,
  required String mime,
}) =>
    impl.saveBytes(name: name, bytes: bytes, ext: ext, mime: mime);
