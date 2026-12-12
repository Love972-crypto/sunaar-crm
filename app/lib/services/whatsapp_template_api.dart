import '../models/whatsapp_template.dart';
import 'api_client.dart';

class WhatsAppTemplateSyncResult {
  const WhatsAppTemplateSyncResult({
    required this.templates,
    required this.ok,
    this.fetched = 0,
    this.updated = 0,
    this.reason,
  });

  final List<WhatsAppTemplate> templates;
  final bool ok;
  final int fetched;
  final int updated;
  final String? reason;
}

/// Admin API for WhatsApp message templates (§7.6, Day 73). Backed by `/v1/whatsapp/templates`
/// (admin-only). The backend submits through the tenant's active provider; Cloud API tenants go
/// direct to Meta Graph, while legacy tenants can still use 360Dialog. Meta's approve/reject
/// arrives later on the inbound webhook, so a freshly-submitted template is `pending`.
class WhatsAppTemplateApi {
  WhatsAppTemplateApi(this._client);

  final ApiClient _client;

  /// `GET /v1/whatsapp/templates` — the tenant's templates, newest first.
  Future<List<WhatsAppTemplate>> list({bool sync = false}) async {
    final res = await _client.dio.get(
      '/v1/whatsapp/templates',
      queryParameters: sync ? {'sync': 1} : null,
    );
    final data = res.data;
    if (data is! Map<String, dynamic>) return const [];
    return ((data['templates'] as List?) ?? const [])
        .map((e) => WhatsAppTemplate.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// Sender-safe catalogue used by a closed-window conversation. The server
  /// returns approved templates only and omits admin/Meta management metadata.
  Future<List<WhatsAppTemplate>> listApprovedForSending() async {
    final res = await _client.dio.get('/v1/whatsapp/templates/approved');
    final data = res.data;
    if (data is! Map<String, dynamic>) return const [];
    return ((data['templates'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => WhatsAppTemplate.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  /// Explicit operator-triggered Meta refresh. Unlike [list], this preserves the
  /// returned sync outcome so the UI can distinguish stale local data from a
  /// successful provider refresh.
  Future<WhatsAppTemplateSyncResult> sync() async {
    final res = await _client.dio.get(
      '/v1/whatsapp/templates',
      queryParameters: const {'sync': 1},
    );
    final data = res.data;
    if (data is! Map<String, dynamic>) {
      return const WhatsAppTemplateSyncResult(templates: [], ok: false);
    }
    final templates = ((data['templates'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => WhatsAppTemplate.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    final rawSync = data['sync'];
    final sync = rawSync is Map
        ? Map<String, dynamic>.from(rawSync)
        : const <String, dynamic>{};
    return WhatsAppTemplateSyncResult(
      templates: templates,
      ok: sync['ok'] == true,
      fetched: (sync['fetched'] as num?)?.toInt() ?? 0,
      updated: (sync['updated'] as num?)?.toInt() ?? 0,
      reason: sync['reason']?.toString(),
    );
  }

  /// `POST /v1/whatsapp/templates` — submit a new template to the active WhatsApp provider.
  /// Empty header/footer + empty button list are omitted so the backend treats them as absent.
  Future<WhatsAppTemplate> submit({
    required String name,
    required String language,
    required String category,
    required String body,
    String? headerText, // may carry ONE {{variable}}
    String?
    headerType, // TEXT | IMAGE | VIDEO | DOCUMENT | LOCATION (null = no header)
    String? headerMediaUrl, // public R2 URL for a media header [Slice B]
    String? footerText,
    List<WaTemplateButton> buttons = const [],
    // Variable key ('1' / 'first_name') → binding ('name', 'cf:<key>', '__manual__').
    Map<String, String>? variableMap,
  }) async {
    final res = await _client.dio.post(
      '/v1/whatsapp/templates',
      data: {
        'name': name,
        'language': language,
        'category': category,
        'body': body,
        if (headerText != null && headerText.trim().isNotEmpty)
          'headerText': headerText.trim(),
        if (headerType != null && headerType != 'NONE')
          'headerType': headerType,
        if (headerMediaUrl != null && headerMediaUrl.isNotEmpty)
          'headerMediaUrl': headerMediaUrl,
        if (footerText != null && footerText.trim().isNotEmpty)
          'footerText': footerText.trim(),
        if (buttons.isNotEmpty)
          'buttons': buttons.map((b) => b.toApi()).toList(),
        // {"1":"name","first_name":"first_name"} — keys are the template's variable keys.
        if (variableMap != null && variableMap.isNotEmpty)
          'variableMap': Map<String, String>.of(variableMap),
      },
    );
    final data = res.data;
    final row = data is Map<String, dynamic> ? data['template'] : null;
    if (row is! Map<String, dynamic>) {
      throw const FormatException('submit: missing "template" in response');
    }
    return WhatsAppTemplate.fromJson(row);
  }
}
