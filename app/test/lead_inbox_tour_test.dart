import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/lead_inbox_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/customer_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

/// Behavioural tests for the Day-43 first-run coach-mark tour on LeadInboxPage.
///
/// Seam: the page reads the PROVIDED (authenticated) AppState to decide whether
/// to run the tour, while the notifications controller is wired to a SEPARATE
/// unauthenticated AppState — so its 45s poll timer never starts and there is no
/// pending-timer leak. We use timed `pump()`s (never `pumpAndSettle`, which can
/// spin on showcase animations).
class _FakeCustomerApi extends CustomerApi {
  _FakeCustomerApi(super.client);

  @override
  Future<CustomerPage> listInbox({
    String? stage,
    String? assignedTo,
    String? search,
    String? name,
    String? phone,
    String? email,
    String? callState,
    String? city,
    String? sort,
    DateTime? createdFrom,
    DateTime? createdTo,
    String? source,
    int page = 1,
    int limit = 50,
  }) async {
    return CustomerPage(items: const [], page: page, limit: limit, total: 0);
  }

  @override
  Future<LeadInboxFilterOptions> fetchLeadInboxFilterOptions() async =>
      const LeadInboxFilterOptions();
}

AppUser _user(String id) =>
    AppUser(id: id, tenantId: 't1', role: 'super_admin', name: 'Test');

Widget _harness({
  required AppState provided,
  required AppState notifAppState,
  required CustomerApi api,
}) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: provided),
      Provider<CustomerApi>.value(value: api),
      Provider<NotificationApi>.value(
        value: NotificationApi(ApiClient(notifAppState)),
      ),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(
          NotificationApi(ApiClient(notifAppState)),
          notifAppState,
        ),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(theme: buildAppTheme(), home: const LeadInboxPage()),
  );
}

void main() {
  testWidgets(
    'first-run tour spotlights the search step for a signed-in user',
    (tester) async {
      SharedPreferences.setMockInitialValues({}); // not yet seen
      await tester.binding.setSurfaceSize(const Size(1100, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final authed = AppState()
        ..setSession(user: _user('u1'), accessToken: 'a', refreshToken: 'r');
      final notifAppState = AppState();
      final api = _FakeCustomerApi(ApiClient(authed));

      await tester.pumpWidget(
        _harness(provided: authed, notifAppState: notifAppState, api: api),
      );

      await tester.pump(); // first frame (header)
      await tester.pump(const Duration(milliseconds: 100)); // fetch resolves
      await tester.pump(const Duration(milliseconds: 500)); // 350ms start delay
      await tester.pump(const Duration(milliseconds: 500)); // scale settles
      await tester.pump();

      expect(
        find.text('Find any lead'),
        findsOneWidget,
        reason: 'the first coach-mark tooltip did not appear',
      );
      expect(tester.takeException(), isNull);

      // Skip dismisses the whole tour cleanly.
      await tester.tap(find.text('Skip'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        find.text('Find any lead'),
        findsNothing,
        reason: 'the tour did not dismiss on Skip',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('tour does NOT fire when the user has already seen it', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'anvatrix.inbox_tour_done_u1': true,
    });
    await tester.binding.setSurfaceSize(const Size(1100, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final authed = AppState()
      ..setSession(user: _user('u1'), accessToken: 'a', refreshToken: 'r');
    final notifAppState = AppState();
    final api = _FakeCustomerApi(ApiClient(authed));

    await tester.pumpWidget(
      _harness(provided: authed, notifAppState: notifAppState, api: api),
    );

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 500));

    // Positive control: the page built fully (the large w800 header title
    // rendered) and enough time elapsed that a NON-suppressed tour WOULD have
    // shown — so findsNothing proves real suppression, not a vacuous/early
    // assertion. Match the header weight specifically: the shell also renders a
    // 'Leads' bottom-nav destination, so a bare find.text('Leads') is ambiguous.
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is Text &&
            w.data == 'Leads' &&
            w.style?.fontWeight == FontWeight.w800,
      ),
      findsOneWidget,
    );
    expect(
      find.text('Find any lead'),
      findsNothing,
      reason: 'a once-seen tour must stay suppressed for that user',
    );
    expect(tester.takeException(), isNull);
  });
}
