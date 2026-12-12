import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../models/whatsapp_broadcast.dart';
import 'api_client.dart';

class WhatsAppUploadedRecipient {
  const WhatsAppUploadedRecipient({required this.phone, this.name});

  final String phone;
  final String? name;

  Map<String, dynamic> toJson() => {
    'phone': phone,
    if (name != null && name!.trim().isNotEmpty) 'name': name!.trim(),
  };
}

class WhatsAppBroadcastTemplateOption {
  const WhatsAppBroadcastTemplateOption({
    required this.value,
    required this.label,
    required this.count,
  });

  final String value;
  final String label;
  final int count;

  factory WhatsAppBroadcastTemplateOption.fromJson(Map<String, dynamic> json) =>
      WhatsAppBroadcastTemplateOption(
        value: (json['value'] ?? '').toString(),
        label: (json['label'] ?? '').toString(),
        count: (json['count'] as num?)?.toInt() ?? 0,
      );
}

class WhatsAppBroadcastApi {
  WhatsAppBroadcastApi(this._client);

  final ApiClient _client;

  Future<List<WhatsAppBroadcastJob>> list({
    int limit = 25,
    DateTime? from,
    DateTime? to,
    String? search,
    String? template,
    String? status,
  }) async => (await listPage(
    limit: limit,
    from: from,
    to: to,
    search: search,
    template: template,
    status: status,
  )).items;

  Future<WhatsAppBroadcastJobPage> listPage({
    int page = 1,
    int limit = 25,
    DateTime? from,
    DateTime? to,
    String? search,
    String? template,
    String? status,
  }) async {
    final res = await _client.dio.get(
      '/v1/whatsapp/broadcasts',
      queryParameters: {
        'page': page,
        'limit': limit,
        if (from != null) 'from': _ymd(from),
        if (to != null) 'to': _ymd(to),
        if (search != null && search.trim().isNotEmpty) 'q': search.trim(),
        if (template != null && template.isNotEmpty) 'template': template,
        if (status != null && status.isNotEmpty) 'status': status,
      },
    );
    final data = res.data;
    if (data is! Map<String, dynamic> || data['jobs'] is! List) {
      throw StateError('unexpected_whatsapp_broadcast_page');
    }
    final rawJobs = data['jobs'] as List;
    if (rawJobs.any((item) => item is! Map)) {
      throw StateError('unexpected_whatsapp_broadcast_page');
    }
    final items = rawJobs
        .cast<Map>()
        .map((e) => WhatsAppBroadcastJob.fromJson(Map<String, dynamic>.from(e)))
        .toList(growable: false);
    final rawTotal = data['total'];
    if (rawTotal is! num ||
        rawTotal < 0 ||
        rawTotal.toInt().toDouble() != rawTotal.toDouble()) {
      throw StateError('unexpected_whatsapp_broadcast_total');
    }
    return WhatsAppBroadcastJobPage(
      items: items,
      page: (data['page'] as num?)?.toInt() ?? page,
      limit: (data['limit'] as num?)?.toInt() ?? limit,
      total: rawTotal.toInt(),
    );
  }

  Future<List<WhatsAppBroadcastTemplateOption>> filterOptions() async {
    final res = await _client.dio.get('/v1/whatsapp/broadcasts/filter-options');
    final data = res.data;
    if (data is! Map<String, dynamic> || data['templates'] is! List) {
      throw StateError('unexpected_whatsapp_broadcast_filter_options');
    }
    final raw = data['templates'] as List;
    final options = <WhatsAppBroadcastTemplateOption>[];
    for (final item in raw) {
      if (item is! Map) {
        throw StateError('unexpected_whatsapp_broadcast_filter_options');
      }
      final json = Map<String, dynamic>.from(item);
      final value = json['value'];
      final label = json['label'];
      final count = json['count'];
      if (value is! String ||
          value.trim().isEmpty ||
          label is! String ||
          label.trim().isEmpty ||
          count is! num ||
          count < 0 ||
          count.toInt().toDouble() != count.toDouble()) {
        throw StateError('unexpected_whatsapp_broadcast_filter_options');
      }
      options.add(WhatsAppBroadcastTemplateOption.fromJson(json));
    }
    return List.unmodifiable(options);
  }

  Future<WhatsAppBroadcastMetrics> metrics({
    DateTime? from,
    DateTime? to,
  }) async {
    final res = await _client.dio.get(
      '/v1/whatsapp/broadcasts/metrics',
      queryParameters: {
        if (from != null) 'from': _ymd(from),
        if (to != null) 'to': _ymd(to),
      },
    );
    final data = res.data;
    final metrics = data is Map<String, dynamic> ? data['metrics'] : null;
    if (metrics is! Map) return WhatsAppBroadcastMetrics.empty();
    return WhatsAppBroadcastMetrics.fromJson(
      Map<String, dynamic>.from(metrics),
    );
  }

  Future<WhatsAppBroadcastRecipientPage> recipients(
    String campaignId, {
    int page = 1,
    int limit = 50,
    String? status,
    String? search,
  }) async {
    final res = await _client.dio.get(
      '/v1/whatsapp/broadcasts/$campaignId/recipients',
      queryParameters: {
        'page': page,
        'limit': limit,
        if (status != null && status.isNotEmpty) 'status': status,
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
      },
    );
    final data = res.data;
    if (data is! Map<String, dynamic>) {
      return const WhatsAppBroadcastRecipientPage(
        items: [],
        page: 1,
        limit: 50,
        total: 0,
      );
    }
    return WhatsAppBroadcastRecipientPage(
      items: ((data['recipients'] as List?) ?? const [])
          .whereType<Map>()
          .map(
            (item) => WhatsAppBroadcastRecipient.fromJson(
              Map<String, dynamic>.from(item),
            ),
          )
          .toList(),
      page: (data['page'] as num?)?.toInt() ?? page,
      limit: (data['limit'] as num?)?.toInt() ?? limit,
      total: (data['total'] as num?)?.toInt() ?? 0,
    );
  }

  Future<Uint8List> exportRecipientsCsv(
    String campaignId, {
    String? status,
    String? search,
  }) async {
    final res = await _client.dio.get<List<int>>(
      '/v1/whatsapp/broadcasts/$campaignId/recipients/export',
      queryParameters: {
        if (status != null && status.isNotEmpty) 'status': status,
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
      },
      options: Options(responseType: ResponseType.bytes),
    );
    return Uint8List.fromList(res.data ?? const []);
  }

  Future<Uint8List> exportCsv({
    required DateTime from,
    required DateTime to,
    String? search,
    String? template,
    String? status,
  }) async {
    final res = await _client.dio.get<List<int>>(
      '/v1/whatsapp/broadcasts/export',
      queryParameters: {
        'from': _ymd(from),
        'to': _ymd(to),
        if (search != null && search.trim().isNotEmpty) 'q': search.trim(),
        if (template != null && template.isNotEmpty) 'template': template,
        if (status != null && status.isNotEmpty) 'status': status,
      },
      options: Options(responseType: ResponseType.bytes),
    );
    return Uint8List.fromList(res.data ?? const []);
  }

  /// Read-only look at the audience: how many have ever messaged this business (see
  /// [WhatsAppAudiencePreflight]). Nothing is sent and nothing is stored.
  Future<WhatsAppAudiencePreflight> preflight({
    required String messageType,
    List<String> customerIds = const [],
    List<WhatsAppUploadedRecipient> uploadedRecipients = const [],
  }) async {
    final res = await _client.dio.post(
      '/v1/whatsapp/broadcasts/preflight',
      data: {
        'messageType': messageType,
        'customerIds': customerIds,
        if (uploadedRecipients.isNotEmpty)
          'uploadedRecipients': uploadedRecipients.map((r) => r.toJson()).toList(),
      },
    );
    final data = res.data;
    return WhatsAppAudiencePreflight.fromJson(
      data is Map<String, dynamic> ? data : const <String, dynamic>{},
    );
  }

  Future<WhatsAppBroadcastJob> create({
    required String templateId,
    required String messageType,
    String? campaignName,
    List<String> customerIds = const [],
    List<WhatsAppUploadedRecipient> uploadedRecipients = const [],
    bool confirmConsent = false,
  }) async {
    final name = campaignName?.trim() ?? '';
    final res = await _client.dio.post(
      '/v1/whatsapp/broadcasts',
      data: {
        'templateId': templateId,
        'messageType': messageType,
        if (name.isNotEmpty) 'campaignName': name,
        'customerIds': customerIds,
        if (uploadedRecipients.isNotEmpty)
          'uploadedRecipients': uploadedRecipients
              .map((r) => r.toJson())
              .toList(),
        if (confirmConsent) 'confirmConsent': true,
      },
    );
    final data = res.data;
    final job = data is Map<String, dynamic> ? data['job'] : null;
    if (job is! Map<String, dynamic>) {
      throw const FormatException(
        'create broadcast: missing "job" in response',
      );
    }
    return WhatsAppBroadcastJob.fromJson(job);
  }

  Future<WhatsAppBroadcastJob> cancel(String id) async {
    final res = await _client.dio.post('/v1/whatsapp/broadcasts/$id/cancel');
    final data = res.data;
    final job = data is Map<String, dynamic> ? data['job'] : null;
    if (job is! Map<String, dynamic>) {
      throw const FormatException(
        'cancel broadcast: missing "job" in response',
      );
    }
    return WhatsAppBroadcastJob.fromJson(job);
  }

  /// Permanently removes a campaign from history (job + its recipients). The sent
  /// conversation messages are kept. Admin-only on the server.
  Future<void> delete(String id) async {
    await _client.dio.delete('/v1/whatsapp/broadcasts/$id');
  }

  static String _ymd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}
