import 'package:dio/dio.dart';

import 'api_client.dart';
import 'geocoding.dart' show GeoPlace, nominatimSearch;

/// Forward-geocode via the backend `/v1/geocode` proxy, which calls **Google Places
/// API (New)** with the SERVER-side key (the key never reaches the client). Returns
/// the same [GeoPlace] shape as the keyless [nominatimSearch], so [LocationSearchBox]
/// just takes `geocodingApi.search` as its `search` fn.
///
/// Flows through [ApiClient] → the bearer-token + 401→refresh interceptor applies.
class GeocodingApi {
  GeocodingApi(this._client);
  final ApiClient _client;

  Future<List<GeoPlace>> search(String query) async {
    final q = query.trim();
    if (q.length < 3) return const [];
    try {
      final res = await _client.dio.get(
        '/v1/geocode',
        queryParameters: {'q': q},
      );
      final data = res.data as Map<String, dynamic>;
      final raw = (data['results'] as List?) ?? const [];
      final out = <GeoPlace>[];
      for (final e in raw) {
        if (e is! Map) continue;
        final lat = (e['lat'] as num?)?.toDouble();
        final lon = (e['lon'] as num?)?.toDouble();
        final label = (e['label'] ?? '').toString();
        if (lat != null && lon != null && label.isNotEmpty) {
          out.add(GeoPlace(label: label, lat: lat, lon: lon));
        }
      }
      return out;
    } on DioException {
      // The keyed Google proxy is unavailable (no server key → 503, a Places error /
      // timeout → 502/504, or the backend is unreachable). Fall back to the FREE,
      // keyless OSM/Nominatim search so the user can still find a place instead of a
      // dead wall. If Nominatim also fails it propagates → the search box's error state.
      return nominatimSearch(q);
    }
  }

  /// Validate + standardise a postal address via the backend `/v1/geocode/validate` proxy (Google
  /// Address Validation). Returns Google's standardised components + precise coordinates + a verdict,
  /// or null (no key / no match / offline) so the caller shows a soft message.
  Future<AddressValidation?> validate({
    required String address,
    String? city,
    String? state,
    String? pincode,
    String region = 'IN',
  }) async {
    final line = [
      address,
      city,
      state,
      pincode,
    ].map((s) => (s ?? '').trim()).where((s) => s.isNotEmpty).join(', ');
    if (line.length < 4) return null;
    try {
      final res = await _client.dio.get(
        '/v1/geocode/validate',
        queryParameters: {'address': line, 'region': region},
      );
      final data = res.data as Map<String, dynamic>;
      final r = data['result'];
      return r is Map
          ? AddressValidation.fromJson(Map<String, dynamic>.from(r))
          : null;
    } on DioException {
      return null;
    }
  }
}

/// The `/v1/geocode/validate` result — Google's standardised address + coordinates + verdict.
class AddressValidation {
  const AddressValidation({
    this.formatted,
    this.address,
    this.city,
    this.state,
    this.pincode,
    this.lat,
    this.lng,
    this.complete = false,
    this.issues = const [],
  });

  final String? formatted;
  final String? address;
  final String? city;
  final String? state;
  final String? pincode;
  final double? lat;
  final double? lng;
  final bool complete;
  final List<String> issues;

  bool get hasLocation => lat != null && lng != null;

  factory AddressValidation.fromJson(Map<String, dynamic> j) =>
      AddressValidation(
        formatted: j['formatted']?.toString(),
        address: j['address']?.toString(),
        city: j['city']?.toString(),
        state: j['state']?.toString(),
        pincode: j['pincode']?.toString(),
        lat: (j['lat'] as num?)?.toDouble(),
        lng: (j['lng'] as num?)?.toDouble(),
        complete: j['complete'] == true,
        issues: (j['issues'] as List? ?? const [])
            .map((e) => e.toString())
            .toList(),
      );
}
