import 'package:web/web.dart' as web;

import 'oauth_url_cleanup_policy.dart';

void cleanFacebookOauthUrl() {
  try {
    final location = web.window.location;
    final current = Uri.tryParse(location.href);
    if (current == null) return;
    final canonical = canonicalMetaOauthCallbackUri(current);
    if (canonical == null) return;
    web.window.history.replaceState(null, '', canonical.toString());
  } catch (_) {
    // Best-effort only. A failed cleanup must never block app boot.
  }
}
