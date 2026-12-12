import 'dart:convert';

import 'package:http/http.dart' as http;

/// A forward-geocoding match: a human label plus its coordinates.
class GeoPlace {
  const GeoPlace({required this.label, required this.lat, required this.lon});
  final String label;
  final double lat;
  final double lon;
}

/// Forward-geocode a free-text place query via OpenStreetMap **Nominatim** — free,
/// NO API key (it pairs with the OSM map tiles the branch map already uses) and
/// CORS-enabled so it works on web too. Returns up to 6 matches.
///
/// Nominatim's usage policy requires a descriptive User-Agent and ≤1 req/sec — the
/// caller debounces (≥1s) and this call times out at 8s. For Google-Places-grade
/// autocomplete later, swap this
/// one function for a keyed Places call; the [LocationSearchBox] takes the search
/// fn as a parameter so nothing else changes.
Future<List<GeoPlace>> nominatimSearch(String query) async {
  final q = query.trim();
  if (q.length < 3) return const [];
  final uri = Uri.https('nominatim.openstreetmap.org', '/search', {
    'q': q,
    'format': 'jsonv2',
    'limit': '6',
    'addressdetails': '0',
  });
  final res = await http
      .get(
        uri,
        headers: const {
          // A real, identifying UA is REQUIRED by the Nominatim policy (a generic/empty
          // one gets blocked). Includes the app contact per their guidance.
          'User-Agent':
              'AnvatrixCRM/1.0 (https://anvatrix.org; admin@anvatrix.org)',
          'Accept': 'application/json',
        },
      )
      .timeout(
        const Duration(seconds: 8),
      ); // a hung socket must surface the error state, not spin forever
  if (res.statusCode != 200) {
    throw Exception('geocode_failed_${res.statusCode}');
  }
  final data = jsonDecode(res.body);
  if (data is! List) return const [];
  final out = <GeoPlace>[];
  for (final e in data) {
    if (e is! Map) continue;
    // Nominatim returns lat/lon as STRINGS — parse defensively.
    final lat = double.tryParse('${e['lat']}');
    final lon = double.tryParse('${e['lon']}');
    final label = (e['display_name'] ?? '').toString();
    if (lat != null && lon != null && label.isNotEmpty) {
      out.add(GeoPlace(label: label, lat: lat, lon: lon));
    }
  }
  return out;
}
