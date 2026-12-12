import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/attendance_api.dart';
import 'package:anvatrix_crm/services/audit_log_api.dart';
import 'package:anvatrix_crm/services/automation_runs_api.dart';
import 'package:anvatrix_crm/services/dpdp_api.dart';
import 'package:anvatrix_crm/services/leave_api.dart';
import 'package:anvatrix_crm/services/user_api.dart';
import 'package:anvatrix_crm/services/webhook_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';

ApiClient _client({required Map<String, dynamic> response}) {
  final client = ApiClient(AppState());
  client.dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        handler.resolve(
          Response<Map<String, dynamic>>(
            requestOptions: options,
            statusCode: 200,
            data: response,
          ),
        );
      },
    ),
  );
  return client;
}

void main() {
  test('exact page APIs forward paging and complete filter scopes', () async {
    final client = ApiClient(AppState());
    final requests = <RequestOptions>[];
    client.dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          requests.add(options);
          handler.resolve(
            Response<Map<String, dynamic>>(
              requestOptions: options,
              statusCode: 200,
              data: const {'data': [], 'total': 0},
            ),
          );
        },
      ),
    );

    final audit = await AuditLogApi(client).listPage(
      filters: AuditLogFilters(
        user: 'user-1',
        action: 'customer.created',
        entityType: 'customer',
        entityId: 'customer-9',
        from: DateTime.utc(2026, 7, 1),
        to: DateTime.utc(2026, 7, 12, 23, 59, 59),
      ),
      page: 2,
      limit: 25,
    );
    final automation = await AutomationRunsApi(
      client,
    ).listPage(outcome: 'error', hasFailures: true, page: 3, limit: 50);
    final dpdp = await DpdpApi(client).listDsrPage(
      status: 'pending',
      requestType: 'access',
      query: '  Asha Rao  ',
      from: '2026-07-01T00:00:00.000Z',
      to: '2026-07-12T23:59:59.999999Z',
      page: 4,
      limit: 10,
    );
    final webhook = await WebhookApi(client).listDeliveriesPage(
      webhookId: 'webhook-7',
      status: 'retry',
      page: 5,
      limit: 20,
    );
    final users = await UserApi(client).list(
      branchId: 'branch-1',
      departmentId: 'department-1',
      designationId: 'designation-1',
      shiftId: 'shift-1',
      role: 'manager',
      search: '  EMP-0042  ',
      status: 'pending',
      excludeOwner: true,
      page: 6,
      limit: 50,
    );

    expect(requests, hasLength(5));
    expect(requests[0].path, '/v1/audit-log');
    expect(requests[0].queryParameters, {
      'user': 'user-1',
      'action': 'customer.created',
      'entity_type': 'customer',
      'entity_id': 'customer-9',
      'from': '2026-07-01T00:00:00.000Z',
      'to': '2026-07-12T23:59:59.000Z',
      'page': 2,
      'limit': 25,
    });
    expect(requests[1].path, '/v1/automations/runs');
    expect(requests[1].queryParameters, {
      'outcome': 'error',
      'has_failures': 'true',
      'page': 3,
      'limit': 50,
    });
    expect(requests[2].path, '/v1/dpdp/dsr');
    expect(requests[2].queryParameters, {
      'status': 'pending',
      'request_type': 'access',
      'q': 'Asha Rao',
      'from': '2026-07-01T00:00:00.000Z',
      'to': '2026-07-12T23:59:59.999999Z',
      'page': 4,
      'limit': 10,
    });
    expect(requests[3].path, '/v1/webhook-deliveries');
    expect(requests[3].queryParameters, {
      'webhook_id': 'webhook-7',
      'status': 'retry',
      'page': 5,
      'limit': 20,
    });
    expect(requests[4].path, '/v1/users');
    expect(requests[4].queryParameters, {
      'branch_id': 'branch-1',
      'department_id': 'department-1',
      'designation_id': 'designation-1',
      'shift_id': 'shift-1',
      'role': 'manager',
      'search': 'EMP-0042',
      'status': 'pending',
      'exclude_owner': 'true',
      'page': 6,
      'limit': 50,
    });
    expect(audit.total, 0);
    expect(automation.total, 0);
    expect(dpdp.total, 0);
    expect(webhook.total, 0);
    expect(users.total, 0);
  });

  test(
    'exact page APIs reject cursor-shaped responses without totals',
    () async {
      final client = _client(response: const {'data': [], 'next_cursor': null});

      await expectLater(
        AuditLogApi(client).listPage(page: 1, limit: 50),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            'unexpected_audit_log_total',
          ),
        ),
      );
      await expectLater(
        AutomationRunsApi(client).listPage(page: 1, limit: 50),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            'unexpected_runs_total',
          ),
        ),
      );
      await expectLater(
        DpdpApi(client).listDsrPage(page: 1, limit: 50),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            'unexpected_dsr_total',
          ),
        ),
      );
      await expectLater(
        WebhookApi(client).listDeliveriesPage(page: 1, limit: 50),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            'unexpected_webhook_delivery_total',
          ),
        ),
      );
    },
  );

  test('approval page APIs fail closed when exact totals are absent', () async {
    final correctionsClient = _client(response: const {'corrections': []});
    final leaveClient = _client(response: const {'requests': []});

    await expectLater(
      AttendanceApi(
        correctionsClient,
      ).correctionsQueue(terminalOnly: true, page: 1, limit: 50),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          'unexpected_correction_queue_total',
        ),
      ),
    );
    await expectLater(
      LeaveApi(leaveClient).queue(page: 1, limit: 50, terminalOnly: true),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          'unexpected_leave_queue_total',
        ),
      ),
    );
  });
}
