import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/call_log_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';

void main() {
  test('coaching exact page forwards every scoped query parameter', () async {
    final client = ApiClient(AppState());
    String? requestedPath;
    Map<String, dynamic>? requestedQuery;
    client.dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          requestedPath = options.path;
          requestedQuery = Map<String, dynamic>.from(options.queryParameters);
          handler.resolve(
            Response<Map<String, dynamic>>(
              requestOptions: options,
              statusCode: 200,
              data: const {'calls': [], 'total': 0},
            ),
          );
        },
      ),
    );

    final result = await CallLogApi(client).fetchCoachingQueuePage(
      page: 2,
      limit: 25,
      branchId: 'branch-1',
      agentId: 'agent-7',
      callType: 'outgoing',
      flaggedById: 'manager-4',
      feedbackState: 'awaiting_feedback',
      from: '2026-07-01',
      to: '2026-07-12',
      q: '  EMP-1001  ',
    );

    expect(requestedPath, '/v1/calls/coaching-queue');
    expect(requestedQuery, {
      'page': 2,
      'limit': 25,
      'branch_id': 'branch-1',
      'agent_id': 'agent-7',
      'call_type': 'outgoing',
      'flagged_by_id': 'manager-4',
      'feedback_state': 'awaiting_feedback',
      'from': '2026-07-01',
      'to': '2026-07-12',
      'q': 'EMP-1001',
    });
    expect(result.items, isEmpty);
    expect(result.total, 0);
  });

  test(
    'coaching cursor request keeps the same complete filter scope',
    () async {
      final client = ApiClient(AppState());
      Map<String, dynamic>? requestedQuery;
      client.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requestedQuery = Map<String, dynamic>.from(options.queryParameters);
            handler.resolve(
              Response<Map<String, dynamic>>(
                requestOptions: options,
                statusCode: 200,
                data: const {'calls': [], 'has_more': false},
              ),
            );
          },
        ),
      );

      await CallLogApi(client).fetchCoachingQueue(
        branchId: 'branch-1',
        agentId: 'agent-7',
        callType: 'incoming',
        flaggedById: 'manager-4',
        feedbackState: 'has_feedback',
        from: '2026-07-01',
        to: '2026-07-12',
        q: '  Acme  ',
        before: '2026-07-10T09:30:00Z',
        beforeId: 'call-50',
      );

      expect(requestedQuery, {
        'branch_id': 'branch-1',
        'agent_id': 'agent-7',
        'call_type': 'incoming',
        'flagged_by_id': 'manager-4',
        'feedback_state': 'has_feedback',
        'from': '2026-07-01',
        'to': '2026-07-12',
        'q': 'Acme',
        'before': '2026-07-10T09:30:00Z',
        'before_id': 'call-50',
      });
    },
  );

  test('coaching filter options parse complete identity catalogs', () async {
    final client = ApiClient(AppState());
    String? requestedPath;
    client.dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          requestedPath = options.path;
          handler.resolve(
            Response<Map<String, dynamic>>(
              requestOptions: options,
              statusCode: 200,
              data: const {
                'branches': [
                  {'id': 'branch-1', 'name': 'Head Office'},
                ],
                'agents': [
                  {
                    'id': 'agent-7',
                    'name': 'Asha Agent',
                    'emp_code': 'EMP-1001',
                    'branch_id': 'branch-1',
                    'branch_name': 'Head Office',
                  },
                ],
                'flaggers': [
                  {
                    'id': 'manager-4',
                    'name': 'Mira Manager',
                    'emp_code': 'EMP-2001',
                    'branch_id': 'branch-1',
                    'branch_name': 'Head Office',
                  },
                ],
              },
            ),
          );
        },
      ),
    );

    final options = await CallLogApi(client).fetchCoachingQueueFilterOptions();

    expect(requestedPath, '/v1/calls/coaching-queue/filter-options');
    expect(options.branches.single.name, 'Head Office');
    expect(
      options.agents.single.identityLabel,
      'EMP-1001 · Asha Agent · Head Office',
    );
    expect(
      options.flaggers.single.identityLabel,
      'EMP-2001 · Mira Manager · Head Office',
    );
  });

  test('call report exact page forwards paging, search and filters', () async {
    final client = ApiClient(AppState());
    String? requestedPath;
    Map<String, dynamic>? requestedQuery;
    client.dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          requestedPath = options.path;
          requestedQuery = Map<String, dynamic>.from(options.queryParameters);
          handler.resolve(
            Response<Map<String, dynamic>>(
              requestOptions: options,
              statusCode: 200,
              data: const {'calls': [], 'total': 0},
            ),
          );
        },
      ),
    );

    final result = await CallLogApi(client).fetchReportPage(
      page: 3,
      limit: 50,
      branchId: 'branch-2',
      agentId: 'agent-9',
      from: '2026-06-01',
      to: '2026-06-30',
      q: '  Acme Buyer  ',
      callType: 'outgoing',
      durationBucket: 'one_to_five_min',
      leadState: 'linked',
      recordingState: 'ready',
    );

    expect(requestedPath, '/v1/calls/report');
    expect(requestedQuery, {
      'page': 3,
      'limit': 50,
      'agent_id': 'agent-9',
      'branch_id': 'branch-2',
      'from': '2026-06-01',
      'to': '2026-06-30',
      'q': 'Acme Buyer',
      'call_type': 'outgoing',
      'duration_bucket': 'one_to_five_min',
      'lead_state': 'linked',
      'recording_state': 'ready',
    });
    expect(result.items, isEmpty);
    expect(result.total, 0);
  });

  test(
    'call report cursor request keeps the same complete filter scope',
    () async {
      final client = ApiClient(AppState());
      Map<String, dynamic>? requestedQuery;
      client.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requestedQuery = Map<String, dynamic>.from(options.queryParameters);
            handler.resolve(
              Response<Map<String, dynamic>>(
                requestOptions: options,
                statusCode: 200,
                data: const {'calls': [], 'has_more': false},
              ),
            );
          },
        ),
      );

      await CallLogApi(client).fetchReport(
        agentId: 'agent-9',
        branchId: 'branch-2',
        from: '2026-06-01',
        to: '2026-06-30',
        q: 'Buyer',
        callType: 'incoming',
        durationBucket: 'under_1m',
        leadState: 'not_linked',
        recordingState: 'none',
        before: '2026-06-20T10:00:00Z',
        beforeId: 'call-50',
      );

      expect(requestedQuery, {
        'agent_id': 'agent-9',
        'branch_id': 'branch-2',
        'from': '2026-06-01',
        'to': '2026-06-30',
        'q': 'Buyer',
        'call_type': 'incoming',
        'duration_bucket': 'under_1m',
        'lead_state': 'not_linked',
        'recording_state': 'none',
        'before': '2026-06-20T10:00:00Z',
        'before_id': 'call-50',
      });
    },
  );

  test(
    'call report export forwards every visible filter and returns bytes',
    () async {
      final client = ApiClient(AppState());
      String? requestedPath;
      Map<String, dynamic>? requestedQuery;
      ResponseType? responseType;
      client.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requestedPath = options.path;
            requestedQuery = Map<String, dynamic>.from(options.queryParameters);
            responseType = options.responseType;
            handler.resolve(
              Response<List<int>>(
                requestOptions: options,
                statusCode: 200,
                data: const [69, 109, 112, 32, 99, 111, 100, 101],
              ),
            );
          },
        ),
      );

      final bytes = await CallLogApi(client).exportReportCsv(
        agentId: 'agent-9',
        branchId: 'branch-2',
        from: '2026-07-01',
        to: '2026-07-12',
        q: '  Vipin  ',
        callType: 'outgoing',
        durationBucket: 'five_plus_min',
        leadState: 'linked',
        recordingState: 'ready',
      );

      expect(requestedPath, '/v1/calls/report/export');
      expect(responseType, ResponseType.bytes);
      expect(requestedQuery, {
        'agent_id': 'agent-9',
        'branch_id': 'branch-2',
        'from': '2026-07-01',
        'to': '2026-07-12',
        'q': 'Vipin',
        'call_type': 'outgoing',
        'duration_bucket': 'five_plus_min',
        'lead_state': 'linked',
        'recording_state': 'ready',
      });
      expect(bytes, [69, 109, 112, 32, 99, 111, 100, 101]);
    },
  );

  test(
    'exact page methods reject cursor-shaped responses without totals',
    () async {
      final client = ApiClient(AppState());
      client.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            handler.resolve(
              Response<Map<String, dynamic>>(
                requestOptions: options,
                statusCode: 200,
                data: const {'calls': [], 'has_more': false},
              ),
            );
          },
        ),
      );
      final api = CallLogApi(client);

      await expectLater(
        api.fetchCoachingQueuePage(page: 1, limit: 50),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            'unexpected_coaching_page_response',
          ),
        ),
      );
      await expectLater(
        api.fetchReportPage(page: 1, limit: 50),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            'unexpected_call_report_page_response',
          ),
        ),
      );
    },
  );
}
