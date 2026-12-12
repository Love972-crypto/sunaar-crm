/// A branch (office/location) in the tenant org structure, mirroring the backend
/// `GET /v1/branches` row (src/routes/branches.js) — including the derived
/// `manager_name` (joined) and `employee_count` (subquery).
///
/// Parsing is deliberately TOLERANT: latitude/longitude are PG NUMERIC and
/// employee_count is a COUNT — node-pg can serialise these as STRINGS. A bare
/// `as double`/`as int` on a String throws and would crash the whole list parse
/// (the "Could not load" class of bug). The backend casts lat/lng to double
/// precision + count to ::int, but we still parse defensively here.
class Branch {
  final String id;
  final String name;
  final String? code;
  final String? address;
  final String? city;
  final String? state;
  final String? pincode;
  final String? managerUserId;
  final String? managerName;
  final double? latitude;
  final double? longitude;
  final int geofenceRadiusM;
  final String timezone;
  final bool isActive;

  /// The tenant's auto-created anchor branch ("Head Office" from signup). It can be
  /// renamed but never deactivated — the app badges it "Default" and hides Deactivate.
  final bool isDefault;
  final int employeeCount;
  final DateTime? createdAt;

  const Branch({
    required this.id,
    required this.name,
    this.code,
    this.address,
    this.city,
    this.state,
    this.pincode,
    this.managerUserId,
    this.managerName,
    this.latitude,
    this.longitude,
    this.geofenceRadiusM = 100,
    this.timezone = 'Asia/Kolkata',
    this.isActive = true,
    this.isDefault = false,
    this.employeeCount = 0,
    this.createdAt,
  });

  bool get hasLocation => latitude != null && longitude != null;

  factory Branch.fromJson(Map<String, dynamic> j) {
    return Branch(
      id: j['id'] as String,
      name: (j['name'] ?? '').toString(),
      code: j['code'] as String?,
      address: j['address'] as String?,
      city: j['city'] as String?,
      state: j['state'] as String?,
      pincode: j['pincode'] as String?,
      managerUserId: j['manager_user_id'] as String?,
      managerName: j['manager_name'] as String?,
      latitude: _double(j['latitude']),
      longitude: _double(j['longitude']),
      geofenceRadiusM: _int(j['geofence_radius_m']) ?? 100,
      timezone: (j['timezone'] ?? 'Asia/Kolkata').toString(),
      isActive: j['is_active'] != false, // default true; only an explicit false flips it
      isDefault: j['is_default'] == true, // only an explicit true flips it
      employeeCount: _int(j['employee_count']) ?? 0,
      createdAt: _dt(j['created_at']),
    );
  }

  static double? _double(Object? o) {
    if (o == null) return null;
    if (o is double) return o;
    if (o is int) return o.toDouble();
    if (o is num) return o.toDouble();
    if (o is String) return double.tryParse(o);
    return null;
  }

  static int? _int(Object? o) {
    if (o is int) return o;
    if (o is num) return o.toInt();
    if (o is String) return int.tryParse(o);
    return null;
  }

  static DateTime? _dt(Object? o) =>
      o is String && o.isNotEmpty ? DateTime.tryParse(o) : null;
}
