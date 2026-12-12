import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// MOBILE / DESKTOP connector — opens the SSE stream with a normal streamed HTTP
/// request so the `Authorization: Bearer` header works (unlike the browser's
/// EventSource, which can't set headers — see the web variant). Yields each
/// `data:` payload line; completes (or throws) when the stream drops, which the
/// service treats as a disconnect and reconnects with backoff.
Stream<String> connectRealtime(String baseUrl, String token) async* {
  final client = http.Client();
  try {
    final req = http.Request('GET', Uri.parse('$baseUrl/v1/events'))
      ..headers['Authorization'] = 'Bearer $token'
      ..headers['Accept'] = 'text/event-stream'
      ..headers['Cache-Control'] = 'no-cache';
    final resp = await client.send(req);
    if (resp.statusCode != 200) {
      throw http.ClientException('SSE status ${resp.statusCode}', req.url);
    }
    final lines =
        resp.stream.transform(utf8.decoder).transform(const LineSplitter());
    await for (final line in lines) {
      // SSE frames: 'data: {...}' carry the payload; ':' comments (heartbeats),
      // 'event:', 'id:', and blank separators are ignored.
      if (line.startsWith('data:')) {
        yield line.substring(5).trim();
      }
    }
  } finally {
    client.close();
  }
}
