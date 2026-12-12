import 'package:web/web.dart' as web;

/// Web: derive the API root from the page's own hostname. Local browser builds
/// use the IPv6 loopback because some Windows tools can occupy
/// `127.0.0.1:3000`, causing browser requests to hang even while the backend is
/// healthy on `localhost`/`::1`.
String detectApiBaseUrl() {
  final String host = web.window.location.hostname;
  final bool isLocal = host == 'localhost' || host == '127.0.0.1';
  return isLocal ? 'http://[::1]:3000' : 'https://crmapi.anvatrix.org';
}
