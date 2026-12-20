// Follow-ups on a lead (20-Dec-2026, owner request).
//
// A follow-up is a task on the lead. These lock the three things that make its reminders useful:
//   • the Profile tab shows the next follow-up WITH its time and offers "Add follow-up";
//   • the dialog asks for a time of day (a picked day used to mean midnight, so the "one hour
//     before" reminder went out at 11 PM the night before);
//   • what is sent to the server is day + time, not the bare day;
//   • the morning list has its own icon-bearing event and its own mute switch.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/deep_link.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/custom_field_def.dart';
import 'package:anvatrix_crm/models/customer.dart';
import 'package:anvatrix_crm/models/notification_prefs.dart';
import 'package:anvatrix_crm/pages/app/customer_detail_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/customer_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';

class _AddedTask {
  const _AddedTask(this.customerId, this.title, this.type, this.dueAt);
  final String customerId;
  final String title;
  final String? type;
  final DateTime? dueAt;
}

class _FakeCustomerApi extends CustomerApi {
  _FakeCustomerApi(super.client, {this.nextFollowUpAt});

  final DateTime? nextFollowUpAt;
  final List<_AddedTask> added = [];

  @override
  Future<CustomerDetail> getDetail(String id) async => CustomerDetail(
    customer: Customer(
      id: 'c1',
      name: 'Anita Sharma',
      phone: '+919876543210',
      lifecycleStage: 'lead',
      nextFollowUpAt: nextFollowUpAt,
    ),
    tasks: const [],
    history: const [],
  );

  @override
  Future<List<CustomFieldDef>> fetchFieldDefs() async => const [];

  @override
  Future<void> addTask(
    String customerId, {
    required String title,
    String? type,
    DateTime? dueAt,
    String? idempotencyKey,
  }) async {
    added.add(_AddedTask(customerId, title, type, dueAt));
  }
}

Widget _wrap(CustomerApi api) => MultiProvider(
  providers: [
    ChangeNotifierProvider<AppState>.value(value: AppState()),
    ChangeNotifierProvider<LoadingController>(
      create: (_) => LoadingController(),
    ),
    Provider<CustomerApi>.value(value: api),
  ],
  child: MaterialApp(
    theme: buildAppTheme(),
    home: const CustomerDetailPage(id: 'c1', inSheet: true),
  ),
);

Future<void> _open(WidgetTester tester, CustomerApi api) async {
  await tester.binding.setSurfaceSize(const Size(520, 1400));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(_wrap(api));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

Future<void> _tapAddFollowUp(WidgetTester tester) async {
  final button = find.byKey(const ValueKey('lead-add-follow-up'));
  await tester.ensureVisible(button);
  await tester.pump();
  await tester.tap(button);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

void main() {
  group('defaultFollowUpTime', () {
    final tomorrow = DateTime(2026, 12, 21);
    test('another day starts at 10:00 AM', () {
      expect(
        defaultFollowUpTime(tomorrow, DateTime(2026, 12, 20, 16, 40)),
        const TimeOfDay(hour: 10, minute: 0),
      );
    });

    test('today, early morning → still 10:00 AM', () {
      expect(
        defaultFollowUpTime(
          DateTime(2026, 12, 20),
          DateTime(2026, 12, 20, 8, 15),
        ),
        const TimeOfDay(hour: 10, minute: 0),
      );
    });

    test(
      'today, later → the next full hour, so the reminder is still ahead',
      () {
        expect(
          defaultFollowUpTime(
            DateTime(2026, 12, 20),
            DateTime(2026, 12, 20, 16, 40),
          ),
          const TimeOfDay(hour: 17, minute: 0),
        );
      },
    );

    test('today, last hour of the day → 11:59 PM, never tomorrow', () {
      expect(
        defaultFollowUpTime(
          DateTime(2026, 12, 20),
          DateTime(2026, 12, 20, 23, 10),
        ),
        const TimeOfDay(hour: 23, minute: 59),
      );
    });
  });

  testWidgets('Profile shows "Not planned" and offers Add follow-up', (
    tester,
  ) async {
    await _open(tester, _FakeCustomerApi(ApiClient(AppState())));

    expect(find.text('Next follow-up'), findsOneWidget);
    expect(find.text('Not planned'), findsOneWidget);
    expect(find.byKey(const ValueKey('lead-add-follow-up')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Profile shows the next follow-up with its time', (tester) async {
    await _open(
      tester,
      _FakeCustomerApi(
        ApiClient(AppState()),
        nextFollowUpAt: DateTime(2026, 12, 24, 16, 30),
      ),
    );

    expect(find.text('Not planned'), findsNothing);
    // Date AND time on the row (the exact date style belongs to core/date_format.dart).
    expect(find.textContaining('4:30'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Add follow-up → day + time are asked for, and day + time are what is saved',
    (tester) async {
      final api = _FakeCustomerApi(ApiClient(AppState()));
      await _open(tester, api);
      await _tapAddFollowUp(tester);

      // The same dialog as "Add task", titled and pre-filled for this lead.
      expect(find.text('New follow-up'), findsOneWidget);
      expect(find.text('Follow up with Anita Sharma'), findsOneWidget);
      // No time control until a day is chosen.
      expect(find.byKey(const ValueKey('task-due-time')), findsNothing);

      // Without a day it does not save.
      await tester.tap(find.byKey(const ValueKey('task-dialog-submit')));
      await tester.pump();
      expect(find.text('Due date is required'), findsOneWidget);
      expect(api.added, isEmpty);

      // Pick the day the calendar opens on (today) and confirm it.
      final before = DateTime.now();
      await tester.tap(find.text('Due date *'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('Apply'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      // Now the time shows, with the reminder note.
      expect(find.byKey(const ValueKey('task-due-time')), findsOneWidget);
      expect(find.textContaining('Time: '), findsOneWidget);
      expect(
        find.byKey(const ValueKey('task-due-reminder-note')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('task-dialog-submit')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      expect(api.added, hasLength(1));
      final saved = api.added.single;
      expect(saved.customerId, 'c1');
      expect(saved.title, 'Follow up with Anita Sharma');
      expect(saved.type, 'call');
      final due = saved.dueAt!;
      final expected = defaultFollowUpTime(before, before);
      expect(due.year, before.year);
      expect(due.month, before.month);
      expect(due.day, before.day);
      // Not the bare day (midnight) the dialog used to send.
      expect(TimeOfDay.fromDateTime(due), expected);
      expect(find.text('Follow-up added.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('the time button opens the time picker; Cancel keeps the time', (
    tester,
  ) async {
    final api = _FakeCustomerApi(ApiClient(AppState()));
    await _open(tester, api);
    await _tapAddFollowUp(tester);

    await tester.tap(find.text('Due date *'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.text('Apply'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    await tester.tap(find.byKey(const ValueKey('task-due-time')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    // The brand time picker is open; its confirm button keeps whatever time it opened on,
    // so cancelling must leave the default untouched…
    expect(find.text('Set time'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byKey(const ValueKey('task-due-time')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the Tasks tab still says "Add task" / "New task"', (
    tester,
  ) async {
    final api = _FakeCustomerApi(ApiClient(AppState()));
    await _open(tester, api);

    await tester.tap(find.text('Tasks'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add task').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(find.text('New task'), findsOneWidget);
    expect(find.text('New follow-up'), findsNothing);
    expect(find.text('Follow up with Anita Sharma'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('the morning list can be muted on its own', () {
    final morning = kNotifCategories.where(
      (c) => c.events.contains('followup.reminder'),
    );
    expect(morning, hasLength(1));
    expect(morning.single.label, 'Morning follow-up list');
    expect(morning.single.events, ['followup.reminder']);
    // The timed reminders stay their own switch.
    final timed = kNotifCategories.firstWhere(
      (c) => c.label == 'Task reminders',
    );
    expect(timed.events, ['task.due_now', 'task.due_1h']);
  });

  test('reminder links: the lead for its owner, the Tasks list otherwise', () {
    expect(routeForDeepLink('anvatrix://leads/abc-123'), '/app/leads/abc-123');
    expect(routeForDeepLink('anvatrix://tasks/t-9'), '/app/tasks');
    expect(routeForDeepLink('anvatrix://tasks'), '/app/tasks');
  });
}
