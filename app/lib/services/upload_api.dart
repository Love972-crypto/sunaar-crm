import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:http/http.dart' as http;

import 'api_client.dart';

/// Max image size accepted client-side (the presign has no size enforcement).
const int kMaxImageBytes = 5 * 1024 * 1024; // 5 MB

/// A picked image ready to upload.
class PickedImage {
  const PickedImage({
    required this.bytes,
    required this.contentType,
    required this.name,
  });
  final Uint8List bytes;
  final String contentType; // image/png | image/jpeg | image/webp
  final String name;
}

const Map<String, String> _ext2ct = {
  'png': 'image/png',
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'webp': 'image/webp',
};

/// Thrown when the user picked an image we can't accept (type / size).
class ImagePickError implements Exception {
  ImagePickError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Open the native file picker filtered to images. Returns null if cancelled.
/// Throws [ImagePickError] for an unsupported type or an over-size file.
Future<PickedImage?> pickImage() async {
  const group = XTypeGroup(
    label: 'Images',
    extensions: ['png', 'jpg', 'jpeg', 'webp'],
    mimeTypes: ['image/png', 'image/jpeg', 'image/webp'],
    uniformTypeIdentifiers: [
      'public.png',
      'public.jpeg',
      'org.webmproject.webp',
    ],
  );
  final file = await openFile(acceptedTypeGroups: [group]);
  if (file == null) return null;
  final ext = file.name.contains('.')
      ? file.name.split('.').last.toLowerCase()
      : '';
  final ct = _ext2ct[ext];
  if (ct == null) {
    throw ImagePickError('Use a PNG, JPG or WEBP image.');
  }
  final bytes = await file.readAsBytes();
  if (bytes.isEmpty) throw ImagePickError('That file looks empty.');
  if (bytes.length > kMaxImageBytes) {
    throw ImagePickError('Image is too large — keep it under 5 MB.');
  }
  return PickedImage(bytes: bytes, contentType: ct, name: file.name);
}

/// Max size for a WhatsApp template header media file (image/PDF/video), client-side.
const int kMaxTemplateMediaBytes = 16 * 1024 * 1024; // 16 MB

const Map<String, String> _media2ct = {
  // Meta's Resumable Upload (template samples) rejects WebP — JPG/PNG/PDF/MP4 only.
  'png': 'image/png', 'jpg': 'image/jpeg', 'jpeg': 'image/jpeg',
  'pdf': 'application/pdf', 'mp4': 'video/mp4',
};

/// A picked template-header media file (image / PDF / video) ready to upload. [kind] is the
/// WhatsApp header format the file maps to (IMAGE | DOCUMENT | VIDEO).
class PickedMedia {
  const PickedMedia({
    required this.bytes,
    required this.contentType,
    required this.name,
    required this.kind,
  });
  final Uint8List bytes;
  final String contentType;
  final String name;
  final String kind; // IMAGE | DOCUMENT | VIDEO
}

/// Thrown when the user picked a media file we can't accept (type / size).
class MediaPickError implements Exception {
  MediaPickError(this.message);
  final String message;
  @override
  String toString() => message;
}

String _mediaKind(String ct) => ct.startsWith('image/')
    ? 'IMAGE'
    : (ct == 'application/pdf' ? 'DOCUMENT' : 'VIDEO');

/// Open the native picker filtered to image / PDF / MP4. Returns null if cancelled.
/// Throws [MediaPickError] for an unsupported type or an over-size file.
Future<PickedMedia?> pickTemplateMedia() async {
  const group = XTypeGroup(
    label: 'Image, PDF or video',
    extensions: ['png', 'jpg', 'jpeg', 'pdf', 'mp4'],
    mimeTypes: ['image/png', 'image/jpeg', 'application/pdf', 'video/mp4'],
  );
  final file = await openFile(acceptedTypeGroups: [group]);
  if (file == null) return null;
  final ext = file.name.contains('.')
      ? file.name.split('.').last.toLowerCase()
      : '';
  final ct = _media2ct[ext];
  if (ct == null) throw MediaPickError('Use an image, a PDF, or an MP4 video.');
  final bytes = await file.readAsBytes();
  if (bytes.isEmpty) throw MediaPickError('That file looks empty.');
  if (bytes.length > kMaxTemplateMediaBytes) {
    throw MediaPickError('File is too large — keep it under 16 MB.');
  }
  return PickedMedia(
    bytes: bytes,
    contentType: ct,
    name: file.name,
    kind: _mediaKind(ct),
  );
}

/// Uploads brand/profile images to R2 in two legs: (1) ask the backend for a presigned
/// PUT URL, (2) PUT the bytes STRAIGHT to R2 (the presigned URL carries its own auth, so
/// this leg uses a bare http client — never our ApiClient/Dio with its bearer token).
/// Returns the public URL to persist via settings / profile PATCH.
class UploadApi {
  UploadApi(this._client);
  final ApiClient _client;

  Future<String> uploadImage({
    required String purpose, // 'logo' | 'avatar'
    required PickedImage image,
  }) => _presignAndPut(purpose, image.contentType, image.bytes);

  /// Upload a WhatsApp template media file. Admins use purpose 'template_media' (the template's
  /// sample); senders use 'template_send_media' for a per-message override. Returns the public URL.
  Future<String> uploadTemplateMedia(
    PickedMedia media, {
    String purpose = 'template_media',
  }) => _presignAndPut(purpose, media.contentType, media.bytes);

  Future<String> _presignAndPut(
    String purpose,
    String contentType,
    Uint8List bytes,
  ) async {
    final res = await _client.dio.post(
      '/v1/uploads/presign',
      data: {'purpose': purpose, 'content_type': contentType},
    );
    final data = res.data as Map<String, dynamic>;
    final uploadUrl = data['upload_url'] as String;
    final publicUrl = data['public_url'] as String;

    final put = await http.put(
      Uri.parse(uploadUrl),
      headers: {'Content-Type': contentType},
      body: bytes,
    );
    if (put.statusCode < 200 || put.statusCode >= 300) {
      throw Exception('Upload to storage failed (${put.statusCode}).');
    }
    return publicUrl;
  }
}
