import '../models/custom_field_def.dart';
import 'api_client.dart';

/// Admin CRUD for custom field DEFINITIONS (§7.23). Backed by `/v1/custom-fields`
/// (admin-only). The lead form reads the resolved schema via
/// `CustomerApi.fetchFieldDefs()` (`/v1/customers/field-defs`).
class CustomFieldApi {
  CustomFieldApi(this._client);

  final ApiClient _client;

  /// `GET /v1/custom-fields` — the tenant's definitions (materialises the industry
  /// presets into editable rows on first open).
  Future<List<CustomFieldDef>> list() async {
    final res = await _client.dio.get('/v1/custom-fields');
    final data = res.data as Map<String, dynamic>;
    return ((data['fields'] as List?) ?? const [])
        .map((e) => CustomFieldDef.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// `POST /v1/custom-fields` — create a definition.
  Future<CustomFieldDef> create({
    required String label,
    required CustomFieldType type,
    List<String> options = const [],
    bool required = false,
  }) async {
    final res = await _client.dio.post(
      '/v1/custom-fields',
      data: {
        'label': label,
        'type': type.api,
        if (type.hasOptions) 'options': options,
        'required': required,
      },
    );
    return CustomFieldDef.fromJson(res.data as Map<String, dynamic>);
  }

  /// `PATCH /v1/custom-fields/:id` — edit. The `type` is immutable server-side.
  Future<CustomFieldDef> update(
    String id, {
    String? label,
    List<String>? options,
    bool? required,
    int? sortOrder,
    bool? isActive,
  }) async {
    final res = await _client.dio.patch(
      '/v1/custom-fields/$id',
      data: {
        'label': ?label,
        'options': ?options,
        'required': ?required,
        'sort_order': ?sortOrder,
        'is_active': ?isActive,
      },
    );
    return CustomFieldDef.fromJson(res.data as Map<String, dynamic>);
  }

  /// `DELETE /v1/custom-fields/:id` — soft delete (hides the field; stored values kept).
  Future<void> delete(String id) async {
    await _client.dio.delete('/v1/custom-fields/$id');
  }
}
