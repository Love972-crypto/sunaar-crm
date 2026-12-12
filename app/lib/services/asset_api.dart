import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:http/http.dart' as http;

import '../models/asset_management.dart';
import 'api_client.dart';

/// Provider-ready typed client for the Asset Management V1 API.
///
/// Register it as `Provider(create: (_) => AssetApi(apiClient))`. All tenant,
/// branch and employee scoping remains server-enforced; client filters are only
/// presentation state and never a security boundary.
class AssetApi {
  AssetApi(this._client);

  final ApiClient _client;

  Future<AssetMetrics> metrics({
    bool ownOnly = false,
    String? employeeId,
  }) async {
    final response = await _client.dio.get(
      '/v1/assets/metrics',
      queryParameters: {
        if (ownOnly) 'own_only': true,
        if (_present(employeeId)) 'employee_id': employeeId,
      },
    );
    final body = _map(response.data);
    return AssetMetrics.fromJson(_map(body['metrics'] ?? body));
  }

  Future<AssetPage<AssetType>> listTypes({
    String? search,
    bool? active,
    String? trackingMode,
    String? returnPolicy,
    int page = 1,
    int limit = 50,
  }) async {
    final response = await _client.dio.get(
      '/v1/asset-types',
      queryParameters: {
        if (_present(search)) 'search': search!.trim(),
        'active': ?active,
        if (_present(trackingMode)) 'tracking_mode': trackingMode,
        if (_present(returnPolicy)) 'return_policy': returnPolicy,
        'page': page,
        'limit': limit,
      },
    );
    return AssetPage.fromJson(_map(response.data), AssetType.fromJson);
  }

  /// Walks every server page for flows that need complete [AssetType] records
  /// (for example Import publish-state checks). Registry filter dropdowns use
  /// the dedicated role-scoped filter-options APIs below.
  Future<List<AssetType>> listAllTypes({
    String? search,
    bool? active,
    String? trackingMode,
    String? returnPolicy,
    int pageSize = 200,
  }) async {
    final limit = pageSize.clamp(1, 200).toInt();
    final rows = <AssetType>[];
    final seen = <String>{};
    for (var page = 1; page <= 1000; page++) {
      final result = await listTypes(
        search: search,
        active: active,
        trackingMode: trackingMode,
        returnPolicy: returnPolicy,
        page: page,
        limit: limit,
      );
      final before = rows.length;
      for (final type in result.data) {
        if (seen.add(type.id)) rows.add(type);
      }
      if (result.data.isEmpty ||
          rows.length >= result.total ||
          result.data.length < result.limit ||
          rows.length == before) {
        break;
      }
    }
    return rows;
  }

  Future<AssetFilterCatalog> assetFilterOptions() async {
    final response = await _client.dio.get('/v1/assets/filter-options');
    return AssetFilterCatalog.fromJson(_map(response.data));
  }

  Future<AssetFilterCatalog> assignmentFilterOptions() async {
    final response = await _client.dio.get(
      '/v1/asset-assignments/filter-options',
    );
    return AssetFilterCatalog.fromJson(_map(response.data));
  }

  Future<AssetFilterCatalog> requestFilterOptions() async {
    final response = await _client.dio.get('/v1/asset-requests/filter-options');
    return AssetFilterCatalog.fromJson(_map(response.data));
  }

  Future<AssetType> getType(String id) async {
    final response = await _client.dio.get('/v1/asset-types/$id');
    return AssetType.fromJson(_entity(response.data, 'type'));
  }

  Future<AssetTypeSchemaEnvelope> getTypeSchemaEnvelope(
    String id, {
    String mode = 'published',
  }) async {
    final response = await _client.dio.get(
      '/v1/asset-types/$id/schema',
      queryParameters: {'mode': mode},
    );
    return AssetTypeSchemaEnvelope.fromJson(_map(response.data));
  }

  Future<AssetSchemaVersion> getTypeSchema(
    String id, {
    String mode = 'published',
  }) async {
    final envelope = await getTypeSchemaEnvelope(id, mode: mode);
    final schema = envelope.schema;
    if (schema == null) {
      throw StateError('No $mode schema exists for asset type $id.');
    }
    return schema;
  }

  Future<AssetType> createType({
    required String name,
    required String code,
    required AssetTrackingMode trackingMode,
    required AssetReturnPolicy returnPolicy,
    String? codePrefix,
    AssetAcknowledgementPolicy acknowledgementPolicy =
        AssetAcknowledgementPolicy.required,
    String? starterTemplate,
  }) async {
    final response = await _client.dio.post(
      '/v1/asset-types',
      data: {
        'name': name.trim(),
        'type_code': code.trim(),
        'tracking_mode': trackingMode.api,
        'return_policy': returnPolicy.api,
        'code_prefix': _present(codePrefix) ? codePrefix!.trim() : code.trim(),
        'acknowledgement_policy': acknowledgementPolicy.api,
        if (_present(starterTemplate))
          'starter_template': starterTemplate!.trim(),
      },
    );
    return AssetType.fromJson(_entity(response.data, 'type'));
  }

  Future<AssetSchemaVersion> saveTypeDraft(
    String id, {
    required int expectedRevision,
    required String name,
    required String code,
    required AssetTrackingMode trackingMode,
    required AssetReturnPolicy returnPolicy,
    required AssetAcknowledgementPolicy acknowledgementPolicy,
    String? codePrefix,
    required List<AssetFieldDefinition> fields,
  }) async {
    final response = await _client.dio.put(
      '/v1/asset-types/$id/draft',
      data: {
        'expected_revision': expectedRevision,
        'name': name.trim(),
        'tracking_mode': trackingMode.api,
        'return_policy': returnPolicy.api,
        'acknowledgement_policy': acknowledgementPolicy.api,
        if (_present(codePrefix)) 'code_prefix': codePrefix!.trim(),
        'fields': fields.map((field) => field.toJson()).toList(),
      },
    );
    return AssetSchemaVersion.fromJson(_entity(response.data, 'schema'));
  }

  /// Runs the same server validation as publish without making the immutable
  /// version live. The endpoint uses `preview_only` so draft and publish share
  /// one concurrency/impact implementation.
  Future<AssetPublishImpact> previewTypePublish(
    String id, {
    required int expectedRevision,
  }) async {
    final response = await _client.dio.post(
      '/v1/asset-types/$id/publish',
      data: {'expected_revision': expectedRevision, 'preview_only': true},
    );
    final body = _map(response.data);
    return AssetPublishImpact.fromJson(_map(body['impact'] ?? body));
  }

  Future<AssetSchemaVersion> publishType(
    String id, {
    required int expectedRevision,
  }) async {
    final response = await _client.dio.post(
      '/v1/asset-types/$id/publish',
      data: {'expected_revision': expectedRevision, 'preview_only': false},
    );
    return AssetSchemaVersion.fromJson(_entity(response.data, 'schema'));
  }

  Future<AssetType> duplicateType(
    String id, {
    required String name,
    required String typeCode,
    required String codePrefix,
  }) async {
    final response = await _client.dio.post(
      '/v1/asset-types/$id/duplicate',
      data: {
        'name': name.trim(),
        'type_code': typeCode.trim(),
        'code_prefix': codePrefix.trim(),
      },
    );
    return AssetType.fromJson(_entity(response.data, 'type'));
  }

  Future<AssetType> setTypeActive(
    String id,
    bool active, {
    required int expectedRevision,
  }) async {
    final response = await _client.dio.patch(
      '/v1/asset-types/$id/status',
      data: {'is_active': active, 'expected_revision': expectedRevision},
    );
    return AssetType.fromJson(_entity(response.data, 'type'));
  }

  Future<AssetPage<AssetRecord>> listAssets({
    String? search,
    String? assetTypeId,
    String? branchId,
    String? trackingMode,
    String? status,
    String? updatedFrom,
    String? updatedTo,
    String? sort,
    String? direction,
    String? sortFieldId,
    String? sortDirection,
    Map<String, Object?> fieldFilters = const {},
    bool availableOnly = false,
    int page = 1,
    int limit = 50,
    CancelToken? cancelToken,
  }) async {
    final response = await _client.dio.get(
      '/v1/assets',
      queryParameters: _assetQuery(
        search: search,
        assetTypeId: assetTypeId,
        branchId: branchId,
        trackingMode: trackingMode,
        status: status,
        updatedFrom: updatedFrom,
        updatedTo: updatedTo,
        fieldFilters: fieldFilters,
        availableOnly: availableOnly,
        sortFieldId: sortFieldId ?? sort,
        sortDirection: sortDirection ?? direction,
        page: page,
        limit: limit,
      ),
      cancelToken: cancelToken,
    );
    return AssetPage.fromJson(_map(response.data), AssetRecord.fromJson);
  }

  Future<Uint8List> exportAssetsCsv({
    String? search,
    String? assetTypeId,
    String? branchId,
    String? trackingMode,
    String? status,
    String? updatedFrom,
    String? updatedTo,
    Map<String, Object?> fieldFilters = const {},
    String? sortFieldId,
    String? sortDirection,
  }) async {
    final response = await _client.dio.get<Object>(
      '/v1/assets/export.csv',
      queryParameters: _assetQuery(
        search: search,
        assetTypeId: assetTypeId,
        branchId: branchId,
        trackingMode: trackingMode,
        status: status,
        updatedFrom: updatedFrom,
        updatedTo: updatedTo,
        fieldFilters: fieldFilters,
        availableOnly: false,
        sortFieldId: sortFieldId,
        sortDirection: sortDirection,
        page: 1,
        limit: 50,
      ),
      options: Options(responseType: ResponseType.bytes),
    );
    final data = response.data;
    if (data is Uint8List) return data;
    if (data is List<int>) return Uint8List.fromList(data);
    return Uint8List(0);
  }

  Future<AssetRecord> getAsset(String id) async {
    final response = await _client.dio.get('/v1/assets/$id');
    return AssetRecord.fromJson(_entity(response.data, 'asset'));
  }

  Map<String, Object?> _assetQuery({
    required String? search,
    required String? assetTypeId,
    required String? branchId,
    required String? trackingMode,
    required String? status,
    required String? updatedFrom,
    required String? updatedTo,
    required Map<String, Object?> fieldFilters,
    required bool availableOnly,
    required String? sortFieldId,
    required String? sortDirection,
    required int page,
    required int limit,
  }) {
    final filters = <Map<String, Object?>>[];
    for (final entry in fieldFilters.entries) {
      final raw = entry.value;
      if (raw is Map && raw['operator'] != null) {
        filters.add({
          'field_id': entry.key,
          'operator': raw['operator'],
          if (raw.containsKey('value')) 'value': raw['value'],
        });
      } else {
        filters.add({
          'field_id': entry.key,
          'operator': 'equals',
          'value': raw,
        });
      }
    }
    return {
      if (_present(search)) 'q': search!.trim(),
      if (_present(assetTypeId)) 'asset_type_id': assetTypeId,
      if (_present(branchId)) 'branch_id': branchId,
      if (_present(trackingMode)) 'tracking_mode': trackingMode,
      if (_present(status)) 'operational_status': status,
      if (availableOnly) 'available_only': true,
      if (_present(updatedFrom)) 'updated_from': updatedFrom,
      if (_present(updatedTo)) 'updated_to': updatedTo,
      if (filters.isNotEmpty) 'field_filters': jsonEncode(filters),
      if (_present(sortFieldId)) 'sort_field_id': sortFieldId,
      if (_present(sortFieldId))
        'sort_direction': sortDirection == 'desc' ? 'desc' : 'asc',
      'page': page,
      'limit': limit,
    };
  }

  Future<AssetRecord> createAsset({
    required String assetTypeId,
    required String schemaVersionId,
    required String branchId,
    String? assetCode,
    String? location,
    num? openingQuantity,
    Map<String, Object?> fieldValues = const {},
    String? idempotencyKey,
  }) async {
    final response = await _client.dio.post(
      '/v1/assets',
      data: {
        'asset_type_id': assetTypeId,
        'schema_version_id': schemaVersionId,
        'branch_id': branchId,
        if (_present(assetCode)) 'asset_code': assetCode!.trim(),
        if (_present(location)) 'location': location!.trim(),
        'opening_quantity': ?openingQuantity,
        'field_values': fieldValues,
      },
      options: Options(
        headers: {'Idempotency-Key': idempotencyKey ?? _idempotencyKey()},
      ),
    );
    return AssetRecord.fromJson(_entity(response.data, 'asset'));
  }

  Future<AssetRecord> updateAsset(
    String id, {
    required int expectedRevision,
    required String schemaVersionId,
    String? branchId,
    String? location,
    String? operationalStatus,
    Map<String, Object?> fieldValues = const {},
    String? idempotencyKey,
  }) async {
    final response = await _client.dio.patch(
      '/v1/assets/$id',
      data: {
        'expected_revision': expectedRevision,
        'schema_version_id': schemaVersionId,
        if (_present(branchId)) 'branch_id': branchId,
        if (location != null) 'location': location.trim(),
        if (_present(operationalStatus))
          'operational_status': operationalStatus,
        'field_values': fieldValues,
      },
      options: Options(
        headers: {'Idempotency-Key': idempotencyKey ?? _idempotencyKey()},
      ),
    );
    return AssetRecord.fromJson(_entity(response.data, 'asset'));
  }

  Future<List<AssetTimelineEvent>> assetTimeline(String id) async {
    final response = await _client.dio.get('/v1/assets/$id/timeline');
    final body = _map(response.data);
    return ((body['data'] ?? body['events']) as List? ?? const [])
        .whereType<Map>()
        .map(
          (event) =>
              AssetTimelineEvent.fromJson(Map<String, dynamic>.from(event)),
        )
        .toList();
  }

  Future<AssetRecord> adjustStock(
    String id, {
    required int expectedRevision,
    required num quantityDelta,
    required String movementType,
    required String reason,
    String? idempotencyKey,
  }) async {
    final response = await _client.dio.post(
      '/v1/assets/$id/stock-adjustments',
      data: {
        'expected_revision': expectedRevision,
        'quantity_delta': quantityDelta,
        'movement_type': movementType,
        'reason': reason.trim(),
      },
      options: Options(
        headers: {'Idempotency-Key': idempotencyKey ?? _idempotencyKey()},
      ),
    );
    return AssetRecord.fromJson(_entity(response.data, 'asset'));
  }

  Future<void> completeRepair(
    String assetId, {
    required String assignmentId,
    required int expectedRevision,
    required String reason,
    String? idempotencyKey,
  }) async {
    await _client.dio.post(
      '/v1/assets/$assetId/repair-complete',
      data: {
        'assignment_id': assignmentId,
        'expected_revision': expectedRevision,
        'reason': reason.trim(),
      },
      options: Options(
        headers: {'Idempotency-Key': idempotencyKey ?? _idempotencyKey()},
      ),
    );
  }

  Future<AssetRecord> retireAsset(
    String id, {
    required int expectedRevision,
    required String reasonCategory,
    String? reason,
    String? idempotencyKey,
  }) async {
    final response = await _client.dio.post(
      '/v1/assets/$id/retire',
      data: {
        'expected_revision': expectedRevision,
        'reason_category': reasonCategory,
        'reason': _present(reason) ? reason!.trim() : reasonCategory,
      },
      options: Options(
        headers: {'Idempotency-Key': idempotencyKey ?? _idempotencyKey()},
      ),
    );
    return AssetRecord.fromJson(_entity(response.data, 'asset'));
  }

  Future<Uint8List> labelsPdf(List<String> assetIds) async {
    final response = await _client.dio.post<List<int>>(
      '/v1/assets/labels.pdf',
      data: {'asset_ids': assetIds},
      options: Options(responseType: ResponseType.bytes),
    );
    return Uint8List.fromList(response.data ?? const []);
  }

  Future<AssetPage<AssetAssignment>> listAssignments({
    String? search,
    String? status,
    String? assetTypeId,
    String? branchId,
    String? issueFrom,
    String? issueTo,
    String? employeeId,
    bool ownOnly = false,
    int page = 1,
    int limit = 50,
  }) async {
    final response = await _client.dio.get(
      '/v1/asset-assignments',
      queryParameters: {
        if (_present(search)) 'q': search!.trim(),
        if (_present(status)) 'status': status,
        if (_present(assetTypeId)) 'asset_type_id': assetTypeId,
        if (_present(branchId)) 'branch_id': branchId,
        if (_present(issueFrom)) 'issue_from': issueFrom,
        if (_present(issueTo)) 'issue_to': issueTo,
        if (_present(employeeId)) 'employee_id': employeeId,
        if (ownOnly) 'own_only': true,
        'page': page,
        'limit': limit,
      },
    );
    return AssetPage.fromJson(_map(response.data), AssetAssignment.fromJson);
  }

  Future<AssetAssignment> getAssignment(String id) async {
    final response = await _client.dio.get('/v1/asset-assignments/$id');
    return AssetAssignment.fromJson(_entity(response.data, 'assignment'));
  }

  Future<List<AssetAssignment>> batchIssue({
    required String employeeId,
    required List<Map<String, Object?>> lines,
    required String issueDate,
    String? expectedReturnDate,
    String? idempotencyKey,
  }) async {
    final response = await _client.dio.post(
      '/v1/asset-assignments/batch',
      data: {
        'employee_id': employeeId,
        'issue_date': issueDate,
        if (_present(expectedReturnDate))
          'expected_return_date': expectedReturnDate,
        'lines': lines,
      },
      options: Options(
        headers: {'Idempotency-Key': idempotencyKey ?? _idempotencyKey()},
      ),
    );
    final body = _map(response.data);
    final rows = (body['data'] ?? body['assignments']) as List? ?? const [];
    return rows
        .whereType<Map>()
        .map((row) => AssetAssignment.fromJson(Map<String, dynamic>.from(row)))
        .toList();
  }

  Future<AssetAssignment> acknowledgeAssignment(
    String id, {
    required int expectedRevision,
    required String response,
    String? note,
    String? idempotencyKey,
  }) => _assignmentAction(
    id,
    'acknowledge',
    data: {
      'expected_revision': expectedRevision,
      'response': response,
      if (_present(note)) 'note': note!.trim(),
    },
    idempotencyKey: idempotencyKey,
  );

  Future<AssetAssignment> returnAssignment(
    String id, {
    required int expectedRevision,
    required int expectedAssetRevision,
    required String schemaVersionId,
    required String outcome,
    Map<String, Object?> fieldValues = const {},
    String? note,
    String? idempotencyKey,
  }) => _assignmentAction(
    id,
    'return',
    data: {
      'outcome': outcome,
      'schema_version_id': schemaVersionId,
      'field_values': fieldValues,
      'expected_revision': expectedRevision,
      'expected_asset_revision': expectedAssetRevision,
      if (_present(note)) 'note': note!.trim(),
    },
    idempotencyKey: idempotencyKey,
  );

  Future<AssetAssignment> transferAssignment(
    String id, {
    required int expectedRevision,
    required int expectedAssetRevision,
    required String newEmployeeId,
    String? expectedReturnDate,
    String? note,
    String? idempotencyKey,
  }) => _assignmentAction(
    id,
    'transfer',
    data: {
      'employee_id': newEmployeeId,
      'expected_revision': expectedRevision,
      'expected_asset_revision': expectedAssetRevision,
      'expected_return_date': ?expectedReturnDate,
      if (_present(note)) 'note': note!.trim(),
    },
    idempotencyKey: idempotencyKey,
  );

  Future<AssetAssignment> replaceAssignment(
    String id, {
    required String oldAssetId,
    required String replacementAssetId,
    required int expectedRevision,
    required int expectedOldAssetRevision,
    required int expectedNewAssetRevision,
    required String returnSchemaVersionId,
    required String replacementSchemaVersionId,
    required String oldItemOutcome,
    Map<String, Object?> returnFieldValues = const {},
    Map<String, Object?> incidentFieldValues = const {},
    String? expectedReturnDate,
    String? note,
    Map<String, Object?>? recovery,
    String? idempotencyKey,
  }) => _assignmentAction(
    id,
    'replace',
    data: {
      'old_asset_record_id': oldAssetId,
      'new_asset_record_id': replacementAssetId,
      'old_item_outcome': oldItemOutcome,
      'expected_revision': expectedRevision,
      'expected_old_asset_revision': expectedOldAssetRevision,
      'expected_new_asset_revision': expectedNewAssetRevision,
      'return_schema_version_id': returnSchemaVersionId,
      'replacement_schema_version_id': replacementSchemaVersionId,
      'return_field_values': returnFieldValues,
      'replacement_field_values': incidentFieldValues,
      'expected_return_date': ?expectedReturnDate,
      if (_present(note)) 'note': note!.trim(),
      'recovery': ?recovery,
    },
    idempotencyKey: idempotencyKey,
  );

  Future<AssetAssignment> _assignmentAction(
    String id,
    String action, {
    required Map<String, Object?> data,
    String? idempotencyKey,
  }) async {
    final response = await _client.dio.post(
      '/v1/asset-assignments/$id/$action',
      data: data,
      options: Options(
        headers: {'Idempotency-Key': idempotencyKey ?? _idempotencyKey()},
      ),
    );
    return AssetAssignment.fromJson(_entity(response.data, 'assignment'));
  }

  Future<AssetPage<AssetRequest>> listRequests({
    String? search,
    String? status,
    String? requestType,
    String? branchId,
    String? requestedFrom,
    String? requestedTo,
    String? employeeId,
    bool ownOnly = false,
    int page = 1,
    int limit = 50,
  }) async {
    final response = await _client.dio.get(
      '/v1/asset-requests',
      queryParameters: {
        if (_present(search)) 'q': search!.trim(),
        if (_present(status)) 'status': status,
        if (_present(requestType)) 'request_type': requestType,
        if (_present(branchId)) 'branch_id': branchId,
        if (_present(requestedFrom)) 'requested_from': requestedFrom,
        if (_present(requestedTo)) 'requested_to': requestedTo,
        if (_present(employeeId)) 'employee_id': employeeId,
        if (ownOnly) 'own_only': true,
        'page': page,
        'limit': limit,
      },
    );
    return AssetPage.fromJson(_map(response.data), AssetRequest.fromJson);
  }

  Future<AssetRequest> getRequest(String id) async {
    final response = await _client.dio.get('/v1/asset-requests/$id');
    return AssetRequest.fromJson(_entity(response.data, 'request'));
  }

  Future<AssetRequest> createRequest({
    required String assignmentId,
    required int expectedAssignmentRevision,
    required String schemaVersionId,
    required String requestType,
    Map<String, Object?> fieldValues = const {},
    String? idempotencyKey,
  }) async {
    final response = await _client.dio.post(
      '/v1/asset-requests',
      data: {
        'assignment_id': assignmentId,
        'expected_assignment_revision': expectedAssignmentRevision,
        'schema_version_id': schemaVersionId,
        'request_type': requestType,
        'field_values': fieldValues,
      },
      options: Options(
        headers: {'Idempotency-Key': idempotencyKey ?? _idempotencyKey()},
      ),
    );
    return AssetRequest.fromJson(_entity(response.data, 'request'));
  }

  Future<AssetRequest> cancelRequest(
    String id, {
    required int expectedRevision,
    String? idempotencyKey,
  }) => _requestAction(
    id,
    'cancel',
    data: {'expected_revision': expectedRevision},
    idempotencyKey: idempotencyKey,
  );

  Future<AssetRequest> decideRequest(
    String id, {
    required int expectedRevision,
    required bool approve,
    String? reason,
    String? idempotencyKey,
  }) => _requestAction(
    id,
    'decision',
    data: {
      'expected_revision': expectedRevision,
      'decision': approve ? 'approve' : 'reject',
      if (_present(reason)) 'reason': reason!.trim(),
    },
    idempotencyKey: idempotencyKey,
  );

  Future<AssetRequest> fulfilRequest(
    String id, {
    required int expectedRevision,
    String? note,
    String? idempotencyKey,
  }) => _requestAction(
    id,
    'fulfil',
    data: {
      'expected_revision': expectedRevision,
      if (_present(note)) 'note': note!.trim(),
    },
    idempotencyKey: idempotencyKey,
  );

  Future<AssetRequest> _requestAction(
    String id,
    String action, {
    Map<String, Object?> data = const {},
    String? idempotencyKey,
  }) async {
    final response = await _client.dio.post(
      '/v1/asset-requests/$id/$action',
      data: data,
      options: Options(
        headers: {'Idempotency-Key': idempotencyKey ?? _idempotencyKey()},
      ),
    );
    return AssetRequest.fromJson(_entity(response.data, 'request'));
  }

  Future<AssetPage<AssetRecovery>> listRecoveries({
    String? employeeId,
    String? status,
    bool ownOnly = false,
    int page = 1,
    int limit = 50,
  }) async {
    final response = await _client.dio.get(
      '/v1/asset-recoveries',
      queryParameters: {
        if (_present(employeeId)) 'employee_id': employeeId,
        if (_present(status)) 'status': status,
        if (ownOnly) 'own_only': true,
        'page': page,
        'limit': limit,
      },
    );
    return AssetPage.fromJson(_map(response.data), AssetRecovery.fromJson);
  }

  Future<AssetRecovery> getRecovery(String id) async {
    final response = await _client.dio.get('/v1/asset-recoveries/$id');
    return AssetRecovery.fromJson(_entity(response.data, 'recovery'));
  }

  Future<AssetRecovery> createRecovery({
    required String assignmentId,
    required int expectedAssignmentRevision,
    required String amount,
    required String reason,
    String? idempotencyKey,
  }) => _recoveryCreate(
    assignmentId: assignmentId,
    expectedAssignmentRevision: expectedAssignmentRevision,
    amount: amount,
    reason: reason,
    idempotencyKey: idempotencyKey,
  );

  Future<AssetRecovery> _recoveryCreate({
    required String assignmentId,
    required int expectedAssignmentRevision,
    required String amount,
    required String reason,
    String? idempotencyKey,
  }) async {
    final response = await _client.dio.post(
      '/v1/asset-recoveries',
      data: {
        'assignment_id': assignmentId,
        'expected_assignment_revision': expectedAssignmentRevision,
        'amount': amount,
        'reason': reason.trim(),
      },
      options: Options(
        headers: {'Idempotency-Key': idempotencyKey ?? _idempotencyKey()},
      ),
    );
    return AssetRecovery.fromJson(_entity(response.data, 'recovery'));
  }

  Future<AssetRecovery> respondToRecovery(
    String id, {
    required int expectedRevision,
    required bool acknowledge,
    String? note,
    String? idempotencyKey,
  }) => _recoveryAction(
    id,
    'respond',
    data: {
      'expected_revision': expectedRevision,
      'response': acknowledge ? 'acknowledge' : 'dispute',
      if (_present(note)) 'note': note!.trim(),
    },
    idempotencyKey: idempotencyKey,
  );

  Future<AssetRecovery> decideRecovery(
    String id, {
    required int expectedRevision,
    required String decision,
    String? reason,
    String? overrideReason,
    String? idempotencyKey,
  }) => _recoveryAction(
    id,
    'decision',
    data: {
      'expected_revision': expectedRevision,
      'decision': decision,
      if (_present(reason)) 'reason': reason!.trim(),
      if (_present(overrideReason)) 'override_reason': overrideReason!.trim(),
    },
    idempotencyKey: idempotencyKey,
  );

  Future<AssetRecovery> _recoveryAction(
    String id,
    String action, {
    Map<String, Object?> data = const {},
    String? idempotencyKey,
  }) async {
    final response = await _client.dio.post(
      '/v1/asset-recoveries/$id/$action',
      data: data,
      options: Options(
        headers: {'Idempotency-Key': idempotencyKey ?? _idempotencyKey()},
      ),
    );
    return AssetRecovery.fromJson(_entity(response.data, 'recovery'));
  }

  Future<AssetAttachmentPresign> presignAttachment({
    required String assetTypeId,
    required String fieldId,
    required String fileName,
    required String contentType,
    required int sizeBytes,
  }) async {
    final response = await _client.dio.post(
      '/v1/asset-attachments/presign',
      data: {
        'asset_type_id': assetTypeId,
        'field_id': fieldId,
        'file_name': fileName,
        'content_type': contentType,
        'size_bytes': sizeBytes,
      },
    );
    return AssetAttachmentPresign.fromJson(_map(response.data));
  }

  Future<void> uploadAttachmentBytes(
    AssetAttachmentPresign presign,
    Uint8List bytes,
  ) async {
    final response = await http.put(
      Uri.parse(presign.uploadUrl),
      headers: {'content-type': presign.contentType},
      body: bytes,
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw StateError('asset_attachment_upload_failed');
    }
  }

  Future<AssetAttachmentValue> confirmAttachment({
    required AssetAttachmentPresign presign,
    required String fieldId,
  }) async {
    final response = await _client.dio.post(
      '/v1/asset-attachments/confirm',
      data: {
        'r2_key': presign.r2Key,
        'field_id': fieldId,
        'file_name': presign.fileName,
        'content_type': presign.contentType,
        'size_bytes': presign.sizeBytes,
      },
    );
    return AssetAttachmentValue.fromJson(_entity(response.data, 'attachment'));
  }

  Future<String> attachmentDownloadUrl(String id) async {
    final response = await _client.dio.get(
      '/v1/asset-attachments/$id/download',
    );
    return _string(_map(response.data)['download_url']);
  }

  Future<void> deleteAttachment(String id) async {
    await _client.dio.delete('/v1/asset-attachments/$id');
  }

  Future<Map<String, dynamic>> createImport({
    required String assetTypeId,
    required String fileName,
    required String contentType,
    required int sizeBytes,
  }) async {
    final response = await _client.dio.post(
      '/v1/assets/imports',
      data: {
        'asset_type_id': assetTypeId,
        'file_name': fileName,
        'content_type': contentType,
        'size_bytes': sizeBytes,
      },
    );
    return _map(response.data);
  }

  Future<Map<String, dynamic>> previewImport(
    String id, {
    required Map<String, String> mapping,
  }) async {
    final response = await _client.dio.post(
      '/v1/assets/imports/$id/preview',
      data: {'mapping': mapping},
    );
    return _map(response.data);
  }

  Future<Map<String, dynamic>> finalizeImport(String id) async {
    final response = await _client.dio.post(
      '/v1/assets/imports/$id/finalize',
      options: Options(headers: {'Idempotency-Key': _idempotencyKey()}),
    );
    return _map(response.data);
  }

  Future<AssetPage<Map<String, dynamic>>> importHistory({
    int page = 1,
    int limit = 50,
  }) async {
    final response = await _client.dio.get(
      '/v1/assets/imports',
      queryParameters: {'page': page, 'limit': limit},
    );
    return AssetPage.fromJson(
      _map(response.data),
      (row) => Map<String, dynamic>.from(row),
    );
  }

  Future<Map<String, dynamic>> importDetail(String id) async {
    final response = await _client.dio.get('/v1/assets/imports/$id');
    return _map(_entity(response.data, 'import'));
  }

  Future<String> importErrorDownloadUrl(String id) async {
    final response = await _client.dio.get('/v1/assets/imports/$id/errors.csv');
    return _string(_map(response.data)['download_url']);
  }

  Future<Uint8List> importErrorCsv(String id) async {
    final downloadUrl = await importErrorDownloadUrl(id);
    if (downloadUrl.isEmpty) {
      throw StateError('asset_import_error_url_missing');
    }
    final response = await http.get(Uri.parse(downloadUrl));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw StateError('asset_import_error_download_failed');
    }
    return response.bodyBytes;
  }

  Future<void> undoImport(String id) async {
    await _client.dio.post(
      '/v1/assets/imports/$id/undo',
      options: Options(headers: {'Idempotency-Key': _idempotencyKey()}),
    );
  }

  /// Maps stable server field IDs to actionable messages. Unknown/global
  /// errors remain at the form level instead of being assigned to a field.
  static Map<String, String> fieldErrorsFrom(Object error) {
    if (error is! DioException) return const {};
    final body = error.response?.data;
    if (body is! Map) return const {};
    final details = body['details'];
    final raw =
        body['field_errors'] ??
        body['errors'] ??
        (details is Map ? details['fields'] : null);
    if (raw is Map) {
      return {
        for (final entry in raw.entries)
          if (_present(entry.key.toString()))
            entry.key.toString(): _fieldMessage(entry.value),
      };
    }
    if (raw is List) {
      final result = <String, String>{};
      for (final item in raw.whereType<Map>()) {
        final fieldId = _string(item['field_id'] ?? item['field']);
        if (fieldId.isEmpty) continue;
        result[fieldId] = _fieldMessage(item['message'] ?? item['code']);
      }
      return result;
    }
    return const {};
  }

  static String errorCode(Object error) {
    if (error is DioException && error.response?.data is Map) {
      return _string((error.response!.data as Map)['error']);
    }
    return '';
  }

  static String _fieldMessage(Object? value) {
    if (value is List && value.isNotEmpty) return _fieldMessage(value.first);
    if (value is Map) {
      return _fieldMessage(value['message'] ?? value['code']);
    }
    final code = _string(value);
    return switch (code) {
      'required' => 'This field is required.',
      'invalid_format' => 'Enter a valid value.',
      'not_unique' => 'This value is already in use.',
      'too_short' => 'This value is too short.',
      'too_long' => 'This value is too long.',
      'out_of_range' => 'Enter a value within the allowed range.',
      'unknown_option' => 'Select an available option.',
      'retired_option' => 'This option is no longer available.',
      _ => code.isEmpty ? 'Check this field.' : code,
    };
  }
}

class AssetAttachmentPresign {
  const AssetAttachmentPresign({
    required this.uploadUrl,
    required this.r2Key,
    required this.fileName,
    required this.contentType,
    required this.sizeBytes,
  });

  final String uploadUrl;
  final String r2Key;
  final String fileName;
  final String contentType;
  final int sizeBytes;

  factory AssetAttachmentPresign.fromJson(Map<String, dynamic> json) =>
      AssetAttachmentPresign(
        uploadUrl: _string(json['upload_url']),
        r2Key: _string(json['r2_key'] ?? json['key']),
        fileName: _string(json['file_name']),
        contentType: _string(json['content_type']),
        sizeBytes: _int(json['size_bytes']) ?? 0,
      );
}

Map<String, dynamic> _map(Object? value) =>
    value is Map ? Map<String, dynamic>.from(value) : const <String, dynamic>{};

Map<String, dynamic> _entity(Object? data, String key) {
  final body = _map(data);
  return body[key] is Map ? _map(body[key]) : body;
}

bool _present(String? value) => (value ?? '').trim().isNotEmpty;

String _string(Object? value) => value?.toString().trim() ?? '';

int? _int(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '');
}

String _idempotencyKey() {
  final random = Random.secure();
  final bytes = List<int>.generate(12, (_) => random.nextInt(256));
  return 'asset-${DateTime.now().microsecondsSinceEpoch}-'
      '${base64Url.encode(bytes).replaceAll('=', '')}';
}
