import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../widgets/paged_list_view.dart';
import 'api_client.dart';

/// One audit-log entry (Day 139) over the domain-event ledger — who did what, when, to which entity.
class AuditLogEntry {
  const AuditLogEntry({
    required this.id,
    required this.eventType,
    required this.entityType,
    required this.source,
    this.entityId,
    this.actorUserId,
    this.actorName,
    this.actorEmail,
    this.occurredAt,
    this.payload,
  });

  final String id;
  final String eventType;
  final String entityType;
  final String source;
  final String? entityId;
  final String? actorUserId;
  final String? actorName;
  final String? actorEmail;
  final DateTime? occurredAt;
  final Map<String, dynamic>? payload;

  static DateTime? _date(Object? raw) =>
      raw is String && raw.isNotEmpty ? DateTime.tryParse(raw) : null;

  factory AuditLogEntry.fromJson(Map<String, dynamic> j) => AuditLogEntry(
    id: (j['id'] ?? '').toString(),
    eventType: (j['event_type'] ?? '').toString(),
    entityType: (j['entity_type'] ?? '').toString(),
    source: (j['source'] ?? '').toString(),
    entityId: j['entity_id']?.toString(),
    actorUserId: j['actor_user_id']?.toString(),
    actorName: j['actor_name']?.toString(),
    actorEmail: j['actor_email']?.toString(),
    occurredAt: _date(j['occurred_at']),
    payload: j['payload'] is Map
        ? (j['payload'] as Map).cast<String, dynamic>()
        : null,
  );
}

/// The filter set shared by the list + CSV-export endpoints.
class AuditLogFilters {
  const AuditLogFilters({
    this.user,
    this.action,
    this.entityType,
    this.entityId,
    this.from,
    this.to,
  });
  final String? user;
  final String? action;
  final String? entityType;
  final String? entityId;
  final DateTime? from;
  final DateTime? to;

  Map<String, dynamic> toQuery() => {
    if (user != null && user!.isNotEmpty) 'user': user,
    if (action != null && action!.isNotEmpty) 'action': action,
    if (entityType != null && entityType!.isNotEmpty) 'entity_type': entityType,
    if (entityId != null && entityId!.isNotEmpty) 'entity_id': entityId,
    if (from != null) 'from': from!.toUtc().toIso8601String(),
    if (to != null) 'to': to!.toUtc().toIso8601String(),
  };
}

/// Admin API for the tenant audit log (super_admin/admin only).
class AuditLogApi {
  AuditLogApi(this._client);
  final ApiClient _client;

  Future<({List<AuditLogEntry> entries, String? nextCursor})> list({
    AuditLogFilters? filters,
    String? cursor,
    int limit = 50,
  }) async {
    final res = await _client.dio.get(
      '/v1/audit-log',
      queryParameters: {
        ...?filters?.toQuery(),
        'cursor': ?cursor,
        'limit': limit,
      },
    );
    final data = (res.data as Map).cast<String, dynamic>();
    final list = (data['data'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => AuditLogEntry.fromJson(e.cast<String, dynamic>()))
        .toList();
    return (entries: list, nextCursor: data['next_cursor']?.toString());
  }

  /// Exact server-paged audit ledger used by the large-screen registry.
  ///
  /// The backend must return a numeric filtered [total]. Missing totals fail
  /// closed so the UI can never present a fabricated page/record count.
  Future<PagedResult<AuditLogEntry>> listPage({
    AuditLogFilters? filters,
    required int page,
    required int limit,
  }) async {
    final res = await _client.dio.get(
      '/v1/audit-log',
      queryParameters: {...?filters?.toQuery(), 'page': page, 'limit': limit},
    );
    final data = (res.data as Map).cast<String, dynamic>();
    final rawTotal = data['total'];
    if (rawTotal is! num || rawTotal < 0) {
      throw StateError('unexpected_audit_log_total');
    }
    final entries = (data['data'] as List? ?? const [])
        .whereType<Map>()
        .map((entry) => AuditLogEntry.fromJson(entry.cast<String, dynamic>()))
        .toList();
    return PagedResult<AuditLogEntry>(entries, rawTotal.toInt());
  }

  /// Server-built CSV (BOM + all filtered rows up to the server cap) as bytes, ready for saveBytes.
  /// [truncated] is true when the server hit its row cap (older matching rows were omitted).
  Future<({Uint8List bytes, bool truncated})> exportCsv({
    AuditLogFilters? filters,
  }) async {
    final res = await _client.dio.get(
      '/v1/audit-log/export.csv',
      queryParameters: filters?.toQuery(),
      options: Options(responseType: ResponseType.bytes),
    );
    final data = res.data;
    final bytes = data is Uint8List
        ? data
        : data is List<int>
        ? Uint8List.fromList(data)
        : Uint8List.fromList(utf8.encode(data.toString()));
    final truncated =
        (res.headers.value('x-audit-truncated') ?? '').toLowerCase() == 'true';
    return (bytes: bytes, truncated: truncated);
  }
}
