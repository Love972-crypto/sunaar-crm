/// Native (Android / iOS / desktop) + VM widget tests: a shipped device build
/// has no "localhost" to reach, so default to production. LAN / staging testing
/// uses the `.env` or `--dart-define` override (see [Env.apiBaseUrl]).
String detectApiBaseUrl() => 'https://crmapi.anvatrix.org';
