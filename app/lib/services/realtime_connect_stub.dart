// Default connector — replaced at compile time by the IO (mobile/desktop) or web variant via the
// conditional import in realtime_service.dart. This stub only runs on a platform that is neither,
// where realtime simply isn't available.
Stream<String> connectRealtime(String baseUrl, String token) {
  throw UnsupportedError('Realtime stream is not supported on this platform.');
}
