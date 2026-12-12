import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/whatsapp_broadcast_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';

void main() {
  test('campaign history sends paging and parses the server total', () async {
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
              data: {
                'jobs': [
                  {
                    'id': 'job-26',
                    'name': 'July update',
                    'template_name': 'customer_update',
                    'language': 'en',
                    'message_type': 'transactional',
                    'status': 'completed',
                    'total_count': 100,
                    'queued_count': 0,
                    'sent_count': 100,
                    'delivered_count': 82,
                    'read_count': 61,
                    'unknown_count': 18,
                    'failed_count': 0,
                    'blocked_count': 0,
                  },
                ],
                'page': 2,
                'limit': 25,
                'total': 52,
              },
            ),
          );
        },
      ),
    );

    final page = await WhatsAppBroadcastApi(client).listPage(
      page: 2,
      limit: 25,
      from: DateTime(2026, 7, 1),
      to: DateTime(2026, 7, 10),
      search: ' July update ',
      template: 'july_offer',
      status: 'completed',
    );

    expect(requestedPath, '/v1/whatsapp/broadcasts');
    expect(requestedQuery, {
      'page': 2,
      'limit': 25,
      'from': '2026-07-01',
      'to': '2026-07-10',
      'q': 'July update',
      'template': 'july_offer',
      'status': 'completed',
    });
    expect(page.page, 2);
    expect(page.total, 52);
    expect(page.hasMore, isTrue);
    expect(page.items.single.deliveredCount, 82);
    expect(page.items.single.readCount, 61);
    expect(page.items.single.unknownCount, 18);
  });

  test('campaign history rejects a response without an exact total', () async {
    final client = ApiClient(AppState());
    client.dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) => handler.resolve(
          Response<Map<String, dynamic>>(
            requestOptions: options,
            statusCode: 200,
            data: {'jobs': const [], 'page': 1, 'limit': 50},
          ),
        ),
      ),
    );

    await expectLater(
      WhatsAppBroadcastApi(client).listPage(limit: 50),
      throwsA(isA<StateError>()),
    );
  });

  test(
    'campaign Template filter options use the complete tenant catalogue',
    () async {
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
                data: {
                  'templates': [
                    {'value': 'july_offer', 'label': 'july_offer', 'count': 52},
                    {
                      'value': 'deleted_snapshot',
                      'label': 'deleted_snapshot',
                      'count': 3,
                    },
                  ],
                },
              ),
            );
          },
        ),
      );

      final options = await WhatsAppBroadcastApi(client).filterOptions();

      expect(requestedPath, '/v1/whatsapp/broadcasts/filter-options');
      expect(options.map((option) => option.value), [
        'july_offer',
        'deleted_snapshot',
      ]);
      expect(options.last.count, 3);
    },
  );

  test('campaign CSV export sends the same search and filter scope', () async {
    final client = ApiClient(AppState());
    String? requestedPath;
    Map<String, dynamic>? requestedQuery;
    client.dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          requestedPath = options.path;
          requestedQuery = Map<String, dynamic>.from(options.queryParameters);
          handler.resolve(
            Response<List<int>>(
              requestOptions: options,
              statusCode: 200,
              data: const [99, 115, 118],
            ),
          );
        },
      ),
    );

    final bytes = await WhatsAppBroadcastApi(client).exportCsv(
      from: DateTime(2026, 7, 1),
      to: DateTime(2026, 7, 13),
      search: ' July update ',
      template: 'july_offer',
      status: 'completed',
    );

    expect(requestedPath, '/v1/whatsapp/broadcasts/export');
    expect(requestedQuery, {
      'from': '2026-07-01',
      'to': '2026-07-13',
      'q': 'July update',
      'template': 'july_offer',
      'status': 'completed',
    });
    expect(bytes, [99, 115, 118]);
  });

  test('recipient report sends filters and parses durable outcomes', () async {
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
              data: {
                'recipients': [
                  {
                    'id': 'recipient-1',
                    'customer_id': 'customer-1',
                    'name': 'Asha Shah',
                    'phone': '+919900000001',
                    'status': 'sent',
                    'delivery_status': 'read',
                    'sent_at': '2026-07-10T10:00:00Z',
                    'delivered_at': '2026-07-10T10:01:00Z',
                    'read_at': '2026-07-10T10:02:00Z',
                  },
                ],
                'page': 1,
                'limit': 50,
                'total': 1,
              },
            ),
          );
        },
      ),
    );

    final page = await WhatsAppBroadcastApi(
      client,
    ).recipients('job-1', status: 'read', search: ' Asha ');

    expect(requestedPath, '/v1/whatsapp/broadcasts/job-1/recipients');
    expect(requestedQuery, {
      'page': 1,
      'limit': 50,
      'status': 'read',
      'search': 'Asha',
    });
    expect(page.total, 1);
    expect(page.items.single.displayName, 'Asha Shah');
    expect(page.items.single.deliveryStatus, 'read');
    expect(page.items.single.readAt, isNotNull);
  });
}
