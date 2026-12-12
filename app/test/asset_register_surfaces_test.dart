import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:anvatrix_crm/core/asset_tour.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/asset_management.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/asset_management_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/asset_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_button.dart';
import 'package:anvatrix_crm/widgets/app_paged_data_table.dart';
import 'package:anvatrix_crm/widgets/asset_label_sheet.dart';
import 'package:anvatrix_crm/widgets/asset_ui.dart';
import 'package:anvatrix_crm/widgets/filter_bar.dart';
import 'package:anvatrix_crm/widgets/filter_toolbar.dart';
import 'package:anvatrix_crm/widgets/app_table_header_filter.dart';

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeNotificationsController extends NotificationsController {
  _FakeNotificationsController(super.api, super.state);

  @override
  void start() {}

  @override
  Future<void> refreshUnread() async {}
}

class _AssetListCall {
  const _AssetListCall({
    required this.search,
    required this.assetTypeId,
    required this.branchId,
    required this.trackingMode,
    required this.status,
    required this.updatedFrom,
    required this.updatedTo,
    required this.fieldFilters,
    required this.sortFieldId,
    required this.sortDirection,
    required this.page,
    required this.limit,
  });

  final String? search;
  final String? assetTypeId;
  final String? branchId;
  final String? trackingMode;
  final String? status;
  final String? updatedFrom;
  final String? updatedTo;
  final Map<String, Object?> fieldFilters;
  final String? sortFieldId;
  final String? sortDirection;
  final int page;
  final int limit;
}

class _FakeAssetApi extends AssetApi {
  _FakeAssetApi() : super(_DummyClient());

  final List<AssetType> types = const [_publishedLaptop, _draftUniform];
  final List<AssetRecord> records = const [_laptopRecord];
  final List<AssetFieldDefinition> customColumns = const [_serialNumberField];
  final List<_AssetListCall> listCalls = [];

  @override
  Future<AssetMetrics> metrics({
    bool ownOnly = false,
    String? employeeId,
  }) async => const AssetMetrics(
    availableUnits: 1,
    activeAssignments: 2,
    pendingAcknowledgements: 3,
    openRequests: 4,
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
    data: types,
    page: page,
    limit: limit,
    total: types.length,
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
    listCalls.add(
      _AssetListCall(
        search: search,
        assetTypeId: assetTypeId,
        branchId: branchId,
        trackingMode: trackingMode,
        status: status,
        updatedFrom: updatedFrom,
        updatedTo: updatedTo,
        fieldFilters: Map<String, Object?>.from(fieldFilters),
        sortFieldId: sortFieldId ?? sort,
        sortDirection: sortDirection ?? direction,
        page: page,
        limit: limit,
      ),
    );
    return AssetPage<AssetRecord>(
      data: records,
      page: page,
      limit: limit,
      total: records.length,
      customColumns: assetTypeId == null ? const [] : customColumns,
    );
  }

  @override
  Future<AssetFilterCatalog> assetFilterOptions() async =>
      _registerFilterCatalog;

  @override
  Future<AssetFilterCatalog> assignmentFilterOptions() async =>
      _assignmentFilterCatalog;

  @override
  Future<AssetFilterCatalog> requestFilterOptions() async =>
      _requestFilterCatalog;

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
    data: const [],
    page: page,
    limit: limit,
    total: 0,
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
    data: const [],
    page: page,
    limit: limit,
    total: 0,
  );
}

const _registerFilterCatalog = AssetFilterCatalog(
  assetTypes: [
    AssetFilterOption(value: 'type-laptop', label: 'Laptop'),
    AssetFilterOption(value: 'type-uniform', label: 'Uniform'),
  ],
  branches: [AssetFilterOption(value: 'branch-1', label: 'Head Office')],
  trackingModes: [
    AssetFilterOption(value: 'serialized', label: 'Serialized'),
    AssetFilterOption(value: 'quantity', label: 'Quantity'),
  ],
  operationalStatuses: [
    AssetFilterOption(value: 'available', label: 'Available'),
    AssetFilterOption(value: 'assigned', label: 'Assigned'),
    AssetFilterOption(value: 'written_off', label: 'Written off'),
  ],
);

const _assignmentFilterCatalog = AssetFilterCatalog(
  assetTypes: [
    AssetFilterOption(value: 'type-laptop', label: 'Laptop'),
    AssetFilterOption(value: 'type-uniform', label: 'Uniform'),
  ],
  branches: [AssetFilterOption(value: 'branch-1', label: 'Head Office')],
  statuses: [
    AssetFilterOption(
      value: 'pending_acknowledgement',
      label: 'Pending acknowledgement',
    ),
    AssetFilterOption(value: 'active', label: 'Active'),
  ],
);

const _requestFilterCatalog = AssetFilterCatalog(
  branches: [AssetFilterOption(value: 'branch-1', label: 'Head Office')],
  requestTypes: [
    AssetFilterOption(value: 'return', label: 'Return'),
    AssetFilterOption(value: 'repair', label: 'Repair'),
    AssetFilterOption(value: 'incident', label: 'Incident'),
    AssetFilterOption(value: 'replacement', label: 'Replacement'),
  ],
  statuses: [
    AssetFilterOption(value: 'pending', label: 'Pending'),
    AssetFilterOption(value: 'fulfilled', label: 'Fulfilled'),
  ],
);

const _publishedLaptop = AssetType(
  id: 'type-laptop',
  name: 'Laptop',
  code: 'LAPTOP',
  trackingMode: AssetTrackingMode.serialized,
  returnPolicy: AssetReturnPolicy.required,
  currentPublishedVersionId: 'schema-laptop-1',
);

const _draftUniform = AssetType(
  id: 'type-uniform',
  name: 'Uniform',
  code: 'UNIFORM',
  trackingMode: AssetTrackingMode.quantity,
  returnPolicy: AssetReturnPolicy.optional,
);

const _serialNumberField = AssetFieldDefinition(
  id: 'field-serial',
  key: 'serial_number',
  label: 'Serial number',
  scope: AssetFieldScope.assetDetails,
  type: AssetFieldType.shortText,
  showInList: true,
  filterable: true,
  searchable: true,
);

const _laptopRecord = AssetRecord(
  id: 'asset-1',
  assetCode: 'LAP-001',
  assetTypeId: 'type-laptop',
  assetTypeName: 'Laptop',
  trackingMode: AssetTrackingMode.serialized,
  branchId: 'branch-1',
  branchName: 'Head Office',
  schemaVersionId: 'schema-laptop-1',
  operationalStatus: 'available',
  revision: 3,
  onHandQuantity: 1,
  assignedQuantity: 0,
  availableQuantity: 1,
  fieldValues: {'field-serial': 'SN-001'},
);

AppState _stateFor(String role) {
  final state = AppState();
  state.setSession(
    user: AppUser(
      id: 'me',
      tenantId: 'tenant-1',
      branchId: role == 'manager' ? 'branch-1' : null,
      role: role,
      name: 'Asset Tester',
      isCrmUser: true,
    ),
    accessToken: 'access-token',
    refreshToken: 'refresh-token',
  );
  return state;
}

Widget _pageHost({
  required String role,
  required AssetApi api,
  ThemeMode themeMode = ThemeMode.light,
  String? workspace,
}) {
  final state = _stateFor(role);
  final notificationApi = NotificationApi(_DummyClient());
  final notifications = _FakeNotificationsController(notificationApi, state);
  addTearDown(notifications.dispose);

  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<NotificationApi>.value(value: notificationApi),
      ChangeNotifierProvider<NotificationsController>.value(
        value: notifications,
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
      Provider<AssetApi>.value(value: api),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: themeMode,
      home: AssetManagementPage(workspace: workspace),
    ),
  );
}

void _useViewport(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

Future<void> _finishInitialLoad(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pump();
}

Future<void> _selectAssetType(WidgetTester tester, String label) async {
  final trigger = find.byTooltip('Asset type filter');
  expect(trigger, findsOneWidget);
  await tester.tap(trigger);
  await tester.pump();

  expect(find.text(label), findsWidgets);
  // The searchable table-header menu is an overlay and may intentionally
  // extend over a horizontally scrollable table. Exercise its keyboard path,
  // which is also the accessibility-safe selection contract. Both transitions
  // used below move one option forward (All -> Laptop, then Laptop -> Uniform).
  await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pump();
}

AppButton _button(WidgetTester tester, String label) =>
    tester.widget<AppButton>(
      find.byWidgetPredicate(
        (widget) => widget is AppButton && widget.label == label,
      ),
    );

Future<void> _disposePage(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
}

Future<void> _switchWorkspace(WidgetTester tester, String label) async {
  final target = find.descendant(
    of: find.byType(AssetWorkspaceSwitcher),
    matching: find.text(label),
  );
  expect(target, findsOneWidget);
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pump();
}

List<String> _fabFilterLabels(WidgetTester tester) => tester
    .widget<FilterFab>(find.byType(FilterFab))
    .filters
    .map((filter) => filter.label)
    .toList();

List<String> _headerFilterLabels(WidgetTester tester) => tester
    .widgetList<AppTableHeaderFilter>(find.byType(AppTableHeaderFilter))
    .map((filter) => filter.filter.label)
    .toList();

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({AssetTour.keyFor('me'): true});
  });

  testWidgets('320px Register uses cards, one FilterFab, and has no overflow', (
    tester,
  ) async {
    _useViewport(tester, const Size(320, 800));
    final api = _FakeAssetApi();

    await tester.pumpWidget(_pageHost(role: 'admin', api: api));
    await _finishInitialLoad(tester);

    expect(find.byType(AssetRecordCard), findsOneWidget);
    expect(find.byType(AppPagedDataTable<AssetRecord>), findsNothing);
    expect(find.byType(FilterFab), findsOneWidget);
    expect(find.text('LAP-001'), findsOneWidget);
    expect(api.listCalls.last.limit, 50);
    expect(tester.takeException(), isNull);

    await _disposePage(tester);
  });

  testWidgets('320px all workspaces expose one FAB with exact filter parity', (
    tester,
  ) async {
    _useViewport(tester, const Size(320, 900));
    final api = _FakeAssetApi();

    await tester.pumpWidget(_pageHost(role: 'admin', api: api));
    await _finishInitialLoad(tester);

    expect(find.byType(FilterFab), findsOneWidget);
    expect(_fabFilterLabels(tester), [
      'Asset type',
      'Branch',
      'Tracking mode',
      'Operational status',
      'Updated on',
    ]);
    final registerFab = tester.widget<FilterFab>(find.byType(FilterFab));
    final operationalStatus = registerFab.filters.singleWhere(
      (filter) => filter.label == 'Operational status',
    );
    expect(
      operationalStatus.options.map((option) => option.value),
      containsAll(<String?>['assigned', 'written_off']),
    );

    await _switchWorkspace(tester, 'Assignments');
    expect(find.byType(FilterFab), findsOneWidget);
    expect(_fabFilterLabels(tester), [
      'Asset type',
      'Branch',
      'Issue date',
      'Status',
    ]);

    await _switchWorkspace(tester, 'Requests');
    expect(find.byType(FilterFab), findsOneWidget);
    expect(_fabFilterLabels(tester), [
      'Request type',
      'Branch',
      'Requested on',
      'Status',
    ]);

    await _switchWorkspace(tester, 'Types & Fields');
    expect(find.byType(FilterFab), findsOneWidget);
    expect(_fabFilterLabels(tester), [
      'Tracking mode',
      'Return policy',
      'Active / retired',
    ]);
    expect(tester.takeException(), isNull);

    await _disposePage(tester);
  });

  testWidgets(
    '1024px Register renders atomic table columns and selected-type custom data',
    (tester) async {
      _useViewport(tester, const Size(1024, 1100));
      final api = _FakeAssetApi();

      await tester.pumpWidget(_pageHost(role: 'admin', api: api));
      await _finishInitialLoad(tester);

      expect(find.byType(AppPagedDataTable<AssetRecord>), findsOneWidget);
      expect(find.byType(FilterFab), findsNothing);
      expect(_headerFilterLabels(tester), [
        'Asset type',
        'Branch',
        'Tracking mode',
        'Operational status',
        'Updated on',
      ]);
      for (final heading in const [
        'ASSET CODE',
        'ASSET TYPE',
        'BRANCH',
        'TRACKING MODE',
        'ON-HAND',
        'ASSIGNED QTY',
        'AVAILABILITY',
        'OPERATIONAL STATUS',
        'UPDATED ON',
        'ACTION',
      ]) {
        expect(find.text(heading), findsOneWidget, reason: heading);
      }

      await _selectAssetType(tester, 'Laptop');

      expect(api.listCalls.last.assetTypeId, 'type-laptop');
      expect(api.listCalls.last.page, 1);
      expect(api.listCalls.last.limit, 50);
      expect(find.text('SERIAL NUMBER'), findsOneWidget);
      expect(find.text('SN-001'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await _disposePage(tester);
    },
  );

  testWidgets('1024px workspace headers and type controls match compact FABs', (
    tester,
  ) async {
    _useViewport(tester, const Size(1024, 1100));
    final api = _FakeAssetApi();

    await tester.pumpWidget(_pageHost(role: 'admin', api: api));
    await _finishInitialLoad(tester);

    await _switchWorkspace(tester, 'Assignments');
    expect(find.byType(AppPagedDataTable<AssetAssignment>), findsOneWidget);
    expect(_headerFilterLabels(tester), [
      'Asset type',
      'Branch',
      'Issue date',
      'Status',
    ]);

    await _switchWorkspace(tester, 'Requests');
    expect(find.byType(AppPagedDataTable<AssetRequest>), findsOneWidget);
    expect(_headerFilterLabels(tester), [
      'Request type',
      'Branch',
      'Requested on',
      'Status',
    ]);

    await _switchWorkspace(tester, 'Types & Fields');
    expect(find.byType(AppTableHeaderFilter), findsNothing);
    final toolbar = tester.widget<FilterToolbar>(find.byType(FilterToolbar));
    expect(toolbar.filters.map((filter) => filter.label), [
      'Tracking mode',
      'Return policy',
      'Active / retired',
    ]);
    expect(find.byType(FilterFab), findsNothing);
    expect(tester.takeException(), isNull);

    await _disposePage(tester);
  });

  testWidgets(
    'admin actions follow publish state while manager remains read-only',
    (tester) async {
      _useViewport(tester, const Size(1200, 1100));
      final adminApi = _FakeAssetApi();

      await tester.pumpWidget(_pageHost(role: 'admin', api: adminApi));
      await _finishInitialLoad(tester);

      expect(_button(tester, 'Export').onPressed, isNotNull);
      expect(_button(tester, 'Print labels').onPressed, isNotNull);
      expect(_button(tester, 'Import history').onPressed, isNotNull);
      expect(_button(tester, 'Create asset').onPressed, isNotNull);
      expect(_button(tester, 'Import').onPressed, isNull);
      expect(find.text('Types & Fields'), findsOneWidget);

      await _selectAssetType(tester, 'Laptop');
      expect(_button(tester, 'Import').onPressed, isNotNull);
      expect(_button(tester, 'Columns & filters').onPressed, isNotNull);

      await _selectAssetType(tester, 'Uniform');
      expect(_button(tester, 'Import').onPressed, isNull);

      await _disposePage(tester);

      final managerApi = _FakeAssetApi();
      await tester.pumpWidget(_pageHost(role: 'manager', api: managerApi));
      await _finishInitialLoad(tester);

      for (final label in const [
        'Export',
        'Print labels',
        'Import',
        'Import history',
        'Create asset',
      ]) {
        expect(
          find.byWidgetPredicate(
            (widget) => widget is AppButton && widget.label == label,
          ),
          findsNothing,
          reason: label,
        );
      }
      expect(find.text('Types & Fields'), findsNothing);
      expect(tester.takeException(), isNull);

      await _disposePage(tester);
    },
  );

  testWidgets('label picker requests serialized records only', (tester) async {
    _useViewport(tester, const Size(760, 800));
    final api = _FakeAssetApi();

    await tester.pumpWidget(
      Provider<AssetApi>.value(
        value: api,
        child: MaterialApp(
          theme: buildLightTheme(),
          darkTheme: buildDarkTheme(),
          home: const AssetLabelSheet(),
        ),
      ),
    );
    await _finishInitialLoad(tester);

    expect(api.listCalls, isNotEmpty);
    expect(api.listCalls.last.trackingMode, 'serialized');
    expect(api.listCalls.last.limit, 50);
    expect(find.text('LAP-001'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets(
    'all required widths and themes keep every asset workspace overflow-safe',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const widths = <double>[320, 360, 390, 768, 1024, 1440];
      const workspaces = <AssetWorkspace>[
        AssetWorkspace.register,
        AssetWorkspace.assignments,
        AssetWorkspace.requests,
        AssetWorkspace.types,
      ];

      for (final themeMode in const [ThemeMode.light, ThemeMode.dark]) {
        for (final width in widths) {
          tester.view.physicalSize = Size(width, 1000);
          for (final workspace in workspaces) {
            await tester.pumpWidget(
              _pageHost(
                role: 'admin',
                api: _FakeAssetApi(),
                themeMode: themeMode,
                workspace: workspace.api,
              ),
            );
            await _finishInitialLoad(tester);
            final tableCount =
                find.byType(AppPagedDataTable<AssetRecord>).evaluate().length +
                find
                    .byType(AppPagedDataTable<AssetAssignment>)
                    .evaluate()
                    .length +
                find.byType(AppPagedDataTable<AssetRequest>).evaluate().length;

            if (width < 1024) {
              expect(find.byType(FilterFab), findsOneWidget);
              expect(tableCount, 0);
            } else {
              expect(find.byType(FilterFab), findsNothing);
              if (workspace != AssetWorkspace.types) {
                expect(tableCount, 1);
              }
            }
            expect(
              tester.takeException(),
              isNull,
              reason:
                  '${workspace.api} at ${width.toInt()}px in ${themeMode.name}',
            );
            await _disposePage(tester);
          }
        }
      }
    },
  );

  // ── W4 workforce body contract (`D-401`) ────────────────────────────────
  //
  // Asset custody — Desktop `92:895`, Tablet `93:1231` (no mobile frame; the
  // mobile numbers come from the wave's sixteen measured team `Content` nodes).
  // Tablet is 28 across, NOT the 20 the W3 call screens use: a W4 tablet pads
  // `Content` itself and has no `body` node.
  //
  // The widths are chosen to separate the contract's bands (599→600, 1023→1024)
  // from `Responsive`'s 900 switch that this page used to read through
  // `pageHeaderPadding`. 700 and 1000 are the two widths where the old scheme
  // and the contract disagree, so they are load-bearing, not decoration.
  group('W4 workforce body contract', () {
    const bandWidths = <double>[
      320,
      360,
      390,
      599, // mobile band: 16 / 16 / 12
      600,
      700,
      834,
      1000,
      1023, // tablet band: 28 / 24 / 16
      1024,
      1280, // desktop band: identical to tablet
    ];

    EdgeInsets expectedHeaderPadding(double width) => width < 600
        ? const EdgeInsets.fromLTRB(16, 16, 16, 12)
        : const EdgeInsets.fromLTRB(28, 24, 28, 16);

    testWidgets('page header gutter is banded on 600/1024, not on 900', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // Measured first, compared once. Asserting inside the loop would abort on
      // the first bad width and hide the rest; the whole point of this width
      // list is to show WHICH band edges a regression moved.
      final measured = <String, EdgeInsetsGeometry>{};
      final expected = <String, EdgeInsetsGeometry>{};

      for (final width in bandWidths) {
        final label = '${width.toInt()}px';
        tester.view.physicalSize = Size(width, 1000);
        await tester.pumpWidget(_pageHost(role: 'admin', api: _FakeAssetApi()));
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }

        // Non-vacuity. A screen stuck on its spinner throws nothing and would
        // let every geometry assertion below pass against an empty page, so
        // prove a row from the LOADED register is on screen first.
        expect(
          find.text('Asset Management'),
          findsOneWidget,
          reason: 'page title at $label',
        );
        expect(
          find.text('LAP-001'),
          findsWidgets,
          reason: 'loaded register row at $label',
        );

        measured[label] = tester
            .widget<Padding>(find.byKey(assetManagementHeaderKey))
            .padding;
        expected[label] = expectedHeaderPadding(width);

        expect(tester.takeException(), isNull, reason: 'overflow at $label');
        await _disposePage(tester);
      }

      expect(measured, expected);
    });
  });
}
