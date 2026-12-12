import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/leave_type_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';

class _RecordingAdapter implements HttpClientAdapter {
  final List<RequestOptions> requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final body = options.method == 'GET'
        ? '{"leave_types":[{"id":"lt-1","key":"CL","name":"Casual",'
              '"is_paid":true,"is_active":false,"default_annual_quota":"12",'
              '"accrual_pattern":"annual","can_delete":true}]}'
        : '{"ok":true,"deleted":true}';
    return ResponseBody.fromString(
      body,
      200,
      headers: const {
        'content-type': ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  test('active/archive lists are explicitly server-filtered', () async {
    final client = ApiClient(AppState());
    final adapter = _RecordingAdapter();
    client.dio.httpClientAdapter = adapter;
    final api = LeaveTypeApi(client);

    final active = await api.list(active: true);
    final archived = await api.list(active: false);

    expect(adapter.requests, hasLength(2));
    expect(adapter.requests[0].path, '/v1/leave/types');
    expect(adapter.requests[0].queryParameters, {'active': 'true'});
    expect(adapter.requests[1].queryParameters, {'active': 'false'});
    expect(active.single.canDelete, isTrue);
    expect(archived.single.canDelete, isTrue);
  });

  test('permanent delete uses the explicit irreversible endpoint', () async {
    final client = ApiClient(AppState());
    final adapter = _RecordingAdapter();
    client.dio.httpClientAdapter = adapter;

    await LeaveTypeApi(client).deletePermanently('lt-7');

    expect(adapter.requests.single.method, 'DELETE');
    expect(adapter.requests.single.path, '/v1/leave/types/lt-7/permanent');
  });

  test('archive and restore use soft-lifecycle endpoints', () async {
    final client = ApiClient(AppState());
    final adapter = _RecordingAdapter();
    client.dio.httpClientAdapter = adapter;
    final api = LeaveTypeApi(client);

    await api.deactivate('lt-8');
    await api.reactivate('lt-8');

    expect(adapter.requests, hasLength(2));
    expect(adapter.requests[0].method, 'DELETE');
    expect(adapter.requests[0].path, '/v1/leave/types/lt-8');
    expect(adapter.requests[1].method, 'PATCH');
    expect(adapter.requests[1].path, '/v1/leave/types/lt-8');
    expect(adapter.requests[1].data, {'is_active': true});
  });
}
