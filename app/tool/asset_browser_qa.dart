import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:anvatrix_crm/core/asset_tour.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/asset_management.dart';
import 'package:anvatrix_crm/models/managed_user.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/asset_management_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/asset_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/user_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

/// Browser-only QA entry point for the Asset surface.
///
/// Run with `flutter run -d web-server -t tool/asset_browser_qa.dart`, then use
/// `?workspace=register|assignments|requests|types&theme=light|dark`. It keeps
/// browser verification deterministic without requiring a tenant or API writes.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final uri = Uri.base;
  final workspace = uri.queryParameters['workspace'] ?? 'register';
  final themeMode = uri.queryParameters['theme'] == 'dark'
      ? ThemeMode.dark
      : ThemeMode.light;
  final preferences = await SharedPreferences.getInstance();
  await preferences.setBool(AssetTour.keyFor('asset-browser-qa'), true);
  final themeController = ThemeController.initial();
  await themeController.setMode(themeMode);
  runApp(
    _AssetBrowserQaApp(
      workspace: workspace,
      themeMode: themeMode,
      themeController: themeController,
    ),
  );
}

class _AssetBrowserQaApp extends StatefulWidget {
  const _AssetBrowserQaApp({
    required this.workspace,
    required this.themeMode,
    required this.themeController,
  });

  final String workspace;
  final ThemeMode themeMode;
  final ThemeController themeController;

  @override
  State<_AssetBrowserQaApp> createState() => _AssetBrowserQaAppState();
}

class _AssetBrowserQaAppState extends State<_AssetBrowserQaApp> {
  late final AppState _state;
  late final NotificationApi _notificationApi;
  late final NotificationsController _notifications;

  @override
  void initState() {
    super.initState();
    _state = AppState()
      ..setSession(
        user: const AppUser(
          id: 'asset-browser-qa',
          tenantId: 'tenant-browser-qa',
          role: 'admin',
          name: 'Asset QA Admin',
          isCrmUser: true,
        ),
        accessToken: 'qa-access-token',
        refreshToken: 'qa-refresh-token',
      );
    _notificationApi = NotificationApi(_QaClient());
    _notifications = _QaNotificationsController(_notificationApi, _state);
  }

  @override
  void dispose() {
    _notifications.dispose();
    _state.dispose();
    widget.themeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: _state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<NotificationApi>.value(value: _notificationApi),
      ChangeNotifierProvider<NotificationsController>.value(
        value: _notifications,
      ),
      ChangeNotifierProvider<ThemeController>.value(
        value: widget.themeController,
      ),
      Provider<AssetApi>(create: (_) => _QaAssetApi()),
      Provider<UserApi>(create: (_) => _QaUserApi()),
    ],
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: widget.themeMode,
      home: AssetManagementPage(workspace: widget.workspace),
    ),
  );
}

class _QaClient extends ApiClient {
  _QaClient() : super(AppState());
}

class _QaNotificationsController extends NotificationsController {
  _QaNotificationsController(super.api, super.state);

  @override
  void start() {}

  @override
  Future<void> refreshUnread() async {}
}

class _QaAssetApi extends AssetApi {
  _QaAssetApi() : super(_QaClient());

  @override
  Future<AssetMetrics> metrics({
    bool ownOnly = false,
    String? employeeId,
  }) async => const AssetMetrics(
    availableUnits: 18,
    activeAssignments: 7,
    pendingAcknowledgements: 2,
    openRequests: 3,
  );

  @override
  Future<AssetPage<AssetType>> listTypes({
    String? search,
    bool? active,
    String? trackingMode,
    String? returnPolicy,
    int page = 1,
    int limit = 50,
  }) async => AssetPage<AssetType>(
    data: _types,
    page: page,
    limit: limit,
    total: _types.length,
  );

  @override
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
    dynamic cancelToken,
  }) async {
    final query = search?.trim().toLowerCase() ?? '';
    final filtered = _records.where((record) {
      if (availableOnly && !record.isAvailable) return false;
      if (query.isEmpty) return true;
      return record.assetCode.toLowerCase().contains(query) ||
          record.assetTypeName.toLowerCase().contains(query) ||
          (record.branchName ?? '').toLowerCase().contains(query);
    }).toList();
    final start = (page - 1) * limit;
    return AssetPage<AssetRecord>(
      data: start >= filtered.length
          ? const []
          : filtered.skip(start).take(limit).toList(),
      page: page,
      limit: limit,
      total: filtered.length,
    );
  }

  @override
  Future<AssetSchemaVersion> getTypeSchema(
    String id, {
    String mode = 'published',
  }) async => AssetSchemaVersion(
    id: 'schema-$id-v1',
    assetTypeId: id,
    revision: 1,
    status: 'published',
  );

  @override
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
  }) async => AssetPage<AssetAssignment>(
    data: _assignments,
    page: page,
    limit: limit,
    total: _assignments.length,
  );

  @override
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
  }) async => AssetPage<AssetRequest>(
    data: _requests,
    page: page,
    limit: limit,
    total: _requests.length,
  );

  @override
  Future<AssetFilterCatalog> assetFilterOptions() async => _registerFilters;

  @override
  Future<AssetFilterCatalog> assignmentFilterOptions() async =>
      _assignmentFilters;

  @override
  Future<AssetFilterCatalog> requestFilterOptions() async => _requestFilters;
}

class _QaUserApi extends UserApi {
  _QaUserApi() : super(_QaClient());

  @override
  Future<UserPage> list({
    String? branchId,
    String? departmentId,
    String? designationId,
    String? shiftId,
    String? role,
    String? search,
    String? empCode,
    String? name,
    String? email,
    String? mobile,
    String? status,
    bool? active,
    bool excludeOwner = false,
    bool unassigned = false,
    String? payrollGroupId,
    int page = 1,
    int limit = 200,
    dynamic cancelToken,
  }) async {
    final query = search?.trim().toLowerCase() ?? '';
    final filtered = _employees.where((employee) {
      if (active == true && !employee.isActive) return false;
      if (query.isEmpty) return true;
      return employee.name.toLowerCase().contains(query) ||
          (employee.empCode ?? '').toLowerCase().contains(query) ||
          (employee.email ?? '').toLowerCase().contains(query) ||
          (employee.mobile ?? '').toLowerCase().contains(query);
    }).toList();
    final start = (page - 1) * limit;
    return UserPage(
      items: start >= filtered.length
          ? const []
          : filtered.skip(start).take(limit).toList(),
      page: page,
      limit: limit,
      total: filtered.length,
    );
  }
}

final _types = <AssetType>[
  AssetType(
    id: 'type-laptop',
    name: 'Laptop',
    code: 'LAPTOP',
    codePrefix: 'LAP',
    trackingMode: AssetTrackingMode.serialized,
    returnPolicy: AssetReturnPolicy.required,
    currentPublishedVersionId: 'schema-laptop-v2',
    currentPublishedRevision: 2,
    assetCount: 12,
    availableQuantity: 5,
    updatedAt: DateTime(2026, 7, 12, 10, 30),
  ),
  AssetType(
    id: 'type-uniform',
    name: 'Uniform / PPE',
    code: 'UNIFORM',
    codePrefix: 'UNI',
    trackingMode: AssetTrackingMode.quantity,
    returnPolicy: AssetReturnPolicy.optional,
    currentPublishedVersionId: 'schema-uniform-v1',
    currentPublishedRevision: 1,
    assetCount: 30,
    availableQuantity: 13,
    updatedAt: DateTime(2026, 7, 11, 9),
  ),
  AssetType(
    id: 'type-card',
    name: 'Retired access card',
    code: 'ACCESS_CARD_OLD',
    trackingMode: AssetTrackingMode.serialized,
    returnPolicy: AssetReturnPolicy.required,
    isActive: false,
    assetCount: 8,
    availableQuantity: 0,
    updatedAt: DateTime(2026, 7, 10, 16, 45),
  ),
];

const _employees = <ManagedUser>[
  ManagedUser(
    id: 'employee-1',
    name: 'Aarav Sharma',
    empCode: 'EMP-1042',
    email: 'aarav@example.test',
    mobile: '9000001042',
    branchName: 'Head Office',
  ),
  ManagedUser(
    id: 'employee-2',
    name: 'Meera Patel',
    empCode: 'EMP-1088',
    email: 'meera@example.test',
    mobile: '9000001088',
    branchName: 'Plant 1',
  ),
  ManagedUser(
    id: 'employee-3',
    name: 'Rohan Verma',
    empCode: 'EMP-1019',
    email: 'rohan@example.test',
    mobile: '9000001019',
    branchName: 'Plant 1',
  ),
];

final _records = <AssetRecord>[
  AssetRecord(
    id: 'asset-laptop-1',
    assetCode: 'LAP-001',
    assetTypeId: 'type-laptop',
    assetTypeName: 'Laptop',
    trackingMode: AssetTrackingMode.serialized,
    branchId: 'branch-ho',
    branchName: 'Head Office',
    schemaVersionId: 'schema-laptop-v2',
    operationalStatus: 'available',
    revision: 4,
    onHandQuantity: 1,
    assignedQuantity: 0,
    availableQuantity: 1,
    updatedAt: DateTime(2026, 7, 13, 10, 15),
  ),
  AssetRecord(
    id: 'asset-laptop-2',
    assetCode: 'LAP-002',
    assetTypeId: 'type-laptop',
    assetTypeName: 'Laptop',
    trackingMode: AssetTrackingMode.serialized,
    branchId: 'branch-ho',
    branchName: 'Head Office',
    schemaVersionId: 'schema-laptop-v2',
    operationalStatus: 'assigned',
    revision: 6,
    onHandQuantity: 0,
    assignedQuantity: 1,
    availableQuantity: 0,
    updatedAt: DateTime(2026, 7, 12, 15, 40),
  ),
  AssetRecord(
    id: 'asset-uniform-1',
    assetCode: 'UNI-SHIRT-BLUE-M',
    assetTypeId: 'type-uniform',
    assetTypeName: 'Uniform / PPE',
    trackingMode: AssetTrackingMode.quantity,
    branchId: 'branch-plant',
    branchName: 'Plant 1',
    schemaVersionId: 'schema-uniform-v1',
    operationalStatus: 'available',
    revision: 3,
    onHandQuantity: 20,
    assignedQuantity: 7,
    availableQuantity: 13,
    updatedAt: DateTime(2026, 7, 11, 9, 20),
  ),
];

final _assignments = <AssetAssignment>[
  AssetAssignment(
    id: 'assignment-1',
    assetId: 'asset-laptop-2',
    assetCode: 'LAP-002',
    assetTypeId: 'type-laptop',
    assetTypeName: 'Laptop',
    employeeId: 'employee-1',
    employeeName: 'Aarav Sharma',
    employeeCode: 'EMP-1042',
    branchName: 'Head Office',
    status: 'active',
    acknowledgementState: 'acknowledged',
    issueDate: DateTime(2026, 7, 1),
    expectedReturnDate: DateTime(2027, 7, 1),
    revision: 2,
    assetRevision: 6,
  ),
  AssetAssignment(
    id: 'assignment-2',
    assetId: 'asset-uniform-1',
    assetCode: 'UNI-SHIRT-BLUE-M',
    assetTypeId: 'type-uniform',
    assetTypeName: 'Uniform / PPE',
    employeeId: 'employee-2',
    employeeName: 'Meera Patel',
    employeeCode: 'EMP-1088',
    branchName: 'Plant 1',
    status: 'pending_acknowledgement',
    acknowledgementState: 'pending',
    quantity: 2,
    returnPolicy: AssetReturnPolicy.optional,
    issueDate: DateTime(2026, 7, 10),
    revision: 1,
    assetRevision: 3,
  ),
];

final _requests = <AssetRequest>[
  AssetRequest(
    id: 'request-1',
    requestType: 'replacement',
    status: 'pending',
    employeeId: 'employee-1',
    employeeName: 'Aarav Sharma',
    employeeCode: 'EMP-1042',
    branchName: 'Head Office',
    assignmentId: 'assignment-1',
    assetId: 'asset-laptop-2',
    assetCode: 'LAP-002',
    assetTypeId: 'type-laptop',
    assetTypeName: 'Laptop',
    createdAt: DateTime(2026, 7, 13, 9, 5),
    revision: 1,
  ),
  AssetRequest(
    id: 'request-2',
    requestType: 'repair',
    status: 'approved',
    employeeId: 'employee-3',
    employeeName: 'Rohan Verma',
    employeeCode: 'EMP-1019',
    branchName: 'Plant 1',
    assetId: 'asset-laptop-3',
    assetCode: 'LAP-003',
    assetTypeId: 'type-laptop',
    assetTypeName: 'Laptop',
    createdAt: DateTime(2026, 7, 12, 14, 30),
    revision: 2,
  ),
];

const _registerFilters = AssetFilterCatalog(
  assetTypes: [
    AssetFilterOption(value: 'type-laptop', label: 'Laptop'),
    AssetFilterOption(value: 'type-uniform', label: 'Uniform / PPE'),
    AssetFilterOption(value: 'type-card', label: 'Retired access card'),
  ],
  branches: [
    AssetFilterOption(value: 'branch-ho', label: 'Head Office'),
    AssetFilterOption(value: 'branch-plant', label: 'Plant 1'),
  ],
  trackingModes: [
    AssetFilterOption(value: 'serialized', label: 'Serialized'),
    AssetFilterOption(value: 'quantity', label: 'Quantity'),
  ],
  operationalStatuses: [
    AssetFilterOption(value: 'available', label: 'Available'),
    AssetFilterOption(value: 'assigned', label: 'Assigned'),
    AssetFilterOption(value: 'return_pending', label: 'Return pending'),
    AssetFilterOption(value: 'in_repair', label: 'In repair'),
    AssetFilterOption(value: 'written_off', label: 'Written off'),
  ],
);

final _assignmentFilters = AssetFilterCatalog(
  assetTypes: _registerFilters.assetTypes,
  branches: _registerFilters.branches,
  statuses: [
    AssetFilterOption(
      value: 'pending_acknowledgement',
      label: 'Pending acknowledgement',
    ),
    AssetFilterOption(value: 'active', label: 'Active'),
    AssetFilterOption(value: 'return_pending', label: 'Return pending'),
    AssetFilterOption(
      value: 'replacement_pending',
      label: 'Replacement pending',
    ),
    AssetFilterOption(value: 'closed', label: 'Closed'),
  ],
);

final _requestFilters = AssetFilterCatalog(
  branches: _registerFilters.branches,
  requestTypes: [
    AssetFilterOption(value: 'return', label: 'Return'),
    AssetFilterOption(value: 'repair', label: 'Repair'),
    AssetFilterOption(value: 'incident', label: 'Incident'),
    AssetFilterOption(value: 'replacement', label: 'Replacement'),
  ],
  statuses: [
    AssetFilterOption(value: 'pending', label: 'Pending'),
    AssetFilterOption(value: 'approved', label: 'Approved'),
    AssetFilterOption(value: 'rejected', label: 'Rejected'),
    AssetFilterOption(value: 'fulfilled', label: 'Fulfilled'),
    AssetFilterOption(value: 'cancelled', label: 'Cancelled'),
  ],
);
