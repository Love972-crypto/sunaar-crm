import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/webhook_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';

void main() {
  test(
    'delivery cursor and exact page forward the identical filter scope',
    () async {
      final client = ApiClient(AppState());
      final requests = <RequestOptions>[];
      client.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests.add(options);
            if (options.path.endsWith('/filter-options')) {
              handler.resolve(
                Response<Map<String, dynamic>>(
                  requestOptions: options,
                  statusCode: 200,
                  data: const {
                    'event_types': ['customer.created', 'webhook.test'],
                  },
                ),
              );
              return;
            }
            handler.resolve(
              Response<Map<String, dynamic>>(
                requestOptions: options,
                statusCode: 200,
                data: options.queryParameters.containsKey('page')
                    ? const {'data': [], 'total': 0}
                    : const {'data': [], 'next_before': null},
              ),
            );
          },
        ),
      );
      final api = WebhookApi(client);
      final from = DateTime(2026, 7, 1);
      final to = DateTime(2026, 7, 12);

      await api.listDeliveries(
        webhookId: '6f575e4f-a06a-4283-9eb9-2e6ec1d09743',
        eventType: 'customer.created',
        status: 'dead',
        httpStatus: '5xx',
        createdFrom: from,
        createdTo: to,
        errorState: 'has_error',
        before: '900',
        limit: 50,
      );
      final page = await api.listDeliveriesPage(
        webhookId: '6f575e4f-a06a-4283-9eb9-2e6ec1d09743',
        eventType: 'customer.created',
        status: 'dead',
        httpStatus: '5xx',
        createdFrom: from,
        createdTo: to,
        errorState: 'has_error',
        page: 2,
        limit: 50,
      );
      final eventTypes = await api.listDeliveryEventTypes();

      expect(requests, hasLength(3));
      expect(requests[0].path, '/v1/webhook-deliveries');
      expect(requests[0].queryParameters, {
        'webhook_id': '6f575e4f-a06a-4283-9eb9-2e6ec1d09743',
        'status': 'dead',
        'event_type': 'customer.created',
        'http_status': '5xx',
        'created_from': '2026-07-01',
        'created_to': '2026-07-12',
        'error_state': 'has_error',
        'before': '900',
        'limit': 50,
      });
      expect(requests[1].path, '/v1/webhook-deliveries');
      expect(requests[1].queryParameters, {
        'webhook_id': '6f575e4f-a06a-4283-9eb9-2e6ec1d09743',
        'status': 'dead',
        'event_type': 'customer.created',
        'http_status': '5xx',
        'created_from': '2026-07-01',
        'created_to': '2026-07-12',
        'error_state': 'has_error',
        'page': 2,
        'limit': 50,
      });
      expect(requests[2].path, '/v1/webhook-deliveries/filter-options');
      expect(page.total, 0);
      expect(eventTypes, ['customer.created', 'webhook.test']);
    },
  );
}
