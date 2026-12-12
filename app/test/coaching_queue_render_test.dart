import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/call_log_entry.dart';
import 'package:anvatrix_crm/models/user.dart';
// `CoachingQueuePage` is BOTH the page widget (here) and the API page model
// (models/call_log_entry.dart). Prefix the screen so the model keeps its name.
import 'package:anvatrix_crm/pages/app/coaching_queue_page.dart' as coaching_ui;
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/auth_api.dart';
import 'package:anvatrix_crm/services/call_log_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/paged_list_view.dart';

// `D-400` — the Coaching queue header takes the banded CALL gutter, not the
// app-wide `pageHeaderPadding`. The bands are 320-599 / 600-1023 / 1024+, so the
// two widths that actually separate the contract from the old code are 700 and
// 1000: the old `pageHeaderPadding` switched at 900 and gave 16 / 24 there.

/// The agent identity every row paints — the non-vacuity anchor. The compact
/// card writes `Agent: Asha Agent · Head Office`; the table cell writes the bare
/// name, so `textContaining` matches whichever body the width selects.
const _agentName = 'Asha Agent';

CoachingQueueEntry _entry(String id) => CoachingQueueEntry(
  id: id,
  callType: CallType.outgoing,
  occurredAt: DateTime(2026, 7, 11, 11, 30),
  durationSeconds: 185,
  agentName: _agentName,
  agentEmpCode: 'EMP-1001',
  agentBranchName: 'Head Office',
  customerName: 'Acme Industries',
  flaggedByName: 'Mira Manager',
  noteCount: 2,
  feedbackCount: 1,
);

class _FakeCoachingApi extends CallLogApi {
  _FakeCoachingApi(super.client);

  @override
  Future<CoachingQueueFilterOptions> fetchCoachingQueueFilterOptions() async {
    return const CoachingQueueFilterOptions(
      branches: [
        CoachingQueueFilterOption(id: 'branch-1', name: 'Head Office'),
      ],
      agents: [
        CoachingQueueFilterOption(
          id: 'agent-1',
          name: _agentName,
          empCode: 'EMP-1001',
          branchId: 'branch-1',
          branchName: 'Head Office',
        ),
      ],
      flaggers: [
        CoachingQueueFilterOption(
          id: 'manager-1',
          name: 'Mira Manager',
          empCode: 'EMP-2001',
          branchId: 'branch-1',
          branchName: 'Head Office',
        ),
      ],
    );
  }

  /// Compact (< 1024) body source.
  @override
  Future<CoachingQueuePage> fetchCoachingQueue({
    String? branchId,
    String? agentId,
    String? callType,
    String? flaggedById,
    String? feedbackState,
    String? from,
    String? to,
    String? q,
    String? before,
    String? beforeId,
  }) async {
    return CoachingQueuePage(entries: [_entry('call-1')], hasMore: false);
  }

  /// Desktop (>= 1024) data-table source.
  @override
  Future<PagedResult<CoachingQueueEntry>> fetchCoachingQueuePage({
    required int page,
    required int limit,
    String? branchId,
    String? agentId,
    String? callType,
    String? flaggedById,
    String? feedbackState,
    String? from,
    String? to,
    String? q,
  }) async {
    return PagedResult<CoachingQueueEntry>([_entry('call-1')], 1);
  }
}

Widget _host(CallLogApi api, {ThemeMode mode = ThemeMode.light}) {
  final state = AppState();
  state.setSession(
    user: const AppUser(
      id: 'admin-1',
      tenantId: 'tenant-1',
      role: 'admin',
      name: 'Ada Admin',
      isCrmUser: true,
    ),
    accessToken: 'access',
    refreshToken: 'refresh',
  );
  final client = ApiClient(state);
  final notificationApi = NotificationApi(client);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
      Provider<ApiClient>.value(value: client),
      Provider<AuthApi>.value(value: AuthApi(client)),
      Provider<CallLogApi>.value(value: api),
      Provider<NotificationApi>.value(value: notificationApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notificationApi, state),
      ),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: mode,
      home: coaching_ui.CoachingQueuePage(api: api),
    ),
  );
}

/// (width, expected header padding) — the `D-400` call band table, spelled out
/// rather than recomputed, so a change to the getters cannot silently agree
/// with itself.
const _bandedHeaderPadding = <({double width, EdgeInsets padding})>[
  (width: 320, padding: EdgeInsets.fromLTRB(16, 16, 16, 12)),
  (width: 390, padding: EdgeInsets.fromLTRB(16, 16, 16, 12)),
  (width: 599, padding: EdgeInsets.fromLTRB(16, 16, 16, 12)),
  (width: 600, padding: EdgeInsets.fromLTRB(20, 24, 20, 16)),
  (width: 700, padding: EdgeInsets.fromLTRB(20, 24, 20, 16)),
  (width: 834, padding: EdgeInsets.fromLTRB(20, 24, 20, 16)),
  (width: 1000, padding: EdgeInsets.fromLTRB(20, 24, 20, 16)),
  (width: 1023, padding: EdgeInsets.fromLTRB(20, 24, 20, 16)),
  (width: 1024, padding: EdgeInsets.fromLTRB(28, 24, 28, 16)),
  (width: 1280, padding: EdgeInsets.fromLTRB(28, 24, 28, 16)),
];

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final band in _bandedHeaderPadding) {
    final width = band.width;
    testWidgets(
      'Coaching queue header takes the banded call gutter at ${width.toInt()}px',
      (tester) async {
        tester.view.physicalSize = Size(width, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(_host(_FakeCoachingApi(ApiClient(AppState()))));
        // Entrance animations + the async queue load. A single short pump leaves
        // a pending timer that the binding reports as a teardown failure.
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }

        // Non-vacuity FIRST: a screen still on its spinner throws nothing, so a
        // matching padding on an empty frame would otherwise read as a pass.
        expect(
          find.text('Call coaching'),
          findsOneWidget,
          reason: 'the header itself must be painted at ${width.toInt()}px',
        );
        expect(
          find.textContaining(_agentName),
          findsWidgets,
          reason:
              'the queue must have loaded a row at ${width.toInt()}px — '
              'otherwise this asserts geometry on an empty screen',
        );

        expect(
          tester
              .widget<Padding>(
                find.byKey(coaching_ui.coachingQueueHeaderKey),
              )
              .padding,
          band.padding,
          reason: 'header gutter/pad at ${width.toInt()}px',
        );

        expect(tester.takeException(), isNull);
      },
    );
  }
}
