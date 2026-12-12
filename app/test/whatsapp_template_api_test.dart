import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/models/whatsapp_template.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/whatsapp_template_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';

void main() {
  test(
    'sender catalogue uses the approved endpoint and parses minimal rows',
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
                data: {
                  'templates': [
                    {
                      'id': 'tpl-1',
                      'name': 'order_ready',
                      'language': 'en',
                      'category': 'UTILITY',
                      'body': 'Hi {{1}}, your order is ready.',
                      'status': 'approved',
                      'variable_map': {'1': 'name'},
                    },
                  ],
                },
              ),
            );
          },
        ),
      );

      final templates = await WhatsAppTemplateApi(
        client,
      ).listApprovedForSending();

      expect(requestedPath, '/v1/whatsapp/templates/approved');
      expect(requestedQuery, isEmpty);
      expect(templates, hasLength(1));
      expect(templates.single.status, WaTemplateStatus.approved);
      expect(templates.single.variableMap, {'1': 'name'});
      expect(templates.single.metaTemplateId, isNull);
    },
  );
}
