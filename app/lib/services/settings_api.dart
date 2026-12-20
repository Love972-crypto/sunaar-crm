import 'api_client.dart';
import '../models/notification_prefs.dart';
import '../models/tenant_settings.dart';
import '../models/user.dart';

/// Typed wrapper over the settings endpoints — workspace (`/v1/settings`) and the
/// self-profile edit (`PATCH /auth/me`). Day-28 (Settings).
class SettingsApi {
  SettingsApi(this._client);
  final ApiClient _client;

  /// `GET /v1/settings` — workspace name + industry + plan + timezone + working days.
  Future<TenantSettings> getTenant() async {
    final res = await _client.dio.get('/v1/settings');
    return TenantSettings.fromJson(
      (res.data as Map<String, dynamic>)['tenant'] as Map<String, dynamic>,
    );
  }

  /// `PATCH /v1/settings` (admin) — edit name / timezone / working_days. Only the
  /// provided fields are sent.
  Future<TenantSettings> updateTenant({
    String? name,
    String? timezone,
    List<int>? workingDays,
    bool? recordingDisclosureRequired,
    String? recordingDisclosurePreamble,
    bool? recordingDisclosureAutoAttest,
    bool? officeSimFilteringEnabled,
    bool? hrHiddenForOwner,
    String? grievanceOfficerName,
    String? grievanceOfficerEmail,
  }) async {
    final body = <String, dynamic>{};
    if (name != null) body['name'] = name.trim();
    if (timezone != null) body['timezone'] = timezone;
    if (workingDays != null) body['working_days'] = workingDays;
    if (recordingDisclosureRequired != null) {
      body['recording_disclosure_required'] = recordingDisclosureRequired;
    }
    if (recordingDisclosurePreamble != null) {
      final clean = recordingDisclosurePreamble.trim();
      body['recording_disclosure_preamble'] = clean.isEmpty ? null : clean;
    }
    if (recordingDisclosureAutoAttest != null) {
      body['recording_disclosure_auto_attest'] = recordingDisclosureAutoAttest;
    }
    if (officeSimFilteringEnabled != null) {
      body['office_sim_filtering_enabled'] = officeSimFilteringEnabled;
    }
    if (hrHiddenForOwner != null) {
      body['hr_hidden_for_owner'] = hrHiddenForOwner;
    }
    if (grievanceOfficerName != null) {
      body['grievance_officer_name'] = grievanceOfficerName.trim();
    }
    if (grievanceOfficerEmail != null) {
      body['grievance_officer_email'] = grievanceOfficerEmail.trim();
    }
    final res = await _client.dio.patch('/v1/settings', data: body);
    return TenantSettings.fromJson(
      (res.data as Map<String, dynamic>)['tenant'] as Map<String, dynamic>,
    );
  }

  /// `POST /v1/dpdp/dpa/accept` (admin · Day 149) — accept the current DPA [version]. Then
  /// re-fetch the workspace settings so the caller sees `dpaNeedsResign` flip false.
  Future<TenantSettings> acceptDpa(String version) async {
    await _client.dio.post('/v1/dpdp/dpa/accept', data: {'version': version});
    return getTenant();
  }

  /// `PATCH /auth/me` — the signed-in user edits their OWN name / mobile. Returns the
  /// updated user (caller should push it into AppState so the topbar reflects it).
  Future<AppUser> updateProfile({String? name, String? mobile}) async {
    final body = <String, dynamic>{};
    if (name != null) body['name'] = name.trim();
    if (mobile != null) body['mobile'] = mobile.trim();
    final res = await _client.dio.patch('/auth/me', data: body);
    return AppUser.fromJson(
      (res.data as Map<String, dynamic>)['user'] as Map<String, dynamic>,
    );
  }

  /// `PATCH /auth/me` — mirror the agent's office-SIM choice to the backend for
  /// admin / audit / Sync-Health. Always sends BOTH fields so [label] = null can
  /// CLEAR the stored label. [status] is the current office-SIM state
  /// (selected_present / selected_absent / unset / no_permission / disabled).
  /// The device-side filter stays authoritative — this is a privacy-safe mirror,
  /// never a raw hardware id.
  Future<AppUser> updateOfficeSim({
    String? label,
    required String status,
  }) async {
    final res = await _client.dio.patch(
      '/auth/me',
      data: {'office_sim_label': label, 'office_sim_status': status},
    );
    return AppUser.fromJson(
      (res.data as Map<String, dynamic>)['user'] as Map<String, dynamic>,
    );
  }

  /// `PATCH /v1/settings` (admin) — set or CLEAR the workspace logo. Always sends the field
  /// (a null [logoUrl] clears it). The backend rejects a URL outside our public bucket.
  Future<TenantSettings> updateLogo(String? logoUrl) async {
    final res = await _client.dio.patch(
      '/v1/settings',
      data: {'logo_url': logoUrl},
    );
    return TenantSettings.fromJson(
      (res.data as Map<String, dynamic>)['tenant'] as Map<String, dynamic>,
    );
  }

  /// `PATCH /auth/me` — set or CLEAR the signed-in user's profile photo (null clears).
  Future<AppUser> updateAvatar(String? avatarUrl) async {
    final res = await _client.dio.patch(
      '/auth/me',
      data: {'avatar_url': avatarUrl},
    );
    return AppUser.fromJson(
      (res.data as Map<String, dynamic>)['user'] as Map<String, dynamic>,
    );
  }

  /// `GET /v1/settings/lead-routing` (admin) — "leads from <source> go to these people".
  Future<LeadRoutingRules> getLeadRouting() async {
    final res = await _client.dio.get('/v1/settings/lead-routing');
    return LeadRoutingRules.fromJson(
      (res.data as Map<String, dynamic>)['lead_routing']
          as Map<String, dynamic>,
    );
  }

  /// `PUT /v1/settings/lead-routing` (admin) — replace the whole rule set. A source with an empty
  /// list has no rule and keeps the normal automatic assignment.
  Future<LeadRoutingRules> saveLeadRouting(
    Map<String, List<String>> rules,
  ) async {
    final res = await _client.dio.put(
      '/v1/settings/lead-routing',
      data: {'rules': rules},
    );
    return LeadRoutingRules.fromJson(
      (res.data as Map<String, dynamic>)['lead_routing']
          as Map<String, dynamic>,
    );
  }

  /// `GET /v1/settings/notifications` — the signed-in user's push prefs + quiet hours.
  Future<NotificationPrefs> getNotificationPrefs() async {
    final res = await _client.dio.get('/v1/settings/notifications');
    return NotificationPrefs.fromJson(
      (res.data as Map<String, dynamic>)['notifications']
          as Map<String, dynamic>,
    );
  }

  /// `PUT /v1/settings/notifications` — replace the user's push prefs + quiet hours.
  Future<NotificationPrefs> updateNotificationPrefs({
    required List<String> mutedPushEvents,
    required bool quietHoursEnabled,
    String? quietStart,
    String? quietEnd,
  }) async {
    final res = await _client.dio.put(
      '/v1/settings/notifications',
      data: {
        'muted_push_events': mutedPushEvents,
        'quiet_hours_enabled': quietHoursEnabled,
        'quiet_start': quietStart,
        'quiet_end': quietEnd,
      },
    );
    return NotificationPrefs.fromJson(
      (res.data as Map<String, dynamic>)['notifications']
          as Map<String, dynamic>,
    );
  }
}

/// One inbound lead source a routing rule can be written for.
class LeadRoutingSource {
  const LeadRoutingSource({required this.key, required this.label});
  final String key;
  final String label;
}

/// A person named in a routing rule. [usable] is false once they are deactivated or lose their
/// CRM login — the rule then skips them.
class LeadRoutingPerson {
  const LeadRoutingPerson({
    required this.id,
    required this.name,
    this.usable = true,
  });
  final String id;
  final String name;
  final bool usable;
}

/// The workspace's lead routing rules: for each source, who its new leads go to.
class LeadRoutingRules {
  const LeadRoutingRules({this.sources = const [], this.rules = const {}});

  final List<LeadRoutingSource> sources;
  final Map<String, List<LeadRoutingPerson>> rules;

  factory LeadRoutingRules.fromJson(Map<String, dynamic> j) {
    final rawRules = j['rules'];
    return LeadRoutingRules(
      sources: [
        for (final s in ((j['sources'] as List?) ?? const []).whereType<Map>())
          LeadRoutingSource(
            key: '${s['key'] ?? ''}',
            label: '${s['label'] ?? s['key'] ?? ''}',
          ),
      ],
      rules: {
        if (rawRules is Map)
          for (final e in rawRules.entries)
            '${e.key}': [
              for (final p in ((e.value as List?) ?? const []).whereType<Map>())
                LeadRoutingPerson(
                  id: '${p['id'] ?? ''}',
                  name: '${p['name'] ?? ''}',
                  usable: p['usable'] != false,
                ),
            ],
      },
    );
  }
}
