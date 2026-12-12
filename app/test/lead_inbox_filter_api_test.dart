import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/customer_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';

void main() {
  test(
    'Lead Inbox page request forwards every atomic filter before paging',
    () async {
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
                data: const {'data': [], 'page': 3, 'limit': 50, 'total': 0},
              ),
            );
          },
        ),
      );

      final result = await CustomerApi(client).listInbox(
        stage: 'opportunity',
        assignedTo: 'unassigned',
        search: '  Buyer  ',
        city: ' Jaipur ',
        createdFrom: DateTime(2026, 7, 1),
        createdTo: DateTime(2026, 7, 12),
        source: 'fb_lead_ads',
        sort: 'score',
        page: 3,
        limit: 50,
      );

      expect(requestedPath, '/v1/customers');
      expect(requestedQuery, {
        'stage': 'opportunity',
        'assigned_to': 'unassigned',
        'search': 'Buyer',
        'city': 'Jaipur',
        'created_from': '2026-07-01',
        'created_to': '2026-07-12',
        'inbox_source': 'fb_lead_ads',
        'sort': 'score',
        'page': 3,
        'limit': 50,
      });
      expect(result.page, 3);
      expect(result.limit, 50);
      expect(result.total, 0);
    },
  );

  test(
    'Lead Inbox filter catalog parses complete role-scoped options',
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
                data: const {
                  'sources': [
                    {'value': 'web_form', 'label': 'web_form'},
                  ],
                  'assignees': [
                    {'value': 'agent-1', 'label': 'Asha Agent'},
                  ],
                  'cities': [
                    {'value': 'Jaipur', 'label': 'Jaipur'},
                  ],
                  'has_unassigned': true,
                },
              ),
            );
          },
        ),
      );

      final options = await CustomerApi(client).fetchLeadInboxFilterOptions();

      expect(requestedPath, '/v1/customers/filter-options');
      expect(options.sources.single.value, 'web_form');
      expect(options.assignees.single.label, 'Asha Agent');
      expect(options.cities.single.value, 'Jaipur');
      expect(options.hasUnassigned, isTrue);
    },
  );
}
