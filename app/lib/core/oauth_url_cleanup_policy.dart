const _facebookOauthResultKey = 'fb_oauth';
const _facebookOauthErrorKey = 'fb_oauth_error';
const _instagramOauthResultKey = 'ig_oauth';
const _instagramOauthErrorKey = 'ig_oauth_error';

const _facebookOauthTriggerKeys = <String>[
  _facebookOauthResultKey,
  _facebookOauthErrorKey,
];

const _instagramOauthTriggerKeys = <String>[
  _instagramOauthResultKey,
  _instagramOauthErrorKey,
];

const _allMetaOauthKeys = <String>{
  _facebookOauthResultKey,
  _facebookOauthErrorKey,
  'fb_oauth_message',
  _instagramOauthResultKey,
  _instagramOauthErrorKey,
  'ig_oauth_message',
};

const _allowedOauthErrors = <String>{
  'oauth_denied',
  'oauth_state_expired',
  'missing_code',
  'oauth_callback_failed',
};

const _facebookConnectRoute = '/app/social/facebook-connect';
const _instagramConnectRoute = '/app/social/instagram-connect';

final _oauthResultPattern = RegExp(r'^[A-Za-z0-9_-]+$');

/// Returns the canonical Flutter-web URL for a Meta OAuth handoff.
///
/// Meta returns both a real path (for Android/iOS verified links) and a hash
/// route (for Flutter web). A stale browser fragment can otherwise win over the
/// physical `?fb_oauth=...` / `?ig_oauth=...` query and mount an unrelated page,
/// so the authenticated completion request never runs. Web boot calls this
/// before GoRouter is created and moves only a validated result or error code
/// into the correct hash route while removing the replayable outer query.
///
/// Free-form provider messages and every unrelated query value are discarded.
/// Invalid, duplicated, or mixed Facebook/Instagram handoffs are scrubbed so
/// the client never guesses which account should be mutated.
Uri? canonicalMetaOauthCallbackUri(Uri current) {
  final fragmentUri = _fragmentUri(current.fragment);
  final outer = current.queryParameters;
  final fragment = fragmentUri?.queryParameters ?? const <String, String>{};

  final outerHasFacebook = _hasAnyUriValue(current, _facebookOauthTriggerKeys);
  final fragmentHasFacebook = _hasAnyUriValue(
    fragmentUri,
    _facebookOauthTriggerKeys,
  );
  final outerHasInstagram = _hasAnyUriValue(
    current,
    _instagramOauthTriggerKeys,
  );
  final fragmentHasInstagram = _hasAnyUriValue(
    fragmentUri,
    _instagramOauthTriggerKeys,
  );
  final hasFacebook = outerHasFacebook || fragmentHasFacebook;
  final hasInstagram = outerHasInstagram || fragmentHasInstagram;

  // Detect conflicting targets across both URL locations before choosing the
  // server-authored physical query as the authoritative source.
  if (hasFacebook && hasInstagram) {
    return _scrubRejectedHandoff(current, fragmentUri);
  }

  if (hasFacebook || hasInstagram) {
    final duplicated =
        _hasDuplicateMetaKey(current) ||
        (fragmentUri != null && _hasDuplicateMetaKey(fragmentUri));
    if (duplicated) {
      return _scrubRejectedHandoff(current, fragmentUri);
    }
    final source = outerHasFacebook || outerHasInstagram ? outer : fragment;
    final resultKey = hasInstagram
        ? _instagramOauthResultKey
        : _facebookOauthResultKey;
    final errorKey = hasInstagram
        ? _instagramOauthErrorKey
        : _facebookOauthErrorKey;
    final resultPrefix = hasInstagram ? 'ig_' : 'fb_';
    final result = source[resultKey];
    final error = source[errorKey];
    final hasResult = result?.isNotEmpty == true;
    final hasError = error?.isNotEmpty == true;

    // A handoff must carry exactly one valid, backend-shaped outcome.
    if (hasResult == hasError ||
        (hasResult && !_isValidResultId(result!, resultPrefix)) ||
        (hasError && !_allowedOauthErrors.contains(error!))) {
      return _scrubRejectedHandoff(
        current,
        fragmentUri,
        fallbackRoute: _routeForTarget(hasInstagram: hasInstagram),
      );
    }

    final route = _routeForTarget(hasInstagram: hasInstagram);
    final safeQuery = <String, String>{
      if (hasResult) resultKey: result!,
      if (hasError) errorKey: error!,
    };
    final hashRoute = Uri(path: route, queryParameters: safeQuery).toString();
    final canonical = _rebuild(current, path: '/', fragment: hashRoute);
    return canonical == current ? null : canonical;
  }

  final hasOrphanedMetaValue =
      _hasAnyUriKey(current, _allMetaOauthKeys) ||
      (fragmentUri != null && _hasAnyUriKey(fragmentUri, _allMetaOauthKeys));
  if (hasOrphanedMetaValue) {
    return _scrubRejectedHandoff(current, fragmentUri);
  }

  // Facebook can append this legacy fragment after an otherwise normal URL.
  if (current.fragment == '_=_') {
    return _rebuild(
      current,
      path: current.path,
      query: current.hasQuery ? current.query : null,
    );
  }
  return null;
}

Uri _rebuild(
  Uri current, {
  required String path,
  String? query,
  String? fragment,
}) => Uri(
  scheme: current.scheme,
  userInfo: current.userInfo,
  host: current.hasAuthority ? current.host : null,
  port: current.hasPort ? current.port : null,
  path: path,
  query: query,
  fragment: fragment,
);

Uri? _fragmentUri(String value) {
  if (!value.startsWith('/')) return null;
  return Uri.tryParse(value);
}

bool _isValidResultId(String value, String prefix) {
  if (!value.startsWith(prefix) || value.length < 16 || value.length > 128) {
    return false;
  }
  return _oauthResultPattern.hasMatch(value);
}

bool isValidMetaOauthResultId(String value, {required bool instagram}) =>
    _isValidResultId(value, instagram ? 'ig_' : 'fb_');

String _routeForTarget({required bool hasInstagram}) =>
    hasInstagram ? _instagramConnectRoute : _facebookConnectRoute;

bool _hasAnyUriValue(Uri? uri, List<String> keys) {
  if (uri == null) return false;
  return keys.any(
    (key) =>
        uri.queryParametersAll[key]?.any((value) => value.isNotEmpty) == true,
  );
}

bool _hasDuplicateMetaKey(Uri uri) => _allMetaOauthKeys.any(
  (key) => (uri.queryParametersAll[key]?.length ?? 0) > 1,
);

bool _hasAnyUriKey(Uri uri, Set<String> keys) =>
    keys.any(uri.queryParametersAll.containsKey);

Uri _scrubRejectedHandoff(
  Uri current,
  Uri? fragmentUri, {
  String? fallbackRoute,
}) {
  String? cleanFragment;
  if (fragmentUri != null) {
    final cleanQuery = Map<String, String>.of(fragmentUri.queryParameters)
      ..removeWhere((key, _) => _allMetaOauthKeys.contains(key));
    cleanFragment = Uri(
      path: fragmentUri.path,
      queryParameters: cleanQuery.isEmpty ? null : cleanQuery,
    ).toString();
  } else {
    cleanFragment = fallbackRoute;
  }
  return _rebuild(current, path: '/', fragment: cleanFragment);
}
