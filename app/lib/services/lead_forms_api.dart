import 'api_client.dart';

/// One customizable field on a website form (Day 114). `consent` is NOT in this list — it is a fixed,
/// always-present DPDP field (only its label is editable, via [LeadForm.consentLabel]).
class FormFieldConfig {
  const FormFieldConfig({
    required this.key,
    required this.label,
    required this.enabled,
    required this.required,
  });

  final String key; // name | email | phone | city | message
  final String label;
  final bool enabled;
  final bool required;

  factory FormFieldConfig.fromJson(Map<String, dynamic> j) => FormFieldConfig(
    key: (j['key'] ?? '').toString(),
    label: (j['label'] ?? '').toString(),
    enabled: j['enabled'] != false,
    required: j['required'] == true,
  );

  Map<String, dynamic> toJson() => {
    'key': key,
    'label': label,
    'enabled': enabled,
    'required': required,
  };

  FormFieldConfig copyWith({String? label, bool? enabled, bool? required}) =>
      FormFieldConfig(
        key: key,
        label: label ?? this.label,
        enabled: enabled ?? this.enabled,
        required: required ?? this.required,
      );
}

/// One website lead-capture form, as returned by `/v1/lead-forms` (Day 113-114). The public_key is an
/// opaque routing key (not a secret) — it lives in the embed snippet on the tenant's public site. The
/// server returns NORMALIZED settings (full shape) so [fields]/[primaryColor]/etc. are always present.
class LeadForm {
  const LeadForm({
    required this.id,
    required this.publicKey,
    required this.name,
    required this.isActive,
    required this.submissionCount,
    this.embedSnippet,
    this.redirectUrl,
    this.fields = const [],
    this.primaryColor = '#4f46e5',
    this.successMessage = '',
    this.consentLabel = '',
  });

  final String id;
  final String publicKey;
  final String name;
  final bool isActive;
  final int submissionCount;

  /// The copy-paste HTML snippet the tenant embeds on their site (present on list/create/patch).
  final String? embedSnippet;
  final String? redirectUrl;

  // ── Day 114 customization (from settings) ──
  final List<FormFieldConfig> fields;
  final String primaryColor; // #rrggbb
  final String successMessage;
  final String consentLabel;

  factory LeadForm.fromJson(Map<String, dynamic> j) {
    final settings =
        (j['settings'] as Map?)?.cast<String, dynamic>() ?? const {};
    final colors =
        (settings['colors'] as Map?)?.cast<String, dynamic>() ?? const {};
    final fieldsRaw = settings['fields'] as List? ?? const [];
    return LeadForm(
      id: (j['id'] ?? '').toString(),
      publicKey: (j['public_key'] ?? '').toString(),
      name: (j['name'] ?? 'Website form').toString(),
      isActive: j['is_active'] == true,
      submissionCount: j['submission_count'] is int
          ? j['submission_count'] as int
          : int.tryParse('${j['submission_count']}') ?? 0,
      embedSnippet: j['embed_snippet']?.toString(),
      redirectUrl: settings['redirect_url']?.toString(),
      fields: fieldsRaw
          .map(
            (e) => FormFieldConfig.fromJson((e as Map).cast<String, dynamic>()),
          )
          .toList(),
      primaryColor: (colors['primary'] ?? '#4f46e5').toString(),
      successMessage: (settings['success_message'] ?? '').toString(),
      consentLabel: (settings['consent_label'] ?? '').toString(),
    );
  }
}

/// Admin API for website lead-capture forms — `/v1/lead-forms` (super_admin/admin only).
class LeadFormsApi {
  LeadFormsApi(this._client);

  final ApiClient _client;

  /// `GET /v1/lead-forms` — this tenant's forms (each with its embed snippet + normalized settings).
  Future<List<LeadForm>> list() async {
    final res = await _client.dio.get('/v1/lead-forms');
    final data = (res.data as Map)['forms'] as List? ?? const [];
    return data
        .map((e) => LeadForm.fromJson((e as Map).cast<String, dynamic>()))
        .toList();
  }

  /// `POST /v1/lead-forms` — create a new form (server mints the opaque public_key).
  Future<LeadForm> create({String? name, String? redirectUrl}) async {
    final body = <String, dynamic>{};
    if (name != null && name.trim().isNotEmpty) body['name'] = name.trim();
    if (redirectUrl != null && redirectUrl.trim().isNotEmpty) {
      body['redirect_url'] = redirectUrl.trim();
    }
    final res = await _client.dio.post('/v1/lead-forms', data: body);
    return LeadForm.fromJson(
      ((res.data as Map)['form'] as Map).cast<String, dynamic>(),
    );
  }

  /// `PATCH /v1/lead-forms/:id` — enable/disable a form (a disabled form 404s on submit).
  Future<LeadForm> setActive(String id, bool active) async {
    final res = await _client.dio.patch(
      '/v1/lead-forms/$id',
      data: {'is_active': active},
    );
    return LeadForm.fromJson(
      ((res.data as Map)['form'] as Map).cast<String, dynamic>(),
    );
  }

  /// `PATCH /v1/lead-forms/:id` — customization (Day 114). Only non-null args are sent; the server
  /// merges + re-normalizes (sanitizes colors/redirect, enforces phone-or-email + consent invariants)
  /// and returns the form with a freshly-regenerated embed snippet.
  Future<LeadForm> update(
    String id, {
    String? name,
    String? redirectUrl,
    String? successMessage,
    String? consentLabel,
    String? primaryColor,
    List<FormFieldConfig>? fields,
  }) async {
    final body = <String, dynamic>{};
    if (name != null) body['name'] = name.trim();
    if (redirectUrl != null) body['redirect_url'] = redirectUrl.trim();
    if (successMessage != null) body['success_message'] = successMessage.trim();
    if (consentLabel != null) body['consent_label'] = consentLabel.trim();
    if (primaryColor != null) body['colors'] = {'primary': primaryColor.trim()};
    if (fields != null) body['fields'] = fields.map((f) => f.toJson()).toList();
    final res = await _client.dio.patch('/v1/lead-forms/$id', data: body);
    return LeadForm.fromJson(
      ((res.data as Map)['form'] as Map).cast<String, dynamic>(),
    );
  }
}
