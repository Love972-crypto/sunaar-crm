import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../models/ai_agent.dart';
import '../widgets/ai_knowledge_panel.dart' show putPresigned;
import 'api_client.dart';

/// `/v1/ai-agents` — AI Agents admin API (22-Aug-2026). Secrets are write-only: the client sends
/// an API key once; every read returns `api_key_set` only.
class AiAgentApi {
  AiAgentApi(this._client);

  final ApiClient _client;

  Future<AiProviderCatalog> providers() async {
    final res = await _client.dio.get('/v1/ai-agents/providers');
    return AiProviderCatalog.fromJson(
      Map<String, dynamic>.from(res.data as Map),
    );
  }

  /// Throws [AiAgentsNotMigrated] when the server answers `not_migrated` — the page must not
  /// show an inviting empty state on a server that cannot create agents yet.
  Future<List<AiAgent>> list() async {
    final res = await _client.dio.get('/v1/ai-agents');
    final data = res.data;
    if (data is! Map<String, dynamic>) return const [];
    if (data['not_migrated'] == true) throw const AiAgentsNotMigrated();
    return ((data['agents'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => AiAgent.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<AiAgent> get(String id) async {
    final res = await _client.dio.get('/v1/ai-agents/$id');
    return AiAgent.fromJson(
      Map<String, dynamic>.from((res.data as Map)['agent'] as Map),
    );
  }

  /// Create or update. [body] carries snake_case API fields; `api_key` is included only when the
  /// admin typed a new key (null clears it).
  Future<AiAgent> create(Map<String, dynamic> body) async {
    final res = await _client.dio.post('/v1/ai-agents', data: body);
    return AiAgent.fromJson(
      Map<String, dynamic>.from((res.data as Map)['agent'] as Map),
    );
  }

  Future<AiAgent> update(String id, Map<String, dynamic> body) async {
    final res = await _client.dio.put('/v1/ai-agents/$id', data: body);
    return AiAgent.fromJson(
      Map<String, dynamic>.from((res.data as Map)['agent'] as Map),
    );
  }

  Future<void> delete(String id) => _client.dio.delete('/v1/ai-agents/$id');

  /// Models a provider exposes for [provider] with either a typed key or the stored one (via
  /// [agentId]). Custom endpoints pass [baseUrl].
  Future<List<AiModelOption>> models({
    required String provider,
    String? apiKey,
    String? baseUrl,
    String? agentId,
  }) async {
    final res = await _client.dio.post(
      '/v1/ai-agents/models',
      data: {
        'provider': provider,
        if (apiKey != null && apiKey.isNotEmpty) 'api_key': apiKey,
        if (baseUrl != null && baseUrl.isNotEmpty) 'base_url': baseUrl,
        'agent_id': ?agentId,
      },
    );
    return ((res.data as Map)['models'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => AiModelOption.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<AiValidation> validate(String id) async {
    final res = await _client.dio.post(
      '/v1/ai-agents/$id/validate',
      options: _acceptValidationStatuses,
    );
    return AiValidation.fromJson(Map<String, dynamic>.from(res.data as Map));
  }

  Future<AiTestReply> testChat(
    String id, {
    required List<Map<String, String>> messages,
    String? customerName,
  }) async {
    final res = await _client.dio.post(
      '/v1/ai-agents/$id/test-chat',
      data: {
        'messages': messages,
        if (customerName != null && customerName.trim().isNotEmpty)
          'customer_name': customerName.trim(),
      },
    );
    return AiTestReply.fromJson(Map<String, dynamic>.from(res.data as Map));
  }

  Future<AiConversationState> conversationForCustomer(String customerId) async {
    final res = await _client.dio.get(
      '/v1/ai-agents/conversations/by-customer/$customerId',
    );
    return AiConversationState.fromJson(
      Map<String, dynamic>.from(res.data as Map),
    );
  }

  Future<void> setCustomerConversationState(
    String customerId, {
    required String state,
    int? resumeInMinutes,
  }) => _client.dio.post(
    '/v1/ai-agents/conversations/by-customer/$customerId/state',
    data: {'state': state, 'resume_in_minutes': ?resumeInMinutes},
  );

  Future<AiConversationState> conversationForThread(String threadId) async {
    final res = await _client.dio.get(
      '/v1/ai-agents/conversations/by-thread/$threadId',
    );
    return AiConversationState.fromJson(
      Map<String, dynamic>.from(res.data as Map),
    );
  }

  Future<void> setThreadConversationState(
    String threadId, {
    required String state,
    int? resumeInMinutes,
  }) => _client.dio.post(
    '/v1/ai-agents/conversations/by-thread/$threadId/state',
    data: {'state': state, 'resume_in_minutes': ?resumeInMinutes},
  );

  Future<List<Map<String, dynamic>>> usage({String? month}) async {
    final res = await _client.dio.get(
      '/v1/ai-agents/usage',
      queryParameters: month == null ? null : {'month': month},
    );
    return ((res.data as Map)['rows'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  /// Recent answered messages (customer, their message, the reply, what was captured).
  Future<List<AiActivityRow>> activity({
    String? channel,
    String? agentId,
  }) async {
    final res = await _client.dio.get(
      '/v1/ai-agents/activity',
      queryParameters: {'channel': ?channel, 'agent_id': ?agentId},
    );
    return ((res.data as Map)['rows'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => AiActivityRow.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  /// The SAME filtered set as [activity], as a CSV file (server-rendered, not the page).
  Future<Uint8List> activityCsv({String? channel, String? agentId}) async {
    final res = await _client.dio.get<List<int>>(
      '/v1/ai-agents/activity',
      queryParameters: {
        'format': 'csv',
        'channel': ?channel,
        'agent_id': ?agentId,
      },
      options: Options(responseType: ResponseType.bytes),
    );
    return Uint8List.fromList(res.data ?? const []);
  }

  // ---- knowledge base ----------------------------------------------------------------------

  Future<AiKnowledgePage> knowledgeList() async {
    final res = await _client.dio.get('/v1/ai-agents/knowledge');
    return AiKnowledgePage.fromJson(Map<String, dynamic>.from(res.data as Map));
  }

  Future<AiKnowledgeDoc> knowledgeAddText({
    required String title,
    required String text,
    String? agentId,
  }) async {
    final res = await _client.dio.post(
      '/v1/ai-agents/knowledge',
      data: {
        'source_type': 'text',
        'title': title,
        'text': text,
        'agent_id': ?agentId,
      },
    );
    return _knowledgeDoc(res);
  }

  Future<AiKnowledgeDoc> knowledgeAddFaq({
    required String title,
    required List<Map<String, String>> entries,
    String? agentId,
  }) async {
    final res = await _client.dio.post(
      '/v1/ai-agents/knowledge',
      data: {
        'source_type': 'faq',
        'title': title,
        'entries': entries,
        'agent_id': ?agentId,
      },
    );
    return _knowledgeDoc(res);
  }

  Future<AiKnowledgeDoc> knowledgeAddUrl({
    required String url,
    String? title,
    String? agentId,
  }) async {
    final res = await _client.dio.post(
      '/v1/ai-agents/knowledge',
      data: {
        'source_type': 'url',
        'url': url,
        if (title != null && title.trim().isNotEmpty) 'title': title.trim(),
        'agent_id': ?agentId,
      },
    );
    return _knowledgeDoc(res);
  }

  /// Presign → PUT to the private bucket → confirm (server reads the object, extracts text,
  /// chunks + embeds). The file never transits the API server.
  Future<AiKnowledgeDoc> knowledgeUploadFile({
    required Uint8List bytes,
    required String fileName,
    required String contentType,
    required String title,
    String? agentId,
  }) async {
    final presign = await _client.dio.post(
      '/v1/ai-agents/knowledge/presign',
      data: {'content_type': contentType, 'file_name': fileName},
    );
    final p = Map<String, dynamic>.from(presign.data as Map);
    final maxBytes = (p['max_bytes'] as num?)?.toInt();
    if (maxBytes != null && bytes.length > maxBytes) {
      throw DioException(
        requestOptions: presign.requestOptions,
        response: Response(
          requestOptions: presign.requestOptions,
          statusCode: 413,
          data: {'error': 'file_too_large'},
        ),
        type: DioExceptionType.badResponse,
      );
    }
    await putPresigned(
      p['upload_url'] as String,
      bytes,
      (p['content_type'] as String?) ?? contentType,
    );
    final res = await _client.dio.post(
      '/v1/ai-agents/knowledge/confirm',
      data: {
        'title': title,
        'r2_key': p['key'],
        'file_name': fileName,
        'mime_type': (p['content_type'] as String?) ?? contentType,
        'size_bytes': bytes.length,
        'agent_id': ?agentId,
      },
    );
    return _knowledgeDoc(res);
  }

  Future<void> knowledgeDelete(String id) async {
    await _client.dio.delete('/v1/ai-agents/knowledge/$id');
  }

  Future<List<AiKnowledgeHit>> knowledgeSearch(String query) async {
    final res = await _client.dio.get(
      '/v1/ai-agents/knowledge/search',
      queryParameters: {'q': query},
    );
    return ((res.data as Map)['results'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => AiKnowledgeHit.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  static AiKnowledgeDoc _knowledgeDoc(Response<dynamic> res) =>
      AiKnowledgeDoc.fromJson(
        Map<String, dynamic>.from((res.data as Map)['document'] as Map),
      );

  Future<List<Map<String, dynamic>>> jobs({String? status}) async {
    final res = await _client.dio.get(
      '/v1/ai-agents/jobs',
      queryParameters: status == null ? null : {'status': status},
    );
    return ((res.data as Map)['jobs'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }
}

/// The server has the feature but its migration has not been applied yet.
class AiAgentsNotMigrated implements Exception {
  const AiAgentsNotMigrated();
}

/// `/validate` answers 422 for a failed check with a JSON body we still want to read.
final Options _acceptValidationStatuses = Options(
  validateStatus: (status) => status != null && (status < 300 || status == 422),
);
