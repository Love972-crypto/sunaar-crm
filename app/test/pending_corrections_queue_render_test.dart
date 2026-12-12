import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/branch.dart';
import 'package:anvatrix_crm/models/correction.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/pending_corrections_queue_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/attendance_api.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_paged_data_table.dart';

import 'support/rendered_gutter.dart';

// Band coverage for the W4 workforce body contract on the correction approvals
// queue (`D-401` — Desktop `92:293` / Content `600:23024`, Tablet `93:581` /
// Content `93:598`, Mobile `96:1406`).
//
// This page used to inherit its page gutter from `AttendanceContent`'s default
// `isCompact ? 16 : 24`, a TWO-way switch on `Responsive` whose boundary is 900.
// The contract's bands are 320-599 / 600-1023 / 1024+, so 700 took a phone's
// inset and 1000 took a desktop's. Both widths are in the table below on
// purpose: without them a test cannot tell the two schemes apart.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

const String _employeeName = 'Asha Verma';

// The page defaults its date filter to the CURRENT month (1st -> today) and the
// fake below filters on that range exactly like the server does, so a fixture
// pinned to a literal date falls out of the window the moment the month rolls
// past it. Anchor to today.
String _todayYmd() {
  final now = DateTime.now();
  final m = now.month.toString().padLeft(2, '0');
  final d = now.day.toString().padLeft(2, '0');
  return '${now.year}-$m-$d';
}

Correction _corr() => Correction.fromJson({
  'id': 'c-1',
  'attendance_record_id': '42',
  'branch_id': 'br-1',
  'final_status': 'pending',
  'reason': 'Left at 6, system logged 5',
  'attendance_date': _todayYmd(),
  'requested_punch_out_at': '2026-06-01T12:30:00Z',
  'current_punch_out_at': '2026-06-01T11:30:00Z',
  'created_at': '2026-06-02T10:00:00Z',
  'employee_name': _employeeName,
  'employee_code': 'E001',
  'branch_name': 'Mohali',
  'department_name': 'Sales',
  'designation_name': 'Executive',
  'pattern_week_count': 0,
});

class _FakeApi extends AttendanceApi {
  _FakeApi() : super(_DummyClient());

  final List<Correction> queue = [_corr()];

  @override
  Future<CorrectionQueuePage> correctionsQueue({
    String? status,
    bool terminalOnly = false,
    String? branchId,
    String? departmentId,
    String? designationId,
    String? from,
    String? to,
    String? reasonCategory,
    String? search,
    String? empCode,
    String? name,
    int page = 1,
    int limit = 50,
  }) async {
    final filtered = queue.where((c) {
      if (status != null && c.finalStatus != status) return false;
      if (terminalOnly) return false;
      if (from != null && c.attendanceDate.compareTo(from) < 0) return false;
      if (to != null && c.attendanceDate.compareTo(to) > 0) return false;
      return true;
    }).toList();
    final start = (page - 1) * limit;
    final items = start >= filtered.length
        ? const <Correction>[]
        : filtered.sublist(start, (start + limit).clamp(0, filtered.length));
    return CorrectionQueuePage(items: items, total: filtered.length);
  }

  @override
  Future<CorrectionQueueFilterOptions> correctionQueueFilterOptions({
    String? status,
    bool terminalOnly = false,
    String? from,
    String? to,
  }) async => const CorrectionQueueFilterOptions(
    branches: {'br-1': 'Mohali'},
    departments: {'dept-sales': 'Sales'},
    designations: {'desig-exec': 'Executive'},
  );
}

class _FakeBranchApi extends BranchApi {
  _FakeBranchApi() : super(_DummyClient());

  @override
  Future<BranchPage> list({
    String? search,
    bool? active,
    int page = 1,
    int limit = 100,
  }) async => const BranchPage(
    items: [Branch(id: 'br-1', name: 'Mohali')],
    page: 1,
    limit: 100,
    total: 1,
  );
}

Widget _host() {
  final state = AppState();
  state.setSession(
    user: AppUser(id: 'me', tenantId: 't1', role: 'user', name: 'Boss'),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<AttendanceApi>.value(value: _FakeApi()),
      Provider<BranchApi>.value(value: _FakeBranchApi()),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notifApi, state),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      darkTheme: buildDarkTheme(),
      home: const PendingCorrectionsQueuePage(),
    ),
  );
}

/// (width, expected header padding, expected body padding) — the `D-401`
/// workforce band table, spelled out rather than recomputed, so a change to the
/// getters cannot silently agree with itself. Tablet is 28 here, NOT the 20 the
/// W3 call screens use: a W4 tablet has no `body` node and pads `Content`
/// itself 28. The body starts at 0 because the header already spent the top pad.
const _bandedPadding = <({double width, EdgeInsets header, EdgeInsets body})>[
  (
    width: 320,
    header: EdgeInsets.fromLTRB(16, 16, 16, 12),
    body: EdgeInsets.fromLTRB(16, 0, 16, 16),
  ),
  (
    width: 390,
    header: EdgeInsets.fromLTRB(16, 16, 16, 12),
    body: EdgeInsets.fromLTRB(16, 0, 16, 16),
  ),
  (
    width: 480,
    header: EdgeInsets.fromLTRB(16, 16, 16, 12),
    body: EdgeInsets.fromLTRB(16, 0, 16, 16),
  ),
  (
    width: 599,
    header: EdgeInsets.fromLTRB(16, 16, 16, 12),
    body: EdgeInsets.fromLTRB(16, 0, 16, 16),
  ),
  (
    width: 600,
    header: EdgeInsets.fromLTRB(28, 24, 28, 16),
    body: EdgeInsets.fromLTRB(28, 0, 28, 24),
  ),
  (
    width: 700,
    header: EdgeInsets.fromLTRB(28, 24, 28, 16),
    body: EdgeInsets.fromLTRB(28, 0, 28, 24),
  ),
  (
    width: 834,
    header: EdgeInsets.fromLTRB(28, 24, 28, 16),
    body: EdgeInsets.fromLTRB(28, 0, 28, 24),
  ),
  (
    width: 1000,
    header: EdgeInsets.fromLTRB(28, 24, 28, 16),
    body: EdgeInsets.fromLTRB(28, 0, 28, 24),
  ),
  (
    width: 1023,
    header: EdgeInsets.fromLTRB(28, 24, 28, 16),
    body: EdgeInsets.fromLTRB(28, 0, 28, 24),
  ),
  // 1024+ swaps the card list for the table shell, which owns the same
  // gutter through `AppPagedDataTable.padding`.
  (
    width: 1024,
    header: EdgeInsets.fromLTRB(28, 24, 28, 16),
    body: EdgeInsets.fromLTRB(28, 0, 28, 24),
  ),
  (
    width: 1280,
    header: EdgeInsets.fromLTRB(28, 24, 28, 16),
    body: EdgeInsets.fromLTRB(28, 0, 28, 24),
  ),
];

void main() {
  for (final band in _bandedPadding) {
    final width = band.width;
    testWidgets(
      'Correction approvals header takes the banded workforce gutter at '
      '${width.toInt()}px',
      (tester) async {
        tester.view.physicalSize = Size(width, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(_host());
        // Entrance animations + the async queue/count loads. A single short pump
        // leaves a pending timer that the binding reports at teardown.
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }

        // Non-vacuity FIRST: a screen still on its spinner throws nothing, so a
        // matching padding on an empty frame would otherwise read as a pass.
        expect(
          find.text('Correction requests'),
          findsOneWidget,
          reason: 'the header itself must be painted at ${width.toInt()}px',
        );
        expect(
          find.text(_employeeName),
          findsWidgets,
          reason:
              'the queue must have loaded its row at ${width.toInt()}px — '
              'otherwise this asserts geometry on an empty screen',
        );

        expect(
          tester
              .widget<Padding>(find.byKey(pendingCorrectionsQueueHeaderKey))
              .padding,
          band.header,
          reason: 'header gutter/pad at ${width.toInt()}px',
        );

        // The body under it must sit on the SAME gutter — the card list below
        // 1024, the table shell's own `padding` at and above it.
        if (width >= 1024) {
          expect(
            tester
                .widget<AppPagedDataTable<Correction>>(
                  find.byType(AppPagedDataTable<Correction>),
                )
                .padding,
            band.body,
            reason: 'table shell gutter at ${width.toInt()}px',
          );
        } else {
          // The `.padding` assertion below proves the contract getter was
          // called. This one proves nothing ABOVE the block adds a second
          // gutter — without it, dropping `AttendanceContent`'s
          // `horizontalPadding: 0` renders 16+16 on a phone and still passes.
          expectReachesRightEdge(tester, pendingCorrectionsQueueBodyKey, width);
          expect(
            tester
                .widget<Padding>(find.byKey(pendingCorrectionsQueueBodyKey))
                .padding,
            band.body,
            reason: 'card-list gutter at ${width.toInt()}px',
          );
        }

        expect(tester.takeException(), isNull);
      },
    );
  }
}
