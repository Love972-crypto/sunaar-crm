import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/managed_user.dart';
import 'package:anvatrix_crm/models/notification_prefs.dart';
import 'package:anvatrix_crm/models/tenant_settings.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/call_log_bridge.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/office_sim_pref.dart';
import 'package:anvatrix_crm/services/settings_api.dart';
import 'package:anvatrix_crm/services/user_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/pages/app/settings_page.dart';
import 'package:anvatrix_crm/widgets/app_button.dart';

import 'support/app_text_field_finders.dart';

// Render-verifies the Day-28 Settings screen in every mandatory state (loading/
// error/data), the admin vs non-admin Workspace affordance, and the profile
// validator, at wide AND narrow widths. Fakes the SettingsApi (no network).

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _AndroidSettingsBridge extends CallLogBridge {
  @override
  bool get isAndroid => true;

  @override
  Future<List<SimInfo>> listSims() async => const [];

  @override
  Future<CallLogPermissionStatus> permissionStatus() async =>
      CallLogPermissionStatus.unsupported();
}

const _tenant = TenantSettings(
  name: 'Anvatrix Technologies',
  industry: 'real_estate',
  plan: 'free',
  timezone: 'Asia/Kolkata',
  workingDays: [1, 2, 3, 4, 5, 6],
);

DioException _dioErr() => DioException(
  requestOptions: RequestOptions(path: '/v1/settings'),
  response: Response(
    requestOptions: RequestOptions(path: '/v1/settings'),
    statusCode: 500,
    data: const {'error': 'internal_error'},
  ),
  type: DioExceptionType.badResponse,
);

class _FakeSettingsApi extends SettingsApi {
  _FakeSettingsApi({this.error}) : super(_DummyClient());
  final Object? error;

  @override
  Future<TenantSettings> getTenant() async {
    if (error != null) throw error!;
    return _tenant;
  }

  @override
  Future<TenantSettings> updateTenant({
    String? name,
    String? timezone,
    List<int>? workingDays,
    bool? recordingDisclosureRequired,
    String? recordingDisclosurePreamble,
    bool? recordingDisclosureAutoAttest,
    bool? officeSimFilteringEnabled,
    bool? hrHiddenForOwner,
    String? grievanceOfficerName,
    String? grievanceOfficerEmail,
  }) async {
    return _tenant;
  }

  @override
  Future<AppUser> updateProfile({String? name, String? mobile}) async {
    return AppUser(
      id: 'me',
      tenantId: 't1',
      role: 'admin',
      name: name ?? 'Tester',
      mobile: mobile,
    );
  }

  @override
  Future<NotificationPrefs> getNotificationPrefs() async =>
      const NotificationPrefs();
}

class _FakeUserApi extends UserApi {
  _FakeUserApi({this.placed, this.error}) : super(_DummyClient());
  final ManagedUser? placed;
  final Object? error;
  @override
  Future<ManagedUser> me() async {
    if (error != null) throw error!;
    return placed!;
  }
}

AppState _stateWithRole(String role) {
  final s = AppState();
  s.setSession(
    user: AppUser(
      id: 'me',
      tenantId: 't1',
      role: role,
      name: 'Tester',
      email: 'tester@anvatrix.org',
      mobile: '9876543210',
    ),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

Widget _wrap(
  Widget child, {
  required SettingsApi api,
  AppState? appState,
  UserApi? userApi,
  CallLogBridge? callLogBridge,
}) {
  final state = appState ?? _stateWithRole('admin');
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<SettingsApi>.value(value: api),
      if (userApi != null) Provider<UserApi>.value(value: userApi),
      if (callLogBridge != null) ...[
        Provider<CallLogBridge>.value(value: callLogBridge),
        Provider<OfficeSimPref>(create: (_) => OfficeSimPref()),
      ],
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notifApi, state),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(theme: buildAppTheme(), home: child),
  );
}

void _wide(WidgetTester tester) {
  tester.view.physicalSize = const Size(1400, 1800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void main() {
  testWidgets('admin sees an editable Workspace + My profile', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(const SettingsPage(), api: _FakeSettingsApi()),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Workspace'), findsOneWidget);
    expect(find.text('My profile'), findsOneWidget);
    expect(findAppTextField('Company name *'), findsOneWidget);
    expect(find.widgetWithText(AppButton, 'Save workspace'), findsOneWidget);
    expect(find.text('Recording disclosure'), findsNothing);
    expect(find.widgetWithText(AppButton, 'Save disclosure'), findsNothing);
    expect(find.widgetWithText(AppButton, 'Save profile'), findsOneWidget);
    // 7 working-day chips render.
    expect(find.text('Mo'), findsOneWidget);
    expect(find.text('Sa'), findsOneWidget);
  });

  testWidgets('renders the Notifications card (push toggles + quiet hours)', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(const SettingsPage(), api: _FakeSettingsApi()),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Notifications'), findsOneWidget);
    expect(find.text('Task reminders'), findsOneWidget);
    expect(find.text('SLA breach alerts'), findsOneWidget);
    expect(find.text('Quiet hours'), findsOneWidget);
    expect(
      find.widgetWithText(AppButton, 'Save notifications'),
      findsOneWidget,
    );
  });

  testWidgets(
    'a non-admin sees Workspace READ-ONLY (no Save) but can edit profile',
    (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        _wrap(
          const SettingsPage(),
          api: _FakeSettingsApi(),
          appState: _stateWithRole('user'),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.textContaining('Only an admin can change'), findsOneWidget);
      expect(find.widgetWithText(AppButton, 'Save workspace'), findsNothing);
      expect(find.text('Recording disclosure'), findsNothing);
      expect(find.widgetWithText(AppButton, 'Save disclosure'), findsNothing);
      expect(
        find.widgetWithText(AppButton, 'Save profile'),
        findsOneWidget,
      ); // own profile
      expect(findAppTextField('Company name *'), findsNothing);
    },
  );

  testWidgets('HR-only Android user sees movement phone readiness', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        const SettingsPage(),
        api: _FakeSettingsApi(),
        appState: _stateWithRole('user'),
        callLogBridge: _AndroidSettingsBridge(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Movement phone readiness'), findsOneWidget);
    expect(find.text('Device sync'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('owner does not see personal movement phone readiness', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        const SettingsPage(),
        api: _FakeSettingsApi(),
        appState: _stateWithRole('super_admin'),
        callLogBridge: _AndroidSettingsBridge(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Movement phone readiness'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('focused CRM recording settings render for an admin', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        const SettingsPage(focus: 'recording-disclosure'),
        api: _FakeSettingsApi(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Recording disclosure'), findsOneWidget);
    expect(find.widgetWithText(AppButton, 'Save disclosure'), findsOneWidget);
    expect(find.text('Workspace'), findsNothing);
  });

  testWidgets('shows an error + Retry', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(const SettingsPage(), api: _FakeSettingsApi(error: _dioErr())),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.textContaining('Could not load settings'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('profile Save blocks on an empty name', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(const SettingsPage(), api: _FakeSettingsApi()),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await tester.enterText(findAppTextField('Full name *'), '');
    final btn = find.widgetWithText(AppButton, 'Save profile');
    await tester.ensureVisible(btn);
    await tester.tap(btn);
    await tester.pump();
    expect(find.text('Name is required'), findsOneWidget);
  });

  testWidgets('Settings does not overflow at 390px', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      _wrap(const SettingsPage(), api: _FakeSettingsApi()),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.widgetWithText(AppButton, 'Save profile'), findsOneWidget);
  });

  // Day-50 UX-G — the "My org placement" card (GET /v1/users/me) had ZERO render coverage.
  testWidgets(
    'My org placement renders when /v1/users/me returns a placed user',
    (tester) async {
      _wide(tester);
      const placed = ManagedUser(
        id: 'me',
        name: 'Tester',
        role: 'user',
        branchName: 'HQ Bengaluru',
        departmentName: 'Sales',
        designationName: 'Executive',
        shiftName: 'General',
        reportingToName: 'Asha Rao',
      );
      await tester.pumpWidget(
        _wrap(
          const SettingsPage(),
          api: _FakeSettingsApi(),
          userApi: _FakeUserApi(placed: placed),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('My org placement'), findsOneWidget);
      expect(find.text('HQ Bengaluru'), findsOneWidget);
      expect(find.text('Asha Rao'), findsOneWidget);
    },
  );

  testWidgets(
    'org placement shows a Retry card when /v1/users/me fails (not silently hidden)',
    (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        _wrap(
          const SettingsPage(),
          api: _FakeSettingsApi(),
          userApi: _FakeUserApi(error: _dioErr()),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      // The page itself loaded (getTenant ok); only the org card errored → actionable, not blank.
      expect(find.text('Workspace'), findsOneWidget);
      expect(
        find.textContaining("Couldn't load your org placement"),
        findsOneWidget,
      );
    },
  );
}
