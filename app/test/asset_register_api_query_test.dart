import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/asset_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';

void main() {
  test(
    'Register list and export serialize identical fixed/custom predicates',
    () async {
      final client = ApiClient(AppState());
      final requests = <RequestOptions>[];
      client.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests.add(options);
            if (options.path.endsWith('/export.csv')) {
              handler.resolve(
                Response<Object>(
                  requestOptions: options,
                  statusCode: 200,
                  data: Uint8List.fromList(const [1, 2, 3]),
                ),
              );
              return;
            }
            handler.resolve(
              Response<Map<String, dynamic>>(
                requestOptions: options,
                statusCode: 200,
                data: const {
                  'data': [],
                  'page': 3,
                  'limit': 50,
                  'total': 0,
                  'custom_columns': [
                    {
                      'stable_field_id': 'field-serial',
                      'field_key': 'serial_number',
                      'label': 'Serial number',
                      'scope': 'asset_details',
                      'field_type': 'short_text',
                      'show_in_list': true,
                      'is_filterable': true,
                    },
                  ],
                },
              ),
            );
          },
        ),
      );
      final api = AssetApi(client);
      final fieldFilters = <String, Object?>{
        'field-serial': {'operator': 'contains', 'value': 'SN-'},
        'field-warranty': 'yes',
      };

      final page = await api.listAssets(
        search: '  laptop  ',
        assetTypeId: 'type-laptop',
        branchId: 'branch-1',
        trackingMode: 'serialized',
        status: 'written_off',
        updatedFrom: '2026-07-01',
        updatedTo: '2026-07-13',
        fieldFilters: fieldFilters,
        sortFieldId: 'field-serial',
        sortDirection: 'desc',
        page: 3,
        limit: 50,
      );
      final bytes = await api.exportAssetsCsv(
        search: '  laptop  ',
        assetTypeId: 'type-laptop',
        branchId: 'branch-1',
        trackingMode: 'serialized',
        status: 'written_off',
        updatedFrom: '2026-07-01',
        updatedTo: '2026-07-13',
        fieldFilters: fieldFilters,
        sortFieldId: 'field-serial',
        sortDirection: 'desc',
      );

      expect(requests, hasLength(2));
      expect(requests[0].path, '/v1/assets');
      expect(requests[1].path, '/v1/assets/export.csv');

      final expectedPredicates = {
        'q': 'laptop',
        'asset_type_id': 'type-laptop',
        'branch_id': 'branch-1',
        'tracking_mode': 'serialized',
        'operational_status': 'written_off',
        'updated_from': '2026-07-01',
        'updated_to': '2026-07-13',
        'sort_field_id': 'field-serial',
        'sort_direction': 'desc',
      };
      for (final request in requests) {
        for (final entry in expectedPredicates.entries) {
          expect(
            request.queryParameters[entry.key],
            entry.value,
            reason: '${request.path}: ${entry.key}',
          );
        }
        expect(jsonDecode(request.queryParameters['field_filters'] as String), [
          {'field_id': 'field-serial', 'operator': 'contains', 'value': 'SN-'},
          {'field_id': 'field-warranty', 'operator': 'equals', 'value': 'yes'},
        ]);
        expect(request.queryParameters['limit'], 50);
      }
      expect(requests[0].queryParameters['page'], 3);
      expect(requests[1].queryParameters['page'], 1);

      expect(page.customColumns.single.id, 'field-serial');
      expect(page.customColumns.single.showInList, isTrue);
      expect(page.customColumns.single.filterable, isTrue);
      expect(bytes, Uint8List.fromList(const [1, 2, 3]));
    },
  );

  test(
    'Assignment, request and type filters serialize exact predicates',
    () async {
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
                data: const {'data': [], 'page': 1, 'limit': 50, 'total': 0},
              ),
            );
          },
        ),
      );
      final api = AssetApi(client);

      await api.listAssignments(
        search: '  EMP001 laptop  ',
        assetTypeId: 'type-laptop',
        branchId: 'branch-1',
        issueFrom: '2026-06-01',
        issueTo: '2026-06-30',
        status: 'pending_acknowledgement',
        page: 2,
        limit: 50,
      );
      await api.listRequests(
        search: '  EMP001 LAP-001  ',
        requestType: 'replacement',
        branchId: 'branch-1',
        requestedFrom: '2026-07-01',
        requestedTo: '2026-07-13',
        status: 'approved',
        page: 3,
        limit: 50,
      );
      await api.listTypes(
        search: ' uniform ',
        trackingMode: 'quantity',
        returnPolicy: 'non_returnable',
        active: false,
        page: 4,
        limit: 50,
      );

      expect(requests, hasLength(3));
      expect(requests[0].path, '/v1/asset-assignments');
      expect(requests[0].queryParameters, containsPair('q', 'EMP001 laptop'));
      expect(
        requests[0].queryParameters,
        containsPair('asset_type_id', 'type-laptop'),
      );
      expect(
        requests[0].queryParameters,
        containsPair('branch_id', 'branch-1'),
      );
      expect(
        requests[0].queryParameters,
        containsPair('issue_from', '2026-06-01'),
      );
      expect(
        requests[0].queryParameters,
        containsPair('issue_to', '2026-06-30'),
      );
      expect(
        requests[0].queryParameters,
        containsPair('status', 'pending_acknowledgement'),
      );
      expect(requests[0].queryParameters, containsPair('page', 2));
      expect(requests[0].queryParameters, containsPair('limit', 50));

      expect(requests[1].path, '/v1/asset-requests');
      expect(requests[1].queryParameters, containsPair('q', 'EMP001 LAP-001'));
      expect(
        requests[1].queryParameters,
        containsPair('request_type', 'replacement'),
      );
      expect(
        requests[1].queryParameters,
        containsPair('branch_id', 'branch-1'),
      );
      expect(
        requests[1].queryParameters,
        containsPair('requested_from', '2026-07-01'),
      );
      expect(
        requests[1].queryParameters,
        containsPair('requested_to', '2026-07-13'),
      );
      expect(requests[1].queryParameters, containsPair('status', 'approved'));
      expect(requests[1].queryParameters, containsPair('page', 3));

      expect(requests[2].path, '/v1/asset-types');
      expect(requests[2].queryParameters, containsPair('search', 'uniform'));
      expect(
        requests[2].queryParameters,
        containsPair('tracking_mode', 'quantity'),
      );
      expect(
        requests[2].queryParameters,
        containsPair('return_policy', 'non_returnable'),
      );
      expect(requests[2].queryParameters, containsPair('active', false));
      expect(requests[2].queryParameters, containsPair('page', 4));
    },
  );

  test('Asset filter catalogues use dedicated complete endpoints', () async {
    final client = ApiClient(AppState());
    final paths = <String>[];
    client.dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          paths.add(options.path);
          handler.resolve(
            Response<Map<String, dynamic>>(
              requestOptions: options,
              statusCode: 200,
              data: switch (options.path) {
                '/v1/assets/filter-options' => const {
                  'asset_types': [
                    {'id': 'type-1', 'name': 'Laptop'},
                  ],
                  'branches': [
                    {'id': 'branch-1', 'name': 'Head Office'},
                  ],
                  'tracking_modes': [
                    {'value': 'serialized', 'label': 'Serialized'},
                  ],
                  'operational_statuses': [
                    {'value': 'written_off', 'label': 'Written off'},
                  ],
                },
                '/v1/asset-assignments/filter-options' => const {
                  'asset_types': [
                    {'id': 'type-1', 'name': 'Laptop'},
                  ],
                  'branches': [
                    {'id': 'branch-1', 'name': 'Head Office'},
                  ],
                  'statuses': [
                    {'value': 'active', 'label': 'Active'},
                  ],
                },
                _ => const {
                  'branches': [
                    {'id': 'branch-1', 'name': 'Head Office'},
                  ],
                  'request_types': [
                    {'value': 'repair', 'label': 'Repair'},
                  ],
                  'statuses': [
                    {'value': 'pending', 'label': 'Pending'},
                  ],
                },
              },
            ),
          );
        },
      ),
    );
    final api = AssetApi(client);

    final register = await api.assetFilterOptions();
    final assignments = await api.assignmentFilterOptions();
    final request = await api.requestFilterOptions();

    expect(paths, [
      '/v1/assets/filter-options',
      '/v1/asset-assignments/filter-options',
      '/v1/asset-requests/filter-options',
    ]);
    expect(register.assetTypes.single.value, 'type-1');
    expect(register.branches.single.label, 'Head Office');
    expect(register.operationalStatuses.single.value, 'written_off');
    expect(assignments.statuses.single.value, 'active');
    expect(request.requestTypes.single.value, 'repair');
    expect(request.statuses.single.value, 'pending');
  });
}
