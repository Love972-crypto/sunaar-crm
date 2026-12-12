import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/pages/app/automation_runs_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/automation_runs_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_error_state.dart';
import 'package:anvatrix_crm/widgets/app_inline_notice.dart';
import 'package:anvatrix_crm/widgets/app_paged_data_table.dart';
import 'package:anvatrix_crm/widgets/app_table_pagination_footer.dart';
import 'package:anvatrix_crm/widgets/paged_list_view.dart';
import 'package:anvatrix_crm/widgets/stat_grid.dart';

import 'support/rendered_gutter.dart';

// W5 body contract (`D-401`) — Automation activity `/app/settings/automations/runs`.
//
// The two page-level blocks carry `context.workforceHeaderPadding` and
// `context.workforceBodyPadding`, banded by `anvBandFor` on the contract's
// 320-599 / 600-1023 / 1024+ edges:
//
//   320, 390, 599                         -> header (16, 16, 16, 12)  body (16, 0, 16, 16)
//   600, 700, 834, 1000, 1023, 1024, 1280 -> header (28, 24, 28, 16)  body (28, 0, 28, 24)
//
// The edge that moves is 599 -> 600. 700 and 1000 are the decisive pair: the
// page used to inset its compact body by a const 16 and its desktop body by a
// const `AppSpacing.xl` (24), and the `Responsive` switches this app reaches for
// elsewhere all break at 900 — so a 700px window took a phone's number and a
// 1000px window took a desktop's, from two different constants. Under the
// contract both are the same wide band and both read 28.
//
// Frames: Automations > Automation activity — Desktop `519:4380`, DARK twin
// `519:4503`. There is NO tablet or mobile frame for this screen, so the
// 600-1023 band reuses the desktop numbers and the 320-599 row is the house
// convention the wave already draws, not a frame measurement. The mobile widths
// are asserted anyway: the convention is what ships on a phone.
//
// WHY `expectReachesRightEdge` FOR BOTH KEYS AND NOT `expectNoAncestorGutter`:
// nothing above this page caps its width. `AppShell`'s wide body insets the
// LEFT edge only (the collapsed rail), and the page's own 820px reading cap sits
// INSIDE the keyed body block, not around it — deliberately, so the block still
// spans the window and an ancestor gutter stays detectable. A `.padding` read
// alone cannot see one.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeRunsApi extends AutomationRunsApi {
  _FakeRunsApi({this.runs = const [], this.fail = false})
    : super(_DummyClient());

  final List<AutomationRun> runs;
  final bool fail;

  @override
  Future<List<String>> eventTypes() async {
    if (fail) throw StateError('event types unavailable');
    return const ['customer.created', 'customer.birthday'];
  }

  @override
  Future<RunSummary> summary({int hours = 24}) async {
    if (fail) throw StateError('summary unavailable');
    return const RunSummary(
      windowHours: 24,
      total: 3,
      processed: 3,
      generationCap: 0,
      error: 0,
      actionsDone: 5,
      actionsFailed: 0,
      actionsBlocked: 1,
      actionsSkipped: 0,
    );
  }

  @override
  Future<({List<AutomationRun> runs, String? nextCursor})> list({
    String? eventType,
    String? outcomeState,
    DateTime? from,
    DateTime? to,
    String? outcome,
    bool hasFailures = false,
    String? cursor,
    int limit = 50,
  }) async {
    if (fail) throw StateError('list unavailable');
    return (runs: runs, nextCursor: null);
  }

  @override
  Future<PagedResult<AutomationRun>> listPage({
    String? eventType,
    String? outcomeState,
    DateTime? from,
    DateTime? to,
    String? outcome,
    bool hasFailures = false,
    required int page,
    required int limit,
  }) async {
    if (fail) throw StateError('page unavailable');
    return PagedResult<AutomationRun>(runs, runs.length);
  }

  @override
  Future<List<RunActionDetail>> actions(String eventId) async => const [];
}

Widget _wrap(_FakeRunsApi api) {
  final state = AppState();
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<AutomationRunsApi>.value(value: api),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notifApi, state),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(theme: buildAppTheme(), home: const AutomationRunsPage()),
  );
}

// `tester.view` + both resets — never `setSurfaceSize`, which resizes the
// surface without telling the widget tree what width it is laid out at.
void _size(WidgetTester tester, double width, double height) {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = Size(width, height);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

AutomationRun _run() => AutomationRun(
  id: 'r-1',
  eventId: 'e-1',
  eventType: 'customer.created',
  outcome: 'processed',
  matchedRuleCount: 1,
  actionsDone: 1,
  actionsFailed: 0,
  actionsBlocked: 0,
  actionsSkipped: 0,
  lastError: null,
  occurredAt: DateTime(2026, 6, 26, 9, 30),
  latencyMs: 42,
);

// BrandLoadingView animates, so pumpAndSettle would never return.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
}

const _mobileHeader = EdgeInsets.fromLTRB(16, 16, 16, 12);
const _wideHeader = EdgeInsets.fromLTRB(28, 24, 28, 16);
const _mobileBody = EdgeInsets.fromLTRB(16, 0, 16, 16);
const _wideBody = EdgeInsets.fromLTRB(28, 0, 28, 24);

const _cases = <(double, EdgeInsets, EdgeInsets)>[
  (320, _mobileHeader, _mobileBody),
  (390, _mobileHeader, _mobileBody),
  (599, _mobileHeader, _mobileBody),
  (600, _wideHeader, _wideBody),
  (700, _wideHeader, _wideBody),
  (834, _wideHeader, _wideBody),
  (1000, _wideHeader, _wideBody),
  (1023, _wideHeader, _wideBody),
  (1024, _wideHeader, _wideBody),
  (1280, _wideHeader, _wideBody),
];

void main() {
  for (final (width, expectedHeader, expectedBody) in _cases) {
    testWidgets(
      'Automation activity blocks pad $expectedHeader / $expectedBody at ${width}px',
      (tester) async {
        _size(tester, width, 1400);
        await tester.pumpWidget(_wrap(_FakeRunsApi(runs: [_run()])));
        await _settle(tester);

        // Non-vacuity, checked BEFORE anything is measured. Neither string can
        // come from a loading branch: below 1024 the page is a bare
        // BrandLoadingView until `_load` resolves (no KPI tiles, no run cards,
        // no keyed body block at all), and the desktop table paints no rows
        // until its first page lands.
        expect(
          find.text('Runs (24h)'),
          findsOneWidget,
          reason: 'KPI strip did not load at ${width}px',
        );
        expect(
          find.text('customer.created'),
          findsOneWidget,
          reason: 'the run row did not load at ${width}px',
        );

        // The notice really is the block the header inset is spent on — not
        // some other node that happened to inherit the key.
        expect(
          find.descendant(
            of: find.byKey(automationRunsHeaderKey),
            matching: find.byType(AppInlineNotice),
          ),
          findsOneWidget,
          reason: 'header block no longer wraps the notice at ${width}px',
        );

        // An ancestor gutter is invisible to a `.padding` read, so measure what
        // the blocks RENDER as too. Both must still end at the window's right
        // edge.
        expectReachesRightEdge(tester, automationRunsHeaderKey, width);
        expectReachesRightEdge(tester, automationRunsBodyKey, width);

        expect(
          tester
              .widget<Padding>(find.byKey(automationRunsHeaderKey))
              .padding
              .resolve(TextDirection.ltr),
          expectedHeader,
          reason: 'header block inset at ${width}px',
        );
        expect(
          tester
              .widget<Padding>(find.byKey(automationRunsBodyKey))
              .padding
              .resolve(TextDirection.ltr),
          expectedBody,
          reason: 'body block inset at ${width}px',
        );

        // The block owns the gutter, so nothing INSIDE it may add a second one.
        // The body's scroller is the reference: the KPI strip must start at the
        // scroller's own left edge and at its top, not a further 16 (the compact
        // list's old `fromLTRB(16, 16, 16, 32)`) or 24 (the desktop KPI slot's
        // old `AppSpacing.xl`) in. Measured against the scroller rather than the
        // window because the compact branch caps its reading width at 820, which
        // legitimately moves both together.
        final Finder scroller = find
            .descendant(
              of: find.byKey(automationRunsBodyKey),
              matching: find.byType(ListView),
            )
            .first;
        final Rect list = tester.getRect(scroller);
        final Rect stats = tester.getRect(find.byType(StatGrid));
        expect(stats.left, list.left, reason: 'KPI strip left at ${width}px');
        expect(stats.right, list.right, reason: 'KPI strip right at ${width}px');
        expect(
          stats.top,
          list.top,
          reason:
              'the body block opens at 0 because the header spent the top pad, '
              'so the KPI strip must start at the scroller top at ${width}px',
        );

        if (width >= 1024) {
          // The table shell's own 24px gutter is switched off, so the shell
          // spans the same box as the KPI strip above it. Measured on the
          // pagination footer, which sits inside the shell's clipped surface —
          // the AppPagedDataTable's own rect is the outer Padding and would
          // read the same width either way.
          final Rect shell = tester.getRect(
            find.byType(AppTablePaginationFooter),
          );
          expect(shell.left, list.left, reason: 'table shell left at $width');
          expect(shell.right, list.right, reason: 'table shell right at $width');
          // The KPI slot's closing gap to the table — `context.workforceGap`,
          // 16 on this band.
          expect(
            tester.getRect(find.byType(AppPagedDataTable<AutomationRun>)).top -
                stats.bottom,
            16,
            reason: 'KPI-to-table gap at ${width}px',
          );
        } else {
          // Scroll tail under the floating Filters FAB. It has no rendered edge
          // at this list length, so it is pinned as the declared constant: the
          // rendered assertions above already prove it contributes nothing
          // horizontally or on top.
          expect(
            tester.widget<ListView>(scroller).padding,
            const EdgeInsets.only(bottom: 16),
            reason: 'compact scroll tail at ${width}px',
          );
        }

        expect(tester.takeException(), isNull, reason: 'width $width');
      },
    );
  }

  // The desktop summary-error slot is the KPI slot's alternative, so it shares
  // the same geometry — and it is the one block that used to carry
  // `EdgeInsets.all(AppSpacing.xl)`, a gutter on all four sides.
  testWidgets('desktop summary-error block sits in the body gutter', (
    tester,
  ) async {
    _size(tester, 1280, 1000);
    await tester.pumpWidget(_wrap(_FakeRunsApi(fail: true)));
    await _settle(tester);

    final Finder error = find.byType(AppErrorState);
    expect(
      error,
      findsOneWidget,
      reason: 'the summary failed, so its error block must be the KPI slot',
    );
    expect(find.text('Automation overview unavailable'), findsOneWidget);

    final Rect list = tester.getRect(
      find
          .descendant(
            of: find.byKey(automationRunsBodyKey),
            matching: find.byType(ListView),
          )
          .first,
    );
    final Rect block = tester.getRect(error);
    expect(block.left, list.left, reason: 'error block left');
    expect(block.right, list.right, reason: 'error block right');
    expect(block.top, list.top, reason: 'error block top');
    expect(
      tester.getRect(find.byType(AppPagedDataTable<AutomationRun>)).top -
          block.bottom,
      16,
      reason: 'error-block-to-table gap',
    );

    // AppErrorState defaults to its own scrollable, which inside this ListView
    // is a second viewport with no height to lay out in.
    expect(tester.takeException(), isNull);
  });
}
