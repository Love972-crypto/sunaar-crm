// Environment-aware backend API root with ZERO per-build config: on web it keys
// off the current page hostname (localhost → local backend, any real host →
// production); on native it defaults to production. Consumed by Env.apiBaseUrl,
// which still allows a --dart-define / .env override on top.
//
// Mirrors the conditional-import seam used by location_service.dart.
export 'api_host_stub.dart'
    if (dart.library.js_interop) 'api_host_web.dart';
